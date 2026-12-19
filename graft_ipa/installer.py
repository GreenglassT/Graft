"""Install IPAs on a device (USB or Wi-Fi) through `device_install`, and say
which device a build installs on (`resolve_target`, spec §5b's table)."""

from __future__ import annotations

import re
import shlex
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING

from . import device_install, devices_seen, min_ios
from .devices import service_name_mac
from .errors import (
    DeviceNotConnectedError,
    InstallError,
    NoDeviceConnectedError,
    SeveralDevicesError,
)
from .preflight import list_connected_devices_with_transport

if TYPE_CHECKING:
    from .config import AppConfig, Config

#: `NoDeviceConnectedError`'s message: nothing on usbmux at all.
NONE_CONNECTED = "no iOS devices connected"
#: `SeveralDevicesError`'s message: Build & Install's, when no single device is the answer.
SEVERAL_CONNECTED = "several devices are connected: pick one"

_PLUG_IN = (
    "plug the iPhone or iPad in via USB and tap 'Trust this Computer', or enable Wi-Fi sync in Finder"
)
_PICK = (
    "Pass --device <UDID> (graft --devices lists them), or choose one with Change on the "
    "app's page in Graft.app"
)


@dataclass
class InstallResult:
    udid: str | None
    stdout: str
    stderr: str


@dataclass(frozen=True)
class Target:
    """The device a build installs on (`resolve_target`)."""

    udid: str
    #: Its last-known name (`devices_seen`), or None when Graft was never told.
    name: str | None
    #: "usb" or "network", as usbmux attached it.
    transport: str
    #: Why the build goes here and not to the default, when the table chose
    #: for the person: "iPhone 15 Pro, the default, isn't connected:
    #: installing to iPad Air". None for the default, a pick, or the only
    #: device with no default set.
    reason: str | None = None
    #: `ios` (an iPhone or iPad on usbmux) or `tvos` (a paired Apple TV,
    #: reached over Wi-Fi through `appletv.locate`), 2.6.
    platform: str = "ios"

    @property
    def label(self) -> str:
        """What to call it in a sentence: its name, else its UDID."""
        return self.name or self.udid


def _connected() -> list[tuple[str, str]]:
    """usbmux's (udid, transport) pairs, or `NoDeviceConnectedError`."""
    devices = list_connected_devices_with_transport()
    if not devices:
        raise NoDeviceConnectedError(NONE_CONNECTED, hint=_PLUG_IN)
    return devices


def _same_udid(a: str, b: str) -> bool:
    """One device's UDID, however it's cased: usbmux's is uppercase, and
    one written by hand into config.yaml (`default_device_udid`) or typed
    for `--device` may not be."""
    return a.casefold() == b.casefold()


def _service_name_udid(listed: str, state_dir: Path | None) -> str | None:
    """The UDID of the phone `state_dir`'s `devices_seen` remembers with the
    Wi-Fi MAC `listed`, a network service name (`devices.service_name_mac`)
    carries: a locked phone on Wi-Fi comes through usbmux as
    `<Wi-Fi MAC>@<IPv6>` (the 2.6 hands-on's F3). None for a UDID, a name no
    remembered phone has, and with no `state_dir` to ask."""
    if state_dir is None or service_name_mac(listed) is None:
        return None
    known = devices_seen.known_udid(state_dir, listed)
    return None if known == listed else known


def _by_service_name(listed: str, udid: str, state_dir: Path | None) -> str | None:
    """The UDID `udid` is when usbmux lists it as `listed`, a network service
    name (`_service_name_udid`). None for a UDID, a name tied to another
    device or to none, and with no `state_dir` to ask."""
    known = _service_name_udid(listed, state_dir)
    return known if known is not None and _same_udid(known, udid) else None


def canonical_udid(listed: str, state_dir: Path | None) -> str:
    """The UDID `listed` stands for: the remembered phone a service name is
    (`_service_name_udid`), else `listed` as it is."""
    known = _service_name_udid(listed, state_dir)
    return listed if known is None else known


def found_by_service_name(
    udid: str, devices: list[tuple[str, str]], state_dir: Path | None
) -> bool:
    """Whether `udid` is in `devices` only as a service name: not listed by
    its UDID, but found (`_find`) through the name a locked phone on Wi-Fi
    comes through as."""
    if any(_same_udid(found, udid) for found, _ in devices):
        return False
    return _find(udid, devices, state_dir) is not None


def locked_on_wifi(udid: str, state_dir: Path | None) -> bool:
    """`found_by_service_name` against what usbmux lists now; False when
    usbmux can't be asked."""
    try:
        return found_by_service_name(udid, list_connected_devices_with_transport(), state_dir)
    except Exception:
        # Broad on purpose: usbmuxd's failures come in pymobiledevice3's own
        # classes as well as OSError. Any of them is "can't tell", and the
        # failure being worded already has its say.
        return False


def not_found(output: str) -> bool:
    """Whether `output` names the failure a phone locked on Wi-Fi shows as:
    lockdown can't find it by its UDID."""
    return "DeviceNotFoundError" in output or "NoDeviceConnectedError" in output


def connection_hint_for(output: str, udid: str, state_dir: Path | None) -> str | None:
    """`connection_hint(output)` for a failure reaching `udid`: usbmux is
    asked whether the phone is listed only by its service name just when a
    not-found failure makes that matter, and `state_dir` is given."""
    locked = state_dir is not None and not_found(output) and locked_on_wifi(udid, state_dir)
    return connection_hint(output, locked_on_wifi=locked)


def _find(
    udid: str, devices: list[tuple[str, str]], state_dir: Path | None
) -> tuple[str, str] | None:
    """`udid`'s pair from `devices`, or None: listed by its UDID, whatever
    its case (`_same_udid`), usbmux's spelling; else listed by a service
    name that is it (`_by_service_name`), as `devices_seen` spells it, with the
    transport usbmux gave the name. A UDID comes first."""
    for found, transport in devices:
        if _same_udid(found, udid):
            return found, transport
    for found, transport in devices:
        known = _by_service_name(found, udid, state_dir)
        if known is not None:
            return known, transport
    return None


def on_bus(udid: str, devices: list[tuple[str, str]], *, state_dir: Path | None) -> bool:
    """Whether usbmux's `devices` list `udid`, as a build finds it (`_find`):
    a locked phone on Wi-Fi listed by its service name included."""
    return _find(udid, devices, state_dir) is not None


def _require_connected(
    udid: str, devices: list[tuple[str, str]], *, state_dir: Path | None = None
) -> tuple[str, str]:
    """`udid`'s pair from `devices` (`_find`), or `DeviceNotConnectedError`
    ("requested device … not connected"), naming it as `state_dir`'s
    `devices_seen` last saw it when there is one. With `state_dir`, a locked
    phone on Wi-Fi usbmux lists by its service name is found by its UDID,
    as a locked phone on USB is: connected."""
    found = _find(udid, devices, state_dir)
    if found is not None:
        return found
    connected = ", ".join(u for u, _ in devices)
    raise DeviceNotConnectedError(
        udid,
        label=devices_seen.label(state_dir, udid) if state_dir is not None else None,
        hint=f"connected devices: {connected}",
    )


def resolve_target(
    cfg: Config, app: AppConfig | None, explicit_udid: str | None = None
) -> Target:
    """Which device a build of `app` installs on (spec §5b's table).

    `explicit_udid` (`--device`, a pick on the app's bar for Build &
    Install, or the device an update goes to) wins, and must be connected:
    else `DeviceNotConnectedError`. With none: the default when it's
    connected; else the only device connected; else `SeveralDevicesError`,
    for the person to pick. Nothing connected is `NoDeviceConnectedError`.
    Those three are the whole "no target" contract (spec §11.6); `reason` is
    a sentence for Build & Install's log, and nothing else reads it.

    Asked of usbmux alone (`list_connected_devices_with_transport`): no
    lockdown session, so a locked phone counts as connected, and `--update
    --plan --quick` can ask it every day. Names come from `devices_seen`,
    and so does a locked phone on Wi-Fi that usbmux lists by its service
    name, for `explicit_udid` and the default (`_find`).

    `app` is the app being built. Graft has no per-app device, so the table
    doesn't read it; callers pass it so one can be added without changing
    them.
    """
    if app is not None and app.platform == "tvos":
        return _resolve_tv(cfg, explicit_udid)
    if explicit_udid:
        tv = _paired_tv(explicit_udid)
        if tv is not None:
            raise InstallError(
                f"{tv.name or tv.udid} is an Apple TV, and "
                f"{(app.cyan.display_name or app.name) if app else 'this app'} is an app for iPhone and "
                "iPad",
                hint="pick an iPhone or iPad for it, or add the app's Apple TV IPA as an app of "
                "its own",
            )
    devices = _connected()
    state_dir = cfg.state_dir
    if explicit_udid:
        udid, transport = _require_connected(explicit_udid, devices, state_dir=state_dir)
        return Target(udid, devices_seen.name_of(state_dir, udid), transport)
    default = cfg.default_device_udid
    found = _find(default, devices, state_dir) if default else None
    if found is not None:
        udid, transport = found
        return Target(udid, devices_seen.name_of(state_dir, udid), transport)
    if len(devices) == 1:
        udid, transport = devices[0]
        udid = canonical_udid(udid, state_dir)
        name = devices_seen.name_of(state_dir, udid)
        reason = (
            f"{devices_seen.label(state_dir, default)}, the default, isn't connected: "
            f"installing to {name or udid}"
            if default else None
        )
        return Target(udid, name, transport, reason)
    why = (
        f"{devices_seen.label(state_dir, default)}, the default, isn't connected"
        if default else "no default device is set"
    )
    raise SeveralDevicesError(SEVERAL_CONNECTED, hint=f"{why}. {_PICK}")


def _paired_tv(udid: str):
    """The paired Apple TV `udid` names, whatever its case, or None."""
    from .appletv import records

    try:
        return records.by_udid(udid)
    except Exception:
        return None


NO_TV_PAIRED = "no Apple TV is paired with this Mac"
_PAIR_ONE = ("pair one with Add Apple TV… in Graft's Settings › Apple TV "
             "(or `graft --pair-apple-tv`), "
             "with Settings › Remotes and Devices › Remote App and Devices open on the TV")


def resolve_tv(cfg: Config, explicit_udid: str | None) -> Target:
    """The Apple TV a build goes to: `--device`, else the default, else the
    only one paired. Raises an `InstallError` when there's none or no choice."""
    return _resolve_tv(cfg, explicit_udid)


def _resolve_tv(cfg: Config, explicit_udid: str | None) -> Target:
    """`resolve_target` for a tvOS app (2.6): a paired Apple TV, from the
    pairing index alone (no browse, so `--update --plan --quick` can ask it
    too). `--device` names one; else the default Apple TV
    (`default_tv_udid`); else the only one paired."""
    from .appletv import records

    state_dir = cfg.state_dir
    paired = sorted(records.paired().values(), key=lambda t: (t.name.casefold(), t.udid))
    if not paired:
        raise NoDeviceConnectedError(NO_TV_PAIRED, hint=_PAIR_ONE)

    def target(tv, reason: str | None = None) -> Target:
        return Target(tv.udid, tv.name or devices_seen.name_of(state_dir, tv.udid), "network",
                      reason, platform="tvos")

    if explicit_udid:
        for tv in paired:
            if _same_udid(tv.udid, explicit_udid):
                return target(tv)
        raise DeviceNotConnectedError(
            explicit_udid, label=devices_seen.label(state_dir, explicit_udid),
            hint="paired Apple TVs: " + ", ".join(f"{t.name} ({t.udid})" for t in paired),
        )
    default = cfg.default_tv_udid
    for tv in paired:
        if default and _same_udid(tv.udid, default):
            return target(tv)
    if len(paired) == 1:
        reason = (f"{devices_seen.label(state_dir, default)}, the default Apple TV, isn't paired: "
                  f"installing to {paired[0].name or paired[0].udid}" if default else None)
        return target(paired[0], reason)
    why = "no default Apple TV is set" if not default else (
        f"{devices_seen.label(state_dir, default)}, the default Apple TV, isn't paired")
    raise SeveralDevicesError(SEVERAL_CONNECTED, hint=f"{why}. {_PICK}")


def select_device(
    preferred_udid: str | None, *, state_dir: Path | None = None
) -> tuple[str | None, str]:
    """Pick a device to target. Returns (udid, transport) where transport ∈ {"usb","network"}.

    When `preferred_udid` is set, that exact UDID must be connected; with
    `state_dir`, a locked phone on Wi-Fi usbmux lists by its service name is
    that UDID (`_require_connected`), as it is to a build.
    Otherwise the first connected device is chosen: the rule from before 2.3,
    for the callers that keep it (re-install, which goes to the build's own
    device; `--reconcile`; a dump's lock name; `install(udid=None)`). A build
    asks `resolve_target`.
    """
    devices = _connected()
    if preferred_udid:
        return _require_connected(preferred_udid, devices, state_dir=state_dir)
    udid, transport = devices[0]
    return canonical_udid(udid, state_dir), transport


def install(
    ipa: Path,
    udid: str | None = None,
    transport: str = "usb",
    *,
    dry_run: bool = False,
    app: str | None = None,
    device: str | None = None,
    platform: str = "ios",
    state_dir: Path | None = None,
    free_signed: bool = False,
) -> InstallResult:
    """Install `ipa` on `udid` (USB or Wi-Fi; usbmux reaches both).

    `transport` is accepted for the callers' sake and no longer changes
    anything: there is no `--network` switch to pass.

    `app` and `device` are what to call them if installd refuses the app's
    minimum iOS: then the failure is `min_ios.too_old`'s sentence, as the
    build's own check says it, not installd's text with its staging path.

    `free_signed`: an Apple TV app signed through the person's own Xcode,
    whose refusal for the free-app limit (`FREE_APP_LIMIT`) is said as one.
    Never for an app a paid account signed.
    """
    if dry_run:
        return InstallResult(
            udid=udid, stdout=f"would install {ipa.name} on {udid or 'the default device'}", stderr="",
        )
    if platform == "tvos":
        # An Apple TV (2.6): over its userspace tunnel (`appletv.locate`).
        return _install_on_tv(ipa, udid, app=app, device=device, state_dir=state_dir, free_signed=free_signed)
    if udid is None:
        udid, _ = select_device(None, state_dir=state_dir)
    try:
        device_install.install_ipa(ipa, udid=udid)
    except device_install.DeviceInstallError as e:
        too_low = min_ios.from_installd(e.output)
        if too_low is not None:
            have, need = too_low
            raise InstallError(
                min_ios.too_old(app or "This app", need, device or "the device", have),
                hint=min_ios.hint(need),
            ) from e
        raise refusal(
            e.output, locked_on_wifi=not_found(e.output) and locked_on_wifi(udid, state_dir),
        ) from e
    return InstallResult(udid=udid, stdout="Install: Complete", stderr="")


#: installd's refusal when the device has as many apps signed with a free
#: Apple ID's profiles as it allows (D4): one row per phrasing, matched
#: case-insensitively, each with a fixture line in
#: tests/test_cli_build_xcode_tv.py. UNVERIFIED on an Apple TV: these are
#: iOS's words and code as SideStore and AltStore users report them; what
#: tvOS says hasn't been seen. A phrasing found later is one more row.
FREE_APP_LIMIT: tuple[str, ...] = (
    r"maximum number of apps for free development profiles",
    r"0xe8008021",
)
FREE_APP_LIMIT_MESSAGE = (
    "This Apple TV has as many apps from a free Apple ID as it allows. Remove one, then try again."
)


def _install_on_tv(ipa: Path, udid: str | None, *, app: str | None, device: str | None,
                   state_dir: Path | None, free_signed: bool = False) -> InstallResult:
    """`install` for an Apple TV: `device_install` over the TV's RSD tunnel,
    its failures in words about the TV (spec §6). The free-app limit is said
    only for an app signed through the person's own Xcode (`free_signed`)."""
    from .appletv import flow, locate
    from .errors import AppleTVError
    from .rsd_tunnel import TunnelBusy, TunnelTimedOut

    assert udid is not None and state_dir is not None, "a TV install names its TV"
    name = device or devices_seen.label(state_dir, udid)
    try:
        device_install.install_ipa(
            ipa, udid=udid, on_trust_prompt=None,
            provider=lambda teardown: locate.session(udid, state_dir=state_dir,
                                                     teardown=teardown),
        )
    except device_install.DeviceInstallError as e:
        cause = e.__cause__
        if isinstance(cause, locate.PairingProblem):
            raise AppleTVError(str(cause), kind=flow.kind_of(cause)) from e
        if isinstance(cause, (TunnelTimedOut, TunnelBusy)):
            raise AppleTVError(str(locate.TVUnreachable(name)), kind="appletv-unreachable") from e
        too_low = min_ios.from_installd(e.output)
        if too_low is not None:
            have, need = too_low
            raise InstallError(
                min_ios.too_old(app or "This app", need, name, have, os_name="tvOS"),
                hint=f"update the Apple TV to tvOS {need} or later",
            ) from e
        if free_signed and any(re.search(pattern, e.output, re.IGNORECASE) for pattern in FREE_APP_LIMIT):
            raise InstallError(FREE_APP_LIMIT_MESSAGE) from e
        err = refusal(e.output)
        if any(w in e.output for w in ("PhoneWentSilentError", "ConnectionTerminatedError",
                                       "ConnectionResetError", "ConnectionAbortedError",
                                       "BrokenPipeError", "IncompleteReadError",
                                       "ConnectionError", "dial plane is closed")):
            err.hint = (f"{name} stopped answering during the install. Make sure it's on and on "
                        "the same network as this Mac, then try again; anything left staged on "
                        "it is removed by the next install.")
        raise err from e
    return InstallResult(udid=udid, stdout="Install: Complete", stderr="")


def refusal(output: str, *, locked_on_wifi: bool = False) -> InstallError:
    """The `InstallError` for an install the device (or pymobiledevice3)
    refused in `output`: its hint, and the words themselves, which a build
    reads again (`refused_identifiers`). `locked_on_wifi` is a phone usbmux
    lists only by its service name (`found_by_service_name`)."""
    err = InstallError("installing on the device failed",
                       hint=_install_hint(output, locked_on_wifi=locked_on_wifi))
    err.output = output
    return err


def connection_hint(output: str, *, locked_on_wifi: bool = False) -> str | None:
    """What to do about a failure to reach or pair with the phone, named in
    `output` by its pymobiledevice3 exception (`<ExceptionName>: …`), or None
    when `output` names none of them.

    Matched by name rather than by class: `output` is text by the time it
    gets here (`DeviceInstallError`, or an error's message), and the names are
    the same in every pymobiledevice3 release graft supports.

    `locked_on_wifi` is a phone usbmux lists only by its service name
    (`found_by_service_name`): lockdown can't find it then, which isn't the
    phone being unplugged, so "not found" gets the locked wording.
    """
    locked = "the device is locked or hasn't trusted this Mac — unlock it, tap Trust if asked, and re-run."
    if "PasswordRequiredError" in output:
        return locked
    # Before the generic pairing case: both names end in "PairingError", or
    # nearly, and each has a remedy of its own.
    if "PairingDialogResponsePendingError" in output:
        return (
            "the device is still asking whether to trust this Mac — unlock it, tap Trust "
            "on the 'Trust This Computer?' prompt, and re-run."
        )
    if "UserDeniedPairingError" in output:
        return (
            "the device was told not to trust this Mac — unplug it and plug it back in, "
            "then re-run and tap Trust on the prompt."
        )
    if "NotPairedError" in output or "PairingError" in output:
        return "this Mac isn't trusted by the device — unlock it, tap Trust on the prompt, and re-run."
    if not_found(output):
        if locked_on_wifi:
            return locked
        return "the device is not connected — plug it in by USB (or keep it on the same Wi-Fi) and re-run."
    # The phone went away mid-transfer: a cable pulled, a Wi-Fi-synced phone
    # asleep or off the network. pymobiledevice3 raises the first; a socket
    # that dies under asyncio can surface as the bare OSErrors.
    if any(name in output for name in (
        "ConnectionTerminatedError", "ConnectionResetError", "ConnectionAbortedError",
        "BrokenPipeError",
    )):
        return (
            "the connection to the device dropped — check the cable (or that the device is "
            "awake and on the same Wi-Fi), keep it unlocked, and re-run."
        )
    if "PhoneWentSilentError" in output:
        return (
            "the device stopped answering mid-transfer with the connection still open, "
            "which is how a locked device or a Wi-Fi-synced one gone to sleep looks — "
            "wake and unlock it (USB is steadier than Wi-Fi), and re-run; anything left "
            "staged on the device is removed by the next install."
        )
    if "ConnectionFailedToUsbmuxdError" in output:
        return (
            "macOS's usbmuxd, which every connection to an iPhone or iPad goes through, didn't "
            "answer — unplug the device and plug it back in, and re-run; if it persists, "
            "restart the Mac."
        )
    if "ConnectionFailedError" in output:
        return (
            "the device refused the connection, which is how a Wi-Fi-synced device that "
            "has gone to sleep answers — wake and unlock it (or plug it in by USB), and re-run."
        )
    if "StartServiceError" in output:
        return (
            "the device wouldn't start the service the install needs — unlock it and "
            "re-run; if it persists, restart the device."
        )
    return None


#: installd's reason when it won't upgrade an installed copy whose
#: application-identifier differs from the new build's (`lc_sign`). That
#: copy can be the App Store's (phase 0: another developer's, same bundle id)
#: or an earlier build signed with another team or profile.
MISMATCHED_IDENTIFIER = "MismatchedApplicationIdentifierEntitlement"

#: What installd says with it: "Upgrade's application-identifier entitlement
#: string (<new>) does not match installed application's
#: application-identifier string (<installed>); rejecting upgrade."
_MISMATCHED_IDS = re.compile(
    r"application-identifier entitlement string \(([^()\s]+)\) does not match installed "
    r"application's application-identifier string \(([^()\s]+)\)"
)

#: The copy installd won't replace, in words.
_SIGNED_DIFFERENTLY = (
    "a copy of this app signed differently {} installed on the device (the App Store's, "
    "or an earlier build signed with another team or profile)"
)

#: What's said for `MISMATCHED_IDENTIFIER` when Graft can't tell whether that
#: copy is there: a re-install, `--update`'s later devices, or a build whose
#: device didn't say. Never "use a wildcard profile": the person told that on
#: a device already had one.
MISMATCHED_IDENTIFIER_HINT = (
    f"{MISMATCHED_IDENTIFIER} — {_SIGNED_DIFFERENTLY.format('may already be')}; if so, "
    "delete it and install again"
)


def refused_identifiers(output: str) -> tuple[str, str] | None:
    """The new build's application-identifier and the installed copy's, as
    installd names them with `MISMATCHED_IDENTIFIER`, or None when its words
    don't."""
    m = _MISMATCHED_IDS.search(output)
    return (m.group(1), m.group(2)) if m else None


def _install_hint(output: str, *, locked_on_wifi: bool = False) -> str:
    connection = connection_hint(output, locked_on_wifi=locked_on_wifi)
    if connection is not None:
        return connection
    # Before the generic codes below: this reason may arrive wrapped in one.
    if "InvalidCompanionAppBundleIdentifier" in output:
        return (
            "InvalidCompanionAppBundleIdentifier — the IPA has an Apple Watch app that "
            "still names the old bundle id. Keep the bundle id, or let Graft remove the "
            "Watch app (it does when it renames)."
        )
    if "ApplicationVerificationFailed" in output:
        return (
            "ApplicationVerificationFailed — the device couldn't verify the signature. "
            "Common causes: the .p12 and .mobileprovision are from different teams, "
            "or the profile doesn't include this device's UDID."
        )
    if MISMATCHED_IDENTIFIER in output:
        return MISMATCHED_IDENTIFIER_HINT
    if "DeviceLocked" in output:
        return "the device is locked — unlock it and re-run."
    if "PackageInspectionFailed" in output:
        return "PackageInspectionFailed — the IPA is malformed. Try re-signing."
    if _names_no_reason(output, "AppInstallError"):
        # The install stream ended without "Complete" and without a reason.
        return (
            "the install stopped without the device saying why — keep it unlocked and "
            "connected, and re-run."
        )
    return output.strip() or "re-run with --verbose for full output"


def installed_copy_hint(app_name: str, *, keep_bundle_id: bool, terminal: bool) -> str:
    """The hint when installd refused the app with `MISMATCHED_IDENTIFIER` and
    a copy with the bundle id it was signed as is known to be installed:
    installd upgrades an app only with one of the same application-identifier.

    With Keep bundle ID on, turning it off signs the app as `<id>.plus` (or
    `new_bundle_id`), which installs alongside that copy, as it did on a
    device. Edit App's words for the app and for JSON; the command for
    Terminal (`terminal`), the 2.4 split. With it already off there's no
    other id to offer, so only deleting that copy is."""
    head = _SIGNED_DIFFERENTLY.format("is already")
    if not keep_bundle_id:
        return f"{head}: delete it, then build again"
    if terminal:
        return (f"{head}: delete it, or run `graft --set-app-options --app "
                f"{shlex.quote(app_name)} --no-keep-bundle-id` to install alongside it")
    return f"{head}: delete it, or turn off Keep bundle ID in Edit App to install alongside it"


def earlier_build_hint(*, was_team: str, now_team: str) -> str:
    """The hint when that copy is Graft's own earlier build, signed by
    another team (the delivery log says so). Keep bundle ID isn't offered:
    a second copy of the person's own app is no fix."""
    return (
        f"an earlier build of this app from Graft, signed with team {was_team}, is installed "
        f"on the device, and this one is signed with team {now_team}: delete it on the "
        "device, then build again"
    )


def _names_no_reason(output: str, name: str) -> bool:
    """`output` is `name` alone, or with only pymobiledevice3's stock text for it
    (11.x fills an empty message from the class docstring; 10.x leaves it empty)."""
    head, _, rest = output.strip().partition(":")
    return head == name and rest.strip() in ("", "Installing, upgrading or removing the app failed.")
