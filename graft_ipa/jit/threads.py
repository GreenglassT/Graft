"""Blocking work the event loop must never wait on (release review B2).

`asyncio.to_thread` and `run_in_executor` use executor threads that
`asyncio.run` joins on its way out, and pymobiledevice3's TSS post sits in a
`with ThreadPoolExecutor()` that joins on a cancel: either way a blocked
request froze the loop, and Stop, the link watcher and Teardown with it.
Here the work runs on a daemon thread that a cancel simply stops waiting for.
"""

from __future__ import annotations

import asyncio
import threading
from collections.abc import Callable
from typing import Any, TypeVar

T = TypeVar("T")


async def in_daemon_thread(work: Callable[[], T], *, name: str) -> T:
    """`work()`'s result or exception; a cancel returns at once and leaves
    the thread to finish on its own."""
    loop = asyncio.get_running_loop()
    future: asyncio.Future[T] = loop.create_future()

    def settle(result: Any, error: BaseException | None) -> None:
        if future.done():
            return
        if error is not None:
            future.set_exception(error)
        else:
            future.set_result(result)

    def run() -> None:
        try:
            result, error = work(), None
        except BaseException as e:  # handed to the waiter, whatever it is
            result, error = None, e
        try:
            loop.call_soon_threadsafe(settle, result, error)
        except RuntimeError:  # the loop has closed: nobody is waiting
            pass

    threading.Thread(target=run, name=name, daemon=True).start()
    return await future


def soon(loop: asyncio.AbstractEventLoop, callback: Callable[..., None]) -> Callable[..., None]:
    """`callback`, called on `loop` from another thread; dropped once the loop has closed."""
    def call(*args: Any) -> None:
        try:
            loop.call_soon_threadsafe(callback, *args)
        except RuntimeError:
            pass

    return call
