"""IPA inspection helpers: plist parsing, cryptid verification, version extraction."""

from __future__ import annotations

import errno
import json
import os
import plistlib
import shutil
import stat
import struct
import zipfile
import zlib
from collections.abc import Collection
from dataclasses import dataclass
from pathlib import Path
from typing import Any, BinaryIO

from . import macho, zip_members
from .archive_links import COMPRESSION_HINT, IPAShapeRefusal, Refusal, refuse_ipa_zip
from .errors import (
    NOT_LET_READ,
    IPAInspectionError,
    IPAUnusableError,
    IPAValidationError,
    not_let_read_hint,
)

IPA_ZIP_MAGIC = b"PK\x03\x04"


@dataclass
class IPAInfo:
    bundle_id: str
    version: str
    display_name: str
    executable: str
    info_plist_path_in_zip: str  # e.g. "Payload/Example.app/Info.plist"


#: The most of an Info.plist `describe_ipa` reads: a real one is a few KB, and
#: `plistlib` holds all of it (`capabilities.MAX_INFO_PLIST` caps its read too).
MAX_INFO_PLIST = 4 * 1024 * 1024

#: How much central directory `zipfile` is let read. It reads all of it at
#: once and holds every entry as an object (300,000 entries measured +181 MB),
#: and it reads entries until these bytes are used up, whatever count the end
#: record gives, so the bytes are the bound: the smallest entry is 47 of them,
#: about 357,000 at most. A real app's directory is a few MB.
MAX_CENTRAL_DIRECTORY = 16 * 1024 * 1024

#: The most links whose targets `describe_ipa` reads, through 2.4.1's
#: `archive_links.refuse_ipa_zip`. Each target is at most 4 KB
#: (`archive_links._MAX_TARGET`), so this bounds the reading at 4 MB. An iOS app
#: almost never carries a link.
MAX_LINKS = 1000

#: The most of the main executable `describe_ipa` inflates for its cryptid. A
#: thin binary's load commands are in its first few KB; a fat one is read
#: forward to each slice, so one whose slice starts later than this is left
#: unjudged (`encrypted` None), and staging and the build's verify stage judge
#: it, as they always have.
CRYPTID_READ_LIMIT = 64 * 1024 * 1024

#: `UIDeviceFamily`'s numbers Add App names; any other stays its number, as text.
_DEVICE_FAMILIES = {1: "iphone", 2: "ipad"}

_DAMAGED_HINT = "get a fresh copy of the IPA; it may not have finished downloading"


def unsafe_in_filename(value: str) -> bool:
    """Whether `value`, from a plist this project didn't write, could escape
    the cache as part of a staged file's name (`<bundle id>_<version>.ipa`)."""
    # And no control character: an escape in a staged file's name reaches
    # every line that prints the name.
    return any(bad in value for bad in ("/", "\\", "\0", "..")) or any(
        ord(c) < 0x20 or 0x7F <= ord(c) <= 0x9F for c in value)


def _info_plist_member(zf: zipfile.ZipFile) -> str | None:
    """The app's own `Payload/<App>.app/Info.plist`, the first in the archive."""
    for name in zf.namelist():
        if name.startswith("Payload/") and name.endswith(".app/Info.plist") and name.count("/") == 2:
            return name
    return None


def _central_directory_size(f: BinaryIO) -> tuple[int, int]:
    """(entries, bytes) of a zip's central directory, as `zipfile` will read
    it, before it reads any of it. Raises `zipfile.BadZipFile` when there is no
    end record (`damaged`).

    The numbers are `zipfile._EndRecData`'s, the end record `ZipFile` itself
    reads first: it takes the ZIP64 record whenever a ZIP64 locator sits
    before the plain end record, whatever the plain one says, and then reads
    and parses that many bytes of central directory. Judged on the plain
    record alone, a crafted IPA could pass small numbers there and have
    zipfile read a huge directory from the ZIP64 one. A private function, but
    Graft.app bundles its own Python 3.13, so the zipfile it runs is pinned
    (`tests/test_inspect_ipa.py` holds it to this reading).
    """
    endrec = zipfile._EndRecData(f)
    if endrec is None:
        raise zipfile.BadZipFile("no end of central directory record")
    return endrec[zipfile._ECD_ENTRIES_TOTAL], endrec[zipfile._ECD_SIZE]


def _os_refusal(path: Path, e: OSError) -> IPAUnusableError:
    """An OSError reading `path`, by its errno: nothing there, macOS not
    letting Graft read it (privacy settings, or the file's own permissions:
    `errors.NOT_LET_READ`), or anything else, which is damage."""
    if e.errno in (errno.ENOENT, errno.ENOTDIR):
        return IPAUnusableError("missing", f"no file at {path}")
    if e.errno in NOT_LET_READ:
        return IPAUnusableError(
            "not-allowed", f"macOS didn't let Graft read {path}",
            hint=not_let_read_hint(str(path), e.errno),
        )
    return IPAUnusableError("damaged", f"couldn't read {path}: {e.strerror or e}", hint=_DAMAGED_HINT)


@dataclass(frozen=True)
class IPADescription:
    """What `--inspect-ipa` says about an IPA (`describe_ipa`)."""

    size_bytes: int
    bundle_id: str
    #: `CFBundleShortVersionString`, else `CFBundleVersion`, else None.
    version: str | None
    display_name: str
    #: Which key `display_name` came from: `display_name`, `bundle_name`, or
    #: `bundle_id` when the bundle names itself neither way.
    name_source: str
    minimum_ios: str | None
    device_family: list[str]
    #: The main executable's cryptid is non-zero. None when that couldn't be
    #: judged: no executable, not a Mach-O the reader takes, or a slice past
    #: `CRYPTID_READ_LIMIT`.
    encrypted: bool | None


#: The most of a name read from an IPA (its display name, its minimum iOS)
#: that Graft keeps: a 3.5 MB `CFBundleDisplayName` became a 3.5 MB app key
#: and display name, and config.yaml 7 MB.
MAX_NAME = 256


def _text(value: Any) -> str | None:
    """A plist value as text, at most `MAX_NAME` of it, or None for one that
    isn't any: a hand-made Info.plist may hold a number where a string belongs
    (`read_info_plist`)."""
    if isinstance(value, bool):
        return None
    if isinstance(value, (str, int, float)):
        text = str(value).strip()[:MAX_NAME].strip()
        return text or None
    return None


#: What `read_info_plist` gives a field its Info.plist lacks, or holds as a
#: list or dictionary.
_MISSING_FIELD = {"bundle_id": "", "version": "unknown", "display_name": "Unknown",
                  "executable": "Unknown"}


def _scalar(value: Any) -> bool:
    """Not a list or a dictionary: a plist value whose text is bounded by its
    own size. A container's isn't: one list shared between parents is
    written out once per path by `str()`."""
    return not isinstance(value, (list, tuple, dict))


def _file_name(value: Any) -> str | None:
    """A plist string naming a file, as iOS takes it: exactly, never stripped.
    None for anything else, and for a name with a space at either end, which
    a stripped reading would take for another file than the one iOS runs."""
    if isinstance(value, str) and value and value == value.strip():
        return value
    return None


#: How many of `UIDeviceFamily`'s items are read: iOS names seven families,
#: and an app lists two or three. A crafted list of 310k ran past the app's
#: 30 s timeout when every item was read.
MAX_DEVICE_FAMILIES = 8


def _device_family(value: Any) -> list[str]:
    found: dict[str, None] = {}  # ordered, and a set's lookup
    for item in (value if isinstance(value, list) else [value])[:MAX_DEVICE_FAMILIES]:
        if isinstance(item, bool):
            continue
        if isinstance(item, int):
            number = item
        elif (isinstance(item, str) and item.strip().isascii() and item.strip().isdecimal()
              and len(item.strip()) <= 4):
            # Not `isdigit()`: "²" is a digit to it, and `int` refuses it. And
            # short: `int` refuses a run past 4300 digits, and no family is
            # more than one.
            number = int(item)
        else:
            continue
        found[_DEVICE_FAMILIES.get(number, str(number))] = None
    # No usable `UIDeviceFamily` is an iPhone app, as iOS reads it.
    return list(found) or ["iphone"]


def _read_plist(zf: zipfile.ZipFile, member: str, label: str) -> dict[str, Any]:
    too_big = IPAUnusableError("bad-info", f"{label}'s Info.plist is larger than an app's ever is")
    info = zf.getinfo(member)
    if not zip_members.readable(info):
        raise IPAUnusableError(
            "damaged", f"{label}'s Info.plist is compressed in a way Graft doesn't read", hint=COMPRESSION_HINT,
        )
    if info.file_size > MAX_INFO_PLIST:
        raise too_big
    with zf.open(member) as f:
        raw = f.read(MAX_INFO_PLIST + 1)
    if len(raw) > MAX_INFO_PLIST:
        raise too_big
    try:
        plist = plistlib.loads(raw)
    except Exception as e:  # XML or binary, any way it fails to parse (a binary one can recurse)
        raise IPAUnusableError("bad-info", f"{label}'s Info.plist can't be read: {e}") from e
    if not isinstance(plist, dict):
        raise IPAUnusableError("bad-info", f"{label}'s Info.plist isn't a dictionary")
    return plist


def _encrypted_in_place(zf: zipfile.ZipFile, app_dir: str, executable: str | None) -> bool | None:
    """Whether the main executable's cryptid is non-zero, read from its member
    in place and never more than `CRYPTID_READ_LIMIT` into it; None when that
    can't say. The build's verify stage still checks every binary."""
    if executable is None or Path(executable).name != executable:
        return None
    try:
        member = zf.getinfo(f"{app_dir}/{executable}")
    except KeyError:
        return None
    if not zip_members.readable(member):
        return None
    try:
        with zf.open(member) as f:
            ids = macho.cryptids_from(f, executable, min(member.file_size, CRYPTID_READ_LIMIT))
    except (macho.MachOError, OSError, EOFError, zipfile.BadZipFile, zlib.error,
            NotImplementedError, RuntimeError):
        return None
    return any(c != 0 for c in ids)


def describe_ipa(path: Path) -> IPADescription:
    """`path`'s app, from its Info.plist and its main executable's load
    commands, without unzipping it; or `IPAUnusableError`, saying why it can't
    be used.

    The zip's end record is read first, and `zipfile` reads the central
    directory only within `MAX_CENTRAL_DIRECTORY`. Then
    2.4.1's link check runs (at most `MAX_LINKS` targets read), and only the
    members asked for are read: the plist (at most `MAX_INFO_PLIST`) and the
    executable's head (at most `CRYPTID_READ_LIMIT`). So a large IPA costs
    about what a small one does, and nothing is written to disk.
    """
    try:
        return _describe(path)
    except IPAUnusableError:
        raise
    except OSError as e:
        raise _os_refusal(path, e) from e
    except (zipfile.BadZipFile, zlib.error, EOFError, NotImplementedError, RuntimeError,
            ValueError, struct.error) as e:
        # ValueError includes UnicodeDecodeError: zipfile decoding an entry's
        # name that has the UTF-8 flag and isn't UTF-8.
        raise IPAUnusableError("damaged", f"{path.name} is damaged: {e}", hint=_DAMAGED_HINT) from e


def _describe(path: Path) -> IPADescription:
    """`describe_ipa`'s reading. Every exception it doesn't raise as an
    `IPAUnusableError` itself, `describe_ipa` sorts by kind."""
    # `stat`, not `is_file()`: on Python 3.13 `is_file()` raises PermissionError
    # rather than answering, and every OSError here is sorted (`_os_refusal`).
    info = path.stat()
    if not stat.S_ISREG(info.st_mode):
        # There, but not a file: a folder or an .app bundle dropped. Not
        # "missing", which the app says as "can't find that file anymore".
        raise IPAUnusableError("not-ipa", f"{path.name} isn't an IPA", hint="Graft takes a .ipa file")
    if path.suffix.lower() != ".ipa":
        raise IPAUnusableError("not-ipa", f"{path.name} isn't an IPA", hint="Graft takes a .ipa file")
    with path.open("rb") as f:
        if f.read(4) != IPA_ZIP_MAGIC:
            raise IPAUnusableError(
                "not-ipa", f"{path.name} isn't an IPA: it isn't a zip archive",
                hint="the file may be an HTML error page or a partial download",
            )
        entries, cd_bytes = _central_directory_size(f)
    if cd_bytes > MAX_CENTRAL_DIRECTORY:
        raise IPAUnusableError(
            "damaged", f"{path.name} lists {entries} entries in {cd_bytes} bytes, more than any app",
            hint=_DAMAGED_HINT,
        )
    with zipfile.ZipFile(path) as zf:
        # Before any member is read: zipfile bounds a read only for stored and
        # deflated members (`zip_members`).
        odd = zip_members.first_unreadable(zf)
        if odd is not None:
            raise IPAUnusableError(
                "damaged", f"{path.name} has a file compressed in a way Graft doesn't read "
                f"({Refusal(odd.filename).shown})", hint=COMPRESSION_HINT,
            )
        # 2.4.1's rule for links (`archive_links`), before any member is read:
        # what cyan does with the app goes through them. Their count is bounded
        # first, since each one's target is a member read.
        links = sum(1 for entry in zf.infolist() if stat.S_ISLNK(entry.external_attr >> 16))
        if links > MAX_LINKS:
            raise IPAUnusableError(
                "unsafe-links", f"{path.name} holds {links} links, more than an app ever does",
            )
        try:
            refuse_ipa_zip(zf)
        except IPAShapeRefusal as e:
            # Two apps, a name twice, a backslash: not a link, and not damaged
            # either. A repack's mistake, which its message names, and the app
            # shows that message as it is.
            raise IPAUnusableError("bad-layout", e.message, hint=e.hint) from e
        except IPAValidationError as e:
            raise IPAUnusableError("unsafe-links", e.message, hint=e.hint) from e
        info_path = _info_plist_member(zf)
        if info_path is None:
            raise IPAUnusableError(
                "no-app", f"{path.name} has no app in it (no Payload/<App>.app/Info.plist)",
            )
        plist = _read_plist(zf, info_path, path.name)
        # The bundle id and the version as `read_info_plist` reads them, which
        # `--provide-ipa` validates and stages by: never stripped, so the app
        # added is the app the IPA can be staged for.
        # Text only, never `str()` of whatever the plist holds: a binary plist
        # can share one list between parents, which `str()` writes out once
        # per path, 2^depth times (a 200-byte plist, seconds and 37 MB).
        raw_id = plist.get("CFBundleIdentifier")
        if not raw_id:
            raise IPAUnusableError("bad-info", f"{path.name}'s Info.plist has no CFBundleIdentifier")
        if not isinstance(raw_id, str):
            raise IPAUnusableError("bad-info", f"{path.name}'s CFBundleIdentifier isn't text")
        bundle_id = raw_id
        if bundle_id != bundle_id.strip():
            raise IPAUnusableError("bad-info", f"{path.name}'s bundle id {bundle_id!r} has spaces around it")
        raw_version = plist.get("CFBundleShortVersionString") or plist.get("CFBundleVersion")
        if raw_version and not _scalar(raw_version):
            raise IPAUnusableError("bad-info", f"{path.name}'s version isn't text")
        version = str(raw_version) if raw_version else None
        # Staged as `<bundle id>_<version>.ipa`: past a file name's 255 bytes
        # the add would go through and the staging fail.
        if len(f"{bundle_id}_{version or ''}.ipa".encode()) > 255:
            raise IPAUnusableError("bad-info", f"{path.name}'s bundle id and version are too long to stage")
        for what, value in (("bundle id", bundle_id), ("version", version)):
            if value is not None and unsafe_in_filename(value):
                raise IPAUnusableError(
                    "bad-info", f"{path.name}'s {what} {value!r} can't be used in a file name",
                    hint="this IPA's Info.plist is malformed or was made to escape the cache",
                )
        display_name, name_source = bundle_id, "bundle_id"
        for key, source in (("CFBundleDisplayName", "display_name"), ("CFBundleName", "bundle_name")):
            if (text := _text(plist.get(key))) is not None:
                display_name, name_source = text, source
                break
        encrypted = _encrypted_in_place(
            zf, info_path.rsplit("/", 1)[0], _file_name(plist.get("CFBundleExecutable")),
        )
    return IPADescription(
        size_bytes=info.st_size, bundle_id=bundle_id, version=version, display_name=display_name,
        name_source=name_source, minimum_ios=_text(plist.get("MinimumOSVersion")),
        device_family=_device_family(plist.get("UIDeviceFamily")), encrypted=encrypted,
    )


def verify_zip(ipa: Path) -> None:
    """Verify the file is at least a zip archive."""
    if not ipa.exists():
        raise IPAInspectionError(f"IPA not found: {ipa}")
    with ipa.open("rb") as f:
        magic = f.read(4)
    if magic != IPA_ZIP_MAGIC:
        raise IPAInspectionError(
            f"{ipa} does not look like a valid IPA (bad zip magic)",
            hint="the file may be an HTML error page, a partial download, or corrupted",
        )


def open_bounded(ipa: Path) -> zipfile.ZipFile:
    """`zipfile.ZipFile(ipa)`, once its end record says the central directory
    is within `MAX_CENTRAL_DIRECTORY`: `zipfile` reads and holds all of it at
    open. For every open of an IPA from anywhere (`--provide-ipa`'s reads, the
    link check); `describe_ipa` checks the same before its own."""
    with ipa.open("rb") as f:
        entries, cd_bytes = _central_directory_size(f)
    if cd_bytes > MAX_CENTRAL_DIRECTORY:
        raise IPAInspectionError(
            f"{ipa.name} lists {entries} entries in {cd_bytes} bytes, more than any app",
            hint=_DAMAGED_HINT,
        )
    return zipfile.ZipFile(ipa)


def read_info_plist(ipa: Path) -> IPAInfo:
    """Open the IPA without extracting and parse Payload/<App>.app/Info.plist,
    read bounded (`open_bounded`, `MAX_INFO_PLIST`) and parsed from bytes:
    a binary plist's reader seeks backwards, which on a compressed stream
    re-reads it from the start each time."""
    verify_zip(ipa)
    try:
        with open_bounded(ipa) as zf:
            info_path = _info_plist_member(zf)
            if info_path is None:
                raise IPAInspectionError(
                    f"could not find Payload/<App>.app/Info.plist inside {ipa}"
                )
            member = zf.getinfo(info_path)
            if not zip_members.readable(member):
                raise IPAInspectionError(
                    f"Info.plist in {ipa} is compressed in a way Graft doesn't read"
                )
            too_big = IPAInspectionError(f"Info.plist in {ipa} is larger than an app's ever is")
            if member.file_size > MAX_INFO_PLIST:
                raise too_big
            with zf.open(member) as f:
                raw = f.read(MAX_INFO_PLIST + 1)
            if len(raw) > MAX_INFO_PLIST:
                raise too_big
            plist = plistlib.loads(raw)
    except zipfile.BadZipFile as e:
        raise IPAInspectionError(f"{ipa} is not a valid zip archive: {e}") from e

    raw_bundle_id = plist.get("CFBundleIdentifier")
    # Checked for truthiness before coercion, deliberately: `str(0)` and
    # `str([])` are both truthy strings, and coercing first would make this
    # guard blind to the falsy values it exists to reject. `raw_bundle_id`
    # itself is exactly as free to be a non-string legal plist value as the
    # other three fields below — see the coercion paragraph there for why.
    # A list or dictionary is no bundle id, and `str()` of a shared nest is
    # unbounded (`_scalar`).
    if not raw_bundle_id or not _scalar(raw_bundle_id):
        raise IPAInspectionError(f"Info.plist in {ipa} has no CFBundleIdentifier")

    fields = {
        "bundle_id": raw_bundle_id,
        "version": (
            plist.get("CFBundleShortVersionString")
            or plist.get("CFBundleVersion")
            or "unknown"
        ),
        "display_name": (
            plist.get("CFBundleDisplayName") or plist.get("CFBundleName") or "Unknown"
        ),
        "executable": plist.get("CFBundleExecutable") or "Unknown",
    }
    # None of these four is guaranteed to be a string — each is a bare
    # `plist.get(...)`, and every one is exactly as free to be a plist
    # integer, array or dict as any other. A hand-copied file is under no
    # obligation to have a well-typed Info.plist at all, and `find_in_cache`'s
    # third match strategy exists precisely to accept one. Coerced once, here,
    # rather than essayed field by field — each field's own consumer assumes a
    # string, and where an uncoerced value's failure mode is worth naming:
    #   - `bundle_id`: `find_in_cache` compares it directly against a
    #     configured bundle id, so an uncoerced non-string is silently unequal
    #     to every one and the file is skipped there too.
    #   - `display_name`: reaches `--staged-ipas`'s wire format untouched;
    #     `StagedIPARecord`'s `String`-typed decode throws, `compactMap { try?
    #     }` drops the record, and `StagedIPAStore`'s count check then
    #     refuses to publish anything at all — one bad plist going
    #     permanently dark for the whole feature.
    #   - `executable`: never reaches that wire format, but does reach
    #     `IPAInfoMemo`'s entries via `getattr(info, field)`, and
    #     `IPAInfoMemo.save()`'s `json.dumps` cannot serialize a raw
    #     `datetime` (a legal `<date>` `CFBundleExecutable`) — which used to
    #     crash `_do_staged_ipas` from `finally: memo.save()` mid-stream,
    #     before the `staged-ipas-end` sentinel. See `ipa_memo.save`'s own
    #     doc for the rest of that fix.
    values = {field: str(value) if _scalar(value) else _MISSING_FIELD[field]
              for field, value in fields.items()}
    # A name is shown, and goes into config.yaml: at most `MAX_NAME` of it.
    # (The bundle id and version name files, so `validate_ipa` refuses a
    # long one rather than cut it.)
    values["display_name"] = values["display_name"][:MAX_NAME]
    return IPAInfo(
        # A list or dictionary reads as the field's default, as an absent one
        # does: never `str()` of it (`_scalar`).
        **values,
        info_plist_path_in_zip=info_path,
    )



#: The most of an output's Info.plist `read_info_dict` reads (as
#: `capabilities.MAX_INFO_PLIST`): a real one is a few KB.
_MAX_INFO_PLIST = 4 * 1024 * 1024


def read_info_dict(ipa: Path) -> tuple[dict[str, Any], str, list[str]]:
    """The main app's whole Info.plist, its folder in the archive
    (`Payload/Example.app/`), and every name in the archive: what
    `cyan_runner.verify_applied` reads to check cyan did what it was asked."""
    verify_zip(ipa)
    try:
        with zipfile.ZipFile(ipa) as zf:
            names = zf.namelist()
            info_path = next(
                (n for n in names if n.startswith("Payload/") and n.endswith(".app/Info.plist")
                 and n.count("/") == 2),
                None,
            )
            if info_path is None:
                raise IPAInspectionError(f"could not find Payload/<App>.app/Info.plist inside {ipa}")
            info = zf.getinfo(info_path)
            # As every other read of an Info.plist: only a member whose read
            # can be bounded, and read to one byte past the cap.
            if not zip_members.readable(info):
                raise IPAInspectionError(f"the Info.plist in {ipa} is compressed in a way Graft doesn't read")
            with zf.open(info) as f:
                data = f.read(_MAX_INFO_PLIST + 1)
            if len(data) > _MAX_INFO_PLIST:
                raise IPAInspectionError(f"the Info.plist in {ipa} is larger than any app's")
            plist = plistlib.loads(data)
    except zipfile.BadZipFile as e:
        raise IPAInspectionError(f"{ipa} is not a valid zip archive: {e}") from e
    except (plistlib.InvalidFileException, ValueError) as e:
        raise IPAInspectionError(f"the Info.plist in {ipa} doesn't parse: {e}") from e
    if not isinstance(plist, dict):
        raise IPAInspectionError(f"the Info.plist in {ipa} isn't a dictionary")
    return plist, info_path[: -len("Info.plist")], names


def list_macho_in_extract(extract_dir: Path) -> list[Path]:
    """Find Mach-O binaries inside an extracted IPA directory.

    Targets the main app binary plus those under Frameworks/, PlugIns/, and Extensions/.
    Identification is via the Mach-O magic bytes — fast and reliable.
    """
    macho_magics = {
        b"\xca\xfe\xba\xbe",  # fat
        b"\xbe\xba\xfe\xca",  # fat (swapped)
        b"\xca\xfe\xba\xbf",  # fat64
        b"\xcf\xfa\xed\xfe",  # 64-bit
        b"\xfe\xed\xfa\xcf",  # 64-bit (swapped)
        b"\xce\xfa\xed\xfe",  # 32-bit
        b"\xfe\xed\xfa\xce",  # 32-bit (swapped)
    }
    results: list[Path] = []
    payload = extract_dir / "Payload"
    if not payload.exists():
        return results
    for p in payload.rglob("*"):
        # `is_file()` follows symlinks, and `extract_ipa` now materialises real
        # ones — so a framework's `Y -> Versions/A/Y` was counted as a second
        # Mach-O, inflating the "(N binaries, cryptid 0)" line, reading one file
        # twice, and handing `normalize_exec_bits` a link to chmod
        # *through*. The link's target is inside the bundle and gets walked on
        # its own account.
        if p.is_symlink() or not p.is_file():
            continue
        # Heuristic: only inspect files in app bundles / frameworks / plugins / extensions.
        s = str(p)
        if not any(
            seg in s
            for seg in (".app/", ".framework/", ".appex/", "/PlugIns/", "/Extensions/")
        ):
            continue
        # Skip clearly-not-binary files by extension.
        if p.suffix.lower() in {
            ".png",
            ".jpg",
            ".jpeg",
            ".plist",
            ".strings",
            ".car",
            ".nib",
            ".storyboardc",
            ".json",
            ".html",
            ".css",
            ".js",
            ".ttf",
            ".otf",
            ".mp3",
            ".mp4",
            ".webp",
            ".lproj",
            ".xib",
            ".pdf",
        }:
            continue
        try:
            with p.open("rb") as f:
                head = f.read(4)
        except OSError:
            # Listed, not skipped: a file that can't be read can't be shown
            # to be no binary, and leaving it out read as "decrypted" for an
            # app still at cryptid 1 (review #17). The reader then fails on
            # it by name.
            results.append(p)
            continue
        if head in macho_magics:
            results.append(p)
    return results


#: Bundles the OS loads code from by `CFBundleExecutable`.
_CODE_BUNDLES = (".app", ".appex", ".framework")


def _declared_executables(extract_dir: Path) -> list[tuple[Path, str]]:
    """`(bundle, CFBundleExecutable)` for every app, extension, framework and
    Watch app under Payload whose Info.plist names one.

    Read from Info.plist rather than recognized by name or magic, because the
    listing passes over a name ending `.js`, and a binary the reader can't
    take drops out of it: either way an encrypted binary went unchecked and
    the IPA read as decrypted (review #17, re-check #9/#10). A bundle with no
    readable Info.plist names nothing and is left to the listing.
    """
    payload = extract_dir / "Payload"
    if not payload.is_dir():
        return []
    found: list[tuple[Path, str]] = []
    bundles = sorted(
        p for p in payload.rglob("*")
        if p.suffix.lower() in _CODE_BUNDLES and not p.is_symlink() and p.is_dir()
    )
    for bundle in bundles:
        try:
            with (bundle / "Info.plist").open("rb") as f:
                info = plistlib.load(f)
        except Exception:  # no plist, no name to check by
            continue
        name = info.get("CFBundleExecutable") if isinstance(info, dict) else None
        if isinstance(name, str) and name:
            found.append((bundle, name))
    return found


def _executable_file(extract_dir: Path, bundle: Path, name: str) -> Path:
    """The file `bundle`'s `CFBundleExecutable` names, followed through a link
    that stays inside the extracted tree; raises if there is none."""
    where = bundle.relative_to(extract_dir).as_posix()
    if Path(name).name != name:
        raise IPAInspectionError(
            f"{where} names {name!r} as its executable, which is not a file name"
        )
    declared = bundle / name
    if not declared.is_symlink():
        if not declared.is_file():
            raise IPAInspectionError(
                f"{where} names {name} as its executable, but there is no such file"
            )
        return declared
    root = Path(os.path.realpath(extract_dir))
    target = Path(os.path.realpath(declared))
    if not target.is_relative_to(root):
        raise IPAInspectionError(
            f"{where}'s executable {name} is a link to a file outside the app"
        )
    if not target.is_file():
        raise IPAInspectionError(
            f"{where} names {name} as its executable, but there is no such file"
        )
    # Spelled under `extract_dir`, as the listing spells everything else.
    return extract_dir / target.relative_to(root)


@dataclass
class CryptidResult:
    binary: Path
    cryptids: list[int]  # one per architecture / LC_ENCRYPTION_INFO command

    @property
    def is_decrypted(self) -> bool:
        # Some binaries have no encryption load command at all (e.g. some bundled
        # frameworks) — in that case cryptids will be empty, which we treat as fine.
        return all(c == 0 for c in self.cryptids)


def check_cryptid(binary: Path) -> CryptidResult:
    """Every `cryptid` in `binary`'s LC_ENCRYPTION_INFO(_64) commands, read
    directly from its load commands (`macho`), with no `otool` and no Xcode
    Command Line Tools."""
    try:
        return CryptidResult(binary=binary, cryptids=macho.cryptids(binary))
    except macho.MachOError as e:
        raise _unreadable(binary, e) from e


def _unreadable(binary: Path, e: macho.MachOError) -> IPAInspectionError:
    return IPAInspectionError(f"couldn't read {binary.name}'s load commands: {e}")


def verify_decrypted(extract_dir: Path) -> list[CryptidResult]:
    """Inspect every Mach-O binary in the extracted IPA. Returns the per-binary results.

    Caller decides what to do with cryptid != 0 (warn vs. abort).

    `list_macho_in_extract` picks files by their first four bytes, and a Java
    `.class` file starts `cafebabe` like a fat binary. A file the reader finds
    is no Mach-O at all (`macho.NotMachO`) is left out: not failed, and not
    counted in "(N binaries, cryptid 0)". Any other read failure is a real
    Mach-O whose load commands are broken, and raises: it must never read as
    decrypted. So does a file that can't be read at all.

    Every bundle's executable — the app's, and each extension's, framework's
    and Watch app's — is checked whatever its name, and must be among the
    results: one that is missing, links out of the app, or is no Mach-O the
    reader can take raises rather than drop out. Nothing that names itself
    the code of a bundle can be passed over and read as decrypted.
    """
    binaries = list_macho_in_extract(extract_dir)
    seen = {os.path.realpath(b) for b in binaries}
    required: dict[str, str] = {}  # realpath -> how an error names it
    for bundle, name in _declared_executables(extract_dir):
        binary = _executable_file(extract_dir, bundle, name)
        real = os.path.realpath(binary)
        required[real] = f"{bundle.relative_to(extract_dir).as_posix()}'s executable {name}"
        if real not in seen:
            seen.add(real)
            binaries.append(binary)
    results: list[CryptidResult] = []
    passed_over: dict[str, str] = {}  # realpath -> why it was left out
    for binary in binaries:
        try:
            cryptids = macho.cryptids(binary)
        except macho.NotMachO as e:
            passed_over[os.path.realpath(binary)] = f"it isn't a Mach-O file Graft can read ({e})"
            continue
        except macho.MachOError as e:
            raise _unreadable(binary, e) from e
        results.append(CryptidResult(binary=binary, cryptids=cryptids))
    # The invariant, asked of the results rather than trusted to the loop: a
    # bundle's executable that is not among them is an error, never an empty
    # list that reads "0 binaries, cryptid 0".
    checked = {os.path.realpath(r.binary) for r in results}
    for real, what in required.items():
        if real not in checked:
            why = passed_over.get(real, "it was never read")
            raise IPAInspectionError(
                f"{what} couldn't be checked for encryption: {why}"
            )
    return results


def extract_ipa(ipa: Path, target_dir: Path) -> Path:
    """Extract an IPA into target_dir, preserving file modes. Returns target_dir.

    `extractall` alone is not enough, and the difference is not cosmetic.
    Python's zipfile deliberately does not restore permissions: a 0755 entry
    comes back out as 0644. That was harmless while every consumer only *read*
    the tree — but `repack_ipa` writes it back into an installable archive, and
    `ZipFile.write` faithfully stores whatever mode it finds. The result was a
    stripped IPA whose main binary was not executable: it verified cryptid 0,
    signed cleanly, installed, and then would not launch, with nothing between
    here and the phone able to explain why.

    Symlinks get the same treatment for the same reason. `extractall` writes
    one as a regular file containing its target path, so a round trip through
    here silently turns a link into a text file. iOS bundles are flat and
    rarely contain any, which is exactly why this would have gone unnoticed.
    Only a link that points down inside its app is restored: an IPA with any
    other is refused before anything is extracted (`archive_links`), since
    what reads the tree afterwards follows its links.
    """
    verify_zip(ipa)
    target_dir.mkdir(parents=True, exist_ok=True)
    try:
        with zipfile.ZipFile(ipa) as zf:
            refuse_ipa_zip(zf)
            # zipfile writes each member's declared size, no more: those,
            # against the room on the volume (`zip_members.refuse_unpacking`).
            zip_members.refuse_unpacking(zf, target_dir, label=ipa.name)
            zf.extractall(target_dir)
            root = target_dir.resolve()
            for info in zf.infolist():
                mode = info.external_attr >> 16
                if not mode:
                    # Written by a tool that stored no mode (or on Windows).
                    # Nothing to restore, and forcing a default would be a
                    # guess about a bundle we did not create.
                    continue
                # Rebuilt from the *raw* archive name, which `extractall` has
                # already refused to honour if it escapes the directory — so a
                # `../../x` entry names a file this loop would `unlink` outside
                # the tree it was handed, and an IPA is not a trusted archive.
                # Anything that does not land under `target_dir` is something
                # `extractall` put elsewhere, and is not ours to touch.
                target = target_dir / info.filename
                try:
                    resolved = target.resolve()
                    resolved.relative_to(root)
                except (OSError, ValueError):
                    continue
                if stat.S_ISLNK(mode):
                    # `is_symlink` guards a re-extraction over an existing tree:
                    # the link is already a link, and `read_text` would follow it
                    # to its target's contents.
                    if target.is_symlink() or not target.is_file():
                        continue
                    link_to = target.read_text()
                    target.unlink()
                    target.symlink_to(link_to)
                elif target.is_file() and not target.is_symlink():
                    # Plus owner-read, whatever the entry says: a binary stored
                    # without it (the decimal-for-octal `0o100000 | 755`
                    # slip is owner -wx) came out unreadable, and an unread
                    # binary was never checked for encryption (review #17).
                    os.chmod(target, stat.S_IMODE(mode) | stat.S_IRUSR)
    except zipfile.BadZipFile as e:
        raise IPAInspectionError(f"{ipa} is corrupt: {e}") from e
    return target_dir


def normalize_exec_bits(extract_dir: Path) -> list[Path]:
    """Give every Mach-O the execute bit iOS installs it with. Returns what changed.

    The device is the authority, and it is unambiguous — an installed app binary
    is `-rwxr-xr-x`, owned by `_installd`. Dumps do not always match it:
    frida-ios-dump packages the main binary `0o655`, which has execute for group
    and other but *not* for the owner, and Python's `extractall` produces `0o644`,
    which has it for nobody.

    Whether a given install path cares is not something this can know — a
    LiveContainer guest is `dlopen`ed rather than executed, so the bit is
    inert there, while an ordinary sideload runs it. Which is the argument for
    normalizing rather than reasoning: it costs nothing, it removes a variable
    that differs by backend, and it makes the staged bundle match the one the
    phone already has.

    Bits are only ever added. A dump is not the place to decide a file should
    lose a permission it arrived with.
    """
    fixed: list[Path] = []
    for binary in list_macho_in_extract(extract_dir):
        mode = stat.S_IMODE(binary.stat().st_mode)
        if mode & 0o111 == 0o111:
            continue
        os.chmod(binary, mode | 0o111)
        fixed.append(binary)
    return fixed


def appex_of(binary: Path, extract_dir: Path) -> Path | None:
    """The `.appex` bundle a binary lives in, or None if it isn't in one.

    Walks up from the binary rather than pattern-matching the path, so a
    framework nested *inside* an extension
    (`X.appex/Frameworks/Y.framework/Y`) is correctly attributed to the
    extension that carries it — the case a `PlugIns/*.appex/<name>` glob
    misses, and the one where getting it wrong means stripping a bundle whose
    main binary was fine.
    """
    for parent in binary.parents:
        if parent == extract_dir:
            return None
        if parent.suffix == ".appex":
            return parent
    return None


#: Extension points where the extension *is* the product.
#:
#: Dropping an app extension normally costs a widget or a share-sheet entry —
#: annoying, not fatal, and worth it for a build that exists. For these it is
#: not a trade: the host app is a settings screen, and everything the user
#: installed it for lives in the extension. Measured on a real sweep of 26 apps,
#: stripping left a content blocker at 0.1 MB and a VPN app at 0.7 MB, both reported as
#: successful dumps. Neither backend can rescue them — a Safari content blocker
#: and a packet-tunnel extension are not processes anything can launch on
#: demand, so bagbak hangs on them too (verified: 27s and 58s to a timeout).
#:
#: Judged by `NSExtensionPointIdentifier` — Apple's own declaration of what an
#: extension plugs into — rather than by name or size, either of which would be
#: a guess about every app that ships one. The values below were read off the
#: device rather than remembered.
ESSENTIAL_EXTENSION_POINTS = {
    "com.apple.Safari.content-blocker",           # a content blocker is its extension
    "com.apple.networkextension.packet-tunnel",   # a VPN app's tunnel is its extension
    "com.apple.networkextension.app-proxy",
    "com.apple.networkextension.filter-data",
    "com.apple.networkextension.filter-control",
    "com.apple.keyboard-service",                 # a keyboard is its extension
}

#: Extension points that carry a headline feature without being the whole app.
#:
#: A password manager without `com.apple.authentication-services-credential-provider-ui`
#: still shows you your vault; it just cannot fill anything in. That is a real
#: loss and worth naming loudly, but refusing the dump over it would cost the
#: one-click path for an app that remains useful.
#: Extension points that carry a headline feature without being the whole app,
#: mapped to what the user loses in words they will recognize.
#:
#: A password manager without its credential provider still shows you your vault; it just
#: cannot fill anything in. Refusing the dump over that would cost the one-click
#: path for an app that remains useful — but "AutoFillExtension.appex
#: was removed" is a filename, where "password autofill will not work" is the
#: thing they notice next Tuesday and blame on whatever tweak was injected.
EXTENSION_CAPABILITY = {
    "com.apple.authentication-services-credential-provider-ui": "password autofill",
    "com.apple.Safari.extension": "the Safari extension",
    "com.apple.Safari.web-extension": "the Safari extension",
    "com.apple.fileprovider-nonui": "the Files app integration",
    "com.apple.fileprovider-actionsui": "the Files app integration",
    "com.apple.identitylookup.message-filter": "SMS filtering",
    "com.apple.callkit.call-directory": "call blocking",
    "com.apple.photo-editing": "editing from the Photos app",
    "com.apple.broadcast-services-upload": "screen broadcasting",
    "com.apple.intents-service": "Siri and Shortcuts",
    # An app whose product *is* its iMessage app loses everything here; one that
    # merely ships a sticker pack loses a feature. Named rather than refused,
    # because the identifier cannot tell those two apart.
    "com.apple.message-payload-provider": "the iMessage app",
    "com.apple.PassKit.issuer-provisioning": "adding cards to Apple Wallet",
    "com.apple.PassKit.issuer-provisioning.authorization": "adding cards to Apple Wallet",
}

MAJOR_EXTENSION_POINTS = set(EXTENSION_CAPABILITY)


def extension_point(appex: Path) -> str | None:
    """What an `.appex` plugs into, from its own Info.plist.

    Two keys, because Apple changed where this lives. The classic dictionary is
    `NSExtension.NSExtensionPointIdentifier`; an ExtensionKit extension (iOS 16
    and later — App Intents, controls) declares
    `EXAppExtensionAttributes.EXExtensionPointIdentifier` instead and has no
    `NSExtension` at all. Reading only the old key made every modern extension
    look like one we knew nothing about — which, with unknown treated as
    essential, refused to dump an app over its App Intents bundle.

    None when neither key is present or the plist cannot be read.
    """
    try:
        with (appex / "Info.plist").open("rb") as fh:
            plist = plistlib.load(fh)
    except (OSError, ValueError):
        return None
    point = (
        plist.get("NSExtension", {}).get("NSExtensionPointIdentifier")
        or plist.get("EXAppExtensionAttributes", {}).get("EXExtensionPointIdentifier")
    )
    return str(point) if point else None


def lost_capabilities(appexes) -> list[str]:
    """Plain-language names for what removing these extensions costs.

    Only the ones with a name worth saying: a widget that goes missing is
    visibly missing, while autofill silently stops being offered.
    """
    out = []
    for appex in appexes:
        name = EXTENSION_CAPABILITY.get(extension_point(appex) or "")
        if name and name not in out:
            out.append(name)
    return out


def extension_importance(appex: Path) -> str:
    """`"essential"`, `"major"` or `"cosmetic"` — how much removing it costs."""
    point = extension_point(appex)
    if point is None or point in ESSENTIAL_EXTENSION_POINTS:
        return "essential"
    if point in MAJOR_EXTENSION_POINTS:
        return "major"
    return "cosmetic"


def repack_ipa(extract_dir: Path, output_ipa: Path) -> Path:
    """Zip an extracted tree back into an IPA.

    `ZIP_DEFLATED` at the default level, matching what the App Store ships and
    what cyan produces; stored-uncompressed would double the size of a dump for
    no gain.

    Modes and symlinks are carried through, because this archive gets signed and
    installed. `ZipFile.write` preserves the mode it finds on disk, so this is
    only correct in company with `extract_ipa` restoring them on the way in —
    the pair is the contract, and either half alone loses the executable bit on
    every Mach-O in the bundle.
    """
    output_ipa.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(output_ipa, "w", zipfile.ZIP_DEFLATED) as zf:
        for path in sorted(extract_dir.rglob("*")):
            if path.is_symlink():
                info = zipfile.ZipInfo(str(path.relative_to(extract_dir)))
                info.create_system = 3  # Unix, so the mode below is honoured
                info.external_attr = (stat.S_IFLNK | 0o777) << 16
                zf.writestr(info, os.readlink(path))
            elif path.is_file():
                zf.write(path, path.relative_to(extract_dir))
    return output_ipa


#: The two things in an App Store IPA that identify the Apple ID that bought
#: it: `iTunesMetadata.plist` at the root (the account's email and ids), and an
#: `SC_Info/` directory in the app and in each extension (the FairPlay license
#: issued to that account). Nothing a build or a device needs.
ACCOUNT_METADATA = "itunesmetadata.plist"
LICENSE_DIR = "sc_info"


def _is_account_data(name: str) -> bool:
    """Whether the zip entry `name` is one of them. Case-insensitively, as
    the volumes these unpack onto are."""
    parts = [p.casefold() for p in name.removeprefix("./").split("/")]
    if parts == [ACCOUNT_METADATA]:
        return True
    # Directory entries end in "/", so their last part is empty.
    return LICENSE_DIR in parts[:-1] or parts[-1] == LICENSE_DIR


def account_data_in(ipa: Path) -> list[str]:
    """The entries of `ipa` that identify the account it was bought with."""
    with zipfile.ZipFile(ipa) as zf:
        return [n for n in zf.namelist() if _is_account_data(n)]


def sealed_account_data(ipa: Path) -> set[str]:
    """The account-data entries of `ipa` that a code signature in it seals.

    A zsign-signed archive was signed with the app's `SC_Info/` present, and
    zsign lists every file in the bundle in `_CodeSignature/CodeResources`, so
    removing one of those breaks the seal and iOS refuses the install.
    Re-signing is a rebuild, so they stay. Read per bundle — the app and each
    extension seal their own `SC_Info/` — and only for a bundle that has a
    CodeResources to read: a decrypted App Store IPA's licenses were added
    after Apple signed it and are sealed by nothing. `iTunesMetadata.plist`
    sits outside every bundle and is never sealed.
    """
    sealed: set[str] = set()
    seals: dict[str, set[str]] = {}
    with zipfile.ZipFile(ipa) as zf:
        for name in zf.namelist():
            if not _is_account_data(name) or name.endswith("/"):
                continue
            parts = name.removeprefix("./").split("/")
            at = next((i for i, p in enumerate(parts) if p.casefold() == LICENSE_DIR), None)
            if not at:
                continue
            bundle, inside = "/".join(parts[:at]), "/".join(parts[at:])
            if bundle not in seals:
                seals[bundle] = _sealed_paths(zf, f"{bundle}/_CodeSignature/CodeResources")
            if inside in seals[bundle]:
                sealed.add(name)
    return sealed


def _sealed_paths(zf: zipfile.ZipFile, name: str) -> set[str]:
    try:
        resources = plistlib.loads(zf.read(name))
    except Exception:
        return set()
    found: set[str] = set()
    for key in ("files", "files2"):
        section = resources.get(key) if isinstance(resources, dict) else None
        if isinstance(section, dict):
            found.update(section)
    return found


def strip_account_data(src: Path, dest: Path, *, keep: Collection[str] = ()) -> list[str]:
    """Write `src` to `dest` without its account data; return what was left out.

    Entry by entry, streamed, with each entry's compression, timestamp and
    mode (and so its symlink-ness) carried over. `dest` is opened for writing
    as it is, so a caller that created it 0600 gets a 0600 IPA. Entries named
    in `keep` (`sealed_account_data`) are carried over like any other.
    """
    keep = set(keep)
    removed: list[str] = []
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dest, "w") as zout:
        for info in zin.infolist():
            if _is_account_data(info.filename) and info.filename not in keep:
                removed.append(info.filename)
                continue
            # A fresh ZipInfo: writing through the source's own would rewrite
            # fields `zin` is still reading from.
            out = zipfile.ZipInfo(info.filename, date_time=info.date_time)
            out.compress_type = info.compress_type
            out.external_attr = info.external_attr
            out.create_system = info.create_system
            out.file_size = info.file_size  # decides zip64 up front
            if info.is_dir():
                zout.writestr(out, b"")
                continue
            with zin.open(info) as source, zout.open(out, "w") as target:
                shutil.copyfileobj(source, target, 1 << 20)
    return removed


#: Sidecar recording that a staged IPA is not a complete dump.
#:
#: Named after the IPA it describes and living beside it, so deleting the cache
#: deletes the record with it — the same discipline `IPAInfoMemo` follows.
STRIPPED_SUFFIX = ".stripped.json"


def _sidecar_path(ipa: Path) -> Path:
    """Where `ipa`'s stripped-note sidecar lives — named after the IPA and
    beside it, so deleting the cache deletes the record with it."""
    return ipa.parent / (ipa.name + STRIPPED_SUFFIX)


def mark_stripped(
    ipa: Path,
    removed: list[str],
    *,
    lost: list[str] | None = None,
    importance: dict[str, str] | None = None,
) -> None:
    """Record that `ipa` had bundles removed to make it verify.

    A stripped IPA is staged under the *same* canonical
    `{bundle_id}_{version}.ipa` name a complete dump uses, and nothing inside
    it differs in a way any consumer looks at: `find_in_cache` matches on the
    name and validates the Info.plist, which stripping leaves untouched. So
    without this, a build days later reuses an app with no widgets and no share
    sheet while reporting an ordinary cache hit, and the person who notices the
    missing widget has no way to tell the two files apart.

    Renaming the file instead would have hidden it from `find_in_cache`
    entirely, which defeats the point — the whole reason to strip is to get a
    buildable IPA.

    `lost` and `importance` are written *because this is the only moment they
    can be*. `lost_capabilities` and `extension_importance` both read each
    `.appex`'s own Info.plist, and the caller deletes those bundles seconds
    later — so every later reader can name files and nothing else, which
    `dump.result.dump_and_stage`'s own comment calls the wrong unit for a capability that
    stops being offered silently.

    `lost=None` and `lost=[]` are different claims and are written
    differently: the key is absent when nothing computed it, and present-empty
    when something did and found no capability worth naming (a widget that
    goes missing is visibly missing). See `stripped_note`.

    `importance` gets no matching treatment — it is written only when
    non-empty (`if importance:`, not `if importance is not None:`), so an
    absent key and an empty map end up meaning the same thing on disk. The two
    fields were never describing the same set: `importance` is keyed by
    bundle path and records every tier, `"essential"` included, while `lost`
    only ever names the `"major"` ones — a packet-tunnel or keyboard `.appex`
    shows up in `importance` and nowhere in `lost` at all. The collapse is
    safe only because nothing may read `importance == {}` as a positive claim
    about what stayed; see `StrippedNote` for what that obliges a reader to
    do with it.
    """
    payload: dict[str, Any] = {"removed": removed}
    if lost is not None:
        payload["lost"] = lost
    if importance:
        payload["importance"] = importance
    _sidecar_path(ipa).write_text(json.dumps(payload, indent=2))


def clear_stripped(ipa: Path) -> None:
    """Forget that `ipa` was ever a partial dump.

    The counterpart to `mark_stripped`, and needed because staging *replaces*
    the IPA without touching the note beside it: a complete re-dump of the same
    version inherited the previous run's sidecar, and every later build warned
    about extensions that were present. Silence is the claim being made here, so
    it has to be written as deliberately as the warning is.
    """
    _sidecar_path(ipa).unlink(missing_ok=True)


@dataclass(frozen=True)
class StrippedNote:
    """Everything the sidecar beside one IPA says.

    `lost is None` means **unrecorded** — a sidecar written before that field
    existed — and is not the same as `lost == []`, which means something looked
    and found no capability with a name worth saying. Only the second may ever
    carry a reassurance to the user; flattening them would let a partial app
    claim it lost nothing important.

    `importance` has no equivalent unrecorded state: an absent key and an
    empty map both read back as `{}`. That is safe under the same reassurance
    rule that governs `lost` above — an empty `importance` may only mean
    "nobody recorded one", never "nothing essential was lost" — because
    nothing here can tell an unrecorded sidecar apart from one that genuinely
    stripped only `"major"` extensions. A surface that later joins
    `importance` against `removed` hunting an `"essential"` match must fall
    through to the same neutral line for both, not treat the second as
    cleared.
    """

    removed: list[str]
    lost: list[str] | None
    importance: dict[str, str]


def stripped_note(ipa: Path) -> StrippedNote | None:
    """The sidecar beside `ipa`, or None when there is nothing to read.

    None covers both "no sidecar" (which `clear_stripped` writes deliberately,
    so absence is a claim of completeness) and "a sidecar that will not parse".
    Collapsing those is the same reading `stripped_extensions` derives from
    this function, and two readers disagreeing about one file would be worse
    than either answer.
    """
    sidecar = _sidecar_path(ipa)
    try:
        data = json.loads(sidecar.read_text())
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict):
        # `null`, `[]`, `3`, `"x"` all parse without raising, so the except
        # above never sees them — without this, `data.get` below is an
        # AttributeError on anything but a dict.
        return None
    removed = data.get("removed")
    if not isinstance(removed, list):
        return None
    lost = data.get("lost")
    importance = data.get("importance")
    return StrippedNote(
        removed=[str(x) for x in removed],
        lost=[str(x) for x in lost] if isinstance(lost, list) else None,
        importance=(
            {str(k): str(v) for k, v in importance.items()}
            if isinstance(importance, dict)
            else {}
        ),
    )


def stripped_extensions(ipa: Path) -> list[str]:
    """What was removed from `ipa`, or [] if it is a complete dump.

    A two-line derivation of `stripped_note`, which parses the identical
    sidecar and degrades to `None` on the identical unreadable/malformed
    shapes `stripped_note` degrades to `None` on — `OSError`/`ValueError`, a
    non-dict payload, or a `removed` that isn't a list. `[]` on every one of
    those, same as `stripped_note(ipa).removed` when there *is* a note: this
    annotates a build, and a corrupt sidecar must not be able to stop one.
    """
    note = stripped_note(ipa)
    return note.removed if note else []
