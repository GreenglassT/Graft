"""The App IDs and profiles Graft has seen Xcode make for a free team: the
weekly count of 10, when one frees up, and whether a TV is in the team's
newest profile. Every time here is derived from the clock."""

from __future__ import annotations

import sqlite3
import subprocess
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

from graft_ipa.build_log import BuildLog, _declared_columns
from graft_ipa.xcode_tv import registry
from graft_ipa.xcode_tv.stub import ProfileInfo, StubError, stub_profile
from graft_ipa.xcode_tv.xcode import XcodeCopy

FREE = "ABCDE12345"
OTHER = "KLMNO24680"
TV = "0000XXXX-XXXXXXXXXXXXXX0A"
TV_B = "0000XXXX-XXXXXXXXXXXXXX0B"
FIXTURES = Path(__file__).parent / "fixtures" / "xcode_tv"


@pytest.fixture
def log(tmp_path: Path) -> BuildLog:
    return BuildLog(tmp_path / "log.sqlite")


def _info(bundle_id: str, *, team: str = FREE, devices=(TV,), expires: datetime | None = None) -> ProfileInfo:
    return ProfileInfo(bundle_id=bundle_id, path=Path("/nonexistent") / f"{bundle_id}.mobileprovision",
                       team_id=team, devices=tuple(devices),
                       expires=expires or datetime.now(UTC) + timedelta(days=7), cert_sha1s=("AB" * 20,),
                       entitlements={})


def test_the_two_tables_are_in_schema(log: BuildLog) -> None:
    assert _declared_columns("xcode_app_ids") == [("team_id", "TEXT"), ("app_id", "TEXT"), ("first_seen", "TEXT")]
    assert _declared_columns("xcode_profiles") == [("team_id", "TEXT"), ("bundle_id", "TEXT"), ("expires", "TEXT"),
                                                   ("devices", "TEXT"), ("seen_at", "TEXT")]
    with sqlite3.connect(log.db_path) as conn:
        tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
        key = [r[1] for r in conn.execute("PRAGMA table_info(xcode_app_ids)") if r[5]]
    assert {"xcode_app_ids", "xcode_profiles"} <= tables
    assert key == ["team_id", "app_id"]


def test_new_app_ids_counts_only_ids_not_seen_in_7_days(log: BuildLog) -> None:
    now = datetime.now(UTC)
    registry.record_profile(log, _info("com.example.app"), now - timedelta(days=2))
    registry.record_profile(log, _info("com.example.old"), now - timedelta(days=8))
    registry.record_profile(log, _info("com.example.edge"), now - timedelta(days=7))
    registry.record_profile(log, _info("com.example.theirs", team=OTHER), now - timedelta(days=1))
    wanted = ["com.example.app", "com.example.old", "com.example.edge", "com.example.theirs",
              "com.example.new", "com.example.new"]
    # Seen this week: not new. Seen 7 or more days ago, under another team, or never: new, once each.
    assert registry.new_app_ids(log, FREE, wanted, now) == [
        "com.example.old", "com.example.edge", "com.example.theirs", "com.example.new"]
    assert registry.new_app_ids(log, FREE, [], now) == []


def test_an_app_id_seen_again_after_its_week_counts_from_then(log: BuildLog) -> None:
    now = datetime.now(UTC)
    registry.record_profile(log, _info("com.example.app"), now - timedelta(days=9))
    assert registry.new_app_ids(log, FREE, ["com.example.app"], now) == ["com.example.app"]
    registry.record_profile(log, _info("com.example.app"), now - timedelta(days=1))
    assert registry.new_app_ids(log, FREE, ["com.example.app"], now) == []
    assert registry.weekly_room(log, FREE, now) == (9, now - timedelta(days=1) + timedelta(days=7))
    # Seen again inside its week, it keeps the week it started.
    registry.record_profile(log, _info("com.example.app"), now)
    assert registry.weekly_room(log, FREE, now) == (9, now - timedelta(days=1) + timedelta(days=7))


def test_weekly_room_gives_the_oldest_frees_up_date(log: BuildLog) -> None:
    now = datetime.now(UTC)
    assert registry.weekly_room(log, FREE, now) == (10, None)
    for days, bundle in ((3, "com.example.a"), (5, "com.example.b"), (1, "com.example.c"), (9, "com.example.gone")):
        registry.record_profile(log, _info(bundle), now - timedelta(days=days))
    registry.record_profile(log, _info("com.example.theirs", team=OTHER), now - timedelta(days=6))
    left, frees = registry.weekly_room(log, FREE, now)
    assert left == 7
    assert frees == now - timedelta(days=5) + timedelta(days=7)
    for i in range(12):
        registry.record_profile(log, _info(f"com.example.n{i}"), now - timedelta(hours=i))
    assert registry.weekly_room(log, FREE, now) == (0, now - timedelta(days=5) + timedelta(days=7))
    # A week on, all of them have freed up.
    assert registry.weekly_room(log, FREE, now + timedelta(days=7)) == (10, None)


def test_is_provisioned_reads_the_newest_profile_for_the_team(log: BuildLog) -> None:
    now = datetime.now(UTC)
    assert registry.is_provisioned(log, FREE, TV) is False
    registry.record_profile(log, _info("com.example.a", devices=(TV, TV_B)), now - timedelta(days=2))
    assert registry.is_provisioned(log, FREE, TV) is True
    assert registry.is_provisioned(log, FREE, TV.lower()) is True
    # The team's newest profile no longer lists TV (Xcode's list changed); another
    # team's newer profile, and an older one of this team's, don't count.
    registry.record_profile(log, _info("com.example.b", devices=(TV_B,)), now - timedelta(days=1))
    registry.record_profile(log, _info("com.example.c", team=OTHER, devices=(TV,)), now)
    assert registry.is_provisioned(log, FREE, TV) is False
    assert registry.is_provisioned(log, FREE, TV_B) is True
    assert registry.is_provisioned(log, OTHER, TV) is True
    assert registry.is_provisioned(log, "ZZZZZ99999", TV) is False


class _FailingRunner:
    """Xcode's teams from the fixture; an xcodebuild that fails, or one that
    "builds" a profile for the wrong team."""

    def __init__(self, *, code: int = 65, stderr: str = "", profile: bytes | None = None) -> None:
        self.code, self.stderr, self.profile = code, stderr, profile

    def run(self, cmd, *, env=None, cwd=None, timeout=600):
        cmd = [str(c) for c in cmd]
        if cmd[0] == "/usr/bin/defaults":
            return subprocess.CompletedProcess(cmd, 0, (FIXTURES / "xcode_prefs.plist").read_text(), "")
        if self.profile is not None:
            built = (Path(cmd[cmd.index("-derivedDataPath") + 1])
                     / "Build/Products/Debug-appletvos/Stub.app/embedded.mobileprovision")
            built.parent.mkdir(parents=True)
            built.write_bytes(self.profile)
        return subprocess.CompletedProcess(cmd, self.code, "", self.stderr)


def test_failed_runs_record_nothing(tmp_path: Path, log: BuildLog) -> None:
    import plistlib

    wrong_team = plistlib.dumps({"TeamIdentifier": ["FGHIJ67890"], "Platform": ["tvOS"],
                                 "ExpirationDate": datetime.now(UTC) + timedelta(days=7),
                                 "DeveloperCertificates": [b"made-up bytes"], "ProvisionedDevices": [TV],
                                 "Entitlements": {"application-identifier": "FGHIJ67890.com.example.app"}})
    copy = XcodeCopy(app=tmp_path / "Xcode.app", version=(26, 2), build="17C52", tvos_sdk=(26, 2))
    for runner in (_FailingRunner(stderr="error: Your maximum App ID limit has been reached.\n"),
                   _FailingRunner(stderr="error: something else\n"),
                   _FailingRunner(code=0, profile=wrong_team)):
        with pytest.raises(StubError):
            stub_profile(copy, team_id=FREE, bundle_id="com.example.app", tv_udid=TV, register=True,
                         runner=runner, workdir=tmp_path / "work", log=log)
    with sqlite3.connect(log.db_path) as conn:
        assert conn.execute("SELECT COUNT(*) FROM xcode_app_ids").fetchone() == (0,)
        assert conn.execute("SELECT COUNT(*) FROM xcode_profiles").fetchone() == (0,)
    now = datetime.now(UTC)
    assert registry.weekly_room(log, FREE, now) == (10, None)
    assert registry.is_provisioned(log, FREE, TV) is False
    assert registry.new_app_ids(log, FREE, ["com.example.app"], now) == ["com.example.app"]
