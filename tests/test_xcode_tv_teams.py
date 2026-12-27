"""Xcode's free teams and paired Apple TVs: fixtures with placeholders and a
fake runner. Nothing here runs `defaults`, devicectl or any Xcode."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

from graft_ipa.xcode_tv import xcode_devices
from graft_ipa.xcode_tv.teams import Team, free_team_ids, xcode_teams
from graft_ipa.xcode_tv.xcode import XcodeCopy
from graft_ipa.xcode_tv.xcode_devices import XcodeTV, xcode_tvs

FIXTURES = Path(__file__).parent / "fixtures" / "xcode_tv"


class FakeRunner:
    def __init__(self, stdout="", stderr="", code=0, write: Path | None = None, raises=None) -> None:
        self.calls: list[list[str]] = []
        self.envs: list = []
        self.stdout, self.stderr, self.code, self.write, self.raises = stdout, stderr, code, write, raises

    def run(self, cmd, *, env=None, cwd=None, timeout=600):
        self.calls.append(list(cmd))
        self.envs.append(env)
        if self.raises:
            raise self.raises
        if self.write is not None and self.code == 0:
            Path(cmd[-1]).write_bytes(self.write.read_bytes())
        return subprocess.CompletedProcess(cmd, self.code, self.stdout, self.stderr)


def _copy(tmp_path: Path) -> XcodeCopy:
    return XcodeCopy(app=tmp_path / "Xcode.app", version=(26, 2), build="17C52", tvos_sdk=(26, 2))


def test_reads_team_ids_and_the_free_flag_only():
    runner = FakeRunner(stdout=(FIXTURES / "xcode_prefs.plist").read_text())
    teams = xcode_teams(runner)
    assert teams == [Team("ABCDE12345", True), Team("FGHIJ67890", False)]
    assert runner.calls == [["/usr/bin/defaults", "export", "com.apple.dt.Xcode", "-"]]
    shown = repr(teams) + repr(teams[0])
    assert "example@example.com" not in shown and "Example" not in shown
    assert free_team_ids(teams) == ["ABCDE12345"]


def test_no_xcode_prefs_is_no_teams():
    assert xcode_teams(FakeRunner(code=1, stderr="Domain com.apple.dt.Xcode does not exist")) == []
    assert xcode_teams(FakeRunner(stdout="not a plist")) == []
    assert xcode_teams(FakeRunner(raises=OSError("gone"))) == []


def _matching(monkeypatch, ok=True):
    monkeypatch.setattr(xcode_devices, "coredevice_matches", lambda copy, **kw: ok)


def test_xcode_tvs_reads_the_json_file(tmp_path, monkeypatch):
    _matching(monkeypatch)
    copy = _copy(tmp_path)
    runner = FakeRunner(write=FIXTURES / "devicectl_list.json")
    result = xcode_tvs(copy, runner, tmp_path)
    assert len(runner.calls) == 1
    argv = runner.calls[0]
    assert argv[:4] == [str(copy.devicectl), "list", "devices", "--json-output"]
    assert Path(argv[4]).parent == tmp_path
    assert runner.envs[0]["DEVELOPER_DIR"] == str(copy.developer_dir)
    assert result.tvs == [XcodeTV("0000XXXX-XXXXXXXXXXXXXX0A", True, (26, 1)),
                          XcodeTV("0000XXXX-XXXXXXXXXXXXXX0B", False, (18, 2, 1))]
    assert result.reason == ""


def test_xcode_tvs_reads_devicectls_properties_shape(tmp_path, monkeypatch):
    """Xcode 27.1 marks `hardwareProperties`, `connectionProperties` and
    `deviceProperties` deprecated, with `properties` in their place (R3),
    whose tvOS version is an object. A list in that shape alone reads as the
    old one does."""
    _matching(monkeypatch)
    result = xcode_tvs(_copy(tmp_path), FakeRunner(write=FIXTURES / "devicectl_list_properties.json"), tmp_path)
    assert result.tvs == [XcodeTV("0000XXXX-XXXXXXXXXXXXXX0A", True, (26, 1)),
                          XcodeTV("0000XXXX-XXXXXXXXXXXXXX0B", False, (18, 2, 1))]
    assert result.reason == ""


def test_xcode_tvs_reads_the_new_shape_first_and_skips_a_malformed_entry(tmp_path, monkeypatch):
    """Each value from `properties` first, else its deprecated key; an entry
    that can't be read is left out, and the rest of the list still counts."""
    _matching(monkeypatch)
    result = xcode_tvs(_copy(tmp_path), FakeRunner(write=FIXTURES / "devicectl_list_mixed.json"), tmp_path)
    assert result.tvs == [
        # Both shapes, disagreeing: the new one wins.
        XcodeTV("0000XXXX-XXXXXXXXXXXXXX0A", True, (27, 2, 1)),
        # The old shape alone.
        XcodeTV("0000XXXX-XXXXXXXXXXXXXX0B", False, (18, 2, 1)),
        # A version object with its components and no string.
        XcodeTV("0000XXXX-XXXXXXXXXXXXXX0D", True, (27, 0)),
        # A version that doesn't read is unknown; the pairing falls back to the old key.
        XcodeTV("0000XXXX-XXXXXXXXXXXXXX0E", True, None),
    ]
    assert result.reason == ""


def test_devicectl_failure_is_no_tvs_with_a_reason(tmp_path, monkeypatch):
    _matching(monkeypatch)
    runner = FakeRunner(code=1, stderr="Error: first line\nsecond line\n")
    result = xcode_tvs(_copy(tmp_path), runner, tmp_path)
    assert result.tvs == [] and result.reason == "Error: first line"


def test_devicectl_that_cannot_run_is_no_tvs_with_a_reason(tmp_path, monkeypatch):
    _matching(monkeypatch)
    for exc in (OSError("no such file"), subprocess.TimeoutExpired("devicectl", 1)):
        result = xcode_tvs(_copy(tmp_path), FakeRunner(raises=exc), tmp_path)
        assert result.tvs == [] and result.reason


def test_unreadable_json_is_no_tvs_with_a_reason(tmp_path, monkeypatch):
    _matching(monkeypatch)
    bad = tmp_path / "bad.json"
    bad.write_text("{nope")
    result = xcode_tvs(_copy(tmp_path), FakeRunner(write=bad), tmp_path)
    assert result.tvs == [] and result.reason


@pytest.mark.parametrize("text", ["null", "[]", "3", '"x"'])
def test_json_that_is_not_an_object_is_unreadable_with_the_reason(tmp_path, monkeypatch, text):
    _matching(monkeypatch)
    bad = tmp_path / "bad.json"
    bad.write_text(text)
    result = xcode_tvs(_copy(tmp_path), FakeRunner(write=bad), tmp_path)
    assert result.tvs == [] and result.reason == "Couldn't read Xcode's device list."


def test_a_coredevice_mismatch_never_runs_devicectl(tmp_path):
    runner = FakeRunner()
    # No launcher exists under the fake copy, so the real check reports a mismatch.
    result = xcode_tvs(_copy(tmp_path), runner, tmp_path, coredevice_plist=tmp_path / "none.plist")
    assert runner.calls == []
    assert result.tvs == [] and result.reason == "Open Xcode once and finish its setup."


def test_truncated_xml_is_no_teams():
    runner = FakeRunner(stdout='<?xml version="1.0"?><plist><dict><key>IDEProvisioningTeams</key>')
    assert xcode_teams(runner) == []
