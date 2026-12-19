"""A profile per bundle ID, made by the person's own Xcode with the stub.

A free Apple ID can't make provisioning profiles through Apple's API, but
Xcode makes one when it builds an app for the team. So Graft builds a tiny
tvOS project (graft_ipa/stubs/xcode-tv-stub) once per bundle ID, with the
person's free team and that bundle ID, and reads the 7-day profile Xcode put
in the built app. The stub is never installed or run.

This is the one module that passes Xcode the flag that registers a device to
a team, and only when `register` is true
(tests/test_appletv_never_registers.py). It never builds for a team Xcode
doesn't list as free: a paid account's devices are its own to manage, and
Graft never registers one there.
"""

from __future__ import annotations

import hashlib
import plistlib
import re
import shutil
import sqlite3
import subprocess
import tempfile
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import TYPE_CHECKING, Any

from .. import mobileprovision
from ..errors import GraftError, PreflightError
from . import registry
from .checklist import FIX_ADD_ID
from .run import Runner
from .teams import free_team_ids, xcode_teams
from .xcode import XcodeCopy, xcode_env

if TYPE_CHECKING:
    from ..build_log import BuildLog

#: The stub project as it ships in the package.
TEMPLATE = Path(__file__).resolve().parent.parent / "stubs" / "xcode-tv-stub"
#: Where the built app's profile is, under the derived data folder.
BUILT_PROFILE = Path("Build/Products/Debug-appletvos/Stub.app/embedded.mobileprovision")
#: How long one stub build may take, Xcode's talk with Apple included.
BUILD_TIMEOUT = 600

#: Whether a build that registers nothing (`register=False`: the TV is
#: already the team's) builds for any Apple TV (`generic/platform=tvOS`)
#: rather than for this one (`id=<UDID>`), so Xcode needn't see the TV.
#: On: Xcode still puts the team's devices in the profile then. In D2, a
#: profile Xcode made during a generic stub build listed the registered TV;
#: in D6 (2026-12-15), all three generic stub builds got back a profile
#: listing it, the new one Xcode made after the old one expired included.
#: The build that registers the TV still names it.
GENERIC_AFTER_REGISTRATION = True

_REGISTER_DEVICE = "-allowProvisioningDeviceRegistration"

#: What a bundle ID may be before a file name and a build setting are made
#: from it: letters, digits, hyphens and dots, starting with a letter or
#: digit, and no `..`.
_BUNDLE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9.-]{0,254}")
#: A UDID, which goes into `-destination id=<UDID>`: no comma can add a key.
_UDID = re.compile(r"[A-Za-z0-9-]{1,64}")

KINDS = frozenset({"app-id-limit", "cert-limit", "tv-not-visible", "no-account", "build-failed"})

#: What each kind of failure tells the person. The App ID limit's `{date}`
#: is `plain_date` of when one frees up.
MESSAGES = {
    "app-id-limit": ("Your free Apple ID can make 10 App IDs a week, and this week's are used. "
                     "One frees up on {date}."),
    "cert-limit": ("Xcode can't make another signing certificate for this Apple ID. Free Apple IDs get only a "
                   "few. Graft never revokes certificates; you can remove an unused one in Xcode's Apple "
                   "Accounts settings."),
    "tv-not-visible": "Xcode can't see the Apple TV. Wake it, and keep it on the same network as this Mac.",
    "no-account": FIX_ADD_ID,
}

#: What xcodebuild says, by what it means: one row per phrasing, matched
#: case-insensitively against its output, and the first row that matches
#: wins. A phrasing found later is one more row (and one more fixture in
#: tests/test_xcode_tv_stub.py). Anything else is `build-failed`.
XCODE_ERRORS: tuple[tuple[str, str], ...] = (
    ("no-account", r"No Account for Team"),
    ("no-account", r"There are no accounts registered with Xcode"),
    ("cert-limit", r"already have a current .*certificate or a pending certificate request"),
    ("cert-limit", r"maximum number of .*certificates"),
    ("app-id-limit", r"maximum App ID limit has been reached"),
    ("app-id-limit", r"create up to \d+ App IDs every \d+ days"),
    ("tv-not-visible", r"Unable to find a (?:destination|device) matching the provided destination specifier"),
    ("tv-not-visible", r"Timed out waiting for all destinations matching the provided destination specifier"),
)

_ERROR_LINE = re.compile(r"\berror:", re.IGNORECASE)
_MONTHS = ("January", "February", "March", "April", "May", "June", "July", "August", "September",
           "October", "November", "December")


@dataclass(frozen=True)
class ProfileInfo:
    bundle_id: str
    #: The profile's copy in `workdir/profiles`, which signing embeds in the app.
    path: Path
    team_id: str
    devices: tuple[str, ...]
    expires: datetime
    #: SHA-1 of each certificate the profile lists (`DeveloperCertificates`),
    #: upper-case hex, in the profile's order. A team profile lists each of
    #: the team's development certificates (one per Mac, say); signing uses
    #: the one whose key this Mac has.
    cert_sha1s: tuple[str, ...]
    entitlements: dict


class StubError(GraftError):
    """The stub didn't give a profile. `kind` is one of `KINDS`; `detail` is
    xcodebuild's first error line (or what else went wrong), for the log."""

    def __init__(self, kind: str, message: str, *, detail: str | None = None) -> None:
        if kind not in KINDS:
            raise ValueError(f"not a stub failure: {kind!r}")
        super().__init__(message)
        self.kind = kind
        self.detail = detail


def plain_date(when: datetime) -> str:
    """`when`'s date on this Mac, as "December 16"."""
    local = when.astimezone()
    return f"{_MONTHS[local.month - 1]} {local.day}"


def app_id_limit_message(frees_up: datetime) -> str:
    return MESSAGES["app-id-limit"].format(date=plain_date(frees_up))


def _frees_up(log: BuildLog | None, team_id: str) -> datetime:
    """When an App ID frees up: when the oldest Graft saw this week does
    (`registry.weekly_room`), else a week from now, by which any made before
    now has. A log that can't be read is no log: Xcode's own failure is
    what's said."""
    now = datetime.now(UTC)
    try:
        oldest = registry.weekly_room(log, team_id, now)[1] if log is not None else None
    except sqlite3.Error:
        oldest = None
    return oldest or now + registry.WEEK


def _first_error_line(done: subprocess.CompletedProcess[str]) -> str:
    streams = (done.stderr or "", done.stdout or "")
    for stream in streams:
        for line in stream.splitlines():
            if _ERROR_LINE.search(line):
                return line.strip()
    for stream in streams:
        for line in stream.splitlines():
            if line.strip():
                return line.strip()
    return f"xcodebuild exited with status {done.returncode}"


def _xcode_error(done: subprocess.CompletedProcess[str], *, team_id: str, bundle_id: str,
                 log: BuildLog | None) -> StubError:
    said = f"{done.stderr or ''}\n{done.stdout or ''}"
    kind = next((k for k, pattern in XCODE_ERRORS if re.search(pattern, said, re.IGNORECASE)), "build-failed")
    first = _first_error_line(done)
    if kind == "app-id-limit":
        message = app_id_limit_message(_frees_up(log, team_id))
    elif kind == "build-failed":
        message = f"Xcode couldn't make a profile for {bundle_id}: {first}"
    else:
        message = MESSAGES[kind]
    return StubError(kind, message, detail=first)


def _argv(copy: XcodeCopy, folder: Path, *, team_id: str, bundle_id: str, tv_udid: str,
          register: bool) -> list[str]:
    generic = GENERIC_AFTER_REGISTRATION and not register
    return [
        str(copy.xcodebuild), "build", "-project", str(folder / "Stub.xcodeproj"), "-scheme", "Stub",
        "-configuration", "Debug",
        "-destination", "generic/platform=tvOS" if generic else f"id={tv_udid}",
        "-derivedDataPath", str(folder / "dd"), "-allowProvisioningUpdates",
        *([_REGISTER_DEVICE] if register else []),
        f"DEVELOPMENT_TEAM={team_id}", f"PRODUCT_BUNDLE_IDENTIFIER={bundle_id}",
        f"CODE_SIGN_ENTITLEMENTS={folder / 'Stub.entitlements'}",
    ]


def _entitlements() -> dict[str, Any]:
    """What the stub asks Xcode for: nothing. A free team never gets app
    groups (probe, 2026-12-14: asking fails the build), so the file is empty,
    and still passed, so xcodebuild's arguments keep one shape."""
    return {}


def _read_profile(data: bytes, *, team_id: str, bundle_id: str, path: Path) -> ProfileInfo:
    """The built app's profile, to be kept at `path`: refused unless it's the
    team's tvOS profile for `bundle_id`, with an expiry and a certificate."""
    def refuse(why: str) -> StubError:
        return StubError("build-failed", why, detail=why)

    try:
        plist = mobileprovision.decode_bytes(data, source="the profile Xcode made")
    except PreflightError as e:
        raise refuse(f"Graft couldn't read the profile Xcode made for {bundle_id}: {e.message}") from e
    teams = plist.get("TeamIdentifier")
    team = teams[0] if isinstance(teams, list) and teams and isinstance(teams[0], str) else None
    if team != team_id:
        raise refuse(f"Xcode made a profile for team {team or 'none'}, not {team_id}.")
    if mobileprovision.platform_matches(plist, "tvos") is not True:
        declared = plist.get("Platform")
        names = ", ".join(d for d in declared if isinstance(d, str)) if isinstance(declared, list) else ""
        raise refuse(f"Xcode made a profile for {names or 'no platform'}, not tvOS.")
    entitlements = plist.get("Entitlements")
    entitlements = entitlements if isinstance(entitlements, dict) else {}
    app_id = entitlements.get("application-identifier")
    wanted = f"{mobileprovision.app_id_prefix(plist, team_id)}.{bundle_id}"
    if not isinstance(app_id, str) or app_id.casefold() != wanted.casefold():
        raise refuse(f"Xcode made a profile for {app_id or 'no App ID'}, not {wanted}.")
    expires = mobileprovision.expiration(plist)
    if expires is None:
        raise refuse("Xcode made a profile with no expiry date.")
    certs = plist.get("DeveloperCertificates")
    if not isinstance(certs, list) or not certs:
        raise refuse("Xcode made a profile with no signing certificate.")
    if not all(isinstance(c, bytes) for c in certs):
        raise refuse("Xcode made a profile with a signing certificate Graft can't read.")
    devices = plist.get("ProvisionedDevices")
    return ProfileInfo(
        bundle_id=bundle_id, path=path, team_id=team_id,
        devices=tuple(d for d in devices if isinstance(d, str)) if isinstance(devices, list) else (),
        expires=expires, cert_sha1s=tuple(hashlib.sha1(c).hexdigest().upper() for c in certs),
        entitlements=dict(entitlements))


def stub_profile(copy: XcodeCopy, *, team_id: str, bundle_id: str, tv_udid: str, register: bool,
                 runner: Runner, workdir: Path,
                 log: BuildLog | None = None) -> ProfileInfo:
    """Build the stub for `bundle_id` with the free team `team_id`, and
    return the profile Xcode made, copied to `workdir/profiles/<bundle_id>.mobileprovision`.

    `register`: let Xcode register the TV to the team (only for a TV the
    team doesn't have yet). The build runs in a folder of its own inside
    `workdir`, removed whatever happens; `workdir` is the caller's. `log`,
    when given, dates the App ID limit's message (`registry.weekly_room`).
    Nothing is recorded here: the caller records the profile it keeps
    (`registry.record_profile`).

    Raises StubError: `no-account` before anything is built when Xcode
    doesn't list `team_id` as a free team, whatever `register` is; Xcode's
    own failures by kind (`XCODE_ERRORS`); `build-failed` for anything else,
    a profile that isn't the team's tvOS profile for `bundle_id` included.
    """
    if not _BUNDLE_ID.fullmatch(bundle_id) or ".." in bundle_id:
        raise StubError("build-failed", f"Graft can't make a profile for {bundle_id!r}: it isn't a bundle ID.")
    if not _UDID.fullmatch(tv_udid):
        raise StubError("build-failed", f"Graft can't build for the Apple TV {tv_udid!r}: it isn't a UDID.")
    if not mobileprovision.is_team_id(team_id) or team_id not in free_team_ids(xcode_teams(runner)):
        raise StubError("no-account", MESSAGES["no-account"])

    workdir.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(prefix="stub-", dir=workdir))
    try:
        shutil.copytree(TEMPLATE, folder, dirs_exist_ok=True)
        (folder / "Stub.entitlements").write_bytes(plistlib.dumps(_entitlements(), fmt=plistlib.FMT_XML))
        argv = _argv(copy, folder, team_id=team_id, bundle_id=bundle_id, tv_udid=tv_udid, register=register)
        try:
            done = runner.run(argv, env=xcode_env(copy), cwd=folder, timeout=BUILD_TIMEOUT)
        except (OSError, subprocess.SubprocessError) as e:
            raise StubError("build-failed", f"Xcode couldn't make a profile for {bundle_id}: {e}",
                            detail=str(e)) from e
        if done.returncode != 0:
            raise _xcode_error(done, team_id=team_id, bundle_id=bundle_id, log=log)
        try:
            data = (folder / "dd" / BUILT_PROFILE).read_bytes()
        except OSError as e:
            raise StubError("build-failed", f"Xcode built the stub for {bundle_id} but put no profile in it.",
                            detail=str(e)) from e
        info = _read_profile(data, team_id=team_id, bundle_id=bundle_id,
                             path=workdir / "profiles" / f"{bundle_id}.mobileprovision")
        # The very bytes read: signing embeds this copy, after the build folder is gone.
        info.path.parent.mkdir(exist_ok=True)
        info.path.write_bytes(data)
        return info
    finally:
        shutil.rmtree(folder, ignore_errors=True)
