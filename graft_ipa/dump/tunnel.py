"""The way to the device's SSH: a usbmux connection to its port 22, and the
login over it.

Everything that reaches the device's port 22 comes through here: the readiness
probe (is OpenSSH up, is the password right, which frida-server is it), the
device's own launcher (`launch`), Graft's copy of an app (`pull`), and
frida-ios-dump's dump. One copy of "reach the phone, log in", because two
copies is how one of them kept a fixed port 2222 after the other had moved off
it.

Through usbmuxd, which macOS runs, by pymobiledevice3, which Graft already
carries: nothing to install on the Mac. It was Homebrew's iproxy, on a local
port. Now there is no local port where none is needed: paramiko is handed the
connected socket itself (`over_ssh`). dump.py takes a host and a port, so it
gets one (`forward_once`), on 127.0.0.1, for one connection, for the length of
the dump. And always pinned to the UDID, never "the first device usbmuxd
lists", which with two on the wire answers for the wrong one.
"""

from __future__ import annotations

import asyncio
import contextlib
import logging
import os
import selectors
import socket
import threading
from collections.abc import Callable, Iterator
from typing import NamedTuple, TypeVar

from .base import DecryptError

T = TypeVar("T")

#: How long a probe waits: for usbmuxd to connect, and for SSH to answer.
PROBE_TIMEOUT = 6

#: The device's SSH port.
SSH_PORT = 22

#: Where `forward_once` listens, and so the host dump.py is given. Loopback
#: only: the port carries a connection to the device's sshd.
FORWARD_HOST = "127.0.0.1"

#: How much one read moves, either way.
_CHUNK = 65536

#: There is no default password. Graft sends only a password its owner
#: entered (the owner's decision, 2026-11-28: "it shouldn't ever send a pass you didn't
#: enter"). The stock jailbreak password used to be the fallback, and a check
#: sent it, as root, to a phone whose owner had asked for no login at all.


class NoTunnel(DecryptError):
    """No connection to the device's port: usbmuxd didn't answer, no device
    (or more than one) answers to the UDID over USB, or the device refused."""


class PortRefused(NoTunnel):
    """The device is there and refused the connection: nothing listens on
    that port. What a stock iPhone or iPad says about port 22, so the probe
    reads it as an answer (`decrypt_ready.probe`); everywhere else it is
    "couldn't ask", like any NoTunnel."""


_CABLE = "connect the iPhone or iPad with a cable: Graft reaches its SSH over USB"


def connect(udid: str | None, port: int = SSH_PORT, *,
            timeout: float | None = PROBE_TIMEOUT) -> socket.socket:
    """A socket connected through usbmuxd to `port` on the device `udid`,
    blocking, with `timeout` (None: none). NoTunnel when it can't be:
    PortRefused when the device refused the port.

    Pinned: the device whose UDID this is, on USB, and refused when there is
    none or more than one. Never the first device listed, and never one on
    Wi-Fi alone: USB only, as iproxy was without `-n`.
    """
    if not udid:
        raise NoTunnel("no device was named to reach over usbmux", hint=_CABLE)
    try:
        sock = asyncio.run(asyncio.wait_for(_connect(udid, port), PROBE_TIMEOUT))
    except TimeoutError as e:
        raise NoTunnel(f"usbmuxd didn't connect to port {port} on {udid} in time",
                       hint="unplug the device and plug it in again") from e
    # Handed back non-blocking, for asyncio.
    sock.settimeout(timeout)
    return sock


async def _connect(udid: str, port: int) -> socket.socket:
    from pymobiledevice3 import usbmux
    from pymobiledevice3.exceptions import (
        BadDevError,
        ConnectionFailedError,
        ConnectionFailedToUsbmuxdError,
    )

    usbmuxd_down = NoTunnel(
        "usbmuxd, which reaches the iPhone or iPad, didn't answer",
        hint="unplug the device and plug it in again; macOS starts usbmuxd when one connects",
    )
    try:
        listed = await usbmux.list_devices()
    except Exception as e:
        raise usbmuxd_down from e
    device = _pinned(listed, udid)
    try:
        return await device.connect(port)
    except ConnectionFailedToUsbmuxdError as e:
        raise usbmuxd_down from e
    except ConnectionFailedError as e:
        # Before BadDevError's family: usbmuxd reached the device, which said no.
        raise PortRefused(
            f"{udid} refused a connection on port {port}",
            hint="nothing listens there: on a jailbroken device, install OpenSSH from Sileo "
            "or Zebra, or respring if it is installed",
        ) from e
    except BadDevError as e:
        raise NoTunnel(f"{udid} was unplugged as Graft connected to it", hint=_CABLE) from e
    except Exception as e:
        raise NoTunnel(f"usbmuxd couldn't connect to port {port} on {udid}: "
                       f"{type(e).__name__}: {e}".rstrip(": "), hint=_CABLE) from e


def _pinned(listed: list, udid: str):
    """The one device on USB that answers to `udid`, else NoTunnel."""
    on_usb = [d for d in listed if d.is_usb and d.matches_udid(udid)]
    if not on_usb:
        return _no_device(listed, udid)
    if len(on_usb) > 1:
        # `matches_udid` ignores dashes, so two serials can answer to one.
        # A failed dump's hint on the app's Decrypt card, which names the
        # device it picked; Terminal's own run names the command (`cli_hint`).
        raise NoTunnel(
            f"more than one USB device answers to {udid}",
            hint="unplug all but the one to reach, then try again",
            cli_hint="unplug all but the one to reach, or name it by its full UDID as "
            "`graft --devices` lists it",
        )
    return on_usb[0]


def _no_device(listed: list, udid: str):
    on_wifi = any(d.matches_udid(udid) for d in listed)
    raise NoTunnel(
        f"{udid} is connected over Wi-Fi only" if on_wifi else f"no device with UDID {udid} is connected",
        hint=_CABLE,
    )


def with_tunnel(udid: str | None, work: Callable[[socket.socket], T]) -> T | None:
    """`work(sock)` over a fresh connection to the device's port 22, closed
    after, or None when there is none (NoTunnel, a refusal included)."""
    try:
        sock = connect(udid)
    except NoTunnel:
        return None
    with sock:
        return work(sock)


def ssh_user() -> str:
    """The login on the phone: `GRAFT_SSH_USER`, or root."""
    return os.environ.get("GRAFT_SSH_USER", "root")


def ssh_key() -> str | None:
    """A key file to log in with (`GRAFT_SSH_KEY`), or None for the password."""
    return os.environ.get("GRAFT_SSH_KEY") or None


def resolve_ssh_password(udid: str | None) -> str | None:
    """The root SSH password for `udid`: env, then Keychain, else None.

    Env first so a one-off run can override without touching stored state, the
    same precedence `signer.resolve_p12_password` uses for the .p12.

    The Keychain step is what makes this usable from the GUI at all: a
    Dock-launched app inherits the launchd environment, which has no
    `GRAFT_SSH_PASS` and no way to acquire one, so an env-only credential meant
    decryption worked from a shell and silently failed from the app.

    Keyed by UDID because the password belongs to a *device*. None when
    nothing was entered: never the stock default, which is a password nobody
    gave Graft. The caller says so (`diagnose`, rule `ssh-no-credential`)
    rather than logging in.
    """
    env = os.environ.get("GRAFT_SSH_PASS")
    if env:
        return env
    if udid:
        from .. import keychain

        stored = keychain.read_ssh_password(udid)
        if stored:
            return stored
    return None


def import_paramiko():
    """Import paramiko if it is installed, or None, with its logger muzzled.

    paramiko logs connection failures at ERROR and installs no handler, so
    Python's last-resort handler prints the exception *and a full traceback* to
    stderr. That is not a diagnostic here: the readiness check's whole job is
    to turn a failed probe into one sentence, and a phone whose sshd had
    stopped was printing thirty lines of paramiko internals above that
    sentence. In the GUI it is worse than noise: stderr is what the error
    banner shows.

    Silenced before the import rather than after, so a `paramiko` that is not
    installed still leaves the logger configured, and so this is testable
    without it. Imported here, on use, so the CLI's startup doesn't pay for it.
    """
    log = logging.getLogger("paramiko")
    if not any(isinstance(h, logging.NullHandler) for h in log.handlers):
        # A NullHandler is enough: `callHandlers` falls back to `lastResort`
        # only when it finds *no* handler in the chain. An application that
        # deliberately configures logging still gets the records.
        log.addHandler(logging.NullHandler())
    try:
        import paramiko
    except ImportError:
        return None
    return paramiko


def over_ssh(
    udid: str | None, work: Callable[[object], T], *,
    key: str | None = None, failed: T | None = None,
) -> T | None:
    """Log in to the phone over a fresh connection and return `work(client)`.

    None when paramiko isn't installed or there was no connection: Graft
    couldn't ask, which is not the same as being refused. `failed` when the
    login or `work` raised.

    `key` logs in with that key file and no password; without one, the
    device's root password as entered (`resolve_ssh_password`), and None with
    neither, without trying anything. The one copy of the login,
    for the readiness check's auth test and frida-server version, and for the
    device's own launcher.
    """
    # No key and no password entered: there is nothing to log in with, and
    # Graft doesn't guess one. "Couldn't ask", before any connection opens.
    password = None if key else resolve_ssh_password(udid)
    if not key and password is None:
        return None
    paramiko = import_paramiko()
    if paramiko is None:
        return None

    def session(sock: socket.socket) -> T | None:
        client = paramiko.SSHClient()
        client.set_missing_host_key_policy(paramiko.AutoAddPolicy())
        try:
            client.connect(
                # The connected socket is the transport: no host is looked up
                # and no local port exists. The name is only the host key's
                # label, in memory (no known_hosts is read or written).
                udid, port=SSH_PORT, sock=sock, username=ssh_user(),
                password=password,
                key_filename=key,
                # The key named, alone: `look_for_keys` would offer every
                # `~/.ssh/id_*` here as well, and the agent's keys likewise.
                timeout=PROBE_TIMEOUT, banner_timeout=PROBE_TIMEOUT,
                allow_agent=False, look_for_keys=False,
            )
            return work(client)
        except Exception:
            return failed
        finally:
            client.close()

    return with_tunnel(udid, session)


@contextlib.contextmanager
def forward_once(udid: str | None) -> Iterator[int]:
    """A local port, on 127.0.0.1 only, that carries one connection to the
    device's port 22 for the length of the block, for dump.py, which takes a
    host and a port; NoTunnel (before anything listens) when the device can't
    be reached.

    One connection, which is all dump.py makes (its copy runs on the same
    SSH transport): the listener closes as it accepts, so a second, from
    anything else on this Mac, is refused. Everything is closed when the block
    ends, however it ends, and the thread that carries the bytes with it.
    """
    device = connect(udid, timeout=None)
    listener = stop = wake = None
    worker: threading.Thread | None = None
    try:
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.bind((FORWARD_HOST, 0))
        listener.listen(1)
        stop, wake = socket.socketpair()
        worker = threading.Thread(target=_serve_once, args=(listener, device, stop),
                                  name="graft-forward-once", daemon=True)
        worker.start()
        yield listener.getsockname()[1]
    finally:
        if wake is not None:
            wake.close()  # `stop` reads end-of-file: the worker's signal
        if worker is not None:
            worker.join(timeout=5)
        for sock in (listener, stop, device):
            if sock is not None:
                sock.close()


def _serve_once(listener: socket.socket, device: socket.socket, stop: socket.socket) -> None:
    """Accept one connection, close the listener, and carry bytes between it
    and `device` until either closes or `stop` is readable."""
    with selectors.DefaultSelector() as waiting:
        waiting.register(listener, selectors.EVENT_READ)
        waiting.register(stop, selectors.EVENT_READ)
        ready = {key.fileobj for key, _ in waiting.select()}
    if stop in ready:
        return
    try:
        conn, _ = listener.accept()
    except OSError:
        return
    finally:
        listener.close()
    with conn:
        conn.settimeout(None)
        _splice(_socket_end(conn), _socket_end(device), stop=stop)


class _End(NamedTuple):
    """One side of a splice: what to wait on, and how to read and write it."""

    readable: object
    read: Callable[[], bytes]
    write: Callable[[bytes], None]


def _socket_end(sock: socket.socket) -> _End:
    return _End(sock, lambda: sock.recv(_CHUNK), sock.sendall)


def _write_all(fd: int, data: bytes) -> None:
    view = memoryview(data)
    while view:
        view = view[os.write(fd, view):]


def _splice(a: _End, b: _End, *, stop: socket.socket | None = None) -> None:
    """Bytes both ways between `a` and `b` until either side closes (or
    errs), or `stop` is readable."""
    with selectors.DefaultSelector() as waiting:
        waiting.register(a.readable, selectors.EVENT_READ, (a, b))
        waiting.register(b.readable, selectors.EVENT_READ, (b, a))
        if stop is not None:
            waiting.register(stop, selectors.EVENT_READ, None)
        while True:
            for key, _ in waiting.select():
                if key.data is None:
                    return
                source, sink = key.data
                try:
                    data = source.read()
                    if not data:
                        return
                    sink.write(data)
                except OSError:
                    return


def relay(udid: str, port: int, *, stdin: int = 0, stdout: int = 1) -> None:
    """Bytes between this process's stdin and stdout and `port` on `udid`,
    through usbmux, until either side closes: ssh's ProxyCommand
    (`graft --usbmux-connect`). NoTunnel when the connection can't be made.
    Nothing reaches stdout but what the device sent."""
    with connect(udid, port, timeout=None) as sock:
        _splice(_socket_end(sock),
                _End(stdin, lambda: os.read(stdin, _CHUNK), lambda data: _write_all(stdout, data)))
