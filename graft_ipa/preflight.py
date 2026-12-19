"""Pre-flight checks: CLI tools, certs, profile, env vars, device.

Each check returns a structured CheckResult so the CLI can print a tidy table.
"""

from __future__ import annotations

import os
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from . import devices_seen, install_hints, mobileprovision
from . import tools as resolver
from .config import DELIVERIES, AppConfig, Config, paid_upgrade, tv_kwargs
from .cyan_runner import CYAN_INSTALL_COMMAND
from .errors import GraftError, PaidAccountRequiredError, PreflightError, SigningError
from .signer import ProfilePlan, auto_profile_device_udids, plan_profile_for_app, unreadable_cert


@dataclass
class CheckResult:
    name: str
    ok: bool
    detail: str = ""
    hint: str = ""
    # Stable identifier the GUI can match on to surface inline actions
    # (e.g. "set-p12-password" → "Set Password…" button). Independent of
    # the human-readable `name`, which is free to change.
    action_key: str | None = None
    # A row that reports a fact rather than passing a test: the account
    # mode, or no device connected where none is needed (`check_devices`).
    # Always `ok`: nothing about it can fail, and counting it as a failure
    # would turn a free Apple ID, or a phone left in a pocket, into a broken
    # setup.
    info: bool = False
    # The exact command that installs what this row found missing, or None.
    # The same command the hint says after "install with: ", without the
    # prose around it, so the GUI can offer it to copy.
    install: str | None = None
    # For a tool row: which rung of `tools.resolve` found it ("bundled",
    # "PATH", ...). None on every other row.
    source: str | None = None

    @property
    def status(self) -> str:
        if self.info:
            return "INFO"
        return "OK" if self.ok else "FAIL"


REQUIRED_TOOLS = {
    "cyan": CYAN_INSTALL_COMMAND,
    "zsign": "brew install zsign",
    "security": "(builtin) /usr/bin/security",
}


def _install_command(tool: str) -> str | None:
    """`REQUIRED_TOOLS[tool]` when it is a command to run; None for a builtin."""
    command = REQUIRED_TOOLS[tool]
    return None if command.startswith("(") else command


def _install_hint(tool: str) -> str:
    return "install with: " + install_hints.with_prerequisites(REQUIRED_TOOLS[tool])


def check_tools(tools: Iterable[str] | None = None) -> list[CheckResult]:
    names = list(tools) if tools is not None else list(REQUIRED_TOOLS)
    results = []
    for tool in names:
        r = resolver.resolve(tool)
        if r.found:
            detail = f"{r.path} (bundled)" if r.source == resolver.SOURCE_BUNDLED else str(r.path)
            results.append(CheckResult(name=tool, ok=True, detail=detail, source=r.source))
        elif (bundled := resolver.bundled_tools_dir()) is not None and tool in resolver.BUNDLED_TOOLS:
            # Graft.app carries it, so missing means a damaged app: the pipx or
            # Homebrew command would be the wrong advice (review #12).
            results.append(CheckResult(name=tool, ok=False, install=None,
                                       hint=f"Graft.app is damaged: {bundled / tool} is missing. "
                                            "Download Graft again."))
        else:
            results.append(CheckResult(name=tool, ok=False, hint=_install_hint(tool),
                                       install=_install_command(tool)))
    return results


def required_tools_for(delivery: str) -> list[str]:
    """The external tools a build actually invokes for this delivery mode.

    livecontainer never signs (no zsign), and pushes into LiveContainer over
    pymobiledevice3, which comes with the CLI; sideload always signs, and
    installs over pymobiledevice3 too (`device_install`), so installing on the
    device adds no tool either way. Neither needs `otool`: the cryptid
    (decryption) check reads the load commands itself (`macho`), so no mode
    needs the Xcode Command Line Tools. Finding the device is pymobiledevice3's
    in both (`list_connected_devices`), so no mode needs libimobiledevice.
    """
    if delivery == "livecontainer":
        return ["cyan"]
    return ["cyan", "zsign", "security"]


def planned_profile(cfg: Config, app: AppConfig | None) -> ProfilePlan | None:
    """The profile that will actually sign `app`, or None if none can be named.

    Delegates to `signer.plan_profile_for_app` rather than reading
    `cfg.signing.profile` directly, so a per-app `profile:` override or an
    `auto_profile` app is checked against the file that will sign it. Validating
    the global wildcard instead both failed builds that were configured
    correctly and passed a device check against a profile that was never used.

    Planning is deliberate: `resolve_profile_for_app` would auto-provision, and
    pre-flight (including a bare `--check`) must not write to the portal.

    None means the config cannot name a profile at all — `check_signing_files`
    reports that as a failed check, so the other checks stay quiet about it.
    A free Apple ID has no profile either, and its own row in that function.
    """
    if cfg.free_account:
        return None
    try:
        return plan_profile_for_app(cfg, app)
    except SigningError:
        return None


TEAM_ID_CHECK_NAME = "signing.team_id"


def _delivery_refusal(
    cfg: Config, delivery: str, app: str | None, platform: str = "ios"
) -> PaidAccountRequiredError | None:
    """`Config.require_delivery`'s refusal, as a value for a row to carry: the
    same sentence a build of that app would fail with."""
    try:
        cfg.require_delivery(delivery, app=app, **tv_kwargs(platform))
    except PaidAccountRequiredError as e:
        return e
    return None


def check_signing_files(cfg: Config, *, app: AppConfig | None = None) -> list[CheckResult]:
    if cfg.free_account:
        # One failing row rather than four about files a free Apple ID never
        # has. Only reachable for a sideload app on a free config, which the
        # build refuses before pre-flight; this keeps `--check`-shaped callers
        # from reaching `cfg.signing` when it is None.
        err = _delivery_refusal(cfg, "sideload", app.name if app else None)
        assert err is not None  # a free account refuses sideload, always
        return [CheckResult(name=ACCOUNT_CHECK_NAME, ok=False, detail=err.message,
                            hint=err.hint or "")]
    results: list[CheckResult] = []
    there = cfg.signing.cert.exists()
    # There, and readable: a .p12 Graft can't read signs nothing either.
    refused = unreadable_cert(cfg) if there else None
    results.append(
        CheckResult(
            name="signing.cert (.p12)",
            ok=there and refused is None,
            detail=refused.message if refused else str(cfg.signing.cert),
            hint=(refused.hint if refused else None) or "copy the .p12 exported from Keychain to this path",
        )
    )
    results.append(_check_profile_present(cfg, app))
    # `cfg.team_id`, the one definition of "configured": None for blank,
    # whitespace and `TEAM_ID_PLACEHOLDER` alike. The detail still shows what
    # is written, so a placeholder reads as itself rather than as missing.
    team = cfg.team_id
    results.append(
        CheckResult(
            name=TEAM_ID_CHECK_NAME,
            ok=team is not None,
            detail=cfg.signing.team_id.strip() or "(missing)",
            hint="run `graft --set-settings --signing-team-id <TEAM>`",
        )
    )
    from . import keychain
    env_var = cfg.signing.cert_password_env
    has_env = bool(os.environ.get(env_var))
    # Keyed as `--set-p12-password` writes it: by `cfg.team_id`, never by a
    # placeholder it refuses to store under.
    # `is not None`: "" is a blank-password .p12's password, stored.
    try:
        in_keychain = bool(team) and keychain.read_p12_password(team) is not None
        no_answer = False
    except keychain.KeychainNoAnswer:
        in_keychain, no_answer = False, True
    if has_env:
        detail, ok = f"env {env_var} set", True
    elif in_keychain:
        detail, ok = "keychain entry present", True
    elif no_answer:
        detail, ok = keychain.NO_ANSWER, False
    else:
        detail, ok = "(missing)", False
    results.append(
        CheckResult(
            name=".p12 password",
            ok=ok,
            detail=detail,
            hint=f"run `graft --set-p12-password`  OR  export {env_var}=<your .p12 password>",
            action_key="set-p12-password",
        )
    )
    return results


PROFILE_CHECK_NAME = "signing profile (.mobileprovision)"


def _check_profile_present(cfg: Config, app: AppConfig | None) -> CheckResult:
    try:
        plan = plan_profile_for_app(cfg, app)
    except SigningError as e:
        # e.g. auto_profile with no app_store_connect section — there is no
        # profile to point at, so the message is the whole detail.
        return CheckResult(name=PROFILE_CHECK_NAME, ok=False, detail=e.message, hint=e.hint or "")
    detail = f"{plan.description}: {plan.path}"
    if plan.created_on_demand and not plan.path.exists():
        # Not a failure: stage 4 generates it. Saying so beats a red row on a
        # config that builds fine.
        return CheckResult(
            name=PROFILE_CHECK_NAME,
            ok=True,
            detail=detail + " (not cached yet; App Store Connect provisions it at sign time)",
        )
    return CheckResult(
        name=PROFILE_CHECK_NAME,
        ok=plan.path.exists(),
        detail=detail,
        hint="download the provisioning profile from developer.apple.com",
    )


def parse_mobileprovision(profile: Path) -> dict:
    """Decode a .mobileprovision and return the embedded plist as a dict.

    Kept as a name here — it is what this module's callers and their tests
    reach for — but the decoder itself lives in `mobileprovision`, below
    `signer` in the import graph, so `apple_portal` can use the same one when
    it decides whether its cached profile is still good.
    """
    return mobileprovision.decode(profile)


PROFILE_PARSE_CHECK_NAME = "profile parse"
PROFILE_DEVICES_CHECK_NAME = "profile devices"
PROFILE_PLATFORM_CHECK_NAME = "profile platform"
IOS_APP_TVOS_PROFILE = (
    "This profile is for Apple TV. iPhone and iPad apps need an iOS App Development profile."
)
_IOS_PROFILE_HINT = ("choose an iOS App Development profile in Settings, as the provisioning "
                     "profile, or give the app its own in Edit App")

# What a passing row says about a cache stage 4 is about to replace.
_REFRESH_NOTE = "App Store Connect re-provisions it at sign time"


def cached_profile_refresh_note(cfg: Config, plan: ProfilePlan) -> str | None:
    """Why stage 4 will replace this profile, or None if it needs no help.

    One function answers "is this cached profile good?" — `cache_problem` — and
    both callers consult it. `ensure_profile_for_bundle` reads a non-None answer
    as "re-provision"; pre-flight reads the same answer as "do not fail the
    build for this", because the repair happens at stage 4 and a failed check
    aborts before stage 2.

    Deciding it in one place is what stops the two from disagreeing, and they
    did — on the one condition pre-flight had never implemented. `cache_problem`
    has three: expired, missing a device, and *undecodable*. Pre-flight
    re-derived the first two by hand and hard-failed on the third, so an
    auto-provisioned cache file truncated by a full volume or left half-written
    by an interrupted download stopped every build of that app before the only
    code that could heal it, with no remedy but deleting a file under ~/.config
    by hand. That is the dead end this whole rule exists to remove, surviving in
    the one branch the generalization skipped.

    None for a profile the user manages: nothing in the product will replace it,
    so a failure there is theirs to act on and saying otherwise would be a lie
    with a build-shaped consequence.
    """
    if not plan.created_on_demand:
        return None
    # The team, as stage 4 asks it (`signer.resolve_profile_for_app`). The
    # certificate stage 4 also asks about needs the .p12's password, so it
    # is left to stage 4.
    return mobileprovision.cache_problem(
        plan.path, device_udids=auto_profile_device_udids(cfg), team_id=cfg.team_id
    )


def check_profile_contents(cfg: Config, *, app: AppConfig | None = None) -> list[CheckResult]:
    results: list[CheckResult] = []
    plan = planned_profile(cfg, app)
    if plan is None or not plan.path.exists():
        # Missing, or an auto profile that doesn't exist yet: nothing to parse.
        # Both are already accounted for by check_signing_files.
        return results
    try:
        plist = parse_mobileprovision(plan.path)
    except PreflightError as e:
        note = cached_profile_refresh_note(cfg, plan)
        if note is not None:
            # A cache we cannot read is a cache miss, not a broken install.
            # Nothing further is checkable — there is no plist to read a team id
            # or an expiry out of — so this row is the whole report.
            return [
                CheckResult(
                    name=PROFILE_PARSE_CHECK_NAME,
                    ok=True,
                    detail=f"{note} — {_REFRESH_NOTE}",
                )
            ]
        results.append(CheckResult(name=PROFILE_PARSE_CHECK_NAME, ok=False, hint=str(e)))
        return results

    # 2.6: an iPhone and iPad app with an Apple TV profile. A row only when
    # it fails, so every iOS check reads as it did; a tvOS app's own rows are
    # `check_tv`'s.
    if (app is None or app.platform == "ios") and mobileprovision.platform_matches(plist, "ios") is False \
            and mobileprovision.platform_matches(plist, "tvos"):
        results.append(CheckResult(name=PROFILE_PLATFORM_CHECK_NAME, ok=False,
                                   detail=IOS_APP_TVOS_PROFILE, hint=_IOS_PROFILE_HINT))

    team_ids: list[str] = plist.get("TeamIdentifier") or []
    expected = cfg.team_id
    team_ok = expected is not None and expected in team_ids
    team_detail = f"profile={team_ids} config={expected}"
    # Which way to point depends on who owns the file. A profile the user
    # chose may be the wrong one or signing.team_id may be: say both. It used
    # to say only "update signing.team_id to match the profile", which after
    # a move to another team pointed back at the team just left.
    team_hint = (
        f"the profile was made by team {', '.join(team_ids) or '(none)'}; use a "
        f"profile made by {expected} (signing.team_id), or correct "
        "signing.team_id in config.yaml if the profile is the right one"
    )
    if not team_ok and cached_profile_refresh_note(cfg, plan) is not None:
        # An auto-provisioned profile from another team is a cache miss:
        # stage 4 makes a new one with this team's key (`cache_problem`'s
        # team rule), so failing here aborted the build before the only code
        # that can fix it, as an expired one did.
        team_ok, team_hint = True, ""
        team_detail += f" — cached copy; {_REFRESH_NOTE}"
    results.append(
        CheckResult(
            name="profile team id matches config",
            ok=team_ok,
            detail=team_detail,
            hint=team_hint,
        )
    )

    expiry = mobileprovision.expiration(plist)
    if expiry is not None:
        remaining = expiry - datetime.now(UTC)
        # Compare instants, not whole days. `timedelta(hours=9).days` is 0, so
        # truncating to days called a profile with nine hours of life left
        # expired — and since a failed check aborts before stage 2, every
        # sideload build was refused for the profile's entire last day, on a
        # profile zsign would have signed with happily.
        ok = remaining > timedelta(0)
        detail = f"{expiry.isoformat()} ({_format_remaining(remaining)})"
        hint = "regenerate the profile in the Apple Developer portal" if not ok else ""
        if not ok and cached_profile_refresh_note(cfg, plan) is not None:
            # An auto-provisioned profile is a cache, not a file the user
            # manages, and `ensure_profile_for_bundle` replaces an expired one
            # during stage 4. Failing here aborted the build BEFORE the only
            # code that can fix it. Asked of `cache_problem` rather than
            # re-derived, so this row and stage 4 cannot reach opposite verdicts
            # about the same file.
            ok, hint = True, ""
            detail += f" — cached copy; {_REFRESH_NOTE}"
        results.append(
            CheckResult(name="profile expiry", ok=ok, detail=detail, hint=hint)
        )
    return results


def _format_remaining(remaining: timedelta) -> str:
    """Phrase how much life a profile has left, with sub-day resolution.

    "expires in 9 hours" is a warning the user can act on today; the whole-day
    arithmetic it replaces rendered the same profile as "0 days left" and then
    failed the check outright. CheckResult is a two-state type and the
    `preflight-check` JSON event carries a bool `ok`, so the urgency lives in
    this string rather than in a third status the GUI has no way to decode.
    """
    seconds = remaining.total_seconds()
    if seconds <= 0:
        return f"expired {_approx_duration(-seconds)} ago"
    return f"expires in {_approx_duration(seconds)}"


def _approx_duration(seconds: float) -> str:
    for unit, size in (("day", 86400), ("hour", 3600), ("minute", 60)):
        count = int(seconds // size)
        if count:
            return f"{count} {unit}{'s' if count != 1 else ''}"
    return "under a minute"


BUNDLE_IDS_CHECK_NAME = "profile covers the bundle id"


def check_bundle_ids_covered(cfg: Config, app: AppConfig | None) -> list[CheckResult]:
    """Whether the profile that signs `app` covers every bundle id the build
    will have (`cyan_runner.written_bundle_ids`): its `application-identifier`
    fnmatched against each.

    A profile for one App ID, a renamed bundle id (Keep bundle ID off), an
    app extension, an `exact_app_id` auto profile beside a rename, a per-app
    profile kept after a rename: each built for minutes before the device
    refused it with a hint about something else.

    Sideload only, which signs. An auto profile is judged by the App ID
    Graft makes it for (`signer.plan_profile_for_app`), on disk or not; any
    other by the file, and nothing when it can't be read (the parse row says
    so) or names no App ID. Extensions come from the staged IPA, when there
    is one.
    """
    from . import apple_portal, cyan_flags
    from .cyan_runner import bundle_ids_unknowable, written_bundle_ids
    from .ipa_cache import find_in_cache
    from .signer import PROFILE_SOURCE_AUTO

    if app is None or app.delivery != "sideload":
        return []
    # `extra_args` that may set a bundle id unseen (a .cyan file, a merged
    # plist, a `-b` with no value): no claim, so no refusal.
    if bundle_ids_unknowable(app):
        return []
    plan = planned_profile(cfg, app)
    if plan is None:
        return []
    if plan.source == PROFILE_SOURCE_AUTO:
        pattern: str | None = (
            app.bundle_id if app.exact_app_id else apple_portal.derive_wildcard_for(app.bundle_id)
        )
    else:
        try:
            pattern = mobileprovision.app_id_pattern(mobileprovision.decode(plan.path))
        except (PreflightError, OSError):
            return []
    if not pattern:
        return []
    try:
        cached = find_in_cache(cfg, app)
    except Exception:
        cached = None
    ids = written_bundle_ids(app, cached.path if cached else None)
    uncovered = [i for i in ids if not mobileprovision.covers(pattern, i)]
    if not uncovered:
        return [CheckResult(name=BUNDLE_IDS_CHECK_NAME, ok=True,
                            detail=f"{pattern} covers {', '.join(ids)}")]
    # Only what would fix it. Keep bundle ID, when Graft's own rename is
    # what the profile doesn't cover and the app's own id is covered (a `-b`
    # in extra_args would still win); making the automatic profile for a
    # wildcard App ID, when it's being made for this app's exact id.
    fixes: list[str] = []
    renamed_by_graft = not app.cyan.keep_bundle_id and not cyan_flags.last_value(
        app.cyan.extra_args, "-b"
    )
    if ids[0] in uncovered and renamed_by_graft and mobileprovision.covers(pattern, app.bundle_id):
        fixes.append("turn on Keep bundle ID")
    if any(i in uncovered for i in ids[1:]):
        fixes.append("turn on Strip extensions")
    if plan.source == PROFILE_SOURCE_AUTO:
        if app.exact_app_id:
            fixes.append("have Graft make the automatic profile for a wildcard App ID, "
                         "not this app's own bundle id")
    else:
        fixes.append("use a wildcard profile, one whose App ID ends in .*, that covers "
                     + ("them" if len(uncovered) > 1 else "it"))
    if not fixes:
        fixes.append(f"use a bundle id that {pattern} covers")
    return [CheckResult(
        name=BUNDLE_IDS_CHECK_NAME, ok=False,
        detail=f"the profile is for {pattern}, and this build would have {', '.join(uncovered)}",
        hint=", or ".join(fixes),
    )]


def list_connected_devices() -> list[str]:
    """Return UDIDs of all paired iOS devices (USB and Wi-Fi)."""
    return [udid for udid, _conn in list_connected_devices_with_transport()]


def list_connected_devices_with_transport() -> list[tuple[str, str]]:
    """Return (udid, transport) pairs. transport ∈ {"usb", "network"}.

    Asked of usbmuxd through pymobiledevice3 (`devices.list_devices_brief`), as
    the Devices tab and the LiveContainer push ask it — no lockdown session, so
    a phone that is on the bus is listed even if describing it would fail. It
    used to shell out to libimobiledevice's `idevice_id -l -n`, which a free
    Apple ID had to install for this one check and which a CLI started with a
    bare PATH could never find, so it never saw a device.

    A phone on both transports (a cable and Wi-Fi sync) is listed once, as
    USB. usbmuxd unreachable is no devices here, not an error: a run that
    needs a device fails on none, and `--check`, which doesn't, asks again
    (`usbmux_problem`) and says it couldn't look.
    """
    from .devices import list_devices_brief

    try:
        listed = list_devices_brief()
    except Exception:
        return []
    return [
        (d.udid, "network" if d.connection_type == "Network" else "usb") for d in listed
    ]


DEVICES_CHECK_NAME = "connected ios device(s)"
#: The device row's detail when none is connected and none is needed. The
#: row is information then, which shows no hint, so the detail says what to
#: do.
NOT_CONNECTED_DETAIL = (
    "not connected: plug in an iPhone or iPad with a USB cable and trust this Mac "
    "before you install on it"
)


def usbmux_problem() -> str | None:
    """Why macOS's usbmuxd couldn't say which devices are connected, or None
    when it answered. `list_connected_devices` reads no answer as no devices,
    which a run that needs one fails on either way; where none is needed
    (`check_devices`), "not connected" would hide it. Asked only then, after
    an empty listing: a second listing, without a lockdown session, is about
    0.05s."""
    from .devices import list_devices_brief

    try:
        list_devices_brief()
    except Exception as e:
        text = str(e).strip()
        return f"{type(e).__name__}: {text}" if text else type(e).__name__
    return None


#: What to do about a device the profile that signs the app doesn't list:
#: where it's added, and where the app takes the new profile.
NOT_IN_PROFILE_HINT = (
    "add it at developer.apple.com › Devices, make a new profile, then use Replace "
    "certificate and profile… in Settings"
)


def not_in_profile(cfg: Config, udids: Iterable[str]) -> str:
    """"iPad Air isn't in this provisioning profile": each device by the name
    Graft last saw it give (`devices_seen.label`), else by its UDID."""
    names = [devices_seen.label(cfg.state_dir, u) for u in udids]
    if not names:
        return "no connected device is in this provisioning profile"
    if len(names) == 1:
        return f"{names[0]} isn't in this provisioning profile"
    return f"none of {', '.join(names[:-1])} or {names[-1]} is in this provisioning profile"


def _device_names(cfg: Config, listed: list[str]) -> list[str]:
    """The devices row's words for what usbmux `listed`: a UDID as it is, and
    a phone locked on Wi-Fi, listed by its service name, as the name
    `devices_seen` remembers it by (else its UDID) and "(locked)"."""
    from .installer import canonical_udid

    names = []
    for item in listed:
        udid = canonical_udid(item, cfg.state_dir)
        names.append(item if udid == item
                     else f"{devices_seen.label(cfg.state_dir, udid)} (locked)")
    return names


def check_devices(
    cfg: Config,
    *,
    check_profile: bool = True,
    app: AppConfig | None = None,
    udids: list[str] | None = None,
    required: bool = True,
    target: str | None = None,
) -> list[CheckResult]:
    """`udids` is the connected devices when the caller has already listed
    them; otherwise they are listed here.

    `required` is whether this run needs a device: a build that installs
    does, so none connected fails. `--check` doesn't: there, none connected
    is information (`NOT_CONNECTED_DETAIL`), which Settings › Preflight draws
    as such and counts as neither OK nor Fail. Graft not being able to ask
    (`usbmux_problem`) is a failure either way."""
    results: list[CheckResult] = []
    udids = list_connected_devices() if udids is None else udids
    problem = usbmux_problem() if not udids and not required else None
    if udids or required:
        results.append(
            CheckResult(
                name=DEVICES_CHECK_NAME,
                ok=bool(udids),
                detail=", ".join(_device_names(cfg, udids)) if udids else "none",
                hint="plug an iPhone or iPad in via USB and trust this Mac",
            )
        )
    elif problem is None:
        results.append(CheckResult(name=DEVICES_CHECK_NAME, ok=True, info=True,
                                   detail=NOT_CONNECTED_DETAIL))
    else:
        results.append(
            CheckResult(
                name=DEVICES_CHECK_NAME,
                ok=False,
                detail=f"couldn't ask macOS which devices are connected: {problem}",
                hint="plug the iPhone or iPad in again; if Graft still can't see it, "
                     "restart this Mac",
            )
        )
    # The provisioning-profile device match only matters when we sign; a
    # livecontainer build runs unsigned, so its profile is irrelevant here.
    #
    # `plan` is the profile that will sign THIS app. Reading the global wildcard
    # instead reported "device in provisioning profile: OK" off a file the build
    # would never use — green while the profile that actually signs may not list
    # the connected phone. When there is no profile on disk to read (an
    # auto_profile app whose profile Apple has yet to generate), there is
    # nothing to assert, and no row is better than a green one.
    plan = planned_profile(cfg, app) if check_profile and udids else None
    if plan is not None and plan.path.exists():
        try:
            # `mobileprovision.provisioned_devices`, not a second copy of it:
            # "an absent key means a distribution profile, not zero devices" is
            # a rule `cache_problem` also depends on, and it was written out
            # twice — three lines apart, which is how they stay in step until
            # the day they don't.
            provisioned = mobileprovision.provisioned_devices(
                parse_mobileprovision(plan.path)
            )
        except PreflightError as e:
            note = cached_profile_refresh_note(cfg, plan)
            if note is not None:
                # The self-heal `check_profile_contents` applies to the
                # identical branch, which this one did not get. Without it a
                # truncated cache produced `profile parse: OK` and `profile
                # devices: FAIL` about the same file — two rows contradicting
                # each other — and the failing one aborted the build before
                # stage 2, so `ensure_profile_for_bundle`, the only code that
                # recreates the cache, was never reached. Every build of that
                # app failed identically and the only remedy was `rm` under
                # ~/.config: the dead end this rule exists to remove, surviving
                # in the branch the fix skipped.
                results.append(
                    CheckResult(
                        name=PROFILE_DEVICES_CHECK_NAME,
                        ok=True,
                        detail=f"{note} — {_REFRESH_NOTE}",
                    )
                )
                return results
            results.append(
                CheckResult(name=PROFILE_DEVICES_CHECK_NAME, ok=False, hint=str(e))
            )
            return results
        # Development profiles list devices; distribution profiles do not.
        if provisioned:
            # Case-insensitively, like `cache_problem` and like the
            # `configured`/`renewing` pair below. ASC normalizes UDIDs to lower
            # case in places and config.yaml does not, and an exact match here
            # against case-insensitive rules three lines away made pre-flight
            # promise a refresh that never happens — or hard-fail a build whose
            # profile does list the phone.
            listed = {u.lower() for u in provisioned}
            # The build's own device when it has one (`installer.resolve_target`):
            # a profile listing another connected device is no use to an
            # install on this one. With none (`--check`), any connected
            # device in the profile is enough.
            judged = [target] if target else udids
            matches = [u for u in judged if u.lower() in listed]
            ok = bool(matches)
            # Named as Graft last saw each device, not as `provisioned=[…]`:
            # Settings › Preflight shows this row, and a list of forty-character
            # UDIDs says nothing a person can act on.
            detail = ", ".join(matches) if matches else not_in_profile(cfg, judged)
            hint = NOT_IN_PROFILE_HINT
            if not ok and plan.created_on_demand:
                # Same self-healing rule as the expiry row, with one extra
                # condition: stage 4 re-provisions for the UDIDs the config
                # names, so a connected phone is only "about to be added" if it
                # is one of them. A phone nobody configured would fail at zsign
                # instead, which is a worse place to learn it.
                # The build's own device is one stage 4 provisions for too
                # (`signer.target_profile_udids`), after re-reading the
                # registered devices if it has to.
                configured = {c.lower() for c in auto_profile_device_udids(cfg, target=target)}
                renewing = [u for u in judged if u.lower() in configured]
                if renewing:
                    ok, hint = True, ""
                    detail = (
                        f"{', '.join(renewing)} not in the cached profile — App "
                        "Store Connect re-provisions it at sign time"
                    )
                else:
                    # Not the portal: Xcode may well have registered the
                    # phone there already. The list auto-provisioning covers
                    # is the snapshot Save and test took.
                    hint = (
                        "auto-provisioning covers app_store_connect.device_udids "
                        "and the default device, and this device is neither. Once "
                        "it is registered at developer.apple.com -> Devices, click "
                        "Replace… on Settings › Account and signing › App Store "
                        "Connect key, then Save and test (or run `graft --set-portal` "
                        "again), to refresh the list, or make it the default device"
                    )
            results.append(
                CheckResult(
                    name="device in provisioning profile",
                    ok=ok,
                    detail=detail,
                    hint=hint,
                )
            )
    return results


def deliveries_in_use(cfg: Config) -> list[str]:
    """The delivery modes a build of this config would use, in `DELIVERIES`
    order: every configured app's, or with no apps yet the account's default
    (sideload for paid), which is what the first app added will get."""
    used = {a.delivery for a in cfg.apps.values()} or {cfg.default_delivery}
    return [d for d in DELIVERIES if d in used]


# ---------- Apple TV (2.6) ----------

TV_REACHABLE_CHECK_NAME = "Apple TV reachable"
TV_DEVELOPER_MODE_CHECK_NAME = "Developer Mode on the Apple TV"
TV_PROFILE_PLATFORM_CHECK_NAME = "tvOS profile"
TV_IN_PROFILE_CHECK_NAME = "Apple TV in the profile"

TV_DEVELOPER_MODE_OFF = (
    "Developer Mode is off on this Apple TV. tvOS has no switch for it: pairing the TV with "
    "Xcode turns on its developer settings."
)
TVOS_APP_IOS_PROFILE = (
    "This profile is for iPhone and iPad. Apple TV apps need a tvOS App Development profile."
)
TV_PORTAL_STEPS = (
    "at developer.apple.com, register the Apple TV (Devices › +, the platform that includes "
    "tvOS), then make a tvOS App Development profile (Profiles › +, tvOS App Development, your "
    "wildcard App ID, your Apple Development certificate, this Apple TV; name it, then "
    "Generate), and choose it in Settings as the tvOS profile"
)


@dataclass(frozen=True)
class TVProbe:
    """What a short tunnel to the Apple TV found before the build
    (`appletv.locate.probe`): its facts, or why it couldn't be reached."""

    facts: Any = None
    problem: str | None = None
    hint: str | None = None


def check_tv(cfg: Config, app: AppConfig, target: str, probe: TVProbe) -> list[CheckResult]:
    """The rows before a tvOS build, in the spec's order (§2.4): the TV is
    reachable; Developer Mode is on; the profile is a tvOS profile; it covers
    the TV and every bundle id. (The certificate's kind is `cert_kind`'s, at
    setup and at signing; the minimum tvOS needs the IPA, and is asked once
    it's acquired: `min_ios.refuse_tv_if_below`.)"""
    rows, name = _tv_answer(cfg, target, probe)
    rows.extend(_tv_profile_rows(cfg, app, target, name))
    # The certificate's kind (spec §2.4 row 5) is `cert_kind`'s (25-certcheck):
    # refused at setup (`account_setup.read_identity`) and at every signing
    # (`p12.write_reencrypted`), for every platform. Not a row here: reading
    # the certificate needs the .p12's password, which the pre-flight doesn't
    # open.
    rows.extend(check_bundle_ids_covered(cfg, app))
    return rows


def _tv_answer(cfg: Config, target: str, probe: TVProbe) -> tuple[list[CheckResult], str]:
    """The TV's own rows: it answers, and its Developer Mode is on; and
    what to call it."""
    rows: list[CheckResult] = []
    name = (probe.facts.name if probe.facts is not None and probe.facts.name else None) \
        or devices_seen.label(cfg.state_dir, target)
    if probe.facts is None:
        rows.append(CheckResult(name=TV_REACHABLE_CHECK_NAME, ok=False,
                                detail=probe.problem or f"Couldn't reach {name}.",
                                hint=probe.hint or ""))
    else:
        version = probe.facts.os_version or "unknown"
        rows.append(CheckResult(name=TV_REACHABLE_CHECK_NAME, ok=True,
                                detail=f"{name}, tvOS {version}"))
        mode = probe.facts.developer_mode
        rows.append(CheckResult(
            name=TV_DEVELOPER_MODE_CHECK_NAME, ok=mode is not False,
            detail={True: "on", False: "off", None: "couldn't be read; the install will say"}[mode],
            hint=TV_DEVELOPER_MODE_OFF if mode is False else "",
            action_key=WAITS_FOR_DEVELOPER_MODE if mode is False else None,
        ))
    return rows, name


# ---------- Apple TV through the person's own Xcode (free Apple ID) ----------

#: What a free Apple ID's Apple TV build runs besides Xcode: cyan, and
#: `security` to find Xcode's signing key. No zsign: codesign signs.
XCODE_TV_TOOLS = ["cyan", "security"]


def check_xcode_tv(cfg: Config, target: str | None) -> list[CheckResult]:
    """Xcode's six setup rows for an Apple TV signed through the person's
    own Xcode (`xcode_tv.checklist`), for the TV `target` (None: the one a
    build would go to). Each row's fix is its hint, its action its
    `action_key`. A row waiting on an earlier one says what to do too, never
    a bare label (spec §5.2's amendment), and stays a failing row; it comes
    after the row it waits on, so `first_fix` is never its. Only reads."""
    from .xcode_tv import checklist

    with checklist.workdir(cfg) as work:
        result = checklist.run_checklist(cfg, target, runner=checklist.make_runner(), workdir=work)
    return [CheckResult(name=r.label, ok=r.ok, hint=r.fix or "", action_key=r.action) for r in result.rows]


def _xcode_tv_checks(cfg: Config, *, will_install: bool, target: str | None,
                     tv: TVProbe | None) -> list[CheckResult]:
    """`run_all_checks` for a free Apple ID's Apple TV app: the tools, the
    TV's own rows when it installs, then Xcode's (`check_xcode_tv`). No
    signing files: Xcode has the key."""
    results = check_tools(XCODE_TV_TOOLS)
    if will_install and target is not None:
        results.extend(_tv_answer(cfg, target, tv or TVProbe())[0])
    results.extend(check_xcode_tv(cfg, target))
    return results


def first_fix(failures: Iterable[CheckResult]) -> str:
    """What the first failing row that says anything says to do: its hint,
    else its detail. A free Apple ID's Apple TV build stops with it."""
    return next((r.hint or r.detail for r in failures if r.hint or r.detail), "a pre-flight check failed")


def _tv_profile_rows(cfg: Config, app: AppConfig, target: str, name: str) -> list[CheckResult]:
    plan = planned_profile(cfg, app)
    if plan is None:
        return []  # `check_signing_files` says what's missing
    if not plan.path.exists():
        if plan.created_on_demand:
            return [CheckResult(name=TV_PROFILE_PLATFORM_CHECK_NAME, ok=True,
                                detail="App Store Connect makes it at sign time")]
        return []
    try:
        plist = parse_mobileprovision(plan.path)
    except PreflightError as e:
        if plan.created_on_demand:
            return [CheckResult(name=TV_PROFILE_PLATFORM_CHECK_NAME, ok=True,
                                detail=f"cached copy unreadable — {_REFRESH_NOTE}")]
        return [CheckResult(name=PROFILE_PARSE_CHECK_NAME, ok=False, hint=str(e))]
    rows: list[CheckResult] = []
    matches = mobileprovision.platform_matches(plist, "tvos")
    if matches is False and plan.created_on_demand:
        rows.append(CheckResult(name=TV_PROFILE_PLATFORM_CHECK_NAME, ok=True,
                                detail=f"cached copy is for iOS — {_REFRESH_NOTE}"))
    else:
        rows.append(CheckResult(
            name=TV_PROFILE_PLATFORM_CHECK_NAME, ok=matches is not False,
            detail=TVOS_APP_IOS_PROFILE if matches is False else
            ("tvOS" if matches else "the profile doesn't say; zsign and the TV will"),
            hint=TV_PORTAL_STEPS if matches is False else "",
        ))
    listed = {u.lower() for u in mobileprovision.provisioned_devices(plist)}
    if listed:
        inside = target.lower() in listed
        if not inside and plan.created_on_demand:
            rows.append(CheckResult(name=TV_IN_PROFILE_CHECK_NAME, ok=True,
                                    detail=f"{name} not in the cached profile — {_REFRESH_NOTE}"))
        else:
            rows.append(CheckResult(
                name=TV_IN_PROFILE_CHECK_NAME, ok=inside,
                detail=name if inside else f"{name} isn't in the profile",
                hint="" if inside else TV_PORTAL_STEPS,
            ))
    return rows


def run_all_checks(
    cfg: Config,
    *,
    delivery: str = "sideload",
    will_install: bool = True,
    app: AppConfig | None = None,
    deliveries: Iterable[str] | None = None,
    device_required: bool = True,
    target: str | None = None,
    developer_mode: bool = False,
    tv: TVProbe | None = None,
) -> list[CheckResult]:
    """Pre-flight checks scoped to what this build actually needs.

    A `livecontainer` build skips the entire signing identity (zsign, .p12,
    profile) since it runs the IPA unsigned; device checks are skipped unless
    the build will push to a device (`will_install`).

    `app` makes the signing checks app-aware as well as delivery-aware: without
    it every check validates the global `signing.profile`, even for an app that
    signs with a per-app `profile:` override or with `auto_profile`. Leave it
    None for the `--check` command, which has no app in hand.

    `deliveries` is `--check`'s, for a paid config: every mode its apps use
    (`deliveries_in_use`), in place of `delivery`. The tools are the ones
    those modes run — zsign only when some app sideloads, so a paid user
    whose apps all go into LiveContainer is not told a tool is missing on
    every launch — and the profile's device
    list only matters then too. The signing rows stay: a paid config's
    identity is what `--lc-install` and `--lc-push-cert` sign with, and
    those report the tools they need when they run.

    `device_required` is False for `--check`, which installs nothing: no
    device connected is then information, not a failure (`check_devices`).

    `target` is the device a build will install on (`installer.resolve_target`):
    the profile check counts it as one stage 4 provisions for.

    `developer_mode` is `--check`'s: a row for Developer Mode on each
    connected device, when an app needs it (`check_developer_mode`). Never a
    build's, which reads it itself and has the device show the switch.

    An Apple TV app on a free Apple ID set up for Xcode (`tv_through_xcode`)
    gets its own rows (`_xcode_tv_checks`): the person's Xcode signs it.
    """
    if app is not None and app.platform == "tvos" and deliveries is None and cfg.tv_through_xcode:
        return _xcode_tv_checks(cfg, will_install=will_install, target=target, tv=tv)
    modes = [delivery] if deliveries is None else list(deliveries)
    sideloads = "sideload" in modes
    tools: list[str] = []
    for mode in modes:
        tools.extend(t for t in required_tools_for(mode) if t not in tools)
    results: list[CheckResult] = []
    results.extend(check_tools(tools))
    if app is not None and app.platform == "tvos" and deliveries is None:
        # An Apple TV app (2.6): the signing files, then the TV's own rows in
        # the spec's order (`check_tv`). No usbmux: an Apple TV is never on it.
        results.extend(check_signing_files(cfg, app=app))
        results.extend(r for r in check_profile_contents(cfg, app=app)
                       if r.name != "device in provisioning profile")
        if will_install and target is not None:
            results.extend(check_tv(cfg, app, target, tv or TVProbe()))
        else:
            results.extend(check_bundle_ids_covered(cfg, app))
        return results
    if sideloads or deliveries is not None:
        results.extend(check_signing_files(cfg, app=app))
        results.extend(check_profile_contents(cfg, app=app))
    if sideloads:
        results.extend(check_bundle_ids_covered(cfg, app))
    if will_install:
        results.extend(check_devices(cfg, check_profile=sideloads, app=app,
                                     required=device_required, target=target))
    if developer_mode and sideloads:
        results.extend(check_developer_mode(cfg, list_connected_devices()))
    return results


def run_export_checks() -> list[CheckResult]:
    """Pre-flight for `--export-ipa`: cyan, and nothing else.

    An export stops once cyan has injected the tweaks, so it needs no signing
    identity, no device and no LiveContainer, whatever the app's delivery mode
    and whichever account this is. Checking them would refuse an export that
    can't fail for want of them.
    """
    return check_tools(["cyan"])


#: The `action_key` of a row that waits for the person to do something on
#: the device, not for a fix: a locked device (`check_livecontainer`), and
#: Developer Mode off (`check_developer_mode`). Settings › Checks shows
#: them as waiting, not failed. `--check` still fails on them: a build would.
WAITS_FOR_UNLOCK = "unlock-device"
WAITS_FOR_DEVELOPER_MODE = "developer-mode"
DEVELOPER_MODE_CHECK_NAME = "Developer Mode"

#: The line the device's page says too (`DeviceStatStrip.notListed`):
#: iOS hides the switch until a development app is installed, and a build
#: that's refused for it has the device show it.
DEVELOPER_MODE_NOT_LISTED = (
    "If it isn't listed, use Build & Install on any app's page once to show it."
)


def check_developer_mode(
    cfg: Config,
    udids: list[str],
    *,
    read: Callable[[str], bool | None] | None = None,
) -> list[CheckResult]:
    """Developer Mode on each connected device, read now, when an app of this
    config needs it (`developer_mode.needed`: a Sideload app signed with a
    development profile). Before the build that would stop on it, so
    Settings › Preflight says so, as the device's page does.

    For `--check` only: a build's own refusal (`developer_mode.require_on`)
    has the device show the switch first, and a failing row here would stop
    the build before it could. A device that can't be read (before iOS 16,
    not trusting this Mac) gets no row: "don't know" never stops anything.

    `read` defaults to `developer_mode.status(…, live=True)`, which also
    remembers the answer for the build bar.
    """
    from . import developer_mode

    if not udids or not any(developer_mode.needed(cfg, a) is True for a in cfg.apps.values()):
        return []
    if read is None:
        def read(udid: str) -> bool | None:
            return developer_mode.status(cfg.state_dir, udid, live=True)
    results = []
    for udid in udids:
        try:
            on = read(udid)
        except Exception:
            on = None
        if on is None:
            continue
        name = devices_seen.label(cfg.state_dir, udid)
        if on:
            results.append(CheckResult(name=DEVELOPER_MODE_CHECK_NAME, ok=True, detail=f"on, on {name}"))
            continue
        results.append(CheckResult(
            name=DEVELOPER_MODE_CHECK_NAME, ok=False, detail=f"off on {name}",
            hint=f"{developer_mode.turn_on()} {DEVELOPER_MODE_NOT_LISTED}",
            action_key=WAITS_FOR_DEVELOPER_MODE,
        ))
    return results


ACCOUNT_CHECK_NAME = "account"
FREE_ACCOUNT_DETAIL = "free Apple ID: LiveContainer delivery only"
LIVECONTAINER_CHECK_NAME = "LiveContainer on device"


def check_account(cfg: Config) -> CheckResult:
    """The account mode, as information. Only `--check` on a free Apple ID
    shows it: a paid config's signing rows already say what it is."""
    return CheckResult(
        name=ACCOUNT_CHECK_NAME,
        ok=True,
        info=True,
        detail=FREE_ACCOUNT_DETAIL if cfg.free_account else "paid Apple Developer account",
    )


def _installed_bundle_ids(udid: str) -> list[str]:
    """The bundle ids on `udid`, System apps included and no other attribute
    asked for — one listing, which `check_livecontainer` reuses for every pin."""
    from .lc_manage import UsbmuxDevice

    return UsbmuxDevice().installed_bundle_ids(udid)


def check_livecontainer(
    cfg: Config,
    udids: list[str],
    *,
    installed_apps: Callable[[str], Iterable[str]] | None = None,
) -> list[CheckResult]:
    """Would a LiveContainer push find its container on the device?

    Asked the way the push asks it (`lc_discovery.choose`), once per pin the
    LiveContainer apps carry — an unpinned app and one pinned to LiveContainer2
    look for different things — and once unpinned when there are no such apps
    yet. The device checked is the default one when it is connected, else
    every connected one, each listed once. No device, no row: the device row
    already says there's none.

    `installed_apps` defaults to `_installed_bundle_ids`, looked up when the
    check runs rather than bound at import, so a test that replaces the module
    attribute replaces what `--check` calls.
    """
    from . import lc_discovery
    from .lc_runner import LiveContainerError

    if not udids:
        return []
    if installed_apps is None:
        installed_apps = _installed_bundle_ids
    targets = [u for u in udids if cfg.is_default_device(u)] or udids
    pins = {a.lc_bundle_id for a in cfg.apps.values() if a.delivery == "livecontainer"}
    results = []
    for udid in targets:
        try:
            installed = list(installed_apps(udid))
        except GraftError as e:
            results.append(CheckResult(
                name=LIVECONTAINER_CHECK_NAME, ok=False,
                detail=f"{udid}: could not list its apps: {e.message}", hint=e.hint or "",
            ))
            continue
        if not installed:
            # A locked phone lists nothing at all, not even system apps: that
            # is no answer, not "no LiveContainer here" (the build reads the
            # same evidence the same way, `lc_runner._ListedNoApps`). Nothing
            # failed, either: the person unlocks it (`WAITS_FOR_UNLOCK`).
            results.append(CheckResult(
                name=LIVECONTAINER_CHECK_NAME, ok=False,
                detail=f"{devices_seen.label(cfg.state_dir, udid)} is locked, so Graft couldn't "
                "see its apps",
                hint="unlock the device and keep it on the home screen, then check again",
                action_key=WAITS_FOR_UNLOCK,
            ))
            continue
        chosen: set[str] = set()
        problem: LiveContainerError | None = None
        for pin in sorted(pins or {None}, key=lambda p: p or ""):
            try:
                chosen.add(lc_discovery.choose(
                    installed, pinned=pin, team=cfg.team_id, free_account=cfg.free_account,
                )[0])
            except LiveContainerError as e:
                problem = problem or e
        if problem is not None:
            results.append(CheckResult(
                name=LIVECONTAINER_CHECK_NAME, ok=False,
                detail=f"{udid}: {problem.message}", hint=problem.hint or "",
            ))
            continue
        others = [b for b in lc_discovery.livecontainers(installed, cfg.team_id)
                  if b not in chosen]
        detail = f"{udid}: {', '.join(sorted(chosen))}"
        if others:
            detail += f" (also installed: {', '.join(others)})"
        results.append(CheckResult(name=LIVECONTAINER_CHECK_NAME, ok=True, detail=detail))
    return results


def run_free_account_checks(
    cfg: Config,
    *,
    installed_apps: Callable[[str], Iterable[str]] | None = None,
) -> list[CheckResult]:
    """`graft --check` for a free Apple ID.

    What a LiveContainer build needs and nothing it does not: the account as
    information, cyan, a device (none connected is information too), and a
    LiveContainer on it. No zsign, no .p12, profile or password — a free
    Apple ID has none of them, and a red row for each would read as a broken
    setup rather than a different one.
    `installed_apps` is `check_livecontainer`'s, None for the real device.

    But an app the config does say to sideload is a failure: every build of
    it is refused (`check_app_deliveries`), unless it's an Apple TV app on a
    config set up for Xcode. Then Xcode's six setup rows follow
    (`check_xcode_tv`), for the TV its build would go to.
    """
    udids = list_connected_devices()
    tv_apps = cfg.tv_through_xcode and any(a.platform == "tvos" for a in cfg.apps.values())
    return [
        check_account(cfg),
        *check_app_deliveries(cfg),
        *check_tools(required_tools_for("livecontainer")),
        *check_devices(cfg, check_profile=False, udids=udids, required=False),
        *check_livecontainer(cfg, udids, installed_apps=installed_apps),
        *(check_xcode_tv(cfg, None) if tv_apps else []),
    ]


def check_app_deliveries(cfg: Config) -> list[CheckResult]:
    """One failing row per app whose delivery this account cannot do.

    On a free Apple ID that is an app with an explicit `delivery: sideload`,
    carried over from a paid config: it loads, so `--list` and every other
    verb keep working, and each build of it is refused. The row says so with
    the build's own sentence (`Config.require_delivery`) and the one-line fix.
    An Apple TV app on a config set up for Xcode (`tv_through_xcode`) isn't
    refused: Xcode signs it.
    """
    rows = []
    for name, app in sorted(cfg.apps.items()):
        err = _delivery_refusal(cfg, app.delivery, name, app.platform)
        if err is None:
            continue
        # An Apple TV app has no LiveContainer to switch to: its refusal's
        # own hint says where its Xcode setup is (`xcode_tv_setup_required`).
        hint = (err.hint or "") if app.platform == "tvos" else (
            f"graft --set-app-options --app {name} --delivery livecontainer; or, "
            f"with a paid membership, {paid_upgrade(cfg.path, short=True)}")
        rows.append(CheckResult(name=f"app '{name}'", ok=False, detail=err.message, hint=hint))
    return rows


def assert_all_passed(results: Iterable[CheckResult]) -> None:
    failed = [r for r in results if not r.ok]
    if failed:
        names = ", ".join(r.name for r in failed)
        raise PreflightError(
            f"{len(failed)} pre-flight check(s) failed: {names}",
            hint="run `graft --check` for details",
        )
