"""Synthetic Mach-O files for tests: just a header and load commands, which
is all `graft_ipa.macho` reads. Big- and little-endian, 32- and 64-bit, thin
and fat.

The numbers are written out here from Apple's <mach-o/loader.h> and
<mach-o/fat.h>, never imported from `graft_ipa.macho`: a builder that packs
the reader's own constants agrees with the reader whatever they are, so a
wrong one (LC_RPATH, say) passed every test built here (review #29).
"""

from __future__ import annotations

import struct

# <mach-o/loader.h>
MH_MAGIC = 0xFEEDFACE
MH_MAGIC_64 = 0xFEEDFACF
LC_LOAD_DYLIB = 0xC
LC_ID_DYLIB = 0xD
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_RPATH = 0x8000001C
LC_REEXPORT_DYLIB = 0x8000001F
LC_LAZY_LOAD_DYLIB = 0x20
LC_ENCRYPTION_INFO = 0x21
LC_LOAD_UPWARD_DYLIB = 0x80000023
LC_ENCRYPTION_INFO_64 = 0x2C
LC_VERSION_MIN_MACOSX = 0x24
LC_VERSION_MIN_IPHONEOS = 0x25
LC_BUILD_VERSION = 0x32
LC_CODE_SIGNATURE = 0x1D
PLATFORM_MACOS = 1
PLATFORM_IOS = 2
PLATFORM_MACCATALYST = 6
# <kern/cs_blobs.h>: code-signing structures, big-endian whatever the Mach-O's
# byte order.
CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_CODEDIRECTORY = 0xFADE0C02
CSMAGIC_EMBEDDED_ENTITLEMENTS = 0xFADE7171
CSMAGIC_EMBEDDED_DER_ENTITLEMENTS = 0xFADE7172
CSSLOT_CODEDIRECTORY = 0
CSSLOT_ENTITLEMENTS = 5
CSSLOT_DER_ENTITLEMENTS = 7
# <mach-o/fat.h>
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF

CPU_ARM64 = 0x0100000C
CPU_X86_64 = 0x01000007
CPU_I386 = 7
# <mach/machine.h>: arm64e is arm64 with this subtype; the top byte of a
# subtype is capability bits.
CPU_SUBTYPE_ARM64E = 2
CPU_SUBTYPE_X86_64_ALL = 3
CPU_SUBTYPE_LIB64 = 0x80000000
MH_EXECUTE = 2
MH_DYLIB = 6


def _pad(data: bytes, to: int = 8) -> bytes:
    return data + b"\0" * (-len(data) % to)


def encryption_cmd(cryptid: int, *, is64: bool = True, little: bool = True) -> bytes:
    e = "<" if little else ">"
    if is64:
        return struct.pack(e + "IIIIII", LC_ENCRYPTION_INFO_64, 24, 0x4000, 0x8000, cryptid, 0)
    return struct.pack(e + "IIIII", LC_ENCRYPTION_INFO, 20, 0x4000, 0x8000, cryptid)


def dylib_cmd(name: str, *, cmd: int = LC_LOAD_DYLIB, little: bool = True) -> bytes:
    e = "<" if little else ">"
    body = _pad(name.encode() + b"\0")
    size = 24 + len(body)
    return struct.pack(e + "IIIIII", cmd, size, 24, 2, 0x10000, 0x10000) + body


def _version(text: str) -> int:
    """X.Y.Z as loader.h packs it: xxxx.yy.zz in nibbles."""
    major, minor, patch = [*map(int, text.split(".")), 0, 0][:3]
    return (major << 16) | (minor << 8) | patch


def build_version_cmd(platform: int, minos: str, sdk: str = "15.0", *, little: bool = True) -> bytes:
    """LC_BUILD_VERSION with no tools."""
    e = "<" if little else ">"
    return struct.pack(e + "IIIIII", LC_BUILD_VERSION, 24, platform, _version(minos), _version(sdk), 0)


def version_min_cmd(cmd: int, version: str, sdk: str = "15.0", *, little: bool = True) -> bytes:
    e = "<" if little else ">"
    return struct.pack(e + "IIII", cmd, 16, _version(version), _version(sdk))


def rpath_cmd(path: str, *, little: bool = True) -> bytes:
    e = "<" if little else ">"
    body = _pad(path.encode() + b"\0")
    return struct.pack(e + "III", LC_RPATH, 12 + len(body), 12) + body


def thin(
    cmds: list[bytes], *, is64: bool = True, little: bool = True,
    cputype: int = CPU_ARM64, filetype: int = MH_EXECUTE, cpusubtype: int = 0,
) -> bytes:
    e = "<" if little else ">"
    magic = MH_MAGIC_64 if is64 else MH_MAGIC
    blob = b"".join(cmds)
    header = struct.pack(e + "IiIIIII", magic, cputype, cpusubtype, filetype, len(cmds), len(blob), 0)
    if is64:
        header += struct.pack(e + "I", 0)  # reserved
    return header + blob


def fat(slices: list[tuple[int, bytes]] | list[tuple[int, int, bytes]], *, is64: bool = False,
        align: int = 0x4000) -> bytes:
    """`slices` is (cputype, thin bytes), or (cputype, cpusubtype, thin
    bytes); the subtype is 0 when not given. Fat headers are always
    big-endian."""
    magic = FAT_MAGIC_64 if is64 else FAT_MAGIC
    entry = 32 if is64 else 20
    header_len = 8 + entry * len(slices)
    offset = -(-header_len // align) * align
    table, body = b"", b""
    for entry_fields in slices:
        cputype, data = entry_fields[0], entry_fields[-1]
        subtype = entry_fields[1] if len(entry_fields) == 3 else 0
        if is64:
            table += struct.pack(">iIQQII", cputype, subtype, offset, len(data), 14, 0)
        else:
            table += struct.pack(">iIIII", cputype, subtype, offset, len(data), 14)
        body += data + b"\0" * (-len(data) % align)
        offset += len(data) + (-len(data) % align)
    head = struct.pack(">II", magic, len(slices)) + table
    return head + b"\0" * (-(len(head)) % align) + body


def blob(magic: int, payload: bytes) -> bytes:
    """One code-signing blob: magic, length (header included), payload."""
    return struct.pack(">II", magic, 8 + len(payload)) + payload


def superblob(slots: list[tuple[int, bytes]]) -> bytes:
    """An embedded signature: `(slot type, whole blob)` pairs, laid out in
    that order after the index."""
    first = 12 + 8 * len(slots)
    index, body = b"", b""
    for slot, data in slots:
        index += struct.pack(">II", slot, first + len(body))
        body += data
    return struct.pack(">III", CSMAGIC_EMBEDDED_SIGNATURE, first + len(body), len(slots)) + index + body


def entitlements_signature(xml: bytes) -> bytes:
    """A signature as codesign lays it out: a CodeDirectory first (slot 0,
    padding here), then the XML entitlements in slot 5."""
    return superblob([
        (CSSLOT_CODEDIRECTORY, blob(CSMAGIC_CODEDIRECTORY, b"\0" * 40)),
        (CSSLOT_ENTITLEMENTS, blob(CSMAGIC_EMBEDDED_ENTITLEMENTS, xml)),
    ])


def signed(
    cmds: list[bytes], signature: bytes, *, is64: bool = True, little: bool = True,
    cputype: int = CPU_ARM64, filetype: int = MH_EXECUTE,
    dataoff: int | None = None, datasize: int | None = None,
) -> bytes:
    """`thin` plus an LC_CODE_SIGNATURE naming `signature`, which follows the
    load commands at a 16-byte boundary. `dataoff` and `datasize` override
    what the command says, for a malformed one."""
    e = "<" if little else ">"
    at = (32 if is64 else 28) + sum(len(c) for c in cmds) + 16
    at += -at % 16
    command = struct.pack(
        e + "IIII", LC_CODE_SIGNATURE, 16,
        at if dataoff is None else dataoff, len(signature) if datasize is None else datasize,
    )
    image = thin([*cmds, command], is64=is64, little=little, cputype=cputype, filetype=filetype)
    return image + b"\0" * (at - len(image)) + signature


LC_SEGMENT_64 = 0x19
S_ZEROFILL = 0x1


def section_64(sectname: str, segname: str, offset: int, size: int, *, addr: int = 0, flags: int = 0) -> bytes:
    """A `section_64` at file `offset`, `size` bytes long, at vm address `addr`."""
    return struct.pack("<16s16sQQIIIIIIII", sectname.encode(), segname.encode(),
                       addr, size, offset, 2, 0, 0, flags, 0, 0, 0)


def segment_64_cmd(segname: str, sections: list[bytes]) -> bytes:
    return struct.pack("<II16sQQQQiiII", LC_SEGMENT_64, 72 + 80 * len(sections), segname.encode(),
                       0, 0, 0, 0, 5, 5, len(sections), 0) + b"".join(sections)


#: Where x86_64_image puts __text: its file offset and vm address.
TEXT_OFF = 0x1000
TEXT_ADDR = 0x100001000
#: Its zero-fill __DATA,__data by default: 16 MB from 2 MB past __text, so
#: a 4-byte displacement of 3 ASCII bytes and a NUL from __text lands in it.
DATA_RANGE = (0x100200000, 0x1000000)


def x86_64_image(text: bytes, cstring: bytes = b"", *, cputype: int = CPU_X86_64,
                 data: tuple[int, int] = DATA_RANGE) -> bytes:
    """A thin image with its sections at vm addresses: `text` as
    __TEXT,__text at TEXT_OFF (vm TEXT_ADDR), `cstring` as __TEXT,__cstring
    right after it, and a zero-fill __DATA,__data of (vm address, size)
    `data`, with no bytes in the file."""
    head = thin([
        segment_64_cmd("__TEXT", [
            section_64("__text", "__TEXT", TEXT_OFF, len(text), addr=TEXT_ADDR),
            section_64("__cstring", "__TEXT", TEXT_OFF + len(text), len(cstring), addr=TEXT_ADDR + len(text)),
        ]),
        segment_64_cmd("__DATA", [section_64("__data", "__DATA", 0, data[1], addr=data[0], flags=S_ZEROFILL)]),
    ], cputype=cputype)
    return head + b"\0" * (TEXT_OFF - len(head)) + text + cstring
