"""One dump, start to end: the per-device lock, which backend opens, and the
one fallback to the other.

One command instead of a conversation. Before this, a dump that came back
partly encrypted ended in an error naming the flag or the backend to try next,
and the user re-ran it by hand. Every one of those decisions is mechanical, so
the dump makes them, and says so (`Narration.decided`).
"""

from __future__ import annotations

import contextlib
import fcntl
import os
import re
import shutil
import stat
import tempfile
import time
from collections.abc import Callable
from pathlib import Path

from . import backends, diagnose, result
from .base import (
    FRIDA,
    AppWillNotRunError,
    DecryptError,
    DumpInProgressError,
    Narration,
    StillEncryptedError,
)

#: The temp folder a sweep looks in. None: the user's own (`tempfile.
#: gettempdir()`, where the dump's `mkdtemp` calls made them), read when it
#: runs. The test suite points it at a scratch folder for every test.
TEMP_ROOT: Path | None = None

#: A dump's temp folders, and no other names: `result.dump_and_stage`'s
#: `graft-decrypt-` and frida-ios-dump's `graft-fid-` (`private_tmp`), each
#: with `mkdtemp`'s eight random characters.
TEMP_NAME = re.compile(r"(?:graft-decrypt-|graft-fid-)[a-z0-9_]{8}")

#: How long nothing in one must have changed before it counts as left
#: behind: `remove_data.STALE_SECONDS`, far past any dump still running,
#: which prints as it goes or is ended within `base.STALL_SECONDS`, but for
#: dump.py's zip after its "Generating" line, minutes even for a large app.
STALE_TEMP_SECONDS = 60 * 60


def _changed_since(folder: str, cutoff: float) -> bool:
    """Whether `folder` or anything under it changed after `cutoff`: a dump
    writes deep in its folder (`Payload/<app>.app/…`), which changes none of
    the folders above. Links are looked at, never followed. A folder that
    can't be read counts as changed, so it is left alone."""
    try:
        if os.lstat(folder).st_mtime >= cutoff:
            return True
        for top, dirs, files in os.walk(folder, onerror=_raise):
            for name in dirs + files:
                if os.lstat(os.path.join(top, name)).st_mtime >= cutoff:
                    return True
    except OSError:
        return True
    return False


def _raise(error: OSError) -> None:
    raise error


def sweep_stale_temp(root: Path | None = None, *, older_than: float = STALE_TEMP_SECONDS) -> list[Path]:
    """Remove the temp folders a killed dump left (`TEMP_NAME`) in the user's
    temp folder, and return them.

    A dump removes its own however it ends, a Stop and a stall included,
    but not on a SIGKILL: the app's Force Stop, a force-quit, a crash. What
    was left can be a whole decrypted app. Only this user's folders, named
    as a dump names them, directly in the temp folder, untouched for
    `older_than`; a link is never followed, nor removed. Run as each dump
    starts (`dump`). Never raises.
    """
    if root is None:
        root = TEMP_ROOT if TEMP_ROOT is not None else Path(tempfile.gettempdir())
    cutoff = time.time() - older_than
    removed: list[Path] = []
    try:
        entries = list(os.scandir(root))
    except OSError:
        return removed
    for entry in entries:
        try:
            if not TEMP_NAME.fullmatch(entry.name):
                continue
            info = entry.stat(follow_symlinks=False)
            if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid():
                continue
            if _changed_since(entry.path, cutoff):
                continue
            shutil.rmtree(entry.path, ignore_errors=True)
            if not os.path.lexists(entry.path):
                removed.append(Path(entry.path))
        except OSError:
            continue
    return removed


@contextlib.contextmanager
def device_dump_lock(lock_path: Path, udid: str | None):
    """Hold `lock_path` for the length of a dump, or refuse to start.

    One dump per device, because the device enforces it whether we do or not: a
    dump launches its app to the *foreground*, and a phone has one foreground.
    Two at once was tested: the second app took the screen, the first dump hung
    waiting for an attach that could no longer work, and the second fell through
    to bagbak and timed out. Two failures and three minutes, from two commands
    that each looked reasonable.

    `flock`, so the lock dies with the process that holds it. A stale lock file
    after a crash or a kill would be worse than no lock: nothing would run until
    someone found the file.
    """
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    handle = lock_path.open("w")
    try:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise DumpInProgressError(
                f"another dump is already running for {udid or 'this device'}",
                hint="a dump puts its app on screen, and the device has one screen — "
                "so they cannot overlap. Wait for the first to finish, or stop it.",
            ) from None
        handle.write(str(os.getpid()))
        handle.flush()
        yield
    finally:
        handle.close()


def device_for(udid: str | None) -> str | None:
    """The device a dump works on: `udid` when one is named, else the one both
    backends reach with none named, which is frida's USB device. So the first
    device on USB that usbmux lists, else the first device at all, else None.

    The readiness check, the dump, and the lock's name all ask this, so they
    can't name different devices: the check once examined an iPad on Wi-Fi
    while a dump would have gone to the iPhone on USB beside it. usbmuxd that
    can't be asked is no device here (`list_connected_devices_with_transport`),
    not an error, and a dump with none fails for its own better reason.
    """
    if udid:
        return udid
    from ..preflight import list_connected_devices_with_transport

    connected = list_connected_devices_with_transport()
    on_usb = [u for u, transport in connected if transport == "usb"]
    return (on_usb or [u for u, _ in connected] or [None])[0]


def lock_key(udid: str | None) -> str:
    """The filename the one-dump-per-device lock lives under.

    Resolved rather than defaulted. `udid or "default"` let the same phone be
    locked under two names (a terminal with no configured default took
    `default.lock` while the GUI, which always sends `--device`, took
    `<udid>.lock`), so both dumps ran and reproduced exactly the collision the
    lock exists to prevent. `device_for` names the device a dump with no
    `--device` will actually reach, which is the same one.

    `unnamed` only when nothing is connected, and a dump with no device is about
    to fail for a better-explained reason than this.
    """
    return device_for(udid) or "unnamed"


def plan(udid: str | None) -> list[str]:
    """The backends to dump with, in order: the readiness check's usable ones.

    The first opens the dump and the second, if any, is the only fallback, so
    the card, the summary, the opening backend and the fallback all say the
    same thing. Asking costs about two seconds against a dump measured in tens.
    With none usable, the ones the check couldn't rule out (`certain`) are
    still tried, as they were before there was a check: bagbak 4.x reaches the
    phone's sshd through frida, where the check's SSH goes through usbmux.
    Only when the check knows nothing can run does the dump not start; its
    summary says why.

    When the check can't answer at all, the installed backends in today's
    order (no frida-server major is known); with none installed, frida-ios-dump,
    whose own error says how to set it up.
    """
    from .. import decrypt_ready

    try:
        report = decrypt_ready.check(udid)
    except Exception:
        # A preference query: what stopped the check answering is something the
        # dump is about to report properly.
        return backends.ordered(backends.available()) or [FRIDA]
    if report.usable_backends:
        return report.usable_backends
    unverified = backends.ordered(
        [b.name for b in report.backends if not b.usable and not b.certain],
        frida_major=report.frida_server_major,
    )
    if unverified:
        return unverified
    raise DecryptError("no dump tool can run on this device right now", hint=report.summary)


def next_backend(
    error: DecryptError, backend: str, tried: set[str], candidates: list[str],
) -> tuple[str, str] | None:
    """The backend to try after `error`, and why, or None to report it.

    Once, to the other of the `candidates`, when the failure's rule says it can
    get past it (`diagnose`, a rule's scope). A failure no rule recognizes counts
    as the tool's own, since the other tool may well succeed.

    Extensions left encrypted are not worth another dump: the dump that found
    them already dropped them and staged the rest. An encrypted *main binary* is
    the opposite: the run came back incomplete, and the other tool may succeed.
    """
    still = error if isinstance(error, StillEncryptedError) else None
    if still and still.extensions_only:
        return None
    if isinstance(error, AppWillNotRunError):
        scope = diagnose.DEVICE
    else:
        scope = diagnose.rule(error.failure).scope if error.failure else diagnose.TOOL
    if scope == diagnose.DEVICE:
        return None
    other = backends.other(backend)
    if other in tried or other not in candidates:
        return None
    if scope == diagnose.SSH and backends.get(other).pulls_over_ssh():
        return None
    reason = "the main binary came back still encrypted" if still else error.message
    return other, f"{reason} — trying {other}"


def dump(
    cache_dir: Path, bundle_id: str, *, udid: str | None, backend: str | None = None,
    strip: bool | None = None, talk: Narration | None = None,
    on_staged: Callable[[str, str], None] | None = None,
) -> None:
    """Dump `bundle_id` from `udid` and stage it in `cache_dir`, falling back once.

    `backend` forces one (`--decrypt-backend`), with no fallback: a named
    backend is an answer, not a hint. None follows the readiness check (`plan`).
    `strip` only has to say *no*: dropping extensions no tool can decrypt is
    what "as decrypted as it gets" means for an app that has one, and it happens
    inside the dump that found them. `False` is for the user who would rather
    have nothing than a partial app. The result is always marked and reported.
    `on_staged` is `result.dump_and_stage`'s, for the dump that succeeded.
    """
    talk = talk or Narration()
    key = lock_key(udid)
    # It names the lock file, and is `-D`'s and `-u`'s value.
    result.refuse_unsafe_name("the device id", key, argument=True)
    with device_dump_lock(cache_dir / ".locks" / f"{key}.lock", udid):
        # What a killed dump left in the temp folder, before this one adds its own.
        sweep_stale_temp()
        candidates = [backend] if backend else plan(udid)
        current, tried = candidates[0], set()
        while True:
            tried.add(current)
            try:
                result.dump_and_stage(
                    cache_dir, bundle_id, udid=udid, backend=current,
                    # Only `False` means "never": asking to strip and leaving it
                    # to us are the same request.
                    strip=strip is not False,
                    # `True` is a user who typed the flag; the default is not
                    # one, and the difference is who gets to decide an app is
                    # worth having without the thing it exists to do.
                    strip_forced=strip is True,
                    talk=talk, on_staged=on_staged,
                )
                return
            except DecryptError as e:
                nxt = next_backend(e, current, tried, candidates)
                if nxt is None:
                    raise
                current, why = nxt
                talk.decided(why)
