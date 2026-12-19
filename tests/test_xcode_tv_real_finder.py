"""The Xcode finder against this Mac's real /Applications: Spotlight and
`codesign --verify` through the real `Runner`, which a fake runner can't
stand in for. The fake ones took `codesign -R` text that the real codesign
reads as a file's path, and so passed while every real Xcode was refused.

**Opt-in only**: skipped unless GRAFT_REAL_XCODE_TESTS=1. It only reads
(`mdfind`, `codesign --verify` and plist reads) and runs no xcodebuild, so it
needs no lock:

    GRAFT_REAL_XCODE_TESTS=1 .venv/bin/python -m pytest -p no:cacheprovider -m real_xcode tests/test_xcode_tv_real_finder.py

The device guard lets this test's Runner start `/usr/bin/mdfind` and
`/usr/bin/codesign --verify`, and nothing else (tests/device_guard.py).
"""

from __future__ import annotations

import os
from pathlib import Path

import pytest

from graft_ipa.xcode_tv import xcode
from graft_ipa.xcode_tv.run import Runner

APPLICATIONS = Path("/Applications")
XCODE = APPLICATIONS / "Xcode.app"

pytestmark = [
    pytest.mark.real_xcode,
    pytest.mark.skipif(os.environ.get("GRAFT_REAL_XCODE_TESTS") != "1",
                       reason="opt-in: set GRAFT_REAL_XCODE_TESTS=1 to find this Mac's real Xcode"),
]


def test_the_finder_finds_the_real_xcode_in_applications() -> None:
    if not XCODE.is_dir():
        pytest.skip(f"no {XCODE} on this Mac")
    found = xcode.find_xcodes(Runner(), roots=(APPLICATIONS,), places=(APPLICATIONS,))
    assert XCODE.resolve() in [copy.app for copy in found], [str(copy.app) for copy in found]
