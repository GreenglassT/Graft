"""`apple_portal` per platform (spec §3): a tvOS App Development profile for
an Apple TV, its own cache file and name so the iOS and tvOS profiles of one
App ID never overwrite each other, only Apple TVs in it; and registering a
device. Every App Store Connect call is a stand-in."""

from __future__ import annotations

import base64
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from graft_ipa import apple_portal, mobileprovision
from graft_ipa.apple_portal import ASCClient, BundleId, Certificate, Device, Profile

TV = "0000XXXX-XXXXXXXXXXXXXX0A"
PHONE = "0000XXXX-XXXXXXXXXXXXXX01"


def test_the_platform_table() -> None:
    assert apple_portal.PLATFORMS["ios"].profile_type == "IOS_APP_DEVELOPMENT"
    assert apple_portal.PLATFORMS["ios"].device_classes == frozenset({"IPHONE", "IPAD", "IPOD"})
    assert apple_portal.PLATFORMS["tvos"].profile_type == "TVOS_APP_DEVELOPMENT"
    assert apple_portal.PLATFORMS["tvos"].device_classes == frozenset({"APPLE_TV"})


def test_the_tvos_cache_file_and_name_carry_the_platform_and_ios_s_are_unchanged(tmp_path: Path) -> None:
    ios = apple_portal.profile_cache_path(tmp_path, "com.example.*")
    tvos = apple_portal.profile_cache_path(tmp_path, "com.example.*", platform="tvos")
    assert ios.name == "com_example_x.mobileprovision"
    assert tvos.name == "com_example_x_tvos.mobileprovision"
    assert apple_portal.profile_name("com.example.*") == "graft com.example.* dev"
    assert apple_portal.profile_name("com.example.*", platform="tvos") == "graft com.example.* tvos dev"


def _client(devices: list[Device], existing: list[Profile] = ()) -> MagicMock:
    client = MagicMock(spec=ASCClient)
    client.list_bundle_ids.return_value = [
        BundleId(id="bid1", identifier="com.example.*", name="x", platform="IOS")
    ]
    client.list_certificates.return_value = [Certificate(
        id="cert1", certificate_type="DEVELOPMENT", display_name="Apple Development: Example",
        serial_number="DEADBEEF", expiration=None,
    )]
    client.list_devices.return_value = devices
    client.list_profiles.return_value = list(existing)
    client.create_profile.return_value = Profile(
        id="prof1", name="x", profile_type="TVOS_APP_DEVELOPMENT", uuid="u", expiration=None,
        profile_content_b64=base64.b64encode(b"PROFILE").decode(),
    )
    return client


def _devices() -> list[Device]:
    return [
        Device(id="dev-phone", udid=PHONE, name="Example iPhone", platform="IOS", status="ENABLED",
               device_class="IPHONE"),
        Device(id="dev-tv", udid=TV, name="Example TV", platform="IOS", status="ENABLED",
               device_class="APPLE_TV"),
    ]


def _ensure(client, tmp_path, *, platform, udids):
    with patch.object(apple_portal.mobileprovision, "cache_problem", return_value=None):
        return apple_portal.ensure_profile_for_bundle(
            client, bundle_id="com.example.app", cert_serial="DEADBEEF", device_udids=udids,
            cache_dir=tmp_path, platform=platform,
        )


def test_a_tvos_profile_is_the_tvos_type_named_for_tvos_with_only_apple_tvs(tmp_path: Path) -> None:
    client = _client(_devices())
    result = _ensure(client, tmp_path, platform="tvos", udids=[TV, PHONE])
    client.list_profiles.assert_called_once_with(profile_type="TVOS_APP_DEVELOPMENT")
    kwargs = client.create_profile.call_args.kwargs
    assert kwargs["profile_type"] == "TVOS_APP_DEVELOPMENT"
    assert kwargs["name"] == "graft com.example.* tvos dev"
    assert kwargs["device_ids"] == ["dev-tv"]
    assert result.profile_path == tmp_path / "com_example_x_tvos.mobileprovision"
    assert result.unregistered_devices == (PHONE,), "an iPhone can't be in a tvOS profile"


def test_an_ios_profile_leaves_an_apple_tv_out(tmp_path: Path) -> None:
    client = _client(_devices())
    client.create_profile.return_value = Profile(
        id="prof1", name="x", profile_type="IOS_APP_DEVELOPMENT", uuid="u", expiration=None,
        profile_content_b64=base64.b64encode(b"PROFILE").decode(),
    )
    result = _ensure(client, tmp_path, platform="ios", udids=[PHONE, TV])
    kwargs = client.create_profile.call_args.kwargs
    assert kwargs["profile_type"] == "IOS_APP_DEVELOPMENT"
    assert kwargs["name"] == "graft com.example.* dev"
    assert kwargs["device_ids"] == ["dev-phone"]
    assert result.unregistered_devices == (TV,)


def test_an_ios_device_asc_gives_no_class_for_still_counts_for_ios(tmp_path: Path) -> None:
    """App Store Connect has sent devices with no `deviceClass`: an iOS
    profile takes them as before, a tvOS profile never does."""
    bare = [Device(id="dev-bare", udid=PHONE, name="x", platform="IOS", status="ENABLED")]
    client = _client(bare)
    _ensure(client, tmp_path, platform="ios", udids=[PHONE])
    assert client.create_profile.call_args.kwargs["device_ids"] == ["dev-bare"]
    with pytest.raises(apple_portal.PortalError, match="Apple TV"):
        _ensure(_client(bare), tmp_path / "t", platform="tvos", udids=[PHONE])


def test_an_existing_ios_profile_is_never_taken_for_the_tvos_one(tmp_path: Path) -> None:
    ios = Profile(id="p-ios", name="graft com.example.* dev", profile_type="IOS_APP_DEVELOPMENT",
                  uuid="u", expiration=None, profile_content_b64=None)
    client = _client(_devices(), existing=[ios])
    _ensure(client, tmp_path, platform="tvos", udids=[TV])
    client.get_profile.assert_not_called()
    client.delete_profile.assert_not_called()


def test_the_cache_is_judged_for_the_platform(tmp_path: Path) -> None:
    client = _client(_devices())
    seen: list[dict] = []

    def judged(*args, **kwargs):
        seen.append(kwargs)
        return None

    with patch.object(apple_portal.mobileprovision, "cache_problem", side_effect=judged):
        apple_portal.ensure_profile_for_bundle(
            client, bundle_id="com.example.app", cert_serial="DEADBEEF", device_udids=[TV],
            cache_dir=tmp_path, platform="tvos",
        )
    assert seen and all(k.get("platform") == "tvos" for k in seen)


def test_an_unknown_platform_is_refused(tmp_path: Path) -> None:
    with pytest.raises(ValueError):
        apple_portal.profile_cache_path(tmp_path, "com.example.*", platform="watchos")


# --- the profile's own platform ---------------------------------------------

def _profile_with(tmp_path: Path, platforms) -> Path:
    path = tmp_path / "p.mobileprovision"
    path.write_bytes(b"x")
    return path


@pytest.mark.parametrize(("declared", "platform", "problem"), [
    (["iOS"], "tvos", True),
    (["tvOS"], "tvos", False),
    (["tvOS"], "ios", True),
    (["iOS", "xrOS", "visionOS"], "ios", False),
    (None, "tvos", False),
    (["iOS"], None, False),
])
def test_cache_problem_names_a_profile_for_another_platform(tmp_path, declared, platform, problem) -> None:
    plist = {"TeamIdentifier": ["ABCDE12345"]}
    if declared is not None:
        plist["Platform"] = declared
    path = tmp_path / "p.mobileprovision"
    path.write_bytes(b"x")
    with patch.object(mobileprovision, "decode", return_value=plist):
        got = mobileprovision.cache_problem(path, platform=platform)
    assert (got is not None) is problem
    if problem:
        assert "for" in got


@pytest.mark.parametrize(("declared", "platform", "ok"), [
    (["tvOS"], "tvos", True), (["iOS"], "tvos", False), (["tvOS"], "ios", False),
    (["iOS"], "ios", True), (None, "tvos", None), ([], "ios", None), ("iOS", "ios", None),
])
def test_profile_platform_matches(declared, platform, ok) -> None:
    plist = {} if declared is None else {"Platform": declared}
    assert mobileprovision.platform_matches(plist, platform) is ok
