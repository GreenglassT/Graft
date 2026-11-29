"""Graft.app doesn't opt in to sudden or automatic termination.

With `NSSupportsSuddenTermination` on and nothing held, `NSApp.terminate`
exits at once (AppKit's "Attempting sudden termination") without calling
`applicationShouldTerminate`, and with it the quit's handover to the update
installer (`QuitGuard` → `UpdateStore.handOver`). So from 2.0.2 to 2.3.2 a
checked update was never installed: Restart to Update, Update and
install-on-quit each quit without starting the helper, and the next launch
downloaded it again. Graft has quit-time work, so it opts in to neither.
"""

from __future__ import annotations

import plistlib
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parent.parent
KEYS = ("NSSupportsSuddenTermination", "NSSupportsAutomaticTermination")


def test_the_info_plist_opts_in_to_neither():
    info = plistlib.loads((REPO / "Graft" / "Graft" / "Info.plist").read_bytes())
    assert [k for k in KEYS if info.get(k)] == []


def test_project_yml_writes_neither_into_it():
    """xcodegen writes Info.plist from project.yml's `info.properties`, so a
    key there comes back on the next regeneration."""
    project = yaml.safe_load((REPO / "Graft" / "project.yml").read_text())
    properties = project["targets"]["Graft"]["info"]["properties"]
    assert [k for k in KEYS if properties.get(k)] == []
