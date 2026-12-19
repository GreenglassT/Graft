"""Whether the free Apple ID Xcode signs an Apple TV with is the one behind
the person's LiveContainer (SideStore installs it as
`com.kdt.livecontainer.<TEAMID>`). `lc_sign`'s team can't say: it only signs
on a paid account, so a free one has none. The bundle id carries the team."""

from __future__ import annotations

import sqlite3

from ..build_log import BuildLog
from ..config import Config
from ..lc_discovery import PRIMARY_RE, SECONDARY_RE


def _team_of(bundle_id: str) -> str | None:
    if PRIMARY_RE.match(bundle_id) or SECONDARY_RE.match(bundle_id):
        return bundle_id.rsplit(".", 1)[1].upper()
    return None


def _delivered_ids(cfg: Config) -> set[str]:
    """The delivery log's LiveContainer ids; none when it is missing or
    unreadable. Never creates the log (`BuildLog` would)."""
    path = cfg.state_dir / "log.sqlite"
    if not path.exists():
        return set()
    try:
        return BuildLog(path).lc_bundle_ids()
    except (sqlite3.Error, OSError):
        return set()


def livecontainer_teams(cfg: Config) -> set[str]:
    """Teams behind the LiveContainers Graft delivered to or was pinned to.
    An id without a team suffix (an older LiveContainer) names none."""
    ids = _delivered_ids(cfg) | {a.lc_bundle_id for a in cfg.apps.values() if a.lc_bundle_id}
    return {t for t in (_team_of(i) for i in ids) if t}


def same_apple_id(cfg: Config, team_id: str | None) -> bool:
    return bool(team_id) and team_id.upper() in livecontainer_teams(cfg)
