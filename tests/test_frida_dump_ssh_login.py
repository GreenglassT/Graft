"""frida-ios-dump logs in with what was entered, and nothing else.

dump.py keeps the stock root password as a module global (`Password`),
replaced only by `-P`, and passes it to `paramiko.SSHClient.connect` beside
the key: a key-only dump tried the key, then that password, which nobody
entered. paramiko's defaults also offered the agent's keys and every
`~/.ssh/id_*` before the password entered. Graft never edits dump.py (it's
pinned by hash), so its launcher (`frida_ios_dump.LAUNCHER`) wraps `connect`:
every call gets the password entered or None, `allow_agent=False` and
`look_for_keys=False`.

These run the real launcher, in a real interpreter with `-S` (no
site-packages, so neither the real paramiko nor the real frida can be
imported), against a fake `paramiko` whose `connect` records what reached it,
a fake `frida`, and a fake dump.py whose globals, option handling and
`connect` call are the pinned dump.py's (56e99b2), line for line. Nothing here
opens a connection to anything.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest

from graft_ipa.dump.backends import frida_ios_dump
from tests.test_frida_dump_device_pin import _FAKE_FRIDA, _usb

TARGET = "PLACEHOLDER-UDID-2"
OTHER = "PLACEHOLDER-UDID-1"
SECRET = "the-password-the-owner-entered"
KEY = "/home/someone/.ssh/graft_device_key"

#: paramiko, as far as dump.py uses it to log in. `connect` has paramiko's
#: own signature (its first eleven parameters, in paramiko's order, with its
#: defaults) and records every argument it was called with, by name, however
#: it was passed. Then it logs in as paramiko's `SSHClient._auth` does, against
#: a server that takes one key (`FAKE_SERVER_KEY`) and one password
#: (`FAKE_SERVER_PASSWORD`) and, like OpenSSH's default `MaxAuthTries 6`,
#: disconnects at the sixth failure. It offers, in paramiko's order: the key
#: named, then, with `allow_agent` and `SSH_AUTH_SOCK` set, each of the
#: agent's keys (`FAKE_AGENT_KEYS` of them), then, with `look_for_keys`, each
#: `~/.ssh/id_{rsa,dsa,ecdsa,ed25519}` there is, then the password, when one
#: was given. Each offer goes in `OFFERED`.
FAKE_PARAMIKO = '''
import os

CALLS = []
OFFERED = []
MAX_AUTH_TRIES = 6


class AutoAddPolicy:
    pass


class SSHException(Exception):
    pass


class AuthenticationException(SSHException):
    pass


class ssh_exception:
    class NoValidConnectionsError(Exception):
        pass


class SSHClient:
    def set_missing_host_key_policy(self, policy):
        self.policy = policy

    def connect(self, hostname, port=22, username=None, password=None, pkey=None,
                key_filename=None, timeout=None, allow_agent=True, look_for_keys=True,
                compress=False, sock=None):
        CALLS.append({
            "hostname": hostname, "port": port, "username": username, "password": password,
            "pkey": pkey, "key_filename": key_filename, "timeout": timeout,
            "allow_agent": allow_agent, "look_for_keys": look_for_keys,
            "compress": compress, "sock": sock,
        })
        offers = []
        if key_filename:
            names = [key_filename] if isinstance(key_filename, str) else key_filename
            offers += [("key", name) for name in names]
        if allow_agent and os.environ.get("SSH_AUTH_SOCK"):
            offers += [("agent", f"agent-key-{n}") for n in range(int(os.environ.get("FAKE_AGENT_KEYS", "0")))]
        if look_for_keys:
            for kind in ("rsa", "dsa", "ecdsa", "ed25519"):
                found = os.path.expanduser(f"~/.ssh/id_{kind}")
                if os.path.isfile(found):
                    offers.append(("file", found))
        if password is not None:
            offers.append(("password", password))
        failures = 0
        for kind, what in offers:
            OFFERED.append(f"{kind}:{what}")
            if (kind == "password" and what == os.environ.get("FAKE_SERVER_PASSWORD")) or (
                    kind == "key" and what == os.environ.get("FAKE_SERVER_KEY")):
                return
            failures += 1
            if failures >= MAX_AUTH_TRIES:
                raise AuthenticationException("Disconnected: Too many authentication failures")
        raise AuthenticationException("Authentication failed.")

    def close(self):
        pass
'''

#: The pinned dump.py's SSH globals (its lines 35-39), its option parser, and
#: its `__main__`'s login and the failures it catches (lines 303-350),
#: unchanged; `get_usb_iphone` is reduced to taking frida's first USB device,
#: as the real one does. Then it prints what reached `connect`, what was
#: offered, and whether it logged in, and exits as dump.py does.
FAKE_DUMP = '''
import argparse, json, sys
import frida
import paramiko
from paramiko import SSHClient

User = 'root'
Password = 'alpine'
Host = 'localhost'
Port = 2222
KeyFileName = None


def get_usb_iphone():
    return [d for d in frida.get_device_manager().enumerate_devices() if d.type == 'usb'][0]


if __name__ == '__main__':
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

    device = get_usb_iphone()

    if args.ssh_host:
        Host = args.ssh_host
    if args.ssh_port:
        Port = int(args.ssh_port)
    if args.ssh_user:
        User = args.ssh_user
    if args.ssh_password:
        Password = args.ssh_password
    if args.ssh_key_filename:
        KeyFileName = args.ssh_key_filename

    exit_code = 0
    logged_in = False
    try:
        ssh = paramiko.SSHClient()
        ssh.set_missing_host_key_policy(paramiko.AutoAddPolicy())
        ssh.connect(Host, port=Port, username=User, password=Password, key_filename=KeyFileName)
        logged_in = True
        ssh.close()
    except paramiko.ssh_exception.NoValidConnectionsError as e:
        print(e)
        print('Try specifying -H/--hostname and/or -p/--port')
        exit_code = 1
    except paramiko.AuthenticationException as e:
        print(e)
        print('Try specifying -u/--username and/or -P/--password')
        exit_code = 1

    print(json.dumps({"fake": frida.FAKE, "device": device.id, "connect": paramiko.CALLS,
                      "offered": paramiko.OFFERED, "logged_in": logged_in}))
    sys.exit(exit_code)
'''


def _run(tmp_path: Path, *, password: str | None, key: str | None, launcher: bool = True,
         env_extra: dict[str, str] | None = None) -> dict:
    """dump.py run as the backend runs it (through the launcher, with the
    password and the UDID in its environment), or, with `launcher=False`,
    started bare with the same options and `--password=`: what dump.py saw,
    and its exit status. HOME is a folder of the test's own (`home`), so no
    real `~/.ssh` is looked at; the server takes `KEY` and `SECRET`."""
    fakes = tmp_path / "fakes"
    (fakes / "frida").mkdir(parents=True)
    (fakes / "frida" / "__init__.py").write_text(_FAKE_FRIDA.format(devices=[_usb(OTHER), _usb(TARGET)]))
    (fakes / "paramiko").mkdir()
    (fakes / "paramiko" / "__init__.py").write_text(FAKE_PARAMIKO)
    script = tmp_path / "frida-ios-dump" / "dump.py"
    script.parent.mkdir()
    script.write_text(FAKE_DUMP)
    (tmp_path / "home").mkdir(exist_ok=True)
    env = {"PATH": "/usr/bin:/bin", "PYTHONPATH": str(fakes), "HOME": str(tmp_path / "home"),
           frida_ios_dump.UDID_ENV: TARGET, "FAKE_SERVER_KEY": KEY, "FAKE_SERVER_PASSWORD": SECRET,
           **(env_extra or {})}
    options = ["-o", "out.ipa", "-H", "127.0.0.1", "-p", "40000", "-u", "root",
               *(["-K", key] if key else []), "--", "com.example.app"]
    if launcher:
        if password is not None:
            env[frida_ios_dump.PASSWORD_ENV] = password
        argv = [sys.executable, "-S", "-c", frida_ios_dump.LAUNCHER, str(script), *options]
    else:
        argv = [sys.executable, "-S", str(script),
                *([f"--password={password}"] if password is not None else []), *options]
    proc = subprocess.run(argv, capture_output=True, text=True, cwd=tmp_path, env=env, timeout=60)
    lines = [line for line in proc.stdout.splitlines() if line.startswith("{")]
    assert lines, (proc.returncode, proc.stdout, proc.stderr)
    seen = json.loads(lines[-1])
    assert seen["fake"] is True, "premise: dump.py imported the fake frida"
    seen["returncode"] = proc.returncode
    seen["stdout"] = proc.stdout
    return seen


def _keys_everywhere(tmp_path: Path) -> dict[str, str]:
    """An agent holding six keys and the four `~/.ssh/id_*` paramiko looks
    for, in the test's HOME: none of them the device's. The environment that
    turns the agent on."""
    ssh = tmp_path / "home" / ".ssh"
    ssh.mkdir(parents=True)
    for kind in ("rsa", "dsa", "ecdsa", "ed25519"):
        (ssh / f"id_{kind}").write_text("not a real key\n")
    return {"SSH_AUTH_SOCK": str(tmp_path / "agent.sock"), "FAKE_AGENT_KEYS": "6"}


def test_premise_dump_py_on_its_own_sends_the_stock_password_beside_a_key(tmp_path: Path) -> None:
    """Without the launcher, the fake does what the pinned dump.py does: the
    key, then its own default, and paramiko's agent and `~/.ssh` lookups. So
    the tests below can fail."""
    (call,) = _run(tmp_path, password=None, key=KEY, launcher=False)["connect"]
    assert call["password"] == "alpine"
    assert call["key_filename"] == KEY
    assert call["allow_agent"] is True and call["look_for_keys"] is True


def test_a_key_and_no_password_reaches_connect_with_no_password(tmp_path: Path) -> None:
    """The key, alone: `password=None`, never dump.py's default, and neither
    the agent nor `~/.ssh` is asked."""
    seen = _run(tmp_path, password=None, key=KEY)
    (call,) = seen["connect"]
    assert call["password"] is None
    assert call["key_filename"] == KEY
    assert call["allow_agent"] is False
    assert call["look_for_keys"] is False
    assert (call["hostname"], call["port"], call["username"]) == ("127.0.0.1", 40000, "root")
    assert seen["device"] == TARGET, "the device pin still holds beside the login wrapper"


def test_an_entered_password_reaches_connect_alone(tmp_path: Path) -> None:
    """The password entered, and no key from the agent or `~/.ssh` offered
    before it."""
    seen = _run(tmp_path, password=SECRET, key=None)
    (call,) = seen["connect"]
    assert call["password"] == SECRET
    assert call["key_filename"] is None
    assert call["allow_agent"] is False
    assert call["look_for_keys"] is False
    assert seen["device"] == TARGET


@pytest.mark.parametrize("password, key", [(None, KEY), (SECRET, None)])
def test_dump_py_s_default_never_reaches_connect(tmp_path: Path, password: str | None, key: str | None) -> None:
    """Whichever way it logs in, nothing in the call is the stock password."""
    (call,) = _run(tmp_path, password=password, key=key)["connect"]
    assert "alpine" not in json.dumps(call)


def test_premise_six_agent_keys_use_up_max_auth_tries_before_the_password(tmp_path: Path) -> None:
    """Without the launcher, paramiko's defaults offer the agent's keys first:
    six of them and the server disconnects, the password never tried, and
    dump.py blames the password. So the test below can fail."""
    seen = _run(tmp_path, password=SECRET, key=None, launcher=False, env_extra=_keys_everywhere(tmp_path))
    assert seen["offered"] == [f"agent:agent-key-{n}" for n in range(6)]
    assert seen["logged_in"] is False and seen["returncode"] == 1
    assert "Try specifying -u/--username and/or -P/--password" in seen["stdout"]


@pytest.mark.parametrize("password, key, offer", [
    (SECRET, None, f"password:{SECRET}"),
    (None, KEY, f"key:{KEY}"),
])
def test_agent_and_ssh_keys_are_never_offered_before_what_was_entered(
    tmp_path: Path, password: str | None, key: str | None, offer: str,
) -> None:
    """Six agent keys and four `~/.ssh` keys, and a stored password (or the
    key `GRAFT_SSH_KEY` names): only that is offered, and it logs in."""
    seen = _run(tmp_path, password=password, key=key, env_extra=_keys_everywhere(tmp_path))
    assert seen["offered"] == [offer]
    assert seen["logged_in"] is True and seen["returncode"] == 0
    (call,) = seen["connect"]
    assert call["password"] == password
