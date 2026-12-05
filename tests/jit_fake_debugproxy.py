"""debugserver behind debugproxy, as the JIT engine's tests need it.

An object with pymobiledevice3's service-connection `sendall` and
`recv_any`, driven by a script of process events (`Brk`, `Fault`, `Exit`,
`Hang`). No device and no socket. It answers the packets the engine sends,
writes `#00` once no-ack mode is on (as debugserver does), and checks the
client harder than debugserver would: a bad checksum, an ack in no-ack
mode, more than 128 replies outstanding, a page write that isn't exactly
`M<hex>,1:69`, an unaligned page, a write outside the region the app
asked for (or Graft allocated), or a signal passed on with anything but
`C`. `S` and `s` step, as debugserver's do: one instruction, then a trap
(release review J1).

A failed check raises where it happens, and is also kept in `problems`:
the session's teardown swallows what it raises, so `stand_in_checked`
(autouse in every module that imports it) fails the test afterwards.
"""

from __future__ import annotations

import asyncio
import re
from dataclasses import dataclass

import pytest

PAGE = 16 * 1024
PC = 0x100004000
THREAD = "1a2b"
NOP = 0xD503201F
#: More single steps than this in one test is the crawl `S` causes (J1).
MAX_STEPS = 64


def _checksum(body: bytes) -> bytes:
    return f"{sum(body) % 256:02x}".encode()


def _le(value: int) -> str:
    return (value & (2**64 - 1)).to_bytes(8, "little").hex()


def _ceil(value: int) -> int:
    return value + (-value % PAGE)


#: Every stand-in made in this test, for `stand_in_checked`.
CREATED: list = []


@pytest.fixture(autouse=True)
def stand_in_checked():
    """Fail the test on any check a stand-in failed, even one a teardown swallowed."""
    CREATED.clear()
    yield
    problems = [p for proxy in CREATED for p in proxy.problems]
    CREATED.clear()
    assert not problems, problems


@dataclass
class Brk:
    """The app stops on `brk #imm`, with these registers."""

    imm: int
    x0: int = 0
    x1: int = 0
    x16: int = 0
    signal: int = 5
    #: False: x16 is left out of the stop reply (the client must ask with `p`).
    send_x16: bool = True


@dataclass
class Fault:
    """A stop that isn't a brk (SIGSEGV by default)."""

    signal: int = 11


@dataclass
class Exit:
    status: int = 0
    killed_by: int | None = None


@dataclass
class Hang:
    """The process runs and doesn't stop until it's interrupted (0x03)."""


class FakeDebugproxy:
    def __init__(
        self, script=(), *, attach_reply: str | None = None, alloc_reply: str = "12b400000",
        refuse_page: int | None = None, detach_reply: str = "OK", rle: bool = False,
        split: bool = False, console: bool = False, silent=(), close_after: int | None = None,
        zero_checksums_early: bool = False, stall_pages_after: int | None = None,
        terminate_after: int | None = None, hold=(), silent_interrupt: bool = False,
    ) -> None:
        self.script = list(script)
        self.attach_reply = attach_reply
        self.alloc_reply = alloc_reply
        self.refuse_page = refuse_page
        self.detach_reply = detach_reply
        self.rle, self.split, self.console = rle, split, console
        #: `#00` even before no-ack mode: what the client must refuse.
        self.zero_checksums_early = zero_checksums_early
        #: pymobiledevice3's ConnectionTerminatedError from `recv_any` once
        #: this many requests have arrived.
        self.terminate_after = terminate_after
        self.problems: list[str] = []
        self.zero_sums_sent = 0
        CREATED.append(self)
        #: Request prefixes it never answers: a time limit's test.
        self.silent = tuple(silent)
        #: Hang up (an empty read) after this many requests.
        self.close_after = close_after
        #: Hold the replies to page writes from this one on, until `release`:
        #: a Stop in the middle of a batch.
        self.stall_pages_after = stall_pages_after
        self._held: list[str] = []
        #: Request prefixes whose replies are held until `release`: a reply
        #: that comes after a Stop cut its request short.
        self.hold = tuple(hold)
        #: 0x03 is never answered.
        self.silent_interrupt = silent_interrupt
        #: The last stop reply sent: what debugserver sends again when it's
        #: interrupted with the process already stopped.
        self._last_stop: str | None = None
        self.noack = False
        #: Set by QStartNoAckMode: no-ack mode starts once the client has
        #: acked that reply (or sent its next packet without one).
        self._noack_pending = False
        self.packets: list[str] = []
        self.pages: list[int] = []
        self.registers: dict[int, int] = {}
        #: Each signal passed on (`C`), as sent.
        self.passed: list[str] = []
        self.steps = 0
        self.interrupts = 0
        self.detached = False
        self.closed = False
        self.max_unread = 0
        self._unread = 0
        self._replies: asyncio.Queue[bytes] = asyncio.Queue()
        self._stop: object | None = None
        self._allowed: list[range] = []
        self._page_writes = 0
        self.pc = PC

    # --- pymobiledevice3's service-connection surface ---

    async def sendall(self, data: bytes) -> None:
        i = 0
        while i < len(data):
            c = data[i:i + 1]
            if c == b"+":
                if self._noack_pending:
                    self._noack_pending, self.noack = False, True
                else:
                    self._check(not self.noack, "an ack in no-ack mode")
                i += 1
            elif c == b"\x03":
                self.interrupts += 1
                i += 1
                self._interrupt()
            elif c == b"$":
                end = data.index(b"#", i)
                body, given = data[i + 1:end], data[end + 1:end + 3]
                self._check(given == _checksum(body), f"bad checksum on {body!r}")
                i = end + 3
                self._handle(body.decode())
            else:
                self._check(False, f"junk from the client: {data[i:i + 8]!r}")

    def _check(self, ok: object, problem: str) -> None:
        if not ok:
            self.problems.append(problem)
            raise AssertionError(problem)

    async def recv_any(self, length: int = 4096) -> bytes:
        await asyncio.sleep(0)  # a real read yields; a cancel can land here
        if self.terminate_after is not None and len(self.packets) >= self.terminate_after:
            from pymobiledevice3.exceptions import ConnectionTerminatedError

            raise ConnectionTerminatedError()
        chunk = await self._replies.get()
        self._unread -= chunk.count(b"#")
        return chunk

    async def close(self) -> None:
        self.closed = True
        self._replies.put_nowait(b"")

    # --- answering ---

    def _handle(self, body: str) -> None:
        if self._noack_pending:
            self._noack_pending, self.noack = False, True
        self.packets.append(body)
        if self.close_after is not None and len(self.packets) > self.close_after:
            self._replies.put_nowait(b"")
            return
        if not self.noack:
            self._replies.put_nowait(b"+")
        if any(body.startswith(p) for p in self.silent):
            return
        reply = self._answer(body)
        if reply is not None and any(body.startswith(p) for p in self.hold):
            self._held.append(reply)
        elif reply is not None:
            self._send(reply)
        if body == "QStartNoAckMode":
            self._noack_pending = True

    def _send(self, reply: str) -> None:
        """A reply, in order: behind any held back, as debugserver answers
        one packet after another."""
        if self._held:
            self._held.append(reply)
        else:
            self._emit(reply)

    def _emit(self, reply: str) -> None:
        text = reply.replace("0" * 16, "0*,") if self.rle else reply
        body = text.encode()
        zero = self.noack or self.zero_checksums_early
        self.zero_sums_sent += zero
        packet = b"$" + body + b"#" + (b"00" if zero else _checksum(body))
        self._unread += 1
        self.max_unread = max(self.max_unread, self._unread)
        self._check(self._unread <= 128, "more than 128 replies outstanding")
        if self.split:
            half = len(packet) // 2
            self._replies.put_nowait(packet[:half])
            self._replies.put_nowait(packet[half:])
        else:
            self._replies.put_nowait(packet)

    def _answer(self, body: str) -> str | None:
        if body in ("QStartNoAckMode", "QEnableErrorStrings", "QSetDetachOnError:1"):
            return "OK"
        if body.startswith("vAttach;"):
            if self.attach_reply is not None:
                return self.attach_reply
            return f"T11thread:{THREAD};00:{_le(0)};01:{_le(0)};20:{_le(self.pc)};"
        if body in ("c", "s") or body.startswith(("vCont;", "C", "S")):
            return self._resume(body)
        if body.startswith("p"):
            return _le(self._register(int(body[1:].split(";")[0], 16)))
        if body.startswith("P"):
            number, value = body[1:].split(";")[0].split("=")
            self.registers[int(number, 16)] = int.from_bytes(bytes.fromhex(value), "little")
            if int(number, 16) == 32:
                self.pc = self.registers[32]
            return "OK"
        if body.startswith("m"):
            return self._word(int(body[1:].split(",")[0], 16))
        if body.startswith("_M"):
            if self.alloc_reply.startswith("E"):
                return self.alloc_reply
            start, size = int(self.alloc_reply, 16), int(body[2:].split(",")[0], 16)
            self._allowed.append(range(start, _ceil(start + size)))
            return self.alloc_reply
        if body.startswith("M"):
            self._check(re.fullmatch(r"M[0-9a-f]+,1:69", body), f"page write {body!r} isn't M<hex>,1:69")
            address = int(body[1:].split(",")[0], 16)
            self._check(address % PAGE == 0, f"page {address:#x} isn't aligned")
            self._check(any(address in r for r in self._allowed), f"a write at {address:#x} outside the region")
            index, self._page_writes = self._page_writes, self._page_writes + 1
            self.pages.append(address)
            said = "E08" if index == self.refuse_page else "OK"
            if self.stall_pages_after is not None and index >= self.stall_pages_after:
                self._held.append(said)
                return None
            return said
        if body == "D":
            self.detached = self.detach_reply == "OK"
            return self.detach_reply
        return ""

    def _resume(self, body: str) -> str | None:
        """Continue (`c`, `C<sig>`), or step (`s`, `S<sig>`) as debugserver
        does: one instruction, then a trap, with the threads a `vCont`
        doesn't name left stopped. A step is never what the engine means."""
        actions = body[len("vCont;"):].split(";") if body.startswith("vCont;") else [body]
        if any(a[:1] in ("s", "S") for a in actions):
            self.steps += 1
            self._check(self.steps <= MAX_STEPS,
                        f"{self.steps} single steps: a signal passed on with S, which steps")
            self._stop = Fault(5)
            self._last_stop = f"T05thread:{THREAD};20:{_le(self.pc)};"
            return self._last_stop
        if body != "c":
            self._check(re.fullmatch(r"vCont;C[0-9a-f]{2}:[0-9a-f]+;c|C[0-9a-f]{2}", body),
                        f"a signal passed on as {body!r}, not vCont;C<sig>:<thread>;c or C<sig>")
            self.passed.append(body)
        return self._advance()

    def _advance(self) -> str | None:
        self._last_stop = self._stop_reply()
        return self._last_stop

    def _stop_reply(self) -> str | None:
        event = self.script.pop(0) if self.script else Hang()
        self._stop = event
        if isinstance(event, Hang):
            return None
        if isinstance(event, Exit):
            return f"X{event.killed_by:02x}" if event.killed_by is not None else f"W{event.status:02x}"
        if self.console:
            self._send("O" + b"hello\n".hex())
        if isinstance(event, Brk):
            if event.x0:
                self._allowed.append(range(event.x0 - event.x0 % PAGE, _ceil(event.x0 + event.x1)))
            regs = f"00:{_le(event.x0)};01:{_le(event.x1)};"
            if event.send_x16:
                regs += f"10:{_le(event.x16)};"
            return f"T{event.signal:02x}thread:{THREAD};{regs}20:{_le(self.pc)};"
        return f"T{event.signal:02x}thread:{THREAD};20:{_le(self.pc)};"

    def release(self) -> None:
        """Send the replies held back (`stall_pages_after`, `hold`)."""
        held, self._held = self._held, []
        for said in held:
            self._emit(said)

    def _interrupt(self) -> None:
        if self.silent_interrupt:
            return
        if isinstance(self._stop, Hang):
            self._stop = None
            self._last_stop = f"T11thread:{THREAD};20:{_le(self.pc)};"
            self._send(self._last_stop)
        elif self._last_stop is not None:
            # Already stopped: debugserver's interrupt fails, and it sends
            # its last stop reply again (RNBRemote's HandlePacket_stop_process).
            self._send(self._last_stop)

    def _register(self, number: int) -> int:
        stop = self._stop
        if number == 32:
            return self.pc
        if isinstance(stop, Brk):
            return {0: stop.x0, 1: stop.x1, 16: stop.x16}.get(number, 0)
        return 0

    def _word(self, address: int) -> str:
        if address != self.pc:
            return "E01"
        word = (0xD4200000 | (self._stop.imm << 5)) if isinstance(self._stop, Brk) else NOP
        return word.to_bytes(4, "little").hex()
