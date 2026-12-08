"""The four Open with JIT verbs (spec §4): `--jit-check` (read only),
`--jit-prepare`, `--jit` and `--jit-remove-ddi`.

`cli.py` hands each its options and an `Out`. Everything Graft says goes
through `Out`: an event under --json, a line in Terminal; warnings through
`cli._warn` (a `log` event and stderr). Facts come from `readiness`; the
device is changed only by `session`.
"""

from __future__ import annotations

import contextlib
import fcntl
import math
import os
import re
import signal
import subprocess
import threading
import time
from collections.abc import Callable
from pathlib import Path
from typing import Any

from .. import developer_mode, device_session, devices_seen
from ..config import Config
from ..errors import ConfigError, DeveloperModeOffError, GraftError, Stopped
from . import ddi, diagnose, readiness
from . import session as session_mod

PROTOCOLS = ("auto", "attach", "wait")


class Out:
    """Where a verb speaks: each event under --json (a `JsonEmitter`), else
    its line in Terminal; warnings through `cli._warn` (a `log` event and
    stderr). One method per event, each naming its event literally, so the
    registry scan (tests/test_cli_describe.py) reads every one."""

    def __init__(self, emitter: Any = None, say: Callable[[str], None] | None = None,
                 warn: Callable[[str], None] | None = None) -> None:
        self._emitter = emitter
        self._say = say or (lambda _line: None)
        self._warn = warn or (lambda _message: None)

    def _terminal(self, line: str | None) -> None:
        for part in (line or "").splitlines():
            self._say(part)

    def check(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-check", **fields)
        else:
            self._terminal(line)

    def step(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-step", **fields)
        else:
            self._terminal(line)

    def attached(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-attached", **fields)
        else:
            self._terminal(line)

    def waiting(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-waiting", **fields)
        else:
            self._terminal(line)

    def request(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-request", **fields)
        else:
            self._terminal(line)

    def region(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-region", **fields)
        else:
            self._terminal(line)

    def stopping(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-stopping", **fields)
        else:
            self._terminal(line)

    def end(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-end", **fields)
        else:
            self._terminal(line)

    def prepared(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-prepared", **fields)
        else:
            self._terminal(line)

    def ddi_removed(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-ddi-removed", **fields)
        else:
            self._terminal(line)

    def plan(self, line: str | None, **fields: Any) -> None:
        if self._emitter is not None:
            self._emitter.emit("jit-plan", **fields)
        else:
            self._terminal(line)

    def warn(self, text: str) -> None:
        self._warn(text)


#: The refusal of a paired Apple TV's UDID as `--device` (2.6), a usage
#: error, as `--bundle-id com.apple.*` is: Open with JIT opens an app on an
#: iPhone or iPad on the cable.
NOT_FOR_APPLE_TV = "Open with JIT is for an iPhone or iPad."


def _resolve(cfg: Config, device: str | None, *, strict: bool) -> tuple[str | None, str | None, str | None]:
    """(udid, name, transport). `strict` (a verb that changes the device)
    lets "not connected" and "several connected" raise; a check reports an
    unreachable device instead, but still refuses to guess among several.
    A paired Apple TV is refused first, in Open with JIT's words:
    `resolve_target`'s own refusal of one is about building an app."""
    from .. import installer
    from ..errors import DeviceNotConnectedError, NoDeviceConnectedError

    if device and installer._paired_tv(device) is not None:
        raise ConfigError(NOT_FOR_APPLE_TV)
    try:
        target = installer.resolve_target(cfg, None, device)
    except (DeviceNotConnectedError, NoDeviceConnectedError):
        if strict:
            raise
        udid = device or cfg.default_device_udid
        return udid, devices_seen.name_of(cfg.state_dir, udid) if udid else None, None
    return target.udid, target.name, target.transport


def _display(app: Any) -> str:
    return app.cyan.display_name or app.name


def _archive(cfg: Config, app: str, udid: str | None) -> Path | None:
    from ..build_log import BuildLog

    db = cfg.state_dir / "log.sqlite"
    if udid is None or not db.exists():
        return None
    log = BuildLog(db)
    row = log.latest_delivery(app, udid=udid)
    return log.archive_of(app, row["ipa_sha256"]) if row is not None else None


def _delivered_lc(cfg: Config, app: str, udid: str | None) -> str | None:
    """The LiveContainer Graft delivered `app` to on `udid`."""
    from ..build_log import BuildLog

    db = cfg.state_dir / "log.sqlite"
    if udid is None or not db.exists():
        return None
    row = BuildLog(db).latest_delivery(app, udid=udid)
    return row["lc_bundle_id"] if row is not None else None


def _target(cfg: Config, *, app_name: str | None, bundle_id: str | None, livecontainer: bool,
            lc_bundle_id: str | None, udid: str | None) -> readiness.Target | None:
    from .. import cyan_runner

    if app_name:
        app = cfg.get_app(app_name)
        archive = _archive(cfg, app.name, udid)
        if app.delivery == "livecontainer":
            pin = lc_bundle_id or _delivered_lc(cfg, app.name, udid) or app.lc_bundle_id
            return readiness.Target(app.name, _display(app), None, "livecontainer", None, archive, pin)
        # The id the device has it under: a `-b` in `cyan.extra_args` wins
        # over Graft's own, as it does for the build (`cli.py`'s `is_installed`).
        return readiness.Target(app.name, _display(app), cyan_runner.renamed_bundle_id(app),
                                "sideload", developer_mode.needed(cfg, app), archive)
    if bundle_id:
        return readiness.Target(None, bundle_id, bundle_id, None)
    if livecontainer:
        return readiness.Target(None, "the app", None, "livecontainer", lc_pin=lc_bundle_id)
    return None


def _read(cfg: Config, udid: str | None, name: str | None, target: readiness.Target | None, *,
          pair: bool) -> readiness.DeviceFacts:
    if udid is None:
        return readiness.DeviceFacts(udid="")
    facts = readiness.read_device(
        udid, [target.bundle_id] if target and target.bundle_id else [],
        livecontainers=bool(target and target.delivery == "livecontainer"), pair=pair)
    facts.name = facts.name or name
    return facts


def _check(cfg: Config, facts: readiness.DeviceFacts, target: readiness.Target | None) -> readiness.JitCheck:
    return readiness.check(facts, target, state_dir=cfg.state_dir, cache_dir=cfg.cache_dir,
                           team=cfg.team_id, free_account=cfg.free_account)


def _check_lines(result: readiness.JitCheck) -> str:
    lines = [result.facts.name or result.facts.udid or "no device"]
    for row in result.checks:
        mark = "OK  " if row.ok else ("FAIL" if row.blocking else "note")
        lines.append(f"  {mark} {row.label}: {row.detail}")
        if row.cli_fix or row.fix:
            lines.append(f"        {row.cli_fix or row.fix}")
    lines.append(result.summary)
    return "\n".join(lines)


def check(cfg: Config, *, device: str | None, app_name: str | None, bundle_id: str | None,
          livecontainer: bool, lc_bundle_id: str | None, out: Out) -> readiness.JitCheck:
    """`--jit-check`: one `jit-check`, always. Lockdown and InstallationProxy
    reads only: no tunnel, no mount, no Trust prompt."""
    udid, name, _transport = _resolve(cfg, device, strict=False)
    target = _target(cfg, app_name=app_name, bundle_id=bundle_id, livecontainer=livecontainer,
                     lc_bundle_id=lc_bundle_id, udid=udid)
    result = _check(cfg, _read(cfg, udid, name, target, pair=False), target)
    out.check(_check_lines(result), **result.event())
    return result


def _device(udid: str, name: str, ios_version: str | None, state_dir: Path) -> Any:
    """The real device side; a test replaces this."""
    return session_mod.RsdDevice(udid, name=name, ios_version=ios_version, state_dir=state_dir)


def _usb(cfg: Config, device: str | None) -> tuple[str, str]:
    """(udid, name) of a device on the cable, or the refusal."""
    udid, name, transport = _resolve(cfg, device, strict=True)
    assert udid is not None
    shown = name or devices_seen.label(cfg.state_dir, udid)
    if transport != "usb":
        raise diagnose.error("needs-usb", device=shown)
    return udid, shown


#: What holds a device's JIT lock, as `busy` says it to the next run.
_HOLDING = {
    "open": "opening an app with JIT on {device}",
    "prepare": "setting up the developer disk image on {device}",
    "remove": "removing the developer disk image from {device}",
}


@contextlib.contextmanager
def _one_session(cfg: Config, udid: str, words: dict[str, Any], doing: str = "open"):
    """One JIT session per device, shaped like the dump's lock: `flock`, so
    it dies with the process that holds it. The holder writes its pid and
    what it's doing (`_HOLDING`), so a second run's `busy` says which.
    Opened without truncating: "w" emptied the holder's words before the
    second run tried the lock."""
    key = udid if re.fullmatch(r"[A-Za-z0-9-]+", udid) else "unnamed"
    path = cfg.cache_dir / ".locks" / f"jit-{key}.lock"
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a+") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            handle.seek(0)
            held = handle.read(64).split()
            holding = _HOLDING.get(held[1] if len(held) > 1 else "", _HOLDING["open"])
            device = words.get("device") or "the iPhone or iPad"
            raise diagnose.error("busy", holding=holding.format(device=device), **words) from None
        handle.seek(0)
        handle.truncate()
        handle.write(f"{os.getpid()} {doing}")
        handle.flush()
        yield


def prepare(cfg: Config, *, device: str | None, out: Out) -> None:
    """`--jit-prepare`: set the disk image up now. With Developer Mode off,
    reveal its switch and return the steps (exit 3). One per device, with
    `--jit` and `--jit-remove-ddi` (`_one_session`), taken before anything
    reaches the device."""
    udid, shown = _usb(cfg, device)
    with _one_session(cfg, udid, {"device": shown, "udid": udid}, "prepare"):
        try:
            developer_mode.require_on(cfg.state_dir, udid, reveal=True, warn=out.warn)
        except DeveloperModeOffError as e:
            out.prepared(f"{e.message}. {e.hint}", udid=udid, ddi="failed",
                         developer_mode=False, steps=[e.hint] if e.hint else [])
            raise
        facts = _read(cfg, udid, shown, None, pair=True)
        dev = _device(udid, shown, facts.ios_version, cfg.state_dir)
        said = device_session.run(session_mod.set_up_disk_image(dev, _SessionOut(out, "the app"),
                                                                udid=udid, name=shown), ctrl_c=True)
    line = {"already": "The developer disk image was already set up.",
            "mounted-now": "The developer disk image is set up."}[said]
    out.prepared(line, udid=udid, ddi=said, developer_mode=True, steps=[])


#: Why Remove leaves an image on iOS 27 that isn't known to be Graft's: the
#: device reports nothing that tells one mount from another there, so "Graft
#: didn't set it up" may be untrue (`ddi.is_graft_s`).
CANT_TELL = ("Graft can't tell whether the developer disk image on this device is the one it set up: "
             "{why}, so Graft leaves it")


def remove_ddi(cfg: Config, *, device: str | None, out: Out) -> None:
    """`--jit-remove-ddi`: only the image Graft set up there (`ddi_ours`:
    its record and what the device reports for the image agree), only on a
    device a restart doesn't clear it from, and never during a JIT session
    on that device: the lock comes before the read, which may ask for Trust.
    Its removal (`ddi.remove`) forgets Graft's record."""
    udid, shown = _usb(cfg, device)
    with _one_session(cfg, udid, {"device": shown, "udid": udid}, "remove"):
        facts = _read(cfg, udid, shown, None, pair=True)
        result = _check(cfg, facts, None)
        reason = None
        unread = next((r for r in result.checks if r.key == "reachable"), None)
        if unread is not None:  # an unread iOS isn't "a restart takes it off"
            reason = f"Graft couldn't read this device ({unread.detail}). {unread.fix}"
        elif facts.ddi_mounted is False:
            reason = "No developer disk image is set up on this device"
        elif ddi.persists(facts.ios_version) == "until-restart":
            reason = "This device takes the developer disk image off when it restarts"
        elif not result.ddi_ours:
            reason = CANT_TELL.format(why="it has no record of setting one up here"
                                      if ddi.mounted_by_graft(cfg.state_dir, udid) is None
                                      else "the device doesn't report the version Graft set up")
        if reason is not None:
            out.ddi_removed(reason, udid=udid, removed=False, reason=reason)
            return
        dev = _device(udid, shown, facts.ios_version, cfg.state_dir)
        device_session.run(session_mod.take_off_disk_image(dev, _SessionOut(out, "the app"),
                                                           udid=udid, name=shown), ctrl_c=True)
    out.ddi_removed("Removed the developer disk image.", udid=udid, removed=True, reason=None)


_STEP_LINES = {
    ("connect", "start"): "Connecting…",
    ("launch", "start"): "Opening {app}…",
    ("watch", "start"): "Watching for {app} to start in LiveContainer…",
    ("attach", "start"): "Turning on JIT…",
}
_DDI_LINES = {
    "download": "Downloading the developer disk image…",
    "approve": "Asking Apple to approve the developer disk image…",
    "mount": "Setting up the developer disk image…",
}


class _SessionOut:
    """The session's `Output`, as events and Terminal lines."""

    def __init__(self, out: Out, app: str) -> None:
        self.out, self.app = out, app

    def step(self, step: str, status: str, detail: str | None = None, **extra: Any) -> None:
        fields: dict[str, Any] = {"step": step, "status": status, "detail": detail}
        line = _STEP_LINES.get((step, status), "").format(app=self.app) or None
        if step == "ddi":
            fields.update(phase=extra.get("phase"), bytes=extra.get("bytes"),
                          total_bytes=extra.get("total_bytes"))
            line = _DDI_LINES.get(extra.get("phase") or "") if status == "start" else None
        self.out.step(line, **fields)

    def attached(self, pid: int, process: str, mode: str, txm: bool | None) -> None:
        self.out.attached(None, pid=pid, process=process, mode=mode, txm=txm)

    def waiting(self) -> None:
        self.out.waiting(f"Waiting for {self.app} to ask for JIT. Keep the device connected; "
                         "Ctrl-C lets go.", **{"for": "request"})

    def request(self, kind: str, address: int | None, size: int | None, ok: bool) -> None:
        from .protocol import size_text

        line = f"{self.app} asked for {size_text(size)} of JIT memory" if size and ok else None
        self.out.request(line, kind=kind, address=address, size=size, ok=ok)

    def region(self, address: int, size: int, pages: int, pages_done: int, seconds: float) -> None:
        self.out.region(None, address=address, size=size, pages=pages, pages_done=pages_done,
                        seconds=round(seconds, 2))

    def stopping(self, waiting_for_request: bool) -> None:
        self.out.stopping("Letting go…", waiting_for_request=waiting_for_request)

    def warn(self, text: str) -> None:
        self.out.warn(text)


#: The link watcher a session runs (`link.gone_from_usb`); a test replaces it.
_gone = None
#: How often a waiting `--jit` checks that what started it is still there.
ORPHAN_POLL_SECONDS = 1.0


def _parent_pid() -> int:
    return os.getppid()


def _stop_self() -> None:
    os.kill(os.getpid(), signal.SIGTERM)


@contextlib.contextmanager
def _orphan_watch(on: bool):
    """A waiting `--jit` whose starter is gone (Graft.app killed, so no Stop
    will ever come) stops itself, as a Stop: its parent changes, to launchd,
    when the parent dies (release review)."""
    if not on:
        yield
        return
    parent = _parent_pid()
    done = threading.Event()

    def watch() -> None:
        while not done.wait(ORPHAN_POLL_SECONDS):
            if _parent_pid() != parent:
                _stop_self()
                return

    threading.Thread(target=watch, name="graft-jit-orphan", daemon=True).start()
    try:
        yield
    finally:
        done.set()


def _spawn_caffeinate() -> Any:
    """Keep this Mac from idle sleep until this process ends (spec §5.6):
    no prompt, no root, and `-w` ends it with graft, however graft ends.
    Its environment is `child_env`'s, as every child's is (`test_child_env`)."""
    from ..child_env import child_env

    return subprocess.Popen(["/usr/bin/caffeinate", "-i", "-w", str(os.getpid())],
                            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, env=child_env())


@contextlib.contextmanager
def _awake(on: bool):
    child = None
    if on:
        with contextlib.suppress(OSError):
            child = _spawn_caffeinate()
    try:
        yield
    finally:
        if child is not None:
            with contextlib.suppress(Exception):
                child.terminate()
                child.wait(timeout=2)


#: A dry run never pairs, so a device that hasn't trusted this Mac can't be
#: asked from one.
DRY_RUN_TRUST_HINT = ("A dry run doesn't ask it to trust this Mac. Unlock it, and run without "
                      "--dry-run, which asks; then try again.")


def _refuse(result: readiness.JitCheck, words: dict[str, Any], *, dry_run: bool = False) -> None:
    """The first blocking check, as its own error."""
    from ..lc_runner import LiveContainerError

    lc = bool(result.target and result.target.delivery == "livecontainer")
    for row in result.checks:
        if row.ok or not row.blocking:
            continue
        if row.key == "usb":
            raise diagnose.error("needs-usb", **words)
        if row.key == "reachable":  # listed, but its lockdown read failed (J2)
            if result.facts.unread == "slow":
                raise diagnose.error("tunnel-failed", reason=row.detail, **words)
            trust = dry_run and result.facts.unread != "locked"
            raise diagnose.error("not-paired", hint=DRY_RUN_TRUST_HINT if trust else row.fix, **words)
        if row.key == "ios":
            raise diagnose.error("ios-too-old", **{**words, "version": result.facts.ios_version or "?"})
        if row.key == "developer-mode":
            raise DeveloperModeOffError(f"Developer Mode is off on {words['device']}", hint=row.fix)
        if row.key == "app-installed":
            raise diagnose.error("app-not-installed", **words)
        if row.key == "livecontainer":
            raise LiveContainerError(row.detail, hint=row.fix)
        if row.key == "get-task-allow":
            raise diagnose.error(diagnose.for_route("no-get-task-allow", livecontainer=lc), **words)
    if not result.facts.reachable:
        raise diagnose.error("tunnel-failed", **words)


def _end(out: Out, context: dict[str, Any], record: session_mod.Result, started: float, *,
         stopped: bool = False, error: GraftError | None = None) -> None:
    ok = record.ok and error is None and not stopped
    line = "Stopped." if stopped else None
    if ok:
        # An app that asked but got no memory (a refused or failed region)
        # hasn't been told JIT is on (release review).
        line = (f"Graft let go when {context['shown']} asked; it didn't get JIT memory."
                if record.mode == "wait" and record.regions == 0
                else f"JIT is on for {context['shown']}.")
    out.end(
        line,
        app=context.get("app"), bundle_id=context.get("bundle_id"), udid=context.get("udid"),
        device_name=context.get("device_name"), ok=ok, stopped=stopped, txm=record.txm,
        mode=record.mode, asked=record.asked, regions=record.regions,
        prepared_bytes=record.prepared_bytes, let_go_by=record.let_go_by,
        elapsed_seconds=round(time.monotonic() - started, 1),
        error=error.message if error else None, hint=error.hint if error else None,
        failure=getattr(error, "failure", None), next_step=getattr(error, "next_step", None),
    )


def open_with_jit(
    cfg: Config, *, device: str | None, app_name: str | None, bundle_id: str | None,
    livecontainer: bool, lc_bundle_id: str | None, protocol: str, wait: float | None,
    dry_run: bool, out: Out,
) -> None:
    """`--jit`: exactly one `jit-end`, last, on every way out but `--dry-run`
    (which emits only `jit-plan`). Raises what it ended with: a `JitError`
    (23), `DeveloperModeOffError` (3), a LiveContainer error (21), several
    devices (22), or the Stop."""
    if sum(map(bool, (app_name, bundle_id, livecontainer))) != 1:
        raise ConfigError("--jit needs one of --app NAME, --bundle-id ID or --livecontainer")
    if protocol not in PROTOCOLS:
        raise ConfigError(f"--jit-protocol takes {', '.join(PROTOCOLS)}, not {protocol!r}")
    if wait is not None and not (math.isfinite(wait) and wait > 0):  # nan passes "<= 0"
        raise ConfigError("--jit-wait takes a number of seconds above 0")
    if bundle_id and bundle_id.casefold().startswith("com.apple."):
        # A part of iOS: the launch closes and relaunches it until debugserver
        # refuses (release review). Graft opens apps the person installed.
        raise ConfigError(f"--bundle-id {bundle_id} is a part of iOS (com.apple.*); Graft opens only "
                          "apps you installed with JIT")
    record = session_mod.Result()
    started = time.monotonic()
    context: dict[str, Any] = {"shown": app_name or bundle_id or "the app"}
    try:
        udid, name, transport = _resolve(cfg, device, strict=True)
        assert udid is not None
        shown = name or devices_seen.label(cfg.state_dir, udid)
        target = _target(cfg, app_name=app_name, bundle_id=bundle_id, livecontainer=livecontainer,
                         lc_bundle_id=lc_bundle_id, udid=udid)
        assert target is not None
        context.update(app=target.name or target.bundle_id, bundle_id=target.bundle_id, udid=udid,
                       device_name=name, shown=target.display)
        words = {"device": shown, "app": target.display, "udid": udid, "name": target.name or "app"}
        if transport != "usb":
            raise diagnose.error("needs-usb", **words)
        # The lock before anything reaches the device: a second run is busy
        # before it asks for Trust or reveals Developer Mode's switch. A dry
        # run changes nothing, so it neither pairs nor waits for the lock
        # (release review).
        with contextlib.nullcontext() if dry_run else _one_session(cfg, udid, words):
            facts = _read(cfg, udid, name, target, pair=not dry_run)
            if not dry_run:
                developer_mode.require_on(cfg.state_dir, udid, reveal=True, warn=out.warn)
            result = _check(cfg, facts, target)
            _refuse(result, words, dry_run=dry_run)
            if readiness.ios_untested(facts.ios_version):
                out.warn(diagnose.warning("ios-untested", version=(facts.ios_version or "").split(".")[0]))
            attach_now = protocol == "attach" or (protocol == "auto" and result.txm is False)
            plan = session_mod.Plan(
                udid=udid, device=shown, app=target.display, bundle_id=target.bundle_id,
                livecontainer=target.delivery == "livecontainer", lc_bundle_id=result.lc_bundle_id,
                lc_path=result.lc_path, mode="attach" if attach_now else "wait", txm=result.txm,
                wait_seconds=wait, universal_tested=readiness.PROTOCOL_TESTED["universal"])
            if dry_run:
                route = "watch-liveprocess" if plan.livecontainer else "launch"
                disk = None if facts.ddi_mounted is None else (
                    "mounted" if facts.ddi_mounted else "would-mount")
                out.plan(f"Would {route.replace('-', ' ')} {target.display} on {shown} ({plan.mode}); "
                         f"disk image: {disk or 'unknown'}.",
                         udid=udid, device_name=name, app=context["app"], bundle_id=target.bundle_id,
                         route=route, ddi=disk, mode=plan.mode, txm=plan.txm)
                return
            with _awake(plan.mode == "wait"), _orphan_watch(plan.mode == "wait"):
                dev = _device(udid, shown, facts.ios_version, cfg.state_dir)
                device_session.run(session_mod.open_with_jit(plan, dev, _SessionOut(out, target.display),
                                                             record=record, gone=_gone), ctrl_c=True)
    except (Stopped, KeyboardInterrupt):
        _end(out, context, record, started, stopped=True)
        raise
    except GraftError as e:
        _end(out, context, record, started, error=e)
        raise
    except Exception as e:  # a bug: still exactly one jit-end, then the traceback
        with contextlib.suppress(Exception):
            _end(out, context, record, started, error=diagnose.error(
                "loop-failed", app=context["shown"], reason=f"{type(e).__name__}: {e}"))
        raise
    if record.ok and record.asked and target.name:
        readiness.remember_success(cfg.state_dir, udid, target.name)
    _end(out, context, record, started)
