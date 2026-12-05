"""The request loop (spec §5.5): what an app asks a debugger for when it
needs JIT memory on a TXM device, and how Graft answers.

Built from the public JIT integration guide the spec names (MPL-2.0), with
the desk study's Appendix A as a reference. Two ways to ask:

    brk #0xf00d   the universal protocol: x16 says what (0 detach, 1 prepare
                  x0/x1, 2 run a script the app sends)
    brk #0x69     the legacy protocol: prepare x0/x1, then detach
    brk #0x68     the legacy script request

Graft prepares a region by writing one byte to each of its 16 KiB pages, in
batches of 128 (`rsp.MAX_OUTSTANDING`); for a region of x0=0 it first asks
debugserver to allocate one (`_M`) and returns the address in x0. It never
runs a script an app sends (command 2, brk #0x68): it has no JavaScript
engine, and running code an app hands it on the Mac isn't something it does.
Every other stop is passed on as the app would see it with no debugger.
A script request and a command Graft doesn't know are warned about once per
session, at the first, and counted in one more line as the session ends if
they came again; each is still its own `jit-request` (release review).

The prepare (x16=1) has passed only against the stand-in: a phone test of
the universal protocol is still to come (`universal_tested`, T1).
"""

from __future__ import annotations

import contextlib
import time
from dataclasses import dataclass
from typing import Protocol

from .rsp import MAX_OUTSTANDING, Refused, Rsp, StopReply

PAGE = 16 * 1024
#: Bigger requests are refused (x0 = 0, the protocol's NULL): 262,144 pages,
#: about 22 s at the measured rate.
MAX_REGION = 4 * 1024**3
#: `jit-region` at most this often, then once at the end.
REGION_EVENT_SECONDS = 0.25

UNIVERSAL, LEGACY, LEGACY_SCRIPT = 0xF00D, 0x69, 0x68
CMD_DETACH, CMD_PREPARE, CMD_SCRIPT = 0, 1, 2
REG_X0, REG_X1, REG_X16, REG_PC = 0, 1, 16, 32

_BRK_MASK, _BRK = 0xFFE0001F, 0xD4200000


def brk_immediate(word: int | None) -> int | None:
    """The immediate of an arm64 `brk` instruction, or None for anything else."""
    if word is None or (word & _BRK_MASK) != _BRK:
        return None
    return (word >> 5) & 0xFFFF


def pages(address: int, size: int) -> range:
    """The 16 KiB pages from `address` rounded down through `address + size`
    rounded up; none for a size of 0."""
    if size <= 0:
        return range(0)
    end = address + size
    return range(address - address % PAGE, end + (-end % PAGE), PAGE)


def region_fits(address: int, size: int) -> bool:
    return 0 <= size <= MAX_REGION and address + size <= 2**64


def size_text(size: int) -> str:
    """134 MB, 4.3 GB, 12 KB: decimal units, as iOS and macOS write sizes."""
    if size >= 1_000_000_000:
        return f"{size / 1e9:.1f} GB"
    if size >= 1_000_000:
        return f"{round(size / 1e6)} MB"
    return f"{max(1, round(size / 1000))} KB"


class WaitCapReached(Exception):
    """`--jit-wait` ran out before the app let Graft go."""


class PageRefused(Exception):
    """A page write wasn't answered `OK`."""

    def __init__(self, address: int, reply: str) -> None:
        super().__init__(f"page {address:#x}: {reply or 'an empty reply'}")
        self.address, self.reply = address, reply


class DetachRefused(Exception):
    def __init__(self, said: str) -> None:
        super().__init__(said)
        self.said = said


class Hooks(Protocol):
    """What the loop tells the session, as it happens."""

    def request(self, kind: str, address: int | None, size: int | None, ok: bool) -> None: ...
    def region(self, address: int, size: int, pages: int, pages_done: int, seconds: float) -> None: ...
    def waiting(self) -> None: ...
    #: The app made a request it expects answered (prepare, legacy or
    #: detach): said at once, before the answer, so a Stop mid-batch knows.
    def asked(self) -> None: ...
    def warn(self, key: str, **facts: object) -> None: ...


@dataclass
class Outcome:
    #: "app": Graft let go after the app's detach or legacy request; "exit": it ended.
    let_go_by: str = "exit"
    asked: bool = False
    requests: int = 0
    regions: int = 0
    prepared_bytes: int = 0
    detached: bool = False
    exit_reply: str | None = None


def pass_on(stop: StopReply) -> str:
    """Continue with the stop's own signal, as the app would see it with no
    debugger: the stopped thread with its signal, every other thread too
    (`;c`), as LLDB sends it. Never `S`, which is a step: debugserver's
    vCont leaves the threads it doesn't name stopped, so the app crawled one
    instruction per round trip (release review J1). A hardware fault
    (EXC_BAD_ACCESS) isn't handed to the app with either letter."""
    if stop.thread:
        return f"vCont;C{stop.number:02x}:{stop.thread};c"
    return f"C{stop.number:02x}"


async def serve(
    rsp: Rsp, hooks: Hooks, *, deadline: float | None = None, universal_tested: bool = False,
    clock=time.monotonic,
) -> Outcome:
    """Answer the app's requests until it lets Graft go, or ends.

    `deadline` (`clock`'s time) is `--jit-wait`'s; past it, `WaitCapReached`
    with the process running, for the session to interrupt and detach.
    """
    repeats = _Repeats(hooks)
    hooks.waiting()
    try:
        return await _serve(rsp, hooks, repeats, deadline, universal_tested, clock)
    finally:
        repeats.totals()


class _Repeats:
    """A warning said at its first, counted after, its total said once at the end."""

    def __init__(self, hooks: Hooks) -> None:
        self.hooks = hooks
        self.seen: dict[str, tuple[int, dict[str, object]]] = {}

    def warn(self, key: str, **facts: object) -> None:
        count, first = self.seen.get(key, (0, facts))
        self.seen[key] = (count + 1, first)
        if count == 0:
            self.hooks.warn(key, **facts)

    def totals(self) -> None:
        for key, (count, facts) in self.seen.items():
            if count > 1:
                # On every way out, a Stop's among them: never in its way.
                with contextlib.suppress(Exception):
                    self.hooks.warn(key, **facts, times=f" {count} times in all")


async def _serve(
    rsp: Rsp, hooks: Hooks, repeats: _Repeats, deadline: float | None, untested_said: bool, clock,
) -> Outcome:
    out = Outcome()
    how = "c"
    while True:
        left = None if deadline is None else deadline - clock()
        if left is not None and left <= 0:
            raise WaitCapReached
        try:
            stop = await rsp.resume(how, left)
        except TimeoutError:
            raise WaitCapReached from None
        how = "c"
        if stop.kind in ("W", "X"):
            out.let_go_by, out.exit_reply = "exit", stop.raw
            return out
        pc = await rsp.register(stop, REG_PC)
        imm = brk_immediate(await rsp.read_word(pc))
        if imm not in (UNIVERSAL, LEGACY, LEGACY_SCRIPT):
            how = pass_on(stop)
            continue
        await rsp.set_register(REG_PC, pc + 4, stop.thread)
        out.requests += 1
        if imm == LEGACY_SCRIPT:
            _script(hooks, repeats)
            continue
        if imm == LEGACY:
            out.asked = True
            hooks.asked()
            x0, x1 = await rsp.register(stop, REG_X0), await rsp.register(stop, REG_X1)
            await _prepare(rsp, stop, x0, x1, hooks, out, clock, kind="legacy")
            await _let_go(rsp, out)
            return out
        command = await rsp.register(stop, REG_X16)
        if command == CMD_DETACH:
            out.asked = True
            hooks.asked()
            hooks.request("detach", None, None, True)
            await _let_go(rsp, out)
            return out
        if command == CMD_PREPARE:
            out.asked = True
            hooks.asked()
            if not untested_said:
                hooks.warn("universal-untested")
                untested_said = True
            x0, x1 = await rsp.register(stop, REG_X0), await rsp.register(stop, REG_X1)
            await _prepare(rsp, stop, x0, x1, hooks, out, clock, kind="prepare")
            continue
        if command == CMD_SCRIPT:
            _script(hooks, repeats)
            continue
        hooks.request("unknown", None, None, False)
        repeats.warn("unknown-command", command=command)


def _script(hooks: Hooks, repeats: _Repeats) -> None:
    """Never run: said, and the app carries on."""
    hooks.request("script", None, None, False)
    repeats.warn("app-script")


async def _let_go(rsp: Rsp, out: Outcome) -> None:
    said = await rsp.detach()
    if said != "OK":
        raise DetachRefused(Refused("D", said).said)
    out.detached, out.let_go_by = True, "app"


async def _prepare(
    rsp: Rsp, stop: StopReply, x0: int, x1: int, hooks: Hooks, out: Outcome, clock, *, kind: str,
) -> None:
    if x0 == 0 and x1 == 0:
        hooks.request(kind, 0, 0, True)
        return
    if not region_fits(x0, x1):
        hooks.warn("region-too-large", size=size_text(x1))
        await rsp.set_register(REG_X0, 0, stop.thread)
        hooks.request(kind, x0, x1, False)
        return
    address = x0
    if x0 == 0:
        found = await rsp.allocate(x1)
        if found is None:
            # x0 stays 0: the protocol's NULL, as when the app's own allocation fails.
            hooks.warn("alloc-failed", size=size_text(x1))
            hooks.request(kind, 0, x1, False)
            return
        address = found
        if not region_fits(address, x1):  # what debugserver handed back must fit too
            hooks.warn("region-too-large", size=size_text(x1))
            hooks.request(kind, 0, x1, False)
            return
    span = pages(address, x1)
    started = last = clock()
    done = 0
    for i in range(0, len(span), MAX_OUTSTANDING):
        batch = span[i:i + MAX_OUTSTANDING]
        replies = await rsp.send_many([f"M{p:x},1:69" for p in batch])
        for page, said in zip(batch, replies, strict=True):
            if said != "OK":
                raise PageRefused(page, said)
        done += len(batch)
        now = clock()
        if done < len(span) and now - last >= REGION_EVENT_SECONDS:
            hooks.region(address, x1, len(span), done, now - started)
            last = now
    hooks.region(address, x1, len(span), len(span), clock() - started)
    if x0 == 0:
        await rsp.set_register(REG_X0, address, stop.thread)
    out.regions += 1
    out.prepared_bytes += x1
    hooks.request(kind, address, x1, True)
