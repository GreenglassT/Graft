"""The GDB remote client against the stand-in debugproxy (spec §5.4, §10):
the handshake's acks, attach, the `p` fallback, pipelining under the cap,
interrupt, drain, detach, the time limits, and a dead or garbled link."""

from __future__ import annotations

import asyncio

import pytest

from graft_ipa.jit import rsp
from tests.jit_fake_debugproxy import (
    PC,
    THREAD,
    Brk,
    FakeDebugproxy,
    Hang,
    stand_in_checked,  # noqa: F401  (autouse)
)

HELD = "tried to attach to process already being debugged"


def run(coro):
    return asyncio.run(coro)


async def _attached(proxy: FakeDebugproxy) -> rsp.Rsp:
    client = rsp.Rsp(proxy)
    await client.handshake()
    await client.attach(0x1092)
    return client


def test_the_handshake_acks_until_no_ack_mode_and_never_after() -> None:
    proxy = FakeDebugproxy()

    async def go():
        client = rsp.Rsp(proxy)
        await client.handshake()
        return client

    client = run(go())
    assert client.noack and proxy.noack
    assert proxy.packets == ["QStartNoAckMode", "QEnableErrorStrings", "QSetDetachOnError:1"]


def test_attach_returns_the_stop_and_marks_it_attached() -> None:
    proxy = FakeDebugproxy()

    async def go():
        client = await _attached(proxy)
        return client

    client = run(go())
    assert client.attached and "vAttach;1092" in proxy.packets


def test_a_refused_attach_carries_debugserver_s_words() -> None:
    proxy = FakeDebugproxy(attach_reply=f"E96;{HELD.encode().hex()}")

    async def go():
        client = rsp.Rsp(proxy)
        await client.handshake()
        await client.attach(0x1092)

    with pytest.raises(rsp.Refused) as raised:
        run(go())
    assert raised.value.said == f"E96: {HELD}"


def test_a_register_missing_from_the_stop_is_asked_for() -> None:
    proxy = FakeDebugproxy([Brk(0xF00D, x16=7, send_x16=False)])

    async def go():
        client = await _attached(proxy)
        stop = await client.resume("c", 5)
        return await client.register(stop, 16), await client.register(stop, 32)

    assert run(go()) == (7, PC)
    assert f"p10;thread:{THREAD};" in proxy.packets
    assert not any(p.startswith("p20") for p in proxy.packets)  # pc came in the stop


@pytest.mark.parametrize("shape", [{"rle": True}, {"split": True}, {"console": True},
                                   {"rle": True, "split": True, "console": True}])
def test_run_lengths_split_reads_and_console_output_are_read_through(shape) -> None:
    proxy = FakeDebugproxy([Brk(0x69, x0=0x20000000, x1=0x4000)], **shape)

    async def go():
        client = await _attached(proxy)
        stop = await client.resume("c", 5)
        return stop, await client.register(stop, 0)

    stop, x0 = run(go())
    assert stop.kind == "T" and stop.thread == THREAD and x0 == 0x20000000


def test_pipelined_writes_stay_under_the_cap() -> None:
    proxy = FakeDebugproxy([Brk(0x69, x0=0x20000000, x1=128 * 0x4000)])

    async def go():
        client = await _attached(proxy)
        await client.resume("c", 5)
        replies = await client.send_many([f"M{0x20000000 + i * 0x4000:x},1:69" for i in range(128)])
        return client, replies

    client, replies = run(go())
    assert replies == ["OK"] * 128 and client.in_flight == 0
    assert proxy.max_unread <= 128


def test_more_than_128_at_once_is_refused_before_anything_is_sent() -> None:
    proxy = FakeDebugproxy()

    async def go():
        client = rsp.Rsp(proxy)
        await client.send_many(["M0,1:69"] * 129)

    with pytest.raises(ValueError):
        run(go())
    assert proxy.packets == []


def test_an_interrupt_stops_a_running_process_and_a_detach_reads_its_ok() -> None:
    proxy = FakeDebugproxy([Hang()])

    async def go():
        client = await _attached(proxy)
        with pytest.raises(TimeoutError):
            await client.resume("c", 0.05)
        assert client.running
        stop = await client.interrupt()
        reply = await client.detach()
        return client, stop, reply

    client, stop, reply = run(go())
    assert proxy.interrupts == 1 and stop is not None and stop.kind == "T"
    assert reply == "OK" and proxy.detached and not client.attached and not client.running


def test_an_interrupt_with_nothing_running_sends_nothing() -> None:
    proxy = FakeDebugproxy()

    async def go():
        client = await _attached(proxy)
        return await client.interrupt()

    assert run(go()) is None and proxy.interrupts == 0


def test_a_batch_cut_short_is_drained() -> None:
    proxy = FakeDebugproxy([Brk(0x69, x0=0x20000000, x1=4 * 0x4000)])

    async def go():
        client = await _attached(proxy)
        await client.resume("c", 5)
        task = asyncio.ensure_future(client.send_many([f"M{0x20000000 + i * 0x4000:x},1:69" for i in range(4)]))
        await asyncio.sleep(0)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert client.in_flight > 0
        await client.drain()
        return client

    assert run(go()).in_flight == 0


def test_a_reply_that_never_comes_ends_at_its_limit(monkeypatch) -> None:
    monkeypatch.setattr(rsp, "HANDSHAKE_SECONDS", 0.05)
    proxy = FakeDebugproxy(silent=["QSetDetachOnError"])

    async def go():
        await rsp.Rsp(proxy).handshake()

    with pytest.raises(TimeoutError):
        run(go())


def test_an_empty_read_is_a_closed_link() -> None:
    proxy = FakeDebugproxy(close_after=1)

    async def go():
        await rsp.Rsp(proxy).handshake()

    with pytest.raises(rsp.LinkClosed):
        run(go())


def test_no_ack_replies_carry_00_and_are_read() -> None:
    """debugserver writes `#00` once no-ack mode is on (release review B1)."""
    proxy = FakeDebugproxy()

    async def go():
        client = await _attached(proxy)
        return client

    assert run(go()).attached and proxy.zero_sums_sent >= 3


def test_00_before_no_ack_mode_is_refused() -> None:
    proxy = FakeDebugproxy(zero_checksums_early=True)

    async def go():
        await rsp.Rsp(proxy).handshake()

    with pytest.raises(rsp.Garbled):
        run(go())


def test_pymobiledevice3_s_closed_stream_is_a_closed_link() -> None:
    proxy = FakeDebugproxy(terminate_after=2)

    async def go():
        await rsp.Rsp(proxy).handshake()

    with pytest.raises(rsp.LinkClosed):
        run(go())


class Hostile:
    """A peer that sends what it likes: `chunks`, then nothing, ever."""

    def __init__(self, chunks: list[bytes]) -> None:
        self.chunks = list(chunks)
        self.sent: list[bytes] = []
        self.read = 0

    async def sendall(self, data: bytes) -> None:
        self.sent.append(data)

    async def recv_any(self, _length: int) -> bytes:
        await asyncio.sleep(0)
        if not self.chunks:
            await asyncio.sleep(3600)
        chunk = self.chunks.pop(0)
        self.read += len(chunk)
        return chunk


def _read_one(peer: Hostile) -> str:
    async def go():
        client = rsp.Rsp(peer)
        client.noack = True  # `#00`, as debugserver writes once no-ack mode is on
        return await asyncio.wait_for(client.reply(None), 5)  # waiting for the app: no limit of its own

    return run(go())


@pytest.mark.parametrize("chunks", [
    [b"$" + b"A" * 65536] * 4,                           # `$` with no `#`, ever
    [b"$" + b"A" * (rsp.MAX_PACKET + 1) + b"#00"],       # a packet over debugserver's most
    [b"$0" + b"*~" * 2000 + b"#00"],                    # a run-length bomb: 3 KB that decodes to 190 KB
])
def test_a_hostile_stream_is_a_broken_link_not_a_buffer(chunks) -> None:
    """Capped at debugserver's own packet size, 0x20000, raw and decoded,
    rather than buffered until memory runs out (release review)."""
    peer = Hostile(chunks)
    with pytest.raises(rsp.Garbled):
        _read_one(peer)
    assert peer.read <= rsp.MAX_PACKET + 65536 + 2  # it stopped reading once it was over


def test_a_packet_at_the_cap_is_still_read() -> None:
    assert _read_one(Hostile([b"$" + b"A" * rsp.MAX_PACKET + b"#00"])) == "A" * rsp.MAX_PACKET
    assert _read_one(Hostile([b"$0" + b"*~" * 100 + b"#00"])) == "0" * (1 + 97 * 100)


def test_the_decoder_refuses_past_its_limit() -> None:
    with pytest.raises(ValueError):
        rsp.decode(b"0" + b"*~" * 20, limit=100)
    assert rsp.decode(b"0*~", limit=98) == b"0" * 98


def test_a_reply_owed_to_a_request_a_stop_cut_short_isn_t_read_as_d_s() -> None:
    """A Stop during a single request (`p`, `P`, `m`, `_M`): its reply comes
    after, and `D`'s answer is the one after that (release review)."""
    proxy = FakeDebugproxy([Brk(0xF00D, x16=7, send_x16=False)], hold=("p",))

    async def go():
        client = await _attached(proxy)
        stop = await client.resume("c", 5)
        task = asyncio.ensure_future(client.register(stop, 16))
        await _until_sent(proxy, "p10")
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        proxy.release()
        return client, await client.detach()

    client, said = run(go())
    assert said == "OK" and not client.attached and proxy.detached and client.in_flight == 0


def test_an_interrupt_that_races_the_app_s_own_stop_leaves_d_its_own_reply() -> None:
    """The app stops as the Stop comes: the interrupt reads the app's stop,
    and debugserver answers the interrupt with that stop again (release review)."""
    proxy = FakeDebugproxy([Brk(0x1234)])

    async def go():
        client = await _attached(proxy)
        task = asyncio.ensure_future(client.resume("c", 5))
        await _until_sent(proxy, "c")
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        assert client.running
        stop = await client.interrupt()
        return client, stop, await client.detach()

    client, stop, said = run(go())
    assert stop is not None and stop.number == 5 and proxy.interrupts == 1
    assert said == "OK" and not client.attached


async def _until_sent(proxy: FakeDebugproxy, packet: str) -> None:
    for _ in range(100):
        if any(p.startswith(packet) for p in proxy.packets):
            return
        await asyncio.sleep(0)
    raise AssertionError(f"{packet} never sent")
