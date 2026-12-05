"""Mounting the image (T2's route: a lockdown session), in phases Graft
names: the device's own manifest first, then Apple (Graft's bounded post),
then upload and mount, with the bytes sent checked against the pins; the
cryptex on iOS 27; removal; and Graft's record of the mount it made.
pymobiledevice3's mounter and cryptexd are stand-ins; so is the post."""

from __future__ import annotations

import asyncio
import hashlib
import plistlib
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import pytest
from pymobiledevice3.exceptions import AlreadyMountedError, MissingManifestError

from graft_ipa.jit import ddi, diagnose, tss
from tests.jit_fakes import bounded

UDID = "0000XXXX-XXXXXXXXXXXXJIT1"
MANIFEST = plistlib.dumps({"BuildIdentities": [{"ApBoardID": "0x0C", "ApChipID": "0x8130", "Manifest": {
    "LoadableTrustCache": {"Info": {}, "Trusted": True, "Digest": b"d"}}}]})
LOCKDOWN = SimpleNamespace(ecid=42)
SIGNATURE = b"the mount's signature"
SET_UP_AT = "2026-01-02T03:04:05Z"


@pytest.fixture
def pinned(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """Both image sets swapped for small ones, already downloaded; the
    clock that dates Graft's record, fixed."""
    monkeypatch.setenv("XDG_DATA_HOME", str(tmp_path / "data"))
    monkeypatch.setattr(ddi, "_now", lambda: SET_UP_AT)
    for name, kind in (("PERSONALIZED", "personalized"), ("CRYPTEX", "cryptex")):
        contents = {"Image.dmg": b"image", "BuildManifest.plist": MANIFEST, "Image.dmg.trustcache": b"trust"}
        if kind == "cryptex":
            contents |= {"Image.dmg.cryptex_info": b"i", "Image.dmg.root_hash": b"v"}
        files = tuple(ddi.DdiFile(n, len(c), hashlib.sha256(c).hexdigest()) for n, c in contents.items())
        small = ddi.DdiSet(kind, "TEST1", f"folder-{kind}", files)
        monkeypatch.setattr(ddi, name, small)
        where = ddi.folder(small)
        where.mkdir(parents=True)
        for n, c in contents.items():
            (where / n).write_bytes(c)
    return tmp_path / "state"


@pytest.fixture
def apple(monkeypatch: pytest.MonkeyPatch) -> list[bytes]:
    """Apple's TSS, approving every request; the requests it got."""
    asked: list[bytes] = []

    def post(body: bytes, stop) -> bytes:
        asked.append(body)
        return b"STATUS=0&MESSAGE=SUCCESS&REQUEST_STRING=" + plistlib.dumps(
            {"ApImg4Ticket": b"from-apple", "Cryptex1,Ticket": b"cryptex-ticket"})

    monkeypatch.setattr(tss, "_post", post)
    return asked


class Device:
    def __init__(self) -> None:
        self.manifest: bytes | None = b"kept"
        self.already = False
        self.asked: list[str] = []
        #: The mounter's steps that never answer ("open" for opening it).
        self.silent: set[str] = set()


async def _silent_if(device: Device, step: str) -> None:
    if step in device.silent:
        await asyncio.sleep(3600)


def _mounter(device: Device):
    class Mounter:
        def __init__(self, lockdown):
            assert lockdown is LOCKDOWN or lockdown == "rsd"

        async def __aenter__(self):
            await _silent_if(device, "open")
            return self

        async def __aexit__(self, *_a):
            return None

        async def is_image_mounted(self, kind):
            device.asked.append(f"mounted? {kind}")
            return device.already

        async def raise_if_cannot_mount(self):
            await _silent_if(device, "raise_if_cannot_mount")
            if device.already:
                raise AlreadyMountedError()

        async def query_personalization_manifest(self, kind, digest):
            device.asked.append("device manifest")
            assert digest == hashlib.sha384(b"image").digest()
            if device.manifest is None:
                raise MissingManifestError()
            return device.manifest

        async def query_personalization_identifiers(self, image_type=None):
            return {"BoardId": 12, "ChipID": 0x8130}

        async def query_nonce(self, kind=None):
            return b"nonce"

        async def upload_image(self, kind, image, manifest):
            device.asked.append(f"upload {kind} {manifest!r}")
            assert image == b"image"

        async def mount_image(self, kind, manifest, extras=None):
            device.asked.append(f"mount {kind} {sorted(extras)}")
            assert extras["ImageTrustCache"] == b"trust"
            device.already = True

        async def lookup_image(self, kind):
            await _silent_if(device, "lookup_image")
            return SIGNATURE

    return Mounter


@pytest.fixture
def device(monkeypatch: pytest.MonkeyPatch) -> Device:
    from pymobiledevice3.services import mobile_image_mounter

    found = Device()
    monkeypatch.setattr(mobile_image_mounter, "PersonalizedImageMounter", _mounter(found))
    return found


def mount(state: Path, ios: str = "26.1") -> list[tuple]:
    said: list[tuple] = []
    asyncio.run(ddi.mount(lockdown=LOCKDOWN, rsd="rsd", udid=UDID, device="Example iPhone",
                          ios_version=ios, state_dir=state, progress=lambda *a: said.append(a)))
    return said


def test_a_device_that_kept_its_manifest_needs_no_apple(pinned, device, apple) -> None:
    said = mount(pinned)
    assert device.asked == ["device manifest", "upload Personalized b'kept'",
                            "mount Personalized ['ImageTrustCache']"]
    assert [a[0] for a in said] == ["mount"] and apple == []
    assert ddi.mounted_by_graft(pinned, UDID) == {
        "kind": "personalized", "build": "TEST1", "signature": hashlib.sha256(SIGNATURE).hexdigest(),
        "image_version": None, "set_up_at": SET_UP_AT}


def test_otherwise_apple_approves_it_through_graft_s_own_post(pinned, device, apple) -> None:
    device.manifest = None
    said = mount(pinned)
    assert device.asked == ["device manifest", "upload Personalized b'from-apple'",
                            "mount Personalized ['ImageTrustCache']"]
    assert [a[0] for a in said] == ["approve", "mount"]
    request = plistlib.loads(apple[0])
    assert (request["ApECID"], request["ApNonce"], request["ApBoardID"]) == (42, b"nonce", 12)


def test_an_offline_mac_is_told_apple_needs_it_online(pinned, device, monkeypatch) -> None:
    import requests

    def offline(body, stop):
        raise requests.ConnectionError("no route to host")

    device.manifest = None
    monkeypatch.setattr(tss, "_post", offline)
    with pytest.raises(diagnose.JitError) as raised:
        mount(pinned)
    assert raised.value.failure == "ddi-tss-unreachable"
    assert "needs this Mac online" in raised.value.hint
    assert not any(a.startswith("upload") for a in device.asked)
    assert ddi.mounted_by_graft(pinned, UDID) is None


@pytest.mark.parametrize("content, key", [
    (b"STATUS=94&MESSAGE=This device isn't eligible", "ddi-tss-refused"),
    (b"<html>Sign in to the network</html>", "ddi-tss-unexpected"),
])
def test_what_apple_says_is_told_apart(pinned, device, monkeypatch, content, key) -> None:
    device.manifest = None
    monkeypatch.setattr(tss, "_post", lambda body, stop: content)
    with pytest.raises(diagnose.JitError) as raised:
        mount(pinned)
    assert raised.value.failure == key


def test_a_device_the_image_doesn_t_list(pinned, device, apple, monkeypatch) -> None:
    device.manifest = None
    from pymobiledevice3.services import mobile_image_mounter

    mounter = mobile_image_mounter.PersonalizedImageMounter

    async def other_board(self, image_type=None):
        return {"BoardId": 99, "ChipID": 1}

    monkeypatch.setattr(mounter, "query_personalization_identifiers", other_board)
    with pytest.raises(diagnose.JitError) as raised:
        mount(pinned)
    assert raised.value.failure == "ddi-no-identity"


def test_apple_that_never_answers_ends_at_the_limit_and_stop_still_works(pinned, device, monkeypatch) -> None:
    never = threading.Event()
    device.manifest = None
    monkeypatch.setattr(tss, "_post", lambda body, stop: never.wait(60) and b"")
    monkeypatch.setattr(tss, "TSS_SECONDS", 0.2)
    try:
        started = time.monotonic()
        with pytest.raises(diagnose.JitError) as raised:
            mount(pinned)
        assert raised.value.failure == "ddi-tss-unreachable" and time.monotonic() - started < 1.0

        async def stopped():
            monkeypatch.setattr(tss, "TSS_SECONDS", 30.0)
            task = asyncio.ensure_future(ddi.mount(
                lockdown=LOCKDOWN, rsd="rsd", udid=UDID, device="Example iPhone", ios_version="26.1",
                state_dir=pinned, progress=lambda *a: None))
            await asyncio.sleep(0.1)
            began = time.monotonic()
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
            return time.monotonic() - began

        assert asyncio.run(stopped()) < 0.2
    finally:
        never.set()


def test_bytes_that_no_longer_match_the_pin_are_never_sent(pinned, device, apple, monkeypatch) -> None:
    """Checked as they're read for sending, not only when the copy was checked."""
    where = ddi.folder(ddi.PERSONALIZED)
    monkeypatch.setattr(ddi, "local_files", lambda ddi_set, **_k: where)
    (where / "Image.dmg").write_bytes(b"imagf")  # changed after the check
    with pytest.raises(diagnose.JitError) as raised:
        mount(pinned)
    assert raised.value.failure == "ddi-checksum"
    assert not any(a.startswith("upload") for a in device.asked)


def test_one_already_mounted_is_left_as_it_is(pinned, device, apple) -> None:
    device.already = True
    assert mount(pinned) == []
    assert ddi.mounted_by_graft(pinned, UDID) is None


def test_ios_27_installs_the_cryptex_with_graft_s_post(pinned, device, apple, monkeypatch) -> None:
    from pymobiledevice3.services import cryptexd

    seen: dict = {}

    class Cryptexd:
        def __init__(self, rsd):
            seen["rsd"] = rsd

        async def __aenter__(self):
            return self

        async def __aexit__(self, *_a):
            return None

        async def copy_installed(self):
            return [SimpleNamespace(identifier=cryptexd.DDI_CRYPTEX_IDENTIFIER, version="1.2.3.0")] \
                if device.already else []

        async def uninstall(self, identifier, version=None):
            seen["uninstalled"] = identifier

        async def read_personalization_identifiers(self):
            return {"img4_chip_ecid": 42}

        async def cryptex_nonce(self, domain):
            return b"nonce"

        async def install(self, image, trustcache, im4m, info, volumehash, properties):
            seen["installed"] = (image, im4m)
            device.already = True

    assets = SimpleNamespace(image=b"image", trustcache=b"trust", info=b"i", volumehash=b"v",
                             cryptex1_properties={},
                             build_identity=plistlib.loads(MANIFEST)["BuildIdentities"][0], nonce_domain=1)
    monkeypatch.setattr(cryptexd, "CryptexdService", Cryptexd)
    monkeypatch.setattr(cryptexd, "load_cryptex1_assets", lambda where: assets)
    monkeypatch.setattr(cryptexd, "require_ddi_cryptex_support", lambda version, udid: None)
    monkeypatch.setattr(tss, "cryptex_request", lambda assets, identifiers, nonce: {"Cryptex1": True})
    said = mount(pinned, ios="27.0")
    assert seen["installed"] == (b"image", b"cryptex-ticket") and "uninstalled" not in seen
    assert [a[0] for a in said] == ["approve"] and len(apple) == 1
    record = ddi.mounted_by_graft(pinned, UDID)
    assert (record["kind"], record["set_up_at"]) == ("cryptex", SET_UP_AT)
    assert record["cryptex"] == {"identifier": cryptexd.DDI_CRYPTEX_IDENTIFIER, "version": "1.2.3.0"}


def test_removal_takes_it_off_and_forgets_it(pinned, device, apple, monkeypatch) -> None:
    from pymobiledevice3.services import mobile_image_mounter

    mount(pinned)
    removed = []

    async def remove_personalized_ddi(rsd):
        removed.append(rsd)

    monkeypatch.setattr(mobile_image_mounter, "remove_personalized_ddi", remove_personalized_ddi)
    asyncio.run(ddi.remove("rsd", udid=UDID, state_dir=pinned))
    assert removed == ["rsd"] and ddi.mounted_by_graft(pinned, UDID) is None


def test_mounted_and_its_signature_ask_the_image_mounter(device) -> None:
    device.already = True
    assert asyncio.run(ddi.mounted(LOCKDOWN)) is True
    assert asyncio.run(ddi.mounted_image(LOCKDOWN)).signature == hashlib.sha256(SIGNATURE).hexdigest()


# --- limits with a device that never answers (release review) ---

@pytest.mark.parametrize("step", ["open", "raise_if_cannot_mount"])
def test_a_mounter_step_that_never_answers_ends_at_the_mount_limit(pinned, device, apple, monkeypatch,
                                                                   step) -> None:
    monkeypatch.setattr(ddi, "MOUNT_SECONDS", 0.05)
    device.silent.add(step)

    def mount():
        asyncio.run(ddi.mount(lockdown=LOCKDOWN, rsd="rsd", udid=UDID, device="Example iPhone",
                              ios_version="26.1", state_dir=pinned, progress=lambda *a: None))

    with pytest.raises(diagnose.JitError) as raised:
        bounded(mount)
    assert raised.value.failure == "ddi-mount-failed" and "no answer" in raised.value.message


def test_a_signature_that_never_comes_doesn_t_fail_a_mount_that_worked(pinned, device, apple,
                                                                      monkeypatch) -> None:
    """Recorded as unknown: Graft can't prove it's its own, so Remove isn't offered."""
    monkeypatch.setattr(ddi, "MOUNT_SECONDS", 0.05)
    device.silent.add("lookup_image")
    bounded(lambda: asyncio.run(ddi.mount(
        lockdown=LOCKDOWN, rsd="rsd", udid=UDID, device="Example iPhone", ios_version="26.1",
        state_dir=pinned, progress=lambda *a: None)))
    assert ddi.mounted_by_graft(pinned, UDID)["signature"] is None


def test_the_download_s_deadline_holds_while_a_read_hangs(pinned, device, apple, monkeypatch) -> None:
    """Not only between chunks: a read that hangs ends at the deadline too,
    and the thread is told to stop."""
    monkeypatch.setattr(ddi, "DOWNLOAD_SECONDS", 0.05)
    (ddi.folder(ddi.PERSONALIZED) / "Image.dmg").unlink()
    release = threading.Event()
    stopped: list[bool] = []

    def fetch(address, limit, on_bytes):
        release.wait(30)
        try:
            on_bytes(1)
        except ddi.DownloadCancelled:
            stopped.append(True)
            raise
        return b""

    def mount():
        asyncio.run(ddi.mount(lockdown=LOCKDOWN, rsd="rsd", udid=UDID, device="Example iPhone",
                              ios_version="26.1", state_dir=pinned, progress=lambda *a: None, fetch=fetch))

    try:
        with pytest.raises(diagnose.JitError) as raised:
            bounded(mount)
        assert raised.value.failure == "ddi-download-failed"
    finally:
        release.set()
    deadline = time.monotonic() + 2
    while not stopped and time.monotonic() < deadline:
        time.sleep(0.01)
    assert stopped == [True]
