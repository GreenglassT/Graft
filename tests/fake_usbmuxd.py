"""A usbmuxd that speaks the real plist protocol, on a private UNIX socket,
with stand-in devices behind it: for a CLI run in a subprocess, which a
monkeypatched `list_devices` can't reach.

pymobiledevice3 talks to it as it would to macOS's own (it honours
`USBMUXD_SOCKET_ADDRESS`): `ReadBUID` to learn the protocol, `ListDevices`,
then `Connect`, after which the connection is a raw pipe to the device's port.
Here that port is a scripted listener: it sends `greeting`, then echoes what
it receives, upper-cased, until the other end closes, or, with `hangs_up`,
closes at once. Nothing reaches a device or the network.
"""

from __future__ import annotations

import plistlib
import socket
import struct
import threading
from dataclasses import dataclass, field

import pytest

from .conftest import private_socket_path

_PLIST = 8
_VERSION = 1


@dataclass
class FakeDevice:
    serial: str
    connection_type: str = "USB"
    #: Whether anything listens on the ports asked for (False: CONNREFUSED).
    listening: bool = True
    greeting: bytes = b""
    hangs_up: bool = False
    #: Each port a `Connect` asked for, in host order.
    connects: list[int] = field(default_factory=list)


@dataclass
class FakeUsbmuxd:
    path: str
    devices: list[FakeDevice] = field(default_factory=list)

    def plug(self, serial: str, **kwargs) -> FakeDevice:
        device = FakeDevice(serial, **kwargs)
        self.devices.append(device)
        return device


def _recv_exactly(conn: socket.socket, size: int) -> bytes | None:
    data = b""
    while len(data) < size:
        chunk = conn.recv(size - len(data))
        if not chunk:
            return None
        data += chunk
    return data


def _read(conn: socket.socket) -> tuple[int, dict] | None:
    head = _recv_exactly(conn, 16)
    if head is None:
        return None
    length, _version, _message, tag = struct.unpack("<IIII", head)
    body = _recv_exactly(conn, length - 16)
    return None if body is None else (tag, plistlib.loads(body))


def _send(conn: socket.socket, tag: int, reply: dict) -> None:
    body = plistlib.dumps(reply)
    conn.sendall(struct.pack("<IIII", 16 + len(body), _VERSION, _PLIST, tag) + body)


def _device_port(conn: socket.socket, device: FakeDevice) -> None:
    if device.greeting:
        conn.sendall(device.greeting)
    if device.hangs_up:
        return
    while True:
        data = conn.recv(65536)
        if not data:
            return
        conn.sendall(data.upper())


def _serve(conn: socket.socket, usbmuxd: FakeUsbmuxd) -> None:
    with conn:
        while (got := _read(conn)) is not None:
            tag, request = got
            kind = request.get("MessageType")
            if kind == "ReadBUID":
                _send(conn, tag, {"BUID": "00000000-0000-0000-0000-000000000000"})
            elif kind == "ListDevices":
                _send(conn, tag, {"DeviceList": [
                    {"MessageType": "Attached", "DeviceID": n,
                     "Properties": {"SerialNumber": d.serial, "ConnectionType": d.connection_type}}
                    for n, d in enumerate(usbmuxd.devices, start=1)
                ]})
            elif kind == "Connect":
                device = usbmuxd.devices[request["DeviceID"] - 1]
                device.connects.append(socket.ntohs(request["PortNumber"]))
                _send(conn, tag, {"MessageType": "Result", "Number": 0 if device.listening else 3})
                if device.listening:
                    _device_port(conn, device)
                return
            else:
                _send(conn, tag, {"MessageType": "Result", "Number": 1})


@pytest.fixture
def fake_usbmuxd():
    """A fake usbmuxd listening on a fresh private socket; pass its `path` as
    `USBMUXD_SOCKET_ADDRESS` to the process under test."""
    found = FakeUsbmuxd(private_socket_path())
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    listener.bind(found.path)
    listener.listen(8)
    # A close from another thread needn't wake `accept`: it polls instead.
    listener.settimeout(0.1)
    stopping = threading.Event()

    def accept() -> None:
        while not stopping.is_set():
            try:
                conn, _ = listener.accept()
            except TimeoutError:
                continue
            except OSError:
                return
            conn.settimeout(None)
            threading.Thread(target=_serve, args=(conn, found), daemon=True).start()

    accepting = threading.Thread(target=accept, daemon=True)
    accepting.start()
    yield found
    stopping.set()
    accepting.join(timeout=2)
    listener.close()
