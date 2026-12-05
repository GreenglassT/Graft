"""Graft reads only zip members whose reads it can bound (`zip_members`):
stored and deflated. A bzip2 or LZMA member is inflated a whole compressed
chunk at a time whatever the read asks for, so each reader that takes part
of a member leaves such a one unread."""

from __future__ import annotations

import plistlib
import zipfile
from pathlib import Path

import pytest

from graft_ipa import capabilities, min_ios, zip_members
from graft_ipa.errors import IPAInspectionError
from graft_ipa.ipa_inspect import read_info_plist
from tests.appstore_fakes import macho

PLIST = "Payload/X.app/Info.plist"
BINARY = "Payload/X.app/X"
UNBOUNDED = pytest.mark.parametrize("method", [zipfile.ZIP_BZIP2, zipfile.ZIP_LZMA], ids=["bzip2", "lzma"])


def _ipa(path: Path, method: int) -> Path:
    """An IPA whose plist and main binary are both compressed by `method`."""
    with zipfile.ZipFile(path, "w", method) as zf:
        zf.writestr(PLIST, plistlib.dumps({
            "CFBundleIdentifier": "com.example.app", "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "X", "MinimumOSVersion": "17.0",
        }))
        zf.writestr(BINARY, macho(0))
    return path


@pytest.fixture
def inflated(monkeypatch) -> list[int]:
    """Each method other than stored and deflated zipfile was asked to
    inflate. Noted, not raised: the readers catch every exception."""
    real = zipfile._get_decompressor
    asked: list[int] = []

    def noting(compress_type):
        if compress_type not in zip_members.BOUNDED:
            asked.append(compress_type)
        return real(compress_type)

    monkeypatch.setattr(zipfile, "_get_decompressor", noting)
    return asked


def test_only_stored_and_deflated_are_readable(tmp_path: Path) -> None:
    for method, readable in [(zipfile.ZIP_STORED, True), (zipfile.ZIP_DEFLATED, True),
                             (zipfile.ZIP_BZIP2, False), (zipfile.ZIP_LZMA, False)]:
        with zipfile.ZipFile(_ipa(tmp_path / f"{method}.ipa", method)) as zf:
            assert zip_members.readable(zf.getinfo(PLIST)) is readable
            assert (zip_members.first_unreadable(zf) is None) is readable


@UNBOUNDED
def test_the_minimum_ios_read_leaves_it_unread(tmp_path: Path, method: int, inflated) -> None:
    assert min_ios.minimum_in_ipa(_ipa(tmp_path / "a.ipa", method)) is None
    assert inflated == []


def test_the_minimum_ios_read_reads_a_deflated_plist(tmp_path: Path) -> None:
    assert min_ios.minimum_in_ipa(_ipa(tmp_path / "a.ipa", zipfile.ZIP_DEFLATED)) == "17.0"


@UNBOUNDED
def test_the_capabilities_reads_leave_it_unread(tmp_path: Path, method: int, inflated) -> None:
    with zipfile.ZipFile(_ipa(tmp_path / "a.ipa", method)) as zf:
        assert capabilities._executable_name(zf, PLIST) is None
        assert capabilities._entitlements_of(zf, zf.getinfo(BINARY)) == {}
    assert inflated == []


def test_the_capabilities_read_reads_a_deflated_plist(tmp_path: Path) -> None:
    with zipfile.ZipFile(_ipa(tmp_path / "a.ipa", zipfile.ZIP_DEFLATED)) as zf:
        assert capabilities._executable_name(zf, PLIST) == "X"


@UNBOUNDED
def test_read_info_plist_refuses_it_unread(tmp_path: Path, method: int, inflated) -> None:
    with pytest.raises(IPAInspectionError) as e:
        read_info_plist(_ipa(tmp_path / "a.ipa", method))
    assert "compressed in a way Graft doesn't read" in e.value.message
    assert inflated == []
