"""Which platform an IPA is for: iPhone and iPad (`ios`) or Apple TV
(`tvos`), spec §2.3.

Two witnesses. The main app's Info.plist (`DTPlatformName` `appletvos`,
`CFBundleSupportedPlatforms` `AppleTVOS`, `UIDeviceFamily` holding 3), and
its main binary's `LC_BUILD_VERSION` (`macho.build_versions`, platform 3 for
tvOS). The binary decides when they disagree: it is what the device runs,
and a plist is easy to hand-edit. Nothing said anywhere is `ios`, as every
app before 2.6 was.

Every read is bounded and in memory: the Info.plist up to 4 MB, read whole
and then parsed; the main binary's first `BINARY_READ_LIMIT` bytes (64 MB),
whose load commands `macho` reads from memory. Nothing is copied to disk or
extracted. The IPA is opened as every other read opens one (`open_bounded`),
and one Graft and cyan could read as different apps is refused
(`archive_links.refuse_ipa_shape`: more than one app in Payload, a name
twice, a backslash, a name not in plain form): cyan builds the first app
unzip makes, which need not be the one read here. The binary's cryptid comes with it: an encrypted tvOS
app is refused at intake (`refuse_unusable`), since Graft decrypts on this
Mac and a tvOS app doesn't run on a Mac.

One app is one platform: an app sold for iPhone and Apple TV is two IPAs,
and so two Graft apps (Decision 3).
"""

from __future__ import annotations

import plistlib
import zipfile
import zlib
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Any

from . import macho, zip_members
from .errors import IPAValidationError

PLATFORMS = ("ios", "tvos")
#: What each platform is called in a sentence.
LABELS = {"ios": "an app for iPhone and iPad", "tvos": "an app for Apple TV"}
#: The most of a main binary that is read (into memory) for its load
#: commands: the limit every other cryptid read has.
BINARY_READ_LIMIT = 64 * 1024 * 1024
_MAX_INFO_PLIST = 4 * 1024 * 1024

_BINARY_PLATFORMS = {macho.PLATFORM_IOS: "ios", macho.PLATFORM_TVOS: "tvos"}

ENCRYPTED_TVOS = (
    "This tvOS app is still encrypted. Graft can decrypt iPhone and iPad apps on this Mac, "
    "but not Apple TV apps. Use a decrypted IPA."
)


@dataclass(frozen=True)
class Detected:
    platform: str
    #: What the Info.plist says, or None when it says neither.
    from_plist: str | None
    #: What the main binary's LC_BUILD_VERSION says, or None when it couldn't
    #: be read or says neither.
    from_binary: str | None
    #: Whether the main binary has a nonzero cryptid; None when that can't
    #: be told here (no binary read, a slice past `BINARY_READ_LIMIT`, a
    #: member that won't decompress): the build's stage 2.5 judges it then.
    encrypted: bool | None
    #: The minimum OS the binary declares ("17.0"), or None.
    minimum_os: str | None = None


def from_info_plist(info: dict[str, Any]) -> str | None:
    """`tvos`, `ios` or None, from an app's Info.plist alone."""
    name = info.get("DTPlatformName")
    if name == "appletvos":
        return "tvos"
    if name == "iphoneos":
        return "ios"
    supported = info.get("CFBundleSupportedPlatforms")
    if isinstance(supported, list):
        if "AppleTVOS" in supported:
            return "tvos"
        if "iPhoneOS" in supported:
            return "ios"
    family = info.get("UIDeviceFamily")
    if isinstance(family, list) and family and all(isinstance(f, int) for f in family):
        if 3 in family:
            return "tvos"
        if 1 in family or 2 in family:
            return "ios"
    return None


def _read_main(ipa: Path) -> tuple[dict[str, Any], zipfile.ZipInfo | None, zipfile.ZipFile]:
    # 2.5's intake rules, the same as every other read of an IPA: the central
    # directory capped at the open (`open_bounded`), and an IPA Graft and
    # cyan could read as different apps refused (`refuse_ipa_shape`: two
    # apps in any case, a name twice, a backslash, a name not in plain form).
    from .archive_links import refuse_ipa_shape
    from .ipa_inspect import open_bounded

    zf = open_bounded(ipa)
    try:
        refuse_ipa_shape(zf)
    except BaseException:
        zf.close()
        raise
    names = zf.namelist()
    info_path = next((n for n in names if n.startswith("Payload/") and n.endswith(".app/Info.plist")
                      and n.count("/") == 2), None)
    if info_path is None:
        return {}, None, zf
    member = zf.getinfo(info_path)
    if not zip_members.readable(member):
        return {}, None, zf
    with zf.open(member) as f:
        data = f.read(_MAX_INFO_PLIST + 1)
    if len(data) > _MAX_INFO_PLIST:
        return {}, None, zf
    try:
        info = plistlib.loads(data)
    except Exception:
        return {}, None, zf
    if not isinstance(info, dict):
        return {}, None, zf
    exe = info.get("CFBundleExecutable")
    if not isinstance(exe, str) or not exe or "/" in exe or exe in (".", ".."):
        return info, None, zf
    binary_path = str(PurePosixPath(info_path).parent / exe)
    try:
        binary = zf.getinfo(binary_path)
    except KeyError:
        return info, None, zf
    if not zip_members.readable(binary):
        return info, None, zf
    return info, binary, zf


def detect(ipa: Path) -> Detected:
    """The platform `ipa` is for, and what each witness said."""
    try:
        info, binary, zf = _read_main(ipa)
    except (OSError, zipfile.BadZipFile, zlib.error, RuntimeError, NotImplementedError,
            EOFError):
        return Detected("ios", None, None, None)
    plist_says = from_info_plist(info)
    binary_says, encrypted, minimum = None, None, None
    try:
        if binary is not None:
            # In memory, capped: the load commands are at the start of each
            # slice, and a slice past the cap is no answer (`MachOError`).
            with zf.open(binary) as src:
                head = src.read(BINARY_READ_LIMIT)
            name = binary.filename.rsplit("/", 1)[-1]
            try:
                versions = macho.build_versions_in(head, name)
                encrypted = any(c != 0 for c in macho.cryptids_in(head, name))
            except macho.MachOError:
                # A slice past the read, or no Mach-O: can't tell (P10).
                versions, encrypted = [], None
            found = {_BINARY_PLATFORMS[p] for p, _ in versions if p in _BINARY_PLATFORMS}
            if len(found) == 1:
                binary_says = found.pop()
                minimum = next((".".join(map(str, v[:2])) for p, v in versions
                                if v is not None and _BINARY_PLATFORMS.get(p) == binary_says), None)
    except (OSError, zipfile.BadZipFile, zlib.error, RuntimeError, NotImplementedError, EOFError):
        # A member that won't decompress (or is encrypted in the zip): no
        # answer from the binary, nothing raised (review P10).
        binary_says, encrypted = None, None
    finally:
        zf.close()
    return Detected(binary_says or plist_says or "ios", plist_says, binary_says, encrypted, minimum)


def refuse_unusable(detected: Detected) -> None:
    """Refuse what Graft can't build: an encrypted tvOS app."""
    if detected.platform == "tvos" and detected.encrypted is True:
        raise IPAValidationError(ENCRYPTED_TVOS)


def mismatch(app_name: str, *, ipa_platform: str, app_platform: str) -> IPAValidationError:
    """The refusal for an IPA of one platform given to an app of the other."""
    return IPAValidationError(
        f"This IPA is {LABELS[ipa_platform]}, and {app_name} is {LABELS[app_platform]}",
        hint="an app sold for iPhone and Apple TV comes as two IPAs, and becomes two Graft apps: "
        "add this IPA as an app of its own",
    )


def refuse_for_build(ipa: Path, app: Any) -> None:
    """Refuse a build of `app` from an IPA of the other platform: the check
    on the file a build is about to use, whatever its name says (review P1).
    One whose platform can't be read passes: the build's own steps judge it."""
    try:
        found = detect(ipa).platform
    except IPAValidationError:
        return
    if found != app.platform:
        raise mismatch(app.cyan.display_name or app.name, ipa_platform=found,
                       app_platform=app.platform)

