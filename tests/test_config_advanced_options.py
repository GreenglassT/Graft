"""The nine advanced fields in config.yaml (spec §3, §11): absent until set, read
with checks, and a hand edit that fails one reads as unset with a notice."""

from __future__ import annotations

import json
from pathlib import Path

import pytest
import yaml

from graft_ipa import app_options
from graft_ipa.config import CyanOptions, load_config, set_app_options
from graft_ipa.errors import ConfigError


def test_a_pre_2_5_cyan_block_reads_every_new_field_as_unset() -> None:
    opts = CyanOptions.from_dict({"display_name": "Example+", "compression_level": 6})
    assert (opts.app_version, opts.minimum_ios, opts.icon) == (None, None, None)
    assert not any((opts.remove_watch_app, opts.enable_documents, opts.thin, opts.export_fakesign))
    assert opts.info_plist == {} and opts.export_entitlements == {}


def test_each_new_field_is_read() -> None:
    opts = CyanOptions.from_dict({
        "app_version": "99.0", "minimum_ios": 15, "icon": "example-1a2b3c4d.png",
        "remove_watch_app": True, "enable_documents": True, "thin": True,
        "export_fakesign": True, "info_plist": {"UIRequiresFullScreen": True},
        "export_entitlements": {"get-task-allow": True},
    })
    assert opts.app_version == "99.0"
    assert opts.minimum_ios == "15", "YAML's int is read as text, as display_name is"
    assert opts.icon == "example-1a2b3c4d.png"
    assert (opts.remove_watch_app, opts.enable_documents, opts.thin, opts.export_fakesign) == (
        True, True, True, True)
    assert opts.info_plist == {"UIRequiresFullScreen": True}
    assert opts.export_entitlements == {"get-task-allow": True}


@pytest.mark.parametrize("key, value, unset", [
    ("app_version", "banana", None),
    ("minimum_ios", "8.0", None),
    ("icon", "../elsewhere.png", None),
    ("info_plist", ["UIRequiresFullScreen"], {}),
    ("export_entitlements", "get-task-allow", {}),
])
def test_an_unusable_value_reads_as_unset_with_a_notice(key: str, value: object, unset: object) -> None:
    notices: list[str] = []
    opts = CyanOptions.from_dict({key: value}, app="example", notices=notices)
    assert getattr(opts, key) == unset
    assert len(notices) == 1, notices
    assert notices[0].startswith(f"cyan.{key} for example in config.yaml ")


def test_a_refused_key_is_dropped_and_the_rest_kept() -> None:
    notices: list[str] = []
    opts = CyanOptions.from_dict(
        {"info_plist": {"CFBundleIdentifier": "com.example.other", "UIRequiresFullScreen": True}},
        app="example", notices=notices,
    )
    assert opts.info_plist == {"UIRequiresFullScreen": True}
    assert len(notices) == 1 and "CFBundleIdentifier" in notices[0]
    assert "Keep bundle id" in notices[0]


def test_a_value_with_a_carriage_return_is_dropped_and_the_rest_kept() -> None:
    notices: list[str] = []
    opts = CyanOptions.from_dict(
        {"info_plist": {"UIExampleKey": "a\rb", "UIRequiresFullScreen": True}},
        app="example", notices=notices,
    )
    assert opts.info_plist == {"UIRequiresFullScreen": True}
    assert len(notices) == 1 and "UIExampleKey" in notices[0] and "control character" in notices[0]


def test_a_hand_edited_info_plist_past_32_keys_keeps_the_first_32(tmp_path: Path) -> None:
    """The CLI checks the whole list; a hand edit of config.yaml never met
    that check, and the app's Save then refused every edit of the app
    (the release review's finding 2). Loaded, the excess is left out, said."""
    notices: list[str] = []
    raw = {f"UIExampleKey{i:02}": True for i in range(40)}
    opts = CyanOptions.from_dict({"info_plist": raw}, app="example", notices=notices)
    assert list(opts.info_plist) == list(raw)[:32]
    assert len(notices) == 8 and all("past Graft's limit" in n for n in notices), notices
    assert "UIExampleKey32" in notices[0]


def test_a_hand_edited_list_past_16_kb_keeps_what_fits() -> None:
    notices: list[str] = []
    raw = {f"com.example.entitlement{i}": "x" * 3000 for i in range(8)}
    opts = CyanOptions.from_dict({"export_entitlements": raw}, app="example", notices=notices)
    assert 0 < len(opts.export_entitlements) < 8
    assert len(json.dumps(opts.export_entitlements, separators=(",", ":"))) <= 16 * 1024
    assert len(notices) == 8 - len(opts.export_entitlements)


def test_entitlements_have_no_key_limit_but_size() -> None:
    raw = {f"com.example.entitlement{i}": True for i in range(40)}
    notices: list[str] = []
    assert len(CyanOptions.from_dict({"export_entitlements": raw}, app="example",
                                     notices=notices).export_entitlements) == 40
    assert notices == []


def test_an_empty_text_entitlement_is_refused_as_the_app_refuses_it() -> None:
    """The app's row says "This key needs a value" for empty text; the CLI
    agrees, so a stored value can't block the app's Save. Empty lists and
    dictionaries stay, on both sides."""
    with pytest.raises(ConfigError, match="has an empty value"):
        app_options.check_entitlements({"com.example.entitlement": ""})
    assert app_options.check_entitlements({"a": [], "b": {}}) == {"a": [], "b": {}}


def test_the_notice_reaches_config_notices(temp_config_env: Path) -> None:
    raw = yaml.safe_load(temp_config_env.read_text())
    raw["apps"]["example"]["cyan"]["minimum_ios"] = "8.0"
    temp_config_env.write_text(yaml.safe_dump(raw))
    cfg = load_config(temp_config_env)
    assert cfg.get_app("example").cyan.minimum_ios is None
    assert any(n.startswith("cyan.minimum_ios for example") for n in cfg.notices)


def test_a_none_removes_a_cyan_key_and_leaves_the_others(temp_config_env: Path) -> None:
    set_app_options(temp_config_env, "example", cyan={"app_version": "99.0", "thin": True})
    set_app_options(temp_config_env, "example", cyan={"app_version": None})
    cyan = yaml.safe_load(temp_config_env.read_text())["apps"]["example"]["cyan"]
    assert "app_version" not in cyan
    assert cyan["thin"] is True and cyan["display_name"] == "Example+"


def test_a_version_like_1_10_stays_1_10(temp_config_env: Path) -> None:
    set_app_options(temp_config_env, "example", cyan={"app_version": "1.10"})
    assert "'1.10'" in temp_config_env.read_text(), "written quoted"
    assert load_config(temp_config_env).get_app("example").cyan.app_version == "1.10"
