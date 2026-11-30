"""Which frida-ios-dump Graft runs, and with which Python (2.4).

In order: `$GRAFT_FRIDA_IOS_DUMP`, then the copy Graft.app carries (run with
Graft's own Python), then the data directory's clone (the setup command's).
Each step is tested with stand-ins: a fake Graft.app laid out in tmp_path
(`tools.bundled_tools_dir`, which finds the app from the interpreter's own
path, pointed at it), an override folder and a data-directory clone, each
with a `.venv/bin/python` that is never run. Graft's frida questions use the
same Python as dump.py; nothing here runs frida or reaches a device.
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

import pytest

from graft_ipa import tools
from graft_ipa.dump import frida_client, frida_venv
from graft_ipa.dump.backends import frida_ios_dump


def _clone(where: Path) -> Path:
    """A frida-ios-dump clone with its virtualenv's python (never run)."""
    (where / ".venv" / "bin").mkdir(parents=True)
    (where / ".venv" / "bin" / "python").write_text("never run")
    (where / "dump.py").write_text("# a clone's dump.py")
    return where


@pytest.fixture
def places(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> dict[str, Path]:
    """No override, a data-directory clone that is set up, and a Graft.app
    whose CLI this is, carrying frida-ios-dump: every step of the order there
    at once, so each test takes away what it needs to."""
    monkeypatch.setattr(frida_venv, "FIXED_HOME", None)
    monkeypatch.delenv("GRAFT_FRIDA_IOS_DUMP", raising=False)
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path / "share"))
    data = _clone(tmp_path / "share" / "graft" / "frida-ios-dump")
    contents = tmp_path / "Graft.app" / "Contents"
    (contents / "Helpers" / "bin").mkdir(parents=True)
    bundled = contents / "Resources" / "frida-ios-dump"
    bundled.mkdir(parents=True)
    for name in ("dump.py", "dump.js", "LICENSE"):
        (bundled / name).write_text(f"Graft.app's {name}")
    monkeypatch.setattr(tools, "bundled_tools_dir", lambda: contents / "Helpers" / "bin")
    return {"data": data, "bundled": bundled, "contents": contents, "override": tmp_path / "mine"}


# --------------------------------------------------------------- the order

def test_first_graft_frida_ios_dump_wins_over_the_apps_copy_and_the_data_directory(places, monkeypatch):
    mine = _clone(places["override"])
    monkeypatch.setenv("GRAFT_FRIDA_IOS_DUMP", str(mine))
    assert frida_venv.home() == mine
    assert frida_venv.python() == mine / ".venv" / "bin" / "python"
    assert not frida_venv.uses_bundled()


def test_an_override_that_isnt_set_up_is_still_the_one_so_the_hint_names_it(places, monkeypatch):
    """The user's choice, set up or not: never a silent swap to the app's."""
    monkeypatch.setenv("GRAFT_FRIDA_IOS_DUMP", str(places["override"]))
    assert frida_venv.home() == places["override"] and frida_venv.python() is None
    assert f"git clone {frida_venv.FRIDA_IOS_DUMP_REPO} {places['override']}" in frida_venv.setup_hint()


def test_then_graft_app_s_own_copy_run_with_graft_s_own_python(places):
    """Over a data-directory clone that is set up: the app's copy needs
    nothing installed, and its Python is the one running Graft, never a
    `.venv` (the app has none)."""
    assert frida_venv.home() == places["bundled"]
    assert frida_venv.uses_bundled()
    assert frida_venv.python() == Path(sys.executable)
    assert frida_ios_dump.installed() == Path(sys.executable)


def test_last_the_data_directory_s_clone_outside_graft_app(places, monkeypatch):
    monkeypatch.setattr(tools, "bundled_tools_dir", lambda: None)   # a pipx install
    assert frida_venv.home() == places["data"]
    assert frida_venv.python() == places["data"] / ".venv" / "bin" / "python"
    assert not frida_venv.uses_bundled()


def test_a_graft_app_without_frida_ios_dump_falls_through_to_the_data_directory(places):
    (places["bundled"] / "dump.py").unlink()
    assert frida_venv.bundled_home() is None
    assert frida_venv.home() == places["data"]
    assert frida_venv.python() == places["data"] / ".venv" / "bin" / "python"


# ------------------------------------------- how Graft's own Python is started

def test_graft_s_own_python_runs_isolated_and_writes_nothing_into_the_app(places):
    """As the app's launcher starts it: `-I -B`, for dump.py and for frida's
    questions alike. A virtualenv's runs as before: bare for dump.py, `-I`
    for the probe."""
    py = frida_venv.python()
    assert frida_venv.command(py) == [sys.executable, "-I", "-B"]
    assert frida_venv.command(py, isolated=True) == [sys.executable, "-I", "-B"]
    clone_py = places["data"] / ".venv" / "bin" / "python"
    assert frida_venv.command(clone_py) == [str(clone_py)]
    assert frida_venv.command(clone_py, isolated=True) == [str(clone_py), "-I"]


def test_frida_s_questions_go_to_the_same_python_as_dump_py(places, monkeypatch):
    """frida_client's probe, under Graft's own Python, `-I -B`: so the
    readiness check asks the frida the dump will use."""
    asked = []

    def run(argv, **kw):
        asked.append(argv)
        return subprocess.CompletedProcess(argv, 0, '{"ok": true, "result": "16.6.6", "frida": "16.6.6"}\n', "")

    monkeypatch.setattr(frida_client.subprocess, "run", run)
    frida = frida_client.import_frida("check the jailbreak")
    assert frida.python == frida_venv.python() == Path(sys.executable)
    assert frida.__version__ == "16.6.6"
    assert asked == [[sys.executable, "-I", "-B", str(frida_client.FRIDA_PROBE), "version"]]


def test_dump_py_is_the_app_s_and_runs_with_graft_s_own_python(places, monkeypatch, no_tunnel_opened,
                                                               tmp_path):
    monkeypatch.setenv("GRAFT_SSH_PASS", "not-a-real-password")
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    shown = frida_ios_dump.run("com.example.app", tmp_path / "out", udid=None, dry_run=True).stdout
    assert shown.startswith(f"{sys.executable} -I -B -u {places['bundled'] / 'dump.py'} -o ")


# ---------------------------------------- what's said when the app's copy fails

def test_the_setup_command_never_points_into_graft_app(places):
    """A setup run while the app's copy is in use goes where a clone goes:
    the data directory, never Contents/Resources."""
    command = frida_venv.setup_command()
    assert str(places["contents"]) not in command
    assert f"git clone {frida_venv.FRIDA_IOS_DUMP_REPO} {places['data']}" in command


def test_a_frida_the_app_s_python_cant_import_says_reinstall_graft_not_pip(places):
    """There is no virtualenv to `pip install` into: the app is what to put back."""
    err = frida_client.frida_not_importable(frida_client.FridaNotImportable("dlopen failed"), "read the foreground app")
    assert "Graft.app's own Python can't import frida: dlopen failed" in err.message
    assert err.hint == f"the device is fine: {frida_venv.BUNDLED_FIX}"
    assert "pip" not in err.hint and ".venv" not in err.hint
    assert frida_venv.setup_hint() == frida_venv.BUNDLED_FIX
