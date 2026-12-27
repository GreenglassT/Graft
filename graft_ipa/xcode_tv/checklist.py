"""The setup checklist for an Apple TV signed through the person's own Xcode.

Six rows, in order, which can be done top to bottom: no row waits on a row
below it. Each is a read: nothing here installs, signs, runs Xcode's
first-launch setup or changes `xcode-select`. A row that needs an earlier
one that failed is not read: it waits (`waiting`), still says what to do
(`fix`), and has no action, which the earlier row has.
"""

from __future__ import annotations

import shutil
import subprocess
import tempfile
from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from dataclasses import dataclass, field
from pathlib import Path

from ..config import Config
from .run import Runner
from .teams import free_team_ids, xcode_teams
from .xcode import XcodeCopy, _version, choose_xcode, find_xcodes, first_launch_ok
from .xcode_devices import TVList, XcodeTV, same_udid, tv_has_app, xcode_tvs

# The TV paired in Graft comes before Xcode's pairing: Graft checks Xcode's
# pairing for that TV (spec §5.2, amended 2026-12-18).
LABELS = {
    "xcode": "Xcode installed",
    "first-launch": "Xcode opened once",
    "apple-id": "A free Apple ID in Xcode",
    "tv-in-graft": "The Apple TV paired in Graft",
    "tv-in-xcode": "The Apple TV paired in Xcode",
    "tvos-supported": "Xcode supports this tvOS",
}
FIX_GET_XCODE = "Install Xcode from the App Store."
FIX_OPEN_XCODE = "Open Xcode once and finish its setup."
FIX_ADD_ID = "In Xcode, open Settings › Apple Accounts and add your Apple ID."
FIX_CHOOSE_ID = "Choose which free Apple ID to use."
FIX_PAIR_26 = "Xcode makes the free profile over its own pairing. In Xcode, pair the Apple TV in the devices window."
FIX_PAIR_27 = ("Xcode makes the free profile over its own pairing. In Xcode, choose Product › Destination › "
               "Manage Devices…, select the Apple TV and click Pair. On the TV, open Settings › Remotes and "
               "Devices › Remote App and Devices.")
FIX_LIST_FAILED = "Graft couldn't read Xcode's device list. Try again."
FIX_UPDATE_XCODE = "Update Xcode to use this Apple TV."
FIX_DEFAULT_TV = "Choose a Default Apple TV in Settings › Apple TV."
FIX_ADD_TV = "Graft installs apps over its own pairing. Choose Add Apple TV… in Settings › Apple TV."
#: The tvos-supported row while it waits, whichever row above it waits on:
#: Xcode, its first launch, or the Apple TV paired in Graft (or the Default
#: Apple TV among several). The TV may well be paired already.
FIX_TVOS_WAITS = "Checked once the rows above are done."


@dataclass(frozen=True)
class Row:
    key: str
    ok: bool
    label: str
    fix: str | None
    action: str | None
    #: Not checked yet, because a row above it can't pass. Never ok, and
    #: never with an action; `fix` still says what to do.
    waiting: bool = False


@dataclass(frozen=True)
class Checklist:
    rows: list[Row]
    ready: bool
    xcode: XcodeCopy | None
    team_id: str | None
    free_teams: list[str] = field(default_factory=list)


def make_runner() -> Runner:
    """The one place the CLI gets its Runner; tests replace it with a fake."""
    return Runner()


@contextmanager
def workdir(cfg: Config) -> Iterator[Path]:
    """A folder of one run's own under Graft's cache (`<cache>/xcode-tv`),
    for the checklist's and the stub's files, removed afterward whatever
    happens."""
    scratch = cfg.cache_dir / "xcode-tv"
    scratch.mkdir(parents=True, exist_ok=True)
    folder = Path(tempfile.mkdtemp(dir=scratch))
    try:
        yield folder
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def _row(key: str, ok: bool, fix: str | None = None, action: str | None = None) -> Row:
    return Row(key, ok, LABELS[key], None if ok else fix, None if ok else action)


def _wait(key: str, fix: str) -> Row:
    """A row a row above it keeps from being checked: what to do, no action."""
    return Row(key, False, LABELS[key], fix, None, waiting=True)


def _first_launch(copy: XcodeCopy, runner: Runner) -> bool:
    try:
        return first_launch_ok(copy, runner)
    except (OSError, subprocess.SubprocessError):
        return False


def _graft_tv(cfg: Config, tv_udid: str | None) -> tuple[str | None, tuple[int, ...], str | None, str | None]:
    """The Apple TV a build would go to (`installer.resolve_tv`: `--device`,
    then the default, then the only one paired), as (udid, its tvOS in Graft's
    record, the tv-in-graft row's fix, that row's action). No udid means
    there's no TV to check further."""
    from .. import installer
    from ..errors import InstallError, SeveralDevicesError

    try:
        target = installer.resolve_tv(cfg, tv_udid)
    except SeveralDevicesError:
        return None, (), FIX_DEFAULT_TV, None
    except InstallError:
        return None, (), FIX_ADD_TV, "add-apple-tv"
    return target.udid, _graft_os(cfg, target.udid), None, None


def _graft_os(cfg: Config, udid: str) -> tuple[int, ...]:
    """The tvOS Graft's own record has for the paired Apple TV `udid`, or ()."""
    from ..appletv import listing

    record = next((t for t in listing.paired_tvs(cfg.state_dir, probe=False) if same_udid(t.udid, udid)), None)
    return _version(record.os_version) if record and record.os_version else ()


def select_copy(copies: list[XcodeCopy], runner: Runner, workdir: Path, target: str | None,
                graft_os: tuple[int, ...]) -> tuple[XcodeCopy | None, bool, TVList]:
    """The Xcode the Apple TV path uses, as (copy, whether its first-launch
    setup is done, the TVs its devicectl lists): the newest usable copy, then,
    once its device list gives the TV's tvOS (else Graft's record, `graft_os`),
    the newest whose SDK covers that. The checklist and the check that an app
    is still on the TV (`installed_on_tv`) both ask this one, so they ask the
    Xcode that signs. Xcode's device list is read only for a `target`."""
    def tv_os_in(tvs: list[XcodeTV]) -> tuple[int, ...] | None:
        """The target's tvOS: Xcode's listing, else Graft's record."""
        tv = next((t for t in tvs if same_udid(t.udid, target)), None)
        return (tv.os_version if tv and tv.os_version else None) or graft_os or None

    copy = (choose_xcode(copies, None) or copies[0]) if copies else None

    # Xcode's device list is read only for a TV paired in Graft: with none,
    # the tv-in-xcode and tvos-supported rows wait on the tv-in-graft row,
    # and devicectl has nothing to find.
    def listed() -> TVList:
        return xcode_tvs(copy, runner, workdir) if target is not None else TVList([])

    first_ok = False
    found = TVList([])
    if copy is not None:
        first_ok = _first_launch(copy, runner)
        if first_ok:
            found = listed()
            better = choose_xcode(copies, tv_os_in(found.tvs))
            if better is not None and better != copy:
                copy = better
                first_ok = _first_launch(copy, runner)
                found = listed() if first_ok else TVList([])
    return copy, first_ok, found


def installed_on_tv(cfg: Config, udid: str, bundle_ids: Sequence[str], *,
                    runner: Runner | None = None) -> bool | None:
    """Whether the paired Apple TV `udid` has the app under any of
    `bundle_ids`, asked of the Xcode that signs (`select_copy`): True when it
    has one, False when Xcode's device tool answered for each and it has
    none, None when it couldn't tell (no usable Xcode, setup not done, the TV
    not listed as paired, or the tool failed). It only reads.

    `bundle_ids` are the IDs the app can be on the TV as, as the free path
    signs them (`sign.renamed_ids`): the archive's own, and after a switch to
    another free team, that ID with the new team's suffix, which a re-sign
    installs as a second app. Xcode's device list is read once; the device
    tool is asked for each ID in turn, and the first that's there, or that it
    can't tell, is the answer. The UDID asked is the one Xcode's device list
    spells for the TV, which may differ in case from Graft's. The scratch
    folder is a run's own (`workdir`)."""
    runner = runner or make_runner()
    copies = find_xcodes(runner)
    if not copies:
        return None
    with workdir(cfg) as work:
        copy, first_ok, found = select_copy(copies, runner, work, udid, _graft_os(cfg, udid))
        if copy is None or not first_ok:
            return None
        tv = next((t for t in found.tvs if t.paired and same_udid(t.udid, udid)), None)
        if tv is None:
            return None
        for bundle_id in dict.fromkeys(bundle_ids):
            has = tv_has_app(copy, runner, work, udid=tv.udid, bundle_id=bundle_id)
            if has is not False:
                return has
        return False


def run_checklist(cfg: Config, tv_udid: str | None, *, runner: Runner, workdir: Path) -> Checklist:
    target, graft_os, graft_fix, graft_action = _graft_tv(cfg, tv_udid)

    def tv_os_in(tvs: list[XcodeTV]) -> tuple[int, ...] | None:
        """The target's tvOS: Xcode's listing, else Graft's record."""
        tv = next((t for t in tvs if same_udid(t.udid, target)), None)
        return (tv.os_version if tv and tv.os_version else None) or graft_os or None

    copies = find_xcodes(runner)
    copy, first_ok, found = select_copy(copies, runner, workdir, target, graft_os)
    tvs = found.tvs

    # The free teams Xcode knows, read once Xcode is there. A configured team
    # is used only when Xcode lists it: never another Apple ID's in its place,
    # which a build would register the TV to. Xcode's only free team stands
    # in only when none is configured.
    teams = free_team_ids(xcode_teams(runner)) if copy is not None else []
    chosen = cfg.xcode_tv.team_id if cfg.xcode_tv is not None else None
    if chosen is not None:
        team_id = chosen if chosen in teams else None
    else:
        team_id = teams[0] if len(teams) == 1 else None
    if teams:
        apple_id = _row("apple-id", team_id is not None, FIX_CHOOSE_ID, "choose-team")
    else:
        apple_id = _row("apple-id", False, FIX_ADD_ID, "open-xcode")

    rows = [_row("xcode", bool(copies), FIX_GET_XCODE, "get-xcode")]
    if copy is None:
        rows += [_wait("first-launch", FIX_OPEN_XCODE), _wait("apple-id", FIX_ADD_ID)]
    else:
        rows += [_row("first-launch", first_ok, FIX_OPEN_XCODE, "open-xcode"), apple_id]
    rows.append(_row("tv-in-graft", target is not None, graft_fix, graft_action))
    # With no Xcode yet, the App Store's, the newest: its pairing words.
    pair = FIX_PAIR_27 if copy is None or copy.version >= (27,) else FIX_PAIR_26
    if copy is None or not first_ok or target is None:
        rows += [_wait("tv-in-xcode", pair), _wait("tvos-supported", FIX_TVOS_WAITS)]
    else:
        paired = any(t.paired and same_udid(t.udid, target) for t in tvs)
        if found.reason:
            # devicectl timed out or failed: that says nothing about the
            # pairing, so the row doesn't ask for one. Its own words aren't
            # shown; its command line names a file under the home folder.
            rows.append(_row("tv-in-xcode", False, FIX_LIST_FAILED))
        else:
            rows.append(_row("tv-in-xcode", paired, pair, "open-xcode"))
        rows.append(_row("tvos-supported", choose_xcode([copy], tv_os_in(tvs)) is not None,
                         FIX_UPDATE_XCODE, "get-xcode"))
    return Checklist(rows, all(r.ok for r in rows), copy, team_id, teams)
