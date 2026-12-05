"""Finding the guest LiveContainer started in multitask mode (phone test
T4m: a late attach to the LiveProcess pid gave real JIT): a LiveProcess of
the chosen LiveContainer that wasn't running when the watch began."""

from __future__ import annotations

import asyncio
import itertools

import pytest

from graft_ipa.jit import livecontainer

LC = "com.kdt.livecontainer.ABCDE12345"
LC_PATH = "/private/var/containers/Bundle/Application/AAAA/LiveContainer.app"
OTHER_PATH = "/private/var/containers/Bundle/Application/BBBB/LiveContainer2.app"


def live(pid: int, *, path: str = LC_PATH, bundle: str | None = None) -> dict:
    entry = {"pid": pid, "name": "LiveProcess",
             "realAppName": f"{path}/PlugIns/LiveProcess.appex/LiveProcess"}
    if bundle is not None:
        entry["bundleIdentifier"] = bundle
    return entry


@pytest.mark.parametrize("entry, ours", [
    (live(1, bundle=f"{LC}.LiveProcess"), True),
    (live(1, bundle=f"{LC.upper()}.LIVEPROCESS", path="/x"), True),
    (live(1), True),
    (live(1, path=LC_PATH.removeprefix("/private")), True),  # /var vs /private/var
    (live(1, path=OTHER_PATH), False),                      # another LiveContainer's
    ({"pid": 1, "realAppName": f"{LC_PATH}/LiveContainer"}, False),  # LiveContainer itself
    ({"pid": 1}, False),
])
def test_which_processes_are_this_livecontainer_s_liveprocess(entry, ours) -> None:
    assert livecontainer.is_liveprocess(entry, lc_bundle_id=LC, lc_path=LC_PATH) is ours


def _listings(*listings):
    queue = list(listings)

    async def processes():
        return queue.pop(0) if len(queue) > 1 else queue[0]

    return processes


async def _no_wait(_s: float) -> None:
    return None


def test_the_new_liveprocess_is_found() -> None:
    noted: list[str] = []
    pid = asyncio.run(livecontainer.watch(
        _listings([live(10)], [live(10)], [live(10), live(20)]),
        lc_bundle_id=LC, lc_path=LC_PATH, on_watching=lambda: noted.append("watching"),
        sleep=_no_wait))
    assert pid == 20 and noted == ["watching"]


def test_a_liveprocess_that_started_before_the_watch_is_never_picked() -> None:
    clock = itertools.count(0.0, 0.5).__next__
    with pytest.raises(livecontainer.NoProcess):
        asyncio.run(livecontainer.watch(
            _listings([live(10)]), lc_bundle_id=LC, lc_path=LC_PATH,
            limit=2, clock=clock, sleep=_no_wait))


def test_two_new_ones_at_once_are_refused() -> None:
    with pytest.raises(livecontainer.SeveralProcesses):
        asyncio.run(livecontainer.watch(
            _listings([], [live(20), live(21)]), lc_bundle_id=LC, lc_path=LC_PATH, sleep=_no_wait))


def test_another_livecontainer_s_new_process_isn_t_it() -> None:
    clock = itertools.count(0.0, 0.5).__next__
    with pytest.raises(livecontainer.NoProcess):
        asyncio.run(livecontainer.watch(
            _listings([], [live(20, path=OTHER_PATH)]), lc_bundle_id=LC, lc_path=LC_PATH,
            limit=2, clock=clock, sleep=_no_wait))


def test_the_watch_polls_every_half_second_for_two_minutes() -> None:
    assert (livecontainer.POLL_SECONDS, livecontainer.WATCH_SECONDS) == (0.5, 120.0)
