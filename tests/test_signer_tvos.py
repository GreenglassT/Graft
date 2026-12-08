"""Which profile signs a tvOS app (spec §3): the app's own, an automatic tvOS
profile, or `signing.tvos_profile`; an automatic one made for the Apple TV
the build installs on, which must be registered. App Store Connect is a
stand-in."""

from __future__ import annotations

from pathlib import Path
from unittest.mock import patch

import pytest
import yaml

from graft_ipa import apple_portal, setup_portal, signer
from graft_ipa.config import AppConfig, CyanOptions, load_config
from graft_ipa.errors import DeviceNotRegisteredError, SigningError

TV = "0000XXXX-XXXXXXXXXXXXXX0A"
PHONE = "0000XXXX-XXXXXXXXXXXXXX01"


def _tv_app(**over) -> AppConfig:
    fields = dict(name="tvexample", bundle_id="com.example.tv", preferred_version="latest",
                  tweaks=[], cyan=CyanOptions(), delivery="sideload", platform="tvos")
    fields.update(over)
    return AppConfig(**fields)


def _with(config: Path, *, tvos_profile: str | None = None, asc: bool = False,
          tv_udids: list[str] | None = None) -> None:
    raw = yaml.safe_load(config.read_text())
    if tvos_profile:
        raw["signing"]["tvos_profile"] = tvos_profile
    if asc:
        raw["app_store_connect"] = {
            "key_id": "ABCDE12345", "issuer_id": "00000000-0000-0000-0000-000000000000",
            "key_file": str(config.parent / "AuthKey_ABCDE12345.p8"), "device_udids": [PHONE],
        }
        if tv_udids is not None:
            raw["app_store_connect"]["tv_udids"] = tv_udids
    config.write_text(yaml.safe_dump(raw, sort_keys=False))


def test_the_signing_section_takes_an_optional_tvos_profile(temp_config_env: Path, tmp_path) -> None:
    assert load_config(temp_config_env).signing.tvos_profile is None
    _with(temp_config_env, tvos_profile=str(tmp_path / "tv.mobileprovision"))
    assert load_config(temp_config_env).signing.tvos_profile == tmp_path / "tv.mobileprovision"


def test_a_tvos_app_signs_with_signing_tvos_profile(temp_config_env: Path, tmp_path) -> None:
    _with(temp_config_env, tvos_profile=str(tmp_path / "tv.mobileprovision"))
    plan = signer.plan_profile_for_app(load_config(temp_config_env), _tv_app())
    assert plan.path == tmp_path / "tv.mobileprovision"
    assert plan.description == "signing.tvos_profile"


def test_a_tvos_app_with_no_tvos_profile_says_what_it_needs(temp_config_env: Path) -> None:
    with pytest.raises(SigningError) as e:
        signer.plan_profile_for_app(load_config(temp_config_env), _tv_app())
    assert "tvOS App Development profile" in e.value.message
    assert "signing.tvos_profile" in (e.value.hint or "")


def test_an_ios_app_still_signs_with_signing_profile(temp_config_env: Path, tmp_path) -> None:
    _with(temp_config_env, tvos_profile=str(tmp_path / "tv.mobileprovision"))
    cfg = load_config(temp_config_env)
    plan = signer.plan_profile_for_app(cfg, _tv_app(platform="ios"))
    assert plan.path == cfg.signing.profile


def test_an_app_s_own_profile_wins_for_tvos_too(temp_config_env: Path, tmp_path) -> None:
    own = tmp_path / "own.mobileprovision"
    plan = signer.plan_profile_for_app(load_config(temp_config_env), _tv_app(profile_override=own))
    assert plan.path == own


def test_an_automatic_tvos_profile_has_its_own_cache_file(temp_config_env: Path) -> None:
    _with(temp_config_env, asc=True)
    cfg = load_config(temp_config_env)
    plan = signer.plan_profile_for_app(cfg, _tv_app(auto_profile=True))
    assert plan.path == cfg.app_store_connect.profile_cache_dir / "com_example_x_tvos.mobileprovision"
    assert plan.created_on_demand
    assert "tvOS" in plan.description


# --- the devices an automatic tvOS profile is made for ------------------------

class _ASC:
    def __init__(self, *tvs: str) -> None:
        self.devices = [apple_portal.Device(id=f"id-{u}", udid=u, name=u, platform="IOS",
                                            status="ENABLED", device_class="APPLE_TV") for u in tvs]
        self.devices.append(apple_portal.Device(id="id-phone", udid=PHONE, name="p", platform="IOS",
                                                status="ENABLED", device_class="IPHONE"))

    def list_devices(self, *, platform: str = "IOS"):
        return self.devices


@pytest.fixture
def asc(monkeypatch):
    def install(*tvs: str) -> _ASC:
        client = _ASC(*tvs)
        monkeypatch.setattr(apple_portal, "ASCClient", lambda creds, session=None: client)
        return client
    return install


def test_refreshing_lists_only_enabled_apple_tvs_and_saves_them(temp_config_env: Path, asc) -> None:
    _with(temp_config_env, asc=True)
    asc(TV)
    assert setup_portal.refresh_registered_tvs(temp_config_env) == [TV]
    assert load_config(temp_config_env).app_store_connect.tv_udids == [TV]


def test_a_tvos_profile_is_made_for_the_tv_alone(temp_config_env: Path, asc) -> None:
    _with(temp_config_env, asc=True)
    asc(TV)
    cfg = load_config(temp_config_env)
    assert signer.target_profile_udids(cfg, TV, platform="tvos") == [TV]


def test_an_unregistered_tv_stops_with_the_portal_steps_and_offers_no_registering(temp_config_env: Path, asc) -> None:
    _with(temp_config_env, asc=True)
    asc()
    with pytest.raises(DeviceNotRegisteredError) as e:
        signer.target_profile_udids(load_config(temp_config_env), TV, platform="tvos")
    assert "isn't registered in your developer account" in e.value.message
    assert "add it at developer.apple.com" in e.value.message
    hint = e.value.hint or ""
    assert TV in hint and "tvOS" in hint and "Devices" in hint
    assert "--register-device" not in hint and "Register this" not in hint
    assert "Graft doesn't register devices" in hint


def test_a_tv_in_the_saved_list_asks_app_store_connect_nothing(temp_config_env: Path, monkeypatch) -> None:
    _with(temp_config_env, asc=True, tv_udids=[TV.lower()])
    monkeypatch.setattr(apple_portal, "ASCClient", lambda creds, session=None: _Offline())
    assert signer.target_profile_udids(load_config(temp_config_env), TV, platform="tvos") == [TV]


def test_a_tv_new_to_the_saved_list_is_read_again_saved_and_said(temp_config_env: Path, asc) -> None:
    _with(temp_config_env, asc=True, tv_udids=[])
    asc(TV)
    said: list[str] = []
    assert signer.target_profile_udids(load_config(temp_config_env), TV, platform="tvos",
                                       note=said.append) == [TV]
    assert load_config(temp_config_env).app_store_connect.tv_udids == [TV]
    assert said and "re-read your registered devices" in said[0]


def test_the_portal_is_asked_for_a_tvos_profile_for_the_tv(temp_config_env: Path, asc, monkeypatch) -> None:
    _with(temp_config_env, asc=True)
    asc(TV)
    cfg = load_config(temp_config_env)
    asked: dict = {}

    def ensure(client, **kwargs):
        asked.update(kwargs)
        return apple_portal.ProvisionResult(profile_path=Path("/dev/null"), profile_id="p",
                                            bundle_id_pattern="com.example.*", refreshed=False)

    monkeypatch.setattr(apple_portal, "ensure_profile_for_bundle", ensure)
    monkeypatch.setattr(apple_portal, "read_p12_cert_serial", lambda p, pw: "DEADBEEF")
    signer.resolve_profile_for_app(cfg, _tv_app(auto_profile=True), password="pw", target=TV)
    assert asked["platform"] == "tvos" and asked["device_udids"] == [TV]


# --- offline, with a cached tvOS profile that covers the TV (review P11) -------

class _Offline:
    def list_devices(self, *, platform: str = "IOS"):
        raise AssertionError("App Store Connect was asked")


def test_a_cached_tvos_profile_that_lists_the_tv_needs_no_app_store_connect(temp_config_env, monkeypatch) -> None:
    from graft_ipa import mobileprovision

    _with(temp_config_env, asc=True)
    monkeypatch.setattr(apple_portal, "ASCClient", lambda creds, session=None: _Offline())
    cfg = load_config(temp_config_env)
    cached = signer.plan_profile_for_app(cfg, _tv_app(auto_profile=True)).path
    cached.parent.mkdir(parents=True, exist_ok=True)
    cached.write_bytes(b"x")
    monkeypatch.setattr(mobileprovision, "cache_problem", lambda *a, **k: None)
    assert signer.target_profile_udids(cfg, TV, platform="tvos", profile=cached) == [TV]


def test_an_offline_automatic_tvos_build_signs_with_its_cached_profile(temp_config_env, monkeypatch) -> None:
    from graft_ipa import mobileprovision

    _with(temp_config_env, asc=True)
    monkeypatch.setattr(apple_portal, "ASCClient", lambda creds, session=None: _Offline())
    monkeypatch.setattr(apple_portal, "read_p12_cert_serial", lambda p, pw: "DEADBEEF")
    cfg = load_config(temp_config_env)
    cached = signer.plan_profile_for_app(cfg, _tv_app(auto_profile=True)).path
    cached.parent.mkdir(parents=True, exist_ok=True)
    cached.write_bytes(b"x")
    monkeypatch.setattr(mobileprovision, "cache_problem", lambda *a, **k: None)
    resolved = signer.resolve_profile_for_app(cfg, _tv_app(auto_profile=True), password="pw",
                                              target=TV)
    assert resolved.path == cached


def test_a_cached_profile_without_the_tv_still_asks(temp_config_env, asc, monkeypatch) -> None:
    from graft_ipa import mobileprovision

    _with(temp_config_env, asc=True)
    asc()
    cfg = load_config(temp_config_env)
    cached = signer.plan_profile_for_app(cfg, _tv_app(auto_profile=True)).path
    cached.parent.mkdir(parents=True, exist_ok=True)
    cached.write_bytes(b"x")
    monkeypatch.setattr(mobileprovision, "cache_problem", lambda *a, **k: "missing the TV")
    with pytest.raises(DeviceNotRegisteredError):
        signer.target_profile_udids(cfg, TV, platform="tvos", profile=cached)
