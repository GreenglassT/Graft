"""Which developer disk image is Graft's own, as the device reports it.

Before iOS 27, the mounted image's signature tells Graft's own mount from
one made since (LookupImage's, else CopyDevices'). On iOS 27 the device
reports none: an iPad on 27.0, right after Graft's own mount, gave
LookupImage's NotMountedError and one CopyDevices entry with the image's
version and a fixed backing path, and no `ImageSignature`. So on iOS 27
Graft goes by its own record of setting the image up on that device, and
the version CopyDevices reports for it then and now. `Images` answers in
that entry's shape, with placeholder values.

pymobiledevice3's own `PersonalizedImageMounter` runs (11.59 and 11.61 are
the same file); only the plists on its wire are scripted
(`tests/jit_lockdown_standins.py`). cryptexd and Apple are stand-ins; so is
the tunnel, under Graft's own `RsdDevice`, whose removal is `ddi.remove`."""

from __future__ import annotations

import asyncio
import hashlib
import plistlib
from pathlib import Path
from types import SimpleNamespace

import pytest

from graft_ipa import developer_mode, device_session, installer
from graft_ipa.config import load_config
from graft_ipa.jit import command, ddi, diagnose, tss
from graft_ipa.jit import session as session_mod
from tests.jit_fake_debugproxy import stand_in_checked  # noqa: F401  (autouse)
from tests.jit_fakes import UDID
from tests.jit_lockdown_standins import FakeLockdown, mounter
from tests.test_jit_command import Heard
from tests.usbmux_standins import usbmux_fixture  # noqa: F401  (the `usbmux` fixture)

TICKET = b"the cryptex's ticket"
IDENTITY = {"ApBoardID": "0x0C", "ApChipID": "0x8130", "Cryptex1,NonceDomain": 1,
            "Manifest": {"Cryptex1,GenericDmg": {"Info": {"Path": "Image.dmg"}}}}
FILES = {
    "Image.dmg": b"image",
    "BuildManifest.plist": plistlib.dumps({"ProductBuildVersion": "TEST1", "BuildIdentities": [IDENTITY]}),
    "Image.dmg.trustcache": b"trust",
    "Image.dmg.cryptex_info": b"info",
    "Image.dmg.root_hash": b"volume",
}
#: The image's version as CopyDevices reports it (`PersonalizedImageVersion`
#: and `PersonalizedImageVersionInfo.ProductBuildVersion`), and cryptexd's
#: version of its cryptex: placeholders.
VERSION, BUILD = "100.1", "TEST1"
CRYPTEX_VERSION = "1.2.3.0"
#: When Graft set it up, as `ddi._now` gives it in these tests.
SET_UP_AT = "2026-01-02T03:04:05Z"


def sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


class Images:
    """What the device's image mounter knows: LookupImage, which answers a
    mounted image with an empty signature; CopyDevices, which lists it with
    its version and, on iOS 27, no signature. `signature` adds one, as an
    image mounter that reports it does."""

    def __init__(self, *, mounted: bool = False, signature: object = None) -> None:
        self.mounted, self.signature = mounted, signature
        self.version, self.build = VERSION, BUILD
        #: cryptexd's side: a DDI cryptex installed though its image isn't
        #: mounted, what was uninstalled, how many installs.
        self.installed_unmounted = False
        self.uninstalled: list[str] = []
        self.installs = 0
        self.assets: SimpleNamespace | None = None

    def entry(self) -> dict:
        found = {"DiskImageType": "Personalized", "PersonalizedImageType": "DeveloperDiskImage",
                 "PersonalizedImageVersion": self.version,
                 "PersonalizedImageVersionInfo": {"BuildVersion": "1", "Platform": "iOS",
                                                  "ProductBuildVersion": self.build},
                 "IsMounted": True, "MountPath": "/System/Developer",
                 "BackingImage": "/private/var/db/example/cryptex/gdmg"}
        if self.signature is not None:
            found["ImageSignature"] = self.signature
        return found

    def answer(self, request: dict) -> dict | None:
        lookup = {"ImagePresent": self.mounted, "ImageSignature": []}
        return mounter(lookup=lookup, devices=[self.entry()] if self.mounted else [])(request)


def _image(images: Images) -> ddi.MountedImage:
    session = FakeLockdown(ios="27.0", services={"mobile_image_mounter": images.answer})
    return asyncio.run(ddi.mounted_image(session))


def test_on_ios_27_the_device_reports_the_image_s_version_and_no_signature() -> None:
    """The measured shape: Graft reads the version, and no signature."""
    assert _image(Images(mounted=True)) == ddi.MountedImage(signature=None, version=f"{VERSION} ({BUILD})")


@pytest.mark.parametrize("signature", [TICKET, [TICKET]])
def test_an_empty_lookup_falls_back_to_copy_devices(signature) -> None:
    assert _image(Images(mounted=True, signature=signature)).signature == sha(TICKET)


def test_an_empty_bytes_lookup_falls_back_too() -> None:
    """In case a pymobiledevice3 hands the empty signature back rather than raising."""
    def answer(request: dict) -> dict | None:
        if request.get("Command") == "LookupImage":
            return {"ImagePresent": True, "ImageSignature": b""}
        return Images(mounted=True, signature=TICKET).answer(request)

    session = FakeLockdown(ios="27.0", services={"mobile_image_mounter": answer})
    assert asyncio.run(ddi.mounted_image(session)).signature == sha(TICKET)


def test_lookup_s_own_signature_comes_first() -> None:
    def answer(request: dict) -> dict | None:
        if request.get("Command") == "LookupImage":
            return {"ImageSignature": [b"looked up"]}
        raise AssertionError("CopyDevices asked when LookupImage answered")

    session = FakeLockdown(services={"mobile_image_mounter": answer})
    assert asyncio.run(ddi.mounted_image(session)) == ddi.MountedImage(signature=sha(b"looked up"), version=None)


@pytest.mark.parametrize("images", [Images(mounted=False), Images(mounted=True, signature=b""),
                                    Images(mounted=True, signature=[])])
def test_no_signature_anywhere_is_none(images) -> None:
    assert _image(images).signature is None


@pytest.mark.parametrize("missing", ["PersonalizedImageVersion", "PersonalizedImageVersionInfo"])
def test_a_version_half_reported_is_no_version(missing) -> None:
    images = Images(mounted=True)
    entry = images.entry()
    del entry[missing]

    def answer(request: dict) -> dict | None:
        return mounter(lookup={"ImagePresent": True, "ImageSignature": []}, devices=[entry])(request)

    session = FakeLockdown(ios="27.0", services={"mobile_image_mounter": answer})
    assert asyncio.run(ddi.mounted_image(session)).version is None


@pytest.fixture
def cryptex(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Images:
    """The cryptex set swapped for a small one, downloaded; cryptexd and
    Apple standing in; the device's images (none mounted yet)."""
    from pymobiledevice3.services import cryptexd

    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path / "data"))
    files = tuple(ddi.DdiFile(n, len(c), sha(c)) for n, c in FILES.items())
    small = ddi.DdiSet("cryptex", "TEST1", "folder-cryptex", files)
    monkeypatch.setattr(ddi, "CRYPTEX", small)
    monkeypatch.setattr(ddi, "_now", lambda: SET_UP_AT)
    where = ddi.folder(small)
    where.mkdir(parents=True)
    for name, data in FILES.items():
        (where / name).write_bytes(data)
    images = Images()

    class Cryptexd:
        def __init__(self, rsd):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *_a):
            return None

        async def copy_installed(self):
            return [SimpleNamespace(identifier=cryptexd.DDI_CRYPTEX_IDENTIFIER, version=CRYPTEX_VERSION)] \
                if images.mounted or images.installed_unmounted else []

        async def uninstall(self, identifier, version=None):
            images.uninstalled.append(identifier)

        async def read_personalization_identifiers(self):
            return {"img4_chip_ecid": 42}

        async def cryptex_nonce(self, domain):
            return b"nonce"

        async def install(self, image, trustcache, im4m, info, volumehash, properties):
            images.installs += 1
            images.mounted = True  # no signature reported for it, as measured

    assets = SimpleNamespace(image=FILES["Image.dmg"], trustcache=FILES["Image.dmg.trustcache"],
                             info=FILES["Image.dmg.cryptex_info"], volumehash=FILES["Image.dmg.root_hash"],
                             cryptex1_properties={}, build_identity=IDENTITY, nonce_domain=1)
    images.assets = assets
    monkeypatch.setattr(cryptexd, "CryptexdService", Cryptexd)
    monkeypatch.setattr(cryptexd, "load_cryptex1_assets", lambda where: images.assets)
    monkeypatch.setattr(cryptexd, "require_ddi_cryptex_support", lambda version, udid: None)
    monkeypatch.setattr(tss, "cryptex_request", lambda assets, identifiers, nonce: {"Cryptex1": True})
    monkeypatch.setattr(tss, "_post", lambda body, *_a: b"STATUS=0&MESSAGE=SUCCESS&REQUEST_STRING="
                        + plistlib.dumps({"Cryptex1,Ticket": TICKET}))
    return images


@pytest.fixture
def cfg(temp_config_env: Path):
    return load_config(temp_config_env)


@pytest.fixture
def ipad(cfg, cryptex: Images, usbmux, monkeypatch) -> dict:
    """An iPad on iOS 27 on the cable, as `--jit-check`, `--jit-prepare` and
    `--jit-remove-ddi` reach it: its lockdown (paired or not) over
    `cryptex`'s image mounter, and Graft's own `RsdDevice` over a tunnel
    stand-in, whose removal (`remove_personalized_ddi`) takes the image off."""
    from pymobiledevice3 import lockdown
    from pymobiledevice3.services import mobile_image_mounter

    def session() -> FakeLockdown:
        return FakeLockdown(ios="27.0", product="iPad16,1", services={"mobile_image_mounter": cryptex.answer})

    async def opened(*_a, **_kw):
        return session()

    usbmux.plug(UDID)
    monkeypatch.setattr(installer, "resolve_target",
                        lambda cfg, app, udid=None: installer.Target(UDID, "Example iPad", "usb"))
    monkeypatch.setattr(device_session, "open_lockdown", opened)
    monkeypatch.setattr(lockdown, "create_using_usbmux", opened)
    monkeypatch.setattr(developer_mode, "require_on", lambda *a, **k: None)
    seen: dict = {"removed": []}

    async def tunnel(self) -> None:
        self._rsd = session()

    async def remove_personalized_ddi(rsd) -> None:
        seen["removed"].append(rsd)
        cryptex.mounted = False

    monkeypatch.setattr(session_mod.RsdDevice, "open", tunnel)
    monkeypatch.setattr(mobile_image_mounter, "remove_personalized_ddi", remove_personalized_ddi)
    return seen


def _check(cfg) -> dict:
    heard = Heard()
    command.check(cfg, device=None, app_name=None, bundle_id=None, livecontainer=False,
                  lc_bundle_id=None, out=heard.out())
    return heard.last("jit-check")


def _remove(cfg) -> dict:
    heard = Heard()
    command.remove_ddi(cfg, device=None, out=heard.out())
    return heard.last("jit-ddi-removed")


def _prepare(cfg) -> None:
    heard = Heard()
    command.prepare(cfg, device=None, out=heard.out())
    assert heard.last("jit-prepared")["ddi"] == "mounted-now"


CANT_TELL = "Graft can't tell whether the developer disk image on this device is the one it set up: "


def test_on_ios_27_graft_s_own_record_and_version_offer_remove_and_remove_forgets_it(cfg, ipad,
                                                                                     cryptex) -> None:
    """Graft's mount, recorded with the version the device reports, is the
    one `--jit-check` calls Graft's (what offers Remove, with when it was
    set up), and `--jit-remove-ddi` takes it off and forgets it."""
    from pymobiledevice3.services import cryptexd

    _prepare(cfg)
    assert ddi.mounted_by_graft(cfg.state_dir, UDID) == {
        "kind": "cryptex", "build": "TEST1", "signature": None, "image_version": f"{VERSION} ({BUILD})",
        "cryptex": {"identifier": cryptexd.DDI_CRYPTEX_IDENTIFIER, "version": CRYPTEX_VERSION},
        "set_up_at": SET_UP_AT}

    event = _check(cfg)
    assert (event["ddi"], event["ddi_persists"]) == ("mounted", "until-removed")
    assert event["ddi_ours"] is True and event["ddi_set_up_at"] == SET_UP_AT

    assert _remove(cfg) == {"udid": UDID, "removed": True, "reason": None}
    assert len(ipad["removed"]) == 1 and not cryptex.mounted
    assert ddi.mounted_by_graft(cfg.state_dir, UDID) is None  # cleared by the removal itself
    after = _check(cfg)
    assert (after["ddi"], after["ddi_ours"], after["ddi_set_up_at"]) == ("not-mounted", False, None)


def test_on_ios_27_an_image_graft_has_no_record_of_is_left_alone(cfg, ipad, cryptex) -> None:
    """Set up by another tool, or by Graft with its record gone: nothing on
    the device says which, so Graft can't tell, and leaves it."""
    cryptex.mounted = True
    event = _check(cfg)
    assert (event["ddi"], event["ddi_ours"], event["ddi_set_up_at"]) == ("mounted", False, None)
    said = _remove(cfg)
    assert said == {"udid": UDID, "removed": False,
                    "reason": CANT_TELL + "it has no record of setting one up here, so Graft leaves it"}
    assert ipad["removed"] == [] and cryptex.mounted


def test_on_ios_27_a_different_version_since_is_left_alone(cfg, ipad, cryptex) -> None:
    """Graft set one up; another tool removed it and set up another version."""
    _prepare(cfg)
    cryptex.version, cryptex.build = "100.2", "TEST2"
    event = _check(cfg)
    assert (event["ddi"], event["ddi_ours"], event["ddi_set_up_at"]) == ("mounted", False, None)
    said = _remove(cfg)
    assert said == {"udid": UDID, "removed": False,
                    "reason": CANT_TELL + "the device doesn't report the version Graft set up, so Graft leaves it"}
    assert ipad["removed"] == [] and cryptex.mounted
    assert ddi.mounted_by_graft(cfg.state_dir, UDID) is not None  # still mounted: the record stays


def _mount_27(state: Path, images: Images) -> None:
    session = FakeLockdown(ios="27.0", services={"mobile_image_mounter": images.answer})
    asyncio.run(ddi.mount(lockdown=session, rsd=session, udid=UDID, device="Example iPad",
                          ios_version="27.0", state_dir=state, progress=lambda *a: None))


@pytest.mark.parametrize("asset, changed", [
    ("image", b"imagf"),
    ("trustcache", b"trusx"),
    ("info", b"infx"),
    ("volumehash", b"volumx"),
    ("build_identity", {**IDENTITY, "Cryptex1,NonceDomain": 2}),
])
def test_every_asset_the_cryptex_loader_read_is_checked_against_the_pins(tmp_path, cryptex, asset,
                                                                       changed) -> None:
    """Not only Image.dmg: the trust cache, the info, the root hash and the
    manifest's build identity too, as they'll be sent (release review)."""
    cryptex.assets = SimpleNamespace(**{**vars(cryptex.assets), asset: changed})
    with pytest.raises(diagnose.JitError) as raised:
        _mount_27(tmp_path / "state", cryptex)
    assert raised.value.failure == "ddi-checksum" and cryptex.installs == 0


def test_a_ddi_cryptex_graft_didn_t_mount_is_never_uninstalled(tmp_path, cryptex) -> None:
    """Installed, its image not mounted: Graft didn't mount it (another tool
    did, or unmounted it), so Graft leaves it and says so (spec §9)."""
    cryptex.installed_unmounted = True
    with pytest.raises(diagnose.JitError) as raised:
        _mount_27(tmp_path / "state", cryptex)
    assert raised.value.failure == "ddi-not-ours" and "Example iPad" in raised.value.message
    assert cryptex.uninstalled == [] and cryptex.installs == 0
    assert ddi.mounted_by_graft(tmp_path / "state", UDID) is None
