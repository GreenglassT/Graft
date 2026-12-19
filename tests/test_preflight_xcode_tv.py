"""The pre-flight for an Apple TV app on a free Apple ID, signed through the
person's own Xcode: the TV's own rows, then Xcode's six setup rows
(`xcode_tv.checklist`), and no signing files, which Xcode has. A paid
config and a free one without `xcode_tv` keep their rows. The checklist and
the TV's answers are stand-ins: nothing runs Xcode or reaches a device."""

from __future__ import annotations

from pathlib import Path

import pytest

from graft_ipa import preflight
from graft_ipa.appletv.facts import TVFacts
from graft_ipa.config import AppConfig, Config, CyanOptions, XcodeTVConfig
from graft_ipa.xcode_tv import checklist
from graft_ipa.xcode_tv.checklist import Checklist, Row
from graft_ipa.xcode_tv.xcode import XcodeCopy

TEAM = "ABCDE12345"
TV = "0000XXXX-XXXXXXXXXXXXXX0A"
LABELS = list(checklist.LABELS.values())


def _app(**over) -> AppConfig:
    fields = dict(name="tvexample", bundle_id="com.example.app", preferred_version="latest", tweaks=[],
                  cyan=CyanOptions(display_name="Example"), delivery="sideload", platform="tvos")
    fields.update(over)
    return AppConfig(**fields)


def _config(tmp_path: Path, *, xcode_tv: bool = True, apps: dict | None = None) -> Config:
    return Config(
        path=tmp_path / "config.yaml", signing=None, cache_dir=tmp_path / "cache",
        built_dir=tmp_path / "built", tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={"tvexample": _app()} if apps is None else apps,
        xcode_tv=XcodeTVConfig(team_id=TEAM) if xcode_tv else None,
    )


def _facts(developer_mode: bool | None = True) -> TVFacts:
    return TVFacts(udid=TV, name="Example TV", product_type="AppleTV14,1",
                   model="Apple TV 4K (3rd generation)", os_version="27.0", build_version="24J000",
                   device_class="AppleTV", developer_mode=developer_mode)


@pytest.fixture
def xcode(tmp_path: Path, monkeypatch):
    """The checklist, made up: Xcode never opened. Records what it was asked."""
    asked: list[dict] = []
    copy = XcodeCopy(tmp_path / "Xcode.app", (26, 2), "17C52", (26, 2))

    def run_checklist(cfg, tv_udid, *, runner, workdir):
        asked.append({"tv": tv_udid, "workdir": workdir, "there": workdir.is_dir()})
        rows = [Row("xcode", True, LABELS[0], None, None),
                Row("first-launch", False, LABELS[1], checklist.FIX_OPEN_XCODE, "open-xcode"),
                Row("apple-id", False, LABELS[2], checklist.FIX_ADD_ID, "open-xcode"),
                Row("tv-in-graft", True, LABELS[3], None, None),
                Row("tv-in-xcode", False, LABELS[4], checklist.FIX_PAIR_26, None, waiting=True),
                Row("tvos-supported", False, LABELS[5], checklist.FIX_TVOS_WAITS, None, waiting=True)]
        return Checklist(rows, False, copy, None, [])

    monkeypatch.setattr(checklist, "run_checklist", run_checklist)
    tools: list[list[str]] = []
    monkeypatch.setattr(preflight, "check_tools", lambda names=None: tools.append(list(names or [])) or [])
    return {"asked": asked, "tools": tools}


def test_preflight_free_tv_rows(tmp_path, xcode) -> None:
    cfg = _config(tmp_path)
    rows = preflight.run_all_checks(cfg, delivery="sideload", will_install=True, app=cfg.apps["tvexample"],
                                    target=TV, tv=preflight.TVProbe(facts=_facts()))
    assert [r.name for r in rows] == [
        preflight.TV_REACHABLE_CHECK_NAME, preflight.TV_DEVELOPER_MODE_CHECK_NAME, *LABELS]
    # No signing-file rows: Xcode has the key. No zsign either: codesign signs.
    assert xcode["tools"] == [["cyan", "security"]]
    # Each fix is the row's hint, each action its key. A row waiting on an
    # earlier one says what to do too, never a bare label (spec §5.2's
    # amendment), with no action; it stays a failing row, as before.
    opened = rows[3]
    assert (opened.ok, opened.hint, opened.action_key) == (False, checklist.FIX_OPEN_XCODE, "open-xcode")
    assert (rows[4].ok, rows[4].hint, rows[4].action_key) == (False, checklist.FIX_ADD_ID, "open-xcode")
    assert [(r.ok, r.hint, r.action_key, r.status) for r in rows[6:]] == [
        (False, checklist.FIX_PAIR_26, None, opened.status),
        (False, checklist.FIX_TVOS_WAITS, None, opened.status)]
    assert preflight.first_fix([r for r in rows if not r.ok]) == checklist.FIX_OPEN_XCODE
    (asked,) = xcode["asked"]
    assert asked["tv"] == TV and asked["there"]
    assert asked["workdir"].parent == cfg.cache_dir / "xcode-tv" and not asked["workdir"].exists()


def test_a_tv_with_developer_mode_off_says_so_before_xcode_s_rows(tmp_path, xcode) -> None:
    cfg = _config(tmp_path)
    rows = preflight.run_all_checks(cfg, delivery="sideload", will_install=True, app=cfg.apps["tvexample"],
                                    target=TV, tv=preflight.TVProbe(facts=_facts(developer_mode=False)))
    failed = [r for r in rows if not r.ok]
    assert failed[0].name == preflight.TV_DEVELOPER_MODE_CHECK_NAME
    assert preflight.first_fix(failed) == preflight.TV_DEVELOPER_MODE_OFF


def test_a_tv_that_doesn_t_answer_is_the_first_fix(tmp_path, xcode) -> None:
    cfg = _config(tmp_path)
    gone = "Couldn't reach Example TV. Make sure it's on and on the same network as this Mac."
    rows = preflight.run_all_checks(cfg, delivery="sideload", will_install=True, app=cfg.apps["tvexample"],
                                    target=TV, tv=preflight.TVProbe(problem=gone))
    assert rows[0].name == preflight.TV_REACHABLE_CHECK_NAME
    assert preflight.first_fix([r for r in rows if not r.ok]) == gone


def test_a_build_that_installs_nothing_still_asks_xcode(tmp_path, xcode) -> None:
    cfg = _config(tmp_path)
    rows = preflight.run_all_checks(cfg, delivery="sideload", will_install=False, app=cfg.apps["tvexample"])
    assert [r.name for r in rows] == LABELS
    assert xcode["asked"][0]["tv"] is None, "the checklist finds the TV a build would sign for"


def test_check_app_deliveries_no_longer_flags_a_tv_app_through_xcode(tmp_path) -> None:
    assert preflight.check_app_deliveries(_config(tmp_path)) == []
    # Without the opt-in, and for an iPhone app, a free config still refuses Sideload.
    (row,) = preflight.check_app_deliveries(_config(tmp_path, xcode_tv=False))
    assert row.name == "app 'tvexample'" and not row.ok
    (phone,) = preflight.check_app_deliveries(_config(tmp_path, apps={"example": _app(name="example",
                                                                                      platform="ios")}))
    assert phone.name == "app 'example'" and not phone.ok


def test_check_s_row_for_a_tv_app_before_xcode_s_setup_points_at_the_setup(tmp_path) -> None:
    """The row says the app builds through Xcode once its setup is done, and
    where to see what's left: never that a free Apple ID can't build it, nor
    the switch to LiveContainer the CLI refuses for an Apple TV app. An
    iPhone app's row keeps its switch."""
    (row,) = preflight.check_app_deliveries(_config(tmp_path, xcode_tv=False))
    assert row.detail == "Apple TV app 'tvexample' builds through Xcode once the Apple TV setup is done"
    assert row.hint == ("`graft --xcode-tv-status` lists what's left; in Graft.app, Settings \u203a Apple TV "
                        "walks you through it")
    assert "livecontainer" not in row.hint.lower() and "paid" not in f"{row.detail} {row.hint}"
    (phone,) = preflight.check_app_deliveries(_config(tmp_path, apps={"example": _app(name="example",
                                                                                      platform="ios")}))
    assert "--delivery livecontainer" in phone.hint and "needs a paid" in phone.detail


def test_check_on_a_free_config_lists_xcode_s_rows_for_its_tv_app(tmp_path, xcode, monkeypatch) -> None:
    monkeypatch.setattr(preflight, "list_connected_devices", lambda: [])
    rows = preflight.run_free_account_checks(_config(tmp_path), installed_apps=lambda udid: [])
    names = [r.name for r in rows]
    assert names[-6:] == LABELS
    assert not any(r.name.startswith("app '") for r in rows)
    assert xcode["asked"][0]["tv"] is None


@pytest.mark.parametrize("config", [
    {"xcode_tv": False},
    {"apps": {"example": _app(name="example", platform="ios", delivery="livecontainer")}},
])
def test_check_on_any_other_free_config_is_as_it_was(tmp_path, xcode, monkeypatch, config) -> None:
    monkeypatch.setattr(preflight, "list_connected_devices", lambda: [])
    rows = preflight.run_free_account_checks(_config(tmp_path, **config), installed_apps=lambda udid: [])
    assert not set(LABELS) & {r.name for r in rows}
    assert xcode["asked"] == []


def test_first_fix_is_the_first_row_to_do_never_a_waiting_one(tmp_path, monkeypatch) -> None:
    """With the waiting rows' fixes as hints, the build's refusal is still
    the first row to do: the waiting rows come after the row they wait on
    (`checklist`), so `first_fix` never reaches one."""
    copy = XcodeCopy(tmp_path / "Xcode.app", (26, 2), "17C52", (26, 2))
    rows = [Row("xcode", True, LABELS[0], None, None),
            Row("first-launch", True, LABELS[1], None, None),
            Row("apple-id", True, LABELS[2], None, None),
            Row("tv-in-graft", False, LABELS[3], checklist.FIX_ADD_TV, "add-apple-tv"),
            Row("tv-in-xcode", False, LABELS[4], checklist.FIX_PAIR_26, None, waiting=True),
            Row("tvos-supported", False, LABELS[5], checklist.FIX_TVOS_WAITS, None, waiting=True)]
    monkeypatch.setattr(checklist, "run_checklist", lambda cfg, tv, *, runner, workdir: Checklist(
        rows, False, copy, None, []))
    checked = preflight.check_xcode_tv(_config(tmp_path), None)
    assert [r.hint for r in checked][3:] == [checklist.FIX_ADD_TV, checklist.FIX_PAIR_26, checklist.FIX_TVOS_WAITS]
    assert preflight.first_fix([r for r in checked if not r.ok]) == checklist.FIX_ADD_TV
