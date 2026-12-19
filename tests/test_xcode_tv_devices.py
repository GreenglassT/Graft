"""Whether an Apple TV still has an app, asked of Xcode's device tool
(`xcode_devices.tv_has_app`, spec §5.6's "An app the person deleted from the
TV"). Placeholders and a fake runner only: nothing here runs devicectl or
reaches a TV."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

from graft_ipa.xcode_tv import xcode_devices
from graft_ipa.xcode_tv.xcode import XcodeCopy
from graft_ipa.xcode_tv.xcode_devices import tv_has_app

TV = "0000XXXX-XXXXXXXXXXXXXX0A"
APP_ID = "com.example.app.ABCDE12345"


class FakeRunner:
    """devicectl's stand-in: writes `answer` (a JSON value, or raw text) to the
    file `--json-output` names, then exits `code`; or raises `raises`."""

    def __init__(self, answer=None, *, code: int = 0, raises: BaseException | None = None) -> None:
        self.calls: list[list[str]] = []
        self.kwargs: list[dict] = []
        self.answer, self.code, self.raises = answer, code, raises
        self.out: Path | None = None

    def run(self, cmd, *, env=None, cwd=None, timeout=600):
        self.calls.append(list(cmd))
        self.kwargs.append({"env": env, "cwd": cwd, "timeout": timeout})
        self.out = Path(cmd[cmd.index("--json-output") + 1])
        assert self.out.exists(), "the file is made before devicectl runs"
        if self.raises is not None:
            raise self.raises
        if self.answer is not None:
            text = self.answer if isinstance(self.answer, str) else json.dumps(self.answer)
            self.out.write_text(text, "utf-8")
        return subprocess.CompletedProcess(cmd, self.code, "", "Error: the device isn't paired\n" if self.code else "")


def _copy(tmp_path: Path) -> XcodeCopy:
    return XcodeCopy(app=tmp_path / "Xcode.app", version=(26, 2), build="17C52", tvos_sdk=(26, 2))


def _apps(*bundle_ids: str) -> dict:
    """devicectl's `device info apps --json-output` shape, with these apps."""
    return {
        "info": {"arguments": ["devicectl", "device", "info", "apps"], "outcome": "success"},
        "result": {"apps": [{"appClip": False, "builtByDeveloper": True, "bundleIdentifier": b,
                             "name": "Example", "url": f"file:///private/var/containers/Bundle/Application/{b}/"}
                            for b in bundle_ids],
                   "defaultAppsIncluded": False, "deviceIdentifier": "00000000-0000-0000-0000-000000000000",
                   "hiddenAppsIncluded": False, "internalAppsIncluded": False, "matchingBundleIdentifier": APP_ID,
                   "removableAppsIncluded": True},
    }


@pytest.fixture
def matching(monkeypatch):
    """CoreDevice is the version the copy's devicectl expects."""
    monkeypatch.setattr(xcode_devices, "coredevice_matches", lambda copy, **kw: True)


def _ask(tmp_path: Path, runner: FakeRunner, bundle_id: str = APP_ID, **kw) -> bool | None:
    return tv_has_app(_copy(tmp_path), runner, tmp_path / "work", udid=TV, bundle_id=bundle_id, **kw)


def test_a_listed_app_is_on_the_tv(tmp_path, matching) -> None:
    assert _ask(tmp_path, FakeRunner(_apps(APP_ID))) is True


def test_the_bundle_id_matches_whatever_its_case(tmp_path, matching) -> None:
    assert _ask(tmp_path, FakeRunner(_apps(APP_ID.upper()))) is True


def test_no_apps_is_not_on_the_tv(tmp_path, matching) -> None:
    assert _ask(tmp_path, FakeRunner(_apps())) is False


def test_another_bundle_id_only_is_not_on_the_tv(tmp_path, matching) -> None:
    # The app's own ID without the team (the developer's real app) isn't Graft's.
    assert _ask(tmp_path, FakeRunner(_apps("com.example.app", "com.example.other.ABCDE12345"))) is False


def test_the_exact_argv_env_and_timeout(tmp_path, matching) -> None:
    runner = FakeRunner(_apps(APP_ID))
    copy = _copy(tmp_path)
    assert tv_has_app(copy, runner, tmp_path / "work", udid=TV, bundle_id=APP_ID) is True
    assert len(runner.calls) == 1
    out = runner.out
    assert out is not None and out.parent == tmp_path / "work"
    assert runner.calls[0] == [str(copy.devicectl), "device", "info", "apps", "--device", TV,
                               "--bundle-id", APP_ID, "--json-output", str(out)]
    assert runner.kwargs[0]["env"] == {"DEVELOPER_DIR": str(copy.developer_dir)}
    assert runner.kwargs[0]["timeout"] == 60


@pytest.mark.parametrize("runner", [
    FakeRunner(_apps(APP_ID), code=1),
    FakeRunner(None, code=1),
    FakeRunner(raises=OSError("no such file")),
    FakeRunner(raises=PermissionError("refused")),
    FakeRunner(raises=subprocess.TimeoutExpired("devicectl", 60)),
    FakeRunner("{nope"),
    FakeRunner(""),
    FakeRunner(None),
    FakeRunner({"result": {}}),
    FakeRunner({"result": {"apps": "com.example.app.ABCDE12345"}}),
    FakeRunner([]),
], ids=["exit-1-with-json", "exit-1", "oserror", "refused", "timeout", "garbage", "empty", "no-file-written",
        "no-apps-key", "apps-not-a-list", "not-an-object"])
def test_it_cant_tell_when_devicectl_fails_or_its_answer_doesnt_read(tmp_path, matching, runner) -> None:
    assert _ask(tmp_path, runner) is None


def test_a_missing_launcher_never_runs_devicectl(tmp_path) -> None:
    """Its launcher would run Xcode's first-launch setup, which needs an
    administrator: no answer, and nothing run."""
    runner = FakeRunner(_apps(APP_ID))
    # No launcher exists under the fake copy, so the real check reports a mismatch.
    assert _ask(tmp_path, runner, coredevice_plist=tmp_path / "none.plist") is None
    assert runner.calls == []


def _launcher(tmp_path: Path, expected: str, installed: str) -> Path:
    """A devicectl launcher script expecting CoreDevice `expected`, and the
    plist of an installed CoreDevice `installed`."""
    import plistlib

    copy = _copy(tmp_path)
    copy.devicectl.parent.mkdir(parents=True, exist_ok=True)
    copy.devicectl.write_text(f'#!/bin/sh\nEXPECTED_VERSION="{expected}"\nexec true\n')
    plist = tmp_path / "CoreDevice.plist"
    plist.write_bytes(plistlib.dumps({"CFBundleVersion": installed}))
    return plist


def test_a_coredevice_version_mismatch_never_runs_devicectl(tmp_path) -> None:
    runner = FakeRunner(_apps(APP_ID))
    assert _ask(tmp_path, runner, coredevice_plist=_launcher(tmp_path, "444.1", "443.9")) is None
    assert runner.calls == []


def test_a_matching_coredevice_version_runs_devicectl(tmp_path) -> None:
    runner = FakeRunner(_apps(APP_ID))
    assert _ask(tmp_path, runner, coredevice_plist=_launcher(tmp_path, "444.1", "444.1")) is True
    assert len(runner.calls) == 1


@pytest.mark.parametrize("runner", [
    FakeRunner(_apps(APP_ID)), FakeRunner(_apps()), FakeRunner("{nope"), FakeRunner(_apps(APP_ID), code=1),
    FakeRunner(raises=OSError("gone")),
], ids=["listed", "not-listed", "garbage", "exit-1", "oserror"])
def test_the_temp_file_is_gone_afterward(tmp_path, matching, runner) -> None:
    _ask(tmp_path, runner)
    assert runner.out is not None and not runner.out.exists()
    assert list((tmp_path / "work").iterdir()) == []
