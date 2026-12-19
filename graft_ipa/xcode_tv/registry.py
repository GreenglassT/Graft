"""The App IDs and profiles Graft has seen Xcode make for a free team.

A free Apple ID's team may make only 10 App IDs in any 7 days, and each
lasts those 7 days. Xcode makes one the first time it builds the stub for a
bundle ID that week (`stub.stub_profile`), so a build that needs more than
are left would fail partway. These read and write the two tables
`build_log.SCHEMA` declares for it, `xcode_app_ids` and `xcode_profiles`.

Only what Graft saw is counted: an App ID Xcode made for another project
isn't here. So the count can be low, never high, and when Xcode itself says
the week's are used, `stub` names the date from here as the latest one
frees up. Only a profile read and kept is recorded (`record_profile`, after
`stub_profile` returns): a failed run records nothing.
"""

from __future__ import annotations

import json
import sqlite3
from collections.abc import Iterator
from contextlib import closing, contextmanager
from datetime import UTC, datetime, timedelta
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from ..build_log import BuildLog
    from ..config import Config
    from .stub import ProfileInfo

#: How many App IDs a free team may make in `WEEK`.
WEEKLY_LIMIT = 10
#: How long an App ID counts against the limit, and lasts.
WEEK = timedelta(days=7)


@contextmanager
def _connect(log: BuildLog) -> Iterator[sqlite3.Connection]:
    """The log's database, whose tables `BuildLog` made as it opened."""
    with closing(sqlite3.connect(log.db_path)) as conn:
        yield conn
        conn.commit()


def _utc(when: datetime) -> datetime:
    """`when` as an aware UTC time; a naive one is taken to be UTC."""
    return when.replace(tzinfo=UTC) if when.tzinfo is None else when.astimezone(UTC)


def _stamp(when: datetime) -> str:
    return _utc(when).isoformat(timespec="microseconds")


def _read(text: object) -> datetime | None:
    try:
        return _utc(datetime.fromisoformat(str(text)))
    except ValueError:
        return None


def _this_week(log: BuildLog, team_id: str, now: datetime) -> dict[str, datetime]:
    """Each App ID the team made in the 7 days before `now`, with when Graft
    first saw it. One seen exactly 7 days ago has freed up."""
    start = _utc(now) - WEEK
    with _connect(log) as conn:
        rows = conn.execute("SELECT app_id, first_seen FROM xcode_app_ids WHERE team_id = ?",
                            (team_id,)).fetchall()
    week: dict[str, datetime] = {}
    for app_id, first_seen in rows:
        seen = _read(first_seen)
        if seen is not None and seen > start:
            week[app_id] = seen
    return week


def new_app_ids(log: BuildLog, team_id: str, bundle_ids: list[str], now: datetime) -> list[str]:
    """The bundle IDs Xcode would make new App IDs for: those the team hasn't
    had in the 7 days before `now`, once each, in the order given."""
    week = _this_week(log, team_id, now)
    new: list[str] = []
    for bundle_id in bundle_ids:
        if bundle_id not in week and bundle_id not in new:
            new.append(bundle_id)
    return new


def weekly_room(log: BuildLog, team_id: str, now: datetime) -> tuple[int, datetime | None]:
    """How many App IDs the team can still make this week, and when the
    oldest one it made frees up (None when it made none this week)."""
    week = _this_week(log, team_id, now)
    oldest = min(week.values(), default=None)
    return max(0, WEEKLY_LIMIT - len(week)), (oldest + WEEK if oldest is not None else None)


def record_profile(log: BuildLog, info: ProfileInfo, now: datetime) -> None:
    """Note a profile Xcode made and Graft kept, and its App ID. An App ID
    already seen this week keeps the week it started; one last seen 7 or
    more days ago was made again, so its week starts `now`."""
    stamp = _stamp(now)
    with _connect(log) as conn:
        conn.execute(
            "INSERT INTO xcode_profiles (team_id, bundle_id, expires, devices, seen_at) VALUES (?, ?, ?, ?, ?)",
            (info.team_id, info.bundle_id, _stamp(info.expires), json.dumps(list(info.devices)), stamp))
        row = conn.execute("SELECT first_seen FROM xcode_app_ids WHERE team_id = ? AND app_id = ?",
                           (info.team_id, info.bundle_id)).fetchone()
        if row is None:
            conn.execute("INSERT INTO xcode_app_ids (team_id, app_id, first_seen) VALUES (?, ?, ?)",
                         (info.team_id, info.bundle_id, stamp))
        else:
            seen = _read(row[0])
            if seen is None or seen <= _utc(now) - WEEK:
                conn.execute("UPDATE xcode_app_ids SET first_seen = ? WHERE team_id = ? AND app_id = ?",
                             (stamp, info.team_id, info.bundle_id))


def is_provisioned(log: BuildLog, team_id: str, udid: str) -> bool:
    """Whether the team's newest profile lists the TV `udid`. A free team's
    profile lists every device registered to it, so the newest one says
    whether Xcode still has the TV, and an older one may not."""
    with _connect(log) as conn:
        rows = conn.execute("SELECT rowid, seen_at, devices FROM xcode_profiles WHERE team_id = ?",
                            (team_id,)).fetchall()
    dated = [(seen, rowid, devices) for rowid, seen_at, devices in rows
             if (seen := _read(seen_at)) is not None]
    if not dated:
        return False
    _seen, _rowid, devices = max(dated)
    try:
        listed = json.loads(devices)
    except (TypeError, ValueError):
        return False
    wanted = udid.casefold()
    return isinstance(listed, list) and any(isinstance(d, str) and d.casefold() == wanted for d in listed)


def registered(cfg: Config, udid: str) -> bool | None:
    """`registered` for a free Apple ID's Apple TV (`--devices`, pairing):
    whether the newest profile Graft saw Xcode make for the config's team
    lists the TV (`is_provisioned`). False before any: Xcode registers it on
    the first build. Read from the builds log, which isn't made to say so;
    None when it can't be read."""
    db = cfg.state_dir / "log.sqlite"
    if cfg.xcode_tv is None or not db.exists():
        return False
    from ..build_log import BuildLog

    try:
        return is_provisioned(BuildLog(db), cfg.xcode_tv.team_id, udid)
    except (sqlite3.Error, OSError):
        return None
