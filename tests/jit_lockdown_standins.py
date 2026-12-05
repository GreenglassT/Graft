"""A lockdown session as `readiness.read_device` and `ddi` reach it, with
no device: pymobiledevice3's own service classes (InstallationProxy, the
image mounter) run over it, and only the plists on the wire are scripted.

`FakeLockdown.start_lockdown_service` hands each service a `Wire` whose
`answer` replies to each request; an answer of None never comes (a device
that stops answering). Installed in place of pymobiledevice3's
`create_using_usbmux` or Graft's `device_session.open_lockdown` by the
test, over the usbmux stand-in (`tests/usbmux_standins.py`).
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from typing import Any

#: A service's replies: the request in, the reply out (None: never answered).
Answer = Callable[[dict[str, Any]], dict[str, Any] | None]


class Wire:
    """One service connection: plist requests in, scripted replies out."""

    def __init__(self, name: str, answer: Answer) -> None:
        self.name, self.answer = name, answer
        self.requests: list[dict[str, Any]] = []
        self.closed = False
        self._asked: dict[str, Any] | None = None

    async def send_plist(self, request: dict[str, Any]) -> None:
        self.requests.append(request)
        self._asked = request

    async def recv_plist(self, *_a: Any, **_k: Any) -> dict[str, Any]:
        assert self._asked is not None, f"{self.name}: a read with nothing asked"
        reply = self.answer(self._asked)
        if reply is None:
            await asyncio.sleep(3600)  # the device never answers
        return reply  # type: ignore[return-value]

    async def send_recv_plist(self, request: dict[str, Any], *_a: Any, **_k: Any) -> dict[str, Any]:
        await self.send_plist(request)
        return await self.recv_plist()

    async def close(self) -> None:
        self.closed = True


def never(_request: dict[str, Any]) -> None:
    """A service that never answers."""
    return None


class FakeLockdown:
    """A lockdown session: its values, Developer Mode, and services by name
    (a part of the service's name → its `Answer`)."""

    def __init__(self, *, paired: bool = True, ios: str = "26.1", product: str = "iPhone16,1",
                 developer_mode: bool = True, services: dict[str, Answer] | None = None) -> None:
        self.paired = paired
        self.product_version = ios
        self.product_type = product
        self.all_values = {"ProductVersion": ios, "ProductType": product, "DeviceName": "Example iPhone"}
        self.developer_mode = developer_mode
        self.services = dict(services or {})
        self.wires: list[Wire] = []
        self.closed = False

    async def get_value(self, domain: str | None = None, key: str | None = None) -> Any:
        if domain == "com.apple.security.mac.amfi" and key == "DeveloperModeStatus":
            return self.developer_mode
        return self.all_values if key is None else self.all_values.get(key)

    async def start_lockdown_service(self, name: str, include_escrow_bag: bool = False) -> Wire:
        for part, answer in self.services.items():
            if part in name:
                wire = Wire(name, answer)
                self.wires.append(wire)
                return wire
        raise AssertionError(f"a service this stand-in wasn't given: {name}")

    async def close(self) -> None:
        self.closed = True


def mounter(*, lookup: dict[str, Any] | None, devices: list[dict[str, Any]] | None = None) -> Answer:
    """The image mounter: `lookup` is LookupImage's reply, `devices`
    CopyDevices' `EntryList` (None: a mounter without CopyDevices)."""

    def answer(request: dict[str, Any]) -> dict[str, Any] | None:
        command = request.get("Command")
        if command == "LookupImage":
            return lookup or {}
        if command == "CopyDevices":
            return {"EntryList": devices} if devices is not None else {"Error": "UnknownCommand"}
        if command == "Hangup":
            return {}
        raise AssertionError(f"the image mounter was asked {command!r}")

    return answer
