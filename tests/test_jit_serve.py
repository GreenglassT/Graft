"""The request loop against the stand-in debugproxy (spec §5.5, §10):
commands 0, 1 and 2, the legacy requests, signals passed on, the region cap,
an allocation that fails, a page refused, the wait cap and an exit."""

from __future__ import annotations

import asyncio
import time

import pytest

from graft_ipa.jit import protocol, rsp
from tests.jit_fake_debugproxy import (
    PC,
    Brk,
    Exit,
    FakeDebugproxy,
    Fault,
    Hang,
    stand_in_checked,  # noqa: F401  (autouse)
)

U, LEGACY, SCRIPT = protocol.UNIVERSAL, protocol.LEGACY, protocol.LEGACY_SCRIPT
GiB = 1024**3


class Heard:
    def __init__(self) -> None:
        self.requests: list[tuple] = []
        self.regions: list[tuple[int, int]] = []
        self.waits = 0
        self.asks = 0
        self.warnings: list[str] = []
        #: Each warning's `times` fact ("" for none): a repeat's count.
        self.times: list[str] = []

    def request(self, kind, address, size, ok):
        self.requests.append((kind, address, size, ok))

    def region(self, address, size, pages, pages_done, seconds):
        self.regions.append((pages, pages_done))

    def waiting(self):
        self.waits += 1

    def asked(self):
        self.asks += 1

    def warn(self, key, **facts):
        self.warnings.append(key)
        self.times.append(facts.get("times", ""))


def serve(proxy: FakeDebugproxy, **kwargs) -> tuple[protocol.Outcome, Heard, rsp.Rsp]:
    heard = Heard()

    async def go():
        client = rsp.Rsp(proxy)
        await client.handshake()
        await client.attach(0x1092)
        return await protocol.serve(client, heard, **kwargs), client

    outcome, client = asyncio.run(go())
    return outcome, heard, client


def test_a_legacy_request_is_prepared_then_let_go() -> None:
    proxy = FakeDebugproxy([Brk(LEGACY, x0=0x12B400000, x1=0x8000000)])
    outcome, heard, client = serve(proxy)
    assert (outcome.let_go_by, outcome.asked, outcome.regions, outcome.detached) == ("app", True, 1, True)
    assert outcome.prepared_bytes == 0x8000000 and len(proxy.pages) == 8192
    assert proxy.registers[32] == PC + 4 and proxy.detached and not client.attached
    assert heard.requests == [("legacy", 0x12B400000, 0x8000000, True)]
    assert heard.regions[-1] == (8192, 8192) and heard.waits == 1 and heard.asks == 1
    assert proxy.max_unread <= 128


def test_command_1_with_no_region_allocates_one_and_returns_it_in_x0() -> None:
    proxy = FakeDebugproxy([Brk(U, x16=1, x0=0, x1=0x100000), Brk(U, x16=0)])
    outcome, heard, _ = serve(proxy)
    assert proxy.registers[0] == 0x12B400000 and "_M100000,rx" in proxy.packets
    assert len(proxy.pages) == 64 and proxy.pages[0] == 0x12B400000
    assert [r[0] for r in heard.requests] == ["prepare", "detach"]
    assert outcome.let_go_by == "app" and proxy.detached


def test_the_universal_prepare_is_said_to_be_untested_once() -> None:
    script = [Brk(U, x16=1, x0=0x20000000, x1=0x4000)] * 2 + [Brk(U, x16=0)]
    _, heard, _ = serve(FakeDebugproxy(script))
    assert heard.warnings == ["universal-untested"]
    _, heard, _ = serve(FakeDebugproxy(list(script)), universal_tested=True)
    assert heard.warnings == []


def test_command_1_with_the_app_s_own_region_allocates_nothing() -> None:
    proxy = FakeDebugproxy([Brk(U, x16=1, x0=0x20000000, x1=0x8000), Brk(U, x16=0)])
    serve(proxy)
    assert not any(p.startswith("_M") for p in proxy.packets)
    assert proxy.pages == [0x20000000, 0x20004000] and 0 not in proxy.registers


def test_command_1_with_nothing_asked_is_a_no_op() -> None:
    proxy = FakeDebugproxy([Brk(U, x16=1), Brk(U, x16=0)])
    _, heard, _ = serve(proxy)
    assert proxy.pages == [] and heard.requests[0] == ("prepare", 0, 0, True)


def test_scripts_are_warned_about_and_never_run() -> None:
    proxy = FakeDebugproxy([Brk(U, x16=2), Brk(SCRIPT), Brk(U, x16=0)])
    outcome, heard, _ = serve(proxy)
    assert heard.warnings == ["app-script", "app-script"] and heard.times == ["", " 2 times in all"]
    assert not any(p.startswith(("_M", "M")) for p in proxy.packets)
    assert [r[0] for r in heard.requests] == ["script", "script", "detach"]
    assert outcome.let_go_by == "app"


def test_an_unknown_command_is_warned_about_and_the_app_carries_on() -> None:
    _, heard, _ = serve(FakeDebugproxy([Brk(U, x16=9), Brk(U, x16=0)]))
    assert heard.warnings == ["unknown-command"] and heard.times == [""]


@pytest.mark.parametrize("brk, key", [(Brk(U, x16=2), "app-script"), (Brk(SCRIPT), "app-script"),
                                      (Brk(U, x16=9), "unknown-command")])
def test_a_repeated_warning_is_said_once_then_counted_once_at_the_end(brk, key) -> None:
    """Not once per request (release review): at once the first time, for
    the person waiting, and the total when the session ends."""
    _, heard, _ = serve(FakeDebugproxy([brk] * 5 + [Brk(U, x16=0)]))
    assert heard.warnings == [key, key] and heard.times == ["", " 5 times in all"]
    assert len(heard.requests) == 6  # each request is still its own jit-request


def test_the_count_is_said_on_every_way_out_a_stop_included() -> None:
    heard = Heard()
    proxy = FakeDebugproxy([Brk(SCRIPT)] * 3 + [Hang()])

    async def go():
        client = rsp.Rsp(proxy)
        await client.handshake()
        await client.attach(1)
        task = asyncio.ensure_future(protocol.serve(client, heard))
        while len(heard.requests) < 3:
            await asyncio.sleep(0.01)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task

    asyncio.run(go())
    assert heard.warnings == ["app-script", "app-script"] and heard.times == ["", " 3 times in all"]


def test_another_brk_and_a_fault_are_passed_on_with_their_signal_and_thread() -> None:
    """With `C`, continue: `S` is a step, and debugserver's vCont leaves the
    threads it doesn't name stopped, so the app crawled one instruction per
    round trip (release review J1). The stand-in steps on `S`."""
    proxy = FakeDebugproxy([Brk(0x1234), Fault(11), Brk(U, x16=0)])
    outcome, _, _ = serve(proxy, deadline=time.monotonic() + 5)
    assert proxy.passed == ["vCont;C05:1a2b;c", "vCont;C0b:1a2b;c"]
    assert proxy.steps == 0 and outcome.let_go_by == "app"
    assert proxy.registers.get(32) == PC + 4  # only the request's brk was skipped


@pytest.mark.parametrize("thread, packet", [("1a2b", "vCont;C0b:1a2b;c"), (None, "C0b")])
def test_a_signal_is_passed_on_with_continue_never_step(thread, packet) -> None:
    """LLDB's own packet: the stopped thread continues with its signal, and
    the rest continue (`;c`)."""
    assert protocol.pass_on(rsp.StopReply("T", 11, thread)) == packet


def test_many_requests_before_the_detach() -> None:
    script = [Brk(U, x16=1, x0=0x20000000, x1=0x4000)] * 3 + [Brk(U, x16=0)]
    outcome, _, _ = serve(FakeDebugproxy(script))
    assert (outcome.regions, outcome.requests) == (3, 4)


@pytest.mark.parametrize("end, raw", [(Exit(0), "W00"), (Exit(killed_by=9), "X09")])
def test_an_app_that_ends_while_graft_waits(end, raw) -> None:
    outcome, _, client = serve(FakeDebugproxy([end]))
    assert (outcome.let_go_by, outcome.asked, outcome.exit_reply) == ("exit", False, raw)
    assert not client.attached


def test_x16_missing_from_the_stop_is_asked_for() -> None:
    proxy = FakeDebugproxy([Brk(U, x16=0, send_x16=False)])
    serve(proxy)
    assert "p10;thread:1a2b;" in proxy.packets


def test_a_region_over_the_cap_is_answered_with_null() -> None:
    proxy = FakeDebugproxy([Brk(U, x16=1, x0=0, x1=4 * GiB + 1), Brk(U, x16=0)])
    _, heard, _ = serve(proxy)
    assert heard.warnings == ["universal-untested", "region-too-large"]
    assert proxy.registers[0] == 0 and not any(p.startswith("_M") for p in proxy.packets)
    assert heard.requests[0] == ("prepare", 0, 4 * GiB + 1, False)


def test_an_allocation_that_fails_leaves_x0_null_and_carries_on() -> None:
    proxy = FakeDebugproxy([Brk(U, x16=1, x0=0, x1=0x4000), Brk(U, x16=0)], alloc_reply="E04")
    outcome, heard, _ = serve(proxy, universal_tested=True)
    assert heard.warnings == ["alloc-failed"] and 0 not in proxy.registers
    assert heard.requests[0] == ("prepare", 0, 0x4000, False) and outcome.let_go_by == "app"


def test_an_allocation_that_would_wrap_is_answered_with_null() -> None:
    proxy = FakeDebugproxy([Brk(U, x16=1, x0=0, x1=0x8000), Brk(U, x16=0)], alloc_reply="ffffffffffffc000")
    _, heard, _ = serve(proxy, universal_tested=True)
    assert heard.warnings == ["region-too-large"] and proxy.pages == [] and 0 not in proxy.registers


def test_a_refused_page_stops_the_request_after_draining_its_batch() -> None:
    proxy = FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=200 * 0x4000)], refuse_page=3)
    heard = Heard()

    async def go():
        client = rsp.Rsp(proxy)
        await client.handshake()
        await client.attach(1)
        with pytest.raises(protocol.PageRefused):
            await protocol.serve(client, heard)
        return client

    client = asyncio.run(go())
    assert len(proxy.pages) == 128 and client.in_flight == 0 and client.attached


def test_the_wait_cap_leaves_the_process_running_for_the_interrupt() -> None:
    proxy = FakeDebugproxy([Hang()])

    async def go():
        client = rsp.Rsp(proxy)
        await client.handshake()
        await client.attach(1)
        with pytest.raises(protocol.WaitCapReached):
            await protocol.serve(client, Heard(), deadline=time.monotonic() + 0.05)
        return client

    client = asyncio.run(go())
    assert client.running and client.attached


def test_a_refused_detach_is_said() -> None:
    with pytest.raises(protocol.DetachRefused) as raised:
        serve(FakeDebugproxy([Brk(U, x16=0)], detach_reply="E09"))
    assert raised.value.said == "E09"


def test_it_all_works_through_run_lengths_split_reads_and_console_output() -> None:
    proxy = FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=0x4000)], rle=True, split=True, console=True)
    outcome, _, _ = serve(proxy)
    assert outcome.let_go_by == "app" and proxy.pages == [0x20000000]
