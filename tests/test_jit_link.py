"""A pulled cable, seen through usbmuxd (phone test T3: the userspace TCP
never noticed one). usbmuxd is a stand-in (`tests/usbmux_standins.py`)."""

from __future__ import annotations

import asyncio

import pytest

from graft_ipa.jit import link
from tests.usbmux_standins import usbmux_fixture  # noqa: F401  (the `usbmux` fixture)

UDID = "0000XXXX-XXXXXXXXXXXXJIT1"


async def _no_wait(_seconds: float) -> None:
    return None


def test_a_device_on_usb_is_never_gone(usbmux) -> None:
    usbmux.plug(UDID)

    async def go():
        await asyncio.wait_for(link.gone_from_usb(UDID, poll=0.01), 0.2)

    with pytest.raises(TimeoutError):
        asyncio.run(go())
    assert usbmux.listings > 3


def test_a_pulled_cable_is_seen_after_three_polls_in_a_row(usbmux) -> None:
    waited: list[float] = []

    async def sleep(seconds: float) -> None:
        waited.append(seconds)

    asyncio.run(link.gone_from_usb(UDID, sleep=sleep))
    assert usbmux.listings == 3 and waited == [link.POLL_SECONDS] * 2


def test_wifi_alone_counts_as_gone(usbmux) -> None:
    usbmux.plug(UDID, "Network")
    asyncio.run(link.gone_from_usb(UDID, sleep=_no_wait))
    assert usbmux.listings == 3


def test_usbmuxd_not_answering_counts_as_a_miss(usbmux) -> None:
    usbmux.down = True
    asyncio.run(link.gone_from_usb(UDID, sleep=_no_wait))
    assert usbmux.listings == 3


def test_one_missed_poll_is_not_a_drop(usbmux) -> None:
    device = usbmux.plug(UDID)
    next_listings = iter([[], [device], [], [], []])

    async def sleep(_seconds: float) -> None:
        usbmux.devices[:] = next(next_listings)

    asyncio.run(link.gone_from_usb(UDID, sleep=sleep))
    assert usbmux.listings == 6


def test_a_usbmuxd_that_never_answers_counts_as_a_miss(usbmux, monkeypatch) -> None:
    """pymobiledevice3's plist `get_device_list` ignores its timeout: each
    poll has its own limit (release review)."""
    from pymobiledevice3 import usbmux as real

    async def hangs(*_a, **_k):
        await asyncio.sleep(3600)

    monkeypatch.setattr(real, "list_devices", hangs)
    monkeypatch.setattr(link, "LIST_SECONDS", 0.01)
    asyncio.run(asyncio.wait_for(link.gone_from_usb(UDID, sleep=_no_wait), 2))


def test_another_device_doesn_t_stand_in_for_this_one(usbmux) -> None:
    usbmux.plug("0000XXXX-XXXXXXXXXXXOTHER")
    asyncio.run(link.gone_from_usb(UDID, sleep=_no_wait))
    assert usbmux.listings == 3
