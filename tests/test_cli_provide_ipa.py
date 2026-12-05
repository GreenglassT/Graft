from __future__ import annotations

import json
import plistlib
import zipfile
from io import StringIO
from pathlib import Path

import pytest

from graft_ipa.config import load_config
from graft_ipa.json_output import JsonEmitter


def _make_ipa(path: Path, *, bundle_id: str, version: str, app_name: str = "X") -> Path:
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(
            f"Payload/{app_name}.app/Info.plist",
            plistlib.dumps({
                "CFBundleIdentifier": bundle_id,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": version,
                "CFBundleName": app_name,
            }),
        )
        zf.writestr(f"Payload/{app_name}.app/{app_name}", b"\x00\x00")
    return path


def test_provide_ipa_json_emits_event_and_copies_file(
    temp_config_env: Path, tmp_path: Path
) -> None:
    from graft_ipa import cli as cli_mod

    cfg = load_config(temp_config_env)
    # The default config has a `example` app with bundle_id com.example.app.
    src = _make_ipa(
        tmp_path / "src.ipa",
        bundle_id="com.example.app",
        version="21.16.2",
    )
    buf = StringIO()
    cli_mod._do_provide_ipa(
        cfg,
        app_name="example",
        source_path=src,
        emitter=JsonEmitter(stream=buf),
    )
    events = [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()]
    ev = next(e for e in events if e["type"] == "ipa-provided")
    assert ev["app"] == "example"
    assert ev["bundle_id"] == "com.example.app"
    assert ev["version"] == "21.16.2"
    assert ev["filename"] == "com.example.app_21.16.2.ipa"
    assert ev["size_bytes"] > 0
    assert Path(ev["path"]).exists()


def test_provide_ipa_unknown_app_raises_configerror(
    temp_config_env: Path, tmp_path: Path
) -> None:
    from graft_ipa import cli as cli_mod
    from graft_ipa.errors import ConfigError

    cfg = load_config(temp_config_env)
    src = _make_ipa(tmp_path / "x.ipa", bundle_id="com.x.y", version="1.0")
    with pytest.raises(ConfigError):
        cli_mod._do_provide_ipa(
            cfg, app_name="not-a-real-app", source_path=src,
            emitter=JsonEmitter(stream=StringIO()),
        )


def test_provide_ipa_bundle_id_mismatch_propagates(
    temp_config_env: Path, tmp_path: Path
) -> None:
    from graft_ipa import cli as cli_mod
    from graft_ipa.errors import IPAValidationError

    cfg = load_config(temp_config_env)
    # `example` expects com.example.app — give it Bravo instead.
    src = _make_ipa(tmp_path / "x.ipa", bundle_id="com.bravo.app", version="1.0")
    with pytest.raises(IPAValidationError):
        cli_mod._do_provide_ipa(
            cfg, app_name="example", source_path=src,
            emitter=JsonEmitter(stream=StringIO()),
        )


def test_cached_ipa_json_reports_exists_true(
    temp_config_env: Path, tmp_path: Path
) -> None:
    from graft_ipa import cli as cli_mod

    cfg = load_config(temp_config_env)
    # Stage one first so find_in_cache has something to return.
    src = _make_ipa(
        tmp_path / "src.ipa",
        bundle_id="com.example.app",
        version="21.16.2",
    )
    cli_mod._do_provide_ipa(
        cfg, app_name="example", source_path=src,
        emitter=JsonEmitter(stream=StringIO()),
    )

    buf = StringIO()
    cli_mod._do_cached_ipa(cfg, app_name="example", emitter=JsonEmitter(stream=buf))
    events = [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()]
    ev = next(e for e in events if e["type"] == "cached-ipa")
    assert ev["app"] == "example"
    assert ev["exists"] is True
    assert ev["bundle_id"] == "com.example.app"
    assert ev["version"] == "21.16.2"
    assert ev["filename"] == "com.example.app_21.16.2.ipa"
    assert ev["size_bytes"] > 0


def test_cached_ipa_json_reports_exists_false_when_empty(temp_config_env: Path) -> None:
    from graft_ipa import cli as cli_mod

    cfg = load_config(temp_config_env)
    buf = StringIO()
    cli_mod._do_cached_ipa(cfg, app_name="example", emitter=JsonEmitter(stream=buf))
    events = [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()]
    ev = next(e for e in events if e["type"] == "cached-ipa")
    assert ev["app"] == "example"
    assert ev["exists"] is False
    assert "filename" not in ev
    assert "path" not in ev


def test_cached_ipa_unknown_app_raises_configerror(temp_config_env: Path) -> None:
    from graft_ipa import cli as cli_mod
    from graft_ipa.errors import ConfigError

    cfg = load_config(temp_config_env)
    with pytest.raises(ConfigError):
        cli_mod._do_cached_ipa(
            cfg, app_name="not-a-real-app", emitter=JsonEmitter(stream=StringIO())
        )


# --- what builds use rather than the IPA just staged (the 2.6 hands-on's F1) --------


def _provide_events(args: list[str]) -> tuple[int, list[dict]]:
    from typer.testing import CliRunner

    from graft_ipa import cli as cli_mod

    result = CliRunner().invoke(cli_mod.app, ["--json", *args])
    return result.exit_code, [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def _provided(events: list[dict]) -> dict:
    (event,) = [e for e in events if e["type"] == "ipa-provided"]
    return event


def test_an_older_ipa_says_builds_use_the_newer_copy(temp_config_env: Path, tmp_path: Path) -> None:
    """Dropped on the app's page with 1.1 staged, 1.0 stages, and builds
    keep using 1.1: the event says so, by `--inspect-ipa`'s rule."""
    cfg = load_config(temp_config_env)
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    _make_ipa(cfg.cache_dir / "com.example.app_1.1.ipa", bundle_id="com.example.app", version="1.1")
    older = _make_ipa(tmp_path / "Example 1.0.ipa", bundle_id="com.example.app", version="1.0")

    code, events = _provide_events(["--provide-ipa", str(older), "--app", "example"])

    assert code == 0, events
    assert (_provided(events)["version"], _provided(events)["builds_from_instead"]) == ("1.0", "1.1")


def test_by_version_not_by_text(temp_config_env: Path, tmp_path: Path) -> None:
    """1.9 is older than 1.10, which a comparison of text gets backwards."""
    cfg = load_config(temp_config_env)
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    _make_ipa(cfg.cache_dir / "com.example.app_1.9.ipa", bundle_id="com.example.app", version="1.9")
    newer = _make_ipa(tmp_path / "Example 1.10.ipa", bundle_id="com.example.app", version="1.10")

    _, events = _provide_events(["--provide-ipa", str(newer), "--app", "example"])

    assert _provided(events)["builds_from_instead"] is None


def test_the_newest_or_only_copy_is_what_builds_use(temp_config_env: Path, tmp_path: Path) -> None:
    only = _make_ipa(tmp_path / "Example.ipa", bundle_id="com.example.app", version="1.0")

    _, events = _provide_events(["--provide-ipa", str(only), "--app", "example"])

    assert "builds_from_instead" in _provided(events)
    assert _provided(events)["builds_from_instead"] is None


def test_with_hold_builds_use_it(temp_config_env: Path, tmp_path: Path) -> None:
    """`--hold` holds the app at the staged version, so nothing else is used."""
    cfg = load_config(temp_config_env)
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    _make_ipa(cfg.cache_dir / "com.example.app_1.1.ipa", bundle_id="com.example.app", version="1.1")
    older = _make_ipa(tmp_path / "Example 1.0.ipa", bundle_id="com.example.app", version="1.0")

    code, events = _provide_events(["--provide-ipa", str(older), "--app", "example", "--hold"])

    assert code == 0, events
    assert _provided(events)["builds_from_instead"] is None
    assert [e["version"] for e in events if e["type"] == "appstore-hold"] == ["1.0"]
    assert load_config(temp_config_env).get_app("example").preferred_version == "1.0"


def test_a_held_app_says_the_version_it_is_held_at(temp_config_env: Path, tmp_path: Path) -> None:
    from graft_ipa.config import set_app_options

    cfg = load_config(temp_config_env)
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    _make_ipa(cfg.cache_dir / "com.example.app_1.0.ipa", bundle_id="com.example.app", version="1.0")
    set_app_options(temp_config_env, "example", preferred_version="1.0")
    newer = _make_ipa(tmp_path / "Example 1.1.ipa", bundle_id="com.example.app", version="1.1")

    _, events = _provide_events(["--provide-ipa", str(newer), "--app", "example"])

    assert _provided(events)["builds_from_instead"] == "1.0"


def test_a_person_is_told_too(temp_config_env: Path, tmp_path: Path) -> None:
    from typer.testing import CliRunner

    from graft_ipa import cli as cli_mod

    cfg = load_config(temp_config_env)
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    _make_ipa(cfg.cache_dir / "com.example.app_1.1.ipa", bundle_id="com.example.app", version="1.1")
    older = _make_ipa(tmp_path / "Example 1.0.ipa", bundle_id="com.example.app", version="1.0")

    result = CliRunner().invoke(cli_mod.app, ["--provide-ipa", str(older), "--app", "example"])

    assert result.exit_code == 0, result.output
    assert "builds use 1.1 instead; add --hold to build from this one" in " ".join(result.stdout.split())


def test_a_get_reports_no_such_field(temp_config_env: Path, tmp_path: Path) -> None:
    """`--appstore-get` stages through the same `_stage_ipa`, and a get of a
    chosen version holds right after: the field is `--provide-ipa`'s alone."""
    from graft_ipa import cli as cli_mod

    cfg = load_config(temp_config_env)
    src = _make_ipa(tmp_path / "src.ipa", bundle_id="com.example.app", version="1.0")
    buf = StringIO()

    cli_mod._stage_ipa(cfg, app_name="example", source_path=src, emitter=JsonEmitter(stream=buf))

    (event,) = [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()]
    assert "builds_from_instead" not in event
