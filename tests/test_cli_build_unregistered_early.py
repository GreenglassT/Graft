"""An auto-profile Sideload build to a device App Store Connect doesn't have
stops before stage 2, as `--lc-install` does (`signer.target_profile_udids`).

It was caught only at stage 4, when the profile was made, after the IPA had
been acquired and the tweaks injected. `_build_one` runs for real here;
stubbed: the preflight, the device choice, the acquire (raising, so a build
that reaches it is told apart from one stopped before it), and App Store
Connect's device list (`setup_portal.refresh_registered_devices`).
"""

from __future__ import annotations

import json
import plistlib
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import setup_portal
from graft_ipa.build_log import BuildLog
from graft_ipa.config import AppConfig, AppStoreConnectConfig, Config, CyanOptions, SigningConfig
from graft_ipa.errors import DeviceNotRegisteredError, GraftError, IPANotFoundError
from graft_ipa.json_output import JsonEmitter

SAVED = "PLACEHOLDER-SAVED-PHONE"
NEW = "PLACEHOLDER-NEW-PHONE"


def _config(tmp_path: Path, *, delivery: str = "sideload", auto_profile: bool = True) -> Config:
    profile = tmp_path / "profile"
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
            tweaks=[], cyan=CyanOptions(), delivery=delivery, auto_profile=auto_profile,
        )},
        app_store_connect=AppStoreConnectConfig(
            key_id="KEY", issuer_id="ISSUER", key_file=tmp_path / "key.p8",
            device_udids=[SAVED], profile_cache_dir=tmp_path / "profiles",
        ),
    )


def _build(tmp_path: Path, capsys, *, registered: list[str], target: str = NEW,
           dry_run: bool = False, **config) -> tuple[dict, type, MagicMock, MagicMock]:
    cfg = _config(tmp_path, **config)
    refresh = MagicMock(return_value=registered)
    acquire = MagicMock(side_effect=IPANotFoundError("no IPA found for example"))
    with patch.object(cli_mod, "run_all_checks", return_value=[]), \
         patch.object(cli_mod, "resolve_target",
                      MagicMock(return_value=cli_mod.Target(target, "iPad", "usb"))), \
         patch.object(cli_mod, "acquire_ipa", acquire), \
         patch.object(setup_portal, "refresh_registered_devices", refresh), \
         pytest.raises(GraftError) as failed:
        cli_mod._build_one(
            cfg=cfg, log=BuildLog(tmp_path / "log.sqlite"), app_name="example",
            dry_run=dry_run, skip_install=False, skip_decrypt_check=True,
            verbose=False, device=None, emitter=JsonEmitter(),
        )
    events = [json.loads(line) for line in capsys.readouterr().out.splitlines()
              if line.startswith("{")]
    (end,) = [e for e in events if e["type"] == "build-end"]
    return end, type(failed.value), refresh, acquire


def test_an_unregistered_device_stops_the_build_before_stage_2(tmp_path: Path, capsys) -> None:
    end, raised, refresh, acquire = _build(tmp_path, capsys, registered=[SAVED])

    assert raised is DeviceNotRegisteredError
    assert "isn't registered in your developer account" in end["error"]
    refresh.assert_called_once()
    acquire.assert_not_called()


def test_a_device_registered_since_the_last_save_builds_and_says_so(tmp_path: Path, capsys) -> None:
    _end, raised, refresh, acquire = _build(tmp_path, capsys, registered=[SAVED, NEW])

    assert raised is IPANotFoundError, "past the check, to stage 2"
    refresh.assert_called_once()
    acquire.assert_called_once()


def test_a_device_in_the_saved_list_asks_app_store_connect_nothing(tmp_path: Path, capsys) -> None:
    _end, raised, refresh, _acquire = _build(tmp_path, capsys, registered=[SAVED], target=SAVED)

    assert raised is IPANotFoundError
    refresh.assert_not_called()


@pytest.mark.parametrize("config", [{"auto_profile": False}, {"delivery": "livecontainer"}])
def test_only_an_auto_profile_sideload_build_is_checked(tmp_path: Path, capsys, config) -> None:
    _end, raised, refresh, _acquire = _build(tmp_path, capsys, registered=[SAVED], **config)

    assert raised is IPANotFoundError
    refresh.assert_not_called()


def test_a_dry_run_asks_app_store_connect_nothing(tmp_path: Path, capsys) -> None:
    """A dry run changes nothing, and the re-read saves the list."""
    _end, raised, refresh, _acquire = _build(tmp_path, capsys, registered=[SAVED], dry_run=True)

    assert raised is IPANotFoundError
    refresh.assert_not_called()


def test_an_apps_own_profile_comes_first_so_app_store_connect_isnt_asked(tmp_path: Path, capsys) -> None:
    """`profile:` beside `auto_profile`: the app's own profile signs it
    (`signer.plan_profile_for_app`), so the device check that belongs to an
    automatic profile isn't made. It stopped a working build when App
    Store Connect couldn't be reached, and rewrote config.yaml when it could."""
    import dataclasses

    own = tmp_path / "own.mobileprovision"
    own.write_bytes(b"x")
    cfg = _config(tmp_path)
    cfg.apps["example"] = dataclasses.replace(cfg.apps["example"], profile_override=own)
    refresh = MagicMock(side_effect=AssertionError("asked App Store Connect"))
    acquire = MagicMock(side_effect=IPANotFoundError("no IPA found for example"))
    with patch.object(cli_mod, "run_all_checks", return_value=[]), \
         patch.object(cli_mod, "resolve_target",
                      MagicMock(return_value=cli_mod.Target(NEW, "iPad", "usb"))), \
         patch.object(cli_mod, "acquire_ipa", acquire), \
         patch.object(setup_portal, "refresh_registered_devices", refresh), \
         pytest.raises(GraftError) as failed:
        cli_mod._build_one(
            cfg=cfg, log=BuildLog(tmp_path / "log.sqlite"), app_name="example",
            dry_run=False, skip_install=False, skip_decrypt_check=True,
            verbose=False, device=None, emitter=JsonEmitter(),
        )

    assert failed.type is IPANotFoundError, "past the check, to stage 2"
    refresh.assert_not_called()


def test_an_auto_profile_that_cant_be_planned_asks_nothing(tmp_path: Path, capsys) -> None:
    """No device known to make it for: pre-flight's to say, not this check's."""
    import dataclasses

    cfg = _config(tmp_path)
    cfg.app_store_connect = dataclasses.replace(cfg.app_store_connect, device_udids=[])
    assert cli_mod._signs_with_auto_profile(cfg, cfg.apps["example"]) is False
