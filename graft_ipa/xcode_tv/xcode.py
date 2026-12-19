"""Finding the person's Xcode copies and choosing one for their Apple TV.

Nothing here runs anything inside an Xcode except `xcodebuild
-checkFirstLaunchStatus` (through the runner). Versions are read from the
bundle's plists, and the CoreDevice version `devicectl`'s launcher expects is
read from the launcher's text: running it could start `xcodebuild
-runFirstLaunch`, which needs an administrator and changes system packages.
The active developer directory (`xcode-select`) is never consulted: each copy
is used through its own `DEVELOPER_DIR`.
"""

from __future__ import annotations

import plistlib
import re
import subprocess
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .run import Runner

XCODE_BUNDLE_ID = "com.apple.dt.Xcode"
#: What signs a real Xcode: its own designated requirement (`codesign -d
#: -r- Xcode.app`), which a copy from the Mac App Store and one from Apple's
#: developer downloads both meet. `anchor apple` alone fails the App Store's.
XCODE_REQUIREMENT = (
    f'anchor apple generic and identifier "{XCODE_BUNDLE_ID}" and '
    "(certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate 1[field.1.2.840.113635.100.6.2.6] "
    'and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "59GAB85EFG")'
)
#: What signs the xcodebuild inside it: Apple's own anchor.
XCODEBUILD_REQUIREMENT = "anchor apple"
#: The oldest Xcode whose tvOS SDK Graft uses.
MIN_XCODE: tuple[int, ...] = (26,)
COREDEVICE_PLIST = Path(
    "/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/Info.plist")
_SPOTLIGHT = ["/usr/bin/mdfind", f'kMDItemCFBundleIdentifier == "{XCODE_BUNDLE_ID}"']
_EXPECTED_VERSION = re.compile(rb'(?m)^\s*(?:export\s+|readonly\s+)?EXPECTED_VERSION="([^"]+)"')
_MACH_O_MAGIC = {bytes.fromhex(h) for h in (
    "feedfacf", "cffaedfe", "feedface", "cefaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca")}
_LAUNCHER_READ = 1 << 16


@dataclass(frozen=True)
class XcodeCopy:
    app: Path
    version: tuple[int, ...]
    build: str
    tvos_sdk: tuple[int, ...] | None

    @property
    def developer_dir(self) -> Path:
        return self.app / "Contents" / "Developer"

    @property
    def xcodebuild(self) -> Path:
        return self.developer_dir / "usr" / "bin" / "xcodebuild"

    @property
    def devicectl(self) -> Path:
        return self.developer_dir / "usr" / "bin" / "devicectl"


def _version(text: Any) -> tuple[int, ...]:
    """"26.2" -> (26, 2); a part's leading digits count, "27.0 beta" -> (27, 0)."""
    parts: list[int] = []
    for part in str(text).split("."):
        m = re.match(r"\d+", part.strip())
        if not m:
            break
        parts.append(int(m.group()))
    return tuple(parts)


def _padded(version: tuple[int, ...]) -> tuple[int, ...]:
    return version + (0,) * (4 - len(version))


def _plist(path: Path) -> dict[str, Any]:
    try:
        with path.open("rb") as fh:
            data = plistlib.load(fh)
    except (OSError, plistlib.InvalidFileException, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def _read_copy(app: Path) -> XcodeCopy | None:
    contents = app / "Contents"
    if _plist(contents / "Info.plist").get("CFBundleIdentifier") != XCODE_BUNDLE_ID:
        return None
    versions = _plist(contents / "version.plist")
    version = _version(versions.get("CFBundleShortVersionString", ""))
    if not version:
        return None
    sdk_dir = contents / "Developer/Platforms/AppleTVOS.platform/Developer/SDKs/AppleTVOS.sdk"
    sdk = _version(_plist(sdk_dir / "SDKSettings.plist").get("Version", "")) or None
    return XcodeCopy(app, version, str(versions.get("ProductBuildVersion", "")), sdk)


def default_places() -> list[Path]:
    """Where an Xcode may be, at any depth: /Applications and ~/Applications.
    Not a mounted volume: its `devicectl` launcher is a script Graft runs, and
    the signature checks don't cover it."""
    return [Path("/Applications"), Path.home() / "Applications"]


def _in_places(path: Path, places: Sequence[Path]) -> bool:
    for place in places:
        try:
            path.relative_to(place.resolve())
        except (ValueError, OSError):
            continue
        return True
    return False


def _signed_by_apple(copy: XcodeCopy, runner: Runner) -> bool:
    """Apple's own signature on the app (`XCODE_REQUIREMENT`) and on its
    xcodebuild (the one `first_launch_ok` runs). Not the full resource check,
    which takes minutes on an Xcode. Each requirement goes to `-R` after an
    `=`: without it, codesign reads the text as the path of a requirement
    file, and every Xcode fails."""
    checks = (
        ["/usr/bin/codesign", "--verify", "--ignore-resources", "-R", "=" + XCODE_REQUIREMENT, str(copy.app)],
        ["/usr/bin/codesign", "--verify", "-R", "=" + XCODEBUILD_REQUIREMENT, str(copy.xcodebuild)],
    )
    for argv in checks:
        try:
            if runner.run(argv, timeout=120).returncode != 0:
                return False
        except (OSError, ValueError, subprocess.SubprocessError):
            return False
    return True


def find_xcodes(runner: Runner, *, roots: Sequence[Path] | None = None,
                places: Sequence[Path] | None = None) -> list[XcodeCopy]:
    """Every Xcode on this Mac, newest first: Spotlight's, plus an `Xcode*.app`
    scan of `roots` (`default_places()`, read as it runs; Spotlight may be off
    or not have indexed a copy). A copy is counted once, by its resolved path,
    and only when that path is in `places` (`default_places()`: a bundle in
    Downloads, the Trash or a disk image is skipped) and Apple signed it: its
    `xcodebuild` gets run."""
    allowed = default_places() if places is None else list(places)
    roots = default_places() if roots is None else list(roots)
    candidates: list[Path] = []
    try:
        done = runner.run(_SPOTLIGHT, timeout=30)
    except (OSError, ValueError, subprocess.SubprocessError):
        done = None
    if done is not None and done.returncode == 0:
        candidates += [Path(line) for line in done.stdout.splitlines() if line.strip()]
    for root in roots:
        try:
            candidates += sorted(p for p in root.glob("Xcode*.app") if p.is_dir())
        except OSError:
            continue
    seen: set[Path] = set()
    copies: list[XcodeCopy] = []
    for path in candidates:
        try:
            resolved = path.resolve()
        except OSError:
            continue
        if resolved in seen or not _in_places(resolved, allowed) or not resolved.is_dir():
            continue
        seen.add(resolved)
        copy = _read_copy(resolved)
        if copy is not None and _signed_by_apple(copy, runner):
            copies.append(copy)
    return sorted(copies, key=lambda c: (_padded(c.version), c.build), reverse=True)


def choose_xcode(copies: list[XcodeCopy], tv_os: tuple[int, ...] | None) -> XcodeCopy | None:
    """The newest copy of at least `MIN_XCODE` whose tvOS SDK covers the TV's
    tvOS (any, when it isn't known), or None. An SDK covers a tvOS of its
    major version or older: minor and patch versions don't count. That rule
    is inferred from one run, Task 8 Step 6 (2026-12-14): Xcode 27.1, with the
    tvOS 27.0 SDK installed, built the stubs for an Apple TV on tvOS 27.2.1,
    and Graft's own installer installed the signed app on it."""
    usable = [c for c in copies
              if _padded(c.version) >= _padded(MIN_XCODE) and c.tvos_sdk is not None
              and (not tv_os or c.tvos_sdk[:1] >= tv_os[:1])]
    return max(usable, key=lambda c: (_padded(c.version), c.build), default=None)


def xcode_env(copy: XcodeCopy) -> dict[str, str]:
    """What to add to the environment for running `copy`'s tools (the runner
    supplies the rest, minus Graft's secrets): its own developer directory,
    whatever `xcode-select` points at."""
    return {"DEVELOPER_DIR": str(copy.developer_dir)}


def coredevice_matches(copy: XcodeCopy, *, coredevice_plist: Path = COREDEVICE_PLIST) -> bool:
    """Whether the CoreDevice installed on this Mac is the one `copy`'s
    `devicectl` launcher expects. When it isn't, the launcher runs
    `xcodebuild -runFirstLaunch`, which needs an administrator: so it is read
    here and never run. A Mach-O devicectl has nothing to mismatch;
    anything else whose version can't be read, a missing launcher, or a
    missing CoreDevice doesn't match."""
    try:
        with copy.devicectl.open("rb") as fh:
            head = fh.read(_LAUNCHER_READ)
    except OSError:
        return False
    found = _EXPECTED_VERSION.search(head)
    if found is None:
        # A script whose version can't be read would still run when used; only
        # a Mach-O devicectl has no launcher check to mismatch.
        return head[:4] in _MACH_O_MAGIC
    installed = _plist(coredevice_plist).get("CFBundleVersion")
    return installed is not None and str(installed) == found.group(1).decode("ascii")


def first_launch_ok(copy: XcodeCopy, runner: Runner, *, coredevice_plist: Path = COREDEVICE_PLIST) -> bool:
    """Whether `copy` is ready to use: its first-launch setup is done
    (`xcodebuild -checkFirstLaunchStatus` exits 0) and CoreDevice is the
    version its `devicectl` expects."""
    if not coredevice_matches(copy, coredevice_plist=coredevice_plist):
        return False
    done = runner.run([str(copy.xcodebuild), "-checkFirstLaunchStatus"], env=xcode_env(copy), timeout=60)
    return done.returncode == 0
