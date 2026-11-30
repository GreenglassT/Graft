"""Moving files to the macOS Trash.

We move the file into the Trash directly rather than driving Finder via
``osascript``. Finder automation would give us a working "Put Back", but it
triggers a TCC automation prompt and fails in headless CLI use. The tradeoff:
the file is recoverable from the Trash, but restoring it means dragging it back.

**The Trash on the item's own volume** (`trash_dir_for`), as Finder does:
``~/.Trash`` for the home folder's volume, ``<volume>/.Trashes/<uid>`` for
another. Everything went to ``~/.Trash`` before 2.4.2, so an item on an
external drive (a cache folder moved there to save space) was copied onto the
boot disk, which could fill it; and a copy that ran out of space left a
truncated file in the Trash. A move is now a rename where it can be, and a
copy that fails leaves nothing behind (`_move`).
"""

from __future__ import annotations

import ctypes
import errno
import os
import platform
import shutil
from collections.abc import Callable
from pathlib import Path


def default_trash_dir() -> Path:
    return Path.home() / ".Trash"


def _device(path: Path) -> int:
    return os.stat(path).st_dev


#: The filesystems Finder keeps no Trash on: a network volume's item is
#: removed for good, or, here, moved to ``~/.Trash``.
NETWORK_FILESYSTEMS = frozenset({"smbfs", "nfs", "afpfs", "webdav", "cifs", "ftp"})


class _Statfs(ctypes.Structure):
    """`struct statfs`, the 64-bit-inode layout (`sys/mount.h`): 2168 bytes."""

    _fields_ = [
        ("f_bsize", ctypes.c_uint32), ("f_iosize", ctypes.c_int32),
        ("f_blocks", ctypes.c_uint64), ("f_bfree", ctypes.c_uint64),
        ("f_bavail", ctypes.c_uint64), ("f_files", ctypes.c_uint64),
        ("f_ffree", ctypes.c_uint64), ("f_fsid", ctypes.c_int32 * 2),
        ("f_owner", ctypes.c_uint32), ("f_type", ctypes.c_uint32),
        ("f_flags", ctypes.c_uint32), ("f_fssubtype", ctypes.c_uint32),
        ("f_fstypename", ctypes.c_char * 16), ("f_mntonname", ctypes.c_char * 1024),
        ("f_mntfromname", ctypes.c_char * 1024), ("f_flags_ext", ctypes.c_uint32),
        ("f_reserved", ctypes.c_uint32 * 7),
    ]


def is_network_filesystem(path: Path) -> bool:
    """Whether `path` is on a network volume (`NETWORK_FILESYSTEMS`), from
    `statfs`'s filesystem type. False when that can't be asked: a local
    volume's Trash is the answer that was given before."""
    try:
        libc = ctypes.CDLL(None, use_errno=True)
        # Intel's `statfs` is the old 32-bit-inode layout; this one is the
        # layout above. Apple silicon has only the one.
        call = getattr(libc, "statfs$INODE64", None) or (
            libc.statfs if platform.machine() == "arm64" else None
        )
        if call is None:
            return False
        found = _Statfs()
        if call(os.fsencode(path), ctypes.byref(found)) != 0:
            return False
        return found.f_fstypename.decode("ascii", "replace") in NETWORK_FILESYSTEMS
    except Exception:
        return False


def trash_dir_for(
    path: Path, *, home: Path | None = None, dev: Callable[[Path], int] = _device,
    is_network: Callable[[Path], bool] = is_network_filesystem,
) -> Path:
    """The Trash for `path`'s volume: ``~/.Trash`` when it's on the home
    folder's, else ``.Trashes/<uid>`` at the root of its own, its mount
    point; ``~/.Trash`` too for a network volume, where Finder keeps none.

    Found from the folder the item is really in (`realpath` of its parent),
    walked up while the device stays the same, so the walk ends at the
    mount point. Walked on the path as written, as it was, a folder that is
    a link to another volume (`built -> /Volumes/Ext/graft-built`) was taken
    for that volume's root, since `dev` follows links, and items went to a
    hidden ``built/.Trashes/<uid>``. The item itself still moves as it is,
    a link as a link (`move_to_trash`). `dev` reads a path's device, `home`
    is the home folder, and `is_network` asks about a volume: for the tests.
    """
    home = home if home is not None else Path.home()
    folder = Path(os.path.realpath(path.parent))
    try:
        device = dev(folder)
        if device == dev(home):
            return home / ".Trash"
    except OSError:
        return home / ".Trash"
    root = folder
    for parent in folder.parents:
        try:
            if dev(parent) != device:
                break
        except OSError:
            break
        root = parent
    if is_network(root):
        return home / ".Trash"
    return root / ".Trashes" / str(os.getuid())


def move_to_trash(path: Path, *, trash_dir: Path | None = None) -> Path:
    """Move ``path`` into the Trash and return where it landed.

    The Trash on its own volume (`trash_dir_for`) unless `trash_dir` names
    one; a volume's Trash that can't be made (a read-only or network volume)
    falls back to ``~/.Trash``.

    On a name collision the item is renamed Finder-style — ``some-tweak.deb`` becomes
    ``some-tweak 2.deb``, then ``some-tweak 3.deb``, and so on — so an existing item in the
    Trash isn't clobbered. The check-then-move isn't atomic, which is
    acceptable for a single-user CLI.

    Raises FileNotFoundError if ``path`` doesn't exist. OSError propagates from
    the move itself (permissions, ENOSPC, cross-device copy failure) — callers
    that need a clean CLI error should translate it. A failed copy leaves
    nothing in the Trash and the original where it was.
    """
    if not path.exists():
        raise FileNotFoundError(f"{path} does not exist")
    if trash_dir is not None:
        destination_dir = trash_dir
        destination_dir.mkdir(parents=True, exist_ok=True)
    else:
        destination_dir = trash_dir_for(path)
        try:
            destination_dir.mkdir(parents=True, exist_ok=True)
        except OSError:
            destination_dir = default_trash_dir()
            destination_dir.mkdir(parents=True, exist_ok=True)

    dest = destination_dir / path.name
    counter = 2
    # Split on the last dot only, like Finder: "a.tar.gz" -> "a.tar 2.gz".
    while dest.exists():
        dest = destination_dir / f"{path.stem} {counter}{path.suffix}"
        counter += 1

    _move(path, dest)
    return dest


def _move(src: Path, dest: Path) -> None:
    """`src` to `dest`: a rename on one volume; across two, a copy, then the
    original removed. A copy that fails (ENOSPC above all) has what it wrote
    removed before the error goes on, so no truncated file is left in the
    Trash, and the original is untouched."""
    try:
        os.rename(src, dest)
        return
    except OSError as e:
        if e.errno != errno.EXDEV:
            raise
    folder = src.is_dir() and not src.is_symlink()
    try:
        if folder:
            shutil.copytree(src, dest, symlinks=True)
        else:
            shutil.copy2(src, dest, follow_symlinks=False)
    except BaseException:
        _remove_partial(dest)
        raise
    if folder:
        shutil.rmtree(src)
    else:
        src.unlink()


def _remove_partial(dest: Path) -> None:
    """What a failed copy wrote at `dest`, removed; never raises."""
    try:
        if dest.is_dir() and not dest.is_symlink():
            shutil.rmtree(dest, ignore_errors=True)
        elif os.path.lexists(dest):
            dest.unlink()
    except OSError:
        pass
