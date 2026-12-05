"""`--set-app-options`' advanced fields (spec §3, §8, §10).

The flags go through the real typer layer; refusals are asserted on the
`ConfigError` itself, since rich wraps a long message on the terminal."""

from __future__ import annotations

import json
import os
from io import StringIO
from pathlib import Path

import pytest
import yaml
from typer.testing import CliRunner

from graft_ipa import app_icons, app_options
from graft_ipa import cli as cli_mod
from graft_ipa.cli import app as cli_app
from graft_ipa.config import load_config, set_app_options
from graft_ipa.errors import ConfigError
from graft_ipa.json_output import APP_OPTION_FIELDS, CYAN_OPTION_FIELDS, JsonEmitter


def _run(*args: str):
    return CliRunner().invoke(cli_app, ["--json", "--set-app-options", "--app", "example", *args])


def _events(stdout: str) -> list[dict]:
    return [json.loads(line) for line in stdout.splitlines() if line.startswith("{")]


def _changed(result) -> list[str]:
    (event,) = [e for e in _events(result.stdout) if e["type"] == "app-updated"]
    return event["changed"]


def _warnings(result) -> list[str]:
    return [e["line"] for e in _events(result.stdout)
            if e["type"] == "log" and e.get("source") == "warning"]


def _cyan(cfg_path: Path) -> dict:
    return yaml.safe_load(cfg_path.read_text())["apps"]["example"]["cyan"]


def _set(temp_config_env: Path, **fields) -> None:
    cli_mod._do_set_app_options(load_config(temp_config_env), app_name="example",
                                emitter=JsonEmitter(stream=StringIO()), **fields)


SETS = [
    (["--app-version", "99.0"], "app_version", "99.0"),
    (["--minimum-ios", "15.0"], "minimum_ios", "15.0"),
    (["--remove-watch-app"], "remove_watch_app", True),
    (["--enable-documents"], "enable_documents", True),
    (["--thin"], "thin", True),
    (["--info-plist", '{"UIRequiresFullScreen": true}'], "info_plist", {"UIRequiresFullScreen": True}),
    (["--export-fakesign"], "export_fakesign", True),
    (["--export-entitlements", '{"get-task-allow": true}'], "export_entitlements",
     {"get-task-allow": True}),
]
CLEARS = {
    "app_version": ["--app-version", ""], "minimum_ios": ["--minimum-ios", ""],
    "remove_watch_app": ["--no-remove-watch-app"], "enable_documents": ["--no-enable-documents"],
    "thin": ["--no-thin"], "info_plist": ["--info-plist", "{}"],
    "export_fakesign": ["--no-export-fakesign"], "export_entitlements": ["--export-entitlements", "{}"],
}


def test_the_nine_fields_are_app_option_fields() -> None:
    assert set(app_options.FIELDS) <= CYAN_OPTION_FIELDS <= APP_OPTION_FIELDS


@pytest.mark.parametrize("args, field, stored", SETS)
def test_each_flag_sets_its_field_and_reports_exactly_it(
    temp_config_env: Path, args: list[str], field: str, stored: object
) -> None:
    result = _run(*args)
    assert result.exit_code == 0, result.output
    assert _changed(result) == [field]
    cyan = _cyan(temp_config_env)
    assert cyan[field] == stored
    assert cyan["display_name"] == "Example+", "the rest of the cyan block is untouched"


@pytest.mark.parametrize("args, field, stored", SETS)
def test_each_flag_clears_its_field(
    temp_config_env: Path, args: list[str], field: str, stored: object
) -> None:
    assert _run(*args).exit_code == 0
    result = _run(*CLEARS[field])
    assert result.exit_code == 0, result.output
    assert _changed(result) == [field]
    assert field not in _cyan(temp_config_env), "a cleared field is the key's absence"


def test_a_stray_advanced_flag_beside_another_verb_is_refused(temp_config_env: Path) -> None:
    # A verb below the stray-flag gate: `--list` sits above it, and ignores
    # verb-only flags by design (`_StrayFlagGate`).
    result = CliRunner().invoke(cli_app, ["--json", "--add-app-manual", "--name", "other",
                                          "--bundle-id", "com.example.other", "--thin"])
    assert result.exit_code == 2
    assert "--thin is not valid with --add-app-manual" in " ".join(result.output.split())
    assert "other" not in load_config(temp_config_env).apps


@pytest.mark.parametrize("args, field", [
    (["--minimum-ios", "15.0"], "minimum_ios"),
    (["--enable-documents"], "enable_documents"),
])
def test_a_field_livecontainer_doesnt_use_saves_with_a_warning(
    temp_config_env: Path, args: list[str], field: str
) -> None:
    assert _run("--delivery", "livecontainer").exit_code == 0
    result = _run(*args)
    assert result.exit_code == 0, result.output
    assert _changed(result) == [field]
    (warning,) = _warnings(result)
    assert warning.startswith(f"example is delivered by LiveContainer, and {field} has no effect there: ")


def test_a_key_livecontainer_ignores_saves_with_its_note(temp_config_env: Path) -> None:
    assert _run("--delivery", "livecontainer").exit_code == 0
    result = _run("--info-plist", '{"UIRequiresFullScreen": true, "UIDeviceFamily": [1, 2]}')
    assert result.exit_code == 0, result.output
    assert _warnings(result) == [
        "example's UIRequiresFullScreen: No effect in LiveContainer: iOS uses LiveContainer's own setting."
    ]


def test_export_only_fields_save_without_a_warning(temp_config_env: Path) -> None:
    assert _run("--delivery", "livecontainer").exit_code == 0
    assert _warnings(_run("--export-fakesign")) == []


@pytest.mark.parametrize("fields, says", [
    ({"app_version": "1.2.3.4"}, "--app-version must be one to three whole numbers"),
    ({"minimum_ios": "8.0"}, "--minimum-ios must be an iOS version from 9 to 40"),
    ({"info_plist": '{"CFBundleIdentifier": "com.example.other"}'},
     "--info-plist can't set CFBundleIdentifier: Graft sets this itself: use Keep bundle id."),
    ({"info_plist": '{"UIRequiresFullScreen": null}'}, "null"),
    ({"info_plist": '{"A": 1, "A": 2}'}, "--info-plist names A twice"),
    ({"info_plist": "[1, 2]"}, "--info-plist must be a JSON object"),
    ({"info_plist": json.dumps({f"K{i}": True for i in range(33)})}, "at most 32"),
    ({"info_plist": json.dumps({"K": "x" * 17000})}, "larger than 16 KB"),
    ({"export_entitlements": '{"a": null}'}, "null"),
    ({"icon": "/nonexistent/icon.png"}, "isn't a file"),
])
def test_a_refused_value_writes_nothing(temp_config_env: Path, fields: dict, says: str) -> None:
    before = temp_config_env.read_bytes()
    with pytest.raises(ConfigError) as exc:
        _set(temp_config_env, **fields)
    assert says in exc.value.message
    assert temp_config_env.read_bytes() == before


def test_a_field_extra_args_already_passes_is_refused(temp_config_env: Path) -> None:
    set_app_options(temp_config_env, "example", cyan={"extra_args": ["-u", "-v", "1.0"]})
    with pytest.raises(ConfigError) as exc:
        _set(temp_config_env, app_version="99.0")
    assert exc.value.message == (
        "cyan.extra_args for example already passes -v, which sets app_version too"
    )
    assert "remove '-v'" in exc.value.hint
    _set(temp_config_env, app_version="")  # a clear never conflicts


def test_show_its_documents_is_refused_beside_an_extra_args_plist(temp_config_env: Path) -> None:
    set_app_options(temp_config_env, "example", cyan={"extra_args": ["-l", "/x.plist"]})
    with pytest.raises(ConfigError) as exc:
        _set(temp_config_env, enable_documents=True)
    assert exc.value.message == (
        "cyan.extra_args for example already passes -l, which sets enable_documents too"
    )


def test_a_real_the_app_sends_back_whole_stays_a_real(temp_config_env: Path) -> None:
    set_app_options(temp_config_env, "example", cyan={"info_plist": {"Scale": 2.0}})
    _set(temp_config_env, info_plist='{"Scale": 2, "UIRequiresFullScreen": true}')
    assert type(_cyan(temp_config_env)["info_plist"]["Scale"]) is float


def test_add_app_writes_none_of_the_new_keys(temp_config_env: Path) -> None:
    assert not set(cli_mod._default_cyan_block("Example")) & set(app_options.FIELDS)
    result = CliRunner().invoke(cli_app, ["--json", "--add-app-manual", "--name", "other",
                                          "--bundle-id", "com.example.other"])
    assert result.exit_code == 0, result.output
    other = yaml.safe_load(temp_config_env.read_text())["apps"]["other"]
    assert not set(other.get("cyan") or {}) & set(app_options.FIELDS)


# --- the icon -----------------------------------------------------------------------

Image = pytest.importorskip("PIL.Image")


def _png(tmp_path: Path, mode="RGB", color=(10, 20, 30), name="icon.png") -> Path:
    path = tmp_path / name
    Image.new(mode, (256, 256), color).save(path, "PNG")
    return path


def test_an_icon_is_copied_then_named_in_config(temp_config_env: Path, tmp_path: Path) -> None:
    result = _run("--icon", str(_png(tmp_path)))
    assert result.exit_code == 0, result.output
    assert _changed(result) == ["icon"]
    name = _cyan(temp_config_env)["icon"]
    assert (app_icons.icons_dir() / name).is_file()


def _age(name: str) -> None:
    """Make the release of Graft's copy `name` older than the sweep's grace."""
    marker = app_icons.icons_dir() / (name + app_icons.RELEASED)
    past = marker.stat().st_mtime - app_icons.SWEEP_GRACE - 60
    os.utime(marker, (past, past))


def _copies() -> list[str]:
    """Graft's icon copies, without their release markers."""
    return sorted(p.name for p in app_icons.icons_dir().iterdir() if p.suffix == ".png")


def _age_copy(name: str, days: int = 2) -> None:
    path = app_icons.icons_dir() / name
    past = path.stat().st_mtime - days * 86400
    os.utime(path, (past, past))


def test_an_icon_set_days_ago_and_then_replaced_is_kept_through_the_grace(
    temp_config_env: Path, tmp_path: Path
) -> None:
    """The grace counts from the save that let the copy go, not from when it
    was stored (the verification of 795dd7c0): a build that loaded the
    config before this save still finds it."""
    _set(temp_config_env, icon=str(_png(tmp_path)))
    old = _cyan(temp_config_env)["icon"]
    _age_copy(old)
    _set(temp_config_env, icon=str(_png(tmp_path, color=(200, 0, 0), name="red.png")))
    assert (app_icons.icons_dir() / old).is_file()


def test_a_copy_no_config_let_go_of_is_never_swept(temp_config_env: Path, tmp_path: Path) -> None:
    """The icons folder is shared by every config: a copy only another config
    names, however old, isn't this one's to delete."""
    theirs = app_icons.store(_png(tmp_path, color=(0, 0, 200), name="theirs.png"), "elsewhere")
    _age_copy(theirs.name, days=30)
    _set(temp_config_env, app_version="99.0")
    assert theirs.path.is_file()


def test_a_new_icon_leaves_the_old_copy_until_a_sweep_past_the_grace(
    temp_config_env: Path, tmp_path: Path
) -> None:
    """A build that loaded config.yaml before the change still passes the old
    copy to cyan (the release review's finding 8): it stays for a day."""
    _set(temp_config_env, icon=str(_png(tmp_path)))
    old = _cyan(temp_config_env)["icon"]
    _set(temp_config_env, icon=str(_png(tmp_path, color=(200, 0, 0), name="red.png")))
    new = _cyan(temp_config_env)["icon"]
    assert new != old
    assert _copies() == sorted([new, old])
    _age(old)
    _set(temp_config_env, app_version="99.0")  # any later save sweeps
    assert _copies() == [new]


def test_a_copy_two_apps_name_stays_while_either_names_it(temp_config_env: Path, tmp_path: Path) -> None:
    """Names compare without case (APFS), and `my.app` and `my_app` map to one
    name (the release review's finding 7): one app letting go of the shared
    copy mustn't delete the other's."""
    _set(temp_config_env, icon=str(_png(tmp_path)))
    name = _cyan(temp_config_env)["icon"]
    raw = yaml.safe_load(temp_config_env.read_text())
    other = dict(raw["apps"]["example"], bundle_id="com.example.other")
    other.setdefault("cyan", {})["icon"] = name.upper().replace(".PNG", ".png")
    raw["apps"]["other"] = other
    temp_config_env.write_text(yaml.safe_dump(raw, sort_keys=False))

    result = _run("--icon", "")

    assert result.exit_code == 0, result.output
    assert (app_icons.icons_dir() / name).is_file(), "the other app still names it"


def test_choosing_the_same_image_again_keeps_its_copy(temp_config_env: Path, tmp_path: Path) -> None:
    _set(temp_config_env, icon=str(_png(tmp_path)))
    name = _cyan(temp_config_env)["icon"]
    _set(temp_config_env, icon=str(_png(tmp_path, name="again.png")))
    assert _cyan(temp_config_env)["icon"] == name
    assert (app_icons.icons_dir() / name).is_file()


def test_a_failed_config_write_leaves_the_new_copy_to_the_sweep(
    temp_config_env: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def broken(*args, **kwargs):
        raise ConfigError("the disk is full")

    real = cli_mod.set_app_options
    monkeypatch.setattr(cli_mod, "set_app_options", broken)
    with pytest.raises(ConfigError):
        _set(temp_config_env, icon=str(_png(tmp_path)))
    (stray,) = (app_icons.icons_dir() / name for name in _copies())
    assert "icon" not in _cyan(temp_config_env)
    monkeypatch.setattr(cli_mod, "set_app_options", real)
    _age(stray.name)
    _set(temp_config_env, app_version="99.0")
    assert not stray.exists()


def test_removing_the_icon_lets_the_sweep_take_its_copy(temp_config_env: Path, tmp_path: Path) -> None:
    _set(temp_config_env, icon=str(_png(tmp_path)))
    name = _cyan(temp_config_env)["icon"]
    result = _run("--icon", "")
    assert result.exit_code == 0 and _changed(result) == ["icon"]
    assert "icon" not in _cyan(temp_config_env)
    assert (app_icons.icons_dir() / name).exists(), "inside the grace"
    _age(name)
    _set(temp_config_env, app_version="99.0")
    assert not (app_icons.icons_dir() / name).exists()


def test_a_transparent_icon_saves_with_a_warning(temp_config_env: Path, tmp_path: Path) -> None:
    result = _run("--icon", str(_png(tmp_path, mode="RGBA", color=(0, 0, 0, 0))))
    assert result.exit_code == 0
    assert _warnings(result) == ["Transparent parts show black on the Home Screen."]


def _app_event(cfg_path: Path) -> dict:
    result = CliRunner().invoke(cli_app, ["--json", "--list"])
    assert result.exit_code == 0, result.output
    (event,) = [e for e in _events(result.stdout) if e["type"] == "app" and e["name"] == "example"]
    return event


def test_the_app_event_carries_every_new_field_unset(temp_config_env: Path) -> None:
    event = _app_event(temp_config_env)
    assert {k: event[k] for k in app_options.FIELDS} == {
        "app_version": None, "minimum_ios": None, "icon": None, "info_plist": {},
        "export_entitlements": {}, "remove_watch_app": False, "enable_documents": False,
        "export_fakesign": False, "thin": False,
    }


def test_the_app_event_carries_what_is_set_and_the_icons_full_path(
    temp_config_env: Path, tmp_path: Path
) -> None:
    _set(temp_config_env, app_version="99.0", thin=True, info_plist='{"UIDeviceFamily": [1, 2]}',
         icon=str(_png(tmp_path)))
    event = _app_event(temp_config_env)
    assert (event["app_version"], event["thin"]) == ("99.0", True)
    assert event["info_plist"] == {"UIDeviceFamily": [1, 2]}
    assert event["icon"] == str(app_icons.icons_dir() / _cyan(temp_config_env)["icon"])


def test_describe_publishes_the_tables(contract: dict) -> None:
    assert contract["app_option_targets"] == {
        f: sorted(app_options.APPLIES[f]) for f in app_options.FIELDS
    }
    assert [e["label"] for e in contract["info_plist_add_menu"]] == [
        e.label for e in app_options.ADD_MENU
    ]
    assert contract["info_plist_keys"]["UIRequiresFullScreen"]["effects"]["livecontainer"] == "none"
    assert contract["info_plist_other_key_notes"]["livecontainer"].startswith(
        "Graft doesn't know if LiveContainer uses this key.")
    reasons = {r.get("key") or r["prefix"] + "*": r["reason"] for r in contract["info_plist_reserved"]}
    assert reasons["CFBundleIdentifier"] == "Graft sets this itself: use Keep bundle id."
    assert reasons["LC*"] == "LiveContainer uses keys that start with LC for itself."


def test_describe_lists_the_flags_and_their_negations(contract: dict) -> None:
    assert {
        "--app-version", "--minimum-ios", "--icon", "--remove-watch-app", "--no-remove-watch-app",
        "--enable-documents", "--no-enable-documents", "--thin", "--no-thin", "--info-plist",
        "--export-fakesign", "--no-export-fakesign", "--export-entitlements",
    } <= set(contract["flags"])


def test_remove_app_deletes_its_icon_copy_past_the_grace(temp_config_env: Path, tmp_path: Path) -> None:
    _set(temp_config_env, icon=str(_png(tmp_path)))
    copy = app_icons.icons_dir() / _cyan(temp_config_env)["icon"]
    cli_mod._do_remove_app(load_config(temp_config_env), app_name="example",
                           emitter=JsonEmitter(stream=StringIO()))
    assert copy.exists(), "inside the grace"
    _age(copy.name)
    cli_mod._sweep_icons(temp_config_env)
    assert not copy.exists()


def test_a_save_warns_only_about_keys_it_adds_or_changes(temp_config_env: Path) -> None:
    set_app_options(temp_config_env, "example", delivery="livecontainer",
                    cyan={"info_plist": {"UIRequiresFullScreen": True}})
    cfg = load_config(temp_config_env)
    out = StringIO()
    cli_mod._do_set_app_options(cfg, app_name="example", emitter=JsonEmitter(stream=out),
                                info_plist='{"UIRequiresFullScreen": true, "GCSupportsGameMode": true}')
    said = [json.loads(line)["line"] for line in out.getvalue().splitlines()
            if json.loads(line).get("source") == "warning"]
    assert [w.split(":")[0] for w in said] == ["example's GCSupportsGameMode"]
