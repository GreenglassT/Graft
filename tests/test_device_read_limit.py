"""A device verb ends when the device stops answering after lockdown opens.

`--devices`, `--device-info`, `--device-apps` and the icon reads opened a
lockdown session and then waited on the device with no limit: a Wi-Fi-paired
phone that dropped off the network mid-listing, with the connection left
half-open, held the verb (and the app's sidebar, which waits on it) until a
Stop. The reads after lockdown now share one budget
(`device_session.READ_SECONDS`), and the session's close is a `Teardown`.

No device is contacted: pymobiledevice3's boundary is faked, and the fake
device answers nothing.
"""

from __future__ import annotations

import asyncio
import threading
from collections.abc import Callable
from pathlib import Path
from typing import Any

import pymobiledevice3.lockdown as pmd_lockdown
import pymobiledevice3.services.installation_proxy as pmd_ip
import pymobiledevice3.services.springboard as pmd_springboard
import pymobiledevice3.usbmux as pmd_usbmux
import pytest

from graft_ipa import artwork, device_apps, device_info, device_session, devices
from graft_ipa.errors import DeviceStoppedAnsweringError, InstallError

UDID = "PLACEHOLDER-PHONE-ONE"

#: Long enough for the bounded verb on a loaded Mac; short against "for ever".
JOIN_SECONDS = 10.0


async def _never() -> Any:
    await asyncio.Event().wait()


class _Mux:
    serial = UDID
    connection_type = "Network"


class _SilentLockdown:
    """Open, named, and answering nothing from here on."""

    paired = True
    product_type = "iPhone16,1"
    product_version = "26.1"
    display_name = "iPhone 15 Pro"
    def __init__(self, *, close_hangs: bool = False) -> None:
        self.all_values = {"DeviceName": "Phone", "ProductVersion": "26.1"}
        self.close_hangs = close_hangs

    async def get_value(self, domain=None, key=None):
        return await _never()

    async def close(self):
        if self.close_hangs:
            await _never()


class _SilentProxy:
    def __init__(self, lockdown=None, **_):
        pass

    async def lookup(self, *_a, **_k):
        return await _never()

    async def get_apps(self, *_a, **_k):
        return await _never()

    async def close(self):
        pass


class _SilentSpringBoard:
    def __init__(self, lockdown=None, **_):
        pass

    async def get_icon_pngdata(self, _bundle_id):
        return await _never()


@pytest.fixture
def silent_phone(monkeypatch: pytest.MonkeyPatch) -> Callable[..., None]:
    def install(*, close_hangs: bool = False) -> None:
        async def mux_list():
            return [_Mux()]

        async def create_using_usbmux(serial=None, **_):
            return _SilentLockdown(close_hangs=close_hangs)

        monkeypatch.setattr(pmd_usbmux, "list_devices", mux_list)
        monkeypatch.setattr(pmd_lockdown, "create_using_usbmux", create_using_usbmux)
        monkeypatch.setattr(device_info, "create_using_usbmux", create_using_usbmux)
        monkeypatch.setattr(pmd_ip, "InstallationProxyService", _SilentProxy)
        monkeypatch.setattr(pmd_springboard, "SpringBoardServicesService", _SilentSpringBoard)
        # No frida probe for the frontmost app: not this test's subject.
        monkeypatch.setattr(device_apps, "_frontmost_bundle_id", lambda _udid: None)

    monkeypatch.setattr(device_session, "READ_SECONDS", 0.2)
    monkeypatch.setattr(device_session, "TEARDOWN_SECONDS", 0.2)
    return install


def _bounded(fn: Callable[[], Any]) -> dict[str, Any]:
    """`fn()` on a thread, failing the test if it hasn't returned in
    `JOIN_SECONDS`. The thread is a daemon, so a verb that waits for ever
    can't hold the suite."""
    out: dict[str, Any] = {}

    def target() -> None:
        try:
            out["value"] = fn()
        except BaseException as e:
            out["error"] = e

    worker = threading.Thread(target=target, daemon=True)
    worker.start()
    worker.join(JOIN_SECONDS)
    assert not worker.is_alive(), "still waiting on a device that stopped answering"
    return out


def test_devices_lists_a_phone_that_stops_answering_mid_listing(silent_phone) -> None:
    """The phone is still listed, from what lockdown said: only whether it
    has LiveContainer is unknown, as for any listing that couldn't tell."""
    silent_phone()

    out = _bounded(devices.list_devices)

    listing = out["value"]
    assert [d.udid for d in listing.devices] == [UDID]
    assert listing.devices[0].name == "iPhone 15 Pro"
    assert listing.devices[0].livecontainer_known is False
    assert listing.failures == []


def test_devices_close_that_hangs_is_bounded(silent_phone) -> None:
    silent_phone(close_hangs=True)

    out = _bounded(devices.list_devices)

    assert [d.udid for d in out["value"].devices] == [UDID]


def test_device_info_is_unreachable_when_the_phone_stops_answering(silent_phone) -> None:
    silent_phone()

    out = _bounded(lambda: device_info.read_device_info(UDID))

    assert out == {"value": None}


def test_device_info_close_that_hangs_is_bounded(silent_phone, monkeypatch) -> None:
    """The record is read, and the close that follows hangs."""
    silent_phone(close_hangs=True)

    async def answered(self, domain=None, key=None):
        return {}

    monkeypatch.setattr(_SilentLockdown, "get_value", answered)

    out = _bounded(lambda: device_info.read_device_info(UDID))

    assert out["value"] is not None
    assert out["value"].udid == UDID


def test_device_apps_says_the_phone_stopped_answering(silent_phone) -> None:
    """Raised, not an empty phone (`list_installed_apps`'s promise), and in
    words: a device error with a hint, not a raw TimeoutError."""
    silent_phone()

    out = _bounded(lambda: device_apps.list_installed_apps(UDID))

    error = out["error"]
    assert isinstance(error, DeviceStoppedAnsweringError)
    assert isinstance(error, InstallError)
    assert "stopped answering" in str(error)
    assert error.hint


def test_device_icons_give_up_on_a_phone_that_stops_answering(silent_phone) -> None:
    """Nothing read in time: no icons, in time, and no error (`icons_for`
    decorates a listing)."""
    silent_phone()

    out = _bounded(
        lambda: asyncio.run(device_apps._icons_from_device_async(["com.example.app"], UDID))
    )

    assert out == {"value": {}}


def _png(tag: bytes) -> bytes:
    return b"\x89PNG\r\n\x1a\n" + tag


class _SlowSpringBoard:
    """Answers the placeholder probe and the first two ids at once, then
    stops answering: a slow Wi-Fi link that runs out of time mid-batch."""

    answered = 0

    def __init__(self, lockdown=None, **_):
        pass

    async def get_icon_pngdata(self, bundle_id):
        if bundle_id not in ("com.example.one", "com.example.two"):
            if type(self).answered:
                return await _never()
            type(self).answered += 1
            return _png(b"-placeholder")
        return _png(b"-" + bundle_id.encode())


def test_icons_read_before_the_time_runs_out_are_kept_and_cached(silent_phone, monkeypatch) -> None:
    """The budget is checked per icon, and what was read is kept: wrapped
    around the whole batch, a slow link threw every icon away, cached none,
    and the next listing ran out of time again."""
    silent_phone()
    _SlowSpringBoard.answered = 0
    monkeypatch.setattr(pmd_springboard, "SpringBoardServicesService", _SlowSpringBoard)

    out = _bounded(lambda: device_apps.icons_for(
        ["com.example.one", "com.example.two", "com.example.three"], udid=UDID))

    paths = out["value"]
    assert sorted(paths) == ["com.example.one", "com.example.two"]
    assert Path(paths["com.example.one"]).read_bytes() == _png(b"-com.example.one")


def test_artwork_device_rung_gives_up_on_a_phone_that_stops_answering(silent_phone) -> None:
    silent_phone()

    out = _bounded(lambda: artwork.icon_from_device("com.example.app", udid=UDID))

    assert out == {"value": None}
