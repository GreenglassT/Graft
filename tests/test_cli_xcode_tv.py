"""`--xcode-tv-status` and `--xcode-tv-team`: the event's shape, and the team
check before anything is written. The Runner is a fake behind
`checklist.make_runner`; nothing runs Xcode."""

from __future__ import annotations

import io
import json
from pathlib import Path

import pytest
import yaml

from graft_ipa import cli as cli_mod
from graft_ipa.config import load_config
from graft_ipa.errors import ConfigError, FreeAccountRequiredError
from graft_ipa.json_output import EVENT_TYPES, JsonEmitter
from graft_ipa.xcode_tv import checklist
from tests.test_xcode_tv_checklist import FREE, PAID, UDID, FakeRunner, _graft_tvs, _tv, _xcode


@pytest.fixture
def cfg_path(tmp_path: Path) -> Path:
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({"cache_dir": str(tmp_path / "ipas"), "state_dir": str(tmp_path / "state")}))
    return path


@pytest.fixture(autouse=True)
def fatal_as_error(monkeypatch):
    """`_fatal` prints and raises typer.Exit; the tests want the error itself."""
    monkeypatch.setattr(cli_mod, "_fatal", lambda e: e)


@pytest.fixture
def runner(monkeypatch) -> FakeRunner:
    fake = FakeRunner()
    monkeypatch.setattr(checklist, "make_runner", lambda: fake)
    return fake


def _status(cfg, monkeypatch, tmp_path, device=None):
    copy = _xcode(tmp_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [copy])
    _graft_tvs(monkeypatch, [_tv()])
    buf = io.StringIO()
    monkeypatch.setattr(cli_mod, "JsonEmitter", lambda: JsonEmitter(stream=buf))
    cli_mod._verb_xcode_tv_status(cfg=cfg, device=device, json_mode=True)
    return [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()], copy


def test_status_json_shape(cfg_path, runner, monkeypatch, tmp_path):
    cfg = load_config(cfg_path)
    events, copy = _status(cfg, monkeypatch, tmp_path)
    assert [e["type"] for e in events] == ["xcode-tv-status"]
    event = events[0]
    assert set(event) == {"type", "ready", "xcode", "team_id", "free_teams", "rows", "same_apple_id",
                          "team_saved"}
    assert event["ready"] is True and event["team_id"] == FREE and event["free_teams"] == [FREE]
    assert event["xcode"] == {"path": str(copy.app), "version": "26.2"}
    assert event["same_apple_id"] is False
    assert [list(r) for r in event["rows"]] == [["key", "ok", "waiting", "label", "fix", "action"]] * 6
    assert [r["waiting"] for r in event["rows"]] == [False] * 6
    assert "xcode-tv-status" in EVENT_TYPES
    # The scratch folder under the cache is gone.
    assert not any((cfg.cache_dir / "xcode-tv").glob("*"))


def test_a_stop_during_the_status_removes_its_scratch_folder(cfg_path, runner, monkeypatch):
    """The app stops a check no page waits for (its page left) with SIGTERM.
    While the checklist runs, SIGTERM raises `Stopped`, so the scratch folder
    under the cache goes on the way out. Python's default for SIGTERM ends the
    process where it stands and leaves the folder."""
    import signal

    from graft_ipa.errors import Stopped

    cfg = load_config(cfg_path)
    before = signal.getsignal(signal.SIGTERM)
    seen: list[Path] = []

    def stopped(_cfg, _device, *, runner, workdir):
        seen.append(workdir)
        handler = signal.getsignal(signal.SIGTERM)
        assert callable(handler) and handler is not before, "SIGTERM would end the CLI where it stands"
        handler(signal.SIGTERM, None)

    monkeypatch.setattr(checklist, "run_checklist", stopped)
    with pytest.raises(Stopped):
        cli_mod._verb_xcode_tv_status(cfg=cfg, device=None, json_mode=True)
    assert seen and seen[0].parent == cfg.cache_dir / "xcode-tv"
    assert not any((cfg.cache_dir / "xcode-tv").glob("*"))
    assert signal.getsignal(signal.SIGTERM) is before


def test_status_with_no_xcode_has_a_null_xcode(cfg_path, runner, monkeypatch, tmp_path):
    cfg = load_config(cfg_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [])
    _graft_tvs(monkeypatch, [])
    buf = io.StringIO()
    monkeypatch.setattr(cli_mod, "JsonEmitter", lambda: JsonEmitter(stream=buf))
    cli_mod._verb_xcode_tv_status(cfg=cfg, device=None, json_mode=True)
    event = json.loads(buf.getvalue())
    assert event["xcode"] is None and event["ready"] is False and event["team_id"] is None
    # The rows that wait on Xcode say so, and still say what to do.
    rows = {r["key"]: r for r in event["rows"]}
    assert [k for k, r in rows.items() if r["waiting"]] == ["first-launch", "apple-id", "tv-in-xcode", "tvos-supported"]
    assert rows["first-launch"]["fix"] == checklist.FIX_OPEN_XCODE and rows["first-launch"]["action"] is None
    assert rows["tv-in-graft"]["waiting"] is False and rows["tv-in-graft"]["action"] == "add-apple-tv"


def test_team_saved_only_once_config_yaml_names_the_team_the_status_uses(cfg_path, runner, monkeypatch, tmp_path):
    """Xcode's one free team stands in without a write
    (`test_one_free_team_is_used_without_asking_and_is_not_written`), and
    the status says it isn't saved: builds go by config.yaml's `xcode_tv`.
    `--xcode-tv-team` saves it."""
    before = cfg_path.read_bytes()
    events, _ = _status(load_config(cfg_path), monkeypatch, tmp_path)
    assert events[0]["ready"] is True and events[0]["team_id"] == FREE
    assert events[0]["team_saved"] is False
    assert cfg_path.read_bytes() == before  # the status only reads

    cli_mod._verb_xcode_tv_team(cfg=load_config(cfg_path), config_path=cfg_path, xcode_tv_team=FREE,
                                json_mode=True)
    again = tmp_path / "again"  # a second fake Xcode, in its own folder
    again.mkdir()
    events, _ = _status(load_config(cfg_path), monkeypatch, again)
    assert events[0]["team_id"] == FREE and events[0]["team_saved"] is True


def test_a_saved_team_xcode_doesn_t_list_is_not_saved_for_the_status(tmp_path, runner, monkeypatch):
    """A configured team Xcode doesn't list leaves `team_id` null (R22), and
    a null team is never the saved one."""
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({"cache_dir": str(tmp_path / "ipas"), "state_dir": str(tmp_path / "state"),
                                    "xcode_tv": {"team_id": "KLMNO12345"}}))
    events, _ = _status(load_config(path), monkeypatch, tmp_path)
    assert events[0]["team_id"] is None and events[0]["team_saved"] is False


def test_the_verbs_are_in_the_table():
    flags = {v.flag for v in cli_mod._VERBS if hasattr(v, "flag")}
    assert {"--xcode-tv-status", "--xcode-tv-team"} <= flags


def test_xcode_tv_team_writes_a_free_team(cfg_path, runner):
    cfg = load_config(cfg_path)
    cli_mod._verb_xcode_tv_team(cfg=cfg, config_path=cfg_path, xcode_tv_team=FREE, json_mode=False)
    assert load_config(cfg_path).xcode_tv.team_id == FREE


def test_xcode_tv_team_refuses_a_paid_team_id(cfg_path, runner):
    cfg = load_config(cfg_path)
    before = cfg_path.read_bytes()
    with pytest.raises(ConfigError) as info:
        cli_mod._verb_xcode_tv_team(cfg=cfg, config_path=cfg_path, xcode_tv_team=PAID, json_mode=False)
    assert "paid team" in str(info.value)
    assert cfg_path.read_bytes() == before


def test_xcode_tv_team_refuses_an_unknown_team(cfg_path, runner):
    cfg = load_config(cfg_path)
    before = cfg_path.read_bytes()
    with pytest.raises(ConfigError) as info:
        cli_mod._verb_xcode_tv_team(cfg=cfg, config_path=cfg_path, xcode_tv_team="KLMNO12345", json_mode=False)
    assert "doesn't list a free team KLMNO12345" in str(info.value)
    assert cfg_path.read_bytes() == before


def test_xcode_tv_team_refuses_on_a_paid_config(tmp_path, runner):
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({
        "cache_dir": str(tmp_path / "ipas"),
        "signing": {"cert": str(tmp_path / "c.p12"), "cert_password_env": "EXAMPLE_PW",
                    "profile": str(tmp_path / "p.mobileprovision"), "team_id": PAID}}))
    cfg = load_config(path)
    before = path.read_bytes()
    with pytest.raises(FreeAccountRequiredError) as info:
        cli_mod._verb_xcode_tv_team(cfg=cfg, config_path=path, xcode_tv_team=FREE, json_mode=False)
    assert str(info.value) == ("--xcode-tv-team is for a free Apple ID. "
                               "This config signs with a paid Apple Developer account.")
    assert "--init" not in (info.value.hint or "")
    assert path.read_bytes() == before
    assert runner.calls == []  # refused before asking Xcode anything


def test_the_flags_are_wired_through_typer(cfg_path, runner, monkeypatch, tmp_path):
    from typer.testing import CliRunner

    copy = _xcode(tmp_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [copy])
    _graft_tvs(monkeypatch, [_tv()])
    result = CliRunner().invoke(
        cli_mod.app, ["--xcode-tv-status", "--device", UDID, "--json", "--config", str(cfg_path)])
    assert result.exit_code == 0, result.output
    events = [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]
    assert [e["type"] for e in events] == ["xcode-tv-status"] and events[0]["ready"] is True


def test_xcode_tv_team_json_says_the_team_it_wrote(cfg_path, runner, monkeypatch):
    """Every --json command answers with an event: the team written."""
    buf = io.StringIO()
    monkeypatch.setattr(cli_mod, "JsonEmitter", lambda: JsonEmitter(stream=buf))
    cli_mod._verb_xcode_tv_team(cfg=load_config(cfg_path), config_path=cfg_path, xcode_tv_team=FREE,
                                json_mode=True)
    events = [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()]
    assert events == [{"type": "xcode-tv-team", "team_id": FREE}]
    assert "xcode-tv-team" in EVENT_TYPES


def test_status_in_the_terminal_has_one_space_after_ok(cfg_path, runner, monkeypatch, tmp_path, capsys):
    copy = _xcode(tmp_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [copy])
    _graft_tvs(monkeypatch, [])
    cli_mod._verb_xcode_tv_status(cfg=load_config(cfg_path), device=None, json_mode=False)
    text = capsys.readouterr().out
    rows = [line for line in text.splitlines() if line[:3] in ("ok ", "no ")]
    assert rows[:3] == ["ok Xcode installed", "ok Xcode opened once", "ok A free Apple ID in Xcode"], rows
    assert len(rows) == 6 and not any(row[3] == " " for row in rows), rows
    # Each row that isn't ok says what to do, the rows waiting on another too.
    said = " ".join(text.split())
    for label, fix in [("The Apple TV paired in Graft", checklist.FIX_ADD_TV),
                       ("The Apple TV paired in Xcode", checklist.FIX_PAIR_26),
                       ("Xcode supports this tvOS", checklist.FIX_TVOS_WAITS)]:
        assert f"no {label}: {fix}" in said, said


def test_status_in_the_terminal_names_the_team_save_when_only_that_is_left(
        cfg_path, runner, monkeypatch, tmp_path, capsys):
    """Every row ok with Xcode's one free team not saved: a build is still
    refused (`Config.tv_through_xcode` needs `xcode_tv`), and the refusal
    sends the person here. So the terminal names the step, with the team's
    ID: save it. Once it's saved, and while a row isn't ok, there's no such
    line. The app saves it on its own (`XcodeTVStore`)."""
    copy = _xcode(tmp_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [copy])
    _graft_tvs(monkeypatch, [_tv()])
    save = f"Uses the free team {FREE}. Save it with `graft --xcode-tv-team {FREE}`."

    cli_mod._verb_xcode_tv_status(cfg=load_config(cfg_path), device=None, json_mode=False)
    text = capsys.readouterr().out
    assert [line for line in text.splitlines() if line.startswith("ok ")] and "no " not in text, text
    assert save in " ".join(text.split()), text

    cli_mod._verb_xcode_tv_team(cfg=load_config(cfg_path), config_path=cfg_path, xcode_tv_team=FREE,
                                json_mode=False)
    capsys.readouterr()
    again = tmp_path / "again"  # a second fake Xcode, in its own folder
    again.mkdir()
    copy2 = _xcode(again)
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [copy2])
    cli_mod._verb_xcode_tv_status(cfg=load_config(cfg_path), device=None, json_mode=False)
    assert "Save it with" not in capsys.readouterr().out, "saved: nothing left to say"

    _graft_tvs(monkeypatch, [])
    cli_mod._verb_xcode_tv_status(cfg=load_config(cfg_path), device=None, json_mode=False)
    assert "Save it with" not in capsys.readouterr().out, "a row isn't ok: that row says what to do"


def test_status_on_a_paid_config_never_offers_the_team_save(tmp_path, runner, monkeypatch, capsys):
    """`--xcode-tv-team` refuses a paid config, so its status never offers
    it, every row ok or not: its terminal output is the six rows, as before."""
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({
        "cache_dir": str(tmp_path / "ipas"), "state_dir": str(tmp_path / "state"),
        "signing": {"cert": str(tmp_path / "c.p12"), "cert_password_env": "EXAMPLE_PW",
                    "profile": str(tmp_path / "p.mobileprovision"), "team_id": PAID}}))
    copy = _xcode(tmp_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda r: [copy])
    _graft_tvs(monkeypatch, [_tv()])
    cli_mod._verb_xcode_tv_status(cfg=load_config(path), device=None, json_mode=False)
    text = capsys.readouterr().out
    assert len([line for line in text.splitlines() if line.startswith("ok ")]) == 6, text
    assert "Save it with" not in text and "--xcode-tv-team" not in text, text
