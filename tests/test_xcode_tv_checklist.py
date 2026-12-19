"""The six-row setup checklist for an Apple TV signed through the person's
own Xcode. A fake runner and placeholder data only: nothing runs `defaults`,
devicectl, xcodebuild or any Xcode."""

from __future__ import annotations

import plistlib
import subprocess
from pathlib import Path

import pytest
import yaml

from graft_ipa.appletv.listing import TVDevice
from graft_ipa.config import load_config
from graft_ipa.xcode_tv import checklist
from graft_ipa.xcode_tv.xcode import XcodeCopy

FIXTURES = Path(__file__).parent / "fixtures" / "xcode_tv"
UDID = "0000XXXX-XXXXXXXXXXXXXX0A"
FREE, PAID = "ABCDE12345", "FGHIJ67890"
KEYS = ["xcode", "first-launch", "apple-id", "tv-in-graft", "tv-in-xcode", "tvos-supported"]
PAIR_26 = "Xcode makes the free profile over its own pairing. In Xcode, pair the Apple TV in the devices window."
PAIR_27 = ("Xcode makes the free profile over its own pairing. In Xcode, choose Product › Destination › Manage "
           "Devices…, select the Apple TV and click Pair. On the TV, open Settings › Remotes and Devices › Remote "
           "App and Devices.")
ADD_TV = "Graft installs apps over its own pairing. Choose Add Apple TV… in Settings › Apple TV."
TVOS_WAITS = "Checked once the rows above are done."


class FakeRunner:
    def __init__(self, *, first_launch=0, prefs=None, devicectl="devicectl_list.json", raises=None):
        self.calls: list[list[str]] = []
        self.first_launch, self.devicectl, self.raises = first_launch, devicectl, raises
        self.prefs = (FIXTURES / "xcode_prefs.plist").read_text() if prefs is None else prefs

    def run(self, cmd, *, env=None, cwd=None, timeout=600):
        self.calls.append(list(cmd))
        if self.raises:
            raise self.raises
        out = ""
        if "-checkFirstLaunchStatus" in cmd:
            return subprocess.CompletedProcess(cmd, self.first_launch, "", "")
        if cmd[0].endswith("devicectl"):
            Path(cmd[-1]).write_bytes((FIXTURES / self.devicectl).read_bytes())
        elif cmd[0].endswith("defaults"):
            out = self.prefs
        return subprocess.CompletedProcess(cmd, 0, out, "")

    def saw(self, word: str) -> bool:
        return any(word in part for argv in self.calls for part in argv)


def _xcode(tmp_path: Path, version=(26, 2), sdk=(26, 2)) -> XcodeCopy:
    copy = XcodeCopy(tmp_path / "Xcode.app", version, "17C52", sdk)
    copy.devicectl.parent.mkdir(parents=True)
    copy.devicectl.write_bytes(bytes.fromhex("cffaedfe") + b"\0" * 8)  # a Mach-O: no launcher check
    return copy


def _two_free_prefs() -> str:
    team = lambda t: {"teamID": t, "isFreeProvisioningTeam": True}  # noqa: E731
    return plistlib.dumps({"IDEProvisioningTeamByIdentifier": {"a": [team(FREE), team("KLMNO12345")]}}).decode()


def _tv(os_version="26.1") -> TVDevice:
    return TVDevice(UDID, "Example TV", "AppleTV14,1", "Apple TV 4K", os_version, True, None)


def _graft_tvs(monkeypatch, tvs) -> None:
    """The TVs paired in Graft: the pairing index (what `resolve_tv` reads) and
    the listing with their tvOS (`paired_tvs`)."""
    from graft_ipa.appletv.records import PairedTV

    monkeypatch.setattr("graft_ipa.appletv.records.paired",
                        lambda: {t.udid: PairedTV(t.udid, "Example-Pairing", t.name) for t in tvs})
    monkeypatch.setattr("graft_ipa.appletv.listing.paired_tvs", lambda state_dir, probe=True: list(tvs))


def _cfg(tmp_path, **extra) -> Path:
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({"cache_dir": str(tmp_path / "ipas"), "state_dir": str(tmp_path / "state"),
                                    **extra}))
    return path


@pytest.fixture
def cfg_path(tmp_path: Path) -> Path:
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({"cache_dir": str(tmp_path / "ipas"), "state_dir": str(tmp_path / "state"),
                                    "xcode_tv": {"team_id": FREE}}))
    return path


@pytest.fixture
def world(tmp_path, monkeypatch):
    """Xcode 26.2 is installed, and the TV is paired in Graft."""
    copy = _xcode(tmp_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda runner: [copy])
    _graft_tvs(monkeypatch, [_tv()])
    return copy


def _run(cfg_path, tmp_path, runner, tv=UDID):
    cfg = load_config(cfg_path)
    return checklist.run_checklist(cfg, tv, runner=runner, workdir=tmp_path / "work")


def test_every_row_passes_when_everything_is_set_up(cfg_path, tmp_path, world):
    result = _run(cfg_path, tmp_path, FakeRunner())
    assert [r.key for r in result.rows] == KEYS
    assert all(r.ok and not r.waiting and r.fix is None and r.action is None for r in result.rows)
    assert [r.label for r in result.rows] == [
        "Xcode installed", "Xcode opened once", "A free Apple ID in Xcode",
        "The Apple TV paired in Graft", "The Apple TV paired in Xcode", "Xcode supports this tvOS"]
    assert result.ready and result.xcode == world and result.team_id == FREE and result.free_teams == [FREE]


def test_rows_stop_reading_after_the_first_failure_that_later_rows_need(cfg_path, tmp_path, monkeypatch):
    monkeypatch.setattr(checklist, "find_xcodes", lambda runner: [])
    _graft_tvs(monkeypatch, [_tv()])
    runner = FakeRunner()
    result = _run(cfg_path, tmp_path, runner)
    rows = {r.key: r for r in result.rows}
    assert rows["xcode"].fix == "Install Xcode from the App Store." and rows["xcode"].action == "get-xcode"
    assert not rows["xcode"].waiting
    for key in ("first-launch", "apple-id", "tv-in-xcode", "tvos-supported"):
        assert rows[key].ok is False and rows[key].waiting and rows[key].action is None, rows[key]
    assert rows["tv-in-graft"].ok and not rows["tv-in-graft"].waiting
    assert not runner.saw("xcodebuild") and not runner.saw("devicectl") and not result.ready

    # First launch failing: devicectl never runs.
    copy = _xcode(tmp_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda runner: [copy])
    runner = FakeRunner(first_launch=1)
    result = _run(cfg_path, tmp_path, runner)
    rows = {r.key: r for r in result.rows}
    assert rows["first-launch"].fix == "Open Xcode once and finish its setup."
    assert rows["first-launch"].action == "open-xcode" and not rows["first-launch"].waiting
    assert rows["tv-in-xcode"].waiting and rows["tv-in-xcode"].fix == PAIR_26 and rows["tv-in-xcode"].action is None
    assert rows["tvos-supported"].waiting and rows["tvos-supported"].fix == TVOS_WAITS
    assert rows["tvos-supported"].action is None
    assert not runner.saw("devicectl")


def test_a_runner_that_raises_is_a_failing_first_launch(cfg_path, tmp_path, world):
    class Raises(FakeRunner):
        def run(self, cmd, **kw):
            if "-checkFirstLaunchStatus" in cmd:
                raise subprocess.TimeoutExpired(cmd, 60)
            return super().run(cmd, **kw)

    result = _run(cfg_path, tmp_path, Raises())
    assert {r.key: r.ok for r in result.rows}["first-launch"] is False


def test_one_free_team_is_used_without_asking_and_is_not_written(tmp_path, world):
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({"cache_dir": str(tmp_path / "ipas"), "state_dir": str(tmp_path / "state")}))
    before = path.read_bytes()
    result = _run(path, tmp_path, FakeRunner())
    assert result.team_id == FREE and {r.key: r.ok for r in result.rows}["apple-id"]
    assert path.read_bytes() == before


def test_no_free_apple_id_and_several_free_ones(tmp_path, world):
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({"cache_dir": str(tmp_path / "ipas"), "state_dir": str(tmp_path / "state")}))
    none = _run(path, tmp_path, FakeRunner(prefs="")).rows[2]
    assert not none.ok and none.fix == "In Xcode, open Settings › Apple Accounts and add your Apple ID."
    assert none.action == "open-xcode"
    many = _run(path, tmp_path, FakeRunner(prefs=_two_free_prefs()))
    assert many.team_id is None and many.free_teams == [FREE, "KLMNO12345"]
    assert many.rows[2].fix == "Choose which free Apple ID to use." and many.rows[2].action == "choose-team"
    chosen = _run(path, tmp_path, FakeRunner(prefs=_two_free_prefs()))  # still none chosen
    assert chosen.team_id is None


def test_a_configured_team_xcode_doesn_t_list_fails_the_row_even_beside_one_free_team(tmp_path, world):
    """Xcode's only free team stands in only when none is configured
    (`test_one_free_team_is_used_without_asking_and_is_not_written`): a
    configured one Xcode doesn't list is the person's to choose again, here,
    not the build's to find out at signing."""
    result = _run(_cfg(tmp_path, xcode_tv={"team_id": "KLMNO12345"}), tmp_path, FakeRunner())
    row = {r.key: r for r in result.rows}["apple-id"]
    assert not row.ok and row.fix == "Choose which free Apple ID to use." and row.action == "choose-team"
    assert result.team_id is None and result.free_teams == [FREE] and not result.ready
    assert [r.key for r in result.rows if not r.ok] == ["apple-id"]


def test_a_chosen_team_among_several_is_used(cfg_path, tmp_path, world):
    result = _run(cfg_path, tmp_path, FakeRunner(prefs=_two_free_prefs()))
    assert result.team_id == FREE and result.rows[2].ok


def test_tv_in_xcode_fix_depends_on_the_xcode_version(cfg_path, tmp_path, monkeypatch, world):
    runner = FakeRunner(devicectl="devicectl_list.json")
    # No TV paired in Xcode: ask for another udid.
    other = "0000XXXX-XXXXXXXXXXXXXX0B"
    _graft_tvs(monkeypatch, [TVDevice(other, "Example TV 2", None, "Apple TV", "18.2.1", True, None)])
    row = _run(cfg_path, tmp_path, runner, tv=other).rows[4]
    assert row.key == "tv-in-xcode" and not row.ok and not row.waiting and row.action == "open-xcode"
    assert row.fix == PAIR_26
    new = _xcode(tmp_path / "new", version=(27, 0), sdk=(27, 0))
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [new])
    row = _run(cfg_path, tmp_path, FakeRunner(), tv=other).rows[4]
    assert row.fix == PAIR_27 and not row.waiting


@pytest.mark.parametrize("failure", ["timeout", "exit"])
def test_a_device_list_xcode_couldn_t_give_says_so_not_to_pair(cfg_path, tmp_path, world, failure):
    """devicectl timing out or failing says nothing about the pairing: the
    TV may well be paired in Xcode. The row says the list couldn't be read
    and to try again, never to pair it, and none of devicectl's own words
    (its command line holds a path under the home folder)."""
    class ListFails(FakeRunner):
        def run(self, cmd, **kw):
            if cmd[0].endswith("devicectl"):
                self.calls.append(list(cmd))
                if failure == "timeout":
                    raise subprocess.TimeoutExpired(cmd, 60)
                return subprocess.CompletedProcess(cmd, 1, "", "ERROR: The operation couldn't be completed.")
            return super().run(cmd, **kw)

    runner = ListFails()
    result = _run(cfg_path, tmp_path, runner)
    row = {r.key: r for r in result.rows}["tv-in-xcode"]
    assert runner.saw("devicectl"), "premise: devicectl ran"
    assert not row.ok and row.action is None and not row.waiting
    assert row.fix == "Graft couldn't read Xcode's device list. Try again."
    assert not result.ready


def test_tvos_not_supported_by_xcode_says_update(cfg_path, tmp_path, monkeypatch, world):
    old = _xcode(tmp_path / "old", version=(25, 4), sdk=(18, 4))
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [old])
    row = _run(cfg_path, tmp_path, FakeRunner()).rows[5]
    assert row.key == "tvos-supported" and not row.ok and not row.waiting
    assert row.fix == "Update Xcode to use this Apple TV." and row.action == "get-xcode"
    # A tvOS a minor version past the SDK, from Xcode's own listing (26.1 vs
    # SDK 26.0), is covered: only the major version counts (`choose_xcode`).
    # A major version past it isn't (`test_the_tvos_falls_back_to_grafts_record`).
    short = _xcode(tmp_path / "short", sdk=(26, 0))
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [short])
    assert _run(cfg_path, tmp_path, FakeRunner()).rows[5].ok


def test_the_tvos_falls_back_to_grafts_record(cfg_path, tmp_path, monkeypatch, world):
    _graft_tvs(monkeypatch, [_tv(os_version="27.0")])
    # Xcode doesn't list the TV (no devices), so Graft's 27.0 against SDK 26.2 fails.
    nothing = FakeRunner()
    original = nothing.run

    def run(cmd, **kw):
        done = original(cmd, **kw)
        if cmd[0].endswith("devicectl"):
            Path(cmd[-1]).write_text('{"result": {"devices": []}}')
        return done

    nothing.run = run
    rows = {r.key: r for r in _run(cfg_path, tmp_path, nothing).rows}
    assert not rows["tv-in-xcode"].ok and not rows["tvos-supported"].ok


def test_tv_in_graft(cfg_path, tmp_path, monkeypatch, world):
    _graft_tvs(monkeypatch, [])
    row = _run(cfg_path, tmp_path, FakeRunner(), tv=None).rows[3]
    assert row.key == "tv-in-graft" and not row.ok and not row.waiting
    assert row.action == "add-apple-tv" and row.fix == ADD_TV


def test_ready_needs_all_six_rows(cfg_path, tmp_path, monkeypatch, world):
    assert _run(cfg_path, tmp_path, FakeRunner()).ready
    _graft_tvs(monkeypatch, [])
    assert not _run(cfg_path, tmp_path, FakeRunner()).ready
    assert not _run(cfg_path, tmp_path, FakeRunner(first_launch=1)).ready


def test_every_check_is_a_read(cfg_path, tmp_path, world):
    runner = FakeRunner()
    _run(cfg_path, tmp_path, runner)
    argv = [part for call in runner.calls for part in call]
    assert argv and not any(p == "-runFirstLaunch" or p.startswith("-allowProvisioning") or p == "install"
                            or "xcode-select" in p for p in argv)


OTHER = "0000XXXX-XXXXXXXXXXXXXX0B"


def _tv2() -> TVDevice:
    return TVDevice(OTHER, "Example TV 2", "AppleTV14,1", "Apple TV 4K", "18.2.1", True, None)


def test_the_default_tv_is_the_target_without_device(tmp_path, monkeypatch, world):
    # Two TVs paired in Graft; the default is the one Xcode doesn't have paired.
    _graft_tvs(monkeypatch, [_tv(), _tv2()])
    path = _cfg(tmp_path, default_tv_udid=OTHER)
    rows = {r.key: r for r in _run(path, tmp_path, FakeRunner(), tv=None).rows}
    assert rows["tv-in-graft"].ok and not rows["tv-in-xcode"].ok
    # --device overrides the default.
    path = _cfg(tmp_path, default_tv_udid=OTHER)
    rows = {r.key: r for r in _run(path, tmp_path, FakeRunner(), tv=UDID).rows}
    assert rows["tv-in-xcode"].ok and rows["tv-in-graft"].ok


def test_several_tvs_and_no_default_ask_for_a_default(tmp_path, monkeypatch, world):
    _graft_tvs(monkeypatch, [_tv(), _tv2()])
    result = _run(_cfg(tmp_path), tmp_path, FakeRunner(), tv=None)
    rows = {r.key: r for r in result.rows}
    assert rows["tv-in-graft"].fix == "Choose a Default Apple TV in Settings › Apple TV."
    assert rows["tv-in-graft"].action is None and not rows["tv-in-graft"].ok and not rows["tv-in-graft"].waiting
    assert rows["tv-in-xcode"].waiting and rows["tv-in-xcode"].fix == PAIR_26 and rows["tv-in-xcode"].action is None
    assert rows["tvos-supported"].waiting and rows["tvos-supported"].fix == TVOS_WAITS
    assert not result.ready


def test_a_device_that_is_not_paired_in_graft_fails_the_graft_row(cfg_path, tmp_path, monkeypatch, world):
    row = _run(cfg_path, tmp_path, FakeRunner(), tv="0000XXXX-XXXXXXXXXXXXXX0Z").rows[3]
    assert row.key == "tv-in-graft" and not row.ok and not row.waiting and row.action == "add-apple-tv"
    assert row.fix == ADD_TV


def test_no_tv_paired_in_graft_runs_no_devicectl(cfg_path, tmp_path, monkeypatch, world):
    """With no TV to look for, Xcode's device list isn't read: the rows under
    the tv-in-graft row wait on it, and each still says what to do."""
    _graft_tvs(monkeypatch, [])
    runner = FakeRunner()
    result = _run(cfg_path, tmp_path, runner, tv=None)
    rows = {r.key: r for r in result.rows}
    assert not runner.saw("devicectl")
    assert runner.saw("-checkFirstLaunchStatus"), "premise: the rows before it were read"
    for key in ("tv-in-xcode", "tvos-supported"):
        assert not rows[key].ok and rows[key].waiting and rows[key].fix and rows[key].action is None
    assert rows["tv-in-graft"].action == "add-apple-tv" and rows["tv-in-graft"].fix == ADD_TV
    assert rows["first-launch"].ok and rows["apple-id"].ok


def test_udids_match_whatever_their_case(cfg_path, tmp_path, monkeypatch, world):
    """Graft's record and Xcode's list may spell a UDID in different cases, as the
    build and the registry allow (`casefold`): Xcode's listing still counts, its
    pairing and its tvOS (26.1 here, which the SDK covers, where Graft's record says
    27.0, which it doesn't)."""
    lower = UDID.lower()
    _graft_tvs(monkeypatch, [TVDevice(lower, "Example TV", "AppleTV14,1", "Apple TV 4K", "27.0", True, None)])
    rows = {r.key: r for r in _run(cfg_path, tmp_path, FakeRunner(), tv=lower).rows}
    assert rows["tv-in-graft"].ok
    assert rows["tv-in-xcode"].ok, rows["tv-in-xcode"]
    assert rows["tvos-supported"].ok, rows["tvos-supported"]


# ---------- A new user's setup (spec §5.2's 2026-12-18 amendment, §11.6) ----------


def test_the_rows_go_top_to_bottom(cfg_path, tmp_path, world):
    """Pairing in Graft comes before Xcode's pairing, because Graft checks
    Xcode's pairing for the TV paired in Graft: no row waits on a row below
    it."""
    assert list(checklist.LABELS) == KEYS
    assert [r.key for r in _run(cfg_path, tmp_path, FakeRunner()).rows] == KEYS


@pytest.mark.parametrize(("version", "pair"), [((26, 2), PAIR_26), ((27, 0), PAIR_27)])
def test_with_no_tv_in_graft_xcode_s_pairing_rows_wait_and_say_what_to_do(
        cfg_path, tmp_path, monkeypatch, world, version, pair):
    copy = _xcode(tmp_path / "x", version=version, sdk=version)
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [copy])
    _graft_tvs(monkeypatch, [])
    rows = {r.key: r for r in _run(cfg_path, tmp_path, FakeRunner(), tv=None).rows}
    graft = rows["tv-in-graft"]
    assert (graft.ok, graft.waiting, graft.fix, graft.action) == (False, False, ADD_TV, "add-apple-tv")
    xcode = rows["tv-in-xcode"]
    assert (xcode.ok, xcode.waiting, xcode.fix, xcode.action) == (False, True, pair, None)
    tvos = rows["tvos-supported"]
    assert (tvos.ok, tvos.waiting, tvos.fix, tvos.action) == (False, True, TVOS_WAITS, None)
    assert all(rows[k].ok and not rows[k].waiting for k in ("xcode", "first-launch", "apple-id"))


def test_with_no_xcode_its_rows_wait_and_keep_their_fixes(cfg_path, tmp_path, monkeypatch):
    monkeypatch.setattr(checklist, "find_xcodes", lambda runner: [])
    _graft_tvs(monkeypatch, [])
    runner = FakeRunner()
    rows = {r.key: r for r in _run(cfg_path, tmp_path, runner, tv=None).rows}
    assert (rows["xcode"].ok, rows["xcode"].waiting) == (False, False)
    assert (rows["first-launch"].waiting, rows["first-launch"].fix, rows["first-launch"].action) == (
        True, checklist.FIX_OPEN_XCODE, None)
    assert (rows["apple-id"].waiting, rows["apple-id"].fix, rows["apple-id"].action) == (
        True, checklist.FIX_ADD_ID, None)
    assert (rows["tv-in-graft"].waiting, rows["tv-in-graft"].fix) == (False, ADD_TV)
    # The App Store has the newest Xcode: its pairing words.
    assert (rows["tv-in-xcode"].waiting, rows["tv-in-xcode"].fix) == (True, PAIR_27)
    assert (rows["tvos-supported"].waiting, rows["tvos-supported"].fix) == (True, TVOS_WAITS)
    assert not runner.calls, "nothing to read without Xcode"


@pytest.mark.parametrize("state", ["no-xcode", "first-launch", "several-tvs-no-default"])
def test_a_waiting_tvos_row_never_asks_for_a_pairing_that_is_done(cfg_path, tmp_path, monkeypatch, state):
    """The tvos-supported row also waits on Xcode, on its first launch, and on
    a Default Apple TV among several, while the Apple TV is already paired in
    Graft: its words point at the rows above, never at a pairing that's
    done."""
    copy = _xcode(tmp_path / "x")
    monkeypatch.setattr(checklist, "find_xcodes", lambda runner: [] if state == "no-xcode" else [copy])
    _graft_tvs(monkeypatch, [_tv(), _tv2()] if state == "several-tvs-no-default" else [_tv()])
    runner = FakeRunner(first_launch=1 if state == "first-launch" else 0)
    rows = {r.key: r for r in _run(cfg_path, tmp_path, runner, tv=None).rows}
    if state == "several-tvs-no-default":
        assert rows["tv-in-graft"].fix == checklist.FIX_DEFAULT_TV, "premise: both TVs are paired, none the default"
    else:
        assert rows["tv-in-graft"].ok, "premise: the Apple TV is paired in Graft"
    tvos = rows["tvos-supported"]
    assert (tvos.ok, tvos.waiting, tvos.fix, tvos.action) == (False, True, TVOS_WAITS, None)
    assert "paired" not in tvos.fix, tvos.fix


def test_the_fix_words(world):
    assert checklist.FIX_ADD_TV == ADD_TV
    assert checklist.FIX_PAIR_26 == PAIR_26
    assert checklist.FIX_PAIR_27 == PAIR_27
    assert checklist.FIX_TVOS_WAITS == TVOS_WAITS


def _devicectl_fails(failure="exit"):
    class ListFails(FakeRunner):
        def run(self, cmd, **kw):
            if cmd[0].endswith("devicectl"):
                self.calls.append(list(cmd))
                return subprocess.CompletedProcess(cmd, 1, "", "ERROR")
            return super().run(cmd, **kw)
    return ListFails()


def test_a_failing_checked_row_is_never_waiting_and_a_waiting_row_waits_on_one_above(
        cfg_path, tmp_path, monkeypatch, world):
    """Every way a row can fail: a row that was checked and failed isn't
    waiting, a waiting row says what to do with no action, and the first row
    that isn't ok is never a waiting one: it's the row to do first."""
    old = _xcode(tmp_path / "old", version=(25, 4), sdk=(18, 4))
    other = "0000XXXX-XXXXXXXXXXXXXX0B"

    def setup(xcodes=None, tvs=None):
        monkeypatch.setattr(checklist, "find_xcodes", lambda r: [world] if xcodes is None else xcodes)
        _graft_tvs(monkeypatch, [_tv()] if tvs is None else tvs)

    cases = {
        "no xcode": (lambda: setup(xcodes=[]), FakeRunner(), UDID, "xcode"),
        "first launch": (setup, FakeRunner(first_launch=1), UDID, "first-launch"),
        "no apple id": (setup, FakeRunner(prefs=""), UDID, "apple-id"),
        "no tv in graft": (lambda: setup(tvs=[]), FakeRunner(), None, "tv-in-graft"),
        "several tvs": (lambda: setup(tvs=[_tv(), _tv2()]), FakeRunner(), None, "tv-in-graft"),
        "not paired in xcode": (lambda: setup(tvs=[_tv2()]), FakeRunner(), other, "tv-in-xcode"),
        "list failed": (setup, _devicectl_fails(), UDID, "tv-in-xcode"),
        "old xcode": (lambda: setup(xcodes=[old]), FakeRunner(), UDID, "tvos-supported"),
    }
    for name, (arrange, runner, tv, failing) in cases.items():
        arrange()
        rows = _run(_cfg(tmp_path), tmp_path, runner, tv=tv).rows
        by_key = {r.key: r for r in rows}
        assert not by_key[failing].ok and not by_key[failing].waiting, (name, by_key[failing])
        first = next(r for r in rows if not r.ok)
        assert not first.waiting, (name, first)
        for row in rows:
            if row.waiting:
                assert not row.ok and row.fix and row.action is None, (name, row)
            if row.ok:
                assert not row.waiting, (name, row)
