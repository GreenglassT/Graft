"""What Graft last saw of each device: `devices-seen.json` in the state folder.

Keyed by UDID, one small map of facts per device. A cache of what a device
said, not configuration: nothing in it changes what a command does to a
device, only what Graft can say about one that isn't answering right now.
That is the last Developer Mode reading (`developer_mode.status`), the name,
model and iOS version the device last gave (`name_of`, `label`), which name
it while it's unplugged, and the LiveContainer the last listing found
(`--devices`). `--update --plan --quick` reads them without opening a
session. Only devices Graft has a reason to name are kept: connected, the
default, or delivered to (`forget_others`, which `--devices` calls), so the
file can't grow without bound.

Every fact has one type (`FACTS`), and a reader drops anything else, so a
hand edit or another format reads as "not seen" rather than as an error. A
write that fails is suppressed: the next sighting writes again.

Each change is read and written under a lock (`data_dirs.locked`), as the
other state files are: two commands writing at once (the app's `--devices`
and `--device-info`, say) each read before the other wrote, and the second
write dropped the first one's fact. A writer held up past the lock's wait
drops its change, as a failed write does.
"""

from __future__ import annotations

import json
import os
import stat
from pathlib import Path
from typing import TYPE_CHECKING, Any

from . import data_dirs
from .data_dirs import private_write

if TYPE_CHECKING:
    from .devices import DeviceInfo

FILE = "devices-seen.json"
_FORMAT = 1
#: Far above any real bench's file: anything larger isn't one Graft wrote.
_MAX_BYTES = 256 * 1024

#: Every fact kept, and the one type it may have.
FACTS: dict[str, type] = {
    "developer_mode": bool,
    #: What the device last called itself, its model (`iPad13,16`) and its iOS
    #: version, from `--devices` and `--device-info`: how Graft names a device
    #: that isn't connected (spec §5b).
    "name": str,
    "model": str,
    "ios_version": str,
    # The LiveContainer a listing found on the device (`--devices`, a full
    # `--update` plan): what `--update --plan --quick` shows without asking
    # the phone (`update_readiness.QuickProbe`).
    "livecontainer_bundle_id": str,
    # The device's kind (`iphone`, `ipad`, `ipod`, `appletv`) and its OS
    # version, whichever OS it runs: what names an Apple TV (2.6), which
    # has no `ios_version`.
    "device_class": str,
    "os_version": str,
    # An Apple TV's (2.6): where it last answered over Wi-Fi, which Graft
    # tries before browsing for it (`appletv.locate`), and when (UTC, ISO
    # 8601). A cache: a TV whose row is gone is found by browsing.
    "address": str,
    "port": int,
    "last_seen": str,
    #: Its Wi-Fi MAC address (`DeviceInfo.wifi_mac`): which device a Wi-Fi
    #: device usbmux lists by its network service name is (`by_wifi_mac`).
    "wifi_mac": str,
}


def path(state_dir: Path) -> Path:
    return state_dir / FILE


def load(state_dir: Path) -> dict[str, dict[str, Any]]:
    """Every device remembered, by UDID, with only its well-typed facts."""
    raw = _read(path(state_dir))
    if raw is None:
        return {}
    try:
        data = json.loads(raw)
    except (ValueError, RecursionError):
        return {}
    if not isinstance(data, dict) or data.get("format") != _FORMAT:
        return {}
    devices = data.get("devices")
    if not isinstance(devices, dict):
        return {}
    found: dict[str, dict[str, Any]] = {}
    for udid, facts in devices.items():
        if not isinstance(udid, str) or not udid or not isinstance(facts, dict):
            continue
        kept = {k: v for k, v in facts.items() if k in FACTS and type(v) is FACTS[k]}
        if kept:
            found[udid] = kept
    return found


def seen(state_dir: Path, udid: str) -> dict[str, Any]:
    """`udid`'s facts, or `{}` when it was never seen."""
    return load(state_dir).get(udid, {})


def forget_others(state_dir: Path, keep: set[str]) -> None:
    """Forget every device not in `keep`, so the file holds only devices Graft
    has a reason to name (`cli._remember_devices` says which), matched
    whatever their case: a default typed into config.yaml in lowercase keeps
    the device usbmux spells in capitals. Nothing is written when nothing
    changes, and a write that fails is suppressed."""
    keeping = {udid.casefold() for udid in keep}
    try:
        with data_dirs.locked(path(state_dir)):
            devices = load(state_dir)
            kept = {udid: facts for udid, facts in devices.items() if udid.casefold() in keeping}
            if len(kept) == len(devices):
                return
            body = json.dumps({"format": _FORMAT, "devices": kept}, indent=2, sort_keys=True)
            private_write(body.encode(), path(state_dir))
    except OSError:
        pass


def seen_any_case(state_dir: Path, udid: str) -> list[dict[str, Any]]:
    """The facts of every remembered device whose UDID is `udid` whatever its
    case. UDIDs are kept as the device reports them (an older iPhone's is
    40 lowercase hex digits, a newer one's `00008xxx-…` in capitals), so a
    comparison that must not miss one asks this rather than `seen`."""
    wanted = udid.casefold()
    return [facts for found, facts in load(state_dir).items() if found.casefold() == wanted]


def forget(state_dir: Path, udid: str) -> None:
    """Forget everything remembered of `udid`, whatever its case (Forget
    This Apple TV). A write that fails is suppressed."""
    try:
        with data_dirs.locked(path(state_dir)):
            devices = load(state_dir)
            kept = {u: f for u, f in devices.items() if u.casefold() != udid.casefold()}
            if len(kept) == len(devices):
                return
            body = json.dumps({"format": _FORMAT, "devices": kept}, indent=2, sort_keys=True)
            private_write(body.encode(), path(state_dir))
    except OSError:
        pass


def name_of(state_dir: Path, udid: str) -> str | None:
    """What `udid` last called itself, or None when Graft was never told."""
    name = seen(state_dir, udid).get("name")
    return name if isinstance(name, str) and name.strip() else None


def label(state_dir: Path, udid: str) -> str:
    """What to call `udid` in a sentence: its last-known name, else its UDID."""
    return name_of(state_dir, udid) or udid


def listing_facts(device: DeviceInfo) -> dict[str, str]:
    """What a listing (`--devices`, or a full `--update` plan's look at the
    phone) learned about `device` worth keeping, without the stand-ins
    `devices._describe_device` puts in when the phone didn't say: its UDID for
    a name, "unknown" for the model and version. And the LiveContainer it
    found, for the daily `--update --plan --quick`, which opens no session of
    its own; none found keeps the last one."""
    facts = {
        "name": device.name if device.name and device.name != device.udid else None,
        "model": device.model if device.model and device.model != "unknown" else None,
        "ios_version": (
            device.ios_version if device.ios_version and device.ios_version != "unknown" else None
        ),
        "livecontainer_bundle_id": device.livecontainer_bundle_id,
        "wifi_mac": device.wifi_mac,
    }
    return {k: v for k, v in facts.items() if v}


def by_wifi_mac(state_dir: Path, mac: str) -> str | None:
    """The UDID of the one remembered device whose Wi-Fi MAC is `mac`, or
    None: none has it, or more than one does, which leaves no one answer."""
    found = [udid for udid, facts in load(state_dir).items() if facts.get("wifi_mac") == mac]
    return found[0] if len(found) == 1 else None


def known_udid(state_dir: Path, listed: str) -> str:
    """The UDID a usbmux serial stands for: the remembered device whose Wi-Fi
    MAC a network service name (`devices.service_name_mac`) carries, else
    `listed` as it is (a UDID, or a name no one device matches). Best effort,
    as names are: a state folder that can't be read leaves `listed`."""
    from .devices import service_name_mac

    mac = service_name_mac(listed)
    if mac is None:
        return listed
    try:
        return by_wifi_mac(state_dir, mac) or listed
    except Exception:
        return listed


def remember(state_dir: Path, udid: str, **facts: Any) -> None:
    """Merge `facts` into what is remembered of `udid`.

    A `None` fact is "no answer this time" and leaves the last one. Nothing
    is written when nothing changes. A name not in `FACTS` is a caller's
    mistake, and raises.
    """
    unknown = sorted(set(facts) - set(FACTS))
    if unknown:
        raise ValueError(f"devices_seen doesn't keep {', '.join(unknown)}")
    new = {k: v for k, v in facts.items() if v is not None and type(v) is FACTS[k]}
    if not udid or not new:
        return
    try:
        # `locked` makes the state folder first.
        with data_dirs.locked(path(state_dir)):
            devices = load(state_dir)
            entry = devices.get(udid, {})
            if all(entry.get(k) == v for k, v in new.items()):
                return
            devices[udid] = {**entry, **new}
            body = json.dumps({"format": _FORMAT, "devices": devices}, indent=2, sort_keys=True)
            private_write(body.encode(), path(state_dir))
    except OSError:
        pass


def _read(file: Path) -> bytes | None:
    """`file`'s bytes when it is a regular file, not a link, of at most
    `_MAX_BYTES`; else None. Non-blocking, so a FIFO there can't hang."""
    try:
        fd = os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size > _MAX_BYTES:
            return None
        data = os.read(fd, _MAX_BYTES + 1)
    except OSError:
        return None
    finally:
        os.close(fd)
    return data if len(data) <= _MAX_BYTES else None
