"""The check before a tvOS build (spec §2.4, §6), in its order: the Apple TV
answers; Developer Mode is on; the profile is a tvOS profile; it covers the
TV and every bundle id; (the certificate's kind: 25-certcheck); the app's
minimum tvOS is at most the TV's. Each with its plain message. The TV's
answers are a stand-in (`preflight.TVProbe`); profiles are decoded stand-ins."""

from __future__ import annotations

from pathlib import Path
from unittest.mock import patch

import pytest
import yaml

from graft_ipa import min_ios, mobileprovision, preflight
from graft_ipa.appletv.facts import TVFacts
from graft_ipa.config import AppConfig, CyanOptions, load_config
from graft_ipa.errors import DeviceIOSTooOldError

TV = "0000XXXX-XXXXXXXXXXXXXX0A"


def _facts(**over) -> TVFacts:
    base = dict(udid=TV, name="Example TV", product_type="AppleTV14,1",
                model="Apple TV 4K (3rd generation)", os_version="27.0", build_version="24J000",
                device_class="AppleTV", developer_mode=True)
    base.update(over)
    return TVFacts(**base)


def _app(**over) -> AppConfig:
    fields = dict(name="tvexample", bundle_id="com.example.tv", preferred_version="latest",
                  tweaks=[], cyan=CyanOptions(), delivery="sideload", platform="tvos")
    fields.update(over)
    return AppConfig(**fields)


@pytest.fixture
def cfg(temp_config_env: Path, tmp_path):
    profile = tmp_path / "tv.mobileprovision"
    profile.write_bytes(b"x")
    raw = yaml.safe_load(temp_config_env.read_text())
    raw["signing"]["tvos_profile"] = str(profile)
    temp_config_env.write_text(yaml.safe_dump(raw))
    return load_config(temp_config_env)


def _profile(platforms=("tvOS",), devices=(TV,), app_id="ABCDE12345.com.example.*"):
    return {"Platform": list(platforms), "ProvisionedDevices": list(devices),
            "TeamIdentifier": ["ABCDE12345"], "Entitlements": {"application-identifier": app_id}}


def _rows(cfg, probe, plist=None, app=None):
    with patch.object(mobileprovision, "decode", return_value=plist or _profile()):
        return preflight.check_tv(cfg, app or _app(), TV, probe)


def test_the_rows_come_in_the_spec_s_order_and_all_pass(cfg) -> None:
    rows = _rows(cfg, preflight.TVProbe(facts=_facts()))
    assert [r.name for r in rows] == [
        preflight.TV_REACHABLE_CHECK_NAME, preflight.TV_DEVELOPER_MODE_CHECK_NAME,
        preflight.TV_PROFILE_PLATFORM_CHECK_NAME, preflight.TV_IN_PROFILE_CHECK_NAME,
        preflight.BUNDLE_IDS_CHECK_NAME,
    ]
    assert all(r.ok for r in rows), [(r.name, r.detail) for r in rows]


def test_a_tv_that_doesn_t_answer_fails_the_first_row_and_skips_what_it_would_say(cfg) -> None:
    rows = _rows(cfg, preflight.TVProbe(problem="Couldn't reach Example TV. Make sure it's on and "
                                                "on the same network as this Mac."))
    assert rows[0].name == preflight.TV_REACHABLE_CHECK_NAME and not rows[0].ok
    assert rows[0].detail.startswith("Couldn't reach Example TV.")
    assert preflight.TV_DEVELOPER_MODE_CHECK_NAME not in [r.name for r in rows]


def test_developer_mode_off_says_tvos_has_no_switch_for_it(cfg) -> None:
    rows = _rows(cfg, preflight.TVProbe(facts=_facts(developer_mode=False)))
    row = next(r for r in rows if r.name == preflight.TV_DEVELOPER_MODE_CHECK_NAME)
    assert not row.ok
    assert row.hint == ("Developer Mode is off on this Apple TV. tvOS has no switch for it: pairing "
                        "the TV with Xcode turns on its developer settings.")
    assert row.action_key == preflight.WAITS_FOR_DEVELOPER_MODE


def test_developer_mode_unknown_never_stops_a_build(cfg) -> None:
    rows = _rows(cfg, preflight.TVProbe(facts=_facts(developer_mode=None)))
    assert next(r for r in rows if r.name == preflight.TV_DEVELOPER_MODE_CHECK_NAME).ok


def test_an_ios_profile_for_a_tvos_app_is_named(cfg) -> None:
    rows = _rows(cfg, preflight.TVProbe(facts=_facts()), plist=_profile(platforms=("iOS",)))
    row = next(r for r in rows if r.name == preflight.TV_PROFILE_PLATFORM_CHECK_NAME)
    assert not row.ok
    assert row.detail == ("This profile is for iPhone and iPad. Apple TV apps need a tvOS App "
                          "Development profile.")


def test_a_tv_missing_from_the_profile_gets_the_tvos_portal_steps(cfg) -> None:
    rows = _rows(cfg, preflight.TVProbe(facts=_facts()), plist=_profile(devices=("OTHER",)))
    row = next(r for r in rows if r.name == preflight.TV_IN_PROFILE_CHECK_NAME)
    assert not row.ok
    assert "tvOS App Development" in row.hint and "Example TV" in row.detail


def test_a_bundle_id_the_profile_doesn_t_cover_fails(cfg) -> None:
    rows = _rows(cfg, preflight.TVProbe(facts=_facts()),
                 plist=_profile(app_id="ABCDE12345.org.other.app"))
    assert not next(r for r in rows if r.name == preflight.BUNDLE_IDS_CHECK_NAME).ok


def test_run_all_checks_for_a_tvos_app_asks_no_usbmux_and_keeps_the_order(cfg) -> None:
    probe = preflight.TVProbe(facts=_facts())
    with patch.object(mobileprovision, "decode", return_value=_profile()), \
            patch.object(preflight, "list_connected_devices",
                         side_effect=AssertionError("usbmux asked for a tvOS build")), \
            patch.object(preflight, "check_tools", return_value=[]):
        rows = preflight.run_all_checks(cfg, app=_app(), target=TV, tv=probe)
    names = [r.name for r in rows]
    assert preflight.DEVICES_CHECK_NAME not in names
    assert names.index(preflight.TV_REACHABLE_CHECK_NAME) < names.index(
        preflight.TV_PROFILE_PLATFORM_CHECK_NAME)


def test_an_ios_app_with_a_tvos_profile_is_stopped(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    cfg.signing.profile.parent.mkdir(parents=True, exist_ok=True)
    cfg.signing.profile.write_bytes(b"x")
    app = _app(platform="ios")
    with patch.object(mobileprovision, "decode", return_value=_profile(platforms=("tvOS",))):
        rows = preflight.check_profile_contents(cfg, app=app)
    row = next(r for r in rows if r.name == preflight.PROFILE_PLATFORM_CHECK_NAME)
    assert not row.ok
    assert row.detail == ("This profile is for Apple TV. iPhone and iPad apps need an iOS App "
                          "Development profile.")


def test_an_ios_app_with_an_ios_profile_adds_no_row(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    cfg.signing.profile.parent.mkdir(parents=True, exist_ok=True)
    cfg.signing.profile.write_bytes(b"x")
    with patch.object(mobileprovision, "decode", return_value=_profile(platforms=("iOS",))):
        rows = preflight.check_profile_contents(cfg, app=_app(platform="ios"))
    assert preflight.PROFILE_PLATFORM_CHECK_NAME not in [r.name for r in rows]


# --- the minimum tvOS ---------------------------------------------------------

def test_a_tvos_app_newer_than_the_tv_stops_in_tvos_words(cfg, tmp_path) -> None:
    from .test_ipa_platform import TVOS_PLIST, make_ipa, tvos_binary

    ipa = make_ipa(tmp_path / "a.ipa", plist={**TVOS_PLIST, "MinimumOSVersion": "28.0"},
                   binary=tvos_binary())
    with pytest.raises(DeviceIOSTooOldError) as e:
        min_ios.refuse_tv_if_below(cfg, _app(), ipa, tv_os="27.0", device="Example TV")
    assert e.value.message == "tvexample needs tvOS 28.0; Example TV has tvOS 27.0."
    assert "update the Apple TV to tvOS 28.0 or later" in (e.value.hint or "")


def test_a_tvos_app_the_tv_can_run_or_an_unknown_version_passes(cfg, tmp_path) -> None:
    from .test_ipa_platform import TVOS_PLIST, make_ipa, tvos_binary

    ipa = make_ipa(tmp_path / "a.ipa", plist={**TVOS_PLIST, "MinimumOSVersion": "17.0"},
                   binary=tvos_binary())
    min_ios.refuse_tv_if_below(cfg, _app(), ipa, tv_os="27.0", device="Example TV")
    min_ios.refuse_tv_if_below(cfg, _app(), ipa, tv_os=None, device="Example TV")


def test_the_ios_sentence_is_unchanged() -> None:
    assert min_ios.too_old("Example", "17.0", "Example iPad", "16.7") == (
        "Example needs iOS 17.0; Example iPad has iOS 16.7.")
