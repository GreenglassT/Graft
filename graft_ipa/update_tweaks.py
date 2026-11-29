"""One tweak update, atomically: the step `graft --update` runs before any build.

`--update-tweak` downloads into the library and re-points each app with a
config write of its own (`cli._do_update_tweak`), so a write that fails
partway leaves some apps on the new build and some on the old. An update
builds every app it re-points straight afterward, so it can't have that. Here
the new .deb is downloaded first, into a folder of its own inside the library
(`workdir`: dotted, so `--tweaks` never lists it, and on the library's
filesystem, so the move is a link); checked and named by Graft
(`tweak_sources.place`: never the repo's filename, never over another
tweak); then it is moved in and every app that
uses the tweak is re-pointed in **one** config write under `config.yaml.lock`
(`config.repoint_tweak`). A Stop during the move and the write waits for both,
however many arrive (`StopGate.deferring`); a Stop during the download just
discards it. If the write fails, the moved file is taken back out, so no app
is re-pointed. The old .deb stays, and a copy is kept for rollback, as
`--update-tweak` keeps one.

A folder a killed update left behind (a SIGKILL runs no `finally`), its
half-downloaded `.deb.partial` and all, is swept as any `--update` starts and
as any download begins, once nothing in it has changed for an hour
(`sweep_stale`): a download still going writes to it all along.
"""

from __future__ import annotations

import contextlib
import os
import shutil
import tempfile
import time
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from pathlib import Path

from . import canister, data_dirs, tweak_sources, updates
from .config import Config, repoint_tweak
from .json_output import JsonEmitter
from .stop_deferral import StopGate
from .updates import TweakStatus

TMP_DIRNAME = ".update-tmp"
STEP = "tweaks"
#: The prefix of each download's folder: the only folders `sweep_stale` removes.
_PREFIX = "tweak-"
#: With nothing in it changed for this long, a folder belongs to no running
#: update: a download writes its partial as the bytes come (`canister.
#: fetch_deb`), and one that stops getting them fails within its timeout.
STALE_AFTER_SECONDS = 60 * 60


def _last_change(folder: Path) -> float:
    """When `folder` or anything directly in it last changed."""
    newest = folder.lstat().st_mtime
    for entry in os.scandir(folder):
        newest = max(newest, entry.stat(follow_symlinks=False).st_mtime)
    return newest


def sweep_stale(tweaks_dir: Path) -> None:
    """Remove the download folders under `tweaks_dir`'s `.update-tmp` that a
    killed update left (`STALE_AFTER_SECONDS`), and what a killed copy into
    place left in the library itself (`tweak_sources.sweep_leftovers`). Run
    as `--update` starts and as each download begins. Never raises."""
    root = tweaks_dir / TMP_DIRNAME
    cutoff = time.time() - STALE_AFTER_SECONDS
    try:
        # Not through a symlink: Graft makes `.update-tmp` a folder, and
        # this runs on every `--update`.
        children = [] if root.is_symlink() else list(root.iterdir())
    except OSError:
        children = []
    for child in children:
        try:
            if (
                child.name.startswith(_PREFIX) and child.is_dir() and not child.is_symlink()
                and _last_change(child) < cutoff
            ):
                shutil.rmtree(child, ignore_errors=True)
        except OSError:
            continue
    tweak_sources.sweep_leftovers(tweaks_dir)


@contextlib.contextmanager
def workdir(tweaks_dir: Path) -> Iterator[Path]:
    """A folder of its own for one download, under the library's
    `.update-tmp`, gone when the block exits, however it exits."""
    root = tweaks_dir / TMP_DIRNAME
    root.mkdir(parents=True, exist_ok=True)
    # And what a killed copy into place left in the library itself: an
    # empty placeholder there refuses this very download.
    sweep_stale(tweaks_dir)
    work = Path(tempfile.mkdtemp(prefix=_PREFIX, dir=root))
    try:
        yield work
    finally:
        shutil.rmtree(work, ignore_errors=True)


def sweep_rollback_partials(rollback_dir: Path) -> list[Path]:
    """Remove the copies a killed `keep_rollback` left in `rollback_dir`
    (`tweak-rollback/`), and return them: `.<file>.deb.<random>.partial`, the
    names `tweak_sources._copy_into_place` gives its copies too, once a day
    old (`data_dirs.STALE_PARTIAL_SECONDS`), so another run's copy in
    progress is never touched. Only regular files with those names, never a
    rollback itself, and not through a symlinked `rollback_dir`: Graft makes
    it a folder. Never raises."""
    cutoff = time.time() - data_dirs.STALE_PARTIAL_SECONDS
    removed: list[Path] = []
    try:
        entries = [] if rollback_dir.is_symlink() else list(os.scandir(rollback_dir))
    except OSError:
        return removed
    for entry in entries:
        try:
            if (
                tweak_sources._PARTIAL_NAME.fullmatch(entry.name) is not None
                and entry.is_file(follow_symlinks=False)
                and entry.stat(follow_symlinks=False).st_mtime < cutoff
            ):
                os.unlink(entry.path)
                removed.append(Path(entry.path))
        except OSError:
            continue
    return removed


def keep_rollback(src: Path, rollback: Path) -> None:
    """A copy of `src` at `rollback` (`tweak-rollback/<file>`), whole or not
    at all: copied beside it, then renamed over it. Copied onto it, a full
    disk mid-copy left a truncated rollback in place of the one there. What
    a SIGKILL mid-copy left beside it is swept first
    (`sweep_rollback_partials`)."""
    sweep_rollback_partials(rollback.parent)
    rollback.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=f".{rollback.name}.", suffix=".partial", dir=rollback.parent)
    os.close(fd)
    try:
        shutil.copy2(src, tmp)
        os.replace(tmp, rollback)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


@dataclass(frozen=True)
class Updated:
    filename: str
    new_filename: str
    apps: list[str]
    replaced_in_place: bool


def update(
    cfg: Config, status: TweakStatus, users: list[str], *, gate: StopGate,
    emitter: JsonEmitter | None, on_done: Callable[[Updated], None] | None = None,
    trusted: bool = False,
) -> Updated:
    """Download `status`'s newer build and re-point `users` (the apps that use
    it, as `--tweaks` lists them) to it. Emits `tweak-updated`, with the same
    fields `--update-tweak` gives, once the write is done, and calls
    `on_done` then: inside the deferred step, so a caller learns the tweak is
    in even when a Stop is waiting to be raised as the step ends.

    Only from the tweak's own source, and only a verified update unless the
    person confirmed it (`trusted`, `--trust-tweak`): otherwise refused
    before anything is downloaded (`tweak_sources.untrusted`). The download is
    checked and named by `tweak_sources` (a .deb of this package at this
    version, under Graft's name, never over a different file), and its
    source is recorded for the new file."""
    available = status.available
    assert available is not None
    if not available.verified and not trusted:
        raise tweak_sources.untrusted(status.filename, available.version, available.source,
                                      available.unverified_reason, status.confirm_key or "")
    with workdir(cfg.tweaks_dir) as work:
        downloaded = updates.download(available, work)
        name = tweak_sources.checked_name(downloaded, cfg.tweaks_dir, package_id=status.package_id,
                                          version=available.version)
        rollback = cfg.state_dir / "tweak-rollback" / status.filename
        keep_rollback(cfg.tweaks_dir / status.filename, rollback)
        existed = (cfg.tweaks_dir / name).exists()
        with gate.deferring(None, STEP):
            old_key = cfg.tweak_key(status.filename)
            dest = tweak_sources.place(downloaded, cfg.tweaks_dir, package_id=status.package_id,
                                       version=available.version)
            # Only when the download is byte for byte the file already in use.
            in_place = dest.name == status.filename
            if in_place:
                apps = list(users)
            else:
                try:
                    apps = repoint_tweak(cfg.path, key=cfg.tweak_key, old_key=old_key,
                                         new_filename=dest.name)
                except BaseException:
                    if not existed:
                        dest.unlink(missing_ok=True)
                    raise
            record_source(cfg, dest, available.origin)
            done = Updated(status.filename, dest.name, apps, in_place)
            if emitter:
                emitter.emit(
                    "tweak-updated",
                    filename=status.filename,
                    new_filename=dest.name,
                    package_id=status.package_id,
                    installed=status.installed,
                    latest=available.version,
                    source=available.source,
                    apps=apps,
                    replaced_in_place=in_place,
                    rollback=str(rollback),
                    updated=True,
                    variant=canister.variant_of(dest.name),
                )
            if on_done is not None:
                on_done(done)
    return done


def record_source(cfg: Config, path: Path, source: tweak_sources.Source) -> None:
    """Record `path`'s source, for its next update. Best effort: the file is
    in and the apps re-pointed, and a tweak with no record has its source
    inferred from its own hash on the next check."""
    sha256 = tweak_sources.file_sha256(path)
    if sha256 is None:
        return
    with contextlib.suppress(OSError):
        tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, path.name, source, sha256)
