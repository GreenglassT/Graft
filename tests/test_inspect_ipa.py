"""`--inspect-ipa` and what it reads (`ipa_inspect.describe_ipa`): an IPA's
details, from its Info.plist and its main executable's load commands, without
unzipping it or writing anything."""

from __future__ import annotations

import dataclasses
import errno
import json
import os
import plistlib
import re
import stat
import struct
import tempfile
import time
import zipfile
from pathlib import Path
from typing import Any

import pytest
import yaml
from typer.testing import CliRunner

from graft_ipa import appstore, errors, host, ipa_cache, ipa_inspect
from graft_ipa import cli as cli_mod
from graft_ipa.config import load_config
from graft_ipa.errors import IPAUnusableError
from tests.appstore_fakes import FakeTools
from tests.cli_ast import contract_swift_source
from tests.macho_builder import CPU_ARM64, CPU_X86_64, encryption_cmd, fat, thin

BASE: dict[str, Any] = {
    "CFBundleIdentifier": "com.example.app",
    "CFBundleShortVersionString": "21.16.2",
    "CFBundleVersion": "2116002",
    "CFBundleDisplayName": "Example",
    "CFBundleName": "Example Name",
    "CFBundleExecutable": "App",
    "MinimumOSVersion": "16.0",
    "UIDeviceFamily": [1, 2],
}
DECRYPTED = thin([encryption_cmd(0)])
ENCRYPTED = thin([encryption_cmd(1)])
EXECUTABLE = "Payload/App.app/App"


def _ipa(
    path: Path, info: dict[str, Any] | bytes | None = BASE, *,
    executable: bytes | None = DECRYPTED, extra: dict[str, bytes] | None = None, stored: bool = False,
) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    method = zipfile.ZIP_STORED if stored else zipfile.ZIP_DEFLATED
    with zipfile.ZipFile(path, "w", method) as zf:
        if info is not None:
            zf.writestr("Payload/App.app/Info.plist", info if isinstance(info, bytes) else plistlib.dumps(info))
        if executable is not None:
            zf.writestr(EXECUTABLE, executable)
        for name, data in (extra or {}).items():
            zf.writestr(name, data)
    return path


def _without(*keys: str) -> dict[str, Any]:
    return {k: v for k, v in BASE.items() if k not in keys}


def _write(path: Path, data: bytes) -> Path:
    path.write_bytes(data)
    return path


def _truncated(path: Path) -> Path:
    data = path.read_bytes()
    path.write_bytes(data[: len(data) // 2])
    return path


def _corrupt_plist(path: Path) -> Path:
    """Garbles the deflated Info.plist's bytes, past its local header."""
    with zipfile.ZipFile(path) as zf:
        member = zf.getinfo("Payload/App.app/Info.plist")
    data = bytearray(path.read_bytes())
    start = member.header_offset + 30 + len(member.filename.encode()) + len(member.extra)
    for i in range(start + 2, start + 12):
        data[i] ^= 0xFF
    path.write_bytes(bytes(data))
    return path


#: A link entry's name: inside the app, where 2.4.1's rule lets links be.
_LINK = "Payload/App.app/escape"


def _links_ipa(path: Path, links: dict[str, bytes]) -> Path:
    """`_ipa`, plus link entries (mode S_IFLNK), each pointing where its data says."""
    _ipa(path)
    with zipfile.ZipFile(path, "a") as zf:
        for name, target in links.items():
            info = zipfile.ZipInfo(name)
            info.external_attr = (stat.S_IFLNK | 0o777) << 16
            zf.writestr(info, target)
    return path


def _bad_utf8_name(path: Path) -> Path:
    """The "é" in an entry's name (the UTF-8 flag set) made invalid UTF-8, in
    both headers: zipfile raises UnicodeDecodeError, a ValueError, opening it."""
    data = path.read_bytes()
    assert data.count("é".encode()) == 2, "premise: the name, in both headers"
    path.write_bytes(data.replace("é".encode(), b"\xff\xfe"))
    return path


class _Counting:
    """A zip member that counts what it hands out, a forward seek's skipped
    bytes included: a deflated member inflates everything it skips."""

    def __init__(self, f: Any, name: str, tally: dict[str, int]) -> None:
        self._f, self._name, self._tally = f, name, tally

    def _add(self, n: int) -> None:
        self._tally[self._name] = self._tally.get(self._name, 0) + n

    def read(self, n: int = -1) -> bytes:
        data = self._f.read(n)
        self._add(len(data))
        return data

    def seek(self, pos: int, whence: int = 0) -> int:
        before = self._f.tell()
        after = self._f.seek(pos, whence)
        self._add(max(0, after - before))
        return after

    def tell(self) -> int:
        return self._f.tell()

    def close(self) -> None:
        self._f.close()

    def __enter__(self) -> _Counting:
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()


def _count_member_reads(monkeypatch: pytest.MonkeyPatch) -> dict[str, int]:
    tally: dict[str, int] = {}
    real_open = zipfile.ZipFile.open

    def counting_open(self, name, *args, **kwargs):
        member = name.filename if isinstance(name, zipfile.ZipInfo) else name
        return _Counting(real_open(self, name, *args, **kwargs), member, tally)

    monkeypatch.setattr(zipfile.ZipFile, "open", counting_open)
    return tally


# --- what it reads -------------------------------------------------------------


def test_it_reads_the_apps_details(tmp_path: Path) -> None:
    path = _ipa(tmp_path / "Example.ipa")

    found = ipa_inspect.describe_ipa(path)

    assert found == ipa_inspect.IPADescription(
        size_bytes=path.stat().st_size, bundle_id="com.example.app", version="21.16.2",
        display_name="Example", name_source="display_name", minimum_ios="16.0",
        device_family=["iphone", "ipad"], encrypted=False,
    )


@pytest.mark.parametrize(("keys", "name", "source"), [
    ({}, "Example", "display_name"),
    ({"CFBundleDisplayName": None}, "Example Name", "bundle_name"),
    ({"CFBundleDisplayName": None, "CFBundleName": None}, "com.example.app", "bundle_id"),
    ({"CFBundleDisplayName": "  ", "CFBundleName": 7}, "7", "bundle_name"),
])
def test_the_name_falls_back_to_the_bundle_name_then_the_bundle_id(
    tmp_path: Path, keys: dict[str, Any], name: str, source: str
) -> None:
    info = {k: v for k, v in {**BASE, **keys}.items() if v is not None}

    found = ipa_inspect.describe_ipa(_ipa(tmp_path / "Example.ipa", info))

    assert (found.display_name, found.name_source) == (name, source)
    assert found.display_name != "Unknown"


@pytest.mark.parametrize("name", [" App", "App ", "", 7])
def test_an_executable_name_is_taken_exactly_or_not_at_all(tmp_path: Path, name: Any) -> None:
    """iOS runs the member `CFBundleExecutable` names, as written. A stripped
    reading of " App" would judge `App`, a decrypted decoy, while the build
    and iOS use " App": such a name leaves the cryptid unjudged instead."""
    path = _ipa(tmp_path / "Example.ipa", {**BASE, "CFBundleExecutable": name}, executable=DECRYPTED)

    assert ipa_inspect.describe_ipa(path).encrypted is None


@pytest.mark.parametrize(("family", "expected"), [
    ([1, 2], ["iphone", "ipad"]),
    ([1], ["iphone"]),
    ([2], ["ipad"]),
    ("2", ["ipad"]),
    ([1, "x", 3, True], ["iphone", "3"]),
    (["²", "٣", 2], ["ipad"]),  # digits to `isdigit()`, not numbers `int` takes, or not ASCII
    (None, ["iphone"]),
    ({"not": "a list"}, ["iphone"]),
])
def test_the_device_family_is_named_and_an_absent_one_is_iphone(
    tmp_path: Path, family: Any, expected: list[str]
) -> None:
    info = _without("UIDeviceFamily") if family is None else {**BASE, "UIDeviceFamily": family}

    assert ipa_inspect.describe_ipa(_ipa(tmp_path / "Example.ipa", info)).device_family == expected


def test_a_missing_version_and_minimum_ios_are_none(tmp_path: Path) -> None:
    info = _without("CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion")

    found = ipa_inspect.describe_ipa(_ipa(tmp_path / "Example.ipa", info))

    assert (found.version, found.minimum_ios) == (None, None)


@pytest.mark.parametrize(("executable", "encrypted"), [
    (DECRYPTED, False),
    (ENCRYPTED, True),
    (fat([(CPU_X86_64, thin([encryption_cmd(0)], cputype=CPU_X86_64)), (CPU_ARM64, ENCRYPTED)]), True),
    (b"#!/bin/sh\n", None),
    (None, None),
], ids=["decrypted", "encrypted", "fat", "not-macho", "no-executable"])
@pytest.mark.parametrize("stored", [False, True], ids=["deflated", "stored"])
def test_the_main_executable_says_whether_it_is_encrypted(
    tmp_path: Path, executable: bytes | None, encrypted: bool | None, stored: bool
) -> None:
    path = _ipa(tmp_path / "Example.ipa", executable=executable, stored=stored)

    assert ipa_inspect.describe_ipa(path).encrypted is encrypted


# --- what it costs -----------------------------------------------------------------


def test_a_large_ipa_is_read_in_place_and_only_its_heads(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = _ipa(
        tmp_path / "Large.ipa", executable=DECRYPTED + b"\0" * (8 * 1024 * 1024),
        extra={"Payload/App.app/Assets.car": b"\0" * (16 * 1024 * 1024)}, stored=True,
    )
    tally = _count_member_reads(monkeypatch)
    scratch = tmp_path / "tmp"
    scratch.mkdir()
    monkeypatch.setattr(tempfile, "tempdir", str(scratch))

    assert ipa_inspect.describe_ipa(path).encrypted is False

    assert sum(tally.values()) < 1024 * 1024, tally
    assert "Payload/App.app/Assets.car" not in tally
    assert list(scratch.iterdir()) == [], "nothing may be written"


_LATE_FAT = fat(
    [(CPU_X86_64, thin([encryption_cmd(1)], cputype=CPU_X86_64)), (CPU_ARM64, ENCRYPTED)],
    align=1024 * 1024,
)


def test_a_slice_past_the_read_limit_is_left_unjudged(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Review change 3: a fat binary whose slices start late would otherwise
    be inflated most of the way in memory. Past the limit, `encrypted` is None,
    and staging and the build's verify stage judge the file, as before."""
    monkeypatch.setattr(ipa_inspect, "CRYPTID_READ_LIMIT", 512 * 1024)
    path = _ipa(tmp_path / "Fat.ipa", executable=_LATE_FAT)
    tally = _count_member_reads(monkeypatch)

    assert ipa_inspect.describe_ipa(path).encrypted is None

    assert tally.get(EXECUTABLE, 0) <= 512 * 1024


def test_under_the_read_limit_the_same_binary_is_judged(tmp_path: Path) -> None:
    assert ipa_inspect.describe_ipa(_ipa(tmp_path / "Fat.ipa", executable=_LATE_FAT)).encrypted is True


# --- what it refuses ---------------------------------------------------------------


@pytest.mark.parametrize(("make", "reason"), [
    (lambda d: d / "nothing-here.ipa", "missing"),
    (lambda d: _ipa(d / "Example.zip"), "not-ipa"),
    (lambda d: _write(d / "Example.ipa", b"<html>a sign-in page</html>"), "not-ipa"),
    (lambda d: _truncated(_ipa(d / "Example.ipa")), "damaged"),
    (lambda d: _corrupt_plist(_ipa(d / "Example.ipa")), "damaged"),
    (lambda d: _ipa(d / "Example.ipa", None, executable=None, extra={"readme.txt": b"hi"}), "no-app"),
    (lambda d: _ipa(d / "Example.ipa", {**BASE, "Padding": "x" * (5 * 1024 * 1024)}), "bad-info"),
    (lambda d: _ipa(d / "Example.ipa", _without("CFBundleIdentifier")), "bad-info"),
    (lambda d: _ipa(d / "Example.ipa", {**BASE, "CFBundleShortVersionString": "../x"}), "bad-info"),
    (lambda d: _ipa(d / "Example.ipa", plistlib.dumps(["not", "a", "dict"])), "bad-info"),
    (lambda d: _ipa(d / "Example.ipa", {**BASE, "CFBundleIdentifier": "com.example.app "}), "bad-info"),
    (lambda d: _write(d / "a-file.ipa", b"x") / "Example.ipa", "missing"),
    (lambda d: _bad_utf8_name(_ipa(d / "Example.ipa", extra={"Payload/App.app/é.txt": b"x"})), "damaged"),
    (lambda d: _links_ipa(d / "Example.ipa", {_LINK: b"/etc"}), "unsafe-links"),
    (lambda d: _links_ipa(d / "Example.ipa", {_LINK: b"../../escape"}), "unsafe-links"),
], ids=["missing", "zip-name", "html", "truncated", "corrupt-plist", "no-payload",
        "huge-plist", "no-bundle-id", "escaping-version", "plist-not-dict", "padded-bundle-id",
        "not-a-directory", "bad-utf8-name", "absolute-link", "climbing-link"])
def test_each_file_graft_cant_use_says_why(tmp_path: Path, make, reason: str) -> None:
    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(make(tmp_path))

    assert caught.value.reason == reason
    assert caught.value.exit_code == 14


def test_a_huge_info_plist_is_refused_as_too_large_before_it_is_read(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Its size in the central directory is judged before a byte of it is
    inflated (`MAX_INFO_PLIST`). The read's own cap would refuse it too, as a
    plist cut short, so the reason alone can't tell the bound held."""
    path = _ipa(tmp_path / "Example.ipa", {**BASE, "Padding": "x" * (5 * 1024 * 1024)})
    tally = _count_member_reads(monkeypatch)

    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(path)

    assert caught.value.reason == "bad-info"
    assert "larger than an app's ever is" in caught.value.message
    assert "Payload/App.app/Info.plist" not in tally, "the plist was inflated"


def test_a_file_macos_wont_let_graft_read_says_so(tmp_path: Path) -> None:
    path = _ipa(tmp_path / "Example.ipa")
    path.chmod(0)
    try:
        with pytest.raises(IPAUnusableError) as caught:
            ipa_inspect.describe_ipa(path)
    finally:
        path.chmod(0o600)

    assert caught.value.reason == "not-allowed"


def test_any_other_read_failure_is_damaged(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    path = _ipa(tmp_path / "Example.ipa")

    def failing_open(self, *args, **kwargs):
        raise OSError(errno.EIO, os.strerror(errno.EIO))

    monkeypatch.setattr(Path, "open", failing_open)
    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(path)

    assert caught.value.reason == "damaged"


def test_too_many_links_to_read_is_refused_before_any_is(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(ipa_inspect, "MAX_LINKS", 2)
    links = {f"Payload/App.app/l{i}": b"Info.plist" for i in range(3)}
    path = _links_ipa(tmp_path / "Example.ipa", links)
    tally = _count_member_reads(monkeypatch)

    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(path)

    assert caught.value.reason == "unsafe-links"
    assert not any(name.startswith("Payload/App.app/l") for name in tally), "no target was read"


def test_a_link_pointing_down_inside_the_app_is_allowed(tmp_path: Path) -> None:
    path = _links_ipa(tmp_path / "Example.ipa", {"Payload/App.app/Alias.plist": b"Info.plist"})

    assert ipa_inspect.describe_ipa(path).bundle_id == "com.example.app"


def test_a_central_directory_past_the_bounds_is_refused_before_zipfile_reads_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """zipfile holds every entry as an object (300,000 measured +181 MB), so
    the end record is read first, and what it promises is bounded."""
    monkeypatch.setattr(ipa_inspect, "MAX_CENTRAL_DIRECTORY", 100)
    path = _ipa(tmp_path / "Example.ipa")
    opened: list[Path] = []
    real_init = zipfile.ZipFile.__init__

    def recording_init(self, file, *args, **kwargs):
        opened.append(Path(file))
        real_init(self, file, *args, **kwargs)

    monkeypatch.setattr(zipfile.ZipFile, "__init__", recording_init)

    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(path)

    assert caught.value.reason == "damaged"
    assert opened == [], "zipfile never read the central directory"


def test_the_end_record_is_read_through_zip64(tmp_path: Path) -> None:
    """More than 65,535 entries: the plain end record says 0xFFFF, and the
    ZIP64 one has the real count."""
    path = tmp_path / "Many.ipa"
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as zf:
        zf.writestr("Payload/App.app/Info.plist", plistlib.dumps(BASE))
        for i in range(65_536):
            zf.writestr(f"Payload/App.app/f/{i}", b"")
    with path.open("rb") as f:
        entries, size = ipa_inspect._central_directory_size(f)

    assert entries == 65_537
    with zipfile.ZipFile(path) as zf:
        assert size == sum(46 + len(i.filename.encode()) + len(i.extra) + len(i.comment) for i in zf.infolist())


def _zip64_claiming(path: Path, *, entries: int, cd_size: int) -> Path:
    """A zip whose plain end record says one entry in 50 bytes, with a ZIP64
    locator before it and the ZIP64 record (at the locator's offset) claiming
    `entries` in `cd_size` bytes: the record `zipfile` reads in place of the
    plain one whenever a locator is there, whatever the plain one says. It
    passes zipfile's own checks (`_EndRecData64`): the claimed directory ends
    where the ZIP64 record starts."""
    record = struct.pack("<4sQ2H2L4Q", b"PK\x06\x06", 44, 45, 45, 0, 0, entries, entries, cd_size, 0)
    locator = struct.pack("<4sLQL", b"PK\x06\x07", 0, cd_size, 1)
    plain = struct.pack("<4s4H2LH", b"PK\x05\x06", 0, 0, 1, 1, 50, cd_size - 50, 0)
    body = b"PK\x03\x04" + b"\0" * (cd_size - 4)
    path.write_bytes(body + record + locator + plain)
    return path


@pytest.mark.parametrize("entries", [1, 0], ids=["one entry", "no entries"])
def test_a_zip64_record_past_the_bounds_is_refused_whatever_the_plain_record_says(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, entries: int,
) -> None:
    """The bounds are judged on the numbers `zipfile` itself will use. Judged
    on the plain record alone, small numbers there passed, and zipfile then
    read the ZIP64 record's central directory, as big as it claimed."""
    # zipfile reads entries until the directory's bytes are used up, so a
    # count of none bounds nothing: the bytes are what's judged.
    monkeypatch.setattr(ipa_inspect, "MAX_CENTRAL_DIRECTORY", 1000)
    cd_size = 5000
    path = _zip64_claiming(tmp_path / "Example.ipa", entries=entries, cd_size=cd_size)
    with path.open("rb") as f:
        assert ipa_inspect._central_directory_size(f) == (entries, cd_size), "premise: zipfile's numbers"

    def refuse(*_a: object, **_k: object) -> None:
        raise AssertionError("zipfile read the central directory")

    monkeypatch.setattr(zipfile, "ZipFile", refuse)

    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(path)

    assert caught.value.reason == "damaged"
    assert "more than any app" in caught.value.message


# --- what builds would use instead, whether this Mac can decrypt -------------------


@pytest.fixture
def fakes(tmp_path: Path) -> FakeTools:
    return FakeTools(tmp_path / "tools")


@pytest.fixture
def config(temp_config_env: Path, fakes: FakeTools) -> Path:
    raw = yaml.safe_load(temp_config_env.read_text())
    raw["appstore"] = fakes.appstore_section()
    temp_config_env.write_text(yaml.safe_dump(raw, sort_keys=False))
    return temp_config_env


@pytest.fixture
def no_keychain(monkeypatch: pytest.MonkeyPatch) -> None:
    """A tripwire: nothing here may ask the keychain (no `ipatool auth info`)."""
    from graft_ipa import keychain

    def refuse(*_a: object, **_k: object) -> None:
        raise AssertionError("the keychain was asked")

    monkeypatch.setattr(keychain, "_run", refuse)


def _stage(cache_dir: Path, version: str, bundle_id: str = "com.example.app") -> None:
    _ipa(cache_dir / f"{bundle_id}_{version}.ipa",
         {**BASE, "CFBundleIdentifier": bundle_id, "CFBundleShortVersionString": version})


def test_latest_builds_from_a_newer_staged_copy_by_version_not_by_text(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    app = cfg.get_app("example")
    assert app.preferred_version == "latest", "premise"
    _stage(cfg.cache_dir, "21.16.2")

    # As text "21.9.0" sorts after "21.16.2"; as a version it is older.
    assert ipa_cache.version_used_instead(cfg, app, "com.example.app", "21.9.0") == "21.16.2"
    assert ipa_cache.version_used_instead(cfg, app, "com.example.app", "21.16.2") is None
    assert ipa_cache.version_used_instead(cfg, app, "com.example.app", "22.0.0") is None


def test_a_hold_keeps_its_version_unless_it_is_this_one(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    app = cfg.get_app("example")
    held = dataclasses.replace(app, preferred_version="21.12.0")
    by_build = dataclasses.replace(app, preferred_version="21.9.0", preferred_version_id="100000001")

    assert ipa_cache.version_used_instead(cfg, held, "com.example.app", "21.9.0") == "21.12.0"
    assert ipa_cache.version_used_instead(cfg, held, "com.example.app", "21.12.0") is None
    assert ipa_cache.version_used_instead(cfg, by_build, "com.example.app", "21.9.0") is None, (
        "a hold by build at this version becomes one by version as the IPA is staged"
    )


def test_an_app_not_added_yet_builds_from_the_newest_staged(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    _stage(cfg.cache_dir, "3.0.0", bundle_id="com.example.other")

    assert ipa_cache.version_used_instead(cfg, None, "com.example.other", "2.0.0") == "3.0.0"
    assert ipa_cache.version_used_instead(cfg, None, "com.example.third", "2.0.0") is None


def test_decryption_is_ready_with_unfairplay_and_an_enrollment(
    config: Path, fakes: FakeTools, no_keychain: None
) -> None:
    assert appstore.decrypt_ready(load_config(config).appstore) is True

    (fakes.models / "enrollment.bin").unlink()

    assert appstore.decrypt_ready(load_config(config).appstore) is False
    with pytest.raises(errors.AppStoreError, match="isn't enrolled"):
        appstore.require_decryption(load_config(config).appstore)


def test_an_intel_mac_is_told_it_needs_apple_silicon(
    config: Path, fakes: FakeTools, monkeypatch: pytest.MonkeyPatch, no_keychain: None
) -> None:
    (fakes.models / "enrollment.bin").unlink()
    monkeypatch.setattr(host, "_sysctl_arm64", lambda: 0)

    with pytest.raises(errors.AppStoreError, match="Apple silicon"):
        appstore.require_decryption(load_config(config).appstore)
    assert appstore.decrypt_ready(load_config(config).appstore) is False


# --- members whose reads zipfile can't bound (`zip_members`) ----------------------


def _method_rewritten(path: Path, member: str, method: int) -> Path:
    """`path`, an IPA of stored members, with `member`'s compression method
    rewritten to `method` in its local and central headers, its bytes left
    as they are: garbage to that method's decompressor."""
    data = bytearray(path.read_bytes())
    name = member.encode()
    local = data.index(b"PK\x03\x04" + b"\0" * 0, 0)
    while True:
        name_len = struct.unpack_from("<H", data, local + 26)[0]
        if data[local + 30:local + 30 + name_len] == name:
            struct.pack_into("<H", data, local + 8, method)
            break
        local = data.index(b"PK\x03\x04", local + 4)
    central = data.index(b"PK\x01\x02")
    while True:
        name_len = struct.unpack_from("<H", data, central + 28)[0]
        if data[central + 46:central + 46 + name_len] == name:
            struct.pack_into("<H", data, central + 10, method)
            break
        central = data.index(b"PK\x01\x02", central + 4)
    path.write_bytes(bytes(data))
    return path


@pytest.mark.parametrize("method", [zipfile.ZIP_BZIP2, zipfile.ZIP_LZMA], ids=["bzip2", "lzma"])
@pytest.mark.parametrize("member", ["Payload/App.app/Info.plist", EXECUTABLE], ids=["plist", "executable"])
def test_a_member_zipfile_cant_bound_is_a_reason_before_any_of_it_is_read(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, method: int, member: str,
) -> None:
    """zipfile inflates a bzip2 or LZMA member a whole compressed chunk at a
    time whatever the read asks for. Refused before it's opened: garbage in
    one would otherwise raise lzma.LZMAError, which no reason covers."""
    path = _method_rewritten(_ipa(tmp_path / "Example.ipa", stored=True), member, method)
    asked: list[int] = []
    real = zipfile._get_decompressor
    monkeypatch.setattr(zipfile, "_get_decompressor",
                        lambda m: asked.append(m) or real(m) if m not in (0, 8) else real(m))

    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(path)

    assert caught.value.reason == "damaged"
    assert "compressed in a way Graft doesn't read" in caught.value.message
    assert member in caught.value.message
    assert asked == []


# --- `--inspect-ipa` and its `ipa-info` event ---------------------------------------


def _run(args: list[str]):
    return CliRunner().invoke(cli_mod.app, args)


def _events(result) -> list[dict]:
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def _other(tmp_path: Path, **keys: Any) -> Path:
    info = {**BASE, "CFBundleIdentifier": "com.example.other", "CFBundleDisplayName": "Other", **keys}
    return _ipa(tmp_path / "Downloads" / "Other.ipa", info)


def test_inspect_ipa_says_what_the_file_is_and_changes_nothing(config: Path, tmp_path: Path) -> None:
    drop = _other(tmp_path)
    before = config.read_bytes()

    result = _run(["--json", "--inspect-ipa", str(drop)])

    assert result.exit_code == 0, result.output
    assert _events(result) == [{
        "type": "ipa-info", "ok": True, "path": str(drop), "filename": "Other.ipa",
        "size_bytes": drop.stat().st_size, "bundle_id": "com.example.other", "version": "21.16.2",
        "display_name": "Other", "name_source": "display_name", "suggested_name": "other",
        "minimum_ios": "16.0", "device_family": ["iphone", "ipad"], "encrypted": False,
        "decrypt_ready": None, "configured_as": None, "bundle_id_case_differs": False,
        "builds_from_instead": None,
        "platform": "ios",
    }]
    assert config.read_bytes() == before
    assert sorted(p.name for p in drop.parent.iterdir()) == ["Other.ipa"]


def test_a_taken_name_is_said_as_the_name_the_add_makes(config: Path, tmp_path: Path) -> None:
    """Review change 2: `example` is another bundle id's, so an add of an app
    called Example makes `example_2`, and the sheet must show that."""
    (event,) = _events(_run(["--json", "--inspect-ipa", str(_other(tmp_path, CFBundleDisplayName="Example"))]))

    assert (event["suggested_name"], event["configured_as"]) == ("example_2", None)


def test_an_unnamed_app_is_named_from_its_bundle_id(config: Path, tmp_path: Path) -> None:
    drop = _ipa(tmp_path / "Other.ipa",
                {k: v for k, v in BASE.items() if k not in ("CFBundleDisplayName", "CFBundleName")}
                | {"CFBundleIdentifier": "com.example.other"})

    (event,) = _events(_run(["--json", "--inspect-ipa", str(drop)]))

    assert (event["display_name"], event["name_source"], event["suggested_name"]) == (
        "com.example.other", "bundle_id", "other",
    )


def test_an_app_already_in_graft_is_named_with_what_builds_would_use(
    config: Path, tmp_path: Path
) -> None:
    _stage(load_config(config).cache_dir, "21.16.2")
    drop = _ipa(tmp_path / "Example.ipa", {**BASE, "CFBundleShortVersionString": "21.9.0"})

    (event,) = _events(_run(["--json", "--inspect-ipa", str(drop)]))

    assert (event["configured_as"], event["builds_from_instead"]) == ("example", "21.16.2")
    assert event["bundle_id_case_differs"] is False


def test_an_app_in_graft_is_found_whatever_the_bundle_ids_case_and_says_so(
    config: Path, tmp_path: Path
) -> None:
    """Case-folded, as Search finds it, so the sheet never offers a second
    entry for the same app. But `--provide-ipa` stages by the exact bundle id,
    so `bundle_id_case_differs` says this file can't be that app's IPA, and
    nothing is said about what builds would use, though a newer copy is staged."""
    _stage(load_config(config).cache_dir, "21.16.2")
    drop = _ipa(tmp_path / "Example.ipa",
                {**BASE, "CFBundleIdentifier": "COM.Example.App", "CFBundleShortVersionString": "21.9.0"})

    (event,) = _events(_run(["--json", "--inspect-ipa", str(drop)]))

    assert (event["configured_as"], event["bundle_id_case_differs"]) == ("example", True)
    assert event["builds_from_instead"] is None


def test_an_ipa_with_a_link_outside_the_app_is_refused(config: Path, tmp_path: Path) -> None:
    """Review B1: 2.4.1's rule, as `--inspect-ipa` says it."""
    drop = _links_ipa(tmp_path / "Example.ipa", {_LINK: b"/etc"})

    result = _run(["--json", "--inspect-ipa", str(drop)])

    assert result.exit_code == 14
    (event,) = _events(result)
    assert (event["ok"], event["reason"]) == (False, "unsafe-links")


def test_an_encrypted_ipa_says_whether_this_mac_can_decrypt_it(
    config: Path, fakes: FakeTools, tmp_path: Path, no_keychain: None
) -> None:
    drop = _ipa(tmp_path / "Example.ipa", executable=ENCRYPTED)
    (ready,) = _events(_run(["--json", "--inspect-ipa", str(drop)]))
    (fakes.models / "enrollment.bin").unlink()
    (not_ready,) = _events(_run(["--json", "--inspect-ipa", str(drop)]))

    assert (ready["encrypted"], ready["decrypt_ready"]) == (True, True)
    assert (not_ready["encrypted"], not_ready["decrypt_ready"]) == (True, False)
    assert fakes.calls() == [], "reading an IPA runs no tool"


def test_a_file_graft_cant_use_is_one_event_then_exit_14(config: Path, tmp_path: Path) -> None:
    drop = _ipa(tmp_path / "Example.zip")

    result = _run(["--json", "--inspect-ipa", str(drop)])

    assert result.exit_code == 14
    assert _events(result) == [{
        "type": "ipa-info", "ok": False, "path": str(drop), "filename": "Example.zip",
        "reason": "not-ipa", "message": "Example.zip isn't an IPA",
    }]
    assert "isn't an IPA" in result.stderr


def test_a_stray_app_beside_inspect_ipa_is_refused(config: Path, tmp_path: Path) -> None:
    result = _run(["--json", "--inspect-ipa", str(_other(tmp_path)), "--app", "example"])

    assert result.exit_code == 2, result.output


def test_for_a_person_it_says_how_to_add_it(config: Path, tmp_path: Path) -> None:
    result = _run(["--inspect-ipa", str(_other(tmp_path))])

    assert result.exit_code == 0, result.output
    assert '{"type"' not in result.stdout
    assert "graft --add-app-manual --provide-ipa" in " ".join(result.stdout.split())


def test_the_app_knows_every_reason_the_cli_gives() -> None:
    """`ipa-info`'s reasons, spelled once in Python and once in CLIContract.swift."""
    source = contract_swift_source()
    start = source.index("enum IPAUnusable {")
    body = source[start: source.index("}", start)]
    swift = set(re.findall(r'static let \w+ = "([^"]+)"', body))
    assert swift == errors.IPAUnusableError.REASONS


def test_for_a_person_the_ipas_own_words_lose_their_control_characters(
    config: Path, tmp_path: Path
) -> None:
    """The name and version are whoever made the IPA's: an escape sequence in
    one would retitle Terminal's window or clear the screen when printed. The
    JSON keeps them exactly, escaped, so the app and an add use what's there."""
    info = {**BASE, "CFBundleIdentifier": "com.example.other",
            "CFBundleDisplayName": "Ot\x1b]0;x\x07h\x9b2Jer", "CFBundleShortVersionString": "2.0"}
    # Binary: an XML plist can't hold a control character.
    drop = _ipa(tmp_path / "Other.ipa", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))

    shown = _run(["--inspect-ipa", str(drop)])
    (event,) = _events(_run(["--json", "--inspect-ipa", str(drop)]))

    assert shown.exit_code == 0, shown.output
    assert not any(c in shown.stdout for c in "\x1b\x07\x9b"), repr(shown.stdout)
    assert "Oth2Jer 2.0" in shown.stdout
    assert (event["display_name"], event["version"]) == ("Ot\x1b]0;x\x07h\x9b2Jer", "2.0")


# --- the review of the CLI half (2026-11-30) ---------------------------------------


def _shared_nest(depth: int) -> list:
    """One list shared by both slots at every level: a binary plist stores
    it once, but `str()` writes it out 2^depth times."""
    nest: list = ["x"]
    for _ in range(depth):
        nest = [nest, nest]
    return nest


@pytest.mark.parametrize("value", [_shared_nest(22), 42, {"a": "b"}, ["com.example.app"]])
def test_a_bundle_id_that_isnt_text_is_bad_info_and_never_written_out(tmp_path: Path, value) -> None:
    """A 200-byte plist whose bundle id was a shared nest took seconds and a
    37 MB "bundle id" through `str()`."""
    info = {**BASE, "CFBundleIdentifier": value}
    drop = _ipa(tmp_path / "Example.ipa", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    started = time.monotonic()
    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(drop)
    assert caught.value.reason == "bad-info"
    assert time.monotonic() - started < 1


def test_a_version_that_is_a_container_is_bad_info(tmp_path: Path) -> None:
    info = {**BASE, "CFBundleShortVersionString": _shared_nest(22)}
    drop = _ipa(tmp_path / "Example.ipa", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(drop)
    assert caught.value.reason == "bad-info"


def test_a_number_version_is_read_as_text(tmp_path: Path) -> None:
    drop = _ipa(tmp_path / "Example.ipa", {**BASE, "CFBundleShortVersionString": 7})
    assert ipa_inspect.describe_ipa(drop).version == "7"


def test_a_bundle_id_and_version_too_long_to_stage_are_refused_before_the_add(tmp_path: Path) -> None:
    """The staged file is `<bundle id>_<version>.ipa`, at most 255 bytes: past
    that the add went through and staging failed (`File name too long`)."""
    drop = _ipa(tmp_path / "Example.ipa", {**BASE, "CFBundleIdentifier": "com.example." + "a" * 300})
    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(drop)
    assert caught.value.reason == "bad-info" and "too long" in caught.value.message


def test_staged_ipas_reads_a_container_as_missing_not_as_text(tmp_path: Path) -> None:
    info = {**BASE, "CFBundleDisplayName": _shared_nest(22)}
    path = _ipa(tmp_path / "x.ipa", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    started = time.monotonic()
    read = ipa_inspect.read_info_plist(path)
    assert read.display_name == "Unknown" and time.monotonic() - started < 1
    nested_id = _ipa(tmp_path / "y.ipa", plistlib.dumps({**BASE, "CFBundleIdentifier": _shared_nest(22)},
                                                        fmt=plistlib.FMT_BINARY))
    with pytest.raises(errors.IPAInspectionError):
        ipa_inspect.read_info_plist(nested_id)


@pytest.mark.parametrize("odd", ["21.9\u00b2", "\u00b2:1.0", "1." + "9" * 5000])
def test_a_version_with_odd_digits_compares_without_crashing(temp_config_env: Path, odd: str) -> None:
    """`str.isdigit` takes a superscript two, `int` refuses it, and `int`
    refuses a run past 4300 digits: an IPA's version reached `version_key`
    through `version_used_instead`, and `--inspect-ipa` ended with no event."""
    from graft_ipa.repo import version_key

    assert version_key(odd) is not None
    assert version_key("1." + "1" + "0" * 5000) > version_key("1.9"), "still a numeric order"
    assert version_key("21.16.2") > version_key("21.9.0") and version_key("1.007") == version_key("1.7")
    cfg = load_config(temp_config_env)
    _stage(cfg.cache_dir, "21.16.2")
    ipa_cache.version_used_instead(cfg, cfg.get_app("example"), "com.example.app", odd)


def test_a_device_family_past_four_digits_is_ignored_not_a_crash(tmp_path: Path) -> None:
    drop = _ipa(tmp_path / "Example.ipa", {**BASE, "UIDeviceFamily": ["1" * 5000, 2]})
    assert ipa_inspect.describe_ipa(drop).device_family == ["ipad"]


def test_a_folder_dropped_isnt_an_ipa_and_isnt_missing(tmp_path: Path) -> None:
    folder = tmp_path / "Example.app"
    folder.mkdir()
    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(folder)
    assert caught.value.reason == "not-ipa"


def test_a_hold_a_staging_couldnt_write_says_staging_not_get() -> None:
    said = appstore._hold_changed_warning("example", ("2.0", None), ("1.0", None), doing="the staging")
    assert "while the staging ran" in said and "get" not in said



@pytest.mark.parametrize("second", ["Payload/Z.app/Info.plist", "payload/a.APP/Info.plist"])
def test_an_ipa_with_two_apps_is_bad_layout_not_damaged_or_a_link(tmp_path: Path, second: str) -> None:
    """Graft would check one app and cyan build the other (the security pass
    on intake): refused before anything is read, as `bad-layout`, whose
    message the app shows as it is (the re-review: "damaged" sent someone
    with a sloppy repack looking in the wrong place)."""
    drop = _ipa(tmp_path / "Example.ipa", extra={second: plistlib.dumps({**BASE, "CFBundleIdentifier": "com.example.other"})})
    with pytest.raises(IPAUnusableError) as caught:
        ipa_inspect.describe_ipa(drop)
    assert caught.value.reason == "bad-layout" and "more than one app" in caught.value.message


def test_a_bad_layout_is_one_event_with_the_refusal_line(config: Path, tmp_path: Path) -> None:
    drop = _ipa(tmp_path / "Example.ipa", extra={"Payload/Z.app/Info.plist": plistlib.dumps(BASE)})

    result = _run(["--json", "--inspect-ipa", str(drop)])

    assert result.exit_code == 14
    (event,) = _events(result)
    assert (event["ok"], event["reason"]) == (False, "bad-layout")
    assert event["message"].startswith("This IPA holds more than one app (")
    assert event["message"].endswith("), so Graft won't use it.")



# --- the --provide-ipa path reads bounded too (the security pass on intake) -------


def test_read_info_plist_refuses_a_plist_past_the_cap_before_parsing_it(tmp_path: Path) -> None:
    """An XML string bomb took 1.3 GB before the bundle-id check."""
    drop = _ipa(tmp_path / "Example.ipa", {**BASE, "Padding": "x" * (ipa_inspect.MAX_INFO_PLIST + 10)})
    with pytest.raises(errors.IPAInspectionError, match="larger than"):
        ipa_inspect.read_info_plist(drop)


def test_read_info_plist_parses_from_bytes_not_from_the_stream(tmp_path: Path, monkeypatch) -> None:
    """A binary plist's reader seeks backwards; on a compressed stream each
    seek re-reads from the start (18 s for an 8 KB plist). Read into bytes
    first, as `describe_ipa` does."""
    drop = _ipa(tmp_path / "Example.ipa", plistlib.dumps(BASE, fmt=plistlib.FMT_BINARY))
    streamed: list[object] = []
    real_load = plistlib.load
    monkeypatch.setattr(plistlib, "load", lambda f, *a, **k: (
        streamed.append(f) if isinstance(f, zipfile.ZipExtFile) else None) or real_load(f, *a, **k))
    assert ipa_inspect.read_info_plist(drop).bundle_id == "com.example.app"
    assert streamed == [], "never plistlib.load on the zip stream"


def test_the_provide_path_refuses_a_central_directory_past_the_cap(tmp_path: Path, monkeypatch) -> None:
    monkeypatch.setattr(ipa_inspect, "MAX_CENTRAL_DIRECTORY", 64)
    drop = _ipa(tmp_path / "Example.ipa")
    with pytest.raises(errors.IPAInspectionError, match="more than any app"):
        ipa_inspect.read_info_plist(drop)
    with pytest.raises(errors.IPAValidationError):
        __import__("graft_ipa.archive_links", fromlist=["refuse_ipa"]).refuse_ipa(drop)
    assert appstore.main_binary_encrypted.__module__  # premise: importable
    with pytest.raises(errors.IPAInspectionError, match="more than any app"):
        appstore.main_binary_encrypted(drop)



def test_a_long_device_family_is_read_only_as_far_as_its_first_few(tmp_path: Path) -> None:
    """A 2 MB IPA with 310k entries ran the CLI past the app's 30 s timeout
    (a list's `in` per entry: quadratic). No app names more than a few."""
    long = [2, 1, 2, *range(100, 100 + 40_000)]
    found = ipa_inspect.describe_ipa(_ipa(tmp_path / "Example.ipa", {**BASE, "UIDeviceFamily": long}))
    assert found.device_family[:2] == ["ipad", "iphone"]
    assert len(found.device_family) <= ipa_inspect.MAX_DEVICE_FAMILIES



@pytest.mark.parametrize("key", ["CFBundleDisplayName", "CFBundleName"])
def test_a_name_past_the_cap_is_cut_to_it(tmp_path: Path, key: str) -> None:
    """A 3.5 MB name became a 3.5 MB app key and display name: config.yaml
    7 MB, `--list` seven times slower (the security pass on intake)."""
    info = {k: v for k, v in BASE.items() if k not in ("CFBundleDisplayName", "CFBundleName")}
    drop = _ipa(tmp_path / "Example.ipa", {**info, key: "Example " * 100_000})

    found = ipa_inspect.describe_ipa(drop)
    staged = ipa_inspect.read_info_plist(drop)

    for name in (found.display_name, staged.display_name):
        assert name.startswith("Example Example")
        assert ipa_inspect.MAX_NAME - 1 <= len(name) <= ipa_inspect.MAX_NAME  # describe trims the cut's space
