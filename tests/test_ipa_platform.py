"""`ipa_platform`: an IPA's platform from its Info.plist and its main
binary's LC_BUILD_VERSION, the binary deciding (spec §2.3). Fixture IPAs
are built here: a plist and a header-only Mach-O (`tests/macho_builder.py`)."""

from __future__ import annotations

import plistlib
import zipfile
from pathlib import Path

import pytest

from graft_ipa import ipa_platform
from graft_ipa.errors import IPAValidationError

from . import macho_builder as mb

PLATFORM_TVOS = 3  # <mach-o/loader.h>


def make_ipa(path: Path, *, plist: dict | None = None, binary: bytes | None = None,
             bundle_id: str = "com.example.app", exe: str = "Example") -> Path:
    info = {"CFBundleIdentifier": bundle_id, "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": exe, **(plist or {})}
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", plistlib.dumps(info))
        if binary is not None:
            zf.writestr(f"Payload/Example.app/{exe}", binary)
    return path


TVOS_PLIST = {"DTPlatformName": "appletvos", "CFBundleSupportedPlatforms": ["AppleTVOS"],
              "UIDeviceFamily": [3]}
IOS_PLIST = {"DTPlatformName": "iphoneos", "CFBundleSupportedPlatforms": ["iPhoneOS"],
             "UIDeviceFamily": [1, 2]}


def tvos_binary(cryptid: int = 0) -> bytes:
    return mb.thin([mb.build_version_cmd(PLATFORM_TVOS, "17.0"), mb.encryption_cmd(cryptid)])


def ios_binary(cryptid: int = 0) -> bytes:
    return mb.thin([mb.build_version_cmd(mb.PLATFORM_IOS, "15.0"), mb.encryption_cmd(cryptid)])


def test_a_tvos_ipa_is_tvos(tmp_path) -> None:
    got = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary()))
    assert got.platform == "tvos"
    assert (got.from_plist, got.from_binary, got.encrypted) == ("tvos", "tvos", False)
    assert got.minimum_os == "17.0"


def test_an_ios_ipa_is_ios(tmp_path) -> None:
    got = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=IOS_PLIST, binary=ios_binary()))
    assert (got.platform, got.from_plist, got.from_binary) == ("ios", "ios", "ios")


def test_the_binary_decides_when_the_plist_disagrees(tmp_path) -> None:
    got = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=IOS_PLIST, binary=tvos_binary()))
    assert (got.platform, got.from_plist, got.from_binary) == ("tvos", "ios", "tvos")
    got = ipa_platform.detect(make_ipa(tmp_path / "b.ipa", plist=TVOS_PLIST, binary=ios_binary()))
    assert got.platform == "ios"


def test_an_encrypted_tvos_ipa_says_so(tmp_path) -> None:
    got = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary(1)))
    assert got.platform == "tvos" and got.encrypted


@pytest.mark.parametrize(("plist", "want"), [
    ({"DTPlatformName": "appletvos"}, "tvos"),
    ({"CFBundleSupportedPlatforms": ["AppleTVOS"]}, "tvos"),
    ({"UIDeviceFamily": [3]}, "tvos"),
    ({"DTPlatformName": "iphoneos"}, "ios"),
    ({"UIDeviceFamily": [1]}, "ios"),
    ({}, None),
    ({"UIDeviceFamily": "3"}, None),
])
def test_the_plist_alone(plist, want) -> None:
    assert ipa_platform.from_info_plist(plist) == want


def test_a_binary_that_isn_t_mach_o_leaves_it_to_the_plist(tmp_path) -> None:
    got = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=b"not mach-o"))
    assert (got.platform, got.from_binary, got.encrypted) == ("tvos", None, None)


def test_nothing_said_anywhere_is_ios_as_every_app_before(tmp_path) -> None:
    got = ipa_platform.detect(make_ipa(tmp_path / "a.ipa"))
    assert got.platform == "ios"


def test_a_missing_executable_is_no_answer_from_the_binary(tmp_path) -> None:
    got = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=None))
    assert got.from_binary is None and got.platform == "tvos"


def test_an_executable_name_that_climbs_out_is_not_read(tmp_path) -> None:
    """The plist names `../../evil`: nothing outside the app is read for it."""
    path = tmp_path / "a.ipa"
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", plistlib.dumps(
            {"CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "../../evil", **TVOS_PLIST}))
        zf.writestr("Payload/Example.app/Example", tvos_binary())
        zf.writestr("evil", tvos_binary())
    got = ipa_platform.detect(path)
    assert got.from_binary is None


def test_a_member_named_out_of_the_app_refuses_the_ipa(tmp_path) -> None:
    """Stored at `Payload/Example.app/../../evil`: not a plain name, so the
    whole IPA is refused (2.5's `refuse_ipa_shape`)."""
    from graft_ipa.archive_links import IPAShapeRefusal

    with pytest.raises(IPAShapeRefusal, match="plain form"):
        ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary(),
                                     exe="../../evil"))


def test_no_temporary_copy_is_left_behind(tmp_path, monkeypatch) -> None:
    import tempfile

    work = tmp_path / "tmp"
    work.mkdir()
    monkeypatch.setattr(tempfile, "tempdir", str(work))
    ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary()))
    assert list(work.iterdir()) == []


def test_refuse_encrypted_tvos_wording(tmp_path) -> None:
    detected = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST,
                                            binary=tvos_binary(1)))
    with pytest.raises(IPAValidationError) as e:
        ipa_platform.refuse_unusable(detected)
    assert e.value.message == (
        "This tvOS app is still encrypted. Graft can decrypt iPhone and iPad apps on this Mac, "
        "but not Apple TV apps. Use a decrypted IPA."
    )


def test_an_encrypted_ios_ipa_is_left_to_the_decrypt_step(tmp_path) -> None:
    detected = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=IOS_PLIST, binary=ios_binary(1)))
    ipa_platform.refuse_unusable(detected)  # no refusal: Graft decrypts it


@pytest.mark.parametrize(("ipa", "app", "words"), [
    ("tvos", "ios", "This IPA is an app for Apple TV, and Example is an app for iPhone and iPad"),
    ("ios", "tvos", "This IPA is an app for iPhone and iPad, and Example is an app for Apple TV"),
])
def test_a_platform_mismatch_is_named(ipa, app, words) -> None:
    err = ipa_platform.mismatch("Example", ipa_platform=ipa, app_platform=app)
    assert err.message.startswith(words)
    assert "two Graft apps" in (err.hint or "")


# --- bounded reads only (the release session's intake security pass) ---------

def test_the_binary_is_read_in_memory_capped_and_never_copied(tmp_path, monkeypatch) -> None:
    import shutil

    monkeypatch.setattr(ipa_platform, "BINARY_READ_LIMIT", 4096)
    monkeypatch.setattr(shutil, "copyfileobj",
                        lambda *a, **k: pytest.fail("the main binary was copied out"))
    big = tvos_binary() + b"\0" * (1024 * 1024)  # headers first, then 1 MB of body
    got = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=IOS_PLIST, binary=big))
    assert got.from_binary == "tvos", "the headers inside the cap are read"


def test_the_read_limit_is_64_mb() -> None:
    assert ipa_platform.BINARY_READ_LIMIT == 64 * 1024 * 1024


def test_macho_reads_load_commands_from_bytes() -> None:
    from graft_ipa import macho

    assert macho.build_versions_in(tvos_binary(), "Example") == [(3, (17, 0, 0))]
    assert macho.cryptids_in(tvos_binary(1), "Example") == [1]


def _two_apps(path, second="Other.app"):
    with zipfile.ZipFile(path, "w") as zf:
        for app in ("Example.app", second):
            zf.writestr(f"Payload/{app}/Info.plist", plistlib.dumps(
                {"CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "Example",
                 **TVOS_PLIST}))
            zf.writestr(f"Payload/{app}/Example", tvos_binary())
    return path


@pytest.mark.parametrize("second", ["Other.app", "example.APP"])
def test_more_than_one_app_in_payload_is_unreadable(tmp_path, second) -> None:
    # `example.APP` beside `Example.app` is one folder on this Mac, so its
    # Info.plist is a name twice; either way the IPA is refused.
    with pytest.raises(IPAValidationError, match="more than one app|twice"):
        ipa_platform.detect(_two_apps(tmp_path / "a.ipa", second))


def test_a_name_with_a_backslash_is_unreadable(tmp_path) -> None:
    ipa = make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary())
    with zipfile.ZipFile(ipa, "a") as zf:
        zf.writestr("Payload\\Example.app\\Info.plist", b"x")
    with pytest.raises(IPAValidationError):
        ipa_platform.detect(ipa)


def test_a_name_twice_is_refused_as_the_rest_of_graft_refuses_it(tmp_path) -> None:
    """One rule for an IPA's shape (`archive_links.refuse_ipa_shape`, 2.5's
    intake): the platform read refuses what staging and cyan's build would."""
    import warnings

    from graft_ipa.archive_links import IPAShapeRefusal

    ipa = make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary())
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")  # zipfile warns on a duplicate name
        with zipfile.ZipFile(ipa, "a") as zf:
            zf.writestr("Payload/Example.app/info.plist", b"x")
    with pytest.raises(IPAShapeRefusal, match="twice"):
        ipa_platform.detect(ipa)


def test_the_platform_read_opens_the_ipa_bounded(tmp_path, monkeypatch) -> None:
    """Its central directory capped as every other open's (`open_bounded`)."""
    from graft_ipa import ipa_inspect
    from graft_ipa.errors import IPAInspectionError

    ipa = make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=tvos_binary())
    monkeypatch.setattr(ipa_inspect, "MAX_CENTRAL_DIRECTORY", 10)
    with pytest.raises(IPAInspectionError, match="more than any app"):
        ipa_platform.detect(ipa)


# --- what can't be read is "can't tell", never a crash (review P10) ----------

def test_a_corrupt_deflated_binary_is_no_answer_from_the_binary(tmp_path) -> None:
    ipa = tmp_path / "a.ipa"
    info = {"CFBundleIdentifier": "com.example.app", "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "Example", **TVOS_PLIST}
    with zipfile.ZipFile(ipa, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("Payload/Example.app/Info.plist", plistlib.dumps(info))
        zf.writestr("Payload/Example.app/Example", tvos_binary() + b"\x01" * 4096)
    data = bytearray(ipa.read_bytes())
    start = data.index(b"Payload/Example.app/Example") + len("Payload/Example.app/Example")
    for i in range(start, start + 40):
        data[i] ^= 0xFF
    ipa.write_bytes(bytes(data))
    got = ipa_platform.detect(ipa)
    assert got.platform == "tvos" and got.from_binary is None and got.encrypted is None


def test_a_slice_past_the_read_limit_is_can_t_tell_and_left_to_the_build(tmp_path, monkeypatch) -> None:
    monkeypatch.setattr(ipa_platform, "BINARY_READ_LIMIT", 64 * 1024)
    big = mb.fat([(mb.CPU_ARM64, tvos_binary(1)), (mb.CPU_ARM64 + 1, tvos_binary(1))],
                 align=128 * 1024)
    got = ipa_platform.detect(make_ipa(tmp_path / "a.ipa", plist=TVOS_PLIST, binary=big))
    assert got.encrypted is None
    ipa_platform.refuse_unusable(got)  # not refused at intake: stage 2.5 judges it
