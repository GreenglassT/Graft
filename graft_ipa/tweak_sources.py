"""Where each library tweak came from, and how a download gets into the library.

An update of a tweak comes only from the tweak's own source (2.3.1 A1): the
APT repo or canister repository it was fetched from. That source is recorded
here when a tweak is fetched or updated, per library file, beside the file's
own SHA-256, so a record never vouches for a different file put under the same
name. A tweak with no record (every library from before 2.3.1) has its source
inferred on each check (`updates.statuses`); it's recorded once that tweak is
updated. A check never writes here.

`tweak-sources.json` in the state folder: read leniently (a missing, broken or
foreign file records nothing, and one that isn't a regular file or is too big
isn't read: `data_dirs.read_small_json`), written owner-only and whole
(`data_dirs.private_write`).

And the library's filenames are Graft's (2.3.1 A2): a download is checked to be
a .deb of the package and version expected (`deb.identity`), named
`<package>_<version>[_<architecture>].deb` from its own control stanza, and
never moved over a different file (`place`).
"""

from __future__ import annotations

import contextlib
import errno
import fcntl
import hashlib
import json
import os
import re
import shutil
import tempfile
import time
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from . import archive_links, data_dirs, deb, repo
from .canister import CanisterError
from .errors import ConfigError, RepoError

FILENAME = "tweak-sources.json"
_FORMAT = 1

#: A source's kinds: an APT repo the person added (`id` and `url` are its
#: normalized URL), or a repository canister.me indexes (`id` is canister's
#: `repository_id`, `url` that repository's URI).
REPO = "repo"
CANISTER = "canister"
_KINDS = (REPO, CANISTER)


class TweakFileError(CanisterError):
    """A download refused before it reached the library: not a .deb, not the
    package or version asked for, a link in it that could lead outside it
    (`archive_links`), or a different file already has its name. Also a .deb
    refused for such a link when it's attached or built from
    (`refuse_unsafe_deb`)."""


class UntrustedSourceError(ConfigError):
    """A tweak update from a source that isn't verified, which the person
    didn't confirm (`--trust-tweak`)."""


@dataclass(frozen=True)
class Source:
    """Where a tweak comes from."""

    kind: str
    id: str
    #: Where its files are served: the repo URL, or the canister repository's
    #: URI. Empty when canister didn't say.
    url: str

    @property
    def label(self) -> str:
        """What a person is shown: somewhere they could go and look."""
        return self.url or f"canister repository {self.id}"

    @property
    def secure(self) -> bool:
        return self.url.lower().startswith("https://")

    @property
    def location(self) -> str:
        """The same place, however it was reached: a configured repo and the
        canister repository with the same URI are one source."""
        return self.url.strip().rstrip("/").lower() if self.url else f"{self.kind}:{self.id}"


def file_sha256(path: Path) -> str | None:
    """`path`'s SHA-256, or None when it can't be read."""
    h = hashlib.sha256()
    try:
        with path.open("rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
    except OSError:
        return None
    return h.hexdigest()


def _path(state_dir: Path) -> Path:
    return state_dir / FILENAME


def _load(state_dir: Path) -> dict[str, dict[str, str]]:
    raw = data_dirs.read_small_json(_path(state_dir))
    if not isinstance(raw, dict) or raw.get("format") != _FORMAT:
        return {}
    tweaks = raw.get("tweaks")
    if not isinstance(tweaks, dict):
        return {}
    out: dict[str, dict[str, str]] = {}
    for filename, entry in tweaks.items():
        if not isinstance(filename, str) or not isinstance(entry, dict):
            continue
        fields = {k: entry.get(k) for k in ("kind", "id", "url", "sha256")}
        if fields["kind"] not in _KINDS or not all(isinstance(v, str) for v in fields.values()):
            continue
        if not fields["id"] or not fields["sha256"]:
            continue
        out[filename] = fields  # type: ignore[assignment]
    return out


def recorded_for(state_dir: Path, filename: str, sha256: str | None) -> Source | None:
    """The source recorded for library file `filename`, when it was recorded
    for these bytes (`sha256`); else None."""
    if not sha256:
        return None
    entry = _load(state_dir).get(filename)
    if entry is None or entry["sha256"] != sha256.lower():
        return None
    return Source(entry["kind"], entry["id"], entry["url"])


#: How long a writer waits for another to finish: far longer than a write.
_LOCK_TIMEOUT = 10.0


@contextlib.contextmanager
def _locked(state_dir: Path) -> Iterator[None]:
    """An exclusive `flock` on `tweak-sources.json.lock` for a read, change
    and write: a fetch and an update writing at once would otherwise each
    write what they read, and the second would drop the first's record.
    Proceeds unlocked where the lock file can't be made or the filesystem
    can't lock; raises `OSError` when another writer holds it too long."""
    state_dir.mkdir(parents=True, exist_ok=True)
    try:
        fd = os.open(state_dir / f"{FILENAME}.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    except OSError:
        yield
        return
    try:
        deadline = time.monotonic() + _LOCK_TIMEOUT
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise OSError(errno.EAGAIN, "another graft is writing tweak-sources.json") from None
                time.sleep(0.05)
            except OSError:
                break  # this filesystem can't lock: as before, unlocked
        yield
    finally:
        os.close(fd)  # releases the lock


def record(state_dir: Path, tweaks_dir: Path, filename: str, source: Source, sha256: str) -> None:
    """Record that library file `filename` (these bytes) came from `source`.
    Records for files no longer in the library are dropped. Read and written
    under `_locked`, so another writer's record isn't lost. Raises `OSError`
    when the file can't be written."""
    with _locked(state_dir):
        tweaks: dict[str, Any] = {
            name: entry for name, entry in _load(state_dir).items()
            if name != filename and (tweaks_dir / name).is_file()
        }
        tweaks[filename] = {"kind": source.kind, "id": source.id, "url": source.url,
                            "sha256": sha256.lower()}
        data = json.dumps({"format": _FORMAT, "tweaks": tweaks}, sort_keys=True,
                          indent=1).encode("utf-8")
        data_dirs.private_write(data, _path(state_dir))


_UNSAFE = re.compile(r"[^A-Za-z0-9.+~-]")


def library_name(package: str, version: str, architecture: str | None) -> str:
    """The library filename Graft gives a .deb: `<package>_<version>[_<arch>].deb`,
    with anything but letters, digits and `.+~-` as `_`, and never hidden."""
    parts = [package, version] + ([architecture] if architecture else [])
    name = "_".join(_UNSAFE.sub("_", part) for part in parts)
    return name.lstrip(".") + ".deb"


def _same_file(a: Path, b: Path) -> bool:
    return a.is_file() and not a.is_symlink() and file_sha256(a) == file_sha256(b)


def checked_name(downloaded: Path, tweaks_dir: Path, *, package_id: str | None = None,
                 version: str | None = None) -> str:
    """The library name `place` would give `downloaded`, after its checks:
    a .deb Graft can read, of `package_id` at `version` when they're given,
    with no link that could lead outside it (`archive_links.deb_refusal`),
    whose name no different file in `tweaks_dir` has. Raises `TweakFileError`.
    """
    found = deb.identity(downloaded)
    if found is None and deb.control_needs_zstd(downloaded):
        raise TweakFileError(
            "the download is compressed with zstd, which this Python can't read, so it couldn't "
            "be read and it wasn't added",
            hint=f"{_NO_ZSTD_HINT}; nothing in your tweaks library changed",
        )
    if found is None:
        raise TweakFileError(
            "the download isn't a .deb Graft can read, so it wasn't added",
            hint="the repo may have sent an error page or something else; nothing in your "
                 "tweaks library changed",
        )
    package, got_version, architecture = found
    if package_id is not None and package != package_id:
        raise TweakFileError(
            f"the download is {package}, not {package_id}, so it wasn't added",
            hint="the repo's index and its file disagree; nothing in your tweaks library changed",
        )
    if version is not None and got_version != version:
        raise TweakFileError(
            f"the download is {package} {got_version}, not {version}, so it wasn't added",
            hint="the repo's index and its file disagree; nothing in your tweaks library changed",
        )
    refusal = archive_links.deb_refusal(downloaded)
    if refusal is not None and refusal.needs_zstd:
        raise TweakFileError(
            "the download is compressed with zstd, which this Python can't read, so its files "
            "couldn't be checked and it wasn't added",
            hint=f"{_NO_ZSTD_HINT}; nothing in your tweaks library changed",
        )
    if refusal is not None:
        raise TweakFileError(
            "the download's files couldn't be read to check them, so it wasn't added"
            if refusal.entry is None else
            f"the download contains a link that points outside the tweak ({refusal.shown}), "
            "so it wasn't added",
            hint=f"{_DEB_HINT}; nothing in your tweaks library changed",
        )
    name = library_name(package, got_version, architecture)
    dest = tweaks_dir / name
    if (dest.exists() or dest.is_symlink()) and not _same_file(dest, downloaded):
        raise _taken(name)
    return name


#: What a refusal for a link says to do (`archive_links`).
_DEB_HINT = (
    "Graft uses a tweak only when each link in it points down inside it, without going through "
    "another link. Get it from the tweak's own repo or developer; if this one should work, "
    "please report the entry named"
)


#: What to do about a zstd tweak this Python can't read (`Refusal.needs_zstd`):
#: Graft.app carries backports.zstd; a pip or pipx install may not.
_NO_ZSTD_HINT = (
    "use Graft.app or the graft it installs for Terminal, which read zstd, or add "
    "backports.zstd to the Python this graft runs on (for a pipx install: "
    "pipx inject graft-ipa backports.zstd)"
)


def refuse_unsafe_deb(path: Path, shown: str) -> None:
    """Raise `TweakFileError` when the .deb at `path`, called `shown`, has a
    link that could lead outside it, or can't be read to tell
    (`archive_links.deb_refusal`): what attaching it and a build say."""
    refusal = archive_links.deb_refusal(path)
    if refusal is None:
        return
    if refusal.needs_zstd:
        raise TweakFileError(
            f"{shown} is compressed with zstd, which this Python can't read, so Graft can't "
            "check its files and won't use it",
            hint=_NO_ZSTD_HINT,
        )
    if refusal.entry is None:
        raise TweakFileError(
            f"Graft couldn't read the files in {shown} to check them, so it won't use it",
            hint="it may be damaged, or packed in a way Graft can't read: get it again from the "
                 "tweak's own repo or developer",
        )
    raise TweakFileError(
        f"{shown} contains a link that points outside the tweak ({refusal.shown}), "
        "so Graft won't use it",
        hint=_DEB_HINT,
    )


def _taken(name: str) -> TweakFileError:
    return TweakFileError(
        f"a different {name} is already in your tweaks library, so the download wasn't added",
        hint=f"if you want the new one, delete {name} in Tweaks first",
    )


def place(downloaded: Path, tweaks_dir: Path, *, package_id: str | None = None,
          version: str | None = None) -> Path:
    """Move `downloaded` into the library under Graft's name for it, and
    return where it is.

    Refused (`TweakFileError`, and `downloaded` is left where it is) when it
    fails `checked_name`'s checks. The same bytes already there are reused.
    The move is a hard link, which fails rather than replace a file that
    appeared meanwhile; where there are no hard links (exFAT, some SMB
    shares, a download folder on another volume), a copy that never replaces
    one either (`_copy_into_place`).
    """
    tweaks_dir.mkdir(parents=True, exist_ok=True)
    dest = tweaks_dir / checked_name(downloaded, tweaks_dir, package_id=package_id, version=version)
    try:
        os.link(downloaded, dest)
    except FileExistsError:
        if not _same_file(dest, downloaded):
            raise _taken(dest.name) from None
    except OSError:
        _copy_into_place(downloaded, dest)
    downloaded.unlink(missing_ok=True)
    return dest


#: How old an empty `<name>.deb` must be before `sweep_leftovers` removes it.
#: `_copy_into_place`'s placeholder lives from its claim to the rename that
#: fills it, a few microseconds; ten minutes is far past that on any clock,
#: and short enough that a fetch refused by one is soon free again.
STALE_PLACEHOLDER_SECONDS = 10 * 60

#: `_copy_into_place`'s copy in progress: `.<name>.deb.<mkstemp random>.partial`.
_PARTIAL_NAME = re.compile(r"\..+\.deb\.[a-z0-9_]{8}\.partial")
#: A library name (`library_name`): never hidden.
_LIBRARY_NAME = re.compile(r"[A-Za-z0-9+~_-][A-Za-z0-9.+~_-]*\.deb")


def sweep_leftovers(tweaks_dir: Path) -> list[Path]:
    """Remove what a `_copy_into_place` cut short by a SIGKILL, a crash or a
    power cut left in the library, and return it: a copy in progress older
    than a day (`data_dirs.STALE_PARTIAL_SECONDS`), and an empty placeholder
    older than `STALE_PLACEHOLDER_SECONDS`, which otherwise refuses every
    later fetch and update of that version ("a different … is already in
    your tweaks library"). Only those names, only regular files, and never a
    file with anything in it: a real .deb is never empty. Never raises.
    """
    now = time.time()
    removed: list[Path] = []
    try:
        entries = list(os.scandir(tweaks_dir))
    except OSError:
        return removed
    for entry in entries:
        partial = _PARTIAL_NAME.fullmatch(entry.name) is not None
        if not partial and _LIBRARY_NAME.fullmatch(entry.name) is None:
            continue
        try:
            if not entry.is_file(follow_symlinks=False):
                continue
            st = entry.stat(follow_symlinks=False)
            if partial:
                stale = st.st_mtime < now - data_dirs.STALE_PARTIAL_SECONDS
            else:
                # A placeholder this old is no other run's: one is filled
                # microseconds after its claim, so none is mid-rename now.
                stale = st.st_size == 0 and st.st_mtime < now - STALE_PLACEHOLDER_SECONDS
            if stale:
                os.unlink(entry.path)
                removed.append(Path(entry.path))
        except OSError:
            continue
    return removed


def _copy_into_place(downloaded: Path, dest: Path) -> None:
    """`downloaded`'s bytes at `dest`, never over a file this didn't make.

    Copied into a fresh dotfile beside `dest` (so `--tweaks` never lists it
    half-written), then linked to `dest`'s name, which fails rather than
    replace a file there: the copy is on the library's own volume, so this
    works wherever the library takes hard links (a download on another
    volume is why `place` copies). Where it doesn't (exFAT, some SMB
    shares), `dest`'s name is claimed with an exclusive-create placeholder,
    and the copy renamed over that placeholder, its own; for the
    milliseconds between the two, another writer of the same user could put
    a file there, which the rename would replace. A file already at `dest`
    with the same bytes is reused; with other bytes, refused. Nothing is
    left behind either way, short of a SIGKILL, which leaves the copy or the
    empty placeholder for `sweep_leftovers`.
    """
    fd, name = tempfile.mkstemp(prefix=f".{dest.name}.", suffix=".partial", dir=dest.parent)
    copy = Path(name)
    try:
        with os.fdopen(fd, "wb") as out, downloaded.open("rb") as src:
            shutil.copyfileobj(src, out, 1024 * 1024)
            out.flush()
            os.fsync(out.fileno())
        os.chmod(copy, 0o644)
        try:
            os.link(copy, dest)
            return
        except FileExistsError:
            if _same_file(dest, copy):
                return
            raise _taken(dest.name) from None
        except OSError:
            pass  # no hard links on this volume: the placeholder, then the rename
        try:
            claim = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
        except FileExistsError:
            if _same_file(dest, copy):
                return
            raise _taken(dest.name) from None
        os.close(claim)
        try:
            os.replace(copy, dest)
        except BaseException:
            dest.unlink(missing_ok=True)  # the placeholder, ours
            raise
    finally:
        copy.unlink(missing_ok=True)


def repo_source_for(repos: Any, url: str) -> Source | None:
    """The configured repo `url` is under (the longest match), as a source,
    or None: a download URL from the Repos browser is the repo's own URL
    and the package's `Filename`."""
    best: str | None = None
    for configured in repos:
        try:
            base = repo.normalize_url(configured.url)
        except RepoError:
            continue
        if url.startswith(base + "/") and (best is None or len(base) > len(best)):
            best = base
    return Source(REPO, best, best) if best else None


def untrusted(filename: str, version: str, source: str, reason: str | None,
              key: str) -> UntrustedSourceError:
    """The refusal of an update the person didn't confirm. `key`: its
    `confirm_key`, which `--trust-tweak` takes."""
    return UntrustedSourceError(
        f"the update of {filename} to {version} isn't verified ({reason}), so it wasn't downloaded",
        hint=f"if you trust {source}, confirm it: graft --update-tweak {filename} --trust-tweak {key}",
    )


#: The update the person confirmed isn't the one the source offers now.
TRUST_CHANGED = ("{filename} changed since you confirmed it: it's now {version} from {source}, "
                 "so it wasn't updated")


def trust_changed(filename: str, version: str, source: str) -> UntrustedSourceError:
    return UntrustedSourceError(
        TRUST_CHANGED.format(filename=filename, version=version, source=source),
        hint="look at it again, and confirm it if you trust it",
    )
