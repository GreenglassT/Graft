"""Which free Apple ID teams Xcode is signed into.

Xcode's preferences hold account details; only each team's id and its
free/paid flag are kept, and everything else is dropped before anything is
returned. The raw output is never logged or shown.
"""

from __future__ import annotations

import plistlib
import subprocess
from dataclasses import dataclass
from typing import Any
from xml.parsers.expat import ExpatError

from .run import Runner
from .xcode import XCODE_BUNDLE_ID

_EXPORT = ["/usr/bin/defaults", "export", XCODE_BUNDLE_ID, "-"]
#: Where Xcode keeps its teams, newest key first.
_TEAM_KEYS = ("IDEProvisioningTeamByIdentifier", "IDEProvisioningTeams")


@dataclass(frozen=True)
class Team:
    team_id: str
    free: bool


def _walk(node: Any):
    """Every dict holding a `teamID`, at any depth (accounts hold lists of teams)."""
    if isinstance(node, dict):
        if isinstance(node.get("teamID"), str):
            yield node
        else:
            for value in node.values():
                yield from _walk(value)
    elif isinstance(node, list):
        for item in node:
            yield from _walk(item)


def xcode_teams(runner: Runner) -> list[Team]:
    """The teams Xcode knows, once each, in Xcode's order. Missing
    preferences, a failed export or unreadable output is no teams."""
    try:
        done = runner.run(_EXPORT, timeout=30)
        if done.returncode != 0:
            return []
        prefs = plistlib.loads(done.stdout.encode("utf-8"))
    except (OSError, subprocess.SubprocessError, plistlib.InvalidFileException, ExpatError, ValueError):
        return []
    if not isinstance(prefs, dict):
        return []
    teams: dict[str, bool] = {}
    for key in _TEAM_KEYS:
        for entry in _walk(prefs.get(key)):
            team_id = entry["teamID"]
            teams[team_id] = teams.get(team_id, False) or entry.get("isFreeProvisioningTeam") is True
    return [Team(team_id, free) for team_id, free in teams.items()]


def free_team_ids(teams: list[Team]) -> list[str]:
    return [t.team_id for t in teams if t.free]
