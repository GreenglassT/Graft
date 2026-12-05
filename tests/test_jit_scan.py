"""Whether an app's code holds a JIT request (spec §6.2's static scan): the
arm64 `brk` words in `__TEXT,__text`, aligned, in the main executable, its
frameworks and dylibs. Synthetic Mach-Os and IPAs only."""

from __future__ import annotations

import io
import plistlib
import zipfile
from pathlib import Path

import pytest

from graft_ipa import macho
from graft_ipa.jit import readiness
from tests.macho_builder import CPU_ARM64, CPU_X86_64, fat, section_64, segment_64_cmd, thin

UNIVERSAL = (0xD43E01A0).to_bytes(4, "little")
LEGACY = (0xD4200D20).to_bytes(4, "little")
NOP = (0xD503201F).to_bytes(4, "little")
TEXT_AT, CSTRING_AT = 0x200, 0x300


def binary(text: bytes = NOP * 4, cstring: bytes = b"hello\0", *, cputype: int = CPU_ARM64) -> bytes:
    head = thin([segment_64_cmd("__TEXT", [section_64("__text", "__TEXT", TEXT_AT, len(text)),
                                           section_64("__cstring", "__TEXT", CSTRING_AT, len(cstring))])],
                cputype=cputype)
    data = bytearray(head)
    data += b"\0" * (TEXT_AT - len(data)) + text
    data += b"\0" * (CSTRING_AT - len(data)) + cstring
    return bytes(data)


def test_text_ranges_finds_the_text_section() -> None:
    data = binary(NOP * 3)
    assert macho.text_ranges(io.BytesIO(data), len(data)) == [(TEXT_AT, 12)]


@pytest.mark.parametrize("text, seen", [
    (NOP + UNIVERSAL, {"universal"}),
    (LEGACY + NOP, {"legacy"}),
    (UNIVERSAL + LEGACY, {"universal", "legacy"}),
    (NOP * 2, set()),
    (b"\0\0" + UNIVERSAL + b"\0\0", set()),  # not 4-byte aligned
])
def test_a_request_in_text_is_seen(text: bytes, seen: set[str]) -> None:
    assert readiness.scan_binary(binary(text)) == seen


def test_the_same_word_in_cstring_isn_t_code() -> None:
    assert readiness.scan_binary(binary(NOP, cstring=UNIVERSAL)) == set()


def test_only_the_arm64_slice_of_a_fat_binary_counts() -> None:
    x86 = binary(UNIVERSAL, cputype=CPU_X86_64)
    assert readiness.scan_binary(fat([(CPU_X86_64, x86), (CPU_ARM64, binary(NOP))])) == set()
    assert readiness.scan_binary(fat([(CPU_X86_64, x86), (CPU_ARM64, binary(LEGACY))])) == {"legacy"}


def test_something_that_isn_t_a_mach_o_holds_nothing() -> None:
    assert readiness.scan_binary(b"not a binary at all") == set()


def ipa(path: Path, files: dict[str, bytes]) -> Path:
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("Payload/Example.app/Info.plist", plistlib.dumps({"CFBundleExecutable": "Example"}))
        for name, data in files.items():
            z.writestr(f"Payload/Example.app/{name}", data)
    return path


@pytest.mark.parametrize("where", ["Example", "Frameworks/Engine.framework/Engine",
                                   "Frameworks/libengine.dylib"])
def test_the_ipa_scan_reads_the_executable_frameworks_and_dylibs(tmp_path: Path, where: str) -> None:
    files = {"Example": binary(NOP), where: binary(UNIVERSAL)}
    assert readiness.scan_ipa(ipa(tmp_path / "a.ipa", files)) == {"universal"}


def test_a_resource_that_looks_like_code_isn_t_scanned(tmp_path: Path) -> None:
    files = {"Example": binary(NOP), "Assets/data.bin": binary(UNIVERSAL)}
    assert readiness.scan_ipa(ipa(tmp_path / "a.ipa", files)) == set()


def test_protocol_seen_is_one_word_and_remembered(tmp_path: Path, monkeypatch) -> None:
    path = ipa(tmp_path / "a.ipa", {"Example": binary(UNIVERSAL + LEGACY)})
    cache = tmp_path / "jit-scan.json"
    assert readiness.protocol_seen(path, cache) == "both"
    monkeypatch.setattr(readiness, "scan_ipa", lambda _p: (_ for _ in ()).throw(AssertionError("scanned twice")))
    assert readiness.protocol_seen(path, cache) == "both"
    assert readiness.protocol_seen(None, cache) is None


@pytest.mark.parametrize("seen, word", [({"universal"}, "universal"), ({"legacy"}, "legacy"),
                                        (set(), "none")])
def test_protocol_seen_words(tmp_path: Path, monkeypatch, seen, word) -> None:
    path = ipa(tmp_path / "a.ipa", {"Example": binary()})
    monkeypatch.setattr(readiness, "scan_ipa", lambda _p: seen)
    assert readiness.protocol_seen(path, None) == word


def test_a_scan_that_can_t_be_remembered_still_answers(tmp_path: Path) -> None:
    path = ipa(tmp_path / "a.ipa", {"Example": binary(LEGACY)})
    assert readiness.protocol_seen(path, tmp_path / "not-yet" / "jit-scan.json") == "legacy"


def test_a_damaged_archive_has_no_answer(tmp_path: Path) -> None:
    path = tmp_path / "a.ipa"
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("Payload/Example.app/Info.plist", plistlib.dumps(["not", "a", "dict"]))
        z.writestr("Payload/Example.app/Frameworks/libengine.dylib", binary(UNIVERSAL))
    assert readiness.protocol_seen(path, None) == "universal"  # the plist's shape costs nothing
    (tmp_path / "b.ipa").write_bytes(b"PK\x03\x04 not a zip")
    assert readiness.protocol_seen(tmp_path / "b.ipa", None) is None


BROKEN_XML = (b'<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key>'
              b"<string>Example</strin")


def test_a_malformed_xml_info_plist_has_no_answer_and_no_traceback(tmp_path: Path) -> None:
    """plistlib raises expat's ExpatError for broken XML: `--jit-check`,
    which the app runs on every selection, took a traceback (release review)."""
    path = tmp_path / "a.ipa"
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("Payload/Example.app/Info.plist", BROKEN_XML)
    assert readiness.protocol_seen(path, None) is None
    target = readiness.Target("example", "Example", "com.example.app", "sideload", True, path)
    facts = readiness.DeviceFacts(udid="0000XXXX-XXXXXXXXXXXXJIT1", reachable=True, connection="usb",
                                  ios_version="26.1", product_type="iPhone16,1", developer_mode=True,
                                  ddi_mounted=False, apps={"com.example.app": {}})
    result = readiness.check(facts, target, state_dir=tmp_path / "state", cache_dir=None, team=None,
                             free_account=False)
    assert result.event()["app"]["protocol_seen"] is None and result.ready
