"""One Open with JIT session, start to end (spec §3.1, §3.3, §5.1, §5.2, §5.6,
as the 2026-11-29 phone tests changed them): the tunnel, the disk image, the
process, the attach, the requests, and letting go on every way out.

Everything that reaches the device goes through a `Device`. `RsdDevice` is
the real one: pymobiledevice3's no-root userspace tunnel, opened through
Graft's own lockdown (its Trust prompt and time limit). A test passes a
stand-in. One tunnel per process (pymobiledevice3's TCP stack is a
process-wide singleton), and each `--jit` is its own process.

Every way out lets go of the app (`_let_go`: interrupt, then detach, in
one `Teardown`, leaving closing the debugger and the tunnel the rest of its
budget): the app's own detach, an error, a Stop or Ctrl-C (a cancel
at the await it's in, `device_session.run`), a wait cap, and an exception
from anywhere, a broken stdout among them. A dropped link is the one that
can't reach the device: it's said (`link-dropped`) and the tunnel closed.
An app Graft launched suspended and never attached to (a refused attach, a
failed handshake, a Stop or a pull before the attach) would stay frozen:
it's killed, best effort, in the same budget (release review B3). The launch
is shielded, so a Stop during it still learns the pid.
The userspace TCP never notices a pulled cable (T3), so `link.gone_from_usb`
watches usbmuxd and cancels the session when the device leaves USB.

The device keeps an app held after a link loss until it relaunches (T3).
The Sideload route relaunches it (`kill_existing`) and the multitask route
waits for a new LiveProcess, so neither attaches to a held process;
`already-debugged` says what to do when something else did.
"""

from __future__ import annotations

import asyncio
import contextlib
import time
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol

from .. import device_session
from . import diagnose, link, livecontainer, protocol
from .rsp import Refused, Rsp

TUNNEL_SECONDS = 20.0
#: Each DVT call (launch, process list) and opening debugproxy.
DVT_SECONDS = 30.0
#: The whole disk image step: the download's 180 s, Apple's 30 s, and two
#: minutes for the device's own steps (each also `ddi.MOUNT_SECONDS`).
DISK_IMAGE_SECONDS = 330.0
#: The most of the teardown's budget (`device_session.TEARDOWN_SECONDS`)
#: letting go, or killing an app never attached to, may use: closing the
#: debugger and the tunnel keep the rest, however long a silent device
#: makes the rest wait.
LET_GO_SHARE = 0.7
DEBUGPROXY = "com.apple.internal.dt.remote.debugproxy"


@dataclass(frozen=True)
class Plan:
    udid: str
    #: What to call the device and the app in a sentence.
    device: str
    app: str
    #: What to launch; None for a LiveContainer app, which is watched for.
    bundle_id: str | None
    livecontainer: bool
    lc_bundle_id: str | None = None
    #: The LiveContainer app's path on the device (InstallationProxy's `Path`).
    lc_path: str | None = None
    #: "attach": let go at once (not TXM); "wait": answer requests.
    mode: str = "wait"
    txm: bool | None = None
    #: `--jit-wait`; None waits until the app is done (spec Decision 4).
    wait_seconds: float | None = None
    universal_tested: bool = False


@dataclass
class Result:
    """What happened, filled in as it happens: whoever reads it after a Stop
    or a failure has everything up to that point (`command`'s `jit-end`)."""

    #: The plan's mode, once there is one.
    mode: str | None = None
    txm: bool | None = None
    attached: bool = False
    asked: bool = False
    requests: int = 0
    regions: int = 0
    prepared_bytes: int = 0
    #: app, graft, stop, link or exit; None before anything was attached.
    let_go_by: str | None = None
    ok: bool = False


class Device(Protocol):
    async def open(self) -> None: ...
    async def ddi_mounted(self) -> bool: ...
    async def mount_ddi(self, progress: Callable[..., None]) -> None: ...
    async def launch_suspended(self, bundle_id: str) -> int: ...
    async def kill(self, pid: int) -> None: ...
    async def processes(self) -> list[dict[str, Any]]: ...
    async def debugger(self) -> Any: ...
    async def close(self) -> None: ...


class Output(Protocol):
    def step(self, step: str, status: str, detail: str | None = None, **extra: Any) -> None: ...
    def attached(self, pid: int, process: str, mode: str, txm: bool | None) -> None: ...
    def waiting(self) -> None: ...
    def request(self, kind: str, address: int | None, size: int | None, ok: bool) -> None: ...
    def region(self, address: int, size: int, pages: int, pages_done: int, seconds: float) -> None: ...
    def stopping(self, waiting_for_request: bool) -> None: ...
    def warn(self, text: str) -> None: ...


async def open_with_jit(
    plan: Plan, device: Device, out: Output, *, record: Result | None = None,
    gone: Callable[[str], Awaitable[None]] | None = None,
) -> Result:
    """Open `plan`'s app with JIT; the `Result`, or a `JitError` (with
    `record` filled in either way), or the Stop's `CancelledError`."""
    rec = record if record is not None else Result()
    rec.mode, rec.txm = plan.mode, plan.txm
    facts: dict[str, Any] = {"app": plan.app, "device": plan.device, "udid": plan.udid}
    body = asyncio.current_task()
    assert body is not None
    teardown = device_session.Teardown()
    rsp: Rsp | None = None
    watcher: asyncio.Future[None] | None = None
    launched = _Launched()
    dropped = settled = False

    def on_gone(task: asyncio.Future[None]) -> None:
        nonlocal dropped
        if settled or task.cancelled() or task.exception() is not None:
            return
        dropped = True
        body.cancel()

    try:
        out.step("connect", "start")
        await _within(device.open(), TUNNEL_SECONDS, diagnose.TUNNEL, "tunnel-failed", facts)
        out.step("connect", "end")
        watcher = asyncio.ensure_future((gone or link.gone_from_usb)(plan.udid))
        watcher.add_done_callback(on_gone)
        await _disk_image(device, out, facts)
        pid, process = await _process(plan, device, out, facts, launched)
        rsp = Rsp(await _within(device.debugger(), DVT_SECONDS, diagnose.TUNNEL, "tunnel-failed", facts))
        out.step("attach", "start")
        await rsp.handshake()
        try:
            await rsp.attach(pid)
        except Refused as e:
            found = diagnose.match(diagnose.ATTACH, e.said)
            key = diagnose.for_route(found.key if found else "attach-failed",
                                     livecontainer=plan.livecontainer)
            raise diagnose.error(key, reason=e.said, **facts) from None
        rec.attached = True
        if plan.livecontainer:
            await _still_liveprocess(plan, device, pid, facts)
        out.attached(pid, process, plan.mode, plan.txm)
        out.step("attach", "end")
        if plan.mode == "attach":
            out.step("detach", "start")
            said = await rsp.detach()
            if said != "OK":
                raise protocol.DetachRefused(Refused("D", said).said)
            out.step("detach", "end")
            rec.let_go_by, rec.ok = "graft", True
            settled = True
            return rec
        deadline = None if plan.wait_seconds is None else time.monotonic() + plan.wait_seconds
        out.step("wait", "start")
        try:
            outcome = await protocol.serve(rsp, _Hooks(out, rec, facts), deadline=deadline,
                                           universal_tested=plan.universal_tested)
        except protocol.WaitCapReached:
            rec.let_go_by = "graft"
            # An app that asked was answered: the wait ended, it didn't fail to ask.
            raise diagnose.error("wait-cap-answered" if rec.asked else "wait-cap",
                                 wait=duration(plan.wait_seconds or 0), **facts) from None
        out.step("wait", "end")
        if outcome.let_go_by == "app":
            out.step("detach", "end")
            rec.let_go_by, rec.ok = "app", True
            settled = True
            return rec
        rec.let_go_by = "exit"
        if not rec.asked:
            raise diagnose.error("app-exited", **facts)
        rec.ok = True
        settled = True
        return rec
    except BaseException as exc:
        settled = True
        if watcher is not None:
            watcher.cancel()
        instead = await _leave(exc, rsp=rsp, rec=rec, out=out, facts=facts, dropped=dropped,
                               teardown=teardown, body=body)
        if instead is exc:
            raise
        raise instead from exc
    finally:
        if watcher is not None:
            watcher.cancel()
        if rsp is not None:
            await teardown(rsp.close())
        if launched.task is not None and not rec.attached:
            await teardown(_share(_kill_launched(device, launched)))
        await teardown(device.close())


@dataclass
class _Launched:
    """The app Graft launched: the launch itself, and its pid once known."""

    task: asyncio.Future[int] | None = None
    pid: int | None = None


async def _kill_launched(device: Device, launched: _Launched) -> None:
    """Kill an app launched suspended and never attached to, which would
    otherwise stay frozen on the device. Waits for a launch a Stop cut off."""
    pid = launched.pid
    if pid is None and launched.task is not None:
        pid = await launched.task
    if pid is not None:
        await device.kill(pid)


async def _still_liveprocess(plan: Plan, device: Device, pid: int, facts: dict[str, Any]) -> None:
    """The attached pid is still this LiveContainer's LiveProcess (it could
    have ended and been reused between the watch and the attach)."""
    assert plan.lc_bundle_id is not None
    listing = await _within(device.processes(), DVT_SECONDS, diagnose.LC, "tunnel-failed", facts)
    if not any(p.get("pid") == pid and livecontainer.is_liveprocess(
            p, lc_bundle_id=plan.lc_bundle_id, lc_path=plan.lc_path) for p in listing):
        raise diagnose.error("lc-process-changed", **facts)


async def _leave(
    exc: BaseException, *, rsp: Rsp | None, rec: Result, out: Output, facts: dict[str, Any],
    dropped: bool, teardown: device_session.Teardown, body: asyncio.Task[Any],
) -> BaseException:
    """What to raise for `exc`, after letting go wherever that still reaches
    the device."""
    attached = rsp is not None and rsp.attached
    if isinstance(exc, asyncio.CancelledError):
        if dropped:
            body.uncancel()
            rec.let_go_by = "link"
            return diagnose.error("link-dropped", **facts)
        rec.let_go_by = "stop"
        if attached:
            with contextlib.suppress(Exception):
                out.stopping(waiting_for_request=not rec.asked)
            await _let_go(rsp, teardown)
        return exc
    if isinstance(exc, ConnectionError) and not isinstance(exc, BrokenPipeError):
        # debugproxy's connection closed, or garbled, under Graft: nothing
        # reaches the device, so there is nothing to let go with.
        if rec.attached:
            rec.let_go_by = "link"
            return diagnose.error("link-dropped", **facts)
        return diagnose.error("tunnel-failed", reason=str(exc), **facts)
    if attached:
        rec.let_go_by = rec.let_go_by or "graft"
        await _let_go(rsp, teardown)
    if isinstance(exc, protocol.PageRefused):
        return diagnose.error("protocol-page-failed", **facts)
    if isinstance(exc, protocol.DetachRefused):
        return diagnose.error("detach-failed", reason=exc.said, **facts)
    if isinstance(exc, Refused | TimeoutError):
        said = exc.said if isinstance(exc, Refused) else "debugserver didn't answer in time"
        return diagnose.error("loop-failed" if rec.attached else "tunnel-failed", reason=said, **facts)
    # A JitError, a broken stdout, anything else: as it is.
    return exc


def _share(step: Awaitable[Any]) -> Awaitable[Any]:
    """`step`, within `LET_GO_SHARE` of the teardown's budget."""
    return asyncio.wait_for(step, device_session.TEARDOWN_SECONDS * LET_GO_SHARE)


async def _let_go(rsp: Rsp, teardown: device_session.Teardown) -> None:
    """Interrupt a running app, then detach (`D` goes at once, and its reply
    is read past a batch's or a request's still owed): as much as
    `LET_GO_SHARE` of the budget allows, so the closes after it keep theirs.
    A second Stop ends it where it is (`Teardown`)."""
    if not rsp.attached:
        return
    await teardown(_share(_interrupt_then_detach(rsp)))


async def _interrupt_then_detach(rsp: Rsp) -> None:
    with contextlib.suppress(Exception):  # an interrupt never answered still gets its D
        await rsp.interrupt()
    await rsp.detach()


async def _within(
    step: Awaitable[Any], seconds: float | None, source: str, key: str, facts: dict[str, Any],
) -> Any:
    """`step`, its failure said by the rule `source`'s text matches, else `key`'s."""
    try:
        return await (step if seconds is None else asyncio.wait_for(step, seconds))
    except diagnose.JitError:
        raise
    except TimeoutError:
        when = f"in {seconds:.0f} s" if seconds else "in time"
        raise diagnose.error(key, reason=f"no answer {when}", **facts) from None
    except Exception as e:
        said = f"{type(e).__name__}: {e}".rstrip(": ")
        found = diagnose.match(source, said)
        if found is not None and found.key == "not-paired":
            raise diagnose.error(found, hint=_pairing_hint(e), **facts) from e
        raise diagnose.error(found or key, reason=said, **facts) from e


def _pairing_hint(e: BaseException) -> str:
    """`installer.connection_hint`'s words for a pairing error, without "re-run"."""
    from ..devices import _without_rerun
    from ..installer import connection_hint

    hint = connection_hint(type(e).__name__)
    return _without_rerun(hint) if hint else "Unlock it, tap Trust if it asks, then try again."


async def _disk_image(device: Device, out: Output, facts: dict[str, Any]) -> bool:
    """Set the image up when it isn't; whether Graft mounted it now."""
    out.step("ddi", "start")
    if await _within(device.ddi_mounted(), DVT_SECONDS, diagnose.DDI, "ddi-mount-failed", facts):
        out.step("ddi", "skipped", detail="already set up")
        return False
    current: list[str | None] = [None]

    def progress(phase: str, done: int | None = None, total: int | None = None) -> None:
        status = "progress" if phase == current[0] else "start"
        current[0] = phase
        out.step("ddi", status, phase=phase, bytes=done, total_bytes=total)

    # `ddi.mount` has a limit per step, and its failures are already said;
    # this is the whole of it (release review).
    await _within(device.mount_ddi(progress), DISK_IMAGE_SECONDS, diagnose.DDI, "ddi-mount-failed", facts)
    out.step("ddi", "end")
    return True


async def _process(
    plan: Plan, device: Device, out: Output, facts: dict[str, Any], launched: _Launched,
) -> tuple[int, str]:
    """The pid to attach to, and what it is: the app, launched suspended
    (closing it first if it's open), or the LiveProcess LiveContainer starts."""
    if not plan.livecontainer:
        assert plan.bundle_id is not None
        out.step("launch", "start")
        launched.task = asyncio.ensure_future(device.launch_suspended(plan.bundle_id))
        # Shielded: a Stop here leaves the launch running, and the teardown
        # waits for its pid to kill it (`_kill_launched`).
        pid = await _within(asyncio.shield(launched.task), DVT_SECONDS, diagnose.LAUNCH,
                            "launch-refused", facts)
        launched.pid = pid
        out.step("launch", "end")
        return pid, "app"
    assert plan.lc_bundle_id is not None
    try:
        pid = await livecontainer.watch(
            lambda: _within(device.processes(), DVT_SECONDS, diagnose.LC, "tunnel-failed", facts),
            lc_bundle_id=plan.lc_bundle_id, lc_path=plan.lc_path,
            on_watching=lambda: out.step("watch", "start"))
    except livecontainer.NoProcess:
        raise diagnose.error("lc-no-process", **facts) from None
    except livecontainer.SeveralProcesses:
        raise diagnose.error("lc-several-processes", **facts) from None
    out.step("watch", "end")
    return pid, "liveprocess"


def duration(seconds: float) -> str:
    """`--jit-wait` as people say it: "30 seconds", "5 minutes", "1 hour";
    seconds for anything that isn't a whole minute (never "0.5 minutes")."""
    n = round(seconds)
    if n < 1:
        return "less than a second"
    for size, unit in ((3600, "hour"), (60, "minute"), (1, "second")):
        if n % size == 0:
            count = n // size
            return f"{count} {unit}{'' if count == 1 else 's'}"
    raise AssertionError("unreachable: every whole number is whole seconds")


class _Hooks:
    """The loop's news, passed to the output and counted for `jit-end`."""

    def __init__(self, out: Output, rec: Result, facts: dict[str, Any]) -> None:
        self.out, self.rec, self.facts = out, rec, facts

    def asked(self) -> None:
        self.rec.asked = True

    def request(self, kind: str, address: int | None, size: int | None, ok: bool) -> None:
        self.rec.requests += 1
        if ok and kind in ("prepare", "legacy") and size:
            self.rec.regions += 1
            self.rec.prepared_bytes += size
        self.out.request(kind, address, size, ok)

    def region(self, address: int, size: int, pages: int, pages_done: int, seconds: float) -> None:
        self.out.region(address, size, pages, pages_done, seconds)

    def waiting(self) -> None:
        self.out.waiting()

    def warn(self, key: str, **facts: object) -> None:
        self.out.warn(diagnose.warning(key, **{**self.facts, **facts}))


class RsdDevice:
    """The real device: pymobiledevice3's no-root userspace tunnel (spec §5.1).

    Opened through `device_session.open_lockdown`, so a device that hasn't
    trusted this Mac gets the Trust prompt with its time limit, rather than
    pymobiledevice3's silent wait for ever. No RemotePairing fallback: 2.5 is
    USB only. One DVT channel serves every launch, kill and process list.

    The personalized disk image is mounted over a lockdown session of
    Graft's own, the way phone test T2's `mounter auto-mount` did; only the
    iOS 27 cryptex needs the tunnel (untested until T9).
    """

    def __init__(self, udid: str, *, name: str, ios_version: str | None, state_dir: Path) -> None:
        self.udid, self.name, self.ios_version, self.state_dir = udid, name, ios_version, state_dir
        self._tunnel: Any = None
        self._rsd: Any = None
        self._debugger: Any = None
        self._dvt: Any = None
        self._lockdown: Any = None
        self._stack = contextlib.AsyncExitStack()

    async def open(self) -> None:
        from pymobiledevice3.remote.tunnel_service import CoreDeviceTunnelProxy
        from pymobiledevice3.remote.userspace_tunnel import TunnelProvider, UserspaceRsdTunnel

        async def provider() -> Any:
            lockdown = await device_session.open_lockdown(self.udid)
            try:
                return TunnelProvider(service=await CoreDeviceTunnelProxy.create(lockdown),
                                      lockdown=lockdown)
            except BaseException:
                with contextlib.suppress(Exception):
                    await lockdown.close()
                raise

        self._tunnel = UserspaceRsdTunnel(provider_factory=provider)
        self._rsd = await self._tunnel.aopen()

    async def _lockdown_session(self) -> Any:
        if self._lockdown is None:
            self._lockdown = await device_session.open_lockdown(self.udid)
            self._stack.push_async_callback(self._lockdown.close)
        return self._lockdown

    async def ddi_mounted(self) -> bool:
        from . import ddi

        return await ddi.mounted(await self._lockdown_session())

    async def mount_ddi(self, progress: Callable[..., None]) -> None:
        from . import ddi

        await ddi.mount(lockdown=await self._lockdown_session(), rsd=self._rsd, udid=self.udid,
                        device=self.name, ios_version=self.ios_version, state_dir=self.state_dir,
                        progress=progress)

    async def _channel(self) -> Any:
        if self._dvt is None:
            from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider

            self._dvt = await self._stack.enter_async_context(DvtProvider(self._rsd))
        return self._dvt

    async def launch_suspended(self, bundle_id: str) -> int:
        from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl

        async with ProcessControl(await self._channel()) as control:
            return await control.launch(bundle_id, start_suspended=True, kill_existing=True)

    async def kill(self, pid: int) -> None:
        from pymobiledevice3.services.dvt.instruments.process_control import ProcessControl

        async with ProcessControl(await self._channel()) as control:
            await control.kill(pid)

    async def processes(self) -> list[dict[str, Any]]:
        from pymobiledevice3.services.dvt.instruments.device_info import DeviceInfo

        async with DeviceInfo(await self._channel()) as info:
            return await info.proclist()

    async def debugger(self) -> Any:
        self._debugger = await self._rsd.start_lockdown_developer_service(DEBUGPROXY)
        return self._debugger

    async def remove_ddi(self) -> None:
        from . import ddi

        await ddi.remove(self._rsd, udid=self.udid, state_dir=self.state_dir)

    async def close(self) -> None:
        """The DVT channel and the lockdown session, then the tunnel. (The
        debugger is the session's to close, through its `Rsp`.)"""
        with contextlib.suppress(Exception):
            await self._stack.aclose()
        if self._tunnel is not None:
            await self._tunnel.aclose()


async def set_up_disk_image(device: Device, out: Output, *, udid: str, name: str) -> str:
    """`--jit-prepare`: the tunnel and the image alone. "already" or "mounted-now"."""
    facts = {"device": name, "udid": udid}
    teardown = device_session.Teardown()
    try:
        out.step("connect", "start")
        await _within(device.open(), TUNNEL_SECONDS, diagnose.TUNNEL, "tunnel-failed", facts)
        out.step("connect", "end")
        return "mounted-now" if await _disk_image(device, out, facts) else "already"
    finally:
        await teardown(device.close())


async def take_off_disk_image(device: Any, out: Output, *, udid: str, name: str) -> None:
    """`--jit-remove-ddi`: the tunnel, and the image's removal."""
    facts = {"device": name, "udid": udid}
    teardown = device_session.Teardown()
    try:
        out.step("connect", "start")
        await _within(device.open(), TUNNEL_SECONDS, diagnose.TUNNEL, "tunnel-failed", facts)
        out.step("connect", "end")
        await _within(device.remove_ddi(), DVT_SECONDS, diagnose.DDI, "ddi-mount-failed", facts)
    finally:
        await teardown(device.close())
