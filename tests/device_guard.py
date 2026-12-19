"""No test reaches a device through frida or pymobiledevice3, in its own
process or in a Python child of the suite.

conftest's `no_real_devices` points USBMUXD_SOCKET_ADDRESS at a socket
nothing listens on, which pymobiledevice3 honours, and that was all that
stood between a test and the phones on this Mac's USB. frida reads no such
variable: a new dump test's first run, before it was stubbed, let the dump's
own device check start a frida device listing, a local usbmuxd enumeration,
and nothing stopped it. This guard owes nothing to `graft_ipa`. As frida or
pymobiledevice3 is imported (or at once, if it already was), their device
entry points are replaced, whatever the code under test then does:

- frida, the real one: each module-level call that reaches its DeviceManager
  (`FRIDA_ENTRY_POINTS`: `get_usb_device`, `get_device_manager`,
  `enumerate_devices`, `get_device`, `get_local_device`, `get_remote_device`
  and the rest), `frida.core.get_device_manager`, `frida.core.DeviceManager`
  and the native `frida._frida.DeviceManager` refuse, always.
- pymobiledevice3: `usbmux.list_devices`, `lockdown.create_using_usbmux`
  and, under every usbmux connection, `usbmux.MuxConnection.
  create_usbmux_socket` refuse the real usbmuxd (`usbmux_target`): no
  address and no USBMUXD_SOCKET_ADDRESS (pymobiledevice3's default),
  /var/run/usbmuxd however it is spelled, any socket outside the temp
  folder, or a TCP address (usbmuxd over TCP, or a relay to it). A socket of
  the test's own, under the temp folder, is let through: conftest's
  no-usbmuxd socket, `tests/fake_usbmuxd.py`'s.
- pymobiledevice3's network side, always: a Bonjour browse
  (`bonjour.browse_service`, `bonjour.iter_browse_service`, which every
  RemotePairing browse goes through) and a RemotePairing connection
  (`RemotePairingTunnelService.connect`,
  `RemotePairingManualPairingService.open_stream`). An Apple TV is reached
  that way, over Wi-Fi, and none of it reads USBMUXD_SOCKET_ADDRESS.
- Graft's own `xcode_tv.run.Runner.run`, always: the one seam for every
  command the free-account Apple TV path runs (the person's Xcode, Spotlight),
  so a test never runs one by accident. The one exception is the opt-in
  real-Xcode finder test (its `real_xcode` marker and the owner's
  GRAFT_REAL_XCODE_TESTS=1, both, in this process only): it may start
  `/usr/bin/mdfind` and `/usr/bin/codesign --verify`, which only read, and
  nothing else (`real_xcode_read`).

A test opts in with a fake, never a switch (for the Runner, a fake runner
passed in): a stand-in `frida` in
sys.modules (tests/test_frida_probe.py), or one under the temp folder, which
is left alone as it is imported; a monkeypatched `list_devices` or
`create_using_usbmux` (tests/usbmux_standins.py), which takes the guarded
one's place; or a usbmuxd of its own under the temp folder.

In this process for the whole session (`install`, from conftest, before any
test module imports either), and in every Python child the suite starts
(`install_in_child`, from tests/child_site). A child started with `-I`, `-E`
or `-S` skips tests/child_site: those are the program guard's, which refuses
a real interpreter running frida's work (dump.py, frida_probe.py, the dump's
launcher, `-c` code or `-m` modules that name frida) and frida's own tools,
bagbak and iproxy (tests/program_guard.py). What neither sees: frida or
pymobiledevice3 imported before `install` and bound by name then (the socket
guard still stands under pymobiledevice3), and a device reached some other
way than these two.

A refusal raises `DeviceRefused` (a PermissionError, so the code under test
takes its "couldn't" path) and is recorded: in this process for conftest's
`no_real_devices`, which fails the test at teardown even if the code
swallowed it; in a child, in the program guard's log (GRAFT_TEST_PROGRAM_LOG),
which `forbidden_programs` reads.
"""

from __future__ import annotations

import functools
import importlib.machinery
import inspect
import os
import sys
import tempfile
from collections.abc import Callable
from types import ModuleType
from typing import Any

#: Where macOS's usbmuxd listens: the phones and tablets on this Mac.
REAL_USBMUXD = "/var/run/usbmuxd"
#: Where pymobiledevice3 reads another usbmuxd's address from.
USBMUXD_ENV = "USBMUXD_SOCKET_ADDRESS"
#: frida's module-level calls, each of which reaches its DeviceManager.
FRIDA_ENTRY_POINTS = (
    "get_device_manager", "get_usb_device", "get_local_device", "get_remote_device", "get_device",
    "get_device_matching", "enumerate_devices", "attach", "spawn", "resume", "kill",
    "inject_library_file", "inject_library_blob", "query_system_parameters", "shutdown",
)
#: Set on each guarded call, so a test can see that a binding is the guard's.
MARK = "__device_guard__"
#: The owner's opt-in for the real-Xcode finder test ...
REAL_XCODE_ENV = "GRAFT_REAL_XCODE_TESTS"
#: ... and the marker it carries.
REAL_XCODE_MARKER = "real_xcode"
#: conftest's switch, on for that test alone (`allow_real_xcode`).
_REAL_XCODE_ALLOWED = False

_FRIDA_HINT = "fake frida (a stand-in module in sys.modules, or one under tmp_path)"
_NETWORK_HINT = ("fake the browse or the service the code is handed (an Apple TV is reached over "
                 "Wi-Fi; tests/test_appletv_*.py)")
_RUNNER_HINT = "pass the code a fake runner (tests/test_xcode_tv_finder.py's FakeRunner)"
_USBMUX_HINT = ("fake the call (tests/usbmux_standins.py), or give the test a usbmuxd of its own "
                "under tmp_path (tests/fake_usbmuxd.py)")


class DeviceRefused(PermissionError):
    """A test reached for a device through frida, or through pymobiledevice3's
    usbmux aimed at the real usbmuxd."""


def _temp_roots() -> tuple[str, ...]:
    roots = {tempfile.gettempdir(), "/private/var/folders", "/var/folders", "/private/tmp", "/tmp"}
    return tuple(os.path.realpath(r) for r in roots) + tuple(roots)


def _test_owned(path: str) -> bool:
    """Whether `path` is under the temp folder, where a test's own files are."""
    real = os.path.realpath(path)
    return any(real == r or real.startswith(r.rstrip(os.sep) + os.sep) for r in _temp_roots())


def usbmux_target(address: Any) -> str | None:
    """The real usbmuxd `address` would reach, read as pymobiledevice3 reads
    it (`MuxConnection._resolve_usbmux_address`), or None for a socket of the
    test's own under the temp folder."""
    if address is None:
        address = os.environ.get(USBMUXD_ENV)
    if address is None:
        return f"{REAL_USBMUXD} (no address and no {USBMUXD_ENV}: pymobiledevice3's default)"
    address = os.fsdecode(address) if isinstance(address, bytes) else str(address)
    if ":" in address:
        return f"{address} (usbmuxd over TCP, or a relay to it)"
    if os.path.realpath(address) == os.path.realpath(REAL_USBMUXD) or not _test_owned(address):
        return address
    return None


def _refusal(record: Callable[[str], None], where: str, detail: str, hint: str) -> DeviceRefused:
    record(f"device: {where}{detail}")
    return DeviceRefused(
        f"the test suite never reaches a device: `{where}`{detail}; {hint}, and see tests/device_guard.py"
    )


def _marked(fn: Callable) -> Callable:
    setattr(fn, MARK, True)
    return fn


def _guard_frida(module: ModuleType, record: Callable[[str], None], setattr_: Callable[..., Any]) -> None:
    def refusing(where: str, real: Callable) -> Callable:
        def refuse(*_args, **_kwargs):
            raise _refusal(record, where, "", _FRIDA_HINT)

        if not isinstance(real, type):
            functools.update_wrapper(refuse, real)
        refuse.__name__ = refuse.__qualname__ = where.rsplit(".", 1)[-1]
        return _marked(refuse)

    for name in FRIDA_ENTRY_POINTS:
        real = getattr(module, name, None)
        if callable(real):
            setattr_(module, name, refusing(f"frida.{name}", real))
    core = getattr(module, "core", None)
    if isinstance(core, ModuleType):
        if callable(getattr(core, "get_device_manager", None)):
            setattr_(core, "get_device_manager", refusing("frida.core.get_device_manager", core.get_device_manager))
        manager = getattr(core, "DeviceManager", None)
        if isinstance(manager, type):
            setattr_(manager, "__init__", refusing("frida.core.DeviceManager", manager.__init__))
    native = getattr(module, "_frida", None)
    if isinstance(native, ModuleType) and callable(getattr(native, "DeviceManager", None)):
        setattr_(native, "DeviceManager", refusing("frida._frida.DeviceManager", native.DeviceManager))


def _guarding_the_address(where: str, real: Callable, record: Callable[[str], None]) -> Callable:
    """`real`, an async pymobiledevice3 call that takes `usbmux_address`,
    refusing the real usbmuxd before it runs."""
    signature = inspect.signature(real)

    @functools.wraps(real)
    async def guarded(*args, **kwargs):
        try:
            address = signature.bind(*args, **kwargs).arguments.get("usbmux_address")
        except TypeError:
            address = kwargs.get("usbmux_address")
        if (target := usbmux_target(address)) is not None:
            raise _refusal(record, where, f" (to {target})", _USBMUX_HINT)
        return await real(*args, **kwargs)

    return _marked(guarded)


def _guard_usbmux(module: ModuleType, record: Callable[[str], None], setattr_: Callable[..., Any]) -> None:
    if callable(getattr(module, "list_devices", None)):
        setattr_(module, "list_devices",
                 _guarding_the_address("pymobiledevice3.usbmux.list_devices", module.list_devices, record))
    mux = getattr(module, "MuxConnection", None)
    if isinstance(mux, type) and callable(getattr(mux, "create_usbmux_socket", None)):
        guarded = _guarding_the_address("pymobiledevice3.usbmux.MuxConnection.create_usbmux_socket",
                                        mux.create_usbmux_socket, record)
        setattr_(mux, "create_usbmux_socket", staticmethod(guarded))


def _guard_lockdown(module: ModuleType, record: Callable[[str], None], setattr_: Callable[..., Any]) -> None:
    if callable(getattr(module, "create_using_usbmux", None)):
        setattr_(module, "create_using_usbmux", _guarding_the_address(
            "pymobiledevice3.lockdown.create_using_usbmux", module.create_using_usbmux, record))


def _refusing_async(where: str, real: Callable, record: Callable[[str], None]) -> Callable:
    """`real`, an async pymobiledevice3 call that reaches the network (a
    Bonjour browse, a RemotePairing connection), refused before it runs."""

    @functools.wraps(real)
    async def refuse(*_args, **_kwargs):
        raise _refusal(record, where, "", _NETWORK_HINT)

    return _marked(refuse)


def _refusing_async_gen(where: str, real: Callable, record: Callable[[str], None]) -> Callable:
    """`real`, an async generator that browses Bonjour, refused at its first
    step."""

    @functools.wraps(real)
    async def refuse(*_args, **_kwargs):
        raise _refusal(record, where, "", _NETWORK_HINT)
        yield  # an async generator, as `real` is

    return _marked(refuse)


def _guard_bonjour(module: ModuleType, record: Callable[[str], None], setattr_: Callable[..., Any]) -> None:
    # Every browse goes through these two (`browse_remotepairing`,
    # `browse_remotepairing_manual_pairing`, `iter_browse_remotepairing` call
    # them by their module-global name).
    if callable(getattr(module, "browse_service", None)):
        setattr_(module, "browse_service",
                 _refusing_async("pymobiledevice3.bonjour.browse_service", module.browse_service, record))
    if callable(getattr(module, "iter_browse_service", None)):
        setattr_(module, "iter_browse_service", _refusing_async_gen(
            "pymobiledevice3.bonjour.iter_browse_service", module.iter_browse_service, record))


def _guard_tunnel_service(module: ModuleType, record: Callable[[str], None], setattr_: Callable[..., Any]) -> None:
    for cls_name, method in (("RemotePairingTunnelService", "connect"),
                             ("RemotePairingManualPairingService", "open_stream")):
        cls = getattr(module, cls_name, None)
        if isinstance(cls, type) and callable(getattr(cls, method, None)):
            setattr_(cls, method, _refusing_async(
                f"pymobiledevice3 {cls_name}.{method}", getattr(cls, method), record))


def allow_real_xcode(allowed: bool) -> None:
    """conftest's switch, on for an opt-in real-Xcode finder test alone."""
    global _REAL_XCODE_ALLOWED
    _REAL_XCODE_ALLOWED = bool(allowed)


def real_xcode_read(cmd: Any) -> bool:
    """Whether the Runner may start `cmd`: only in an opt-in real-Xcode
    finder test (conftest's switch and the owner's GRAFT_REAL_XCODE_TESTS=1),
    and only Spotlight's `mdfind` or a `codesign --verify`, which read and
    change nothing. Never xcodebuild, devicectl, or a codesign that signs."""
    if not _REAL_XCODE_ALLOWED or os.environ.get(REAL_XCODE_ENV) != "1":
        return False
    words = [str(w) for w in cmd] if isinstance(cmd, (list, tuple)) else []
    if words[:1] == ["/usr/bin/mdfind"]:
        return True
    return (words[:2] == ["/usr/bin/codesign", "--verify"]
            and not {"-s", "--sign", "-f", "--force", "--remove-signature"} & set(words))


def _guard_xcode_runner(module: ModuleType, record: Callable[[str], None], setattr_: Callable[..., Any]) -> None:
    runner = getattr(module, "Runner", None)
    if isinstance(runner, type) and callable(getattr(runner, "run", None)):
        real = runner.run

        @functools.wraps(real)
        def refuse(_self, cmd=(), *args, **kwargs):
            if real_xcode_read(cmd):
                return real(_self, cmd, *args, **kwargs)
            raise _refusal(record, "graft_ipa.xcode_tv.run.Runner.run", f" ({' '.join(map(str, cmd))[:80]})",
                           _RUNNER_HINT)

        setattr_(runner, "run", _marked(refuse))


def _guards(record: Callable[[str], None], setattr_: Callable[..., Any]) -> dict[str, Callable[[ModuleType], None]]:
    return {
        "frida": lambda m: _guard_frida(m, record, setattr_),
        "pymobiledevice3.usbmux": lambda m: _guard_usbmux(m, record, setattr_),
        "pymobiledevice3.lockdown": lambda m: _guard_lockdown(m, record, setattr_),
        "pymobiledevice3.bonjour": lambda m: _guard_bonjour(m, record, setattr_),
        "pymobiledevice3.remote.tunnel_service": lambda m: _guard_tunnel_service(m, record, setattr_),
        "graft_ipa.xcode_tv.run": lambda m: _guard_xcode_runner(m, record, setattr_),
    }


class _OnImport:
    """A finder first on sys.meta_path: each guarded module, found where the
    path finder finds it, is guarded as soon as it has run, before anything
    can bind its calls. A module under the temp folder is a test's own fake,
    and is left as it is."""

    def __init__(self, guards: dict[str, Callable[[ModuleType], None]]) -> None:
        self.guards = guards

    def find_spec(self, name, path=None, target=None):
        guard = self.guards.get(name)
        if guard is None:
            return None
        spec = importlib.machinery.PathFinder.find_spec(name, path)
        if spec is None or spec.loader is None or not hasattr(spec.loader, "exec_module"):
            return spec
        if spec.origin and _test_owned(spec.origin):
            return spec
        load = spec.loader.exec_module

        def exec_module(module):
            load(module)
            guard(module)

        spec.loader.exec_module = exec_module
        return spec


def _install(record: Callable[[str], None]) -> None:
    guards = _guards(record, setattr)
    for name, guard in guards.items():
        module = sys.modules.get(name)
        origin = getattr(module, "__file__", None)
        if isinstance(module, ModuleType) and origin and not _test_owned(origin):
            guard(module)
    sys.meta_path.insert(0, _OnImport(guards))


def install(record: Callable[[str], None]) -> None:
    """Guard this process for good (the suite's own: conftest, at import)."""
    _install(record)


def install_in_child(log: str | None) -> None:
    """Guard a child process for good: what tests/child_site's
    sitecustomize runs. A refusal is appended to `log` when there is one."""

    def record(what: str) -> None:
        if not log:
            return
        with open(log, "a") as fh:
            fh.write(f"pid {os.getpid()}: {what}\n")

    _install(record)
