"""A Sideload install refused with MismatchedApplicationIdentifierEntitlement:
installd won't upgrade an installed copy whose application-identifier
differs (`lc_sign`). That copy can be the App Store's, as on a device in
phase 0, or an earlier build signed with another team or profile. The build
says which when it can tell: installd's own words name both identifiers, the
delivery log knows Graft's own earlier build, or the device is asked, read
only. Otherwise the hint stays neutral, and it never claims a wildcard
profile problem.
"""

from __future__ import annotations

import asyncio
import json
import sqlite3
import time
from io import StringIO
from pathlib import Path
from unittest.mock import AsyncMock, MagicMock, patch

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import developer_mode, device_info, installer
from graft_ipa.build_log import BuildLog
from graft_ipa.config import AppConfig, Config, CyanOptions, SigningConfig
from graft_ipa.errors import InstallError
from graft_ipa.json_output import JsonEmitter

UDID = "0000XXXX-XXXXXXXXXXXXXX05"
TARGET = cli_mod.Target(UDID, "Example iPad", "usb")
REFUSED = "AppInstallError: MismatchedApplicationIdentifierEntitlement"

#: installd's own words, as pymobiledevice3 passes them on.
WITH_IDS = (
    "AppInstallError: MismatchedApplicationIdentifierEntitlement: Upgrade's "
    "application-identifier entitlement string (ABCDE12345.com.example.app) does not match "
    "installed application's application-identifier string (FGHIJ67890.com.example.app); "
    "rejecting upgrade."
)

FALLBACK = (
    "MismatchedApplicationIdentifierEntitlement — a copy of this app signed differently may "
    "already be installed on the device (the App Store's, or an earlier build signed with "
    "another team or profile); if so, delete it and install again"
)
HEAD = (
    "a copy of this app signed differently is already installed on the device (the App "
    "Store's, or an earlier build signed with another team or profile)"
)
INSTALLED_APP = f"{HEAD}: delete it, or turn off Keep bundle id in Edit App to install alongside it"
INSTALLED_TERMINAL = (
    f"{HEAD}: delete it, or run `graft --set-app-options --app example --no-keep-bundle-id` "
    "to install alongside it"
)
INSTALLED_RENAMED = f"{HEAD}: delete it, then build again"
EARLIER = (
    "an earlier build of this app from Graft, signed with team FGHIJ67890, is installed on "
    "the device, and this one is signed with team ABCDE12345: delete it on the device, then "
    "build again"
)


# ---- the words ----

def test_the_refusal_alone_says_may_and_names_no_profile_cause() -> None:
    assert installer._install_hint(REFUSED) == FALLBACK
    assert installer._install_hint(WITH_IDS) == FALLBACK
    assert "wildcard" not in FALLBACK and "profile may not" not in FALLBACK


def test_installds_words_name_both_identifiers() -> None:
    assert installer.refused_identifiers(WITH_IDS) == (
        "ABCDE12345.com.example.app", "FGHIJ67890.com.example.app")
    assert installer.refused_identifiers(REFUSED) is None


def test_a_refusal_carries_installds_words() -> None:
    refused = installer.refusal(WITH_IDS)
    assert (refused.message, refused.hint, refused.output) == (
        "installing on the device failed", FALLBACK, WITH_IDS)


def test_the_earlier_build_words_name_both_teams_and_no_flag() -> None:
    said = installer.earlier_build_hint(was_team="FGHIJ67890", now_team="ABCDE12345")
    assert said == EARLIER
    assert "Keep bundle id" not in said and "--" not in said


@pytest.mark.parametrize("keep_bundle_id, terminal, said", [
    (True, False, INSTALLED_APP),
    (True, True, INSTALLED_TERMINAL),
    (False, False, INSTALLED_RENAMED),
    (False, True, INSTALLED_RENAMED),
])
def test_installed_copy_hint(keep_bundle_id: bool, terminal: bool, said: str) -> None:
    assert installer.installed_copy_hint(
        "example", keep_bundle_id=keep_bundle_id, terminal=terminal) == said


def test_the_apps_words_name_no_flag() -> None:
    assert "--" not in installer.installed_copy_hint("example", keep_bundle_id=True, terminal=False)


def test_terminal_quotes_the_app_name() -> None:
    said = installer.installed_copy_hint("my app", keep_bundle_id=True, terminal=True)
    assert "--app 'my app' --no-keep-bundle-id" in said


# ---- the lookup ----

def _device(answer):
    """`create_using_usbmux` and `InstallationProxyService` stand-ins; `answer`
    is the lookup's result, or an async function standing in for it."""
    lock = MagicMock()
    lock.close = AsyncMock()
    proxy = MagicMock()
    proxy.lookup = answer if callable(answer) else AsyncMock(return_value=answer)
    proxy.close = AsyncMock()
    return AsyncMock(return_value=lock), MagicMock(return_value=proxy), lock, proxy


@pytest.mark.parametrize("answer, installed", [
    ({"com.example.app": {"CFBundleIdentifier": "com.example.app"}}, True),
    ({"COM.Example.App": {}}, True),
    ({}, False),
    (None, None),  # no LookupResult: no answer
])
def test_is_installed_answers_from_one_lookup(monkeypatch, answer, installed) -> None:
    create, proxy_cls, lock, proxy = _device(answer)
    monkeypatch.setattr(device_info, "create_using_usbmux", create)
    monkeypatch.setattr(device_info, "InstallationProxyService", proxy_cls)
    assert device_info.is_installed(UDID, "com.example.app") is installed
    create.assert_awaited_once_with(serial=UDID, autopair=False)
    asked = proxy.lookup.await_args.args[0]
    assert asked["BundleIDs"] == ["com.example.app"]
    proxy.close.assert_awaited_once()
    lock.close.assert_awaited_once()


def test_is_installed_says_none_when_the_device_cant_be_asked(monkeypatch) -> None:
    monkeypatch.setattr(device_info, "create_using_usbmux", AsyncMock(side_effect=OSError("gone")))
    assert device_info.is_installed(UDID, "com.example.app") is None


def test_is_installed_says_none_when_the_lookup_hangs(monkeypatch) -> None:
    async def slow(options):
        await asyncio.sleep(0.5)
        return {"com.example.app": {}}

    create, proxy_cls, *_ = _device(slow)
    monkeypatch.setattr(device_info, "create_using_usbmux", create)
    monkeypatch.setattr(device_info, "InstallationProxyService", proxy_cls)
    monkeypatch.setattr(device_info, "DEVELOPER_MODE_SECONDS", 0.05)
    started = time.monotonic()
    assert device_info.is_installed(UDID, "com.example.app") is None
    assert time.monotonic() - started < 0.4


# ---- the build ----

def _cfg(tmp_path: Path, *, keep_bundle_id: bool) -> Config:
    return Config(
        path=tmp_path / "config.yaml",
        signing=SigningConfig(cert=tmp_path / "cert.p12", cert_password_env="X",
                              profile=tmp_path / "profile", team_id="ABCDE12345"),
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built", tweaks_dir=tmp_path / "tweaks",
        state_dir=tmp_path / "state",
        apps={"example": AppConfig(name="example", bundle_id="com.example.app",
                                   preferred_version="latest", tweaks=[],
                                   cyan=CyanOptions(keep_bundle_id=keep_bundle_id),
                                   delivery="sideload")},
    )


def _build(tmp_path: Path, *, is_installed, keep_bundle_id: bool = True, json_mode: bool = True,
           installd_said: str = REFUSED, earlier_teams: tuple[str, ...] = (),
           ) -> tuple[list[dict], InstallError]:
    """A real-mode Sideload build, signed by team ABCDE12345, whose install
    installd refuses with `installd_said`, and `device_info.is_installed` as
    given. `earlier_teams`: the teams of Graft's earlier builds installed on
    the device, oldest first, in its log. Returns the events and the error
    the build raised, which must be the install's own."""
    cfg = _cfg(tmp_path, keep_bundle_id=keep_bundle_id)
    source = tmp_path / "in.ipa"
    source.write_bytes(b"PK\x03\x04 an ipa")
    cached = MagicMock(path=source, version="1.0")
    cyan = MagicMock()
    cyan.return_value.configure_mock(output_ipa=tmp_path / "tweaked.ipa", stdout="", stderr="")

    def zsign(c, tweaked, signed, **kw):
        signed.write_bytes(b"signed")
        return MagicMock(profile_notes=(), unregistered_devices=(), stdout="", stderr="",
                         team_id="ABCDE12345", cert_subject="x", expiry="x")

    refused = installer.refusal(installd_said)
    log = BuildLog(tmp_path / "log.sqlite")
    for team in earlier_teams:
        log.record(app="example", bundle_id="com.example.app", version="0.9", tweaks=[],
                   ipa_path=None, signing_team=team, udid=UDID, success=True, delivery="sideload")
    out = StringIO()
    raised = None
    with patch.object(cli_mod, "run_all_checks", return_value=[]), \
         patch.object(cli_mod, "resolve_target", return_value=TARGET), \
         patch.object(cli_mod, "acquire_ipa", return_value=cached), \
         patch.object(cli_mod, "_without_account_data", return_value=source), \
         patch.object(cli_mod.min_ios, "refuse_if_below"), \
         patch.object(developer_mode, "needed", return_value=False), \
         patch.object(cli_mod, "run_cyan", cyan), \
         patch.object(cli_mod, "run_zsign", side_effect=zsign), \
         patch.object(cli_mod, "install", side_effect=refused), \
         patch.object(device_info, "is_installed", is_installed):
        try:
            cli_mod._build_one(
                cfg=cfg, log=log, app_name="example", dry_run=False,
                skip_install=False, skip_decrypt_check=True, verbose=False, device=None,
                emitter=JsonEmitter(stream=out) if json_mode else None,
            )
        except BaseException as e:  # the build raises its failure after build-end
            raised = e
    assert raised is refused, "the build's own failure, never the lookup's"
    return [json.loads(line) for line in out.getvalue().splitlines() if line.strip()], refused


def _end(events: list[dict]) -> dict:
    ends = [e for e in events if e["type"] == "build-end"]
    assert len(ends) == 1 and ends[0]["ok"] is False
    return ends[0]


def test_installed_names_the_copy_in_the_apps_words(tmp_path: Path) -> None:
    events, raised = _build(tmp_path, is_installed=lambda udid, bundle_id: True)
    assert raised.hint == INSTALLED_APP
    assert INSTALLED_APP in _end(events)["error"]


def test_installed_names_the_copy_in_terminals_words(tmp_path: Path) -> None:
    _, raised = _build(tmp_path, is_installed=lambda udid, bundle_id: True, json_mode=False)
    assert raised.hint == INSTALLED_TERMINAL


def test_installed_with_keep_bundle_id_off_says_delete_that_copy(tmp_path: Path) -> None:
    _, raised = _build(tmp_path, is_installed=lambda udid, bundle_id: True, keep_bundle_id=False)
    assert raised.hint == INSTALLED_RENAMED


@pytest.mark.parametrize("keep_bundle_id, signed_as", [
    (True, "com.example.app"),
    (False, "com.example.app.plus"),
])
def test_it_asks_the_target_for_the_id_the_app_was_signed_as(
    tmp_path: Path, keep_bundle_id: bool, signed_as: str,
) -> None:
    asked: list[tuple[str, str]] = []
    _build(tmp_path, keep_bundle_id=keep_bundle_id,
           is_installed=lambda udid, bundle_id: asked.append((udid, bundle_id)) or False)
    assert asked == [(UDID, signed_as)]


def test_not_installed_keeps_the_fallback(tmp_path: Path) -> None:
    events, raised = _build(tmp_path, is_installed=lambda udid, bundle_id: False)
    assert raised.hint == FALLBACK
    assert FALLBACK in _end(events)["error"]


def test_no_answer_keeps_the_fallback(tmp_path: Path) -> None:
    events, raised = _build(tmp_path, is_installed=lambda udid, bundle_id: None)
    assert raised.hint == FALLBACK
    assert FALLBACK in _end(events)["error"]


def test_a_lookup_that_fails_leaves_the_build_as_it_was(tmp_path: Path, monkeypatch) -> None:
    # The real lookup, on a device that can't be reached any more.
    monkeypatch.setattr(device_info, "create_using_usbmux", AsyncMock(side_effect=OSError("gone")))
    events, raised = _build(tmp_path, is_installed=device_info.is_installed)
    assert raised.hint == FALLBACK
    end = _end(events)
    assert end["error"] == f"installing on the device failed\n  hint: {FALLBACK}"


def test_another_refusal_asks_no_device(tmp_path: Path) -> None:
    _, raised = _build(tmp_path, installd_said="DeviceLocked",
                       is_installed=lambda udid, bundle_id: pytest.fail("the device was asked"))
    assert raised.hint == "the device is locked — unlock it and re-run."


def NOT_ASKED(udid: str, bundle_id: str) -> None:  # noqa: N802 - read as a value
    pytest.fail("the device was asked")


def test_installds_two_identifiers_say_so_without_asking_the_device(tmp_path: Path) -> None:
    events, raised = _build(tmp_path, installd_said=WITH_IDS, is_installed=NOT_ASKED)
    assert raised.hint == INSTALLED_APP
    assert INSTALLED_APP in _end(events)["error"]


def test_two_identical_identifiers_say_nothing_and_the_device_is_asked(tmp_path: Path) -> None:
    same = WITH_IDS.replace("FGHIJ67890.com.example.app", "ABCDE12345.com.example.app")
    asked: list = []
    _, raised = _build(tmp_path, installd_said=same,
                       is_installed=lambda udid, bundle_id: asked.append(bundle_id) or False)
    assert asked == ["com.example.app"] and raised.hint == FALLBACK


@pytest.mark.parametrize("json_mode", [True, False])
def test_grafts_own_earlier_build_by_another_team_is_named(tmp_path: Path, json_mode: bool) -> None:
    _, raised = _build(tmp_path, earlier_teams=("ABCDE12345", "FGHIJ67890"), json_mode=json_mode,
                       is_installed=NOT_ASKED)
    assert raised.hint == EARLIER


def test_grafts_earlier_build_by_this_team_isnt_the_cause(tmp_path: Path) -> None:
    _, raised = _build(tmp_path, earlier_teams=("FGHIJ67890", "ABCDE12345"),
                       is_installed=lambda udid, bundle_id: True)
    assert raised.hint == INSTALLED_APP


def test_a_copy_installd_says_another_team_signed_isnt_grafts_earlier_build(tmp_path: Path) -> None:
    other = WITH_IDS.replace("FGHIJ67890.com.example.app", "KLMNO24680.com.example.app")
    _, raised = _build(tmp_path, earlier_teams=("FGHIJ67890",), installd_said=other,
                       is_installed=NOT_ASKED)
    assert raised.hint == INSTALLED_APP


def test_last_sideload_team_reads_the_newest_installed_build(tmp_path: Path) -> None:
    log = BuildLog(tmp_path / "log.sqlite")
    assert log.last_sideload_team("example", UDID) is None
    common = dict(app="example", bundle_id="com.example.app", version="1", tweaks=[], ipa_path=None)
    log.record(**common, signing_team="FGHIJ67890", udid=UDID, success=True, delivery="sideload")
    log.record(**common, signing_team="KLMNO24680", udid=UDID, success=False, delivery="sideload")
    log.record(**common, signing_team="KLMNO24680", udid="0000XXXX-XXXXXXXXXXXXXX06", success=True,
               delivery="sideload")
    log.record(**common, signing_team=None, udid=UDID, success=True, delivery="livecontainer")
    log.record(**common, signing_team="KLMNO24680", udid=UDID, success=True, delivery="sideload",
               target="mac")
    assert log.last_sideload_team("example", UDID) == "FGHIJ67890"
    assert log.last_sideload_team("example", UDID.lower()) == "FGHIJ67890"
    assert log.last_sideload_team("other", UDID) is None


def test_a_log_that_cant_be_read_leaves_the_rest_to_say(tmp_path: Path, monkeypatch) -> None:
    def locked(self, app: str, udid: str) -> None:
        raise sqlite3.OperationalError("database is locked")

    monkeypatch.setattr(BuildLog, "last_sideload_team", locked)
    _, raised = _build(tmp_path, is_installed=lambda udid, bundle_id: True)
    assert raised.hint == INSTALLED_APP
