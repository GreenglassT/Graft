"""Apple's developer disk image, which debugserver needs (spec §5.3, as
phone test T2 and the release review changed it).

**The files.** A public repository of Apple's images, at a pinned commit
(`REF`), never its moving `main`, each file pinned by size and SHA-256. They
are kept in Graft's data folder (`~/.local/share/graft/ddi/<build>/<kind>/`),
not the cache, which the person can clear, and checked every time they're
used, so a restarted iPhone or iPad is prepared with no download: T2 found
pymobiledevice3 downloads the image on every mount. The device checks
Apple's signature anyway; the pins stop a changed file being used at all.

**Mounting** (`mount`) is three phases Graft can name: ask the device for a
manifest it kept; else ask Apple (TSS, `tss.send`: Graft's own post, bounded,
on a daemon thread), which is assumed to need this Mac online and said so
when it isn't (`ddi-tss-unreachable`); then upload and mount, with the bytes
checked against the pins as they're read for sending. The personalized
image goes over a lockdown session, as T2's mount did. From iOS 27 the image
goes on as a cryptex instead, over the tunnel, and stays until it's removed
(`persists`); that path is untested until a device on iOS 27 has passed
(spec T9).
"""

from __future__ import annotations

import asyncio
import contextlib
import hashlib
import plistlib
import threading
import time
from collections.abc import AsyncIterator, Awaitable, Callable
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from .. import USER_AGENT, data_dirs
from . import diagnose, records, threads, tss

#: The image repository's commit for build 27B52, the build pymobiledevice3
#: 11.59 to 11.61 expects (`LATEST_DDI_BUILD_ID`). A new iOS needs a new pin.
REF = "dcec53989fa57695c2b3d3e11c2585f4735b2fef"
REPOSITORY = "https://raw.githubusercontent.com/doronz88/DeveloperDiskImage"
CONNECT_SECONDS, READ_SECONDS = 10.0, 60.0
#: Each of the device's own steps: opening the image mounter or cryptexd,
#: and each call on it (release review).
MOUNT_SECONDS = 60.0
PROGRESS_SECONDS = 0.25
#: The whole download, every file together: a deadline the caller holds,
#: however long one read hangs (each read still has READ_SECONDS).
DOWNLOAD_SECONDS = 180.0
#: From this iOS on the image is installed as a cryptex (pymobiledevice3's
#: CRYPTEX_IMAGE_MIN_VERSION), and a restart doesn't take it off.
CRYPTEX_FROM = (27, 0)


@dataclass(frozen=True)
class DdiFile:
    name: str
    size: int
    sha256: str


@dataclass(frozen=True)
class DdiSet:
    #: "personalized" (mounted) or "cryptex" (installed).
    kind: str
    build: str
    #: The repository folder under `PersonalizedImages/`.
    folder: str
    files: tuple[DdiFile, ...]

    @property
    def total(self) -> int:
        return sum(f.size for f in self.files)


PERSONALIZED = DdiSet("personalized", "27B52", "Xcode_iOS_DDI_Personalized", (
    DdiFile("Image.dmg", 17084416, "0de55b0ccde9d5790c9c9f4e1a413225443fce7ea75acb503aca11e7d8156646"),
    DdiFile("BuildManifest.plist", 800656, "3c4eee2be4a0a853044dc32dbbd62699302b1dfd317aaf4f1cf36368b7639bb0"),
    DdiFile("Image.dmg.trustcache", 1851, "f0fb56da2829f69b8aae113584349635738e68d77c82a726ed72040890f16bf4"),
))

CRYPTEX = DdiSet("cryptex", "27B52", "Xcode_iOS_DDI_Cryptex", (
    DdiFile("Image.dmg", 17239040, "500d4139f7963650e6c796d950267ed38909e7d183ad26bba073257529bfe173"),
    DdiFile("BuildManifest.plist", 804097, "537391eb2f37e604fc693f422c1568af97220067853e663391ba3e8258569d6e"),
    DdiFile("Image.dmg.trustcache", 1851, "2719aa3f1c99245432512116fb8a56d55ec224c706e545772d4c17c1233ac475"),
    DdiFile("Image.dmg.cryptex_info", 428, "0180ee20ce5daa7978fe38f24c742361726789ea6af82c3c1d2afc480734a531"),
    DdiFile("Image.dmg.root_hash", 229, "5f3281961396be5fe008e11641ffc25c7db24c11d3789ff0c4ff0fa6d47b94ca"),
))

#: `local_files`'s progress: (phase, bytes so far, total), phase "download".
Progress = Callable[..., None]
#: (URL, the most bytes it may be, a callback with the count so far) -> bytes.
Fetch = Callable[[str, int, Callable[[int], None]], bytes]


class DownloadCancelled(Exception):
    """A Stop came during the download (`local_files`' `cancel`)."""


def _version(text: str | None) -> tuple[int, int]:
    parts = (text or "").split(".")
    try:
        return int(parts[0]), int(parts[1]) if len(parts) > 1 else 0
    except ValueError:
        return 0, 0


def set_for(ios_version: str | None) -> DdiSet:
    return CRYPTEX if _version(ios_version) >= CRYPTEX_FROM else PERSONALIZED


def persists(ios_version: str | None) -> str:
    """How long the image stays once Graft puts it on the device."""
    return "until-removed" if set_for(ios_version) is CRYPTEX else "until-restart"


def url(ddi_set: DdiSet, f: DdiFile) -> str:
    return f"{REPOSITORY}/{REF}/PersonalizedImages/{ddi_set.folder}/{f.name}"


def folder(ddi_set: DdiSet) -> Path:
    return data_dirs.data_dir() / "ddi" / ddi_set.build / ddi_set.kind


def _good(path: Path, f: DdiFile) -> bool:
    try:
        if path.stat().st_size != f.size:
            return False
        digest = hashlib.sha256()
        with path.open("rb") as fh:
            for chunk in iter(lambda: fh.read(1 << 20), b""):
                digest.update(chunk)
        return digest.hexdigest() == f.sha256
    except OSError:
        return False


def _fetch(address: str, limit: int, on_bytes: Callable[[int], None]) -> bytes:
    """The file at `address`, refused past `limit` bytes."""
    import requests

    got = bytearray()
    with requests.get(address, stream=True, timeout=(CONNECT_SECONDS, READ_SECONDS),
                      headers={"User-Agent": USER_AGENT}) as response:
        response.raise_for_status()
        for chunk in response.iter_content(1 << 16):
            got += chunk
            if len(got) > limit:
                raise ValueError(f"more than the {limit} bytes pinned")
            on_bytes(len(got))
    return bytes(got)


def local_files(
    ddi_set: DdiSet, *, fetch: Fetch | None = None, progress: Progress | None = None,
    cancel: threading.Event | None = None, deadline: float | None = None, clock=time.monotonic,
) -> Path:
    """The folder holding `ddi_set`'s files, each checked against its pin,
    downloading only the ones missing or bad. Runs on a thread of its own
    (`mount`): `cancel` (a Stop) and `deadline` (`clock`'s time, the whole
    download's limit) are checked at every chunk."""
    fetch = fetch or _fetch
    say = progress or (lambda *_a: None)
    where = folder(ddi_set)
    missing = [f for f in ddi_set.files if not _good(where / f.name, f)]
    if not missing:
        return where
    where.mkdir(parents=True, exist_ok=True)
    total, before, last = sum(f.size for f in missing), 0, [0.0]
    say("download", 0, total)
    for f in missing:
        def on_bytes(n: int, base: int = before) -> None:
            if cancel is not None and cancel.is_set():
                raise DownloadCancelled
            now = clock()
            if deadline is not None and now > deadline:
                raise TimeoutError(f"the download took longer than {DOWNLOAD_SECONDS:.0f} s")
            if now - last[0] >= PROGRESS_SECONDS:
                last[0] = now
                say("download", base + n, total)

        try:
            data = fetch(url(ddi_set, f), f.size, on_bytes)
        except DownloadCancelled:
            raise
        except Exception as e:
            raise diagnose.error("ddi-download-failed", reason=f"{type(e).__name__}: {e}") from e
        if len(data) != f.size:
            raise diagnose.error("ddi-download-failed", reason=f"got {len(data)} of {f.size} bytes")
        if hashlib.sha256(data).hexdigest() != f.sha256:
            raise diagnose.error("ddi-checksum")
        data_dirs.private_write(data, where / f.name)
        before += f.size
    say("download", total, total)
    return where


_RECORD = "jit-ddi.json"


def mounted_by_graft(state_dir: Path, udid: str) -> dict[str, Any] | None:
    """What Graft's record says it put on `udid`, or None: kind and build;
    the mount's signature hash and the image's version as the device
    reported them right after (`MountedImage`); on iOS 27 the cryptex
    cryptexd reported (`identifier`, `version`); and when (`set_up_at`, UTC)."""
    found = records.read(state_dir / _RECORD).get(udid, {}).get("ddi")
    return found if isinstance(found, dict) else None


def is_graft_s(record: dict[str, Any] | None, *, signature: str | None, version: str | None,
               ios_version: str | None) -> bool:
    """Whether the image on the device is the one Graft's `record` says it
    set up there (`ddi_ours`, which offers Remove).

    Before iOS 27, by the mount's signature: one made since by another tool
    differs. On iOS 27 the device reports none: an iPad on 27.0, right
    after Graft's own mount, gave LookupImage's NotMountedError and a
    CopyDevices entry with the image's version and a fixed backing path, and
    cryptexd only the cryptex's name and version. Nothing there tells one
    mount from another, so Graft goes by its own record of setting the image
    up on this device and the version the image mounter reports for it, then
    and now. That's a lockdown read, which `--jit-check` makes on every app
    selection and over Wi-Fi, where cryptexd needs the tunnel. Another tool
    that sets up the same version again since reads as Graft's: the device
    page says when Graft set it up, and that such a tool sets it up again
    when it needs it. A record with no version (or a device that reports
    none) is never Graft's."""
    if record is None:
        return False
    if set_for(ios_version) is CRYPTEX:
        return version is not None and record.get("image_version") == version
    return signature is not None and record.get("signature") == signature


def forget_mount(state_dir: Path, udid: str) -> None:
    records.update(state_dir / _RECORD, udid, "ddi", None)


def _step(call: Awaitable[Any]) -> Awaitable[Any]:
    """One of the device's steps, within `MOUNT_SECONDS`."""
    return asyncio.wait_for(call, MOUNT_SECONDS)


@contextlib.asynccontextmanager
async def _opened(service: Any) -> AsyncIterator[Any]:
    """`service` (the image mounter, cryptexd), opened within `MOUNT_SECONDS`
    and closed after, within it too."""
    entered = await _step(service.__aenter__())
    try:
        yield entered
    finally:
        with contextlib.suppress(Exception):
            await _step(service.__aexit__(None, None, None))


async def mounted(provider: Any) -> bool:
    from pymobiledevice3.services.mobile_image_mounter import PersonalizedImageMounter

    async with _opened(PersonalizedImageMounter(lockdown=provider)) as mounter:
        return await _step(mounter.is_image_mounted("Personalized"))


def _first_signature(value: Any) -> bytes | None:
    """A signature as the image mounter gives one (bytes, or a list whose
    first is), or None for none or an empty one."""
    if isinstance(value, list):
        value = value[0] if value else None
    return value if isinstance(value, bytes) and value else None


def _version_of(entry: dict[str, Any]) -> str | None:
    """A CopyDevices entry's image version, as "651.32 (27B52)":
    `PersonalizedImageVersion` and its info's `ProductBuildVersion`, or
    None unless it gives both."""
    info = entry.get("PersonalizedImageVersionInfo")
    version = entry.get("PersonalizedImageVersion")
    build = info.get("ProductBuildVersion") if isinstance(info, dict) else None
    return f"{version} ({build})" if isinstance(version, str) and isinstance(build, str) else None


@dataclass(frozen=True)
class MountedImage:
    """The mounted Personalized image, as the image mounter reports it over
    lockdown (`mounted_image`); None for what it doesn't report."""

    #: SHA-256 of the mount's signature: what tells Graft's own mount from
    #: one made since, before iOS 27 (`is_graft_s`).
    signature: str | None = None
    #: The image's version (`_version_of`): what Graft compares on iOS 27.
    version: str | None = None


async def mounted_image(provider: Any, *, seconds: float | None = None) -> MountedImage:
    """The mounted image's signature and version, as the device reports
    them (release review).

    LookupImage's signature, else CopyDevices' entry for the Personalized
    image, which also has its version. On iOS 27, LookupImage answers a
    mounted image with an empty signature (pymobiledevice3 11.59 to 11.61
    note it in `is_image_mounted`, and raise NotMountedError for it), and
    CopyDevices' entry has the version and no signature (an iPad on 27.0).
    Both are lockdown reads, which `--jit-check` can make without a tunnel.
    Nothing, too, past `seconds` (default `MOUNT_SECONDS`): unknown is never
    Graft's."""
    from pymobiledevice3.exceptions import NotMountedError
    from pymobiledevice3.services.mobile_image_mounter import PersonalizedImageMounter

    try:
        async with asyncio.timeout(MOUNT_SECONDS if seconds is None else seconds), \
                PersonalizedImageMounter(lockdown=provider) as mounter:
            try:
                found = _first_signature(await mounter.lookup_image("Personalized"))
            except NotMountedError:  # an empty signature, too
                found = None
            version = None
            if found is None:
                entries = [entry for entry in await mounter.copy_devices()
                           if isinstance(entry, dict) and entry.get("DiskImageType") == "Personalized"]
                found = next((s for entry in entries
                              if (s := _first_signature(entry.get("ImageSignature"))) is not None), None)
                version = next((v for entry in entries if (v := _version_of(entry)) is not None), None)
            return MountedImage(hashlib.sha256(found).hexdigest() if found is not None else None, version)
    except Exception:  # TimeoutError included
        return MountedImage()


def _pinned(ddi_set: DdiSet, name: str, data: object) -> bytes:
    """`data`, when it's exactly the pinned file `name`; else `ddi-checksum`."""
    pin = next(f for f in ddi_set.files if f.name == name)
    if not isinstance(data, bytes) or len(data) != pin.size or hashlib.sha256(data).hexdigest() != pin.sha256:
        raise diagnose.error("ddi-checksum")
    return data


def _read_pinned(where: Path, ddi_set: DdiSet, name: str) -> bytes:
    """The bytes to send, checked against the pin as they are read."""
    return _pinned(ddi_set, name, (where / name).read_bytes())


#: What `cryptexd.load_cryptex1_assets` reads, by its attribute, and the file
#: each must be.
_CRYPTEX_PAYLOADS = (("image", "Image.dmg"), ("trustcache", "Image.dmg.trustcache"),
                     ("info", "Image.dmg.cryptex_info"), ("volumehash", "Image.dmg.root_hash"))


def _check_cryptex_assets(assets: Any, where: Path, ddi_set: DdiSet) -> None:
    """Everything `load_cryptex1_assets` read, as it will be sent: each
    payload a pinned file's bytes, and its build identity one of the pinned
    manifest's (from which it derives the cryptex's properties). Checked
    after the read, so a file changed between Graft's check and pymobiledevice3's
    read is never used (release review)."""
    for attribute, name in _CRYPTEX_PAYLOADS:
        _pinned(ddi_set, name, getattr(assets, attribute, None))
    manifest = plistlib.loads(_read_pinned(where, ddi_set, "BuildManifest.plist"))
    identities = manifest.get("BuildIdentities") if isinstance(manifest, dict) else None
    if not isinstance(identities, list) or assets.build_identity not in identities:
        raise diagnose.error("ddi-checksum")


async def mount(
    *, lockdown: Any, rsd: Any, udid: str, device: str, ios_version: str | None, state_dir: Path,
    progress: Progress, fetch: Fetch | None = None,
) -> None:
    """Put the image on the device, from Graft's copy; quietly nothing when
    one is already there. The personalized image goes over `lockdown` (as
    T2 did); the iOS 27 cryptex over `rsd`."""
    from pymobiledevice3.exceptions import AlreadyMountedError

    ddi_set = set_for(ios_version)
    loop = asyncio.get_running_loop()
    cancel = threading.Event()
    deadline = time.monotonic() + DOWNLOAD_SECONDS
    try:
        # The deadline holds here too, while a read hangs between chunks.
        where = await asyncio.wait_for(threads.in_daemon_thread(
            lambda: local_files(ddi_set, fetch=fetch, progress=threads.soon(loop, progress),
                                cancel=cancel, deadline=deadline),
            name="graft-ddi-download"), DOWNLOAD_SECONDS)
    except TimeoutError:
        cancel.set()  # the download stops at its next chunk
        raise diagnose.error("ddi-download-failed",
                             reason=f"the download took longer than {DOWNLOAD_SECONDS:.0f} s") from None
    except asyncio.CancelledError:
        cancel.set()
        raise
    facts = {"device": device}
    installed = None
    try:
        if ddi_set is CRYPTEX:
            progress("approve")
            installed = await _install_cryptex(rsd, where, ddi_set, facts, ios_version=str(ios_version), udid=udid)
        else:
            image = _read_pinned(where, ddi_set, "Image.dmg")
            manifest = await _personalization(lockdown, where, ddi_set, image, progress, facts)
            progress("mount")
            await _upload_and_mount(lockdown, where, ddi_set, image, manifest, facts)
    except AlreadyMountedError:
        return
    except TimeoutError:
        raise diagnose.error("ddi-mount-failed", reason=f"no answer in {MOUNT_SECONDS:.0f} s",
                             **facts) from None
    image = await mounted_image(lockdown)
    record = {"kind": ddi_set.kind, "build": ddi_set.build, "signature": image.signature,
              "image_version": image.version, "set_up_at": _now()}
    if installed is not None:
        record["cryptex"] = installed
    records.update(state_dir / _RECORD, udid, "ddi", record)


def _now() -> str:
    """When Graft set the image up, for its record: UTC, ending in Z."""
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _approval_error(e: BaseException, facts: dict[str, Any]) -> diagnose.JitError:
    from pymobiledevice3.exceptions import NoSuchBuildIdentityError

    if isinstance(e, NoSuchBuildIdentityError):
        return diagnose.error("ddi-no-identity", **facts)
    if isinstance(e, tss.Refused):
        return diagnose.error("ddi-tss-refused", **facts)
    if isinstance(e, tss.Unexpected):
        return diagnose.error("ddi-tss-unexpected", **facts)
    return diagnose.error("ddi-tss-unreachable", **facts)


async def _personalization(lockdown: Any, where: Path, ddi_set: DdiSet, image: bytes,
                           progress: Progress, facts: dict[str, Any]) -> bytes:
    """The manifest the device kept from an earlier mount, else Apple's."""
    from pymobiledevice3.exceptions import MissingManifestError, NoSuchBuildIdentityError
    from pymobiledevice3.services.mobile_image_mounter import PersonalizedImageMounter

    async with _opened(PersonalizedImageMounter(lockdown=lockdown)) as mounter:
        await _step(mounter.raise_if_cannot_mount())
        try:
            return await _step(mounter.query_personalization_manifest(
                "DeveloperDiskImage", hashlib.sha384(image).digest()))
        except MissingManifestError:
            pass
    progress("approve")
    build_manifest = plistlib.loads(_read_pinned(where, ddi_set, "BuildManifest.plist"))
    # A fresh connection: the device closes the mounter's after a missing manifest.
    async with _opened(PersonalizedImageMounter(lockdown=lockdown)) as mounter:
        identifiers = await _step(mounter.query_personalization_identifiers())
        nonce = await _step(mounter.query_nonce("DeveloperDiskImage"))
    try:
        answer = await tss.send(tss.personalized_request(build_manifest, identifiers, lockdown.ecid, nonce))
    except (NoSuchBuildIdentityError, tss.Refused, tss.Unexpected, tss.Unreachable) as e:
        raise _approval_error(e, facts) from e
    ticket = answer.get("ApImg4Ticket")
    if not isinstance(ticket, bytes):
        raise diagnose.error("ddi-tss-unexpected", **facts)
    return ticket


async def _upload_and_mount(lockdown: Any, where: Path, ddi_set: DdiSet, image: bytes,
                            manifest: bytes, facts: dict[str, Any]) -> None:
    from pymobiledevice3.exceptions import AlreadyMountedError
    from pymobiledevice3.services.mobile_image_mounter import PersonalizedImageMounter

    trust_cache = _read_pinned(where, ddi_set, "Image.dmg.trustcache")
    try:
        async with _opened(PersonalizedImageMounter(lockdown=lockdown)) as mounter:
            await _step(mounter.upload_image("Personalized", image, manifest))
            await _step(mounter.mount_image("Personalized", manifest,
                                            extras={"ImageTrustCache": trust_cache}))
    except (AlreadyMountedError, diagnose.JitError, TimeoutError):
        raise
    except Exception as e:
        said = f"{type(e).__name__}: {e}".rstrip(": ")
        raise diagnose.error(diagnose.match(diagnose.DDI, said) or "ddi-mount-failed",
                             reason=said, **facts) from e


async def _install_cryptex(rsd: Any, where: Path, ddi_set: DdiSet, facts: dict[str, Any], *,
                           ios_version: str, udid: str) -> dict[str, str] | None:
    """`CryptexdService.auto_install_ddi`'s steps, with Graft's bounded post,
    and two of Graft's own: every asset checked against the pins, and a DDI
    cryptex already installed (its image not mounted, so not one Graft
    mounted) left alone where pymobiledevice3 would uninstall it (spec §9).
    The cryptex cryptexd then reports (`identifier`, `version`), for Graft's
    record; None when it reports none, which doesn't fail an install that
    worked. Untested until a device on iOS 27 passes (T9)."""
    from pymobiledevice3.exceptions import AlreadyMountedError, NoSuchBuildIdentityError
    from pymobiledevice3.services import cryptexd

    cryptexd.require_ddi_cryptex_support(ios_version, udid)
    if await mounted(rsd):
        raise AlreadyMountedError()
    assets = cryptexd.load_cryptex1_assets(where)
    _check_cryptex_assets(assets, where, ddi_set)
    try:
        async with _opened(cryptexd.CryptexdService(rsd)) as service:
            if any(c.identifier == cryptexd.DDI_CRYPTEX_IDENTIFIER
                   for c in await _step(service.copy_installed())):
                raise diagnose.error("ddi-not-ours", **facts)
            identifiers = await _step(service.read_personalization_identifiers())
            nonce = await _step(service.cryptex_nonce(assets.nonce_domain))
            try:
                answer = await tss.send(tss.cryptex_request(assets, identifiers, nonce))
            except (NoSuchBuildIdentityError, tss.Refused, tss.Unexpected, tss.Unreachable) as e:
                raise _approval_error(e, facts) from e
            ticket = answer.get("Cryptex1,Ticket") or answer.get("ApImg4Ticket")
            if not isinstance(ticket, bytes):
                raise diagnose.error("ddi-tss-unexpected", **facts)
            await _step(service.install(assets.image, assets.trustcache, ticket, assets.info,
                                        assets.volumehash, assets.cryptex1_properties))
            with contextlib.suppress(Exception):  # TimeoutError included
                return next(({"identifier": c.identifier, "version": c.version}
                             for c in await _step(service.copy_installed())
                             if c.identifier == cryptexd.DDI_CRYPTEX_IDENTIFIER), None)
            return None
    except (AlreadyMountedError, diagnose.JitError, TimeoutError):
        raise
    except Exception as e:
        said = f"{type(e).__name__}: {e}".rstrip(": ")
        raise diagnose.error("ddi-mount-failed", reason=said, **facts) from e


async def remove(rsd: Any, *, udid: str, state_dir: Path) -> None:
    """Take the image off (`--jit-remove-ddi`: only Graft's own, only where
    a restart doesn't, `command.remove_ddi`), and forget it."""
    from pymobiledevice3.services.mobile_image_mounter import remove_personalized_ddi

    await remove_personalized_ddi(rsd)
    forget_mount(state_dir, udid)
