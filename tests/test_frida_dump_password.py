"""frida-ios-dump never gets the device's root password on its command line.

`dump.py -P <password>` put the SSH root password in argv, where `ps -axww`
shows it to every user on the Mac for as long as the dump runs — a minute or
more. dump.py is now started through a short `python -c` launcher that reads
the password from an environment variable, takes it out of the environment,
and sets `sys.argv` in-process before running dump.py. `ps` shows the exec
argv, which never holds it.
"""

from __future__ import annotations

import contextlib
import json
import subprocess
from pathlib import Path

import pytest

from graft_ipa.dump import frida_venv, launch, tunnel
from graft_ipa.dump.backends import frida_ios_dump
from tests.conftest import assert_temp_folder_is_the_test_s_own
from tests.dump_standins import launcher_python

#: Every test here may run frida-ios-dump's backend, whose `graft-fid-*`
#: folder goes in `tempfile.gettempdir()`: this test's own, never the real
#: $TMPDIR (`private_tempdir`).
pytestmark = pytest.mark.usefixtures("private_tempdir")

SECRET = "the-devices-root-password"


@pytest.fixture
def clone(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    py = tmp_path / ".venv" / "bin" / "python"
    py.parent.mkdir(parents=True)
    py.write_text("x")
    (tmp_path / "dump.py").write_text("x")
    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path)
    return tmp_path


@contextlib.contextmanager
def _forward_once(_udid):
    yield 40000


def _dump(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> dict:
    """A real frida-ios-dump run, up to the point it starts dump.py."""
    monkeypatch.setattr(launch, "ensure_frontmost",
                        lambda *_a, **_k: launch.LAUNCH_OK)
    monkeypatch.setattr(tunnel, "forward_once", _forward_once)
    seen: dict = {}

    def streaming(cmd, *, cwd=None, env=None, on_line=None, quiet_after=None):
        seen["cmd"], seen["env"] = list(cmd), env
        (tmp_path / "out").mkdir(exist_ok=True)
        (tmp_path / "out" / "com.example.app.ipa").write_bytes(b"PK")
        return 0, ""

    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)
    frida_ios_dump.run("com.example.app", tmp_path / "out", udid="UDID-EXAMPLE")
    return seen


def test_the_password_is_not_on_dump_pys_command_line(
    clone: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("GRAFT_SSH_PASS", SECRET)
    seen = _dump(monkeypatch, tmp_path)
    assert not [arg for arg in seen["cmd"] if SECRET in arg], seen["cmd"]
    assert "-P" not in seen["cmd"]


def test_it_reaches_dump_py_through_its_own_variable_only(
    clone: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("GRAFT_SSH_PASS", SECRET)
    seen = _dump(monkeypatch, tmp_path)
    assert seen["env"][frida_ios_dump.PASSWORD_ENV] == SECRET
    assert "GRAFT_SSH_PASS" not in seen["env"]


def test_a_key_sends_no_password_at_all(
    clone: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("GRAFT_SSH_PASS", SECRET)
    monkeypatch.setenv("GRAFT_SSH_KEY", "/home/someone/.ssh/id_ed25519")
    seen = _dump(monkeypatch, tmp_path)
    assert "-K" in seen["cmd"]
    assert frida_ios_dump.PASSWORD_ENV not in seen["env"]
    assert SECRET not in seen["env"].values()


def test_a_dry_run_does_not_print_the_password(
    clone: Path, monkeypatch: pytest.MonkeyPatch, no_tunnel_opened: None,
) -> None:
    monkeypatch.setenv("GRAFT_SSH_PASS", SECRET)
    out = frida_ios_dump.run("com.example.app", clone / "out", udid="UDID-EXAMPLE",
                             dry_run=True).stdout
    assert SECRET not in out
    assert frida_ios_dump.PASSWORD_ENV in out


_FAKE_DUMP = """
import json, os, sys
print(json.dumps({
    "argv": sys.argv,
    "env_has_password": %r in os.environ,
    "name": __name__,
    "file": __file__,
}))
"""


def test_the_launcher_hands_dump_py_the_password_in_process(tmp_path: Path) -> None:
    """Against a real interpreter (with `-S` and fakes of frida and paramiko,
    `launcher_python`): what dump.py sees, against what `ps` sees."""
    fake = tmp_path / "dump.py"
    fake.write_text(_FAKE_DUMP % frida_ios_dump.PASSWORD_ENV)
    argv = [str(launcher_python(tmp_path)), "-c", frida_ios_dump.LAUNCHER, str(fake),
            "-o", "out.ipa", "-u", "root", "com.example.app"]
    proc = subprocess.run(
        argv, capture_output=True, text=True, cwd=tmp_path,
        env={"PATH": "/usr/bin:/bin", frida_ios_dump.PASSWORD_ENV: SECRET},
    )
    assert proc.returncode == 0, proc.stderr
    seen = json.loads(proc.stdout)
    # dump.py parses the password from its own sys.argv, run as a script...
    assert seen["argv"][0] == str(fake)
    assert f"--password={SECRET}" in seen["argv"]
    assert seen["argv"][-1] == "com.example.app"
    assert seen["name"] == "__main__" and seen["file"] == str(fake)
    # ...and nothing it starts inherits the variable.
    assert seen["env_has_password"] is False
    # The exec argv, which is what `ps` reports, never held it.
    assert not [arg for arg in argv if SECRET in arg]


#: dump.py's own parser at the pinned commit (56e99b2), line for line.
_PINNED_PARSER = """
import argparse, json, sys
parser = argparse.ArgumentParser(description='frida-ios-dump (by AloneMonkey v2.0)')
parser.add_argument('-l', '--list', dest='list_applications', action='store_true', help='List the installed apps')
parser.add_argument('-o', '--output', dest='output_ipa', help='Specify name of the decrypted IPA')
parser.add_argument('-H', '--host', dest='ssh_host', help='Specify SSH hostname')
parser.add_argument('-p', '--port', dest='ssh_port', help='Specify SSH port')
parser.add_argument('-u', '--user', dest='ssh_user', help='Specify SSH username')
parser.add_argument('-P', '--password', dest='ssh_password', help='Specify SSH password')
parser.add_argument('-K', '--key_filename', dest='ssh_key_filename', help='Specify SSH private key file path')
parser.add_argument('target', nargs='?', help='Bundle identifier or display name of the target app')
args = parser.parse_args()
print(json.dumps({"password": args.ssh_password, "target": args.target}))
"""


@pytest.mark.parametrize("password", [SECRET, "-starts-with-a-dash", "--looks-like-an-option", "a=b c"])
def test_dump_py_s_own_parser_reads_any_password(tmp_path: Path, password: str) -> None:
    """`-P <password>` breaks argparse for a password starting with `-`
    ("expected one argument"); `--password=<password>` can't be misread."""
    fake = tmp_path / "dump.py"
    fake.write_text(_PINNED_PARSER)
    proc = subprocess.run(
        [str(launcher_python(tmp_path)), "-c", frida_ios_dump.LAUNCHER, str(fake),
         "-o", "out.ipa", "-H", "localhost", "-p", "2222", "-u", "root", "--", "com.example.app"],
        capture_output=True, text=True, cwd=tmp_path,
        env={"PATH": "/usr/bin:/bin", frida_ios_dump.PASSWORD_ENV: password},
    )
    assert proc.returncode == 0, proc.stderr
    assert json.loads(proc.stdout) == {"password": password, "target": "com.example.app"}


def test_the_temp_folder_here_is_the_test_s_own(tmp_path_factory) -> None:
    """Every test here may run frida-ios-dump's backend, whose `graft-fid-*`
    folder goes in `tempfile.gettempdir()`: the suite's, never the real
    $TMPDIR (`private_tempdir`)."""
    assert_temp_folder_is_the_test_s_own(tmp_path_factory)
