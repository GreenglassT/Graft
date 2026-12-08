"""An app's platform (spec §2.3): `platform: tvos` in config.yaml, Sideload
only; `--add-app-manual --platform tvos`; `--provide-ipa` refusing an IPA of
the other platform, or adopting the IPA's for an app that was never built
and has no tweaks (a manual add with an IPA); and `platform` on `app`."""

from __future__ import annotations

import io
import json
from pathlib import Path

import pytest
import yaml

from graft_ipa import cli as cli_mod
from graft_ipa.config import AppConfig, load_config
from graft_ipa.errors import ConfigError, IPAValidationError
from graft_ipa.json_output import JsonEmitter

from .test_ipa_platform import IOS_PLIST, TVOS_PLIST, ios_binary, make_ipa, tvos_binary


def _add(cfg_path: Path, name: str, data: dict) -> None:
    raw = yaml.safe_load(cfg_path.read_text())
    raw.setdefault("apps", {})[name] = data
    cfg_path.write_text(yaml.safe_dump(raw))


def test_an_app_without_a_platform_is_ios(temp_config_env: Path) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app"})
    assert load_config(temp_config_env).apps["example"].platform == "ios"


def test_a_tvos_app_loads_as_tvos_and_sideload(temp_config_env: Path) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app", "platform": "tvos"})
    app = load_config(temp_config_env).apps["example"]
    assert (app.platform, app.delivery) == ("tvos", "sideload")


def test_a_tvos_app_set_to_livecontainer_reads_as_sideload_with_a_notice(temp_config_env: Path) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app", "platform": "tvos",
                                      "delivery": "livecontainer"})
    cfg = load_config(temp_config_env)
    assert cfg.apps["example"].delivery == "sideload"
    assert any("Apple TV" in n for n in cfg.notices)


def test_an_unknown_platform_is_refused(temp_config_env: Path) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app", "platform": "watchos"})
    with pytest.raises(ConfigError, match="platform"):
        load_config(temp_config_env)


def test_add_app_manual_takes_the_platform_and_fixes_sideload(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    buf = io.StringIO()
    cli_mod._do_add_app_manual(cfg, name="tvexample", bundle_id="com.example.tv", display_name=None,
                               delivery="livecontainer", platform="tvos",
                               emitter=JsonEmitter(stream=buf))
    event = json.loads(buf.getvalue().splitlines()[-1])
    app = load_config(temp_config_env).apps[event["name"]]
    assert (app.platform, app.delivery) == ("tvos", "sideload")
    assert event["platform"] == "tvos" and event["delivery"] == "sideload"


def test_the_app_event_says_its_platform(temp_config_env: Path, capsys) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app", "platform": "tvos"})
    cli_mod._verb_list_apps(cfg=load_config(temp_config_env), json_mode=True)
    apps = [json.loads(line) for line in capsys.readouterr().out.splitlines()
            if json.loads(line)["type"] == "app"]
    assert apps[0]["platform"] == "tvos"


# --- --provide-ipa -----------------------------------------------------------

def _provide(cfg, app, ipa):
    buf = io.StringIO()
    cli_mod._do_provide_ipa(cfg, app_name=app, source_path=ipa, emitter=JsonEmitter(stream=buf))
    return [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()]


def test_a_tvos_ipa_for_a_tvos_app_is_staged(temp_config_env: Path, tmp_path) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app", "platform": "tvos"})
    ipa = make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary())
    events = _provide(load_config(temp_config_env), "example", ipa)
    assert any(e["type"] == "ipa-provided" for e in events)


def test_an_encrypted_tvos_ipa_is_refused_with_no_decrypt_offer(temp_config_env: Path, tmp_path) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app", "platform": "tvos"})
    ipa = make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary(1))
    with pytest.raises(IPAValidationError, match="This tvOS app is still encrypted"):
        _provide(load_config(temp_config_env), "example", ipa)


def _built_or_tweaked(cfg_path: Path, name: str) -> None:
    raw = yaml.safe_load(cfg_path.read_text())
    raw["apps"][name]["tweaks"] = ["example.deb"]
    cfg_path.write_text(yaml.safe_dump(raw))


def test_an_ios_ipa_for_a_tvos_app_is_refused(temp_config_env: Path, tmp_path) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app", "platform": "tvos"})
    _built_or_tweaked(temp_config_env, "example")
    ipa = make_ipa(tmp_path / "a.ipa", plist=IOS_PLIST, binary=ios_binary())
    with pytest.raises(IPAValidationError, match="This IPA is an app for iPhone and iPad"):
        _provide(load_config(temp_config_env), "example", ipa)


def test_a_tvos_ipa_for_an_ios_app_with_tweaks_is_refused(temp_config_env: Path, tmp_path) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app"})
    _built_or_tweaked(temp_config_env, "example")
    ipa = make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary())
    with pytest.raises(IPAValidationError, match="This IPA is an app for Apple TV"):
        _provide(load_config(temp_config_env), "example", ipa)
    assert load_config(temp_config_env).apps["example"].platform == "ios"


def test_a_new_app_takes_the_platform_of_its_first_ipa_and_says_so(temp_config_env: Path, tmp_path) -> None:
    _add(temp_config_env, "example", {"bundle_id": "com.example.app", "delivery": "livecontainer"})
    ipa = make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary())
    events = _provide(load_config(temp_config_env), "example", ipa)
    app = load_config(temp_config_env).apps["example"]
    assert (app.platform, app.delivery) == ("tvos", "sideload")
    lines = [e["line"] for e in events if e["type"] == "log"]
    assert any("app for Apple TV" in line for line in lines)
    assert any(e["type"] == "ipa-provided" for e in events)


def test_an_app_that_was_built_keeps_its_platform(temp_config_env: Path, tmp_path) -> None:
    from graft_ipa.build_log import BuildLog

    _add(temp_config_env, "example", {"bundle_id": "com.example.app"})
    cfg = load_config(temp_config_env)
    log = BuildLog(cfg.state_dir / "log.sqlite")
    log.record(app="example", bundle_id="com.example.app", version="1.0", tweaks=[],
               ipa_path=None, signing_team=None, udid=None, success=True, delivery="sideload")
    ipa = make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary())
    with pytest.raises(IPAValidationError):
        _provide(cfg, "example", ipa)


def test_builds_from_instead_is_read_for_the_platform_the_ipa_stages_under(
    temp_config_env: Path, tmp_path
) -> None:
    """A new app's first Apple TV IPA stages as a tvOS file, which builds use:
    a newer iPhone IPA of the same bundle id staged earlier isn't what they
    use instead (2.5.1's `builds_from_instead`, with 2.6's platforms)."""
    _add(temp_config_env, "example", {"bundle_id": "com.example.app"})
    newer_ios = make_ipa(tmp_path / "ios.ipa", plist={**IOS_PLIST, "CFBundleShortVersionString": "2.0"},
                         binary=ios_binary())
    _provide(load_config(temp_config_env), "example", newer_ios)
    tv = make_ipa(tmp_path / "tv.ipa", plist=TVOS_PLIST, binary=tvos_binary())
    events = _provide(load_config(temp_config_env), "example", tv)
    provided = next(e for e in events if e["type"] == "ipa-provided")
    assert (provided["platform"], provided["version"]) == ("tvos", "1.0")
    assert provided["builds_from_instead"] is None


def test_appconfig_from_dict_defaults() -> None:
    app = AppConfig.from_dict("x", {"bundle_id": "com.example.app"})
    assert app.platform == "ios"


# --- --add-app-manual --provide-ipa (v2.5's add from an IPA) -------------------

def test_adding_from_a_tvos_ipa_makes_an_apple_tv_app(temp_config_env: Path, tmp_path) -> None:
    ipa = make_ipa(tmp_path / "tv.ipa", plist=TVOS_PLIST, binary=tvos_binary(),
                   bundle_id="com.example.tvonly")
    buf = io.StringIO()
    cli_mod._do_add_app_with_ipa(
        load_config(temp_config_env), source_path=ipa, name=None, bundle_id=None,
        display_name=None, delivery="livecontainer", store_country=None,
        allow_unverified=False, hold=False, emitter=JsonEmitter(stream=buf),
    )
    events = [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()]
    added = next(e for e in events if e["type"] == "app-added")
    assert added["platform"] == "tvos" and added["delivery"] == "sideload"
    app = load_config(temp_config_env).apps[added["name"]]
    assert (app.platform, app.delivery) == ("tvos", "sideload")
    assert any(e["type"] == "ipa-provided" for e in events)


def test_adding_from_an_encrypted_tvos_ipa_adds_nothing(temp_config_env: Path, tmp_path) -> None:
    ipa = make_ipa(tmp_path / "tv.ipa", plist=TVOS_PLIST, binary=tvos_binary(1),
                   bundle_id="com.example.tvonly")
    before = set(load_config(temp_config_env).apps)
    with pytest.raises(IPAValidationError, match="still encrypted"):
        cli_mod._do_add_app_with_ipa(
            load_config(temp_config_env), source_path=ipa, name=None, bundle_id=None,
            display_name=None, delivery="sideload", store_country=None,
            allow_unverified=False, hold=False, emitter=None,
        )
    assert set(load_config(temp_config_env).apps) == before


# --- the platform on every IPA event (review S1) -------------------------------

def test_inspect_says_a_tvos_ipa_s_platform_and_offers_no_decrypt(temp_config_env: Path, tmp_path) -> None:
    ipa = make_ipa(tmp_path / "tv.ipa", plist={**TVOS_PLIST, "MinimumOSVersion": "17.0"},
                   binary=tvos_binary(1), bundle_id="com.example.tvonly")
    buf = io.StringIO()
    cli_mod._do_inspect_ipa(load_config(temp_config_env), path=ipa, emitter=JsonEmitter(stream=buf))
    (info,) = [json.loads(line) for line in buf.getvalue().splitlines()]
    assert info["platform"] == "tvos"
    assert info["encrypted"] is True, "From IPA refuses on this pair: platform tvos, encrypted"
    assert info["decrypt_ready"] is None, "Graft can't decrypt an Apple TV app: no offer"


def test_inspect_says_ios_for_an_iphone_ipa(temp_config_env: Path, tmp_path) -> None:
    ipa = make_ipa(tmp_path / "p.ipa", plist=IOS_PLIST, binary=ios_binary(), bundle_id="com.example.p")
    buf = io.StringIO()
    cli_mod._do_inspect_ipa(load_config(temp_config_env), path=ipa, emitter=JsonEmitter(stream=buf))
    assert json.loads(buf.getvalue().splitlines()[0])["platform"] == "ios"


def test_inspect_reads_builds_from_instead_for_the_platform_it_detected(
    temp_config_env: Path, tmp_path
) -> None:
    """An Apple TV IPA of a bundle id not added yet stages as a tvOS file,
    which builds use: a newer iPhone IPA of that id staged earlier isn't what
    they use instead (`--provide-ipa`'s rule, 51befc1b). An iPhone IPA of the
    id is still told about the newer iPhone one."""
    cfg = load_config(temp_config_env)
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    make_ipa(cfg.cache_dir / "com.example.tvonly_2.0.ipa",
             plist={**IOS_PLIST, "CFBundleShortVersionString": "2.0"}, binary=ios_binary(),
             bundle_id="com.example.tvonly")

    def inspect(ipa: Path) -> dict:
        buf = io.StringIO()
        cli_mod._do_inspect_ipa(load_config(temp_config_env), path=ipa, emitter=JsonEmitter(stream=buf))
        (info,) = [json.loads(line) for line in buf.getvalue().splitlines()]
        return info

    tv = inspect(make_ipa(tmp_path / "tv.ipa", plist=TVOS_PLIST, binary=tvos_binary(),
                          bundle_id="com.example.tvonly"))
    assert (tv["platform"], tv["version"], tv["configured_as"]) == ("tvos", "1.0", None)
    assert tv["builds_from_instead"] is None

    phone = inspect(make_ipa(tmp_path / "phone.ipa", plist=IOS_PLIST, binary=ios_binary(),
                             bundle_id="com.example.tvonly"))
    assert (phone["platform"], phone["builds_from_instead"]) == ("ios", "2.0")


def test_inspect_reads_an_added_app_s_builds_from_instead_for_the_platform_it_detected(
    temp_config_env: Path, tmp_path
) -> None:
    """The same for an app already in Graft: its Apple TV IPA isn't built
    over by a newer iPhone IPA of its bundle id."""
    cfg = load_config(temp_config_env)
    assert cfg.apps["example"].platform == "ios", "premise"
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    make_ipa(cfg.cache_dir / "com.example.app_2.0.ipa",
             plist={**IOS_PLIST, "CFBundleShortVersionString": "2.0"}, binary=ios_binary())
    buf = io.StringIO()
    cli_mod._do_inspect_ipa(cfg, path=make_ipa(tmp_path / "tv.ipa", plist=TVOS_PLIST, binary=tvos_binary()),
                            emitter=JsonEmitter(stream=buf))
    (info,) = [json.loads(line) for line in buf.getvalue().splitlines()]
    assert (info["platform"], info["configured_as"]) == ("tvos", "example")
    assert info["builds_from_instead"] is None


def test_inspect_in_terminal_says_tvos(temp_config_env: Path, tmp_path, capsys) -> None:
    ipa = make_ipa(tmp_path / "tv.ipa", plist={**TVOS_PLIST, "MinimumOSVersion": "17.0"},
                   binary=tvos_binary(), bundle_id="com.example.tvonly")
    cli_mod._do_inspect_ipa(load_config(temp_config_env), path=ipa, emitter=None)
    out = capsys.readouterr().out
    assert "tvOS 17.0 or later" in out and "iOS 17.0" not in out


def test_staged_ipas_say_each_file_s_platform(temp_config_env: Path, tmp_path) -> None:
    cfg = load_config(temp_config_env)
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    make_ipa(cfg.cache_dir / "com.example.both_1.0_tvos.ipa", plist=TVOS_PLIST,
             binary=tvos_binary(), bundle_id="com.example.both")
    make_ipa(cfg.cache_dir / "com.example.both_1.0.ipa", plist=IOS_PLIST, binary=ios_binary(),
             bundle_id="com.example.both")
    buf = io.StringIO()
    cli_mod._do_staged_ipas(cfg, emitter=JsonEmitter(stream=buf))
    staged = {e["filename"]: e["platform"] for e in map(json.loads, buf.getvalue().splitlines())
              if e["type"] == "staged-ipa"}
    assert staged == {"com.example.both_1.0_tvos.ipa": "tvos", "com.example.both_1.0.ipa": "ios"}
