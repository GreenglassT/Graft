"""The links in an IPA or a tweak's .deb, checked before cyan unpacks it.

cyan unpacks an IPA with `unzip`, and a .deb and the files in it with `tar`.
Both restore the links an archive holds, and what cyan then does with the
files (moves them about in the app, copies a tweak's into it, zips the app
back up) goes through those links. So Graft looks at every link first, where
an IPA or a tweak comes in (`provide_ipa`, `tweak_sources.checked_name`,
`--attach-tweak`) and again right before cyan runs (`cyan_runner.run_cyan`),
and refuses the archive when one could lead out of it.

The rule (`refused_link`) is strict, and the same for both. A link may:

- only sit inside the archive's own tree: an IPA's inside its `.app`, and
  neither with `..` in its own name;
- only point down: to a relative path below its own folder, with no `..`
  in it;
- not go through another link to get there, its own folders included.

Checked one link at a time, a `..` that stays inside can still be beaten:
two links that each look inside chain to somewhere outside once the file
system follows them, since `sub/y/..` is wherever `sub/y` really is. A link
that can only point down can't climb, however many are chained. iOS apps
almost never carry a link, and iOS frameworks are flat; a macOS-style
framework's `Foo -> Versions/Current/Foo` goes through the link `Current`,
and is refused too.

Everything is read from the archive itself, never unpacked: a zip's central
directory and each link's own data (an IPA), or a .deb's `ar` members and
the tar inside its data member, streamed (`deb_links`). What can't be read
whole is refused, not passed: `tar` reads formats Python can't, so an archive
Graft can't read is one it can't vouch for.
"""

from __future__ import annotations

import bz2
import gzip
import io
import lzma
import os
import re
import stat
import tarfile
import unicodedata
import zipfile
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

from . import deb, zip_members
from .errors import IPAValidationError


@dataclass(frozen=True)
class Link:
    """A link entry: its name in the archive, what it points to (None when
    that couldn't be read), and whether it's a hard link, whose target is a
    path from the archive's root rather than from the link's own folder."""

    name: str
    target: str | None
    hard: bool = False


@dataclass(frozen=True)
class Refusal:
    """Why an archive is refused: `entry`, the link that was, or None when the
    archive couldn't be read well enough to tell. `needs_zstd`: it couldn't
    because a data member is zstd and this Python has no zstd module (a pip
    or pipx install without backports.zstd), not because of the archive."""

    entry: str | None
    needs_zstd: bool = False

    @property
    def shown(self) -> str:
        """`entry` fit to quote in a message: printable, and not too long."""
        name = "".join(c if c.isprintable() else "?" for c in self.entry or "")
        return name if len(name) <= 160 else name[:80] + "…" + name[-79:]


# --- The rule ---------------------------------------------------------------------


def _parts(path: str) -> list[str]:
    """`path`'s names, without the empty ones and `.`, as the file system
    walks it."""
    return [p for p in path.split("/") if p not in ("", ".")]


def _norm(part: str) -> str:
    """One name as a Mac's file system compares names: regardless of case,
    and of how an accented letter is composed. Wider than an exact match, so
    a path is taken for a link's more often, never less. Per name: `/` is a
    starter that neither form moves anything across, so a path's names
    compare as the path does."""
    return unicodedata.normalize("NFD", part).casefold()


#: The key that marks a node of `_Names` as a link's whole name. A name is
#: never empty (`_parts`), so it can't be one.
_END = ""


class _Names:
    """The links' names, as a tree of their names one folder at a time.

    `depths(parts)` walks `parts` down it once, so judging a link costs as
    many steps as its path has names. Asking for each prefix in turn, as a
    set of joined keys does, costs the square of that, and a single entry
    name can have tens of thousands of names.
    """

    def __init__(self, links: list[Link]) -> None:
        self._root: dict[str, dict] = {}
        for link in links:
            node = self._root
            for part in _parts(link.name):
                node = node.setdefault(_norm(part), {})
            node[_END] = {}

    def depths(self, parts: list[str]) -> list[int]:
        """Each `i` for which `parts[:i]` is a link's whole name."""
        found: list[int] = []
        node = self._root
        for i, part in enumerate(parts, start=1):
            next_node = node.get(_norm(part))
            if next_node is None:
                break
            node = next_node
            if _END in node:
                found.append(i)
        return found


def refused_link(links: list[Link], *, home: Callable[[list[str]], bool]) -> Link | None:
    """The first of `links` the rule refuses (the module's docstring), or None.

    `home(parts)` says whether a link named `parts` sits where a link may: for
    an IPA, inside its `.app`.
    """
    names = _Names(links)
    for link in links:
        if not _allowed(link, names, home):
            return link
    return None


def _allowed(link: Link, names: _Names, home: Callable[[list[str]], bool]) -> bool:
    name = _parts(link.name)
    if not name or ".." in name or not home(name):
        return False
    target = link.target
    if target is None or "\0" in target or target.startswith("/"):
        return False
    to = _parts(target)
    # Not `..`, and not its own folder either (`.`, or nothing): one that
    # contains it, which a zip of the app would follow round and round.
    if ".." in to or not to:
        return False
    # Through a link in its own folders: wherever that leads, this one is too.
    if any(depth < len(name) for depth in names.depths(name)):
        return False
    # And each step of the way to its target, the target itself included.
    start = [] if link.hard else name[:-1]
    return not any(depth > len(start) for depth in names.depths(start + to))


# --- An IPA -----------------------------------------------------------------------

#: Far past the longest path a Mac takes (PATH_MAX is 1024): a link's data
#: longer than this isn't a target, and isn't read.
_MAX_TARGET = 4096

IPA_HINT = (
    "Graft uses an IPA only when each link in it points down inside its app, without going "
    "through another link. Get the app again, or use an IPA from somewhere you trust; if this "
    "one should work, please report the entry named"
)


def _in_an_app(parts: list[str]) -> bool:
    """Inside `Payload/<name>.app/`: where cyan works, and an IPA's links may be."""
    return len(parts) > 2 and parts[0].casefold() == "payload" and parts[1].casefold().endswith(".app")


def ipa_links(zf: zipfile.ZipFile) -> list[Link]:
    """Every link entry in `zf`: an entry whose mode (the top half of its
    external attributes) says so, whatever system the archive says made it,
    so more than `unzip` makes links of, never fewer. A link's target is its
    data; None when that can't be read."""
    return [
        Link(info.filename, _zip_target(zf, info))
        for info in zf.infolist()
        if stat.S_ISLNK(info.external_attr >> 16)
    ]


def _zip_target(zf: zipfile.ZipFile, info: zipfile.ZipInfo) -> str | None:
    if info.file_size > _MAX_TARGET or not zip_members.readable(info):
        return None
    try:
        with zf.open(info) as f:
            data = f.read(_MAX_TARGET + 1)
    except Exception:
        # Encrypted, a compression Python lacks, a bad CRC, a name that
        # differs from its local header: unread is refused.
        return None
    if len(data) > _MAX_TARGET:
        return None
    return data.decode("utf-8", "surrogateescape")


def ipa_message(refusal: Refusal) -> str:
    if refusal.entry is None:
        return "This IPA couldn't be read to check its links, so Graft won't use it."
    return f"This IPA contains a link that points outside the app ({refusal.shown}), so Graft won't use it."


#: An IPA with a member `zip_members.readable` refuses.
COMPRESSION_HINT = (
    "an IPA's files are stored or deflated, and this one has one compressed another way. Get "
    "the app again, or use an IPA from somewhere you trust"
)


class IPAShapeRefusal(IPAValidationError):
    """An IPA Graft and cyan would read as different apps (`refuse_ipa_shape`)."""


def _as_unzip_writes(info: zipfile.ZipInfo) -> str:
    """`info`'s name as macOS's unzip writes it. Without the UTF-8 flag a name
    is raw bytes there, which the file system reads as UTF-8, while `zipfile`
    decodes them as cp437: compared as `zipfile` reads them, two names one
    file on the Mac could look different."""
    if info.flag_bits & 0x800:
        return info.filename
    try:
        raw = info.filename.encode("cp437")
    except UnicodeEncodeError:
        return info.filename
    return raw.decode("utf-8", "surrogateescape")


def refuse_ipa_shape(zf: zipfile.ZipFile) -> None:
    """Raise `IPAShapeRefusal` when `zf` could be one app to Graft and another
    to cyan. Graft reads it with Python's `zipfile`; cyan runs `unzip`, where
    the first copy of a name wins, folders are made of backslashes, and
    `Payload/*.app` is taken first: so two apps (in any case), a name twice
    (in any case or composition, `_norm`), or a backslash in a name would let
    the app checked (its bundle id, its cryptid) differ from the app built."""
    apps: dict[str, str] = {}
    seen: dict[tuple[str, str], str] = {}
    for info in zf.infolist():
        name = _as_unzip_writes(info)
        shown = Refusal(info.filename).shown
        if "\\" in name:
            raise IPAShapeRefusal(
                f"This IPA has a name with a backslash ({shown}), so Graft won't use it.", hint=IPA_HINT,
            )
        # Plain names only: unzip makes `./`, a leading `/`, `//` and `..` into
        # another path than the name says, which could hide a second app.
        if name.startswith("/") or any(part in ("", ".", "..") for part in name.removesuffix("/").split("/")):
            raise IPAShapeRefusal(
                f"This IPA has a name Graft takes only in its plain form ({shown}), so Graft won't use it.",
                hint=IPA_HINT,
            )
        # Twice in either reading: unzip's, where the first copy wins on the
        # Mac, and zipfile's, where Graft reads the last.
        keys = {("unzip", _norm(name)), ("zipfile", _norm(info.filename))}
        if keys & seen.keys():
            raise IPAShapeRefusal(
                f"This IPA holds {shown} twice, so Graft won't use it.", hint=IPA_HINT,
            )
        seen.update(dict.fromkeys(keys, name))
        parts = name.split("/")
        if len(parts) > 1 and parts[0].casefold() == "payload" and parts[1].casefold().endswith(".app"):
            apps.setdefault(_norm(parts[1]), parts[1])
            if len(apps) > 1:
                listed = ", ".join(Refusal(app).shown for app in apps.values())
                raise IPAShapeRefusal(
                    f"This IPA holds more than one app ({listed}), so Graft won't use it.", hint=IPA_HINT,
                )


def refuse_ipa_zip(zf: zipfile.ZipFile) -> None:
    """Raise `IPAValidationError` when `zf`, an IPA, has a member whose read
    can't be bounded (`zip_members`), a shape Graft and cyan would read as
    different apps (`refuse_ipa_shape`), or a link that isn't allowed. The
    first is asked first: a link's target is a member read."""
    refuse_ipa_shape(zf)
    odd = zip_members.first_unreadable(zf)
    if odd is not None:
        raise IPAValidationError(
            f"This IPA has a file compressed in a way Graft doesn't read ({Refusal(odd.filename).shown}), "
            "so Graft won't use it.",
            hint=COMPRESSION_HINT,
        )
    bad = refused_link(ipa_links(zf), home=_in_an_app)
    if bad is not None:
        raise IPAValidationError(ipa_message(Refusal(bad.name)), hint=IPA_HINT)


def refuse_ipa(path: Path) -> None:
    """Raise `IPAValidationError` when a link in the IPA at `path` isn't
    allowed, or it can't be read to tell. A missing file is left to the
    caller, which says so in its own words."""
    from .ipa_inspect import open_bounded  # here: ipa_inspect imports this module

    try:
        with open_bounded(path) as zf:
            refuse_ipa_zip(zf)
    except FileNotFoundError:
        return
    except IPAValidationError:
        raise
    except Exception as e:
        raise IPAValidationError(ipa_message(Refusal(None)), hint=IPA_HINT) from e


def refuse_ipa_unpacking(path: Path, into: Path) -> None:
    """Before cyan's `unzip`, which writes what a member's stream inflates to
    whatever it declares: raise `IPAValidationError` when a member of the IPA
    at `path` would unpack to more than it says (`zip_members.first_overlong`),
    or the declared sizes don't fit `into`'s volume
    (`zip_members.refuse_unpacking`). A missing file is left to the caller,
    as `refuse_ipa` leaves it."""
    from .ipa_inspect import open_bounded  # here: ipa_inspect imports this module

    try:
        with open_bounded(path) as zf, path.open("rb") as raw:
            overlong = zip_members.first_overlong(zf, raw)
            if overlong is not None:
                raise IPAValidationError(
                    f"This IPA has a file that unpacks to more than it says "
                    f"({Refusal(overlong.filename).shown}), so Graft won't use it.",
                    hint=IPA_HINT,
                )
            zip_members.refuse_unpacking(zf, into, label=path.name)
    except FileNotFoundError:
        return
    except IPAValidationError:
        raise
    except Exception as e:
        raise IPAValidationError(ipa_message(Refusal(None)), hint=IPA_HINT) from e


# --- A .deb -----------------------------------------------------------------------

#: How much of a stream `tar` looks at before it decides what the stream is,
#: and more: libarchive's uudecode looks for its `begin` line in the first
#: 128 KiB.
_HEAD = 256 * 1024
#: A line `tar` would take for the start of a uuencoded file, and decode
#: whatever followed in place of what Python reads there.
_UU_BEGIN = re.compile(rb"(?:\A|[\r\n])begin(?:-base64)? [0-7]{3} ")
#: Past this much unpacked, a data member is one Graft won't wait to read.
_MAX_UNPACKED = 4 * 1024**3
#: A GNU long-names member past this is no deb's.
_MAX_NAMES = 1024 * 1024
#: An octal number as tar tools write it, and every tool reads the same way:
#: Python's `int` alone takes `0_17` and tabs, which libarchive reads as 0.
_OCTAL = re.compile(rb" *[0-7]*[ \0]*")

#: The extended headers that can precede an entry, by what they set.
_PAX = (tarfile.XHDTYPE, tarfile.SOLARIS_XHDTYPE)
_GNU = (tarfile.GNUTYPE_LONGNAME, tarfile.GNUTYPE_LONGLINK)
_EXTENDED = (*_PAX, tarfile.XGLTYPE, *_GNU)
#: Global pax keys Python applies to every entry after them, and libarchive
#: doesn't apply at all.
_GLOBAL_KEYS = ("path", "linkpath", "size")


class _Unclear(Exception):
    """A data member that can't be checked as `tar` will read it."""


class _NoZstd(_Unclear):
    """A zstd data member, and no zstd module in this Python to read it with
    (`deb._zstd`): this Python's lack, where a damaged stream is the archive's."""


def _decimal(field: bytes) -> int | None:
    text = field.strip(b" ")
    return int(text) if text.isdigit() else None


def _compression(head: bytes) -> str | None:
    """What `tar` would decompress a stream starting `head` as, or None for
    none: "other" for a compression Python can't read."""
    if head.startswith(b"\x1f\x8b"):
        return "gz"
    if head.startswith(b"BZh"):
        return "bz2"
    if head.startswith(b"\xfd7zXZ\x00"):
        return "xz"
    if head.startswith(b"\x28\xb5\x2f\xfd"):
        return "zst"
    if head.startswith((b"\x04\x22\x4d\x18", b"\x02\x21\x4c\x18", b"\x89LZO", b"LZIP",
                        b"\x1f\x9d", b"\x1f\xa0", b"\xed\xab\xee\xdb", b"GRZipII", b"LRZI")):
        return "other"
    if len(head) >= 4 and 0x50 <= head[0] <= 0x5F and head[1:4] == b"\x2a\x4d\x18":
        return "other"  # a skippable frame, which zstd and lz4 both start with
    if len(head) >= 5 and head[0] <= 224:
        # libarchive's guess at a bare lzma stream: its first byte's range and
        # a dictionary size it knows.
        dictionary = int.from_bytes(head[1:5], "little")
        power = dictionary & (dictionary - 1) == 0 and 1 << 12 <= dictionary <= 1 << 27
        rounded = 0x300000 <= dictionary <= 0x3F00000 and dictionary % (1 << 20) == 0
        if power or rounded:
            return "lzma"
    return None


def _decompressed(raw: io.BufferedReader, kind: str | None):
    if kind is None:
        return raw
    if kind == "gz":
        return gzip.GzipFile(fileobj=raw)
    if kind == "bz2":
        return bz2.BZ2File(raw)
    if kind == "xz":
        return lzma.LZMAFile(raw, format=lzma.FORMAT_XZ)
    if kind == "lzma":
        return lzma.LZMAFile(raw, format=lzma.FORMAT_ALONE)
    if kind != "zst":
        raise _Unclear(f"a compression this Python can't read ({kind})")
    zstd = deb._zstd()
    if zstd is None:
        raise _NoZstd("zstd, which this Python has no module for")
    return zstd.open(raw, "rb")


class _Head(io.RawIOBase):
    """Reads through `stream`, keeping its first `_HEAD` bytes and counting the rest."""

    def __init__(self, stream) -> None:
        self._stream = stream
        self.head = bytearray()
        self._read = 0

    def readable(self) -> bool:
        return True

    def readinto(self, buffer) -> int:
        data = self._stream.read(len(buffer))
        size = len(data)
        buffer[:size] = data
        if len(self.head) < _HEAD:
            self.head += data[: _HEAD - len(self.head)]
        self._read += size
        if self._read > _MAX_UNPACKED:
            raise _Unclear("too big to check")
        return size


def _strict_tarinfo(chain: list[bytes]) -> type[tarfile.TarInfo]:
    """A `TarInfo` that records each header's type in `chain`, and refuses a
    header `tar` could read differently from Python: a first one that isn't
    ustar or GNU (which `tar` would read as tar ahead of any other format),
    or a size or checksum that isn't a plain octal number."""

    class Strict(tarfile.TarInfo):
        @classmethod
        def frombuf(cls, buf, encoding, errors):
            info = super().frombuf(buf, encoding, errors)
            if not chain and buf[257:262] != b"ustar":
                raise _Unclear("not a ustar or GNU tar")
            if not _OCTAL.fullmatch(buf[124:136]) or not _OCTAL.fullmatch(buf[148:156]):
                raise _Unclear("a number tar tools read differently")
            chain.append(info.type)
            return info

    return Strict


def _plain_chain(headers: list[bytes]) -> bool:
    """Whether the extended headers before an entry are ones every tar tool
    applies alike: one of each at most, and pax and GNU's not mixed, whose
    order Python and libarchive weigh differently."""
    extended = [h for h in headers if h in _EXTENDED]
    if len(extended) != len(set(extended)):
        return False
    if sum(h in _PAX for h in extended) > 1:
        return False
    return not (any(h in _PAX for h in extended) and any(h in _GNU for h in extended))


def _tar_links(raw: io.RawIOBase, member: str) -> list[Link]:
    """The links in a data member, read to its end as `tar` would. Raises
    when it can't be read that way."""
    stream = io.BufferedReader(raw)
    kind = _compression(stream.peek(16)[:16])
    if kind == "other":
        raise _Unclear(f"{member} uses a compression Python can't read")
    reader = _Head(_decompressed(stream, kind))
    chain: list[bytes] = []
    links: list[Link] = []
    with tarfile.open(fileobj=reader, mode="r|", tarinfo=_strict_tarinfo(chain)) as tar:
        mark = 0
        for count, entry in enumerate(tar):
            if count >= deb._MAX_DATA_ENTRIES:
                raise _Unclear("more entries than any tweak has")
            own, mark = chain[mark:], len(chain)
            pax = {**tar.pax_headers, **entry.pax_headers}
            if (
                not _plain_chain(own[:-1])
                or "size" in pax
                or any(key.startswith("GNU.sparse") for key in pax)
                or entry.issparse()
                # Where Python and libarchive disagree on whether data follows.
                or (not entry.isreg() and entry.size != 0)
                or (entry.isreg() and entry.name.endswith("/"))
            ):
                raise _Unclear(f"{member} has an entry tar tools read differently")
            if entry.issym() or entry.islnk():
                links.append(Link(entry.name, entry.linkname, hard=entry.islnk()))
        if any(key in tar.pax_headers for key in _GLOBAL_KEYS) or any(
            key.startswith("GNU.sparse") for key in tar.pax_headers
        ):
            raise _Unclear(f"{member} has a global header tar tools apply differently")
        # Nothing after the end of the archive but zeros: past a header Python
        # stops at, libarchive goes on looking for the next one.
        while chunk := tar.fileobj.read(64 * 1024):
            if chunk.strip(b"\0"):
                raise _Unclear(f"{member} has more after its end")
    head = bytes(reader.head)
    if _compression(head[:16]) is not None or _UU_BEGIN.search(head):
        raise _Unclear(f"{member} reads as something else to tar")
    return links


def _is_data(name: str) -> bool:
    """Whether cyan takes an `ar` member called `name` for the data member:
    it unpacks the .deb and then the first `data.*` it finds."""
    parts = _parts(name.split("\0", 1)[0])
    return len(parts) == 1 and parts[0].casefold().startswith("data.")


def deb_links(path: Path) -> list[Link] | None:
    """Every link in the .deb at `path`'s data members, or None when it can't
    be read whole: not an `ar` archive, one `tar` would read as something
    else, or a data member that isn't a tar Python can read to its end."""
    try:
        return _links_unless_no_zstd(path)
    except _NoZstd:
        return None


def _links_unless_no_zstd(path: Path) -> list[Link] | None:
    """`deb_links`, raising `_NoZstd` for a zstd data member this Python
    can't read, which a damaged one isn't."""
    try:
        handle = path.open("rb")
    except OSError:
        return None
    with handle:
        try:
            return _deb_links(handle)
        except _NoZstd:
            raise
        except Exception:
            return None


def _deb_links(handle) -> list[Link] | None:
    end = os.fstat(handle.fileno()).st_size
    head = handle.read(_HEAD)
    if not head.startswith(deb._AR_MAGIC):
        return None
    # `tar` takes a file for a uuencoded one, or for a tar whose first header
    # says ustar, ahead of taking it for an `ar` archive, so a .deb that is
    # both is unpacked as the other.
    if _UU_BEGIN.search(head) or head[257:262] == b"ustar":
        return None
    handle.seek(len(deb._AR_MAGIC))
    links: list[Link] = []
    names: bytes | None = None
    while True:
        header = handle.read(deb._AR_HEADER)
        if not header.strip(b"\n"):
            return links
        if len(header) < deb._AR_HEADER or header[58:60] != b"`\n":
            return None
        raw = header[0:16].decode("latin-1").rstrip(" ")
        size = _decimal(header[48:58])
        start = handle.tell()
        if size is None or start + size > end:
            return None
        name: str | None = raw
        at, length = start, size
        if raw == "//":  # GNU: the long names
            if size > _MAX_NAMES:
                return None
            names, name = handle.read(size), None
        elif raw in ("/", "/SYM64/") or raw.startswith("__.SYMDEF"):  # symbol tables
            name = None
        elif raw.startswith("#1/"):  # BSD: the name leads the data
            n = _decimal(raw[3:].encode("latin-1"))
            if n is None or n > size:
                return None
            name = handle.read(n).decode("latin-1")
            at, length = start + n, size - n
        elif raw.startswith("/"):  # GNU: an offset into the long names
            offset = _decimal(raw[1:].encode("latin-1"))
            if names is None or offset is None or offset >= len(names):
                return None
            name = names[offset:].split(b"\n", 1)[0].decode("latin-1").rstrip("/")
        elif raw.endswith("/"):
            name = raw[:-1]
        if name is not None and _is_data(name):
            handle.seek(at)
            member_head = handle.read(min(length, _HEAD))
            if _UU_BEGIN.search(member_head):
                return None
            handle.seek(at)
            links += _tar_links(deb._Window(handle, length), name)
        handle.seek(start + size + (size % 2))


def deb_refusal(path: Path) -> Refusal | None:
    """Why the .deb at `path` is refused, or None when its links are all
    allowed (the module's docstring)."""
    try:
        links = _links_unless_no_zstd(path)
    except _NoZstd:
        return Refusal(None, needs_zstd=True)
    if links is None:
        return Refusal(None)
    bad = refused_link(links, home=lambda parts: True)
    return None if bad is None else Refusal(bad.name)


def is_deb(path: Path) -> bool:
    """Whether cyan unpacks `path` as a .deb: by its name, which cyan goes by
    (case-sensitively; this is wider)."""
    return path.name.casefold().endswith(".deb")
