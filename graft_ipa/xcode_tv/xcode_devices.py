"""The Apple TVs paired in Xcode, from `devicectl list devices`, and whether
one still has an app (`devicectl device info apps`)."""

from __future__ import annotations

import json
import os
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any, NamedTuple

from .run import Runner
from .xcode import COREDEVICE_PLIST, XcodeCopy, _version, coredevice_matches, xcode_env

SETUP_REASON = "Open Xcode once and finish its setup."


@dataclass(frozen=True)
class XcodeTV:
    udid: str
    paired: bool
    os_version: tuple[int, ...] | None


class TVList(NamedTuple):
    """`xcode_tvs`' answer: the TVs found, and why there are none when the
    lookup failed (the first line of devicectl's stderr, or a fixed sentence).
    `reason` is "" when devicectl ran and its output was read."""
    tvs: list[XcodeTV]
    reason: str = ""


def _first_line(text: str, fallback: str) -> str:
    for line in text.splitlines():
        if line.strip():
            return line.strip()
    return fallback


def _field(dev: dict[str, Any], new: tuple[str, str], old: tuple[str, str]) -> Any:
    """One value of a device entry: at `properties.<new>`, the shape Xcode
    27.1 names as the replacement (R3), else at the deprecated `<old>`
    (`hardwareProperties`, `connectionProperties`, `deviceProperties`), or
    None."""
    for section, key in ((dev.get("properties"), new), (dev, old)):
        for part in key:
            section = section.get(part) if isinstance(section, dict) else None
        if section is not None:
            return section
    return None


def _os_version(raw: Any) -> tuple[int, ...] | None:
    """A tvOS version as devicectl gives it: a string ("26.1"), or in the
    `properties` shape an object with `stringValue` (else `components`).
    None when there's none that reads."""
    if isinstance(raw, dict):
        parts = raw.get("components")
        raw = raw.get("stringValue")
        if raw is None and isinstance(parts, list) and parts and all(isinstance(p, int) for p in parts):
            return tuple(parts)
    if not isinstance(raw, str):
        return None
    return _version(raw) or None


def _tv(dev: Any) -> XcodeTV | None:
    """The Apple TV one device entry is, or None: another platform, or an
    entry that doesn't read (it's left out, not the whole list)."""
    if not isinstance(dev, dict):
        return None
    platform = _field(dev, ("hardware", "platform"), ("hardwareProperties", "platform"))
    udid = _field(dev, ("hardware", "udid"), ("hardwareProperties", "udid"))
    if platform != "tvOS" or not isinstance(udid, str) or not udid:
        return None
    paired = _field(dev, ("connection", "pairingState"), ("connectionProperties", "pairingState")) == "paired"
    version = _field(dev, ("software", "osVersionNumber"), ("deviceProperties", "osVersionNumber"))
    return XcodeTV(udid, paired, _os_version(version))


def _tvs(data: Any) -> list[XcodeTV]:
    devices = data["result"]["devices"]
    if not isinstance(devices, list):
        raise TypeError("devicectl's devices aren't a list")
    return [tv for tv in map(_tv, devices) if tv is not None]


def same_udid(a: str | None, b: str | None) -> bool:
    """Whether two UDIDs are one device, whatever their case: as the build
    (`build.sign_for_tv`) and the registry compare them."""
    return a is not None and b is not None and a.casefold() == b.casefold()


def _devicectl_json(copy: XcodeCopy, runner: Runner, workdir: Path, args: list[str], *,
                    unreadable: str = "Couldn't read Xcode's device tool's answer.",
                    coredevice_plist: Path = COREDEVICE_PLIST) -> tuple[Any | None, str]:
    """Run `copy`'s `devicectl <args>` with `--json-output` to a file of its
    own under `workdir`, removed afterward, and read it: (the parsed JSON, "")
    or (None, why). `why` is the first line of devicectl's stderr or a fixed
    sentence (`unreadable` for a file that doesn't read); `SETUP_REASON` when its
    launcher would start Xcode's first-launch setup, in which case devicectl
    isn't run."""
    if not coredevice_matches(copy, coredevice_plist=coredevice_plist):
        return None, SETUP_REASON
    workdir.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(suffix=".json", prefix="devicectl-", dir=workdir)
    out = Path(name)
    try:
        os.close(fd)
        try:
            done = runner.run([str(copy.devicectl), *args, "--json-output", str(out)],
                              env=xcode_env(copy), timeout=60)
        except (OSError, subprocess.SubprocessError) as exc:
            return None, _first_line(str(exc), "Couldn't run Xcode's device tool.")
        if done.returncode != 0:
            return None, _first_line(done.stderr or "", "Xcode's device tool failed.")
        try:
            parsed = json.loads(out.read_text("utf-8"))
        except (OSError, ValueError):
            return None, unreadable
        # devicectl's answer is an object; a bare `null`, a list or a number is no answer.
        return (parsed, "") if isinstance(parsed, dict) else (None, unreadable)
    finally:
        out.unlink(missing_ok=True)


def xcode_tvs(copy: XcodeCopy, runner: Runner, workdir: Path, *,
              coredevice_plist: Path = COREDEVICE_PLIST) -> TVList:
    """The Apple TVs `copy`'s devicectl lists, as a `TVList`. devicectl isn't
    run when its launcher would start Xcode's first-launch setup."""
    data, why = _devicectl_json(copy, runner, workdir, ["list", "devices"],
                                unreadable="Couldn't read Xcode's device list.", coredevice_plist=coredevice_plist)
    if data is None:
        return TVList([], why)
    try:
        return TVList(_tvs(data))
    except (KeyError, TypeError, AttributeError):
        return TVList([], "Couldn't read Xcode's device list.")


def _lists(data: Any, bundle_id: str) -> bool:
    """Whether devicectl's `device info apps` answer lists `bundle_id`
    (whatever its case) among `result.apps[].bundleIdentifier`. Raises
    (KeyError, TypeError) for an answer without that list."""
    apps = data["result"]["apps"]
    if not isinstance(apps, list):
        raise TypeError("devicectl's apps aren't a list")
    wanted = bundle_id.casefold()
    return any(isinstance(app, dict) and isinstance(app.get("bundleIdentifier"), str)
               and app["bundleIdentifier"].casefold() == wanted for app in apps)


def tv_has_app(copy: XcodeCopy, runner: Runner, workdir: Path, *, udid: str, bundle_id: str,
               coredevice_plist: Path = COREDEVICE_PLIST) -> bool | None:
    """Whether the Apple TV `udid` (spelled as Xcode's device list spells it)
    has the app `bundle_id`, from `copy`'s `devicectl device info apps`: True
    when devicectl lists it, False when devicectl answered and doesn't, None
    when it couldn't tell (its launcher would start Xcode's first-launch
    setup, so it isn't run; it couldn't run, failed or timed out; or its
    answer doesn't read). It only reads: nothing is installed or removed."""
    data, _ = _devicectl_json(copy, runner, workdir,
                              ["device", "info", "apps", "--device", udid, "--bundle-id", bundle_id],
                              coredevice_plist=coredevice_plist)
    if data is None:
        return None
    try:
        return _lists(data, bundle_id)
    except (KeyError, TypeError, AttributeError):
        return None
