"""The Apple ID Xcode uses for an Apple TV is the one behind LiveContainer.
Placeholder teams and a temp state dir; nothing touches a device or Xcode."""

from __future__ import annotations

import io
import json
from pathlib import Path

import yaml

from graft_ipa import cli as cli_mod
from graft_ipa.build_log import BuildLog
from graft_ipa.config import load_config
from graft_ipa.json_output import JsonEmitter
from graft_ipa.xcode_tv import checklist, same_team
from tests.test_cli_xcode_tv import fatal_as_error, runner  # noqa: F401
from tests.test_xcode_tv_checklist import FREE, PAID, _graft_tvs, _tv, _xcode

LC_ONE = "com.kdt.livecontainer.ABCDE12345"
LC_TWO = "com.kdt.LiveContainer2.ABCDE12345"
LC_PIN = "com.kdt.livecontainer.FGHIJ67890"


def _deliver(log: BuildLog, lc_bundle_id: str | None) -> None:
    log.record_delivery(
        app="a", bundle_id="com.example.app", inputs_digest=None, digest_version=None,
        cyan=None, tweaks=[], source_version="1", ipa_sha256=None,
        delivery="livecontainer", lc_bundle_id=lc_bundle_id, remote_name="a.ipa", udid="U")


def _cfg(tmp_path: Path, pin: str | None = None):
    app = {"bundle_id": "com.example.app", "preferred_version": "1", "tweaks": []}
    if pin:
        app["lc_bundle_id"] = pin
    tmp_path.mkdir(parents=True, exist_ok=True)
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({
        "cache_dir": str(tmp_path / "ipas"), "state_dir": str(tmp_path / "state"),
        "apps": {"a": app} if pin else {}}))
    return load_config(path)


def test_teams_come_from_delivered_and_pinned_livecontainer_ids(tmp_path):
    cfg = _cfg(tmp_path, pin=LC_PIN)
    log = BuildLog(cfg.state_dir / "log.sqlite")
    for lc in (LC_ONE, LC_TWO, "com.kdt.livecontainer", "com.kdt.LiveContainer2", None):
        _deliver(log, lc)
    assert same_team.livecontainer_teams(cfg) == {"ABCDE12345", "FGHIJ67890"}


def test_legacy_ids_without_a_suffix_are_ignored(tmp_path):
    cfg = _cfg(tmp_path, pin="com.kdt.livecontainer")
    _deliver(BuildLog(cfg.state_dir / "log.sqlite"), "com.kdt.livecontainer")
    assert same_team.livecontainer_teams(cfg) == set()


def test_same_apple_id_true_only_on_a_match(tmp_path):
    cfg = _cfg(tmp_path, pin=LC_PIN)
    assert same_team.same_apple_id(cfg, PAID) is True
    assert same_team.same_apple_id(cfg, FREE) is False
    assert same_team.same_apple_id(cfg, None) is False
    assert same_team.same_apple_id(_cfg(tmp_path / "none"), FREE) is False


def test_a_missing_log_is_not_created_and_gives_false(tmp_path):
    cfg = _cfg(tmp_path)
    assert same_team.same_apple_id(cfg, FREE) is False
    assert not (cfg.state_dir / "log.sqlite").exists()


def test_an_unreadable_log_gives_false(tmp_path):
    cfg = _cfg(tmp_path)
    cfg.state_dir.mkdir(parents=True)
    (cfg.state_dir / "log.sqlite").write_bytes(b"not a database at all" * 50)
    assert same_team.same_apple_id(cfg, FREE) is False


def test_lc_bundle_ids_reads_distinct_non_null(tmp_path):
    log = BuildLog(tmp_path / "log.sqlite")
    for lc in (LC_ONE, LC_ONE, None):
        _deliver(log, lc)
    assert log.lc_bundle_ids() == {LC_ONE}


def _status(cfg, monkeypatch, tmp_path, copy=None):
    copy = copy or _xcode(tmp_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [copy])
    _graft_tvs(monkeypatch, [_tv()])
    buf = io.StringIO()
    monkeypatch.setattr(cli_mod, "JsonEmitter", lambda: JsonEmitter(stream=buf))
    cli_mod._verb_xcode_tv_status(cfg=cfg, device=None, json_mode=True)
    return json.loads(buf.getvalue().splitlines()[0])


def test_status_carries_same_apple_id(runner, monkeypatch, tmp_path):  # noqa: F811
    copy = _xcode(tmp_path)
    on = _status(_cfg(tmp_path / "a", pin=f"com.kdt.livecontainer.{FREE}"), monkeypatch, tmp_path, copy)
    off = _status(_cfg(tmp_path / "b", pin=LC_PIN), monkeypatch, tmp_path, copy)
    assert on["team_id"] == FREE and on["same_apple_id"] is True
    assert off["same_apple_id"] is False
