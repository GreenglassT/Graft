"""`--attach-tweak`, `--detach-tweak` and `--update-tweak` change an app's
tweak list as it is on disk, under the config lock (2.4.2).

Each used to build the new list from the config this process loaded at
start and write it whole, so an edit another process made in between (the
app attaching a second tweak, say) was undone. Now the read, the change and
the write are one locked step (`config.attach_tweak`, `config.detach_tweak`,
`config.repoint_tweak`).
"""

from __future__ import annotations

from io import StringIO
from pathlib import Path

from graft_ipa import cli as cli_mod
from graft_ipa.config import load_config, set_app_tweaks
from graft_ipa.json_output import JsonEmitter

from .test_tweak_updates import NEW, _from_source, _install, _publish, _serves


def _snapshot_then(temp_config_env: Path, tweaks: list[str], then: list[str]):
    """The config as this process loaded it, with the app listing `tweaks`;
    then another process sets the list on disk to `then`."""
    cfg = load_config(temp_config_env)
    app = next(iter(cfg.apps))
    for name in ("a.deb", "b.deb", "c.deb"):
        _install(cfg, name, pid=f"com.{Path(name).stem}")
    set_app_tweaks(cfg.path, app, tweaks)
    snapshot = load_config(temp_config_env)
    set_app_tweaks(cfg.path, app, then)
    return snapshot, app


def _on_disk(temp_config_env: Path, app: str) -> list[str]:
    return load_config(temp_config_env).apps[app].tweaks


def test_attach_keeps_a_tweak_attached_since_this_process_read_the_config(temp_config_env: Path) -> None:
    cfg, app = _snapshot_then(temp_config_env, ["a.deb"], ["a.deb", "b.deb"])

    cli_mod._do_attach_tweak(cfg, app_name=app, filename="c.deb", emitter=JsonEmitter(stream=StringIO()))

    assert _on_disk(temp_config_env, app) == ["a.deb", "b.deb", "c.deb"]


def test_attach_reports_the_list_as_written(temp_config_env: Path) -> None:
    import json

    cfg, app = _snapshot_then(temp_config_env, ["a.deb"], ["a.deb", "b.deb"])
    out = StringIO()

    cli_mod._do_attach_tweak(cfg, app_name=app, filename="c.deb", emitter=JsonEmitter(stream=out))

    (event,) = [json.loads(line) for line in out.getvalue().splitlines()
                if json.loads(line)["type"] == "tweak-attached"]
    assert event["tweaks"] == ["a.deb", "b.deb", "c.deb"]


def test_attaching_one_attached_since_adds_it_once(temp_config_env: Path) -> None:
    cfg, app = _snapshot_then(temp_config_env, ["a.deb"], ["a.deb", "b.deb"])

    cli_mod._do_attach_tweak(cfg, app_name=app, filename="b.deb", emitter=JsonEmitter(stream=StringIO()))

    assert _on_disk(temp_config_env, app) == ["a.deb", "b.deb"]


def test_detach_keeps_a_tweak_attached_since(temp_config_env: Path) -> None:
    cfg, app = _snapshot_then(temp_config_env, ["a.deb", "b.deb"], ["a.deb", "b.deb", "c.deb"])

    cli_mod._do_detach_tweak(cfg, app_name=app, filename="a.deb", emitter=JsonEmitter(stream=StringIO()))

    assert _on_disk(temp_config_env, app) == ["b.deb", "c.deb"]


def test_detach_of_one_detached_since_brings_nothing_back(temp_config_env: Path) -> None:
    cfg, app = _snapshot_then(temp_config_env, ["a.deb", "b.deb"], ["a.deb"])

    cli_mod._do_detach_tweak(cfg, app_name=app, filename="a.deb", emitter=JsonEmitter(stream=StringIO()))

    assert _on_disk(temp_config_env, app) == []


def test_update_tweak_keeps_a_tweak_attached_since(temp_config_env: Path, monkeypatch) -> None:
    cfg = load_config(temp_config_env)
    app = next(iter(cfg.apps))
    _install(cfg, "old.deb")
    _install(cfg, "b.deb", pid="com.b")
    set_app_tweaks(cfg.path, app, ["old.deb"])
    snapshot = load_config(temp_config_env)
    _from_source(snapshot, "old.deb")
    _publish(monkeypatch)
    _serves(monkeypatch)
    set_app_tweaks(cfg.path, app, ["old.deb", "b.deb"])

    cli_mod._do_update_tweak(snapshot, "old.deb", emitter=JsonEmitter(stream=StringIO()))

    assert _on_disk(temp_config_env, app) == [NEW, "b.deb"]
