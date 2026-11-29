"""Copy an installed app's bundle off the device over SSH, as it is on disk.

For bagbak 5.x. Asked for the whole app, it decrypts every extension too, and
on a real iPhone (iOS 16.3.1, frida-server 17) every extension died as it
started, ending the dump with nothing. Asked for the main app alone (`main`),
it decrypts the app's own binaries and hands back only those, zipped with their
Info.plists. The rest of the app, still encrypted where it is encrypted, comes
from here, and `bagbak.run` lays the decrypted binaries over it. What's left
encrypted (the extensions) is the result check's to strip, as it is for
frida-ios-dump (the owner's decision, 2026-11-28).

One login, the same one every other SSH step uses (`tunnel.over_ssh`): the
key, or the password the person entered, and nothing else.
"""

from __future__ import annotations

import plistlib
import re
import shlex
import shutil
import tarfile
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

from . import diagnose, tunnel

#: Where iOS installs App Store apps: one container per app, one `.app` in each.
CONTAINERS = "/var/containers/Bundle/Application"

#: How long a read on the copy may wait. The copy itself takes as long as the
#: app is big; this is the longest silence in it.
READ_TIMEOUT = 60

#: A bundle id as a command may carry it, checked before it goes near a shell
#: (and quoted there anyway).
BUNDLE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9.-]*")

#: Every remote command starts here. On a rootless jailbreak tar and grep are
#: under /var/jb, and root's PATH over a non-login SSH session needn't have it.
REMOTE_PATH = "PATH=/var/jb/usr/bin:/var/jb/bin:/usr/bin:/bin:$PATH; "

#: The room a dump needs beside the copied app: the copy, the IPA it's packed
#: into and the staged IPA, with some to spare. A large app is gigabytes.
SPACE_FACTOR = 3


@dataclass(frozen=True)
class Located:
    """An installed app found on the device, ready to copy (`locate`)."""

    #: Its `.app` on the device.
    path: str
    #: Its size on the device, in bytes, or 0 if unknown.
    size: int


def pull_app(udid: str | None, bundle_id: str, dest: Path) -> Path:
    """`locate`, then `copy`: `bundle_id`'s `.app` from `udid` into `dest`."""
    return copy(udid, locate(udid, bundle_id, dest), bundle_id, dest)


def locate(udid: str | None, bundle_id: str, dest: Path) -> Located:
    """Find `bundle_id`'s `.app` on `udid` and check there's room for it in
    `dest`, copying nothing: the light half, run before the app is launched,
    so a login, a missing app or a full disk is said before bagbak runs.

    Raises a DecryptError naming what stopped it: no credential (nothing is
    tried), no SSH, a refused login, an app that isn't installed or is
    installed twice, or no room.
    """
    if not BUNDLE_ID.fullmatch(bundle_id):
        raise diagnose.error("unsafe-name", what="the bundle id", value=bundle_id)

    def work(client, found: dict) -> str:
        app = _locate(client, bundle_id)
        if app is None:
            return "missing"
        found["app"], found["size"] = app, _size(client, app)
        need = found["size"] * SPACE_FACTOR
        dest.mkdir(parents=True, exist_ok=True)
        free = shutil.disk_usage(dest).free
        if need > free:
            found["space_needed"], found["space_free"] = str(need // 1_000_000), str(free // 1_000_000)
            return "space"
        return "ok"

    found = _session(udid, bundle_id, work)
    return Located(path=found["app"], size=found["size"])


def copy(udid: str | None, located: Located, bundle_id: str, dest: Path) -> Path:
    """`located` from `udid` into `dest`; the copy's path. The heavy half,
    after bagbak has shown it decrypted something worth wrapping."""
    def work(client, _found: dict) -> str:
        _copy(client, located.path, dest)
        return "ok"

    _session(udid, bundle_id, work)
    copied = dest / PurePosixPath(located.path).name
    if not copied.is_dir():
        raise diagnose.error("pull-failed", bundle_id=bundle_id, why="the copy has no app in it")
    return copied


def _session(udid: str | None, bundle_id: str, work) -> dict:
    """`work(client, found)` over Graft's one SSH login (the key, or the
    password the person entered, and nothing else); `found` as it filled it.
    Each way it can end is its own DecryptError."""
    key = tunnel.ssh_key()
    if not key and tunnel.resolve_ssh_password(udid) is None:
        raise diagnose.error("ssh-no-credential", bundle_id=bundle_id)

    found: dict = {}

    def guarded(client) -> str:
        # Its own failures are returned, not raised: `over_ssh` reads anything
        # raised as the login's, and these need different advice.
        try:
            return work(client, found)
        except _NoTar:
            return "no-tar"
        except _Ambiguous as e:
            found["where"] = " and ".join(e.paths)
            return "twice"
        except Exception as e:
            found["why"] = str(e) or type(e).__name__
            return "error"

    got = tunnel.over_ssh(udid, guarded, key=key, failed="login")
    if got is None:
        raise diagnose.error("pull-unreachable", bundle_id=bundle_id)
    if got == "login":
        raise diagnose.error("pull-login-rejected", bundle_id=bundle_id)
    if got == "missing":
        raise diagnose.error("pull-not-found", bundle_id=bundle_id)
    if got == "space":
        raise diagnose.error("pull-no-space", bundle_id=bundle_id,
                             space_needed=found["space_needed"], space_free=found["space_free"])
    if got == "no-tar":
        raise diagnose.error("pull-no-tar", bundle_id=bundle_id)
    if got == "twice":
        raise diagnose.error("pull-installed-twice", bundle_id=bundle_id, where=found["where"])
    if got != "ok":
        raise diagnose.error("pull-failed", bundle_id=bundle_id, why=found.get("why", "unknown"))
    return found


class _NoTar(Exception):
    """The device has no `tar` to copy the app with."""


class _Ambiguous(Exception):
    """More than one installed app carries the bundle id."""

    def __init__(self, paths: list[str]) -> None:
        super().__init__(", ".join(paths))
        self.paths = paths


def _run(client, command: str) -> bytes:
    _in, out, _err = client.exec_command(REMOTE_PATH + command, timeout=READ_TIMEOUT)
    return out.read()


def _size(client, app: str) -> int:
    """The app's size on the device, in bytes (`du -sk`), or 0 if unknown:
    the space check is a courtesy, and the copy itself still fails cleanly."""
    said = _run(client, f"du -sk {shlex.quote(app)} 2>/dev/null").decode(errors="replace").split()
    return int(said[0]) * 1024 if said and said[0].isdigit() else 0


def _locate(client, bundle_id: str) -> str | None:
    """The device path of `bundle_id`'s `.app`, or None if it isn't installed.

    Candidates by a plain search (a binary plist keeps an ASCII string as it
    is), then each Info.plist read whole and its CFBundleIdentifier compared
    exactly: the search alone also finds `<bundle_id>2`, and an app that names
    another in its plist.
    """
    listed = _run(client, f"grep -l -a -F -- {shlex.quote(bundle_id)} "
                          f"{CONTAINERS}/*/*.app/Info.plist 2>/dev/null")
    matches = []
    for plist_path in listed.decode(errors="replace").splitlines():
        if not plist_path.startswith(CONTAINERS + "/") or not plist_path.endswith("/Info.plist"):
            continue
        try:
            info = plistlib.loads(_run(client, f"cat {shlex.quote(plist_path)}"))
        except Exception:
            continue
        if isinstance(info, dict) and info.get("CFBundleIdentifier") == bundle_id:
            matches.append(plist_path[: -len("/Info.plist")])
    if len(matches) > 1:
        # A leftover of an interrupted reinstall: one of them is stale, and
        # nothing here can say which, so neither is copied.
        raise _Ambiguous(matches)
    return matches[0] if matches else None


def _copy(client, app: str, dest: Path) -> None:
    """`app` into `dest`, streamed as a tar and unpacked with the "data"
    filter: nothing outside `dest`, no absolute paths, no links that leave it,
    no device files, whatever the device sent."""
    parent, name = app.rsplit("/", 1)
    if not _run(client, "command -v tar").strip():
        raise _NoTar()
    _in, out, err = client.exec_command(
        REMOTE_PATH + f"tar -cf - -C {shlex.quote(parent)} {shlex.quote(name)}",
        timeout=READ_TIMEOUT,
    )
    dest.mkdir(parents=True, exist_ok=True)
    with tarfile.open(fileobj=out, mode="r|") as archive:
        archive.extractall(dest, filter="data")
    # After the stream ends: a tar that died partway can still have sent a
    # well-formed archive of what it got through, so its status decides.
    status = out.channel.recv_exit_status()
    if status != 0:
        said = err.read().decode(errors="replace").strip().splitlines()
        raise RuntimeError(f"tar exited {status}" + (f": {said[-1]}" if said else ""))
