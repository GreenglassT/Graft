"""The suite's tripwire for devices: frida's and pymobiledevice3's device
calls in a test's own process (`tests/device_guard.py`), and the programs and
interpreters that would reach one in a child (`tests/program_guard.py`).

Nothing here can reach a device, even with the guard broken:

- frida is imported as frida's own Python (`frida/__init__.py`,
  `frida/core.py`, from the venv) over a stand-in for its native module,
  `frida._frida`, whose DeviceManager raises `SentinelReached`. frida's real
  extension is never loaded in this process, so a broken guard meets the
  stand-in, never usbmuxd.
- Under each pymobiledevice3 call the guard wraps, what that call would run
  next (`create_mux`, the socket, `ServiceConnection`) is a sentinel too.
- What is started for real is a stand-in script that only writes a file,
  under a real interpreter, or a link to `touch` under a device tool's name:
  the shapes the guard refuses. A broken guard lets the stand-in run, which
  writes the sentinel file (the test then fails on it) and nothing else.
"""

from __future__ import annotations

import asyncio
import importlib
import re
import subprocess
import sys
import sysconfig
import types
from pathlib import Path

import pytest

from graft_ipa.child_env import child_env
from graft_ipa.dump import frida_client, frida_venv
from graft_ipa.dump.backends import frida_ios_dump

from . import device_guard
from .program_guard import ForbiddenProgram, offender

UDID = "PLACEHOLDER-UDID-1"


class SentinelReached(Exception):
    """What lies under a guarded call was reached: the guard let it through."""


# --- frida, in this process -------------------------------------------------

def _forget_frida() -> dict[str, types.ModuleType]:
    gone = {k: v for k, v in sys.modules.items() if k == "frida" or k.startswith("frida.")}
    for k in gone:
        del sys.modules[k]
    return gone


@pytest.fixture
def stand_in_frida():
    """frida's own Python, imported afresh over a stand-in native module.

    Yields (frida, made): `made` lists each time the stand-in's native
    DeviceManager was constructed, which raises; with the guard working,
    nothing ever is. The modules this imported are forgotten afterwards, and
    whatever frida this process had before is put back."""
    if importlib.util.find_spec("frida") is None:
        pytest.skip("frida isn't installed in this venv")
    before = _forget_frida()
    made: list[tuple] = []
    native = types.ModuleType("frida._frida")

    class DeviceManager:
        def __init__(self, *args):
            made.append(args)
            raise SentinelReached("frida's native DeviceManager was reached")

    def any_other(name: str):
        if name.startswith("__"):
            raise AttributeError(name)
        stand_in = type(name, (Exception,), {})
        setattr(native, name, stand_in)
        return stand_in

    native.__getattr__ = any_other
    native.__version__ = "16.0.0"
    native.DeviceManager = DeviceManager
    sys.modules["frida._frida"] = native
    try:
        frida = importlib.import_module("frida")
        assert frida._frida is native, "premise: frida's real native module never loaded"
        assert frida.__file__ and "site-packages" in frida.__file__, "premise: frida's own Python"
        yield frida, made
    finally:
        _forget_frida()
        sys.modules.update(before)


#: Each frida call that reaches a DeviceManager, as Graft or dump.py could
#: make it, and the name its refusal gives.
FRIDA_CALLS = [
    ("frida.get_usb_device", lambda f: f.get_usb_device(timeout=0)),
    ("frida.get_device_manager", lambda f: f.get_device_manager()),
    ("frida.enumerate_devices", lambda f: f.enumerate_devices()),
    ("frida.get_device", lambda f: f.get_device(UDID, timeout=0)),
    ("frida.get_local_device", lambda f: f.get_local_device()),
    ("frida.get_remote_device", lambda f: f.get_remote_device()),
    ("frida.get_device_matching", lambda f: f.get_device_matching(lambda d: True, timeout=0)),
    ("frida.attach", lambda f: f.attach(1)),
    ("frida.spawn", lambda f: f.spawn(["/usr/bin/true"])),
    ("frida.query_system_parameters", lambda f: f.query_system_parameters()),
    ("frida.core.get_device_manager", lambda f: f.core.get_device_manager()),
    ("frida.core.DeviceManager", lambda f: f.core.DeviceManager(object())),
    ("frida._frida.DeviceManager", lambda f: f._frida.DeviceManager()),
]


@pytest.mark.parametrize(("name", "call"), FRIDA_CALLS, ids=[n for n, _ in FRIDA_CALLS])
def test_a_real_frida_entry_point_is_refused_in_process(stand_in_frida, no_real_devices, name, call) -> None:
    frida, made = stand_in_frida
    with pytest.raises(PermissionError, match=re.escape(f"`{name}`")):
        call(frida)
    assert made == [], "frida's native DeviceManager was never constructed"
    assert no_real_devices.attempts, "recorded, so the teardown fails a test that swallowed it"
    no_real_devices.clear()


def test_a_refusal_swallowed_by_the_code_is_still_recorded(stand_in_frida, no_real_devices) -> None:
    frida, _ = stand_in_frida
    try:
        frida.enumerate_devices()
    except Exception:
        pass
    assert any("frida.enumerate_devices" in a for a in no_real_devices.attempts)
    no_real_devices.clear()


def test_a_fake_frida_in_sys_modules_is_left_alone(monkeypatch) -> None:
    """The way the suite fakes frida (tests/test_frida_probe.py): the fake
    answers, and nothing is refused."""
    fake = types.ModuleType("frida")
    fake.enumerate_devices = lambda: ["a fake's device"]
    monkeypatch.setitem(sys.modules, "frida", fake)
    import frida

    assert frida.enumerate_devices() == ["a fake's device"]


def test_a_fake_frida_package_under_the_temp_folder_is_left_alone(tmp_path, monkeypatch) -> None:
    before = _forget_frida()
    try:
        (tmp_path / "frida").mkdir()
        (tmp_path / "frida" / "__init__.py").write_text(
            "def enumerate_devices():\n    return ['a fake package']\n")
        monkeypatch.syspath_prepend(str(tmp_path))
        frida = importlib.import_module("frida")
        assert frida.__file__.startswith(str(tmp_path))
        assert frida.enumerate_devices() == ["a fake package"]
    finally:
        _forget_frida()
        sys.modules.update(before)


# --- pymobiledevice3, in this process ----------------------------------------

#: Each way of naming the real usbmuxd: pymobiledevice3's default (no
#: address and no USBMUXD_SOCKET_ADDRESS), its path, through /private, and
#: over TCP (usbmuxd on TCP, or a relay to it).
REAL_ADDRESSES = [None, "/var/run/usbmuxd", "/private/var/run/usbmuxd", "127.0.0.1:27015"]


@pytest.fixture
def usbmux_sentinels(monkeypatch):
    """What each guarded pymobiledevice3 call runs next, replaced by a
    sentinel: so the guard is all that stands between it and the socket, and
    what it lets through reaches only the sentinel."""
    from pymobiledevice3 import lockdown, usbmux

    reached: list[str] = []

    async def create_mux(usbmux_address=None):
        reached.append(f"create_mux {usbmux_address}")
        raise SentinelReached("usbmux.create_mux")

    class Socket:
        AF_UNIX, AF_INET, SOCK_STREAM = usbmux.socket.AF_UNIX, usbmux.socket.AF_INET, usbmux.socket.SOCK_STREAM

        @staticmethod
        def socket(*args):
            reached.append("socket")
            raise SentinelReached("socket.socket")

    class ServiceConnection:
        @staticmethod
        async def create_using_usbmux(*args, **kwargs):
            reached.append("ServiceConnection.create_using_usbmux")
            raise SentinelReached("ServiceConnection.create_using_usbmux")

    monkeypatch.setattr(usbmux, "create_mux", create_mux)
    monkeypatch.setattr(usbmux, "socket", Socket)
    monkeypatch.setattr(lockdown, "ServiceConnection", ServiceConnection)
    return reached


def _usbmux_calls():
    from pymobiledevice3 import lockdown, usbmux

    return {
        "pymobiledevice3.usbmux.list_devices":
            lambda address: usbmux.list_devices(usbmux_address=address),
        "pymobiledevice3.lockdown.create_using_usbmux":
            lambda address: lockdown.create_using_usbmux(serial=UDID, usbmux_address=address),
        "pymobiledevice3.usbmux.MuxConnection.create_usbmux_socket":
            lambda address: usbmux.MuxConnection.create_usbmux_socket(usbmux_address=address),
    }


USBMUX_NAMES = ["pymobiledevice3.usbmux.list_devices", "pymobiledevice3.lockdown.create_using_usbmux",
                "pymobiledevice3.usbmux.MuxConnection.create_usbmux_socket"]


@pytest.mark.parametrize("address", REAL_ADDRESSES)
@pytest.mark.parametrize("name", USBMUX_NAMES)
def test_pymobiledevice3_aimed_at_the_real_usbmuxd_is_refused(
    usbmux_sentinels, no_real_devices, monkeypatch, name, address,
) -> None:
    monkeypatch.delenv("USBMUXD_SOCKET_ADDRESS")
    with pytest.raises(PermissionError, match=re.escape(f"`{name}`")):
        asyncio.run(_usbmux_calls()[name](address))
    assert usbmux_sentinels == [], "nothing under the guarded call ran"
    assert no_real_devices.attempts
    no_real_devices.clear()


@pytest.mark.parametrize("name", USBMUX_NAMES)
def test_the_real_usbmuxd_named_in_the_environment_is_refused(usbmux_sentinels, no_real_devices,
                                                               monkeypatch, name) -> None:
    monkeypatch.setenv("USBMUXD_SOCKET_ADDRESS", "/var/run/usbmuxd")
    with pytest.raises(PermissionError, match=re.escape(f"`{name}`")):
        asyncio.run(_usbmux_calls()[name](None))
    assert usbmux_sentinels == []
    no_real_devices.clear()


@pytest.mark.parametrize("name", USBMUX_NAMES)
def test_a_usbmuxd_of_the_test_s_own_is_let_through(usbmux_sentinels, no_real_devices, tmp_path, name) -> None:
    """The conftest's no-usbmuxd socket (in the environment) and a fake
    usbmuxd's (tests/fake_usbmuxd.py), both under the temp folder: the call
    goes on, and meets the sentinel."""
    for address in (None, str(tmp_path / "usbmuxd.sock")):
        with pytest.raises(SentinelReached):
            asyncio.run(_usbmux_calls()[name](address))
    assert usbmux_sentinels and not no_real_devices.attempts


#: A child's pymobiledevice3 aimed at the default usbmuxd, with what the
#: guarded call would run next (`create_mux`) a sentinel that only exits.
_CHILD_USBMUX = """
import asyncio, os
os.environ.pop("USBMUXD_SOCKET_ADDRESS", None)
from pymobiledevice3 import usbmux

async def create_mux(usbmux_address=None):
    raise SystemExit("sentinel: create_mux was reached")

usbmux.create_mux = create_mux
asyncio.run(usbmux.list_devices())
"""

#: A child's frida, its own Python over a stand-in native module whose
#: DeviceManager only exits. A script of its own name: a frida script's
#: would be the spawn guard's, before the child's guard could show.
_CHILD_FRIDA = """
import sys, types
native = types.ModuleType("frida._frida")

class DeviceManager:
    def __init__(self):
        raise SystemExit("sentinel: frida's native DeviceManager was reached")

def any_other(name):
    if name.startswith("__"):
        raise AttributeError(name)
    made = type(name, (Exception,), {})
    setattr(native, name, made)
    return made

native.__getattr__ = any_other
native.__version__ = "16.0.0"
native.DeviceManager = DeviceManager
sys.modules["frida._frida"] = native
import frida
frida.get_usb_device(timeout=0)
"""


@pytest.mark.parametrize(("source", "refused"), [
    (_CHILD_USBMUX, "pymobiledevice3.usbmux.list_devices"),
    (_CHILD_FRIDA, "frida.get_usb_device"),
], ids=["pymobiledevice3", "frida"])
def test_a_python_child_is_guarded_too_and_its_test_is_told(tmp_path, forbidden_programs, source, refused) -> None:
    """A child started the suite's normal way gets tests/child_site, which
    guards it as this process is guarded; its refusal reaches the test."""
    script = tmp_path / "child.py"
    script.write_text(source)
    proc = subprocess.run([sys.executable, str(script)], capture_output=True, text=True, timeout=60)
    assert "sentinel" not in proc.stderr, proc.stderr
    assert proc.returncode != 0 and "DeviceRefused" in proc.stderr, proc.stderr
    assert f"device: {refused}" in forbidden_programs.children()
    forbidden_programs.clear()


def test_graft_s_own_bindings_are_the_guarded_ones() -> None:
    """`device_info` binds `create_using_usbmux` at import: what it bound is
    the guarded call, since the guard was in place first."""
    from pymobiledevice3 import lockdown, usbmux

    from graft_ipa import device_info

    from . import device_guard

    assert device_info.create_using_usbmux is lockdown.create_using_usbmux
    for call in (lockdown.create_using_usbmux, usbmux.list_devices, usbmux.MuxConnection.create_usbmux_socket):
        assert getattr(call, device_guard.MARK, False), call


# --- the frida probe and the dump, started as children -----------------------

#: A stand-in that, if it is ever started, writes the sentinel file and
#: nothing else: it imports no frida, no paramiko, nothing.
_STAND_IN = "import pathlib\npathlib.Path({sentinel!r}).write_text('started')\n"


def _frida_ios_dump_venv(tmp_path: Path, monkeypatch) -> Path:
    """A frida-ios-dump whose venv's `python` is a real interpreter, as a
    real venv's is: a link to this one (it has no pyvenv.cfg, so it runs as
    the interpreter it links to)."""
    home = tmp_path / "frida-ios-dump"
    (home / ".venv" / "bin").mkdir(parents=True)
    (home / "dump.py").write_text("# frida-ios-dump's dump.py\n")
    (home / ".venv" / "bin" / "python").symlink_to(sys.executable)
    monkeypatch.setattr(frida_venv, "FIXED_HOME", home)
    return home / ".venv" / "bin" / "python"


@pytest.mark.parametrize("interpreter", ["graft's own", "a frida-ios-dump venv's"])
def test_the_frida_probe_under_a_real_python_is_refused_before_it_starts(
    tmp_path, monkeypatch, forbidden_programs, interpreter,
) -> None:
    """The command Graft builds for a frida question (`ProbedFrida.ask`),
    under Graft's own Python (in the suite, the test venv's, which has frida)
    or a frida-ios-dump venv's. `-I` keeps tests/child_site out of the child,
    so only the spawn guard can stop it, and it does, before the process
    exists: the probe, a stand-in named as the real one, never writes its
    file."""
    sentinel = tmp_path / "child-started"
    probe = tmp_path / "frida_probe.py"
    probe.write_text(_STAND_IN.format(sentinel=str(sentinel)))
    monkeypatch.setattr(frida_client, "FRIDA_PROBE", probe)
    if interpreter == "graft's own":
        python = Path(sys.executable)
    else:
        python = _frida_ios_dump_venv(tmp_path, monkeypatch)
        assert frida_venv.python() == python, "premise: Graft would ask this venv's Python"
    with pytest.raises(frida_client.ProbeFailed, match="never runs"):
        frida_client.ProbedFrida(python).ask("devices")
    assert not sentinel.exists(), "the probe's process was started"
    assert forbidden_programs.attempts, "recorded, so the teardown fails a test that swallowed it"
    forbidden_programs.clear()


def test_the_dump_s_own_device_check_is_stopped_though_it_swallows_the_refusal(
    tmp_path, monkeypatch, forbidden_programs,
) -> None:
    """The check a dump test's first run once let through
    (`refuse_unless_frida_sees`): it swallows every failure, and returns as
    if frida couldn't be asked. The probe never started, and the record is
    there for the teardown."""
    sentinel = tmp_path / "child-started"
    probe = tmp_path / "frida_probe.py"
    probe.write_text(_STAND_IN.format(sentinel=str(sentinel)))
    monkeypatch.setattr(frida_client, "FRIDA_PROBE", probe)
    _frida_ios_dump_venv(tmp_path, monkeypatch)
    frida_ios_dump.refuse_unless_frida_sees(UDID)
    assert not sentinel.exists(), "the probe's process was started"
    assert forbidden_programs.attempts
    forbidden_programs.clear()


def test_the_dump_launcher_under_a_real_python_is_refused_before_it_starts(tmp_path, forbidden_programs) -> None:
    """dump.py as the dump starts it: `python -u -c LAUNCHER dump.py …`. The
    password is set, so a launcher that did start would get as far as
    running dump.py, here a stand-in that writes the sentinel; no UDID, so it
    would never import frida."""
    sentinel = tmp_path / "child-started"
    dump = tmp_path / "frida-ios-dump" / "dump.py"
    dump.parent.mkdir()
    dump.write_text(_STAND_IN.format(sentinel=str(sentinel)))
    argv = [sys.executable, "-u", "-c", frida_ios_dump.LAUNCHER, str(dump),
            "-o", str(tmp_path / "out.ipa"), "-u", "root", "--", "com.example.app"]
    env = child_env({frida_ios_dump.PASSWORD_ENV: "not-a-real-password"})
    with pytest.raises(ForbiddenProgram):
        subprocess.run(argv, env=env, cwd=dump.parent, capture_output=True, timeout=60)
    assert not sentinel.exists(), "the launcher's process was started"
    forbidden_programs.clear()


#: frida's and the dump's tools: a link under the temp folder to `touch`,
#: which resolves outside it, so it isn't a test's own.
DEVICE_TOOLS = ["bagbak", "frida", "frida-ps", "iproxy", "idevice_id"]


@pytest.mark.parametrize("name", DEVICE_TOOLS)
def test_a_real_device_tool_is_refused_before_it_starts(tmp_path, forbidden_programs, name) -> None:
    sentinel = tmp_path / "ran"
    real = tmp_path / "linked" / name
    real.parent.mkdir()
    real.symlink_to("/usr/bin/touch")
    with pytest.raises(ForbiddenProgram):
        subprocess.run([str(real), str(sentinel)], capture_output=True, timeout=30)
    assert not sentinel.exists(), "the tool was started"
    forbidden_programs.clear()


@pytest.mark.parametrize("name", DEVICE_TOOLS)
def test_a_test_s_own_stand_in_device_tool_runs(tmp_path, name) -> None:
    fake = tmp_path / "fakes" / name
    fake.parent.mkdir()
    fake.write_text(f"#!/bin/sh\necho {name} stand-in\n")
    fake.chmod(0o755)
    assert subprocess.run([str(fake)], capture_output=True, text=True, timeout=30).stdout == f"{name} stand-in\n"
    assert offender([name], path=str(fake.parent)) is None


@pytest.mark.parametrize("argv", [
    ["/opt/homebrew/bin/bagbak", "-l"],
    ["/opt/homebrew/bin/frida-ps", "-U"],
    ["/usr/local/bin/frida", "-U", "-n", "Example"],
    ["/opt/homebrew/bin/iproxy", "2222", "22"],
    ["/opt/homebrew/bin/frida-ls-devices"],
    ["/bin/sh", "-c", "iproxy 2222 22 & sleep 1"],
    ["/usr/bin/env", "/opt/homebrew/bin/bagbak", "com.example.app"],
])
def test_the_device_tools_are_refused_by_path_and_through_a_shell(argv) -> None:
    assert offender(argv, path="/opt/homebrew/bin:/usr/bin:/bin") is not None


# --- which Python commands the spawn guard reads as reaching a device --------

GRAFT_PYTHON = "/Applications/Graft.app/Contents/Resources/GraftPython/bin/python3.13"
REAL_CLONE_PYTHON = "/Users/example/.local/share/graft/frida-ios-dump/.venv/bin/python"
PROBE = str(frida_client.FRIDA_PROBE)


@pytest.mark.parametrize("argv", [
    [sys.executable, "-I", PROBE, "devices"],
    [sys.executable, "-I", "-B", PROBE, "frontmost", "--device", UDID],
    [GRAFT_PYTHON, "-I", "-B", PROBE, "version"],
    [REAL_CLONE_PYTHON, "-I", PROBE, "applications"],
    [REAL_CLONE_PYTHON, "-u", "-c", frida_ios_dump.LAUNCHER, "/x/frida-ios-dump/dump.py", "--", "com.x"],
    [GRAFT_PYTHON, "-IBu", "-c", frida_ios_dump.LAUNCHER, "/x/frida-ios-dump/dump.py", "--", "com.x"],
    [REAL_CLONE_PYTHON, "/x/frida-ios-dump/dump.py", "-l"],
    [sys.executable, "-c", "import frida; print(frida.enumerate_devices())"],
    [sys.executable, "-Wignore", "-c", "import frida"],
    [sys.executable, "-X", "dev", "-m", "frida_tools.ps", "-U"],
    [sys.executable, "-m", "frida"],
    # (Shell text is read word by word, so these paths have no blanks.)
    ["/bin/sh", "-c", f"{GRAFT_PYTHON} -I -B /x/graft_ipa/frida_probe.py devices"],
    ["/bin/zsh", "-c", f"cd /x && {REAL_CLONE_PYTHON} -c 'import frida' && true"],
    ["/usr/bin/env", "PYTHONUNBUFFERED=1", REAL_CLONE_PYTHON, "dump.py", "com.x"],
])
def test_a_real_python_asking_a_device_is_refused(argv) -> None:
    assert offender(argv) is not None


def test_s_with_a_real_frida_on_its_path_is_refused_too() -> None:
    """`-S` keeps site-packages off the path, unless PYTHONPATH puts them
    back: then the real frida is there to import."""
    site = sysconfig.get_paths()["purelib"]
    assert (Path(site) / "frida").is_dir(), "premise: the venv's frida"
    argv = [sys.executable, "-S", "-c", frida_ios_dump.LAUNCHER, "/x/dump.py"]
    assert offender(argv, env={"PYTHONPATH": site}) is not None


def test_the_stand_ins_the_suite_runs_are_let_through(tmp_path) -> None:
    """The dump's stand-ins (tests/dump_standins.py,
    tests/test_frida_via_dump_venv.py): a `python` of the test's own under
    the temp folder. And the launcher's tests
    (tests/test_frida_dump_device_pin.py, tests/test_frida_dump_ssh_login.py):
    the real interpreter with `-S`, its fakes on PYTHONPATH under the temp
    folder, and no frida anywhere else on its path."""
    stand_in = tmp_path / "frida-ios-dump" / ".venv" / "bin" / "python"
    dump = str(tmp_path / "frida-ios-dump" / "dump.py")
    assert offender([str(stand_in), "-I", PROBE, "devices"]) is None
    assert offender([str(stand_in), "-u", "-c", frida_ios_dump.LAUNCHER, dump, "--", "com.x"]) is None
    fakes = {"PYTHONPATH": f"{tmp_path / 'fakes'}:{Path(__file__).parent / 'child_site'}"}
    assert offender([sys.executable, "-S", "-c", frida_ios_dump.LAUNCHER, dump, "--", "com.x"],
                    env=fakes, cwd=str(tmp_path)) is None
    assert offender([sys.executable, "-S", dump, "--password=x", "--", "com.x"], env=fakes, cwd=str(tmp_path)) is None


@pytest.mark.parametrize("argv", [
    [sys.executable, "-m", "graft_ipa", "--describe"],
    [sys.executable, "-c", "print(1)"],
    [sys.executable, "-I", "-c", "import json"],
    [sys.executable, "/x/some_other_script.py", "dump"],
    ["/usr/bin/python3", "-c", "print(1)"],
])
def test_other_python_children_still_run(argv) -> None:
    assert offender(argv) is None


# --- pymobiledevice3's network side: Bonjour and RemotePairing ---------------
#
# An Apple TV is reached over Wi-Fi, not usbmux: a Bonjour browse finds it and
# RemotePairing connects to it. Neither reads USBMUXD_SOCKET_ADDRESS, so the
# guard refuses both outright; a test opts in by faking the browse or the
# service it hands the code (tests/test_appletv_*.py).

def _network_calls():
    from pymobiledevice3 import bonjour
    from pymobiledevice3.remote import tunnel_service

    async def drain(gen):
        async for _ in gen:
            pass

    return {
        "pymobiledevice3.bonjour.browse_service":
            lambda: bonjour.browse_service(bonjour.REMOTEPAIRING_SERVICE_NAME, timeout=0.01),
        "pymobiledevice3.bonjour.iter_browse_service":
            lambda: drain(bonjour.iter_browse_service(bonjour.REMOTEPAIRING_SERVICE_NAME, timeout=0.01)),
        "pymobiledevice3.bonjour.browse_remotepairing_manual_pairing":
            lambda: bonjour.browse_remotepairing_manual_pairing(timeout=0.01),
        "RemotePairingTunnelService.connect":
            lambda: tunnel_service.RemotePairingTunnelService("ident", "127.0.0.1", 9).connect(),
        "RemotePairingManualPairingService.open_stream":
            lambda: tunnel_service.RemotePairingManualPairingService("ident", "127.0.0.1", 9).open_stream(),
    }


NETWORK_NAMES = list(_network_calls())


@pytest.mark.parametrize("name", NETWORK_NAMES)
def test_a_bonjour_browse_or_a_remotepairing_connection_is_refused(no_real_devices, name) -> None:
    with pytest.raises(PermissionError, match="never reaches a device"):
        asyncio.run(_network_calls()[name]())
    assert no_real_devices.attempts, "recorded, so the teardown fails a test that swallowed it"
    no_real_devices.clear()


def test_the_network_entry_points_carry_the_guard_s_mark() -> None:
    from pymobiledevice3 import bonjour
    from pymobiledevice3.remote import tunnel_service

    from . import device_guard

    for call in (bonjour.browse_service, bonjour.iter_browse_service,
                 tunnel_service.RemotePairingTunnelService.connect,
                 tunnel_service.RemotePairingManualPairingService.open_stream):
        assert getattr(call, device_guard.MARK, False), call


def test_the_real_xcode_finder_test_may_only_read(monkeypatch) -> None:
    """The opt-in real-Xcode finder test's Runner may start Spotlight and
    `codesign --verify`, and nothing else: never xcodebuild, devicectl or a
    codesign that signs. It needs conftest's switch (its marker) and the
    owner's GRAFT_REAL_XCODE_TESTS=1, both."""
    reads = [["/usr/bin/mdfind", 'kMDItemCFBundleIdentifier == "com.apple.dt.Xcode"'],
             ["/usr/bin/codesign", "--verify", "-R", "=anchor apple", "/Applications/Xcode.app"]]
    never = [["/Applications/Xcode.app/Contents/Developer/usr/bin/xcodebuild", "-checkFirstLaunchStatus"],
             ["/Applications/Xcode.app/Contents/Developer/usr/bin/devicectl", "list", "devices"],
             ["/usr/bin/codesign", "--verify", "-s", "-", "/Applications/Xcode.app"],
             ["/usr/bin/codesign", "-s", "-", "/Applications/Xcode.app"],
             ["/usr/bin/codesign", "--verify", "--force", "/Applications/Xcode.app"],
             [Path("/usr/bin/codesign").name, "--verify", "/Applications/Xcode.app"],  # by bare name
             ["/usr/bin/true"], []]
    monkeypatch.setenv(device_guard.REAL_XCODE_ENV, "1")
    assert not any(device_guard.real_xcode_read(argv) for argv in reads + never), "the switch is off"
    device_guard.allow_real_xcode(True)
    try:
        assert all(device_guard.real_xcode_read(argv) for argv in reads)
        assert not any(device_guard.real_xcode_read(argv) for argv in never)
        monkeypatch.delenv(device_guard.REAL_XCODE_ENV)
        assert not any(device_guard.real_xcode_read(argv) for argv in reads), "the owner didn't opt in"
    finally:
        device_guard.allow_real_xcode(False)


def test_the_suite_never_asks_a_real_devicectl_which_apps_a_tv_has(tmp_path, monkeypatch, no_real_devices) -> None:
    """`--resign-tv --if-installed` asks `devicectl device info apps`, which
    reaches the Apple TV. The real Runner refuses it before it starts, opted
    in to the real-Xcode finder test or not, and `tv_has_app` takes that as
    "can't tell". The Xcode is a path under tmp_path with no devicectl in it,
    so even a broken guard would meet a missing file, never a TV."""
    from graft_ipa.xcode_tv import xcode_devices
    from graft_ipa.xcode_tv.run import Runner
    from graft_ipa.xcode_tv.xcode import XcodeCopy

    copy = XcodeCopy(app=tmp_path / "Xcode.app", version=(26, 2), build="17C52", tvos_sdk=(26, 2))
    argv = [str(copy.devicectl), "device", "info", "apps", "--device", "0000XXXX-XXXXXXXXXXXXXX0A",
            "--bundle-id", "com.example.app.ABCDE12345", "--json-output", str(tmp_path / "apps.json")]
    monkeypatch.setattr(xcode_devices, "coredevice_matches", lambda c, **kw: True)
    monkeypatch.setenv(device_guard.REAL_XCODE_ENV, "1")
    for opted_in in (False, True):
        device_guard.allow_real_xcode(opted_in)
        try:
            assert not device_guard.real_xcode_read(argv)
            assert xcode_devices.tv_has_app(copy, Runner(), tmp_path / "work", udid="0000XXXX-XXXXXXXXXXXXXX0A",
                                            bundle_id="com.example.app.ABCDE12345") is None
        finally:
            device_guard.allow_real_xcode(False)
        assert any("xcode_tv.run.Runner.run" in a for a in no_real_devices.attempts), "refused, and recorded"
        no_real_devices.clear()
    assert not (tmp_path / "work").exists() or list((tmp_path / "work").iterdir()) == []


def test_without_its_marker_the_real_runner_is_refused_even_opted_in(monkeypatch, no_real_devices) -> None:
    from graft_ipa.xcode_tv.run import Runner

    monkeypatch.setenv(device_guard.REAL_XCODE_ENV, "1")
    with pytest.raises(PermissionError, match="never reaches a device"):
        Runner().run(["/usr/bin/mdfind", "kMDItemCFBundleIdentifier == x"])
    assert no_real_devices.attempts
    no_real_devices.clear()
