"""What Graft knows before it changes anything (spec §6, as the phone tests
changed it): whether the device needs apps to ask for JIT (TXM), whether an
app's code asks (the static scan), whether it's signed for debugging, and
the `jit-check` record built from all of it.

None of it ever blocks Open with JIT on a guess. TXM picks the mode (attach
and let go, or wait for requests); unknown is treated as TXM, since a wrong
"TXM" only costs the Mac a wait that Stop ends. The protocol signals pick
the sheet's words and where the button sits. Only a fact that the action
can't work refuses it: no cable, an iOS below 17.4, Developer Mode off, the
app not on the device, a profile that says no to debugging.
"""

from __future__ import annotations

import asyncio
import contextlib
import io
import json
import plistlib
import re
import zipfile
import zlib
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any
from xml.parsers.expat import ExpatError

from .. import data_dirs, macho
from . import ddi, diagnose, records

MIN_IOS = (17, 4)
#: iOS this and later hasn't passed a phone test (spec T9): said, never refused.
IOS_TESTED_BELOW = (27, 0)
#: Which way of asking has passed a phone test: the legacy request has (T2,
#: T4m); the universal protocol's prepare hasn't (T1 was partial).
#: Flipping "universal" lifts the sheet's untested line, the header button's
#: wait and the `universal-untested` warning together.
PROTOCOL_TESTED = {"legacy": True, "universal": False}


def _version(text: str | None) -> tuple[int, int] | None:
    m = re.fullmatch(r"(\d+)(?:\.(\d+))?(?:\.\d+)*", text or "")
    return (int(m.group(1)), int(m.group(2) or 0)) if m else None


def _model(product_type: str | None) -> tuple[str, int, int] | None:
    m = re.fullmatch(r"(iPhone|iPad)(\d+),(\d+)", product_type or "")
    return (m.group(1), int(m.group(2)), int(m.group(3))) if m else None


def ios_supported(ios_version: str | None) -> bool:
    v = _version(ios_version)
    return v is not None and v >= MIN_IOS


def ios_untested(ios_version: str | None) -> bool:
    v = _version(ios_version)
    return v is not None and v >= IOS_TESTED_BELOW


@dataclass(frozen=True)
class TxmRule:
    ios_from: tuple[int, int]
    #: Exclusive; None for no upper bound.
    ios_to: tuple[int, int] | None
    devices: Callable[[str, int, int], bool]
    txm: bool | None


def _a15_phone(family: str, major: int, _minor: int) -> bool:
    return family == "iPhone" and major >= 14


def _older_phone(family: str, major: int, _minor: int) -> bool:
    return family == "iPhone" and major <= 13


def _m2_ipad(family: str, major: int, minor: int) -> bool:
    """iPad14,5 and later: both sources agree these have TXM."""
    return family == "iPad" and (major >= 15 or (major == 14 and minor >= 5))


def _disputed_ipad(family: str, major: int, minor: int) -> bool:
    """iPad14,1 to 14,4 (A15 mini, M2 Pro 11"): Apple's A15+/M2+ says TXM, the
    device-side tool's `≥ iPad14,5` cutoff says not."""
    return family == "iPad" and major == 14 and minor <= 4


def _older_ipad(family: str, major: int, _minor: int) -> bool:
    return family == "iPad" and major <= 13


def _any(*_model: object) -> bool:
    return True


def _a12z(family: str, major: int, minor: int) -> bool:
    """iPad8,9 to 8,12, the A12Z iPad Pros. The device-side tool leaves only
    8,11 and 8,12 out of iOS 27's TXM, which looks like an oversight from
    the reports it had: the chip is the same, so the table can't tell for
    any of them (release review). Either answer waits for the app to ask."""
    return family == "iPad" and major == 8 and 9 <= minor <= 12


#: In order; the first row whose iOS range and device match decides.
TXM_RULES: tuple[TxmRule, ...] = (
    TxmRule((17, 4), (19, 0), _any, False),
    TxmRule((26, 0), (26, 6), _a15_phone, True),
    TxmRule((26, 0), (26, 6), _m2_ipad, True),
    TxmRule((26, 0), (26, 6), _disputed_ipad, None),
    TxmRule((26, 0), (26, 6), _older_phone, False),
    TxmRule((26, 0), (26, 6), _older_ipad, False),
    TxmRule((26, 6), (27, 0), _a15_phone, True),
    TxmRule((26, 6), (27, 0), _m2_ipad, True),
    TxmRule((26, 6), (27, 0), _disputed_ipad, None),
    TxmRule((26, 6), (27, 0), _older_phone, None),
    TxmRule((26, 6), (27, 0), _older_ipad, None),
    TxmRule((27, 0), None, _a12z, None),
    TxmRule((27, 0), None, _any, True),
)


def txm_for(ios_version: str | None, product_type: str | None) -> tuple[bool | None, str | None]:
    """(txm, "table") when a row matched, its txm None when the sources
    disagree; (None, None) when the table doesn't know the device or the iOS."""
    v, model = _version(ios_version), _model(product_type)
    if v is None or model is None:
        return None, None
    for rule in TXM_RULES:
        if rule.ios_from <= v and (rule.ios_to is None or v < rule.ios_to) and rule.devices(*model):
            return rule.txm, "table"
    return None, None


#: The request instructions, as they sit in a little-endian arm64 binary.
_WORDS = {
    (0xD43E01A0).to_bytes(4, "little"): "universal",  # brk #0xf00d
    (0xD4200D20).to_bytes(4, "little"): "legacy",     # brk #0x69
    (0xD4200D00).to_bytes(4, "little"): "legacy",     # brk #0x68
}
#: A binary bigger than this isn't read (no app's executable is near it).
MAX_BINARY = 512 * 1024 * 1024
_SCAN_MEMORY = 64
_FRAMEWORK = re.compile(r"Frameworks/([^/]+)\.framework/([^/]+)")
_DYLIB = re.compile(r"(?:Frameworks/)?[^/]+\.dylib")
#: What a damaged archive raises from `zipfile` and `plistlib` (expat's
#: ExpatError for broken XML): the scan then has no answer, never a crash.
_UNREADABLE = (OSError, EOFError, NotImplementedError, RuntimeError, ValueError, zlib.error,
               zipfile.BadZipFile, plistlib.InvalidFileException, ExpatError)


def scan_binary(data: bytes) -> set[str]:
    """Which ways of asking for JIT a Mach-O's arm64 code holds. Only proves
    the instruction is there, not that it runs (spec §6.2)."""
    try:
        ranges = macho.text_ranges(io.BytesIO(data), len(data))
    except macho.MachOError:
        return set()
    seen: set[str] = set()
    for start, length in ranges:
        code = data[start:start + length]
        for word, kind in _WORDS.items():
            at = code.find(word)
            while at >= 0:
                if at % 4 == 0:
                    seen.add(kind)
                    break
                at = code.find(word, at + 1)
    return seen


def scan_ipa(path: Path) -> set[str]:
    """`scan_binary` over an IPA's main executable, frameworks and dylibs."""
    seen: set[str] = set()
    with zipfile.ZipFile(path) as z:
        names = set(z.namelist())
        app = next((n.split("/")[1] for n in sorted(names)
                    if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)), None)
        if app is None:
            return seen
        root = f"Payload/{app}/"
        info = plistlib.loads(z.read(root + "Info.plist"))
        executable = info.get("CFBundleExecutable") if isinstance(info, dict) else None
        wanted = [root + executable] if isinstance(executable, str) else []
        for name in sorted(names):
            rest = name[len(root):] if name.startswith(root) else ""
            framework = _FRAMEWORK.fullmatch(rest)
            if _DYLIB.fullmatch(rest) or (framework and framework.group(1) == framework.group(2)):
                wanted.append(name)
        for name in wanted:
            if name in names and z.getinfo(name).file_size <= MAX_BINARY:
                seen |= scan_binary(z.read(name))
    return seen


def protocol_seen(path: Path | None, cache: Path | None) -> str | None:
    """"universal", "legacy", "both" or "none" for the build at `path`,
    remembered by its path, size and time in `cache`; None with no build."""
    if path is None:
        return None
    try:
        info = path.stat()
    except OSError:
        return None
    key = f"{path}:{info.st_size}:{info.st_mtime_ns}"
    memory = data_dirs.read_small_json(cache) if cache is not None else None
    memory = memory if isinstance(memory, dict) else {}
    if isinstance(memory.get(key), str):
        return memory[key]
    try:
        seen = scan_ipa(path)
    except _UNREADABLE:
        return None
    word = "both" if {"universal", "legacy"} <= seen else (seen.pop() if seen else "none")
    if cache is not None:
        memory[key] = word
        kept = dict(list(memory.items())[-_SCAN_MEMORY:])
        # Only a memory: a folder that isn't there yet costs the next check a scan.
        with contextlib.suppress(OSError):
            data_dirs.private_write(json.dumps(kept).encode(), cache)
    return word


READ_SECONDS = 10.0
_HISTORY = "jit-history.json"
_SUMMARY_CHARS = 150


@dataclass
class DeviceFacts:
    """What one lockdown session (no tunnel, no mount) says about a device."""

    udid: str
    reachable: bool = False
    name: str | None = None
    ios_version: str | None = None
    product_type: str | None = None
    #: "usb", "network" (Wi-Fi only), or None when usbmuxd doesn't list it.
    connection: str | None = None
    developer_mode: bool | None = None
    ddi_mounted: bool | None = None
    #: SHA-256 of the mounted image's signature (`ddi.mounted_image`).
    ddi_signature: str | None = None
    #: The mounted image's version, as "651.32 (27B52)" (`ddi.mounted_image`).
    ddi_version: str | None = None
    #: Bundle id → InstallationProxy's attributes (`Path`, `Entitlements`).
    apps: dict[str, dict[str, Any]] = field(default_factory=dict)
    #: Every installed LiveContainer's bundle id.
    livecontainers: list[str] = field(default_factory=list)
    #: Why a device usbmuxd lists couldn't be read (an `UNREAD` key), or None.
    unread: str | None = None


#: Why a listed device couldn't be read, as the `reachable` row says it:
#: its detail, and what to do (release review J2).
UNREAD = {
    "locked": ("locked", "Unlock it, then try again."),
    "not-trusted": ("hasn't trusted this Mac", "Unlock it, and tap Trust if it asks."),
    "trust-denied": ("told not to trust this Mac",
                     "Unplug it and plug it back in, then tap Trust when it asks."),
    "trust-pending": ("still asking whether to trust this Mac", "Unlock it and tap Trust."),
    "slow": ("didn't answer in time", "Unlock it and keep it on the Home Screen, then try again."),
    "unreadable": ("no readable answer", "Unlock it, and tap Trust if it asks."),
}


def why_unread(e: BaseException) -> str:
    """An `UNREAD` key for what the lockdown read raised, by pymobiledevice3's
    class names (as `installer.connection_hint` reads them)."""
    name = type(e).__name__
    if isinstance(e, TimeoutError) or name in ("PhoneWentSilentError", "DeviceStoppedAnsweringError"):
        return "slow"
    if name == "PasswordRequiredError":
        return "locked"
    if name == "UserDeniedPairingError":
        return "trust-denied"
    if name == "PairingDialogResponsePendingError":
        return "trust-pending"
    if name in ("NotPairedError", "InvalidHostIDError") or "PairingError" in name:
        return "not-trusted"
    return "unreadable"


@dataclass(frozen=True)
class Target:
    """The app Open with JIT is for."""

    #: Graft's name for it; None for `--bundle-id` or `--livecontainer`.
    name: str | None
    #: What to call it in a sentence.
    display: str
    #: The bundle id it's installed under (Sideload); None for a LiveContainer guest.
    bundle_id: str | None
    #: "sideload", "livecontainer", or None for an app Graft didn't configure.
    delivery: str | None
    #: What its signing profile says (`developer_mode.needed`), or None.
    get_task_allow: bool | None = None
    #: The archive its device was last sent (`BuildLog.archive_of`), or None.
    archive: Path | None = None
    #: Its LiveContainer pin (`lc_bundle_id`).
    lc_pin: str | None = None


@dataclass(frozen=True)
class Row:
    key: str
    label: str
    ok: bool
    detail: str
    #: In the app's words: what `jit-check` carries. Never a flag.
    fix: str | None
    blocking: bool
    #: Terminal's, when it needs a command (never in the event).
    cli_fix: str | None = None


@dataclass
class JitCheck:
    facts: DeviceFacts
    target: Target | None
    checks: list[Row]
    txm: bool | None
    txm_source: str | None
    ddi_ours: bool
    protocol_seen: str | None
    get_task_allow: bool | None
    get_task_allow_source: str | None
    opened_before: bool
    lc_bundle_id: str | None = None
    lc_path: str | None = None
    #: When Graft set up the image that's its own (`ddi_ours`), from its
    #: record: UTC, ending in Z; None otherwise, or for a record without it.
    ddi_set_up_at: str | None = None

    @property
    def ready(self) -> bool:
        return self.facts.reachable and all(row.ok or not row.blocking for row in self.checks)

    @property
    def summary(self) -> str:
        if self.ready:
            return "Ready"
        row = next((r for r in self.checks if not r.ok and r.blocking), None)
        said = (f"{row.label}: {row.fix or row.detail}" if row
                else "Couldn't read the device: unlock it, and tap Trust if it asks")
        return said if len(said) <= _SUMMARY_CHARS else said[:_SUMMARY_CHARS - 1] + "…"

    def event(self) -> dict[str, Any]:
        """`jit-check`'s fields."""
        f, t = self.facts, self.target
        seen = self.protocol_seen
        tested = None if seen in (None, "none") else (
            PROTOCOL_TESTED["universal"] if seen == "universal" else True)
        return {
            "udid": f.udid or None, "device_name": f.name, "reachable": f.reachable,
            "ios_version": f.ios_version, "product_type": f.product_type,
            "connection": f.connection, "developer_mode": f.developer_mode,
            "ddi": None if f.ddi_mounted is None else ("mounted" if f.ddi_mounted else "not-mounted"),
            "ddi_persists": ddi.persists(f.ios_version) if f.reachable else None,
            "ddi_ours": self.ddi_ours, "ddi_set_up_at": self.ddi_set_up_at,
            "txm": self.txm, "txm_source": self.txm_source,
            "ios_untested": ios_untested(f.ios_version), "ready": self.ready,
            "summary": self.summary,
            "checks": [{"key": r.key, "label": r.label, "ok": r.ok, "detail": r.detail,
                        "fix": r.fix, "blocking": r.blocking} for r in self.checks],
            "app": None if t is None else {
                "name": t.name, "bundle_id": t.bundle_id, "delivery": t.delivery,
                "installed": None if not f.reachable or t.delivery == "livecontainer"
                or t.bundle_id is None else t.bundle_id in f.apps,
                "get_task_allow": self.get_task_allow,
                "get_task_allow_source": self.get_task_allow_source,
                "protocol_seen": seen, "protocol_tested": tested,
                "opened_before": self.opened_before, "lc_bundle_id": self.lc_bundle_id,
            },
        }


def _hint(key: str, **facts: object) -> str:
    return diagnose.describe(diagnose.rule(key), **facts)[1]


def check(
    f: DeviceFacts, t: Target | None, *, state_dir: Path, cache_dir: Path | None,
    team: str | None, free_account: bool,
) -> JitCheck:
    """Every check, in order, from what the device said: read-only."""
    from .. import developer_mode, lc_discovery
    from ..lc_runner import LiveContainerError

    words = {"device": f.name or "the iPhone or iPad", "app": t.display if t else "the app",
             "version": f.ios_version or "?", "udid": f.udid, "name": (t.name if t else None) or "app"}
    rows: list[Row] = []
    usb = f.connection == "usb"
    rows.append(Row("usb", "USB cable", usb,
                    {"usb": "connected with a USB cable", "network": "connected over Wi-Fi only"}.get(
                        f.connection or "", "not connected"),
                    None if usb else _hint("needs-usb", **words), True))
    txm, source = txm_for(f.ios_version, f.product_type)
    result = JitCheck(f, t, rows, txm, source, False, None, None, None, False)
    if not f.reachable:
        if f.connection is not None:  # listed, but its lockdown read failed: say why
            detail, fix = UNREAD.get(f.unread or "", UNREAD["unreadable"])
            rows.append(Row("reachable", "Unlocked and trusted", False, detail, fix, True))
        return result
    rows.append(Row("ios", "iOS 17.4 or later", ios_supported(f.ios_version),
                    f"iOS {f.ios_version or '?'}",
                    None if ios_supported(f.ios_version) else _hint("ios-too-old", **words), True))
    rows.append(Row("developer-mode", "Developer Mode", f.developer_mode is not False,
                    {True: "on", False: "off"}.get(f.developer_mode, "unknown"),
                    developer_mode.turn_on() if f.developer_mode is False else None,
                    f.developer_mode is False))
    gta, gta_source = (t.get_task_allow, "profile") if t and t.get_task_allow is not None else (None, None)
    if t is not None and t.delivery == "livecontainer":
        try:
            chosen, _others = lc_discovery.choose(f.livecontainers, pinned=t.lc_pin, team=team,
                                                  free_account=free_account)
            result.lc_bundle_id = chosen
            result.lc_path = f.apps.get(chosen, {}).get("Path")
            rows.append(Row("livecontainer", "LiveContainer", True, chosen, None, True))
            if gta is None:
                gta, gta_source = _entitled(f.apps.get(chosen, {}))
        except LiveContainerError as e:
            # `lc_discovery`'s hints name flags (`PIN_HINT`): Terminal's only.
            rows.append(Row("livecontainer", "LiveContainer", False, e.message, _lc_fix(e), True,
                            cli_fix=e.hint))
    elif t is not None and t.bundle_id is not None:
        installed = t.bundle_id in f.apps
        rows.append(Row("app-installed", f"{t.display} on this device", installed,
                        "installed" if installed else "not installed",
                        None if installed else _hint("app-not-installed", **words), True))
        if gta is None:
            gta, gta_source = _entitled(f.apps.get(t.bundle_id, {}))
    if t is not None:
        no_gta = "lc-no-get-task-allow" if t.delivery == "livecontainer" else "no-get-task-allow"
        rows.append(Row("get-task-allow", "Signed for debugging", gta is not False,
                        {True: "yes", False: "no"}.get(gta, "unknown until Graft attaches"),
                        _hint(no_gta, **words) if gta is False else None, gta is False))
    persists = ddi.persists(f.ios_version)
    rows.append(Row("ddi", "Developer disk image", True,
                    ("on this device " + ("until it restarts" if persists == "until-restart"
                                          else "until it's removed")) if f.ddi_mounted
                    else "not set up: Graft sets it up the first time", None, False))
    rows.append(Row("txm", "Apps must ask for JIT", True,
                    {True: "yes", False: "no"}.get(txm, "unknown: Graft waits for the app to ask"),
                    None, False))
    record = ddi.mounted_by_graft(state_dir, f.udid)
    if f.ddi_mounted is False and record is not None:
        ddi.forget_mount(state_dir, f.udid)  # it's gone (a restart): so is Graft's claim
        record = None
    result.ddi_ours = bool(f.ddi_mounted) and ddi.is_graft_s(
        record, signature=f.ddi_signature, version=f.ddi_version, ios_version=f.ios_version)
    if result.ddi_ours and record is not None and isinstance(record.get("set_up_at"), str):
        result.ddi_set_up_at = record["set_up_at"]
    result.get_task_allow, result.get_task_allow_source = gta, gta_source
    if t is not None:
        result.protocol_seen = protocol_seen(t.archive, cache_dir / "jit-scan.json" if cache_dir else None)
        result.opened_before = bool(t.name) and opened_before(state_dir, f.udid, t.name)
    return result


def _lc_fix(e: Exception) -> str:
    """A LiveContainer refusal, in the app's words."""
    if "no LiveContainer" in str(e):
        return "Set LiveContainer up on this device with the LiveContainer button on its page in Graft."
    return "Choose which LiveContainer to use in Edit App › LiveContainer."


def _entitled(attributes: dict[str, Any]) -> tuple[bool | None, str | None]:
    """What the device's own `Entitlements` attribute says, when it gives one."""
    entitlements = attributes.get("Entitlements")
    if isinstance(entitlements, dict) and isinstance(entitlements.get("get-task-allow"), bool):
        return entitlements["get-task-allow"], "device"
    return None, None


def opened_before(state_dir: Path, udid: str, app: str) -> bool:
    return records.read(state_dir / _HISTORY).get(udid, {}).get(app) is True


def remember_success(state_dir: Path, udid: str, app: str) -> None:
    """`app` asked for JIT on `udid` and was answered: a signal for the button."""
    records.update(state_dir / _HISTORY, udid, app, True)


def read_device(udid: str, bundle_ids: list[str], *, livecontainers: bool, pair: bool) -> DeviceFacts:
    """One lockdown session's answers, or a record that says it couldn't.

    `pair`: a `--jit` asks the person to tap Trust (`open_lockdown`); a
    `--jit-check` doesn't, and reads an untrusted device as unreachable.
    A device usbmuxd lists keeps its connection when the read fails, with
    why (`unread`): locked, not trusted, or too slow to answer is never "not
    on USB" (release review J2). Nothing half-read is kept: an app list that
    didn't come is unknown, never "not installed"."""
    from .. import device_session

    found = DeviceFacts(udid=udid)
    try:
        return device_session.run(_read(found, bundle_ids, livecontainers, pair))
    except Exception as e:
        listed = found.connection
        return DeviceFacts(udid=udid, connection=listed, unread=why_unread(e) if listed else None)


async def _read(found: DeviceFacts, bundle_ids: list[str], want_lc: bool, pair: bool) -> DeviceFacts:
    from pymobiledevice3 import usbmux
    from pymobiledevice3.lockdown import create_using_usbmux
    from pymobiledevice3.services.installation_proxy import InstallationProxyService
    from pymobiledevice3.services.mobile_image_mounter import PersonalizedImageMounter

    from .. import device_session, lc_discovery
    from ..device_info import _developer_mode, _values
    from ..devices import name_from_lockdown
    from . import link

    udid = found.udid
    listed = await asyncio.wait_for(usbmux.list_devices(), link.LIST_SECONDS)
    if any(d.is_usb and d.matches_udid(udid) for d in listed):
        found.connection = "usb"
    elif any(d.matches_udid(udid) for d in listed):
        found.connection = "network"
    else:
        return found
    if pair:
        lockdown = await device_session.open_lockdown(udid)
    else:
        lockdown = await asyncio.wait_for(create_using_usbmux(serial=udid, autopair=False), READ_SECONDS)
    async with device_session.closing_best_effort(lockdown, within=device_session.Teardown()):
        if getattr(lockdown, "paired", True) is False:
            # Unpaired, pymobiledevice3 still hands back a few values: not a read.
            found.unread = "not-trusted"
            return found
        values = _values(lockdown)
        found.reachable = True
        found.name = name_from_lockdown(lockdown, udid)
        found.ios_version = values.get("ProductVersion") if isinstance(values.get("ProductVersion"), str) else None
        found.product_type = values.get("ProductType") if isinstance(values.get("ProductType"), str) else None
        found.developer_mode = await _developer_mode(lockdown)
        wanted = list(bundle_ids)
        if want_lc:
            listing = await asyncio.wait_for(lc_discovery.installed_bundle_ids(lockdown), READ_SECONDS)
            found.livecontainers = [b for b in listing if lc_discovery.is_livecontainer_id(b)]
            wanted += found.livecontainers
        if wanted:
            proxy = InstallationProxyService(lockdown=lockdown)
            async with device_session.closing_best_effort(proxy):
                answer = await asyncio.wait_for(proxy.lookup({
                    "BundleIDs": wanted,
                    "ReturnAttributes": ["CFBundleIdentifier", "Path", "Entitlements"]}), READ_SECONDS)
            found.apps = {k: v for k, v in (answer or {}).items() if isinstance(v, dict)}
        with contextlib.suppress(Exception):  # TimeoutError included: unknown
            async with asyncio.timeout(READ_SECONDS), PersonalizedImageMounter(lockdown=lockdown) as mounter:
                found.ddi_mounted = await mounter.is_image_mounted("Personalized")
        if found.ddi_mounted:
            image = await ddi.mounted_image(lockdown, seconds=READ_SECONDS)
            found.ddi_signature, found.ddi_version = image.signature, image.version
    return found
