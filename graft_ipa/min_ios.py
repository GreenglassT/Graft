"""Whether a device's iOS is new enough for the build an app would install.

iOS won't install an app whose `MinimumOSVersion` is above its own version:
installd answers `DeviceOSVersionTooLow` ("Have 26.1; need 27.0"), and
before this Graft found out only then, after the download, the decrypt, the
injection and the signing, and showed installd's text with a staging path in
it. Only a Sideload install is checked (`applies`): LiveContainer never reads
the key, and PlayCover lowers it.

One answer for every caller, in one sentence (`too_old`):

- a build refuses before stage 3 (`refuse_if_below`, `cli._build_one`);
- `--update`'s plan blocks that device's install (`update_plan`), from the
  App Store's minimum for the version it would get, or the staged file's;
- an install installd refused anyway says the same (`from_installd`).

None, an iOS version or a minimum Graft can't read, is "don't know" and never
stops anything.

The device's iOS (`device_ios`): a build reads it now, in a session of its
own that never pairs and is bounded at each step (`read_ios_version`, in the
style of `device_info.check_developer_mode`), and remembers it; what
`devices-seen.json` last saw answers when that read can't, and for a plan,
whose full form has just listed the devices.

Edit App's Minimum iOS (`cyan.minimum_ios`) is a minimum like the others
(`effective_minimum`), and Re-install checks the archive it installs
(`refuse_if_archive_below`).
"""

from __future__ import annotations

import asyncio
import plistlib
import re
import zipfile
from collections.abc import Sequence
from pathlib import Path

from . import cyan_flags, devices_seen, zip_members
from .config import AppConfig, Config
from .errors import DeviceIOSTooOldError

#: The delivery installd checks the minimum for.
SIDELOAD = "sideload"

#: How long each step of the read may take: the session's opening, and its
#: close. `device_info.DEVELOPER_MODE_SECONDS`, for the same reason.
IOS_SECONDS = 10.0

#: The most of an Info.plist read (`capabilities.py` caps the same read).
PLIST_CAP = 4 * 1024 * 1024

#: A version as iOS and Info.plist write it: up to three whole numbers.
_VERSION = re.compile(r"[0-9]{1,4}(?:\.[0-9]{1,4}){0,2}", re.ASCII)

#: installd's refusal: `DeviceOSVersionTooLow`, with "Have X; need Y".
_INSTALLD = re.compile(r"Have ([0-9][0-9.]*); need ([0-9][0-9.]*)", re.ASCII)


def applies(app: AppConfig) -> bool:
    """Whether a build of `app` is refused below its minimum: Sideload only."""
    return app.delivery == SIDELOAD


def parse(version: object) -> tuple[int, int, int] | None:
    """`"17.0"` as `(17, 0, 0)`, or None for anything that isn't one."""
    if not isinstance(version, str) or not _VERSION.fullmatch(version.strip()):
        return None
    parts = [int(p) for p in version.strip().split(".")] + [0, 0]
    return parts[0], parts[1], parts[2]


def below(ios: str | None, minimum: str | None) -> bool | None:
    """Whether `ios` is older than `minimum`; None when either can't be read."""
    have, need = parse(ios), parse(minimum)
    if have is None or need is None:
        return None
    return have < need


def minimum_in_ipa(ipa: Path) -> str | None:
    """The app's `MinimumOSVersion`, read from the IPA in place, or None."""
    try:
        with zipfile.ZipFile(ipa) as zf:
            info = next(
                (i for i in zf.infolist()
                 if i.filename.startswith("Payload/") and i.filename.endswith(".app/Info.plist")
                 and i.filename.count("/") == 2),
                None,
            )
            if info is None or not zip_members.readable(info):
                return None
            # Read to one byte past the cap, whatever the archive says the
            # size is: the central directory's size is the file's own claim.
            with zf.open(info) as f:
                data = f.read(PLIST_CAP + 1)
            if len(data) > PLIST_CAP:
                return None
            plist = plistlib.loads(data)
    except Exception:
        return None
    value = plist.get("MinimumOSVersion") if isinstance(plist, dict) else None
    return value.strip() if parse(value) is not None else None


def cyan_minimum(extra_args: Sequence[str]) -> str | None:
    """The minimum `cyan.extra_args` sets with cyan's `-m`, the last one
    given in any spelling cyan takes (`cyan_flags.last_value`: `-m 15.0`,
    `-m=15.0`, `-m15.0`), or None. `minimum_unreadable` says whether it can
    be trusted."""
    found = cyan_flags.last_value(extra_args, "-m")
    return found if parse(found) is not None else None


def minimum_unreadable(extra_args: Sequence[str]) -> bool:
    """Whether `extra_args` may set the minimum in a way Graft can't read: a
    `-m` whose value isn't a version (or has none), a .cyan file (`-z`,
    `--cyan`), or a plist merged into Info.plist (`-l`). The minimum is then
    unknown, which never refuses, and the IPA's own value isn't it either."""
    if cyan_flags.given(extra_args, "-z", "-l"):
        return True
    return any(parse(v) is None for v in cyan_flags.values(extra_args, "-m"))


#: Where an effective minimum comes from (`_effective`).
FROM_EXTRA_ARGS, FROM_EDIT_APP, FROM_IPA = "extra_args", "edit_app", "ipa"


def _effective(ipa: Path, app: AppConfig) -> tuple[str | None, str]:
    """`effective_minimum`, and where it comes from: a `-m` in
    `cyan.extra_args`, Edit App's Minimum iOS, or the IPA itself."""
    extra = app.cyan.extra_args
    if minimum_unreadable(extra):
        return None, FROM_EXTRA_ARGS
    # cyan takes the last `-m`, and `extra_args` follow Graft's own flags; a
    # build with both is refused before cyan (`_refuse_extra_args_overlap`).
    found = cyan_minimum(extra)
    if found is not None:
        return found, FROM_EXTRA_ARGS
    if parse(app.cyan.minimum_ios) is not None:
        return app.cyan.minimum_ios.strip(), FROM_EDIT_APP
    return minimum_in_ipa(ipa), FROM_IPA


def effective_minimum(ipa: Path, app: AppConfig) -> str | None:
    """The minimum a build of `app` from `ipa` will say: what
    `cyan.extra_args` sets, else Edit App's Minimum iOS, else the IPA's own;
    None when `extra_args` makes it unknowable (`minimum_unreadable`)."""
    return _effective(ipa, app)[0]


def configured_minimum(app: AppConfig, listed: str | None) -> str | None:
    """`effective_minimum` for an IPA not downloaded yet, whose own minimum
    is `listed` (the App Store's, for the version it would get)."""
    extra = app.cyan.extra_args
    if minimum_unreadable(extra):
        return None
    for value in (cyan_minimum(extra), app.cyan.minimum_ios, listed):
        if parse(value) is not None:
            assert value is not None
            return value.strip()
    return None


def read_ios_version(udid: str) -> str | None:
    """`udid`'s iOS version, read now in a session of its own, or None.

    `autopair=False`: a device that hasn't trusted this Mac answers None
    rather than holding the build on a Trust prompt; the install pairs it,
    as it always has. The opening and the close are each bounded, and the
    whole runs under `device_session.run`, so a Stop lands at the await it
    is in.
    """
    from . import device_session

    try:
        return device_session.run(_read_ios_version_async(udid))
    except Exception:
        return None


async def _read_ios_version_async(udid: str) -> str | None:
    from pymobiledevice3.lockdown import create_using_usbmux

    from .device_session import Teardown, closing_best_effort

    lockdown = await asyncio.wait_for(
        create_using_usbmux(serial=udid, autopair=False), IOS_SECONDS
    )
    async with closing_best_effort(lockdown, within=Teardown(IOS_SECONDS)):
        # From the session's values, read as it opened: not
        # `product_version`, which says "1.0" for a device that didn't answer.
        values = getattr(lockdown, "all_values", None)
        version = values.get("ProductVersion") if isinstance(values, dict) else None
        return version if parse(version) is not None else None


def device_ios(state_dir: Path, udid: str, *, live: bool) -> str | None:
    """`udid`'s iOS version: read now (`live`) and remembered, else the last
    one `devices-seen.json` has; None when neither says."""
    if live:
        version = read_ios_version(udid)
        if version is not None:
            devices_seen.remember(state_dir, udid, ios_version=version)
            return version
    remembered = devices_seen.seen(state_dir, udid).get("ios_version")
    return remembered if parse(remembered) is not None else None


def app_label(app: AppConfig) -> str:
    """What the sentence calls the app: its display name, else its name."""
    return app.cyan.display_name or app.name


def too_old(app: str, minimum: str, device: str, ios: str, *, os_name: str = "iOS") -> str:
    """The one sentence: "Example needs iOS 17.0; iPad mini has iOS 16.7.".
    `os_name` is "tvOS" for an Apple TV app (2.6)."""
    return f"{app} needs {os_name} {minimum}; {device} has {os_name} {ios}."


def refuse_tv_if_below(
    cfg: Config, app: AppConfig, ipa: Path, *, tv_os: str | None, device: str,
) -> None:
    """`refuse_if_below` for an Apple TV app (2.6): the app's minimum tvOS,
    from the IPA or Edit App's Minimum OS, against the tvOS the TV said over
    its tunnel (`tv_os`). Anything unknown passes."""
    if not applies(app):
        return
    minimum, _source = _effective(ipa, app)
    if minimum is None or below(tv_os, minimum) is not True:
        return
    assert tv_os is not None
    advice = (f"update the Apple TV to tvOS {minimum} or later (Settings › System › Software "
              "Updates), or use an IPA of an older version of the app that its tvOS runs")
    raise DeviceIOSTooOldError(too_old(app_label(app), minimum, device, tv_os, os_name="tvOS"),
                               hint=advice, cli_hint=advice)


def hint(minimum: str) -> str:
    return (
        f"update the device to iOS {minimum} or later, or hold the app at an older version "
        "that its iOS can run (Get an older version… on the app's page)"
    )


def stop_hints(app: AppConfig, minimum: str, *, archive: bool,
               source: str = FROM_IPA) -> tuple[str, str]:
    """The app's hint and Terminal's for a stop before a build or a
    Re-install (spec §9.6): every way out, whatever set the minimum. A lower
    minimum lets iOS install the app, which may not run there (spec, risk 5).
    Re-install's archive was built with its minimum, so a new build changes it."""
    import shlex

    update = f"update the device to iOS {minimum} or later"
    name = shlex.quote(app.name)
    if source == FROM_EXTRA_ARGS:
        # A `-m` there wins over Minimum iOS and any version's own, and a save
        # of Minimum iOS beside it is refused: it's the one to change.
        return (f"lower or remove the -m in the app's extra cyan options (config.yaml), or {update}",
                f"lower or remove -m in the app's cyan.extra_args in config.yaml, or {update}")
    lower_app = "a lower Minimum iOS in Edit App › Advanced (the app may not run on an older iOS)"
    lower_cli = (f"a lower minimum (graft --set-app-options --app {name} --minimum-ios <version>; "
                 "the app may not run on an older iOS)")
    older_app = "an older version its iOS can run (Get an older version… on the app's page)"
    older_cli = f"an older version its iOS can run (graft --appstore-versions --app {name})"
    if archive:
        return (f"build it again with {lower_app} or from {older_app}, or {update}",
                f"build it again with {lower_cli} or from {older_cli}, or {update}")
    return (f"set {lower_app}, {update}, or hold the app at {older_app}",
            f"set {lower_cli}, {update}, or hold the app at {older_cli}")


def refuse_if_below(
    cfg: Config, app: AppConfig, ipa: Path, udid: str, *, device: str | None = None,
    live: bool = True,
) -> None:
    """Raise `DeviceIOSTooOldError` when a Sideload build of `app` from `ipa`
    needs a newer iOS than `udid` has. Anything unknown passes. `device` is
    what to call it, else its last-known name, else its UDID."""
    if not applies(app):
        return
    minimum, source = _effective(ipa, app)
    if minimum is not None:
        _refuse(cfg, app, minimum, udid, device=device, live=live, archive=False, source=source)


def refuse_if_archive_below(
    cfg: Config, app: AppConfig, archive: Path, udid: str, *, device: str | None = None,
) -> None:
    """`refuse_if_below` for a build already made (Re-install's archive):
    its own `MinimumOSVersion` is the minimum, whatever gave it that one."""
    if not applies(app):
        return
    minimum = minimum_in_ipa(archive)
    if minimum is not None:
        _refuse(cfg, app, minimum, udid, device=device, live=True, archive=True)


def _refuse(
    cfg: Config, app: AppConfig, minimum: str, udid: str, *, device: str | None, live: bool,
    archive: bool, source: str = FROM_IPA,
) -> None:
    ios = device_ios(cfg.state_dir, udid, live=live)
    if below(ios, minimum) is not True:
        return
    assert ios is not None
    shown = device or devices_seen.label(cfg.state_dir, udid)
    for_app, for_terminal = stop_hints(app, minimum, archive=archive, source=source)
    raise DeviceIOSTooOldError(too_old(app_label(app), minimum, shown, ios), hint=for_app,
                               cli_hint=for_terminal)


def from_installd(output: str) -> tuple[str, str] | None:
    """installd's `DeviceOSVersionTooLow` in `output`, as (the device's iOS,
    the app's minimum), or None when that isn't what it says."""
    if "DeviceOSVersionTooLow" not in output:
        return None
    found = _INSTALLD.search(output)
    if found is None:
        return None
    have, need = found.group(1).rstrip("."), found.group(2).rstrip(".")
    if parse(have) is None or parse(need) is None:
        return None
    return have, need
