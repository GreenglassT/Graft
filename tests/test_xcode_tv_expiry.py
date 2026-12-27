"""Day 7 for a free Apple ID's Apple TV app (spec §5.6): the expiry recorded
with each install, its words, Re-sign (`--resign-tv`), and a Re-install or
Update that re-signs an archive whose profile has expired.

Every stamp is derived from the clock. Nothing here runs Xcode, codesign or a
device: signing and installing are stand-ins."""

from __future__ import annotations

import io
import json
import plistlib
import sqlite3
import zipfile
from datetime import UTC, datetime, time, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa.build_log import BuildLog, sha256_of
from graft_ipa.config import AppConfig, Config, CyanOptions, SigningConfig, XcodeTVConfig
from graft_ipa.errors import ConfigError, SigningError
from graft_ipa.json_output import JsonEmitter
from graft_ipa.xcode_tv import build, expiry
from graft_ipa.xcode_tv.sign import TVSigned

TEAM = "ABCDE12345"
TV = "0000XXXX-XXXXXXXXXXXXXX0A"
APP = "example"
ZONE = ZoneInfo("America/Chicago")


def _noon() -> datetime:
    """Today at noon in ZONE, from the clock."""
    return datetime.combine(datetime.now(ZONE).date(), time(12), tzinfo=ZONE)


# MARK: the words and the predicate


@pytest.mark.parametrize(("days", "text"), [
    (3, "Expires in 3 days"),
    (2, "Expires in 2 days"),
    (1, "Expires in 1 day"),
    (0, "Expires today"),
])
def test_expiry_text_counts_calendar_days_and_is_normal_until_expiry(days: int, text: str) -> None:
    now = _noon()
    # Later in the day it counts: 12:00 now, and the profile ends at 23:00 that
    # day or at 06:00 `days` days on.
    ends = now + timedelta(hours=11) if days == 0 else datetime.combine(
        now.date() + timedelta(days=days), time(6), tzinfo=ZONE)
    assert expiry.expiry_text(ends.astimezone(UTC), now) == (text, "normal")


def test_expiry_text_after_expiry_is_amber() -> None:
    now = _noon()
    assert expiry.expiry_text(now - timedelta(minutes=1), now) == ("Stopped opening. Re-sign to fix.", "amber")


def test_a_day_is_the_calendar_day_in_nows_zone_not_24_hours() -> None:
    now = _noon().replace(hour=23, minute=0)
    ends = now + timedelta(hours=2)  # 01:00 tomorrow, 2 hours on: tomorrow
    assert expiry.expiry_text(ends, now)[0] == "Expires in 1 day"


def test_auto_resign_only_after_expiry() -> None:
    now = _noon()
    assert expiry.profile_expired(now + timedelta(minutes=1), now) is False
    assert expiry.profile_expired(now - timedelta(minutes=1), now) is True
    assert expiry.profile_expired(now, now) is True


def test_the_stamp_is_utc_iso_ending_in_z_and_reads_back() -> None:
    at = datetime.now(UTC).replace(microsecond=0)
    text = expiry.to_iso(at.astimezone(ZONE))
    assert text.endswith("Z") and "+" not in text
    assert expiry.from_iso(text) == at
    assert expiry.from_iso("not a date") is None and expiry.from_iso(None) is None


# MARK: the column


def test_a_delivery_records_its_profile_expiry_and_an_old_log_gains_the_column(tmp_path: Path) -> None:
    db = tmp_path / "log.sqlite"
    BuildLog(db)
    with sqlite3.connect(db) as conn:
        conn.execute("ALTER TABLE deliveries DROP COLUMN profile_expires")
    log = BuildLog(db)  # opens the old shape and migrates it
    ends = expiry.to_iso(datetime.now(UTC) + timedelta(days=7))
    _deliver(log, expires=ends)
    _deliver(log, udid="OTHER")
    assert log.latest_delivery(APP, udid=TV)["profile_expires"] == ends
    assert log.latest_delivery(APP, udid="OTHER")["profile_expires"] is None


def _deliver(log: BuildLog, *, expires: str | None = None, udid: str = TV, sha: str | None = "a" * 64,
             origin: str = "build") -> int:
    return log.record_delivery(
        app=APP, bundle_id="com.example.app", inputs_digest="d", digest_version=1, cyan={}, tweaks=[],
        source_version="1.0", ipa_sha256=sha, delivery="sideload", lc_bundle_id=None, remote_name=None,
        udid=udid, origin=origin, profile_expires=expires)


# MARK: what a build and the delivery state say


def test_the_build_records_the_signed_expiry_not_seven_days(tmp_path: Path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    ends = datetime.now(UTC) + timedelta(days=2, hours=5)  # what the profile says
    _stub(monkeypatch, cfg, ends, [], [])
    report = cli_mod._BuildReport(None, app_name=APP, bundle_id="x", delivery="sideload")
    cli_mod._sign_through_xcode(cfg, cfg.apps[APP], tmp_path / "in.ipa", tmp_path / "out.ipa", report=report,
                                planned=None, device=TV, emitter=None, dry_run=False, keep_extensions=True)
    assert report.profile_expires == expiry.to_iso(ends)
    assert report.profile_expires != expiry.to_iso(datetime.now(UTC) + timedelta(days=7))


def test_a_pushed_delivery_carries_the_expiry_only_when_given(tmp_path: Path) -> None:
    log = BuildLog(tmp_path / "log.sqlite")
    ends = expiry.to_iso(datetime.now(UTC) + timedelta(days=7))
    inputs = _inputs()
    cli_mod._record_delivery_if_pushed(
        log, app_name=APP, inputs=inputs, ipa_path=None, lc_bundle_id=None, remote_name=None,
        udid=TV, dry_run=False, profile_expires=ends)
    cli_mod._record_delivery_if_pushed(
        log, app_name=APP, inputs=inputs, ipa_path=None, lc_bundle_id=None, remote_name=None,
        udid="OTHER", dry_run=False)
    assert log.latest_delivery(APP, udid=TV)["profile_expires"] == ends
    assert log.latest_delivery(APP, udid="OTHER")["profile_expires"] is None


def test_delivery_state_carries_profile_expires_per_device(tmp_path: Path) -> None:
    cfg = _config(tmp_path)
    log = BuildLog(cfg.state_dir / "log.sqlite")
    ends = expiry.to_iso(datetime.now(UTC) + timedelta(days=3))
    _deliver(log, expires=ends)
    _deliver(log, udid="OTHER")
    here = cli_mod._delivery_state_for(cfg, APP, cfg.apps[APP], log, udid=TV)
    there = cli_mod._delivery_state_for(cfg, APP, cfg.apps[APP], log, udid="OTHER")
    assert here["profile_expires"] == ends
    assert "profile_expires" not in there


# MARK: Re-sign


def test_resign_tv_records_the_new_expiry(tmp_path: Path, monkeypatch) -> None:
    cfg, archive, log = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30))
    ends = datetime.now(UTC) + timedelta(days=7, seconds=-3)  # the profile's own, not now + 7 days exactly
    signs: list[Path] = []
    installs: list[Path] = []
    sha_before = sha256_of(archive)
    _stub(monkeypatch, cfg, ends, signs, installs)
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    assert signs == [archive] and len(installs) == 1
    row = log.latest_delivery(APP, udid=TV)
    assert row["profile_expires"] == expiry.to_iso(ends)
    # The row names the archive it was signed from, which stays as it was: any other TV's
    # delivery of it still finds it, and its own (first) expiry is still the archive's.
    assert row["ipa_sha256"] == sha_before == sha256_of(archive)
    assert log.archive_of(APP, row["ipa_sha256"]) == archive
    assert log.archive_expires(APP, sha_before) != row["profile_expires"]
    # What went into the archive didn't change: the row keeps its digest.
    assert row["inputs_digest"] == "d" and row["origin"] == "reinstall-recorded"


def test_resign_finds_the_archive_after_a_clean_up_at_keep_zero(tmp_path: Path, monkeypatch) -> None:
    """Retention keeps the archive the TV runs, so the weekly re-sign has
    something to sign even at `archive_keep: 0`."""
    cfg, archive, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30),
                                 name="example_1.0_20260101T000000.ipa")
    removed, failures = cli_mod._prune_archives(
        cfg, keep=0, dry_run=False, trash_dir=tmp_path / "Trash")
    assert removed == [] and failures == [] and archive.is_file()
    signs: list[Path] = []
    installs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, installs)
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    assert signs == [archive] and len(installs) == 1


def test_resign_that_gets_back_an_expired_profile_installs_nothing(tmp_path: Path, monkeypatch) -> None:
    cfg, _, log = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30))
    before = log.latest_delivery(APP, udid=TV)["id"]
    signs: list[Path] = []
    installs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) - timedelta(minutes=5), signs, installs)
    with pytest.raises(SigningError) as info:
        cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    assert str(info.value) == "Xcode didn't make a new profile yet. Graft tries again within the hour."
    assert info.value.exit_code == 7
    assert installs == [] and log.latest_delivery(APP, udid=TV)["id"] == before


def test_resign_tv_is_refused_on_a_paid_config_and_for_an_app_that_isnt_free_signed(
        tmp_path: Path, monkeypatch) -> None:
    cfg, _, _ = _installed(tmp_path, expires=datetime.now(UTC))
    _stub(monkeypatch, cfg, datetime.now(UTC), [], [])
    paid = Config(**{**cfg.__dict__, "signing": SigningConfig(
        cert=tmp_path / "c.p12", cert_password_env="X", profile=tmp_path / "p", team_id=TEAM)})
    with pytest.raises(ConfigError, match="free Apple ID"):
        cli_mod._do_resign_tv(paid, APP, device=TV, emitter=None)
    # Never delivered through Xcode: no recorded expiry.
    log2_cfg, _, _ = _installed(tmp_path / "two", expires=None)
    with pytest.raises(ConfigError, match="isn't signed through Xcode on this Apple TV"):
        cli_mod._do_resign_tv(log2_cfg, APP, device=TV, emitter=None)
    # Not a tvOS app.
    phone = cfg.apps[APP]
    phone.platform = "ios"
    with pytest.raises(ConfigError, match="Apple TV app"):
        cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)


def test_an_unreachable_tv_costs_no_stub_and_keeps_its_date(tmp_path: Path, monkeypatch) -> None:
    """The app's hourly re-sign runs `--resign-tv` for each app whose profile ended,
    whether or not its TV is on. A TV that doesn't answer a short browse is found
    out before anything is signed: no xcodebuild, no install, the row keeps its
    date, and the run ends quietly with `build-end` waiting, not failed."""
    gone = datetime.now(UTC) - timedelta(minutes=30)
    cfg, _, log = _installed(tmp_path, expires=gone)
    before = log.latest_delivery(APP, udid=TV)
    signs: list[Path] = []
    installs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, installs)
    asked: list[str] = []
    monkeypatch.setattr(cli_mod, "_tv_answers", lambda udid, **_: asked.append(udid) or False)
    from graft_ipa.xcode_tv import checklist

    monkeypatch.setattr(checklist, "run_checklist", lambda *a, **k: pytest.fail("Xcode was asked"))

    buf = io.StringIO()
    monkeypatch.setattr(cli_mod, "JsonEmitter", lambda: JsonEmitter(stream=buf))
    cli_mod._verb_resign_tv(cfg=cfg, resign_tv=APP, device=TV, json_mode=True)  # no error: quietly

    assert asked == [TV]
    assert signs == [] and installs == []
    after = log.latest_delivery(APP, udid=TV)
    assert after["id"] == before["id"] and after["profile_expires"] == expiry.to_iso(gone)
    events = [json.loads(line) for line in buf.getvalue().splitlines() if line.startswith("{")]
    assert [e["type"] for e in events] == ["build-start", "build-end"]
    end = events[-1]
    assert end["ok"] is False and end["waiting"] is True and end["stopped"] is False
    assert end["error"] == "Couldn't reach Example TV. Make sure it's on and on the same network as this Mac."


def _stub_real_answer(monkeypatch, cfg: Config, signs: list, installs: list) -> None:
    """`_stub`, with `_tv_answers` itself running: a browse and a last address
    are the test's to answer."""
    real = cli_mod._tv_answers
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, installs)
    monkeypatch.setattr(cli_mod, "_tv_answers", real)


def test_the_tv_answering_is_a_short_browse(tmp_path: Path, monkeypatch) -> None:
    """`--devices`' browse (`locate.reachable`): no connection, and a browse that
    breaks reads as no answer (with no last address to try either)."""
    from graft_ipa.appletv import locate

    async def heard(**_):
        return {TV.lower()}

    monkeypatch.setattr(locate, "reachable", heard)
    assert cli_mod._tv_answers(TV, state_dir=tmp_path) is True, "whatever the case of the UDID"
    assert cli_mod._tv_answers("0000XXXX-XXXXXXXXXXXXXX0B", state_dir=tmp_path) is False

    async def broken(**_):
        raise OSError("no network")

    monkeypatch.setattr(locate, "reachable", broken)
    assert cli_mod._tv_answers(TV, state_dir=tmp_path) is False


def test_a_tv_the_browse_misses_but_its_last_address_answers_is_re_signed(
        tmp_path: Path, monkeypatch) -> None:
    """The install's own `locate.connect` dials the TV's last address before it
    browses, so a network that filters the browse doesn't make a Re-sign end
    "Couldn't reach" while Build & Install works."""
    from graft_ipa.appletv import locate

    cfg, _, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30))
    signs: list[Path] = []
    installs: list[Path] = []
    _stub_real_answer(monkeypatch, cfg, signs, installs)
    tried: list[tuple[str, Path]] = []

    async def browse_misses(**_):
        return set()

    async def last_address(udid, *, state_dir, **_):
        tried.append((udid, state_dir))
        return True

    monkeypatch.setattr(locate, "reachable", browse_misses)
    monkeypatch.setattr(locate, "answers_at_last_address", last_address)
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    assert tried == [(TV, cfg.state_dir)]
    assert len(signs) == 1 and len(installs) == 1, "it re-signed"


def test_a_tv_that_answers_neither_way_is_quiet_with_no_stub(tmp_path: Path, monkeypatch) -> None:
    from graft_ipa.appletv import locate

    cfg, _, log = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30))
    before = log.latest_delivery(APP, udid=TV)
    signs: list[Path] = []
    installs: list[Path] = []
    _stub_real_answer(monkeypatch, cfg, signs, installs)

    async def nothing(**_):
        return set()

    async def silent(udid, *, state_dir, **_):
        return False

    monkeypatch.setattr(locate, "reachable", nothing)
    monkeypatch.setattr(locate, "answers_at_last_address", silent)
    from graft_ipa.xcode_tv import checklist

    monkeypatch.setattr(checklist, "run_checklist", lambda *a, **k: pytest.fail("Xcode was asked"))
    buf = io.StringIO()
    monkeypatch.setattr(cli_mod, "JsonEmitter", lambda: JsonEmitter(stream=buf))
    cli_mod._verb_resign_tv(cfg=cfg, resign_tv=APP, device=TV, json_mode=True)  # exit 0, quietly
    assert signs == [] and installs == []
    assert log.latest_delivery(APP, udid=TV)["id"] == before["id"]
    end = [json.loads(line) for line in buf.getvalue().splitlines() if line.startswith("{")][-1]
    assert end["ok"] is False and end["waiting"] is True


def test_resign_tv_json_runs_inside_a_build_envelope(tmp_path: Path, monkeypatch) -> None:
    cfg, _, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=1))
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), [], [])
    buf = io.StringIO()
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=JsonEmitter(stream=buf))
    kinds = [json.loads(line)["type"] for line in buf.getvalue().splitlines() if line.startswith("{")]
    assert kinds[0] == "build-start" and kinds[-1] == "build-end"


# MARK: Re-install and Update


def test_reinstall_re_signs_an_expired_archive_and_pushes_a_live_one(tmp_path: Path, monkeypatch) -> None:
    # Expired: the archive is signed again and the new signing is what's pushed.
    cfg, archive, log = _installed(tmp_path / "expired", expires=datetime.now(UTC) - timedelta(minutes=1))
    ends = datetime.now(UTC) + timedelta(days=7)
    signs: list[Path] = []
    installs: list[Path] = []
    pushed: list[bytes] = []
    _stub(monkeypatch, cfg, ends, signs, installs, on_install=lambda p: pushed.append(p.read_bytes()))
    cli_mod._do_reinstall_build(cfg, _build_id(cfg))
    assert signs and pushed == [b"signed"]
    assert log.latest_delivery(APP, udid=TV)["profile_expires"] == expiry.to_iso(ends)
    assert archive.read_bytes() != b"signed"  # the archive stays as it was

    # One day left: Xcode would hand back the same profile, so the archive goes as it is,
    # and the row keeps the expiry the archive was recorded with.
    live = datetime.now(UTC) + timedelta(days=1)
    cfg, archive, log = _installed(tmp_path / "live", expires=live)
    signs, installs = [], []
    seen: list[bytes] = []
    _stub(monkeypatch, cfg, ends, signs, installs, on_install=lambda p: seen.append(p.read_bytes()))
    cli_mod._do_reinstall_build(cfg, _build_id(cfg))
    assert signs == [] and seen == [archive.read_bytes()]
    assert log.latest_delivery(APP, udid=TV)["profile_expires"] == expiry.to_iso(live)


def test_reinstall_of_an_expired_archive_stops_when_xcode_has_no_new_profile(tmp_path: Path, monkeypatch) -> None:
    cfg, _, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=1))
    installs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) - timedelta(seconds=1), [], installs)
    with pytest.raises(SigningError, match="Xcode didn't make a new profile yet"):
        cli_mod._do_reinstall_build(cfg, _build_id(cfg))
    assert installs == []


# MARK: the shared archive, Skip install, and the weekly limit


def test_two_tvs_with_the_same_archive_are_each_re_signed(tmp_path: Path, monkeypatch) -> None:
    """`--update` delivers one archive to both TVs. Re-signing A must leave the archive
    findable for B."""
    cfg, archive, log = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=1))
    _deliver(log, expires=expiry.to_iso(datetime.now(UTC) - timedelta(minutes=1)), udid="OTHER",
             sha=sha256_of(archive))
    ends = datetime.now(UTC) + timedelta(days=7)
    signs: list[Path] = []
    _stub(monkeypatch, cfg, ends, signs, [])
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    cli_mod._do_resign_tv(cfg, APP, device="OTHER", emitter=None)
    assert signs == [archive, archive]
    for udid in (TV, "OTHER"):
        assert log.latest_delivery(APP, udid=udid)["profile_expires"] == expiry.to_iso(ends)
    assert log.archive_of(APP, sha256_of(archive)) == archive


def test_a_skip_install_archive_has_its_expiry_from_the_build(tmp_path: Path, monkeypatch) -> None:
    """No delivery row: the build row carries the expiry. Re-install signs an expired one
    again and records the new expiry; `--resign-tv` finds it too."""
    gone = datetime.now(UTC) - timedelta(minutes=1)
    cfg, archive, log = _installed(tmp_path / "a", expires=None, build_expires=gone)
    assert log.latest_delivery(APP, udid=TV) is None
    ends = datetime.now(UTC) + timedelta(days=7)
    signs: list[Path] = []
    pushed: list[bytes] = []
    _stub(monkeypatch, cfg, ends, signs, [], on_install=lambda p: pushed.append(p.read_bytes()))
    cli_mod._do_reinstall_build(cfg, _build_id(cfg))
    assert signs == [archive] and pushed == [b"signed"]
    assert log.latest_delivery(APP, udid=TV)["profile_expires"] == expiry.to_iso(ends)

    cfg, archive, log = _installed(tmp_path / "b", expires=None, build_expires=gone)
    signs = []
    _stub(monkeypatch, cfg, ends, signs, [])
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    assert signs == [archive]
    assert log.latest_delivery(APP, udid=TV)["profile_expires"] == expiry.to_iso(ends)


def test_the_build_row_records_the_expiry(tmp_path: Path) -> None:
    log = BuildLog(tmp_path / "log.sqlite")
    ends = expiry.to_iso(datetime.now(UTC) + timedelta(days=7))
    cli_mod._record_build_row(log, app=APP, bundle_id="x", version="1", tweaks=[], ipa_path=None,
                              log_path=None, signing_team=TEAM, udid=TV, success=True, error=None,
                              for_playcover=False, profile_expires=ends)
    with sqlite3.connect(tmp_path / "log.sqlite") as conn:
        assert conn.execute("SELECT profile_expires FROM builds").fetchone() == (ends,)


def test_resign_tv_signs_even_when_the_log_cant_say_the_expiry(tmp_path: Path, monkeypatch) -> None:
    cfg, archive, _ = _installed(tmp_path, expires=datetime.now(UTC) + timedelta(days=1))
    signs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, [])

    def broken(self, app, sha):
        raise sqlite3.OperationalError("locked")

    monkeypatch.setattr(BuildLog, "archive_expires", broken)
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    assert signs == [archive], "a forced re-sign is never a plain reinstall"


def test_resign_tells_signing_which_team_the_archive_was_signed_with(tmp_path: Path, monkeypatch) -> None:
    """The archive's IDs carry the team of the build that made it, which isn't
    the configured team after a switch: signing is told, so it strips the one
    and adds the other, never both."""
    cfg, archive, _ = _installed(tmp_path, expires=datetime.now(UTC) + timedelta(days=1))
    cfg.xcode_tv = XcodeTVConfig(team_id="BBBBB22222")
    seen: list[dict] = []

    def sign_for_tv(cfg_, app, ipa_in, ipa_out, **kw):
        seen.append(kw)
        return _signed(datetime.now(UTC) + timedelta(days=7), ipa_out)

    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), [], [])
    monkeypatch.setattr(build, "sign_for_tv", sign_for_tv)
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    assert seen and seen[0].get("previous_team") == TEAM


def test_a_resign_reads_the_archive_s_bytes_once_before_it_signs(tmp_path: Path, monkeypatch) -> None:
    """An archive can be hundreds of MB: one digest of it finds both its
    profile's expiry and the team that signed it."""
    cfg, archive, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=1))
    read: list[Path] = []
    at_sign: list[int] = []
    real = cli_mod.sha256_of

    def counting(path):
        read.append(Path(path))
        return real(path)

    def sign_for_tv(cfg_, app, ipa_in, ipa_out, **kw):
        at_sign.append(read.count(archive))
        return _signed(datetime.now(UTC) + timedelta(days=7), ipa_out)

    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), [], [])
    monkeypatch.setattr(build, "sign_for_tv", sign_for_tv)
    monkeypatch.setattr(cli_mod, "sha256_of", counting)
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    assert at_sign == [1], f"the archive's bytes read {at_sign} times before signing"


def test_the_build_log_names_the_team_an_archive_was_signed_with(tmp_path: Path) -> None:
    _, archive, log = _installed(tmp_path, expires=None)
    assert log.archive_team(APP, sha256_of(archive)) == TEAM
    assert log.archive_team(APP, "0" * 64) is None


def test_resign_over_the_weeks_app_id_limit_says_when_one_frees_up(tmp_path: Path, monkeypatch) -> None:
    from graft_ipa.xcode_tv.build import ExtensionsOverLimit
    from graft_ipa.xcode_tv.stub import StubError

    cfg, _, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=1))
    _stub(monkeypatch, cfg, datetime.now(UTC), [], [])

    def over(*a, **k):
        raise ExtensionsOverLimit(2, 1, extensions=2, over=1, hint="--no-extensions")

    monkeypatch.setattr(build, "sign_for_tv", over)
    with pytest.raises(StubError) as info:
        cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    text = f"{info.value} {info.value.hint or ''}"
    assert info.value.kind == "app-id-limit" and "10 App IDs a week" in text
    assert "--no-extensions" not in text and "extension" not in text


def test_delivery_state_prints_the_expiry_line_in_the_terminal(tmp_path: Path, capsys) -> None:
    cfg = _config(tmp_path)
    log = BuildLog(cfg.state_dir / "log.sqlite")
    _deliver(log, expires=expiry.to_iso(datetime.now(UTC) + timedelta(days=3, hours=12)))
    cli_mod._do_delivery_state(cfg, app_name=APP, udid=TV, emitter=None)
    assert "Expires in" in capsys.readouterr().out
    _deliver(log, expires=expiry.to_iso(datetime.now(UTC) - timedelta(minutes=1)))
    cli_mod._do_delivery_state(cfg, app_name=APP, udid=TV, emitter=None)
    assert expiry.STOPPED in capsys.readouterr().out


# MARK: An app the person deleted from the TV (spec §5.6, `--if-installed`)

#: The app as the free path signed it: its ID with the team appended
#: (`sign.renamed_ids`), which is what the TV has.
SIGNED_ID = f"com.example.app.{TEAM}"
#: How Xcode's device list spells the TV: the same UDID in another case.
XCODE_SPELLING = TV.lower()
NOT_ON_TV = "example isn't on Example TV anymore, so Graft didn't put it back."
CANT_ASK = "Couldn't ask Xcode which apps the Apple TV has, so Graft re-signs it anyway."


class _Devicectl:
    """The runner behind `checklist.make_runner`, as Xcode's devicectl would
    answer: its device list holds the TV (spelled `udid`, `paired` or not),
    and `device info apps` lists `apps`, or exits 1 with `fails`. Nothing
    else may be run."""

    def __init__(self, apps: list[str], *, udid: str = XCODE_SPELLING, paired: bool = True,
                 fails: bool = False, tvos: str = "26.1") -> None:
        self.apps, self.udid, self.paired, self.fails, self.tvos = apps, udid, paired, fails, tvos
        self.calls: list[list[str]] = []

    def run(self, cmd, *, env=None, cwd=None, timeout=600):
        import subprocess

        self.calls.append(list(cmd))
        if cmd[0].endswith("/xcodebuild"):
            assert cmd[1:] == ["-checkFirstLaunchStatus"], f"only the setup check: {cmd}"
            return subprocess.CompletedProcess(cmd, 0, "", "")
        assert cmd[0].endswith("/devicectl"), f"only devicectl: {cmd}"
        out = Path(cmd[cmd.index("--json-output") + 1])
        if cmd[1:3] == ["list", "devices"]:
            out.write_text(json.dumps({"result": {"devices": [{
                "hardwareProperties": {"platform": "tvOS", "udid": self.udid},
                "connectionProperties": {"pairingState": "paired" if self.paired else "unpaired"},
                "deviceProperties": {"osVersionNumber": self.tvos}}]}}))
            return subprocess.CompletedProcess(cmd, 0, "", "")
        assert cmd[1:4] == ["device", "info", "apps"], f"only a list and an apps query: {cmd}"
        if self.fails:
            return subprocess.CompletedProcess(cmd, 1, "", "ERROR: The device isn't connected.\n")
        out.write_text(json.dumps({"result": {"apps": [{"bundleIdentifier": b} for b in self.apps]}}))
        return subprocess.CompletedProcess(cmd, 0, "", "")

    def asked(self) -> list[list[str]]:
        return [c for c in self.calls if c[1:4] == ["device", "info", "apps"]]


def _xcode(monkeypatch, tmp_path: Path, devicectl: _Devicectl | None, *, found: bool = True) -> None:
    """One Xcode (26.2, its devicectl a Mach-O: no launcher check), answering
    through `devicectl`."""
    from graft_ipa.xcode_tv import checklist
    from graft_ipa.xcode_tv.xcode import XcodeCopy

    copy = XcodeCopy(tmp_path / "Xcode.app", (26, 2), "17C52", (26, 2))
    copy.devicectl.parent.mkdir(parents=True, exist_ok=True)
    copy.devicectl.write_bytes(bytes.fromhex("cffaedfe") + b"\0" * 8)
    monkeypatch.setattr(checklist, "find_xcodes", lambda runner: [copy] if found else [])
    monkeypatch.setattr(checklist, "make_runner", lambda: devicectl or pytest.fail("Xcode was asked"))


def _run_quiet(cfg: Config, monkeypatch, **kw) -> list[dict]:
    """`--json --resign-tv example --device TV`, with `kw` (`if_installed`): its events."""
    buf = io.StringIO()
    monkeypatch.setattr(cli_mod, "JsonEmitter", lambda: JsonEmitter(stream=buf))
    cli_mod._verb_resign_tv(cfg=cfg, resign_tv=APP, device=TV, json_mode=True, **kw)
    return [json.loads(line) for line in buf.getvalue().splitlines() if line.startswith("{")]


def test_if_installed_leaves_an_app_the_tv_doesnt_have_alone(tmp_path: Path, monkeypatch, capsys) -> None:
    """The automatic re-sign's question, before anything is held or signed:
    the TV doesn't have the app, so nothing is signed, installed or recorded,
    and the run ends quietly, exit 0, with `build-end` saying `not_on_tv`."""
    gone = datetime.now(UTC) - timedelta(minutes=30)
    cfg, archive, log = _installed(tmp_path, expires=gone, app_id=SIGNED_ID)
    before = log.latest_delivery(APP, udid=TV)
    signs: list[Path] = []
    installs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, installs)
    devicectl = _Devicectl(["com.example.other.ABCDE12345"])
    _xcode(monkeypatch, tmp_path, devicectl)
    capsys.readouterr()

    events = _run_quiet(cfg, monkeypatch, if_installed=True)  # no error: exit 0

    assert len(devicectl.asked()) == 1
    assert signs == [] and installs == []
    after = log.latest_delivery(APP, udid=TV)
    assert after["id"] == before["id"] and after["profile_expires"] == expiry.to_iso(gone)
    assert [e["type"] for e in events] == ["build-start", "build-end"]
    end = events[-1]
    assert set(end) == {"type", "app", "ok", "stopped", "elapsed_seconds", "error", "not_on_tv"}
    assert end["ok"] is False and end["stopped"] is False
    assert end["not_on_tv"] is True and end["error"] == NOT_ON_TV
    said = capsys.readouterr()
    said = " ".join((said.out + said.err).split())  # unwrapped
    assert NOT_ON_TV in said
    assert CANT_ASK not in said


def test_if_installed_asks_for_the_id_the_tv_has_by_xcodes_spelling_of_the_tv(
        tmp_path: Path, monkeypatch) -> None:
    """The delivery row records the app's own bundle ID; the TV has it with
    the team appended, as the free path signed it, so the question goes by the
    archive's. Xcode's device list spells the UDID its own way, and devicectl
    is asked with that spelling."""
    cfg, archive, log = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30),
                                   app_id=SIGNED_ID)
    assert log.latest_delivery(APP, udid=TV)["bundle_id"] == "com.example.app", \
        "premise: the record isn't the ID the TV has"
    signs: list[Path] = []
    installs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, installs)
    devicectl = _Devicectl([SIGNED_ID])
    _xcode(monkeypatch, tmp_path, devicectl)

    events = _run_quiet(cfg, monkeypatch, if_installed=True)

    (argv,) = devicectl.asked()
    assert argv[argv.index("--bundle-id") + 1] == SIGNED_ID
    assert argv[argv.index("--device") + 1] == XCODE_SPELLING != TV
    assert signs == [archive] and len(installs) == 1, "the TV has it: re-signed as without the flag"
    end = events[-1]
    assert end["type"] == "build-end" and end["ok"] is True and "not_on_tv" not in end
    assert [e for e in events if e["type"] == "log" and e.get("source") == "warning"] == [], \
        "a TV that answers yes is no warning"
    # Xcode's scratch folder under the cache is gone.
    assert not any((cfg.cache_dir / "xcode-tv").glob("*"))


#: Another free team, switched to after the archive was signed under TEAM.
NEW_TEAM = "BBBBB22222"
#: The archive's ID as a re-sign under NEW_TEAM signs it: TEAM's suffix
#: swapped for NEW_TEAM's (`sign.renamed_ids`).
NEW_TEAM_ID = f"com.example.app.{NEW_TEAM}"


def _bundle_ids_asked(devicectl: _Devicectl) -> list[str]:
    return [argv[argv.index("--bundle-id") + 1] for argv in devicectl.asked()]


def test_if_installed_after_a_team_switch_finds_the_copy_the_new_team_signed(
        tmp_path: Path, monkeypatch) -> None:
    """After a switch to another free team, a re-sign installs the app under
    the new team's ID, a second app on the TV, and records it against the
    same archive. Once the person deletes the old copy, the TV has only the
    new one: the question names it too, and the re-sign goes ahead."""
    cfg, archive, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30), app_id=SIGNED_ID)
    cfg.xcode_tv = XcodeTVConfig(team_id=NEW_TEAM)
    signs: list[Path] = []
    installs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, installs)
    devicectl = _Devicectl([NEW_TEAM_ID])
    _xcode(monkeypatch, tmp_path, devicectl)

    events = _run_quiet(cfg, monkeypatch, if_installed=True)

    assert _bundle_ids_asked(devicectl) == [SIGNED_ID, NEW_TEAM_ID]
    assert len([c for c in devicectl.calls if c[1:3] == ["list", "devices"]]) == 1, \
        "one read of Xcode's device list for both IDs"
    assert signs == [archive] and len(installs) == 1, "the TV has the new team's copy: re-signed"
    end = events[-1]
    assert end["type"] == "build-end" and end["ok"] is True and "not_on_tv" not in end
    assert [e for e in events if e["type"] == "log" and e.get("source") == "warning"] == []


def test_if_installed_after_a_team_switch_leaves_a_tv_with_neither_copy_alone(
        tmp_path: Path, monkeypatch) -> None:
    """Both IDs asked, neither on the TV: the person deleted the app."""
    cfg, _, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30), app_id=SIGNED_ID)
    cfg.xcode_tv = XcodeTVConfig(team_id=NEW_TEAM)
    signs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, [])
    devicectl = _Devicectl(["com.example.other.BBBBB22222"])
    _xcode(monkeypatch, tmp_path, devicectl)

    events = _run_quiet(cfg, monkeypatch, if_installed=True)

    assert _bundle_ids_asked(devicectl) == [SIGNED_ID, NEW_TEAM_ID]
    assert events[-1]["not_on_tv"] is True and signs == []


@pytest.mark.parametrize("why", ["devicectl-fails", "no-xcode", "tv-not-in-xcode", "tv-not-paired-in-xcode",
                                 "archive-unreadable"])
def test_if_installed_that_cant_tell_warns_once_and_re_signs(tmp_path: Path, monkeypatch, capsys,
                                                              why: str) -> None:
    """A broken Xcode pairing never stops a renewal: one warning, then the
    re-sign as without the flag."""
    gone = datetime.now(UTC) - timedelta(minutes=30)
    cfg, archive, log = _installed(tmp_path, expires=gone, app_id=None if why == "archive-unreadable" else SIGNED_ID)
    ends = datetime.now(UTC) + timedelta(days=7)
    signs: list[Path] = []
    installs: list[Path] = []
    _stub(monkeypatch, cfg, ends, signs, installs)
    devicectl = _Devicectl([], fails=why == "devicectl-fails",
                           udid="0000XXXX-XXXXXXXXXXXXXX0B" if why == "tv-not-in-xcode" else XCODE_SPELLING,
                           paired=why != "tv-not-paired-in-xcode")
    _xcode(monkeypatch, tmp_path, devicectl, found=why != "no-xcode")
    capsys.readouterr()

    events = _run_quiet(cfg, monkeypatch, if_installed=True)

    warnings = [e["line"] for e in events if e["type"] == "log" and e.get("source") == "warning"]
    assert warnings == [CANT_ASK]
    assert " ".join(capsys.readouterr().err.split()).count(CANT_ASK) == 1, "once on stderr (wrapped as it may be)"
    if why in ("devicectl-fails",):
        assert len(devicectl.asked()) == 1
    else:
        assert devicectl.asked() == [], "an unpaired or unknown TV isn't asked"
    assert signs == [archive] and len(installs) == 1
    assert log.latest_delivery(APP, udid=TV)["profile_expires"] == expiry.to_iso(ends)
    end = events[-1]
    assert end["type"] == "build-end" and end["ok"] is True and "not_on_tv" not in end


def test_if_installed_asks_the_xcode_the_free_path_picks(tmp_path: Path, monkeypatch) -> None:
    """Two Xcodes: the newest first, but its SDK doesn't cover the TV's tvOS,
    so the checklist (and the signer) go on to the older one that does. Only
    that one's devicectl can answer, and the check asks it."""
    from graft_ipa.xcode_tv import checklist
    from graft_ipa.xcode_tv.xcode import XcodeCopy

    cfg, archive, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30), app_id=SIGNED_ID)
    signs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, [])
    newest = XcodeCopy(tmp_path / "A" / "Xcode.app", (27, 1), "27B1", (26, 2))
    picked = XcodeCopy(tmp_path / "B" / "Xcode.app", (26, 4), "26E1", (27, 0))
    for copy in (newest, picked):
        copy.devicectl.parent.mkdir(parents=True, exist_ok=True)
        copy.devicectl.write_bytes(bytes.fromhex("cffaedfe") + b"\0" * 8)
    monkeypatch.setattr(checklist, "find_xcodes", lambda runner: [newest, picked])
    answers = {"A": _Devicectl([SIGNED_ID], fails=True, tvos="27.0"), "B": _Devicectl([], tvos="27.0")}

    class Router:
        def run(self, cmd, **kw):
            return answers["A" if "/A/" in cmd[0] else "B"].run(cmd, **kw)

    monkeypatch.setattr(checklist, "make_runner", lambda: Router())

    events = _run_quiet(cfg, monkeypatch, if_installed=True)

    assert len(answers["B"].asked()) == 1 and answers["A"].asked() == [], "asked the Xcode that signs"
    assert events[-1]["not_on_tv"] is True and signs == [], "B answered: the TV doesn't have it"


def test_if_installed_keeps_a_raising_check_from_blocking_and_says_why(
        tmp_path: Path, monkeypatch, capsys) -> None:
    """The catch is broad (a renewal never stops on the check), so the cause
    rides on the warning's `detail`, apart from its fixed sentence."""
    from graft_ipa.xcode_tv import checklist

    cfg, archive, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30), app_id=SIGNED_ID)
    signs: list[Path] = []
    installs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, installs)

    def broken(*a, **k):
        raise RuntimeError("a renamed helper\nsecond line")

    monkeypatch.setattr(checklist, "select_copy", broken)
    _xcode(monkeypatch, tmp_path, _Devicectl([]))
    capsys.readouterr()

    events = _run_quiet(cfg, monkeypatch, if_installed=True)

    (warning,) = [e for e in events if e["type"] == "log" and e.get("source") == "warning"]
    assert warning["line"] == CANT_ASK
    assert warning["detail"] == "RuntimeError: a renamed helper"
    assert "RuntimeError" in capsys.readouterr().err
    assert signs == [archive] and len(installs) == 1, "the re-sign goes on"
    assert events[-1]["ok"] is True


def test_without_if_installed_xcode_is_never_asked(tmp_path: Path, monkeypatch) -> None:
    """Re-sign (the button), Re-install and Update put the app back: the
    person asked for them."""
    from graft_ipa.xcode_tv import xcode_devices

    cfg, archive, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30), app_id=SIGNED_ID)
    signs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, [])
    _xcode(monkeypatch, tmp_path, None)
    monkeypatch.setattr(xcode_devices, "tv_has_app", lambda *a, **k: pytest.fail("tv_has_app was called"))

    events = _run_quiet(cfg, monkeypatch)
    assert signs == [archive]
    assert events[-1]["ok"] is True and "not_on_tv" not in events[-1]
    cli_mod._do_resign_tv(cfg, APP, device=TV, emitter=None)
    assert signs == [archive, archive]


def test_if_installed_asks_only_after_the_tv_answers(tmp_path: Path, monkeypatch) -> None:
    """A TV that's off is waited for as before: Xcode isn't asked first."""
    cfg, _, _ = _installed(tmp_path, expires=datetime.now(UTC) - timedelta(minutes=30), app_id=SIGNED_ID)
    signs: list[Path] = []
    _stub(monkeypatch, cfg, datetime.now(UTC) + timedelta(days=7), signs, [])
    monkeypatch.setattr(cli_mod, "_tv_answers", lambda udid, **_: False)
    _xcode(monkeypatch, tmp_path, None)

    end = _run_quiet(cfg, monkeypatch, if_installed=True)[-1]
    assert end["waiting"] is True and "not_on_tv" not in end
    assert signs == []


def test_if_installed_is_resign_tvs_alone(temp_config_env: Path, monkeypatch) -> None:
    """`--resign-tv … --if-installed` reaches the re-sign with it; beside any
    other verb it's refused, as every modifier a verb would drop is."""
    from typer.testing import CliRunner

    seen: list[dict] = []
    monkeypatch.setattr(cli_mod, "_do_resign_tv", lambda cfg, app, **kw: seen.append({"app": app, **kw}))
    args = ["--config", str(temp_config_env), "--resign-tv", APP, "--device", TV]
    assert CliRunner().invoke(cli_mod.app, args + ["--if-installed"]).exit_code == 0
    assert CliRunner().invoke(cli_mod.app, args).exit_code == 0
    assert [(s["app"], s["device"], s["if_installed"]) for s in seen] == [(APP, TV, True), (APP, TV, False)]

    refused = CliRunner().invoke(cli_mod.app, ["--config", str(temp_config_env), "--staged-ipas", "--if-installed"])
    assert refused.exit_code == 2 and "--if-installed" in refused.output
    assert len(seen) == 2


def test_if_installed_is_described_with_its_help() -> None:
    from typer.main import get_command

    params = {opt: p for p in get_command(cli_mod.app).params for opt in getattr(p, "opts", [])}
    assert params["--if-installed"].help == ("With --resign-tv: re-sign only if the Apple TV still has the app "
                                             "(asks Xcode). The automatic re-sign uses it.")
    assert cli_mod._MODIFIERS["if_installed"] == "--if-installed"


# MARK: the verb


def test_resign_tv_is_a_verb_with_its_flags_described() -> None:
    flags = {v.flag for v in cli_mod._VERBS if hasattr(v, "flag")}
    assert "--resign-tv" in flags


# MARK: helpers


def _config(tmp_path: Path, *, free: bool = True) -> Config:
    return Config(
        path=tmp_path / "config.yaml", signing=None,
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built",
        tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={APP: AppConfig(
            name=APP, bundle_id="com.example.app", preferred_version="latest", tweaks=[],
            cyan=CyanOptions(display_name="Example"), delivery="sideload", platform="tvos")},
        default_tv_udid=TV, xcode_tv=XcodeTVConfig(team_id=TEAM),
    )


def _signed(ends: datetime, ipa_out: Path) -> TVSigned:
    ipa_out.parent.mkdir(parents=True, exist_ok=True)
    ipa_out.write_bytes(b"signed")
    return TVSigned(output_ipa=ipa_out, team_id=TEAM, expires=ends, ids={}, dropped=())


def _installed(tmp_path: Path, *, expires: datetime | None, build_expires: datetime | None = None,
               app_id: str | None = None, name: str = "example_1.0.ipa") -> tuple[Config, Path, BuildLog]:
    """A free config whose tvOS app was built and installed on TV, its archive
    on disk, its delivery recorded with `expires` (None: not through Xcode).
    `app_id`: the bundle ID the archive's Info.plist holds, as signing left it;
    with none, the Info.plist doesn't read."""
    cfg = _config(tmp_path)
    cfg.built_dir.mkdir(parents=True, exist_ok=True)
    archive = cfg.built_dir / name
    info = plistlib.dumps({"CFBundleIdentifier": app_id, "CFBundleShortVersionString": "1.0",
                           "CFBundleExecutable": "Example"}) if app_id else b"x"
    with zipfile.ZipFile(archive, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", info)
    log = BuildLog(cfg.state_dir / "log.sqlite")
    log.record(app=APP, bundle_id="com.example.app", version="1.0", tweaks=[], ipa_path=archive,
               signing_team=TEAM, udid=TV, success=True, delivery="sideload",
               profile_expires=expiry.to_iso(build_expires) if build_expires else None)
    if expires is not None or build_expires is None:
        _deliver(log, expires=expiry.to_iso(expires) if expires else None, sha=sha256_of(archive))
    return cfg, archive, log


def _build_id(cfg: Config) -> int:
    with sqlite3.connect(cfg.state_dir / "log.sqlite") as conn:
        return int(conn.execute("SELECT MAX(id) FROM builds").fetchone()[0])


def _stub(monkeypatch, cfg: Config, ends: datetime, signs: list, installs: list, on_install=None) -> None:
    """Signing answers `ends` and writes b"signed"; installing records the file."""
    def sign_for_tv(cfg_, app, ipa_in, ipa_out, **kw):
        signs.append(ipa_in)
        return _signed(ends, ipa_out)

    class Done:
        stdout = stderr = ""

    def install(path, **kw):
        installs.append(path)
        assert kw.get("free_signed") is True, "a free-signed install says the free-app limit as one"
        if on_install:
            on_install(path)
        return Done()

    class Target:
        name, transport, platform = "Example TV", "network", "tvos"
        label = "Example TV"

        def __init__(self, udid=TV):
            self.udid = udid

    monkeypatch.setattr(build, "sign_for_tv", sign_for_tv)
    monkeypatch.setattr(cli_mod, "install", install)
    # The TV answers `--resign-tv`'s browse.
    monkeypatch.setattr(cli_mod, "_tv_answers", lambda udid, **_: True)
    monkeypatch.setattr(cli_mod, "resolve_target", lambda *a, explicit_udid=None, **k: Target(explicit_udid or TV))
    import graft_ipa.installer as installer
    monkeypatch.setattr(installer, "resolve_tv", lambda cfg, udid=None, *a, **k: Target(udid or TV))


def _inputs():
    from graft_ipa.delivery import InputsDigest
    return InputsDigest(digest="d", version=1, bundle_id="com.example.app", cyan={}, tweaks=(),
                        source_version="1.0", delivery="sideload")
