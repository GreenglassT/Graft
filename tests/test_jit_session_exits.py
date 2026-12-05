"""Every way out of a session lets go of the app where it still can (phone
test T3, spec §5.6): a Stop while waiting, a Stop in a page batch, a second
Stop, a dropped link (no polite detach: nothing reaches the device), a link
debugproxy closes, the wait cap, a broken stdout, and an exception from
anywhere. Each closes the debugger and the tunnel, inside the 5 s budget."""

from __future__ import annotations

import asyncio
import os
import signal
import threading
import time

import pytest

from graft_ipa import device_session, lc_manage
from graft_ipa.errors import Stopped
from graft_ipa.jit import diagnose, session
from graft_ipa.jit.protocol import LEGACY
from tests.jit_fake_debugproxy import (
    Brk,
    FakeDebugproxy,
    Hang,
    stand_in_checked,  # noqa: F401  (autouse)
)
from tests.jit_fakes import UDID, FakeDevice, Said, never_gone


def plan(**changes) -> session.Plan:
    base = dict(udid=UDID, device="Example iPhone", app="Example", bundle_id="com.example.app",
                livecontainer=False, mode="wait", txm=True)
    return session.Plan(**{**base, **changes})


async def _until(condition, seconds: float = 5.0) -> None:
    deadline = time.monotonic() + seconds
    while not condition():
        assert time.monotonic() < deadline, "the session never got there"
        await asyncio.sleep(0.01)


def test_a_stop_while_waiting_interrupts_detaches_and_says_so() -> None:
    proxy = FakeDebugproxy([Hang()])
    device, said, record = FakeDevice(proxy), Said(), session.Result()

    async def go():
        task = asyncio.ensure_future(session.open_with_jit(plan(), device, said, record=record,
                                                           gone=never_gone))
        await _until(lambda: said.has("waiting",) and "c" in proxy.packets)
        started = time.monotonic()
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        return time.monotonic() - started

    elapsed = asyncio.run(go())
    assert said.events[-1] == ("stopping", True)
    assert proxy.interrupts == 1 and proxy.detached and proxy.packets[-1] == "D"
    assert record.let_go_by == "stop" and not record.ok
    assert device.closed and proxy.closed and elapsed < device_session.TEARDOWN_SECONDS


def test_a_stop_in_a_page_batch_drains_it_before_the_detach() -> None:
    proxy = FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=256 * 0x4000)], stall_pages_after=10)
    device, said = FakeDevice(proxy), Said()

    async def go():
        task = asyncio.ensure_future(session.open_with_jit(plan(), device, said, gone=never_gone))
        await _until(lambda: len(proxy.pages) >= 128)
        task.cancel()
        proxy.release()
        with pytest.raises(asyncio.CancelledError):
            await task

    asyncio.run(go())
    assert ("stopping", False) in said.events  # the app had asked
    assert proxy.interrupts == 0 and proxy.packets[-1] == "D" and proxy.detached
    assert len(proxy.pages) == 128 and device.closed


def test_a_second_stop_ends_the_clean_up_at_once() -> None:
    """Driven by real SIGTERMs through `device_session.run`, as the app's
    Stop sends them: the first starts the polite let-go, the second (while
    the detach waits) ends it and skips every later wait."""
    proxy = FakeDebugproxy([Hang()], silent=("D",))
    device = FakeDevice(proxy)
    sent: dict[str, float] = {}

    def stops() -> None:
        deadline = time.monotonic() + 5
        while "c" not in proxy.packets and time.monotonic() < deadline:
            time.sleep(0.01)
        os.kill(os.getpid(), signal.SIGTERM)
        while "D" not in proxy.packets and time.monotonic() < deadline:
            time.sleep(0.01)
        sent["second"] = time.monotonic()
        os.kill(os.getpid(), signal.SIGTERM)

    signaller = threading.Thread(target=stops, daemon=True)
    with lc_manage.exit_on_termination():
        signaller.start()
        with pytest.raises(Stopped):
            device_session.run(session.open_with_jit(plan(), device, Said(), gone=never_gone))
        ended = time.monotonic()
        # Joined while SIGTERM is still `Stopped`: a SIGTERM the run never
        # took then fails this test, rather than ending pytest.
        signaller.join(5)
    assert ended - sent["second"] < 1.0
    assert not proxy.detached


def test_a_dropped_link_says_so_and_sends_nothing_more() -> None:
    proxy = FakeDebugproxy([Hang()])
    device, record = FakeDevice(proxy), session.Result()

    async def go():
        cable = asyncio.Event()

        async def gone(udid: str) -> None:
            assert udid == UDID
            await cable.wait()

        task = asyncio.ensure_future(session.open_with_jit(plan(), device, Said(), record=record,
                                                           gone=gone))
        await _until(lambda: "c" in proxy.packets)
        sent = len(proxy.packets)
        cable.set()
        with pytest.raises(diagnose.JitError) as raised:
            # Bounded: a session that never hears the watcher waits out a
            # stand-in that never ends, and fails here instead.
            await asyncio.wait_for(task, 5)
        return raised.value, sent

    error, sent = asyncio.run(go())
    assert error.failure == "link-dropped"
    assert error.message == "The connection to Example iPhone dropped while Graft was opening Example with JIT"
    assert len(proxy.packets) == sent and proxy.interrupts == 0
    assert record.let_go_by == "link" and device.closed


def test_debugproxy_closing_under_an_attached_session_is_a_dropped_link() -> None:
    proxy = FakeDebugproxy([Hang()])
    device = FakeDevice(proxy)

    async def go():
        task = asyncio.ensure_future(session.open_with_jit(plan(), device, Said(), gone=never_gone))
        await _until(lambda: "c" in proxy.packets)
        await proxy.close()
        with pytest.raises(diagnose.JitError) as raised:
            await task
        return raised.value

    assert asyncio.run(go()).failure == "link-dropped"
    assert device.closed


def test_pymobiledevice3_s_terminated_connection_is_a_dropped_link() -> None:
    proxy = FakeDebugproxy([Hang()], terminate_after=5)  # handshake (3), vAttach, c
    device = FakeDevice(proxy)
    with pytest.raises(diagnose.JitError) as raised:
        asyncio.run(session.open_with_jit(plan(), device, Said(), gone=never_gone))
    assert raised.value.failure == "link-dropped" and device.closed


def test_the_wait_cap_interrupts_and_detaches() -> None:
    proxy = FakeDebugproxy([Hang()])
    record = session.Result()
    with pytest.raises(diagnose.JitError) as raised:
        asyncio.run(session.open_with_jit(plan(wait_seconds=0.05), FakeDevice(proxy), Said(),
                                          record=record, gone=never_gone))
    assert raised.value.failure == "wait-cap"
    assert raised.value.message == "Example didn't ask for JIT within less than a second"
    assert proxy.interrupts == 1 and proxy.detached and record.let_go_by == "graft"


def test_the_wait_cap_after_an_answered_request_says_it_was_answered() -> None:
    """Not "didn't ask" for an app that asked and got its memory (release review)."""
    proxy = FakeDebugproxy([Brk(0xF00D, x16=1, x0=0x20000000, x1=0x4000), Hang()])
    record = session.Result()
    with pytest.raises(diagnose.JitError) as raised:
        asyncio.run(session.open_with_jit(plan(wait_seconds=0.2), FakeDevice(proxy), Said(),
                                          record=record, gone=never_gone))
    assert raised.value.failure == "wait-cap-answered"
    assert raised.value.message == "Graft answered Example's request for JIT, then stopped waiting " \
                                   "after less than a second"
    assert "asks for JIT again" in raised.value.hint
    assert record.asked and record.regions == 1 and proxy.detached and record.let_go_by == "graft"


@pytest.mark.parametrize("seconds, said", [
    (0.4, "less than a second"), (1, "1 second"), (30, "30 seconds"), (90, "90 seconds"),
    (60, "1 minute"), (300, "5 minutes"), (3600, "1 hour"), (7200, "2 hours"), (5400, "90 minutes"),
])
def test_a_wait_reads_as_people_say_it(seconds, said) -> None:
    """Never "0.5 minutes" (release review)."""
    assert session.duration(seconds) == said


class BrokenSaid(Said):
    def waiting(self):
        raise BrokenPipeError(32, "Broken pipe")


def test_a_broken_stdout_still_lets_go() -> None:
    proxy = FakeDebugproxy([Hang()])
    device = FakeDevice(proxy)
    with pytest.raises(BrokenPipeError):
        asyncio.run(session.open_with_jit(plan(), device, BrokenSaid(), gone=never_gone))
    assert proxy.detached and device.closed


class FailingSaid(Said):
    def request(self, kind, address, size, ok):
        raise RuntimeError("a bug in the output")


def test_an_exception_from_anywhere_still_lets_go() -> None:
    proxy = FakeDebugproxy([Brk(0xF00D, x16=1, x0=0x20000000, x1=0x4000), Hang()])
    device = FakeDevice(proxy)
    with pytest.raises(RuntimeError):
        asyncio.run(session.open_with_jit(plan(), device, FailingSaid(), gone=never_gone))
    assert proxy.detached and device.closed


def test_a_refused_page_is_said_and_lets_go() -> None:
    proxy = FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=4 * 0x4000)], refuse_page=1)
    with pytest.raises(diagnose.JitError) as raised:
        asyncio.run(session.open_with_jit(plan(), FakeDevice(proxy), Said(), gone=never_gone))
    assert raised.value.failure == "protocol-page-failed" and proxy.detached


def test_a_failure_before_anything_is_attached_closes_the_tunnel() -> None:
    device = FakeDevice(launch_error=RuntimeError("no"))
    with pytest.raises(diagnose.JitError):
        asyncio.run(session.open_with_jit(plan(), device, Said(), gone=never_gone))
    assert device.closed and "debugger" not in device.calls
