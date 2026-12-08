"""The IPA cache per platform (review P1): an app sold for iPhone and Apple TV
usually has one bundle id, and Decision 3 makes it two Graft apps. Their
IPAs never stand in for each other: a tvOS IPA stages under its own name
(`<bundle id>_<version>_tvos.ipa`), a build looks only at IPAs of its app's
platform (read from the file, memoized), and checks the one it picked."""

from __future__ import annotations

import io
import json
from pathlib import Path

import pytest
import yaml

from graft_ipa import cli as cli_mod
from graft_ipa import ipa_cache
from graft_ipa.config import AppConfig, CyanOptions, load_config
from graft_ipa.errors import IPAValidationError
from graft_ipa.ipa_memo import IPAInfoMemo
from graft_ipa.json_output import JsonEmitter

from .test_ipa_platform import IOS_PLIST, TVOS_PLIST, ios_binary, make_ipa, tvos_binary

BUNDLE = "com.example.both"


def _app(platform: str, version: str = "latest") -> AppConfig:
    return AppConfig(name=f"both-{platform}", bundle_id=BUNDLE, preferred_version=version,
                     tweaks=[], cyan=CyanOptions(), platform=platform)


def _stage(cache: Path, name: str, platform: str, version: str) -> Path:
    plist = {**(TVOS_PLIST if platform == "tvos" else IOS_PLIST),
             "CFBundleShortVersionString": version}
    binary = tvos_binary() if platform == "tvos" else ios_binary()
    cache.mkdir(parents=True, exist_ok=True)
    return make_ipa(cache / name, plist=plist, binary=binary, bundle_id=BUNDLE)


def test_a_tvos_ipa_has_its_own_staged_name_and_an_ios_one_keeps_its_name() -> None:
    assert ipa_cache.staged_name(BUNDLE, "1.0") == f"{BUNDLE}_1.0.ipa"
    assert ipa_cache.staged_name(BUNDLE, "1.0", platform="tvos") == f"{BUNDLE}_1.0_tvos.ipa"


def test_each_platform_s_app_finds_only_its_own_ipa(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    _stage(cfg.cache_dir, f"{BUNDLE}_1.0_tvos.ipa", "tvos", "1.0")
    _stage(cfg.cache_dir, f"{BUNDLE}_1.1.ipa", "ios", "1.1")
    tv = ipa_cache.find_in_cache(cfg, _app("tvos"))
    phone = ipa_cache.find_in_cache(cfg, _app("ios"))
    assert tv is not None and tv.version == "1.0" and tv.path.name.endswith("_tvos.ipa")
    assert phone is not None and phone.version == "1.1"


def test_a_newer_tvos_ipa_is_never_an_ios_app_s(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    _stage(cfg.cache_dir, f"{BUNDLE}_1.0.ipa", "ios", "1.0")
    _stage(cfg.cache_dir, f"{BUNDLE}_2.0_tvos.ipa", "tvos", "2.0")
    assert ipa_cache.find_in_cache(cfg, _app("ios")).version == "1.0"


def test_a_tvos_ipa_under_an_ios_name_is_still_only_the_tvos_app_s(temp_config_env: Path) -> None:
    """The file decides, not its name: a hand-copied tvOS IPA."""
    cfg = load_config(temp_config_env)
    _stage(cfg.cache_dir, f"{BUNDLE}_3.0.ipa", "tvos", "3.0")
    assert ipa_cache.find_in_cache(cfg, _app("ios")) is None
    assert ipa_cache.find_in_cache(cfg, _app("tvos")).version == "3.0"


def test_a_pinned_version_takes_its_own_platform_s_file(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    _stage(cfg.cache_dir, f"{BUNDLE}_1.0.ipa", "ios", "1.0")
    _stage(cfg.cache_dir, f"{BUNDLE}_1.0_tvos.ipa", "tvos", "1.0")
    assert ipa_cache.find_in_cache(cfg, _app("tvos", "1.0")).path.name.endswith("_tvos.ipa")
    assert ipa_cache.find_in_cache(cfg, _app("ios", "1.0")).path.name == f"{BUNDLE}_1.0.ipa"


def test_the_platform_is_memoized_with_the_rest_of_the_file_s_facts(temp_config_env: Path, monkeypatch) -> None:
    from graft_ipa import ipa_platform

    cfg = load_config(temp_config_env)
    _stage(cfg.cache_dir, f"{BUNDLE}_1.0_tvos.ipa", "tvos", "1.0")
    ipa_cache.find_in_cache(cfg, _app("tvos"))
    monkeypatch.setattr(ipa_platform, "detect", lambda p: pytest.fail("read again"))
    assert ipa_cache.find_in_cache(cfg, _app("tvos")).version == "1.0"
    memo = IPAInfoMemo.load(cfg.cache_dir)
    assert memo.platform_for(cfg.cache_dir / f"{BUNDLE}_1.0_tvos.ipa") == "tvos"


# --- staging ----------------------------------------------------------------

def _add(cfg_path: Path, name: str, data: dict) -> None:
    raw = yaml.safe_load(cfg_path.read_text())
    raw.setdefault("apps", {})[name] = data
    cfg_path.write_text(yaml.safe_dump(raw))


def test_staging_one_platform_s_ipa_never_replaces_the_other_s(temp_config_env: Path, tmp_path) -> None:
    _add(temp_config_env, "both-tvos", {"bundle_id": BUNDLE, "platform": "tvos"})
    _add(temp_config_env, "both-ios", {"bundle_id": BUNDLE})
    tv_ipa = _stage(tmp_path / "in", "tv.ipa", "tvos", "1.0")
    phone_ipa = _stage(tmp_path / "in", "phone.ipa", "ios", "1.0")
    buf = io.StringIO()
    cli_mod._do_provide_ipa(load_config(temp_config_env), app_name="both-tvos", source_path=tv_ipa,
                            emitter=JsonEmitter(stream=buf))
    cli_mod._do_provide_ipa(load_config(temp_config_env), app_name="both-ios", source_path=phone_ipa,
                            emitter=JsonEmitter(stream=buf))
    cfg = load_config(temp_config_env)
    assert (cfg.cache_dir / f"{BUNDLE}_1.0_tvos.ipa").is_file()
    assert (cfg.cache_dir / f"{BUNDLE}_1.0.ipa").is_file()
    provided = [json.loads(line) for line in buf.getvalue().splitlines()
                if json.loads(line)["type"] == "ipa-provided"]
    assert [e["platform"] for e in provided] == ["tvos", "ios"]


# --- the build's own check --------------------------------------------------

def test_a_build_refuses_an_ipa_of_the_other_platform(tmp_path) -> None:
    from graft_ipa import ipa_platform

    phone_ipa = _stage(tmp_path, "x.ipa", "ios", "1.0")
    with pytest.raises(IPAValidationError, match="app for iPhone and iPad"):
        ipa_platform.refuse_for_build(phone_ipa, _app("tvos"))
    ipa_platform.refuse_for_build(phone_ipa, _app("ios"))


# --- the staged name meets 2.5's name-clash rule ------------------------------

def _add_with_ipa(cfg_path: Path, ipa: Path) -> None:
    cli_mod._do_add_app_with_ipa(
        load_config(cfg_path), source_path=ipa, name=None, bundle_id=None, display_name=None,
        delivery="sideload", store_country=None, allow_unverified=False, hold=False, emitter=None,
    )


def test_an_apple_tv_add_beside_the_iphone_ipa_of_its_bundle_id_is_no_clash(temp_config_env: Path, tmp_path) -> None:
    cfg = load_config(temp_config_env)
    _stage(cfg.cache_dir, f"{BUNDLE}_1.0.ipa", "ios", "1.0")
    _add_with_ipa(temp_config_env, _stage(tmp_path / "in", "tv.ipa", "tvos", "1.0"))
    assert (cfg.cache_dir / f"{BUNDLE}_1.0_tvos.ipa").is_file()
    assert (cfg.cache_dir / f"{BUNDLE}_1.0.ipa").is_file()


def test_an_apple_tv_add_is_checked_against_its_own_staged_name(temp_config_env: Path, tmp_path) -> None:
    cfg = load_config(temp_config_env)
    twin = "com.Example.Both"
    _stage(cfg.cache_dir, f"{twin}_1.0_tvos.ipa", "tvos", "1.0")
    before = set(load_config(temp_config_env).apps)
    with pytest.raises(IPAValidationError, match="this Mac takes for the same file"):
        _add_with_ipa(temp_config_env, _stage(tmp_path / "in", "tv.ipa", "tvos", "1.0"))
    assert set(load_config(temp_config_env).apps) == before, "refused before the add"
