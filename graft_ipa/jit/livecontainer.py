"""The guest a LiveContainer opens in multitask mode (phone tests T4, T4m).

In multitask mode LiveContainer starts the guest in a LiveProcess extension
process of its own, and a debugger attached to that process a moment later
gets the guest's JIT requests (T4m). Classic mode, where LiveContainer
relaunches itself into the guest, left it idle under the debugger (T4), so
Graft uses multitask mode only, and asks the person to set Multitask to Yes
for the guest in LiveContainer.

Graft never relaunches LiveContainer here (that would end the guest): it
takes the process list as a baseline, then watches for a LiveProcess of the
chosen LiveContainer that wasn't in it. Two at once is refused rather than
guessed. No start date is compared: the device's clock isn't the Mac's, and
a pid that wasn't in the baseline started after it.

What it can't do: tell this guest from another one opened in the same
LiveContainer during the watch. Both are that LiveContainer's LiveProcess,
and nothing in the process list names the guest. The sheet asks the person
to tap only this app, only once Graft says it's watching (release review
B4), and the session checks the pid is still a LiveProcess once attached.
"""

from __future__ import annotations

import asyncio
import time
from collections.abc import Awaitable, Callable
from typing import Any

POLL_SECONDS = 0.5
WATCH_SECONDS = 120.0
_APPEX = "LiveProcess"


class NoProcess(Exception):
    """No new LiveProcess within the watch's limit."""


class SeveralProcesses(Exception):
    """More than one new LiveProcess at once."""


def _bare(path: str) -> str:
    """`/private/var/…` and `/var/…` name one place."""
    return path.removeprefix("/private")


def is_liveprocess(entry: dict[str, Any], *, lc_bundle_id: str, lc_path: str | None) -> bool:
    """Whether a DVT `proclist` entry is this LiveContainer's LiveProcess: by
    its bundle id (`<LiveContainer>.LiveProcess`), else by its executable's
    path inside this LiveContainer's own app (InstallationProxy's `Path`).
    Which of the two a device gives is for the hands-on to record."""
    bundle = entry.get("bundleIdentifier")
    if isinstance(bundle, str) and bundle.casefold() == f"{lc_bundle_id}.{_APPEX}".casefold():
        return True
    path = entry.get("realAppName")
    if not lc_path or not isinstance(path, str):
        return False
    return _bare(path).startswith(f"{_bare(lc_path).rstrip('/')}/PlugIns/{_APPEX}.appex/")


async def watch(
    processes: Callable[[], Awaitable[list[dict[str, Any]]]], *, lc_bundle_id: str,
    lc_path: str | None, on_watching: Callable[[], object] = lambda: None,
    limit: float | None = None, poll: float | None = None, clock=time.monotonic,
    sleep=asyncio.sleep,
) -> int:
    """The pid of the LiveProcess that starts after the baseline."""
    limit = WATCH_SECONDS if limit is None else limit
    poll = POLL_SECONDS if poll is None else poll

    def ours(listing: list[dict[str, Any]]) -> set[int]:
        return {p["pid"] for p in listing if isinstance(p.get("pid"), int)
                and is_liveprocess(p, lc_bundle_id=lc_bundle_id, lc_path=lc_path)}

    baseline = ours(await processes())
    on_watching()
    started = clock()
    while clock() - started < limit:
        await sleep(poll)
        new = ours(await processes()) - baseline
        if len(new) > 1:
            raise SeveralProcesses(sorted(new))
        if new:
            return new.pop()
    raise NoProcess(limit)
