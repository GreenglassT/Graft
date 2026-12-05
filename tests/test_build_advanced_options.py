"""Each build hands cyan only what its target uses, and says so (spec §9.2,
§9.3, §9.5). Built on `test_cli_export_ipa`'s world: cyan is a stand-in and
every way to a device fails the test."""

from __future__ import annotations

import json
from io import StringIO
from pathlib import Path

import pytest

from graft_ipa import app_options
from graft_ipa import cli as cli_mod
from graft_ipa.build_log import BuildLog
from graft_ipa.config import load_config, set_app_options
from graft_ipa.errors import CyanError
from graft_ipa.json_output import JsonEmitter

from .test_cli_export_ipa import _export, _setup


@pytest.fixture
def reached() -> list[str]:
    return []


@pytest.fixture
def world(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, reached: list[str]):
    cfg = _setup(tmp_path, monkeypatch, reached, free=False)
    stand_in = cli_mod.run_cyan
    seen: list = []

    def cyan(c, app, src, dst, *, dry_run=False):
        seen.append(app.cyan)
        return stand_in(c, app, src, dst, dry_run=dry_run)

    monkeypatch.setattr(cli_mod, "run_cyan", cyan)
    cfg.seen = seen  # type: ignore[attr-defined]
    return cfg


ADVANCED = {"app_version": "99.0", "minimum_ios": "15.0", "enable_documents": True,
            "export_fakesign": True, "export_entitlements": {"get-task-allow": True}}


def _with(cfg, app: str):
    set_app_options(cfg.path, app, cyan=ADVANCED)
    fresh = load_config(cfg.path)
    fresh.seen = cfg.seen  # type: ignore[attr-defined]
    return fresh


def _build(cfg, app: str, *, dry_run=False, for_playcover=False, json_mode=True) -> list[dict]:
    out = StringIO()
    cli_mod._build_one(
        cfg=cfg, log=BuildLog(cfg.state_dir / "log.sqlite"), app_name=app, dry_run=dry_run,
        skip_install=True, skip_decrypt_check=False, verbose=False, device=None,
        for_playcover=for_playcover, emitter=JsonEmitter(stream=out) if json_mode else None,
    )
    return [json.loads(line) for line in out.getvalue().splitlines() if line.strip()]


def _cyan_end(events: list[dict]) -> dict:
    (end,) = [e for e in events if e["type"] == "stage" and e["name"] == "cyan" and e["status"] == "end"]
    return end


def test_a_livecontainer_build_hands_cyan_only_what_it_uses(world, reached) -> None:
    cfg = _with(world, "other")
    events = _build(cfg, "other")
    assert reached == []
    assert cfg.seen[-1] == app_options.for_target(cfg.get_app("other").cyan, "livecontainer")
    assert (cfg.seen[-1].app_version, cfg.seen[-1].minimum_ios) == ("99.0", None)
    end = _cyan_end(events)
    assert end["options_applied"] == ["app_version"]
    assert [s["field"] for s in end["options_skipped"]] == [
        "minimum_ios", "export_entitlements", "enable_documents", "export_fakesign"]
    assert {"type": "log", "source": "graft", "line": (
        "Applied: version. Not used for LiveContainer: minimum iOS, "
        "Show its Documents in Files.")} in events


def test_a_build_for_this_mac_is_the_mac_target(world) -> None:
    cfg = _with(world, "other")
    _build(cfg, "other", dry_run=True, for_playcover=True)
    assert cfg.seen[-1] == app_options.for_target(cfg.get_app("other").cyan, "mac")


def test_an_export_gets_everything_and_says_it_fakesigned(world, tmp_path: Path) -> None:
    cfg = _with(world, "example")
    dest = tmp_path / "Exports"
    dest.mkdir()
    events, error = _export(cfg, dest / "Example.ipa")
    assert error is None, error
    assert cfg.seen[-1] == cfg.get_app("example").cyan
    assert events[-2]["type"] == "ipa-exported" and events[-2]["fakesigned"] is True


def test_a_build_with_no_advanced_options_reports_empty_lists(world) -> None:
    events = _build(world, "other")
    end = _cyan_end(events)
    assert (end["options_applied"], end["options_skipped"]) == ([], [])
    assert not [e for e in events if e["type"] == "log" and e.get("line", "").startswith("Applied:")]


@pytest.mark.parametrize("json_mode, hint", [(True, "the app's words"), (False, "Terminal's")])
def test_a_cyan_error_with_terminals_words_says_them_in_terminal(
    world, monkeypatch: pytest.MonkeyPatch, json_mode: bool, hint: str,
) -> None:
    def cyan(*a, **k):
        raise CyanError("cyan didn't apply what Graft asked: the version",
                        hint="the app's words", cli_hint="Terminal's")

    monkeypatch.setattr(cli_mod, "run_cyan", cyan)
    with pytest.raises(CyanError) as exc:
        _build(world, "other", json_mode=json_mode)
    assert exc.value.hint == hint


@pytest.mark.parametrize("cyan, how, fakesigned, with_entitlements", [
    ({}, "unsigned", False, False),
    # cyan's -x signs the main binary ad hoc, with or without -s.
    ({"export_entitlements": {"get-task-allow": True}},
     "its main binary signed ad hoc with the entitlements", False, True),
    ({"export_fakesign": True}, "fakesigned", True, False),
    ({"export_fakesign": True, "export_entitlements": {"get-task-allow": True}},
     "fakesigned, with the entitlements", True, True),
])
def test_the_export_says_how_cyan_signed_it(
    world, tmp_path: Path, capsys: pytest.CaptureFixture[str], cyan: dict, how: str,
    fakesigned: bool, with_entitlements: bool,
) -> None:
    if cyan:
        set_app_options(world.path, "example", cyan=cyan)
    dest = tmp_path / "Exports"
    dest.mkdir()
    events, error = _export(load_config(world.path), dest / "Example.ipa")
    assert error is None, error
    exported = events[-2]
    assert exported["type"] == "ipa-exported"
    assert (exported["fakesigned"], exported["signed_with_entitlements"]) == (
        fakesigned, with_entitlements)
    said = " ".join(capsys.readouterr().out.split())
    assert f"exporting the IPA ({how}) to" in said
    assert f"), {how}" in said
    assert ("unsigned" in said) == (how == "unsigned")
