"""The two backends behind one interface: by name, and which are installed.

How they're ranked is in test_dump_compat.py, and how each one runs, fails
and says whether it can run is in its own test file.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from graft_ipa.dump import backends
from graft_ipa.dump.backends import bagbak, frida_ios_dump
from graft_ipa.dump.base import BAGBAK, FRIDA


def test_the_names_are_the_ones_the_flag_and_the_app_use():
    assert set(backends.NAMES) == {"bagbak", "frida-ios-dump"}
    assert backends.other(FRIDA) == BAGBAK and backends.other(BAGBAK) == FRIDA


def test_an_unknown_backend_is_not_quietly_bagbak():
    with pytest.raises(KeyError):
        backends.get("frida")


def test_available_reflects_what_is_installed(monkeypatch):
    monkeypatch.setattr(bagbak, "installed", lambda: "/bin/bagbak")
    monkeypatch.setattr(frida_ios_dump, "installed", lambda: None)
    assert backends.available() == [BAGBAK]
    monkeypatch.setattr(frida_ios_dump, "installed", lambda: Path("/p"))
    assert backends.available() == [BAGBAK, FRIDA]
