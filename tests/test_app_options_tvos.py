"""What an Apple TV app can't use (spec §2.4): Edit App's icon, Remove the
Apple Watch app, Show its Documents in Files, LiveContainer, Strip
supported devices (cyan's `-u`, an iOS key) and Fakesign for an export
(cyan's `-s`, for TrollStore, which is iPhone and iPad only: the 2.6
hands-on's P2), each refused with "Not for Apple TV apps"; and tweaks,
refused when attached and at build."""

from __future__ import annotations

from pathlib import Path

import pytest
import yaml

from graft_ipa import app_options, cyan_runner
from graft_ipa import cli as cli_mod
from graft_ipa.config import AppConfig, CyanOptions, load_config
from graft_ipa.errors import ConfigError, CyanError


def _tv(**cyan) -> AppConfig:
    return AppConfig(name="tvexample", bundle_id="com.example.tv", preferred_version="latest",
                     tweaks=[], cyan=CyanOptions(**cyan), platform="tvos")


def test_the_locked_fields_and_their_reason() -> None:
    assert app_options.TVOS_LOCKED == frozenset({
        "icon", "remove_watch_app", "enable_documents", "lc_bundle_id", "strip_supported_devices",
        "export_fakesign",
    })
    assert app_options.TVOS_REASON == "Not for Apple TV apps"


def test_cyan_gets_neither_u_nor_k_nor_w_nor_d_for_a_tvos_app(tmp_path) -> None:
    opts = CyanOptions(strip_supported_devices=True, icon="icon.png", remove_watch_app=True,
                       enable_documents=True, app_version="2.0", minimum_ios="17.0")
    locked = app_options.for_platform(opts, "tvos")
    assert (locked.strip_supported_devices, locked.icon, locked.remove_watch_app,
            locked.enable_documents) == (False, None, False, False)
    assert (locked.app_version, locked.minimum_ios) == ("2.0", "17.0")
    assert app_options.for_platform(opts, "ios") == opts


def test_cyan_gets_no_s_for_a_tvos_app_s_export() -> None:
    """Hands-on P2: TrollStore installs iPhone and iPad apps only, so a
    tvOS app's export isn't fakesigned for it; the export's entitlements stay."""
    opts = CyanOptions(export_fakesign=True, export_entitlements={"get-task-allow": True})
    exported = app_options.for_platform(app_options.for_target(opts, "export"), "tvos")
    assert exported.export_fakesign is False
    assert exported.export_entitlements == {"get-task-allow": True}
    assert app_options.for_platform(opts, "ios").export_fakesign is True


def test_a_tvos_app_s_export_with_fakesign_in_its_config_isnt_fakesigned(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    """A tvOS app whose config.yaml has `export_fakesign: true` (written by
    hand, or before the refusal) exports unsigned: cyan gets no `-s`, the
    export doesn't say fakesigned, and the cyan stage says why it skipped it."""
    from graft_ipa.config import add_app, set_app_options

    from .test_cli_export_ipa import _export, _setup
    from .test_ipa_platform import TVOS_PLIST, make_ipa, tvos_binary

    reached: list[str] = []
    world = _setup(tmp_path, monkeypatch, reached, free=False)
    add_app(world.path, "tvexample", {"bundle_id": "com.example.tv", "delivery": "sideload",
                                      "platform": "tvos"})
    # As config.py writes it: the CLI's own refusal is what's under test elsewhere.
    set_app_options(world.path, "tvexample", cyan={"export_fakesign": True})
    make_ipa(world.cache_dir / "com.example.tv_1.0_tvos.ipa", plist=TVOS_PLIST, binary=tvos_binary(),
             bundle_id="com.example.tv")
    cfg = load_config(world.path)
    assert cfg.apps["tvexample"].cyan.export_fakesign is True, "premise: config.yaml has it on"
    seen: list[CyanOptions] = []
    stand_in = cli_mod.run_cyan

    def cyan(c, app, src, dst, *, dry_run=False):
        seen.append(app.cyan)
        return stand_in(c, app, src, dst, dry_run=dry_run)

    monkeypatch.setattr(cli_mod, "run_cyan", cyan)
    dest = tmp_path / "Exports"
    dest.mkdir()

    events, error = _export(cfg, dest / "Example TV.ipa", app="tvexample")

    assert error is None, error
    assert reached == []
    assert seen and seen[-1].export_fakesign is False, "cyan was asked to fakesign"
    exported = [e for e in events if e["type"] == "ipa-exported"]
    assert exported and exported[0]["fakesigned"] is False
    (end,) = [e for e in events if e["type"] == "stage" and e["name"] == "cyan" and e["status"] == "end"]
    assert {"field": "export_fakesign", "reason": "Not for Apple TV apps"} in end["options_skipped"]


def test_the_build_log_says_why_a_locked_field_was_skipped() -> None:
    opts = CyanOptions(icon="icon.png", app_version="2.0")
    applied, skipped = app_options.report(opts, "sideload", platform="tvos")
    assert applied == ["app_version"]
    assert skipped == [{"field": "icon", "reason": "Not for Apple TV apps"}]


def _tv_config(cfg_path: Path) -> None:
    raw = yaml.safe_load(cfg_path.read_text())
    raw["apps"]["tvexample"] = {"bundle_id": "com.example.tv", "platform": "tvos"}
    cfg_path.write_text(yaml.safe_dump(raw))


@pytest.mark.parametrize("field", [
    {"remove_watch_app": True}, {"enable_documents": True},
    {"lc_bundle_id": "com.kdt.livecontainer"}, {"strip_supported_devices": True},
    {"delivery": "livecontainer"}, {"export_fakesign": True},
])
def test_set_app_options_refuses_a_locked_field_for_a_tvos_app(temp_config_env: Path, field) -> None:
    _tv_config(temp_config_env)
    with pytest.raises(ConfigError, match="Not for Apple TV apps"):
        cli_mod._do_set_app_options(load_config(temp_config_env), app_name="tvexample", **field)


def test_set_app_options_still_takes_what_a_tvos_app_uses(temp_config_env: Path) -> None:
    _tv_config(temp_config_env)
    cli_mod._do_set_app_options(load_config(temp_config_env), app_name="tvexample",
                                app_version="2.0", minimum_ios="17.0", display_name="TV Example")
    app = load_config(temp_config_env).apps["tvexample"]
    assert (app.cyan.app_version, app.cyan.minimum_ios) == ("2.0", "17.0")


def test_turning_a_locked_switch_off_is_allowed(temp_config_env: Path) -> None:
    _tv_config(temp_config_env)
    cli_mod._do_set_app_options(load_config(temp_config_env), app_name="tvexample",
                                strip_supported_devices=False)


# --- tweaks -----------------------------------------------------------------

def test_attaching_a_tweak_to_a_tvos_app_is_refused(temp_config_env: Path) -> None:
    _tv_config(temp_config_env)
    cfg = load_config(temp_config_env)
    cfg.tweaks_dir.mkdir(parents=True, exist_ok=True)
    (cfg.tweaks_dir / "example.dylib").write_bytes(b"x")
    with pytest.raises(ConfigError) as e:
        cli_mod._do_attach_tweak(cfg, app_name="tvexample", filename="example.dylib")
    assert e.value.message == ("Tweaks are built for iPhone and iPad; they don't load in an "
                               "Apple TV app.")
    assert load_config(temp_config_env).apps["tvexample"].tweaks == []


def test_a_tvos_build_with_tweaks_is_refused_before_cyan_runs(temp_config_env: Path, tmp_path) -> None:
    cfg = load_config(temp_config_env)
    app = AppConfig(name="tvexample", bundle_id="com.example.tv", preferred_version="latest",
                    tweaks=["example.dylib"], cyan=CyanOptions(), platform="tvos")
    with pytest.raises(CyanError, match="Tweaks are built for iPhone and iPad"):
        cyan_runner.build_command(cfg, app, tmp_path / "in.ipa", tmp_path / "out.ipa",
                                  workdir=tmp_path)


def test_describe_publishes_the_locked_fields(contract: dict) -> None:
    assert set(contract["tvos_locked_fields"]) == set(app_options.TVOS_LOCKED)
    assert contract["tvos_locked_reason"] == "Not for Apple TV apps"


# --- Build for this Mac refuses an Apple TV app (review S6) --------------------

def test_a_build_for_this_mac_refuses_a_tvos_app(temp_config_env: Path, capsys) -> None:
    import json as _json

    from graft_ipa.build_log import BuildLog
    from graft_ipa.json_output import JsonEmitter

    _tv_config(temp_config_env)
    cfg = load_config(temp_config_env)
    with pytest.raises(ConfigError, match="Apple TV app doesn't run on a Mac"):
        cli_mod._build_one(cfg=cfg, log=BuildLog(cfg.state_dir / "log.sqlite"), app_name="tvexample",
                           dry_run=True, skip_install=True, skip_decrypt_check=True, verbose=False,
                           device=None, for_playcover=True, emitter=JsonEmitter())
    events = [_json.loads(line) for line in capsys.readouterr().out.splitlines() if line.startswith("{")]
    assert next(e for e in events if e["type"] == "build-end")["ok"] is False


def test_install_to_mac_refuses_a_tvos_ipa(temp_config_env: Path) -> None:
    from .test_ipa_platform import TVOS_PLIST, make_ipa, tvos_binary

    cfg = load_config(temp_config_env)
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    make_ipa(cfg.cache_dir / "com.example.tv_1.0_tvos.ipa", plist=TVOS_PLIST, binary=tvos_binary(),
             bundle_id="com.example.tv")
    with pytest.raises(ConfigError, match="Apple TV app doesn't run on a Mac"):
        cli_mod._do_install_to_mac(cfg, filename="com.example.tv_1.0_tvos.ipa")
