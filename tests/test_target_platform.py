"""Targets per platform (spec §2.4): a tvOS app's builds go to a paired Apple
TV (the default TV, else the only one), an iOS app's to an iPhone or iPad
on usbmux, each filtered before the default or the only device is chosen.
Nothing is browsed: a paired TV counts, as a locked phone on usbmux does."""

from __future__ import annotations

import plistlib
from pathlib import Path
from unittest.mock import patch

import pytest
import yaml

from graft_ipa import installer
from graft_ipa.appletv import records
from graft_ipa.config import AppConfig, CyanOptions, load_config
from graft_ipa.errors import (
    DeviceNotConnectedError,
    InstallError,
    NoDeviceConnectedError,
    SeveralDevicesError,
)

TV = "0000XXXX-XXXXXXXXXXXXXX0A"
TV2 = "0000XXXX-XXXXXXXXXXXXXX0B"
PHONE = "0000XXXX-XXXXXXXXXXXXXX01"


def _app(platform: str) -> AppConfig:
    return AppConfig(name="example", bundle_id="com.example.app", preferred_version="latest",
                     tweaks=[], cyan=CyanOptions(), platform=platform)


def _pair(udid: str, name: str, ident: str) -> None:
    records.ensure_folder()
    records.record_path(ident).write_bytes(plistlib.dumps({"peer_alt_irk": b"I" * 16}))
    records.remember(udid, ident, name)


def _usbmux(*udids: str):
    return patch.object(installer, "list_connected_devices_with_transport",
                        return_value=[(u, "usb") for u in udids])


def _set(config: Path, **values) -> None:
    raw = yaml.safe_load(config.read_text())
    raw.update(values)
    config.write_text(yaml.safe_dump(raw))


def test_a_tvos_app_goes_to_the_only_paired_tv_whatever_usbmux_says(temp_config_env: Path) -> None:
    _pair(TV, "Example TV", "P-1")
    with _usbmux(PHONE):
        target = installer.resolve_target(load_config(temp_config_env), _app("tvos"))
    assert (target.udid, target.name, target.transport, target.platform) == (
        TV, "Example TV", "network", "tvos")


def test_an_ios_app_never_goes_to_a_tv(temp_config_env: Path) -> None:
    _pair(TV, "Example TV", "P-1")
    with _usbmux(PHONE):
        target = installer.resolve_target(load_config(temp_config_env), _app("ios"))
    assert (target.udid, target.platform) == (PHONE, "ios")


def test_the_default_tv_is_chosen_from_several(temp_config_env: Path) -> None:
    _pair(TV, "Example TV", "P-1")
    _pair(TV2, "Example TV 2", "P-2")
    _set(temp_config_env, default_tv_udid=TV2.lower())
    with _usbmux():
        target = installer.resolve_target(load_config(temp_config_env), _app("tvos"))
    assert target.udid == TV2


def test_the_ios_default_never_chooses_a_tv(temp_config_env: Path) -> None:
    _pair(TV, "Example TV", "P-1")
    _pair(TV2, "Example TV 2", "P-2")
    _set(temp_config_env, default_device_udid=TV)
    with _usbmux(), pytest.raises(SeveralDevicesError):
        installer.resolve_target(load_config(temp_config_env), _app("tvos"))


def test_several_tvs_and_no_default_asks_for_one(temp_config_env: Path) -> None:
    _pair(TV, "Example TV", "P-1")
    _pair(TV2, "Example TV 2", "P-2")
    with _usbmux(), pytest.raises(SeveralDevicesError) as e:
        installer.resolve_target(load_config(temp_config_env), _app("tvos"))
    assert "default Apple TV" in (e.value.hint or "")


def test_no_tv_paired_says_how_to_pair_one(temp_config_env: Path) -> None:
    with _usbmux(PHONE), pytest.raises(NoDeviceConnectedError) as e:
        installer.resolve_target(load_config(temp_config_env), _app("tvos"))
    assert e.value.message == "no Apple TV is paired with this Mac"
    # Pairing is in Graft's Settings, its Apple TV section (2.6), not the sidebar.
    assert e.value.hint == (
        "pair one with Add Apple TV… in Graft's Settings › Apple TV (or `graft --pair-apple-tv`), "  # noqa: RUF001
        "with Settings › Remotes and Devices › Remote App and Devices open on the TV"  # noqa: RUF001
    )


def test_a_named_tv_must_be_a_paired_one(temp_config_env: Path) -> None:
    _pair(TV, "Example TV", "P-1")
    cfg = load_config(temp_config_env)
    with _usbmux(PHONE):
        assert installer.resolve_target(cfg, _app("tvos"), explicit_udid=TV.lower()).udid == TV
        with pytest.raises(DeviceNotConnectedError):
            installer.resolve_target(cfg, _app("tvos"), explicit_udid=PHONE)


def test_a_tv_named_for_an_ios_app_is_refused_for_what_it_is(temp_config_env: Path) -> None:
    _pair(TV, "Example TV", "P-1")
    with _usbmux(PHONE), pytest.raises(InstallError) as e:
        installer.resolve_target(load_config(temp_config_env), _app("ios"), explicit_udid=TV)
    assert "Example TV is an Apple TV" in e.value.message


def test_a_build_with_no_app_still_resolves_as_ios(temp_config_env: Path) -> None:
    with _usbmux(PHONE):
        assert installer.resolve_target(load_config(temp_config_env), None).udid == PHONE
