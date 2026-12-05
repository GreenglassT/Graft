"""Every wait on the device has a limit, tested with a peer that never
answers (release review): the whole disk image step, `--jit-check`'s
reads, vAttach, a page batch, the launch, and a Stop whose interrupt or `D`
is never answered, which still leaves the closes their time. Each limit is
a module constant the test shortens; none waits it out (`bounded` fails a
test whose limit is missing rather than hang it). The disk image's own
steps and the download are tests/test_jit_ddi_mount.py's."""

from __future__ import annotations

import asyncio
import time

import pytest

from graft_ipa import device_session
from graft_ipa.jit import diagnose, readiness, rsp, session
from graft_ipa.jit.protocol import LEGACY
from tests.jit_fake_debugproxy import (
    Brk,
    FakeDebugproxy,
    Hang,
    stand_in_checked,  # noqa: F401  (autouse)
)
from tests.jit_fakes import UDID, FakeDevice, Said, bounded, never_gone
from tests.jit_lockdown_standins import FakeLockdown, mounter, never
from tests.usbmux_standins import usbmux_fixture  # noqa: F401  (the `usbmux` fixture)

SHORT = 0.05


def plan(**changes) -> session.Plan:
    base = dict(udid=UDID, device="Example iPhone", app="Example", bundle_id="com.example.app",
                livecontainer=False, mode="wait", txm=True)
    return session.Plan(**{**base, **changes})


# --- the disk image ---

def test_the_whole_disk_image_step_has_a_limit(monkeypatch) -> None:
    monkeypatch.setattr(session, "DISK_IMAGE_SECONDS", SHORT)
    device = FakeDevice(mounted=False, mount_hangs=True)
    with pytest.raises(diagnose.JitError) as raised:
        bounded(lambda: asyncio.run(session.open_with_jit(plan(), device, Said(), gone=never_gone)))
    assert raised.value.failure == "ddi-mount-failed" and device.closed and device.launched == []


# --- --jit-check's reads ---

def test_check_s_livecontainer_listing_has_a_limit(usbmux, monkeypatch) -> None:
    from pymobiledevice3 import lockdown

    usbmux.plug(UDID)
    monkeypatch.setattr(readiness, "READ_SECONDS", SHORT)
    session_ = FakeLockdown(services={"installation_proxy": never})

    async def create_using_usbmux(**_kw):
        return session_

    monkeypatch.setattr(lockdown, "create_using_usbmux", create_using_usbmux)
    facts = bounded(lambda: readiness.read_device(UDID, [], livecontainers=True, pair=False))
    assert (facts.connection, facts.reachable, facts.unread) == ("usb", False, "slow")


def test_check_s_image_signature_has_a_limit(usbmux, monkeypatch) -> None:
    """Mounted, then the device stops answering the image mounter."""
    from pymobiledevice3 import lockdown

    usbmux.plug(UDID)
    monkeypatch.setattr(readiness, "READ_SECONDS", SHORT)
    looked = [0]

    def images(request: dict) -> dict | None:
        if request.get("Command") == "LookupImage":
            looked[0] += 1
            if looked[0] > 1:
                return None  # never answered
        return mounter(lookup={"ImageSignature": [b"sig"]})(request)

    session_ = FakeLockdown(services={"mobile_image_mounter": images})

    async def create_using_usbmux(**_kw):
        return session_

    monkeypatch.setattr(lockdown, "create_using_usbmux", create_using_usbmux)
    facts = bounded(lambda: readiness.read_device(UDID, [], livecontainers=False, pair=False))
    assert facts.reachable and facts.ddi_mounted is True and facts.ddi_signature is None


# --- the session ---

def test_a_vattach_that_never_answers_ends_at_its_limit_and_the_app_is_killed(monkeypatch) -> None:
    monkeypatch.setattr(rsp, "ATTACH_SECONDS", SHORT)
    device = FakeDevice(FakeDebugproxy(silent=("vAttach",)))
    with pytest.raises(diagnose.JitError) as raised:
        bounded(lambda: asyncio.run(session.open_with_jit(plan(), device, Said(), gone=never_gone)))
    assert raised.value.failure == "tunnel-failed" and device.killed == [4242]


def test_a_launch_that_never_answers_ends_at_its_limit(monkeypatch) -> None:
    monkeypatch.setattr(session, "DVT_SECONDS", SHORT)
    monkeypatch.setattr(device_session, "TEARDOWN_SECONDS", 0.2)
    device = FakeDevice(launch_delay=3600)
    with pytest.raises(diagnose.JitError) as raised:
        bounded(lambda: asyncio.run(session.open_with_jit(plan(), device, Said(), gone=never_gone)))
    assert raised.value.failure == "launch-refused" and "no answer" in raised.value.message
    assert device.closed


def test_a_page_batch_that_stalls_ends_at_its_limit_as_loop_failed(monkeypatch) -> None:
    monkeypatch.setattr(rsp, "BATCH_SECONDS", SHORT)
    monkeypatch.setattr(device_session, "TEARDOWN_SECONDS", 0.3)
    proxy = FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=4 * 0x4000)], stall_pages_after=0)
    device = FakeDevice(proxy)
    with pytest.raises(diagnose.JitError) as raised:
        bounded(lambda: asyncio.run(session.open_with_jit(plan(), device, Said(), gone=never_gone)))
    assert raised.value.failure == "loop-failed" and "didn't answer in time" in raised.value.message
    assert "D" in proxy.packets and device.closed and proxy.closed


@pytest.mark.parametrize("silent", ["interrupt", "D"])
def test_one_stop_whose_interrupt_or_d_never_answers_ends_inside_the_teardown(monkeypatch, silent) -> None:
    budget = 0.4
    monkeypatch.setattr(device_session, "TEARDOWN_SECONDS", budget)
    monkeypatch.setattr(rsp, "INTERRUPT_SECONDS", SHORT)  # its 3 s, inside the share
    proxy = FakeDebugproxy([Hang()], silent_interrupt=silent == "interrupt",
                           silent=("D",) if silent == "D" else ())
    device = FakeDevice(proxy)

    async def go():
        task = asyncio.ensure_future(session.open_with_jit(plan(), device, Said(), gone=never_gone))
        while "c" not in proxy.packets:
            await asyncio.sleep(0.01)
        started = time.monotonic()
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        return time.monotonic() - started

    elapsed = bounded(lambda: asyncio.run(go()))
    assert elapsed < budget + 0.3 and proxy.interrupts == 1
    assert "D" in proxy.packets  # an interrupt never answered still gets its D
    assert proxy.detached is (silent == "interrupt") and device.closed and proxy.closed
