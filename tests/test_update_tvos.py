"""`--update` and an Apple TV app (spec §2.5): no App Store check, since the
App Store answers for the iPhone and iPad build; its plan then builds only
for a newer staged IPA (Replace IPA…), a renewed profile or a changed
option, as for any app."""

from __future__ import annotations

from graft_ipa import update_plan
from graft_ipa.config import AppConfig, CyanOptions


def _app(name: str, platform: str) -> AppConfig:
    return AppConfig(name=name, bundle_id=f"com.example.{name}", preferred_version="latest",
                     tweaks=[], cyan=CyanOptions(), platform=platform)


def test_a_tvos_app_is_not_looked_up_in_the_app_store() -> None:
    asked: list[list[str]] = []

    def ask(ids, country):
        asked.append(list(ids))
        return {}

    answers = update_plan.store_versions([_app("tv", "tvos"), _app("phone", "ios")], ask=ask)
    assert all("com.example.tv" not in ids for ids in asked)
    assert any("com.example.phone" in ids for ids in asked)
    assert answers["tv"].version is None
    assert answers["tv"].error == update_plan.TVOS_NO_STORE
    assert not answers["tv"].unreachable


def test_only_tvos_apps_ask_nothing() -> None:
    def ask(ids, country):
        raise AssertionError("the App Store was asked")

    answers = update_plan.store_versions([_app("tv", "tvos")], ask=ask)
    assert answers["tv"].error == update_plan.TVOS_NO_STORE


# --- App Store verbs refuse an Apple TV app ----------------------------------

import pytest  # noqa: E402
import yaml  # noqa: E402

from graft_ipa import cli as cli_mod  # noqa: E402
from graft_ipa.config import load_config  # noqa: E402
from graft_ipa.errors import ConfigError  # noqa: E402


@pytest.mark.parametrize("verb", ["_verb_appstore_get", "_verb_appstore_versions",
                                  "_verb_appstore_claim"])
def test_an_app_store_verb_refuses_a_tvos_app(temp_config_env, verb) -> None:
    raw = yaml.safe_load(temp_config_env.read_text())
    raw["apps"]["tvexample"] = {"bundle_id": "com.example.tv", "platform": "tvos"}
    temp_config_env.write_text(yaml.safe_dump(raw))
    with pytest.raises(ConfigError) as e:
        getattr(cli_mod, verb)(cfg=load_config(temp_config_env), provide_ipa_app="tvexample",
                               allow_unverified=None, again=None, version_id=None,
                               json_mode=False, versions_offset=None, search_limit=None,
                               expect_email=None)
    assert e.value.message == cli_mod.TVOS_NOT_FROM_STORE


def test_appstore_check_leaves_a_tvos_app_out(temp_config_env, monkeypatch) -> None:
    raw = yaml.safe_load(temp_config_env.read_text())
    raw["apps"]["tvexample"] = {"bundle_id": "com.example.tv", "platform": "tvos"}
    temp_config_env.write_text(yaml.safe_dump(raw))
    asked: list[list[str]] = []
    monkeypatch.setattr(cli_mod.appstore, "check", lambda cfg, names, **kw: asked.append(list(names)))
    cfg = load_config(temp_config_env)
    cli_mod._verb_appstore_check(cfg=cfg, provide_ipa_app="tvexample", json_mode=True)
    cli_mod._verb_appstore_check(cfg=cfg, provide_ipa_app=None, json_mode=True)
    assert asked == [[], [n for n in sorted(cfg.apps) if n != "tvexample"]] or \
        asked == [[], [n for n in cfg.apps if n != "tvexample"]]


# --- readiness for an Apple TV target -----------------------------------------

def test_a_paired_tv_target_is_ready_without_a_usbmux_session(temp_config_env) -> None:
    import plistlib

    from graft_ipa import devices_seen, update_readiness
    from graft_ipa.appletv import records

    tv = "0000XXXX-XXXXXXXXXXXXXX0A"
    records.ensure_folder()
    records.record_path("P-1").write_bytes(plistlib.dumps({"peer_alt_irk": b"I" * 16}))
    records.remember(tv, "P-1", "Example TV")
    cfg = load_config(temp_config_env)
    devices_seen.remember(cfg.state_dir, tv, developer_mode=False, device_class="appletv")

    class Probe:
        blocks = True

        def describe(self, udid):
            raise AssertionError("a lockdown session was asked of an Apple TV")

    app = _app("tv", "tvos")
    got = update_readiness.readiness_for(cfg, [(app, tv)], Probe())
    ready = got[("tv", tv)]
    assert ready.waiting is None and ready.blocked_reason is None
    assert ready.target.device_name == "Example TV"
    assert "Developer Mode was off on Example TV" in (ready.note or "")


def test_an_unpaired_tv_target_waits(temp_config_env) -> None:
    from graft_ipa import update_readiness

    class Probe:
        blocks = True

        def describe(self, udid):
            raise AssertionError("asked")

    cfg = load_config(temp_config_env)
    got = update_readiness.readiness_for(cfg, [(_app("tv", "tvos"), "0000XXXX-XXXXXXXXXXXXXX0A")], Probe())
    assert got[("tv", "0000XXXX-XXXXXXXXXXXXXX0A")].waiting


# --- Update all and an Apple TV app (spec §2.5) -------------------------------

def _tv_world(world) -> str:
    import plistlib as _plistlib

    from graft_ipa.appletv import records as tv_records
    from graft_ipa.config import add_app

    tv = "0000XXXX-XXXXXXXXXXXXXX0A"
    add_app(world.cfg_path, "tvexample", {"bundle_id": "com.example.tv", "platform": "tvos",
                                          "delivery": "sideload", "tweaks": []})
    tv_records.ensure_folder()
    tv_records.record_path("P-1").write_bytes(_plistlib.dumps({"peer_alt_irk": b"I" * 16}))
    tv_records.remember(tv, "P-1", "Example TV")
    return tv


def _stage_tv(world, version: str):
    from .test_ipa_platform import TVOS_PLIST, make_ipa, tvos_binary

    cfg = world.cfg
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    return make_ipa(cfg.cache_dir / f"com.example.tv_{version}_tvos.ipa",
                    plist={**TVOS_PLIST, "CFBundleShortVersionString": version},
                    binary=tvos_binary(), bundle_id="com.example.tv")


def test_update_all_installs_a_tvos_app_when_a_newer_ipa_is_staged(world) -> None:
    from .update_fakes import plan_of

    tv = _tv_world(world)
    _stage_tv(world, "1.0")
    world.deliver("tvexample", udid=tv)
    _stage_tv(world, "1.1")
    plan = plan_of(world, ["tvexample"])["tvexample"]
    assert plan["install"] is True and plan["nothing_to_do"] is False
    assert plan["store"]["to"] is None
    assert not any("com.example.tv" in ids for ids, _ in world.lookups), "no App Store lookup"
    assert [t["udid"] for t in plan["targets"]] == [tv]


def test_update_all_leaves_a_current_tvos_app_alone(world) -> None:
    from .update_fakes import plan_of

    tv = _tv_world(world)
    _stage_tv(world, "1.0")
    world.deliver("tvexample", udid=tv)
    plan = plan_of(world, ["tvexample"])["tvexample"]
    assert plan["nothing_to_do"] is True and plan["install"] is False
