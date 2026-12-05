"""Stand-ins for a JIT session's device side and its output. The device is
scripted; nothing reaches pymobiledevice3."""

from __future__ import annotations

import asyncio
import threading

from tests.jit_fake_debugproxy import FakeDebugproxy

UDID = "0000XXXX-XXXXXXXXXXXXJIT1"
LC = "com.kdt.livecontainer.ABCDE12345"
LC_PATH = "/private/var/containers/Bundle/Application/AAAA/LiveContainer.app"


class FakeDevice:
    def __init__(
        self, proxy: FakeDebugproxy | None = None, *, mounted: bool = True, pid: int = 4242,
        open_error: BaseException | None = None, open_hangs: bool = False,
        launch_error: BaseException | None = None, mount_error: BaseException | None = None,
        listings: list[list[dict]] | None = None, launch_delay: float = 0.0,
        mount_hangs: bool = False,
    ) -> None:
        self.proxy = proxy or FakeDebugproxy()
        self.mounted, self.pid = mounted, pid
        self.open_error, self.open_hangs = open_error, open_hangs
        self.launch_error, self.mount_error = launch_error, mount_error
        self.listings = list(listings or [[]])
        self.launch_delay = launch_delay
        self.mount_hangs = mount_hangs
        self.calls: list[str] = []
        self.launched: list[str] = []
        self.killed: list[int] = []
        self.closed = False

    async def open(self) -> None:
        self.calls.append("open")
        if self.open_hangs:
            await asyncio.sleep(3600)
        if self.open_error is not None:
            raise self.open_error

    async def ddi_mounted(self) -> bool:
        self.calls.append("ddi_mounted")
        return self.mounted

    async def mount_ddi(self, progress) -> None:
        self.calls.append("mount_ddi")
        if self.mount_hangs:
            await asyncio.sleep(3600)
        if self.mount_error is not None:
            raise self.mount_error
        progress("download", 0, 100)
        progress("download", 50, 100)
        progress("approve")
        progress("mount")
        self.mounted = True

    async def launch_suspended(self, bundle_id: str) -> int:
        self.calls.append("launch")
        self.launched.append(bundle_id)
        if self.launch_delay:
            await asyncio.sleep(self.launch_delay)
        if self.launch_error is not None:
            raise self.launch_error
        return self.pid

    async def kill(self, pid: int) -> None:
        self.calls.append("kill")
        self.killed.append(pid)

    async def processes(self) -> list[dict]:
        self.calls.append("processes")
        return self.listings.pop(0) if len(self.listings) > 1 else self.listings[0]

    async def debugger(self) -> FakeDebugproxy:
        self.calls.append("debugger")
        return self.proxy

    async def close(self) -> None:
        self.calls.append("close")
        self.closed = True

    async def remove_ddi(self) -> None:
        self.calls.append("remove_ddi")
        self.mounted = False


class Said:
    """The session's `Output`, recorded."""

    def __init__(self) -> None:
        self.events: list[tuple] = []

    def step(self, step, status, detail=None, **extra):
        self.events.append(("step", step, status, extra.get("phase")))

    def attached(self, pid, process, mode, txm):
        self.events.append(("attached", pid, process, mode))

    def waiting(self):
        self.events.append(("waiting",))

    def request(self, kind, address, size, ok):
        self.events.append(("request", kind, ok))

    def region(self, address, size, pages, pages_done, seconds):
        self.events.append(("region", pages_done))

    def stopping(self, waiting_for_request):
        self.events.append(("stopping", waiting_for_request))

    def warn(self, text):
        self.events.append(("warn", text))

    def steps(self) -> list[tuple[str, str]]:
        return [(e[1], e[2]) for e in self.events if e[0] == "step"]

    def has(self, *event) -> bool:
        return event in self.events


async def never_gone(_udid: str) -> None:
    await asyncio.sleep(3600)


def bounded(work, seconds: float = 5.0):
    """`work()` on a thread of its own, failing the test (not hanging it)
    when it outlasts `seconds`: a limit that's missing ends here."""
    found: dict = {}

    def run() -> None:
        try:
            found["value"] = work()
        except BaseException as e:  # handed back to the test
            found["error"] = e

    thread = threading.Thread(target=run, daemon=True)
    thread.start()
    thread.join(seconds)
    assert not thread.is_alive(), f"still waiting after {seconds} s: no limit"
    if "error" in found:
        raise found["error"]
    return found["value"]
