"""A GDB remote serial protocol client, for debugserver behind debugproxy
(spec §5.4).

It talks to anything with `async sendall(bytes)` and `async recv_any(int)
-> bytes`: pymobiledevice3's service connection, or a test's stand-in
(`tests/jit_fake_debugproxy.py`). No pymobiledevice3 import.

Framing is `$body#xx`, `xx` the byte sum of the body as sent. Once
`QStartNoAckMode` is on, debugserver writes `#00` instead (RNBRemote's
SendPacket), and LLDB checks the sum only while acks are on: so does this
client (release review B1). Incoming bodies are decoded for escapes (`}`
then the byte XOR 0x20) and run lengths (`X*n`: X repeated n - 29 more
times) before anything reads them. With `QEnableErrorStrings`, a failure is
`E<code>;<hex text>`.

A packet is at most `MAX_PACKET` bytes, as sent and as decoded:
debugserver's own most. A bigger one, a `$` with no `#` by then, or run
lengths that decode past it, is a broken link (`Garbled`), never a buffer
that grows while Graft waits for the app (release review).

Nothing it reads from the app is logged by it, or by anything above it:
not registers, not memory (spec §5.5).
"""

from __future__ import annotations

import asyncio
import re
from dataclasses import dataclass, field

_SPECIAL = frozenset(b"#$}*")
#: debugserver's packet size (its `qSupported` PacketSize, 0x20000): the
#: most a packet's body may be, as sent and decoded.
MAX_PACKET = 0x20000
_ERROR = re.compile(r"E([0-9a-fA-F]{2})(?:;([0-9a-fA-F]*))?")
_REGISTER_NAME = re.compile(r"[0-9a-fA-F]{1,2}")


def checksum(body: bytes) -> str:
    return f"{sum(body) % 256:02x}"


def frame(body: str) -> bytes:
    """`body` as a packet, its special bytes escaped."""
    out = bytearray()
    for b in body.encode():
        out += bytes((0x7D, b ^ 0x20)) if b in _SPECIAL else bytes((b,))
    return b"$" + bytes(out) + b"#" + checksum(bytes(out)).encode()


def decode(raw: bytes, *, limit: int | None = None) -> bytes:
    """A received body with its escapes and run lengths undone; ValueError
    once it would decode past `limit` bytes."""
    out = bytearray()
    i = 0
    while i < len(raw):
        c = raw[i]
        if c == 0x7D and i + 1 < len(raw):
            out.append(raw[i + 1] ^ 0x20)
            i += 2
        elif c == 0x2A and out and i + 1 < len(raw):
            more = max(0, raw[i + 1] - 29)
            if limit is not None and len(out) + more > limit:
                raise ValueError(f"run lengths past {limit} bytes")
            out.extend(out[-1:] * more)
            i += 2
        else:
            out.append(c)
            i += 1
    return bytes(out)


def parse_error(reply: str) -> tuple[str, str] | None:
    """`E<code>[;<hex text>]` as (code, text), or None for any other reply."""
    m = _ERROR.fullmatch(reply)
    if m is None:
        return None
    text = ""
    if m.group(2):
        try:
            text = bytes.fromhex(m.group(2)).decode("utf-8", "replace")
        except ValueError:
            text = ""
    return m.group(1), text


class Refused(Exception):
    """debugserver answered a request with something other than what it
    asks for: usually an `E` reply, with its own words (`said`)."""

    def __init__(self, request: str, reply: str) -> None:
        self.request = request
        self.reply = reply
        self.code, self.text = parse_error(reply) or ("", "")
        super().__init__(f"{request[:24]}: {self.said}")

    @property
    def said(self) -> str:
        if self.code:
            return f"E{self.code}: {self.text}" if self.text else f"E{self.code}"
        return self.reply[:80] if self.reply else "an empty reply"


def le_hex(value: int) -> str:
    """A 64-bit register's value as debugserver writes it: little-endian hex."""
    return (value & (2**64 - 1)).to_bytes(8, "little").hex()


def le_int(text: str) -> int:
    return int.from_bytes(bytes.fromhex(text), "little")


@dataclass(frozen=True)
class StopReply:
    """`T` (stopped, `S` too), `W` (exited: `number` is its status) or `X`
    (killed: `number` is the signal)."""

    kind: str
    number: int
    thread: str | None = None
    #: Register number → its value as sent (little-endian hex).
    registers: dict[int, str] = field(default_factory=dict)
    raw: str = ""


def parse_stop(reply: str) -> StopReply | None:
    if len(reply) < 3 or reply[0] not in "TSWX":
        return None
    try:
        number = int(reply[1:3], 16)
    except ValueError:
        return None
    kind = "T" if reply[0] in "TS" else reply[0]
    thread: str | None = None
    registers: dict[int, str] = {}
    if reply[0] == "T":
        for part in reply[3:].split(";"):
            if ":" not in part:
                continue
            key, value = part.split(":", 1)
            if key == "thread":
                thread = value
            elif _REGISTER_NAME.fullmatch(key):
                registers[int(key, 16)] = value
    return StopReply(kind, number, thread, registers, reply)


#: At most this many packets are ever outstanding (`send_many`).
MAX_OUTSTANDING = 128
#: Each handshake packet's limit, and any other single request's.
HANDSHAKE_SECONDS = 15.0
ATTACH_SECONDS = 30.0
#: All of one page batch's replies.
BATCH_SECONDS = 15.0
#: The stop reply after an interrupt, and a drain.
INTERRUPT_SECONDS = 3.0
DETACH_SECONDS = 2.0
_RECV = 65536
_HEX16 = re.compile(r"[0-9a-fA-F]{16}")
_HEX8 = re.compile(r"[0-9a-fA-F]{8}")
_ADDRESS = re.compile(r"[0-9a-fA-F]{1,16}")


class LinkClosed(ConnectionError):
    """debugproxy closed the connection (an empty read)."""


class Garbled(ConnectionError):
    """A packet whose checksum didn't match while acks were on."""


#: pymobiledevice3's names for a service connection the far side closed,
#: read by name so this module imports none of it: each is a closed link.
_LINK_GONE = frozenset({"ConnectionTerminatedError", "StreamClosedError", "IncompleteReadError"})


def _closed(e: BaseException) -> bool:
    return isinstance(e, ConnectionError) or type(e).__name__ in _LINK_GONE


def _is_console(body: bytes) -> bool:
    """An `O<hex>` console-output packet (never `OK`)."""
    return len(body) > 1 and body[:1] == b"O" and body != b"OK" and all(
        chr(b) in "0123456789abcdefABCDEF" for b in body[1:])


class Rsp:
    """One debugserver session. `running` is true while the process runs
    after a resume (only an interrupt stops it); `in_flight` counts the
    replies owed and not yet read, a batch's or a single request's that a
    Stop cut short; `attached` is true from a good `vAttach` until a `D`
    answered `OK` or the process ended. Stop and teardown read all three
    (`session._let_go`). Every limit is read when the call is made, so a
    test can shorten it."""

    def __init__(self, transport) -> None:
        self._t = transport
        self._buf = bytearray()
        self.noack = False
        self.running = False
        self.in_flight = 0
        self.attached = False

    def _take(self) -> bytes | None:
        buf = self._buf
        while buf[:1] in (b"+", b"-"):
            del buf[:1]
        start = buf.find(b"$")
        if start < 0:
            buf.clear()
            return None
        end = buf.find(b"#", start)
        if (end if end >= 0 else len(buf)) - start - 1 > MAX_PACKET:
            raise Garbled(f"a reply over {MAX_PACKET} bytes")
        if end < 0 or len(buf) < end + 3:
            del buf[:start]
            return None
        raw, given = bytes(buf[start + 1:end]), bytes(buf[end + 1:end + 3])
        del buf[:end + 3]
        # No-ack mode's replies carry `#00`: checked only while acks are on.
        if not self.noack and checksum(raw).encode() != given.lower():
            raise Garbled(f"bad checksum on a {len(raw)}-byte reply")
        try:
            return decode(raw, limit=MAX_PACKET)
        except ValueError:
            raise Garbled(f"a reply that decodes past {MAX_PACKET} bytes") from None

    async def _write(self, data: bytes) -> None:
        try:
            await self._t.sendall(data)
        except Exception as e:
            if _closed(e) and not isinstance(e, LinkClosed):
                raise LinkClosed(f"debugproxy's connection closed: {type(e).__name__}") from e
            raise

    async def reply(self, timeout: float | None) -> str:
        """The next packet's body, console output skipped; `TimeoutError`
        when none comes in `timeout` seconds (None: no limit)."""
        loop = asyncio.get_running_loop()
        deadline = None if timeout is None else loop.time() + timeout
        while True:
            body = self._take()
            if body is not None:
                if not self.noack:
                    await self._write(b"+")
                if _is_console(body):
                    continue
                return body.decode("utf-8", "replace")
            left = None if deadline is None else deadline - loop.time()
            if left is not None and left <= 0:
                raise TimeoutError
            try:
                chunk = await asyncio.wait_for(self._t.recv_any(_RECV), left)
            except (TimeoutError, asyncio.CancelledError):
                raise
            except Exception as e:
                if _closed(e):
                    raise LinkClosed(f"debugproxy's connection closed: {type(e).__name__}") from e
                raise
            if not chunk:
                raise LinkClosed("debugproxy closed the connection")
            self._buf += chunk

    async def send(self, body: str) -> None:
        await self._write(frame(body))

    async def ask(self, body: str, timeout: float | None = None) -> str:
        """One request and its reply. Owed (`in_flight`) until it's read, so
        a Stop or a limit that cuts the wait short leaves it for `detach`
        (or `drain`) to read past."""
        await self.send(body)
        self.in_flight += 1
        said = await self.reply(HANDSHAKE_SECONDS if timeout is None else timeout)
        self.in_flight -= 1
        return said

    async def handshake(self) -> None:
        """No-ack mode, error strings, and detach (not kill) if the link drops."""
        await self._write(b"+")
        said = await self.ask("QStartNoAckMode")
        if said != "OK":
            raise Refused("QStartNoAckMode", said)
        self.noack = True
        # An older debugserver says "" (unsupported): its errors are then bare codes.
        await self.ask("QEnableErrorStrings")
        said = await self.ask("QSetDetachOnError:1")
        if said != "OK":
            raise Refused("QSetDetachOnError:1", said)

    async def attach(self, pid: int) -> StopReply:
        said = await self.ask(f"vAttach;{pid:x}", ATTACH_SECONDS)
        stop = parse_stop(said)
        if stop is None or stop.kind != "T":
            raise Refused(f"vAttach;{pid:x}", said)
        self.attached = True
        return stop

    async def resume(self, how: str, timeout: float | None) -> StopReply:
        """Continue (`c`, or `vCont;C…` to pass a signal on) and wait for the
        next stop. A `TimeoutError` leaves `running` set, for `interrupt`."""
        self.running = True
        await self.send(how)
        said = await self.reply(timeout)
        self.running = False
        stop = parse_stop(said)
        if stop is None:
            raise Refused(how, said)
        if stop.kind in ("W", "X"):
            self.attached = False
        return stop

    async def interrupt(self, timeout: float | None = None) -> StopReply | None:
        """Stop a running process (the raw byte 0x03) and read its stop."""
        if not self.running:
            return None
        await self._write(b"\x03")
        said = await self.reply(INTERRUPT_SECONDS if timeout is None else timeout)
        self.running = False
        return parse_stop(said)

    async def register(self, stop: StopReply, number: int) -> int:
        """A register from the stop reply, else asked for with `p`."""
        value = stop.registers.get(number)
        if value is None or not _HEX16.fullmatch(value):
            suffix = f";thread:{stop.thread};" if stop.thread else ""
            value = await self.ask(f"p{number:x}{suffix}")
            if not _HEX16.fullmatch(value):
                raise Refused(f"p{number:x}", value)
        return le_int(value)

    async def set_register(self, number: int, value: int, thread: str | None) -> None:
        suffix = f";thread:{thread};" if thread else ""
        said = await self.ask(f"P{number:x}={le_hex(value)}{suffix}")
        if said != "OK":
            raise Refused(f"P{number:x}", said)

    async def read_word(self, address: int) -> int | None:
        """The 4 bytes at `address`, little-endian, or None when unreadable."""
        said = await self.ask(f"m{address:x},4")
        return int.from_bytes(bytes.fromhex(said), "little") if _HEX8.fullmatch(said) else None

    async def allocate(self, size: int) -> int | None:
        """`_M`: `size` bytes of readable, executable memory, or None."""
        said = await self.ask(f"_M{size:x},rx")
        if parse_error(said) is not None or not _ADDRESS.fullmatch(said):
            return None
        return int(said, 16)

    async def send_many(self, bodies: list[str], timeout: float | None = None) -> list[str]:
        """Write up to `MAX_OUTSTANDING` packets in one `sendall`, then read
        that many replies, in order."""
        if len(bodies) > MAX_OUTSTANDING:
            raise ValueError(f"{len(bodies)} packets at once; the most is {MAX_OUTSTANDING}")
        if not bodies:
            return []
        loop = asyncio.get_running_loop()
        deadline = loop.time() + (BATCH_SECONDS if timeout is None else timeout)
        self.in_flight = len(bodies)
        await self._write(b"".join(frame(b) for b in bodies))
        replies: list[str] = []
        while self.in_flight:
            replies.append(await self.reply(max(0.0, deadline - loop.time())))
            self.in_flight -= 1
        return replies

    async def drain(self, timeout: float | None = None) -> None:
        """Read the replies still owed (`in_flight`): a cut-short batch's or
        request's. `detach` reads past them itself; this is for a caller
        that needs them gone before its next request."""
        loop = asyncio.get_running_loop()
        deadline = loop.time() + (INTERRUPT_SECONDS if timeout is None else timeout)
        while self.in_flight:
            await self.reply(max(0.0, deadline - loop.time()))
            self.in_flight -= 1

    async def detach(self, timeout: float | None = None) -> str:
        """`D`, and debugserver's reply to it: `OK` lets go.

        Sent at once, then read past what isn't `D`'s, in the order
        debugserver answers (release review): the replies still owed to
        requests a Stop cut short or a batch it stalled (`in_flight`), and a
        stop reply, which debugserver sends again when an interrupt finds the
        process already stopped (an interrupt that raced the app's own
        stop). An exit's is the process gone, and with it the attach."""
        loop = asyncio.get_running_loop()
        deadline = loop.time() + (DETACH_SECONDS if timeout is None else timeout)
        await self.send("D")
        while True:
            said = await self.reply(max(0.0, deadline - loop.time()))
            if self.in_flight:  # owed to an earlier request
                self.in_flight -= 1
                continue
            stop = parse_stop(said)
            if stop is None:
                break
            if stop.kind in ("W", "X"):
                self.attached = False
                return said
        if said == "OK":
            self.attached = False
        return said

    async def close(self) -> None:
        closing = getattr(self._t, "close", None)
        if closing is not None:
            result = closing()
            if asyncio.iscoroutine(result):
                await result
