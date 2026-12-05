"""A Sideload build for a device whose iOS is older than the app needs stops
after stage 2, before cyan runs, and says so in one sentence (`min_ios`).

Before 2.4.2 the build ran cyan, signed, and was refused by installd at
stage 5 with its own text and a staging path. `_build_one` runs for real here,
and so do the check and the read. Stubbed: the preflight, the device choice,
cyan (raising, so a build that reaches it is told apart from one refused
before it), and the device, a stand-in lockdown session that says its iOS.
"""

from __future__ import annotations

import asyncio
import json
import plistlib
import zipfile
from pathlib import Path
from unittest.mock import MagicMock, patch

import pymobiledevice3.lockdown as pmd_lockdown
import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import update_run
from graft_ipa.build_log import BuildLog
from graft_ipa.config import AppConfig, Config, CyanOptions, SigningConfig
from graft_ipa.errors import CyanError, DeviceIOSTooOldError, GraftError
from graft_ipa.ipa_cache import CachedIPA
from graft_ipa.json_output import JsonEmitter

UDID = "PLACEHOLDER-PHONE-ONE"
TOO_OLD = "Example needs iOS 17.0; iPad mini has iOS 16.7."


def _ipa(path: Path, minimum: str | None) -> Path:
    info = {"CFBundleIdentifier": "com.example.app", "CFBundleShortVersionString": "2.0",
            "CFBundleExecutable": "App"}
    if minimum is not None:
        info["MinimumOSVersion"] = minimum
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/App.app/Info.plist", plistlib.dumps(info))
        zf.writestr("Payload/App.app/App", b"\x00")
    return path


def _config(tmp_path: Path, delivery: str) -> Config:
    profile = tmp_path / "profile"
    # Ad hoc (get-task-allow false): no Developer Mode read, which isn't this
    # test's subject and would open a session of its own.
    profile.write_bytes(plistlib.dumps({"Name": "Example", "TeamIdentifier": ["ABCDE12345"],
                                        "Entitlements": {"get-task-allow": False}}))
    return Config(
        path=tmp_path / "config.yaml",
        signing=SigningConfig(cert=tmp_path / "cert.p12", cert_password_env="X",
                              profile=profile, team_id="ABCDE12345"),
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built",
        tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={"example": AppConfig(
            name="example", bundle_id="com.example.app", preferred_version="latest",
            tweaks=[], cyan=CyanOptions(display_name="Example"), delivery=delivery,
        )},
    )


class _Session:
    def __init__(self, version: str | None) -> None:
        self.all_values = {"ProductVersion": version}

    async def close(self) -> None:
        pass


def _build(
    tmp_path: Path, capsys, *, delivery: str = "sideload", ios: str | None = "16.7",
    minimum: str | None = "17.0", dry_run: bool = False, outcome: update_run.Built | None = None,
) -> tuple[dict, type, MagicMock, list]:
    cfg = _config(tmp_path, delivery)
    ipa = _ipa(cfg.cache_dir / "com.example.app_2.0.ipa", minimum)
    opened: list = []

    async def create_using_usbmux(serial=None, **kwargs):
        opened.append((serial, kwargs))
        await asyncio.sleep(0)
        return _Session(ios)

    cyan = MagicMock(side_effect=CyanError("cyan reached"))
    with patch.object(cli_mod, "run_all_checks", return_value=[]), \
         patch.object(cli_mod, "resolve_target",
                      MagicMock(return_value=cli_mod.Target(UDID, "iPad mini", "usb"))), \
         patch.object(cli_mod, "acquire_ipa",
                      MagicMock(return_value=CachedIPA(ipa, "com.example.app", "2.0"))), \
         patch.object(cli_mod, "_check_lc_target_early", MagicMock()), \
         patch.object(cli_mod, "run_cyan", cyan), \
         patch.object(pmd_lockdown, "create_using_usbmux", create_using_usbmux), \
         pytest.raises(GraftError) as failed:
        cli_mod._build_one(
            cfg=cfg, log=BuildLog(tmp_path / "log.sqlite"), app_name="example",
            dry_run=dry_run, skip_install=False, skip_decrypt_check=True,
            verbose=False, device=None, emitter=JsonEmitter(), outcome=outcome,
        )
    events = [json.loads(line) for line in capsys.readouterr().out.splitlines()
              if line.startswith("{")]
    (end,) = [e for e in events if e["type"] == "build-end"]
    return end, type(failed.value), cyan, opened


def test_a_device_below_the_apps_minimum_stops_the_build_before_cyan(tmp_path: Path, capsys) -> None:
    end, raised, cyan, opened = _build(tmp_path, capsys)

    assert raised is DeviceIOSTooOldError
    assert end["ok"] is False
    assert TOO_OLD in end["error"]
    cyan.assert_not_called()
    assert opened == [(UDID, {"autopair": False})]


def _stop(tmp_path: Path, emitter: JsonEmitter | None) -> GraftError:
    """The stop `_build` makes, with or without an app reading (`emitter`)."""
    cfg = _config(tmp_path, "sideload")
    ipa = _ipa(cfg.cache_dir / "com.example.app_2.0.ipa", "17.0")

    async def create_using_usbmux(serial=None, **kwargs):
        await asyncio.sleep(0)
        return _Session("16.7")

    with patch.object(cli_mod, "run_all_checks", return_value=[]), \
         patch.object(cli_mod, "resolve_target",
                      MagicMock(return_value=cli_mod.Target(UDID, "iPad mini", "usb"))), \
         patch.object(cli_mod, "acquire_ipa",
                      MagicMock(return_value=CachedIPA(ipa, "com.example.app", "2.0"))), \
         patch.object(cli_mod, "_check_lc_target_early", MagicMock()), \
         patch.object(cli_mod, "run_cyan", MagicMock(side_effect=CyanError("cyan reached"))), \
         patch.object(pmd_lockdown, "create_using_usbmux", create_using_usbmux), \
         pytest.raises(DeviceIOSTooOldError) as failed:
        cli_mod._build_one(
            cfg=cfg, log=BuildLog(tmp_path / "log.sqlite"), app_name="example",
            dry_run=False, skip_install=False, skip_decrypt_check=True,
            verbose=False, device=None, emitter=emitter, outcome=None,
        )
    return failed.value


def test_terminal_s_hint_names_commands_and_the_app_s_its_buttons(tmp_path: Path, capsys) -> None:
    (tmp_path / "app").mkdir()
    (tmp_path / "terminal").mkdir()
    for_app = _stop(tmp_path / "app", JsonEmitter())
    for_terminal = _stop(tmp_path / "terminal", None)

    assert "Edit App › Advanced" in (for_app.hint or "") and "--" not in (for_app.hint or "")
    assert "graft --set-app-options --app example --minimum-ios" in (for_terminal.hint or "")


def test_a_dry_run_says_so_too(tmp_path: Path, capsys) -> None:
    _end, raised, cyan, _ = _build(tmp_path, capsys, dry_run=True)

    assert raised is DeviceIOSTooOldError
    cyan.assert_not_called()


@pytest.mark.parametrize(("ios", "minimum"), [("17.0", "17.0"), ("26.1", "17.0"),
                                              (None, "17.0"), ("16.7", None)])
def test_at_or_above_the_minimum_or_unknown_builds(tmp_path: Path, capsys, ios, minimum) -> None:
    _end, raised, cyan, _ = _build(tmp_path, capsys, ios=ios, minimum=minimum)

    assert raised is CyanError
    cyan.assert_called_once()


def test_a_livecontainer_build_isnt_checked(tmp_path: Path, capsys) -> None:
    """LiveContainer never reads the app's minimum."""
    _end, raised, _cyan, opened = _build(tmp_path, capsys, delivery="livecontainer", dry_run=True)

    assert raised is CyanError
    assert opened == []


def test_under_update_the_refusal_is_that_devices_alone(tmp_path: Path, capsys) -> None:
    """`--update` goes on to the app's next device (`Built.target_refused`)."""
    built = update_run.Built()
    _end, raised, _cyan, _ = _build(tmp_path, capsys, outcome=built)

    assert raised is DeviceIOSTooOldError
    assert built.target_refused is True
