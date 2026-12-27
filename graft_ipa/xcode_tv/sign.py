"""Signing an Apple TV app with the person's own Xcode signing key.

A free Apple ID has no `.p12` for zsign, but Xcode keeps the person's
signing key in their login keychain, and the stub (`stub.py`) gets a 7-day
profile for each bundle ID. This signs the real app with `/usr/bin/codesign`
and that key, inside-out, each bundle with its own profile's entitlements as
they are, which the spike ran on a TV.

The key is picked by the SHA-1 of a certificate the profiles name, as
`lc_sign.p12_identity` names its `.p12`'s, but without lc_sign's throwaway
keychain: nothing here names a keychain, or adds or removes one. A team's
profile lists each of the team's development certificates (one per Mac, say),
and only this Mac's has its key here, so `pick_identity` asks which this Mac
has.

The bundle walk and codesign's arguments are lc_sign's (`_codesign`,
`_sign_loose`, `requested_entitlements`). They run through `_LcRunner`, which
gives them lc_sign's runner contract over this package's `Runner`.
"""

from __future__ import annotations

import plistlib
import re
import shutil
import subprocess
import tempfile
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Any

from .. import lc_instance, lc_sign
from ..errors import SigningError
from ..lc_runner import LiveContainerError
from .run import Runner
from .stub import ProfileInfo

CODESIGN = "/usr/bin/codesign"
FIND_IDENTITY = ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"]

APP_GROUPS_KEY = lc_sign.APP_GROUPS_KEY

#: What an entitlement a free team's profile doesn't grant is to the person,
#: for the build's one sentence about them (`build.dropped_warning`). Keys
#: not here are counted as "other features".
ENTITLEMENT_WORDS: dict[str, str] = {
    "aps-environment": "push notifications",
    "com.apple.developer.aps-environment": "push notifications",
    "com.apple.developer.icloud-services": "iCloud",
    "com.apple.developer.icloud-container-identifiers": "iCloud",
    "com.apple.developer.icloud-container-environment": "iCloud",
    "com.apple.developer.ubiquity-container-identifiers": "iCloud",
    "com.apple.developer.ubiquity-kvstore-identifier": "iCloud",
    APP_GROUPS_KEY: "app groups",
    "com.apple.developer.associated-domains": "associated domains",
    "com.apple.developer.applesignin": "Sign in with Apple",
    "com.apple.developer.game-center": "Game Center",
    "com.apple.developer.in-app-payments": "Apple Pay",
}

#: Entitlements that are App Store bookkeeping, not features a person would
#: miss: a build's warning about what it won't have leaves them out.
NOT_FEATURES = frozenset({"beta-reports-active"})

KEYCHAIN_REFUSED = "macOS didn't let Graft use your Xcode signing key."
NO_KEY = ("This Mac doesn't have your Xcode signing key. In Xcode, open Settings › Apple Accounts, "  # noqa: RUF001
          "choose Manage Certificates, and add an Apple Development certificate.")
#: What codesign says when macOS doesn't let it use the key: the keychain is
#: locked and nobody is there to unlock it, or access to the key was refused.
_KEYCHAIN_REFUSALS = ("errSecInternalComponent", "User interaction is not allowed")

#: One identity in `security find-identity`'s list: `  1) <SHA-1> "<name>"`.
_IDENTITY = re.compile(r"^\s*\d+\)\s+([0-9A-Fa-f]{40})\b", re.MULTILINE)


class KeychainRefused(SigningError):
    """codesign couldn't use the Xcode signing key: macOS didn't let it."""


class NoSigningKey(SigningError):
    """This Mac has no key for a certificate that every profile lists.
    Raised before anything is signed; Xcode makes a new certificate when
    the stub is built again."""


@dataclass(frozen=True)
class TVSigned:
    output_ipa: Path
    team_id: str
    #: When the first of its profiles expires: the app stops opening then.
    expires: datetime
    #: Each bundle ID in the IPA → the one it's signed as.
    ids: dict[str, str]
    #: Entitlements the app or an extension asked for that its profile doesn't grant, sorted.
    dropped: tuple[str, ...]


def renamed_ids(app_id: str, appex_ids: list[str], team: str, previous: str | None = None) -> dict[str, str]:
    """Each bundle ID → the one it's signed as: `<app>.<team>` for the app,
    so it can't collide with the real developer's App ID, and
    `<app>.<team>.<rest>` for an extension `<app>.<rest>`, because tvOS wants
    an extension's ID under its app's. An app ID that already ends in
    `.<team>` (a re-sign) keeps it, and so do its extensions. `previous` is
    the team the archive was signed under, when that isn't `team` (the person
    switched to another free team): its `.<previous>` suffix is taken off
    first, so the ID carries one team's suffix, never two.

    Raises SigningError for an extension whose ID isn't under the app's.
    """
    suffix = f".{team}"
    if previous and previous != team and app_id.endswith(f".{previous}"):
        base = app_id[: -len(previous) - 1]
        ids = {app_id: base + suffix}
        for ext in appex_ids:
            if not ext.startswith(app_id + "."):
                raise SigningError(f"The app extension {ext} has an ID outside its app's, {app_id}. "
                                   "tvOS needs an extension's ID to start with its app's.")
            ids[ext] = base + suffix + ext[len(app_id):]
        return ids
    new_app = app_id if app_id.endswith(suffix) else app_id + suffix
    ids = {app_id: new_app}
    for ext in appex_ids:
        if not ext.startswith(app_id + "."):
            raise SigningError(f"The app extension {ext} has an ID outside its app's, {app_id}. "
                               "tvOS needs an extension's ID to start with its app's.")
        ids[ext] = new_app + ext[len(app_id):]
    return ids


def bundle_request(bundle: Path, runner: Runner) -> tuple[str, dict]:
    """`bundle`'s ID and the entitlements its executable asks for, read as
    signing reads them (`codesign -d`): what the stub asks Xcode for."""
    return _bundle_id(bundle), lc_sign.requested_entitlements(lc_sign._executable(bundle), _LcRunner(runner))


def tv_entitlements(requested: dict, profile_ents: dict) -> tuple[dict, list[str]]:
    """What to sign a bundle with: its profile's entitlements as they are,
    and the keys it asked for that the profile doesn't grant (a free team
    gets no push, iCloud and so on), in the order asked.

    App groups are checked group by group: a free team's profile has the key
    with no groups (probe, 2026-12-14), so the key alone would say they're
    kept. A request for app groups is dropped when the profile's list lacks
    any group asked for; an empty request asks for nothing. Only app groups:
    `keychain-access-groups` is asked for with the developer's team prefix
    while the profile grants `<TEAMID>.*`, so a check by item would call
    every app's dropped.
    """
    dropped = [key for key in requested if not _granted(key, requested[key], profile_ents)]
    return dict(profile_ents), dropped


def _granted(key: str, asked: Any, profile_ents: dict) -> bool:
    """Whether the profile grants what a bundle asked for under `key`
    (`tv_entitlements`)."""
    if key == APP_GROUPS_KEY and isinstance(asked, list):
        have = profile_ents.get(key)
        return not asked or (isinstance(have, list) and all(group in have for group in asked))
    return key in profile_ents


def pick_identity(sha1s: Sequence[str], runner: Runner) -> str | None:
    """The first of `sha1s` (a profile's certificates) that this Mac has a
    signing key for, spelled as in `sha1s`, or None when it has none.

    One `security find-identity -v`, which lists the identities on the
    user's keychain search list that it finds valid. It names no keychain
    and changes nothing.
    """
    done = _run(runner, FIND_IDENTITY)
    if done.returncode != 0:
        raise SigningError("Graft couldn't list this Mac's signing keys.", hint=_said(done) or None)
    listed = {sha.upper() for sha in _IDENTITY.findall(done.stdout or "")}
    return next((sha for sha in sha1s if sha.upper() in listed), None)


def sign_ipa_for_tv(ipa_in: Path, ipa_out: Path, *, team: str, profiles: Mapping[str, ProfileInfo],
                    runner: Runner, previous_team: str | None = None) -> TVSigned:
    """Sign `ipa_in` for an Apple TV with the person's Xcode key, into `ipa_out`.

    `profiles` is keyed by renamed bundle ID (`renamed_ids`): one for the
    app and one for each extension, as the stub made them. Every ID is
    renamed in the app's and each extension's Info.plist. Frameworks, dylibs
    and other loose Mach-Os are signed first, with no entitlements; then
    each extension, then the app, each with its own profile embedded and
    that profile's entitlements. `codesign --deep` only verifies, last.

    Raises SigningError before anything is signed for a symlink anywhere in
    the app (codesign -f would re-sign what it points at), an extension
    outside the app's ID, a bundle with no profile, or no key on this Mac
    for a certificate every profile names (NoSigningKey). KeychainRefused
    when macOS doesn't let codesign use the key.
    """
    with tempfile.TemporaryDirectory(prefix="graft-tv-sign-") as td:
        work = Path(td)
        app = lc_instance.extract_app(ipa_in, work / "x")
        frameworks = sorted(app.glob("Frameworks/*.framework")) + sorted(
            app.glob("PlugIns/*.appex/Frameworks/*.framework"))
        dylibs = sorted(app.glob("Frameworks/*.dylib"))
        appexes = sorted(app.glob("PlugIns/*.appex"))
        try:
            lc_sign._refuse_untrusted_layout(app, [*frameworks, *appexes, app])
        except LiveContainerError as e:
            raise SigningError(e.message, hint=e.hint) from e

        bundles = [*appexes, app]
        old = {bundle: _bundle_id(bundle) for bundle in bundles}
        ids = renamed_ids(old[app], [old[appex] for appex in appexes], team, previous_team)
        chosen = {bundle: _profile_for(profiles, ids[old[bundle]]) for bundle in bundles}
        identity = _identity(chosen[app], [chosen[appex] for appex in appexes], runner)

        for bundle in bundles:
            _rename_ids(bundle / "Info.plist", ids)
        lc = _LcRunner(runner)
        for fw in frameworks:
            lc_sign._sign_loose(lc, fw, identity, None)
            lc_sign._codesign(lc, fw, identity, None)
        for path in [*dylibs, *_loose(app, [*frameworks, *dylibs, *appexes])]:
            lc_sign._codesign(lc, path, identity, None)
        dropped: set[str] = set()
        for appex in appexes:
            for path in _loose(appex, frameworks):
                lc_sign._codesign(lc, path, identity, None)
            dropped.update(_sign_bundle(lc, appex, chosen[appex], identity, work))
        dropped.update(_sign_bundle(lc, app, chosen[app], identity, work))
        lc.run([CODESIGN, "--verify", "--deep", "--strict", str(app)])
        lc_instance.archive_payload(work / "x", ipa_out)
    return TVSigned(output_ipa=ipa_out, team_id=team, expires=min(p.expires for p in chosen.values()),
                    ids=ids, dropped=tuple(sorted(dropped)))


class _LcRunner(lc_sign.Runner):
    """lc_sign's runner contract over this package's `Runner`: a failed run
    raises SigningError when `check` is true (KeychainRefused when macOS kept
    codesign from the key), where `Runner.run` returns any exit status.
    lc_sign names codesign by name; this runs `/usr/bin/codesign`, and
    refuses any other tool."""

    def __init__(self, runner: Runner) -> None:
        self._runner = runner

    def run(self, cmd: list[str], *, cwd: Path | None = None,
            check: bool = True) -> subprocess.CompletedProcess[str]:
        if not cmd or cmd[0] not in ("codesign", CODESIGN):
            raise ValueError(f"Apple TV signing runs only codesign, not {cmd[:1]}")
        argv = [CODESIGN, *cmd[1:]]
        done = _run(self._runner, argv, cwd=cwd)
        if check and done.returncode != 0:
            said = _said(done)
            if any(refusal.casefold() in said.casefold() for refusal in _KEYCHAIN_REFUSALS):
                raise KeychainRefused(KEYCHAIN_REFUSED)
            verb = "verify" if "--verify" in argv else "sign"
            raise SigningError(f"codesign couldn't {verb} {Path(argv[-1]).name}.", hint=said or None)
        return done


def _run(runner: Runner, cmd: list[str], *, cwd: Path | None = None) -> subprocess.CompletedProcess[str]:
    try:
        return runner.run(cmd, cwd=cwd)
    except (OSError, subprocess.SubprocessError) as e:
        raise SigningError(f"{Path(cmd[0]).name} didn't run: {e}") from e


def _said(done: subprocess.CompletedProcess[str]) -> str:
    return (done.stderr or done.stdout or "").strip()


def _bundle_id(bundle: Path) -> str:
    value = plistlib.loads((bundle / "Info.plist").read_bytes()).get("CFBundleIdentifier")
    if not isinstance(value, str) or not value:
        raise SigningError(f"{bundle.name} has no bundle ID in its Info.plist.")
    return value


def _profile_for(profiles: Mapping[str, ProfileInfo], bundle_id: str) -> ProfileInfo:
    profile = profiles.get(bundle_id)
    if profile is None:
        raise SigningError(f"Graft has no profile for {bundle_id}.")
    return profile


def _identity(app: ProfileInfo, extensions: list[ProfileInfo], runner: Runner) -> str:
    """The key to sign everything with: a certificate the app's profile and
    every extension's name, in the app profile's order, that this Mac has."""
    candidates = [sha for sha in app.cert_sha1s if all(sha in p.cert_sha1s for p in extensions)]
    identity = pick_identity(candidates, runner)
    if identity is None:
        raise NoSigningKey(NO_KEY)
    return identity


def _renamed(value: Any, ids: Mapping[str, str]) -> Any:
    if isinstance(value, str):
        return ids.get(value, value)
    if isinstance(value, list):
        return [_renamed(v, ids) for v in value]
    if isinstance(value, dict):
        return {k: _renamed(v, ids) for k, v in value.items()}
    return value


def _rename_ids(info_plist: Path, ids: Mapping[str, str]) -> None:
    """Every string in the plist that is exactly an old ID becomes its new
    one, at any depth. A string that only contains one, such as a URL or a
    longer ID, stays as it is."""
    info, fmt = lc_instance._load_plist(info_plist)
    renamed = _renamed(info, ids)
    if renamed != info:
        info_plist.write_bytes(plistlib.dumps(renamed, fmt=fmt))


def _loose(bundle: Path, signed: list[Path]) -> list[Path]:
    """Every Mach-O in `bundle` but its executable and what's in `signed`
    (each signed on its own, or as part of a bundle): a Debug build's
    `.debug.dylib` and `__preview.dylib`, say, which the spike's first try
    left unsigned."""
    exe = lc_sign._executable(bundle)
    return [f for f in sorted(bundle.rglob("*"))
            if f.is_file() and f != exe and "_CodeSignature" not in f.parts
            and not any(f.is_relative_to(s) for s in signed) and lc_sign._is_macho(f)]


def _sign_bundle(lc: _LcRunner, bundle: Path, profile: ProfileInfo, identity: str, work: Path) -> list[str]:
    """Embed `profile` in `bundle` and sign it with the profile's
    entitlements. Returns what the bundle asked for that the profile lacks."""
    requested = lc_sign.requested_entitlements(lc_sign._executable(bundle), lc)
    ents, dropped = tv_entitlements(requested, profile.entitlements)
    shutil.copyfile(profile.path, bundle / "embedded.mobileprovision")
    ent_file = work / f"{bundle.name}.entitlements.plist"
    ent_file.write_bytes(plistlib.dumps(ents))
    lc_sign._codesign(lc, bundle, identity, None, ent_file)
    return dropped
