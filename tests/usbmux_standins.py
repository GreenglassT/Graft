"""usbmuxd as a test stands in for it, with no device anywhere.

`plug` lists a device the way `pymobiledevice3.usbmux.list_devices` does: a
real `MuxDevice` (so `matches_udid` and `is_usb` are pymobiledevice3's own),
whose `connect` hands back one end of a socketpair as the device's port, or
refuses as a device with nothing listening there does. Installed over
`list_devices`, the one call Graft's pinned connect makes (`tunnel.connect`),
so the pinning under test is Graft's, not the stand-in's.

The autouse `no_real_devices` guard stays underneath: anything that gets past
this stand-in meets a usbmuxd socket nothing listens on, and the real usbmuxd
is refused (tests/device_guard.py).
"""

from __future__ import annotations

import socket
from dataclasses import dataclass, field

import pytest


class Device:
    """One listed device and what reached it: each `connect`'s port, and the
    device's end of each connection (`far`), kept open for the test to read
    from, write to and see closed."""

    def __init__(self, serial: str, connection_type: str, devid: int, *,
                 listening: bool, greeting: bytes, hangs_up: bool) -> None:
        from pymobiledevice3 import usbmux
        from pymobiledevice3.exceptions import ConnectionFailedError

        self.serial = serial
        self.connects: list[int] = []
        self.far: list[socket.socket] = []
        self.ours: list[socket.socket] = []
        self.listening = listening
        #: What the device sends as a connection opens.
        self.greeting = greeting
        #: Whether it then closes its end, as a listener that isn't sshd may.
        self.hangs_up = hangs_up
        owner = self

        class _Listed(usbmux.MuxDevice):
            async def connect(self, port: int, usbmux_address: str | None = None) -> socket.socket:
                owner.connects.append(port)
                if not owner.listening:
                    # What usbmuxd answers when nothing listens on that port.
                    raise ConnectionFailedError(f"usbmuxd could not connect to port {port}: CONNREFUSED")
                ours, theirs = socket.socketpair()
                # Non-blocking, as pymobiledevice3 hands its socket back.
                ours.setblocking(False)
                owner.ours.append(ours)
                owner.far.append(theirs)
                if owner.greeting:
                    theirs.sendall(owner.greeting)
                if owner.hangs_up:
                    theirs.shutdown(socket.SHUT_WR)
                return ours

        self.listed = _Listed(devid, serial, connection_type)

    def close(self) -> None:
        for sock in (*self.far, *self.ours):
            sock.close()


@dataclass
class Usbmux:
    devices: list[Device] = field(default_factory=list)
    #: usbmuxd doesn't answer at all.
    down: bool = False
    #: How often it was asked for its devices.
    listings: int = 0

    def plug(self, serial: str, connection_type: str = "USB", *, listening: bool = True,
             greeting: bytes = b"", hangs_up: bool = False) -> Device:
        device = Device(serial, connection_type, len(self.devices) + 1,
                        listening=listening, greeting=greeting, hangs_up=hangs_up)
        self.devices.append(device)
        return device

    def close(self) -> None:
        for device in self.devices:
            device.close()


def install(monkeypatch: pytest.MonkeyPatch) -> Usbmux:
    """A usbmuxd with nothing plugged in, over pymobiledevice3's own
    `list_devices`, until `plug`. The caller closes the devices' ends
    (`Usbmux.close`)."""
    from pymobiledevice3 import usbmux as real
    from pymobiledevice3.exceptions import ConnectionFailedToUsbmuxdError

    found = Usbmux()

    async def list_devices(usbmux_address: str | None = None):
        found.listings += 1
        if found.down:
            raise ConnectionFailedToUsbmuxdError()
        return [d.listed for d in found.devices]

    monkeypatch.setattr(real, "list_devices", list_devices)
    return found


@pytest.fixture(name="usbmux")
def usbmux_fixture(monkeypatch: pytest.MonkeyPatch):
    """A usbmuxd with nothing plugged in until a test `plug`s a device."""
    found = install(monkeypatch)
    yield found
    found.close()
