"""frida-ios-dump dumps the device it was asked for, whatever else is plugged in.

dump.py has no device option. Its `get_usb_iphone()` takes the first of
frida's USB devices, so with two plugged in it dumped whichever frida listed
first. Graft never edits dump.py (it's pinned by hash), so its launcher
(`frida_ios_dump.LAUNCHER`) hands dump.py only the device named in
`UDID_ENV`: it wraps `frida.get_device_manager()` so that the manager's
`enumerate_devices()` lists that device alone, and passes everything else
(`on`, `off`) through to frida's own.

These run the real launcher, in a real interpreter, against a fake `frida`
module and a fake dump.py that chooses its device as the pinned dump.py does.
The interpreter runs with `-S`, so no site-packages are on its path: the venv's
real frida can't be imported even if the fake were missed, and nothing here
can ask a real device anything.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

import pytest

from graft_ipa.dump.backends import frida_ios_dump

TARGET = "PLACEHOLDER-UDID-2"
OTHER = "PLACEHOLDER-UDID-1"
SECRET = "the-devices-root-password"

#: frida, as far as dump.py's `get_usb_iphone` uses it: one device manager,
#: whose `on` and `off` are recorded where the fake dump.py can read them.
_FAKE_FRIDA = '''
__version__ = "16.6.6"
FAKE = True
DEVICES = {devices!r}


class Device:
    def __init__(self, id, name, type):
        self.id, self.name, self.type = id, name, type


class DeviceManager:
    def __init__(self):
        self.calls = []
        self.handlers = []

    def enumerate_devices(self):
        self.calls.append("enumerate_devices")
        return [Device(**d) for d in DEVICES]

    def on(self, signal, callback):
        self.calls.append("on " + signal)
        self.handlers.append(callback)

    def off(self, signal, callback):
        self.calls.append("off " + signal)
        self.handlers.remove(callback)


_manager = None


def get_device_manager():
    global _manager
    if _manager is None:
        _manager = DeviceManager()
    return _manager


ORIGINAL = get_device_manager
'''

#: paramiko, only as far as the launcher wraps it: these fakes never log in.
_FAKE_PARAMIKO = '''
class SSHClient:
    def connect(self, hostname, port=22, username=None, password=None, pkey=None,
                key_filename=None, timeout=None, allow_agent=True, look_for_keys=True):
        raise AssertionError("the device-pin fakes never log in")
'''

#: dump.py's `get_usb_iphone` at the pinned commit (56e99b2), line for line,
#: except that where it would wait for a device to be plugged in
#: (`changed.wait()`), this says so and exits: a test must not hang.
_FAKE_DUMP = '''
import json, os, sys, threading
import frida


def get_usb_iphone():
    Type = 'usb'
    if int(frida.__version__.split('.')[0]) < 12:
        Type = 'tether'
    device_manager = frida.get_device_manager()
    changed = threading.Event()

    def on_changed():
        changed.set()

    device_manager.on('changed', on_changed)

    device = None
    while device is None:
        devices = [dev for dev in device_manager.enumerate_devices() if dev.type == Type]
        if len(devices) == 0:
            print(json.dumps({"waiting": True}))
            sys.exit(3)
        else:
            device = devices[0]

    device_manager.off('changed', on_changed)

    return device


device = get_usb_iphone()
real = frida._manager
print(json.dumps({
    "fake": frida.FAKE,
    "device": device.id,
    "manager_unwrapped": frida.get_device_manager is frida.ORIGINAL,
    "real_calls": real.calls,
    "handlers_left": len(real.handlers),
    "argv": sys.argv,
    "env": sorted(k for k in os.environ if k.startswith("GRAFT_")),
}))
'''


def _usb(udid: str, name: str = "Example Device") -> dict:
    return {"id": udid, "name": name, "type": "usb"}


def _run(tmp_path: Path, devices: list[dict], udid: str | None) -> tuple[dict, list[str]]:
    """The launcher, run on the fake dump.py with the fake frida first on its
    path: what dump.py saw, and the exec argv (what `ps` shows)."""
    fake_frida = tmp_path / "fake-frida" / "frida"
    fake_frida.mkdir(parents=True)
    (fake_frida / "__init__.py").write_text(_FAKE_FRIDA.format(devices=devices))
    # The launcher wraps paramiko's `connect` (tests/test_frida_dump_ssh_login.py),
    # and `-S` leaves the real one out of reach.
    (fake_frida.parent / "paramiko").mkdir()
    (fake_frida.parent / "paramiko" / "__init__.py").write_text(_FAKE_PARAMIKO)
    script = tmp_path / "frida-ios-dump" / "dump.py"
    script.parent.mkdir()
    script.write_text(_FAKE_DUMP)
    env = {"PATH": "/usr/bin:/bin", "PYTHONPATH": str(fake_frida.parent),
           frida_ios_dump.PASSWORD_ENV: SECRET}
    if udid is not None:
        env[frida_ios_dump.UDID_ENV] = udid
    argv = [sys.executable, "-S", "-c", frida_ios_dump.LAUNCHER, str(script),
            "-o", "out.ipa", "-u", "root", "--", "com.example.app"]
    proc = subprocess.run(argv, capture_output=True, text=True, cwd=tmp_path, env=env, timeout=60)
    lines = [line for line in proc.stdout.splitlines() if line.startswith("{")]
    assert lines, (proc.returncode, proc.stdout, proc.stderr)
    seen = json.loads(lines[-1])
    if "waiting" not in seen:
        assert proc.returncode == 0, proc.stderr
        assert seen["fake"] is True, "premise: dump.py imported the fake frida"
    return seen, argv


def test_with_two_devices_listed_dump_py_gets_the_one_asked_for(tmp_path: Path) -> None:
    """The one asked for is listed second, where dump.py's `devices[0]` used
    to miss it."""
    seen, _ = _run(tmp_path, [_usb(OTHER, "Example iPhone"), _usb(TARGET, "Example iPad")], TARGET)
    assert seen["device"] == TARGET


@pytest.mark.parametrize("asked, listed", [
    (TARGET.lower(), TARGET),
    (TARGET, TARGET.lower()),
])
def test_the_udid_matches_whatever_its_case(tmp_path: Path, asked: str, listed: str) -> None:
    """A UDID typed in lowercase is the device frida lists in capitals, and
    the other way round."""
    seen, _ = _run(tmp_path, [_usb(OTHER), _usb(listed)], asked)
    assert seen.get("device") == listed, seen


def test_with_no_udid_dump_py_chooses_as_it_always_has(tmp_path: Path) -> None:
    """No UDID (an older caller, or a test): frida's own manager, unwrapped,
    and dump.py's own first USB device."""
    seen, _ = _run(tmp_path, [_usb(OTHER), _usb(TARGET)], None)
    assert seen["device"] == OTHER
    assert seen["manager_unwrapped"] is True


def test_on_and_off_still_reach_frida_s_own_manager(tmp_path: Path) -> None:
    """dump.py listens for devices coming and going with `on('changed', …)`
    and stops with `off`: both reach frida's manager, with the same callback,
    as does the listing the wrapper filters."""
    seen, _ = _run(tmp_path, [_usb(OTHER), _usb(TARGET)], TARGET)
    assert seen["manager_unwrapped"] is False, "premise: the manager is wrapped"
    assert seen["real_calls"] == ["on changed", "enumerate_devices", "off changed"]
    assert seen["handlers_left"] == 0, "off removed the callback `on` registered"


def test_neither_the_password_nor_the_udid_is_on_argv(tmp_path: Path) -> None:
    """Both reach the launcher in its environment, which it empties of them:
    nothing dump.py starts inherits either. The exec argv, which `ps` shows,
    never holds them; the password is set in dump.py's argv in-process."""
    seen, argv = _run(tmp_path, [_usb(OTHER), _usb(TARGET)], TARGET)
    assert not [a for a in argv if SECRET in a or TARGET in a], argv
    assert not [a for a in seen["argv"] if TARGET in a], seen["argv"]
    assert f"--password={SECRET}" in seen["argv"]
    assert frida_ios_dump.UDID_ENV not in seen["env"]
    assert frida_ios_dump.PASSWORD_ENV not in seen["env"]


def test_a_device_frida_doesn_t_list_leaves_dump_py_waiting_not_dumping_another(tmp_path: Path) -> None:
    """Never the other phone: with the one asked for not plugged in, dump.py
    gets no device at all (it would wait for one), which is why the backend
    checks first (`refuse_unless_frida_sees`)."""
    seen, _ = _run(tmp_path, [_usb(OTHER)], TARGET)
    assert seen == {"waiting": True}
