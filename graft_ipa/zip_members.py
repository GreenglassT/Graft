"""Which members of a zip Graft reads: only those whose reads it can bound.

Python's `zipfile` bounds a read (`ZipExtFile.read(n)`) only for a stored or a
deflated member. For bzip2 and LZMA it inflates the whole compressed chunk it
has read (4 KiB at the least, all of a large read's) and only then cuts the
result to `n`, so a member of under a kilobyte can take gigabytes of memory
before `read(8)` returns. An IPA is stored or deflated, whatever made it
(Xcode, the App Store, ipatool, cyan), so a member in any other method is one
Graft doesn't read, and an IPA with one is one it doesn't use
(`archive_links.refuse_ipa_zip`).
"""

from __future__ import annotations

import shutil
import struct
import zipfile
import zlib
from pathlib import Path
from typing import BinaryIO

from .errors import IPAValidationError

#: The methods whose reads `zipfile` bounds.
BOUNDED = frozenset({zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED})


def readable(info: zipfile.ZipInfo) -> bool:
    """Whether a read of `info` stays within what it asks for."""
    return info.compress_type in BOUNDED


def first_unreadable(zf: zipfile.ZipFile) -> zipfile.ZipInfo | None:
    """The first member of `zf` in a method `readable` refuses, or None."""
    return next((info for info in zf.infolist() if not readable(info)), None)


# --- What unpacking writes ---------------------------------------------------------
#
# A build unpacks the whole IPA twice: stage 2.5's `extract_ipa` (zipfile,
# which writes each member's declared size and no more) and cyan's `unzip`,
# which writes whatever a member's stream inflates to and only then says "bad
# CRC": a 10 KB zip declaring a 10-byte file wrote 10 MB (measured
# 2026-12-01). So before cyan every member must unpack to exactly what it
# declares (`first_overlong`), and before either the declared sizes must fit
# (`refuse_unpacking`).

#: What a build leaves free on the volume it unpacks an IPA on, for cyan's
#: output, the signed copy, and the rest of the Mac. "2 GB" as Finder counts.
UNPACK_MARGIN = 2 * 1000**3

#: Read and inflate this much at a time: memory stays flat whatever a member holds.
_CHUNK = 1024 * 1024
_LOCAL_HEADER = 30


def unpacked_size(zf: zipfile.ZipFile) -> int:
    """What unpacking `zf` writes, by its members' declared sizes."""
    return sum(info.file_size for info in zf.infolist())


def _shown(n: int) -> str:
    """`3.2 MB`: 1000-based, as `remove_data.human_size` and Finder count."""
    if n < 1000:
        return f"{n} bytes"
    for unit in ("KB", "MB", "GB", "TB"):
        n /= 1000
        if n < 1000 or unit == "TB":
            break
    return f"{n:.0f} {unit}" if n >= 100 else f"{n:.1f} {unit}"


def refuse_unpacking(zf: zipfile.ZipFile, into: Path, *, label: str) -> None:
    """Raise `IPAValidationError` when unpacking `zf` into `into` would leave
    less than `UNPACK_MARGIN` free on its volume, with the numbers."""
    size = unpacked_size(zf)
    free = shutil.disk_usage(into).free
    if size > free - UNPACK_MARGIN:
        raise IPAValidationError(
            f"{label} unpacks to {_shown(size)}, and the disk it unpacks on has {_shown(free)} free; "
            f"Graft keeps {_shown(UNPACK_MARGIN)} spare, so it won't unpack it.",
            hint="free up space on this Mac, or check the IPA: few apps unpack to more than a few GB",
        )


def first_overlong(zf: zipfile.ZipFile, raw: BinaryIO) -> zipfile.ZipInfo | None:
    """The first member of `zf` that `unzip` would write past its declared
    size, or None. `raw` is the archive itself, read from each member's local
    header as unzip reads it. A stored member must hold exactly its declared
    size; a deflated one is inflated, the output counted and dropped, until
    its stream ends or passes the declared size. Any other method is refused
    before this (`first_unreadable`), and counts here as past. A stream that
    ends early writes less, and is left to the checks that read it."""
    for info in zf.infolist():
        if info.compress_type == zipfile.ZIP_STORED:
            if info.compress_size != info.file_size:
                return info
        elif info.compress_type != zipfile.ZIP_DEFLATED or _inflates_past(raw, info):
            return info
    return None


def _inflates_past(raw: BinaryIO, info: zipfile.ZipInfo) -> bool:
    raw.seek(info.header_offset)
    header = raw.read(_LOCAL_HEADER)
    if len(header) != _LOCAL_HEADER or header[:4] != b"PK\x03\x04":
        return True  # nothing unzip would read as this member: not one to unpack
    name_length, extra_length = struct.unpack("<HH", header[26:30])
    raw.seek(info.header_offset + _LOCAL_HEADER + name_length + extra_length)
    inflate = zlib.decompressobj(-zlib.MAX_WBITS)
    limit, produced, left, pending = info.file_size, 0, info.compress_size, b""
    try:
        while True:
            if not pending and left > 0:
                pending = raw.read(min(_CHUNK, left))
                left = left - len(pending) if pending else 0
            # Never 0, which zlib reads as "no limit": at most one byte past.
            out = inflate.decompress(pending, min(_CHUNK, limit + 1 - produced))
            pending = inflate.unconsumed_tail
            produced += len(out)
            if produced > limit:
                return True
            if inflate.eof or (not out and not pending and left == 0):
                return False
    except zlib.error:
        return False  # unzip stops where the stream breaks too, having written what was counted

