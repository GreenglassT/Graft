"""The readiness record (spec §4.1 `jit-check`, §6): checks in order, which
block, the one-line summary, the app's signals, and what the device said.
The device read itself is a stand-in (`DeviceFacts`)."""

from __future__ import annotations

from pathlib import Path

import pytest

from graft_ipa import cyan_runner
from graft_ipa.config import AppConfig, CyanOptions
from graft_ipa.jit import readiness

UDID = "0000XXXX-XXXXXXXXXXXXJIT1"
LC = "com.kdt.livecontainer.ABCDE12345"


def facts(**changes) -> readiness.DeviceFacts:
    base = dict(udid=UDID, reachable=True, name="Example iPhone", ios_version="26.1",
                product_type="iPhone16,1", connection="usb", developer_mode=True, ddi_mounted=False,
                apps={"com.example.app": {"CFBundleIdentifier": "com.example.app"}})
    return readiness.DeviceFacts(**{**base, **changes})


def target(**changes) -> readiness.Target:
    base = dict(name="example", display="Example", bundle_id="com.example.app", delivery="sideload",
                get_task_allow=True)
    return readiness.Target(**{**base, **changes})


def check(f=None, t=None, tmp_path: Path | None = None, **kw) -> readiness.JitCheck:
    state = (tmp_path or Path("/nonexistent")) / "state"
    return readiness.check(f or facts(), t if t is not None else target(), state_dir=state,
                           cache_dir=None, team=None, free_account=False, **kw)


def keys(c: readiness.JitCheck) -> list[str]:
    return [row.key for row in c.checks]


def test_a_ready_device_and_app() -> None:
    c = check()
    assert c.ready and c.summary == "Ready"
    assert keys(c) == ["usb", "ios", "developer-mode", "app-installed", "get-task-allow", "ddi", "txm"]
    e = c.event()
    assert (e["txm"], e["txm_source"], e["ddi"], e["ddi_persists"]) == (True, "table", "not-mounted",
                                                                       "until-restart")
    assert e["app"]["installed"] is True and e["app"]["get_task_allow_source"] == "profile"


@pytest.mark.parametrize("changes, first", [
    ({"connection": "network"}, "usb"),
    ({"ios_version": "17.2"}, "ios"),
    ({"developer_mode": False}, "developer-mode"),
    ({"apps": {}}, "app-installed"),
])
def test_what_blocks(changes, first) -> None:
    c = check(facts(**changes))
    failing = [row for row in c.checks if not row.ok and row.blocking]
    assert not c.ready and failing[0].key == first
    assert c.summary.startswith(failing[0].label) and len(c.summary) <= 150


def test_a_profile_that_says_no_to_debugging_blocks_and_names_edit_app() -> None:
    c = check(t=target(get_task_allow=False))
    row = next(r for r in c.checks if r.key == "get-task-allow")
    assert not row.ok and row.blocking and "Edit App" in row.fix


def test_unknown_developer_mode_and_unknown_debugging_don_t_block() -> None:
    c = check(facts(developer_mode=None), target(get_task_allow=None))
    assert c.ready


def test_the_device_s_own_entitlements_answer_when_the_profile_can_t() -> None:
    f = facts(apps={"com.example.app": {"Entitlements": {"get-task-allow": False}}})
    c = check(f, target(get_task_allow=None))
    assert c.event()["app"]["get_task_allow_source"] == "device" and not c.ready


def test_an_unreachable_device_is_one_record_that_says_so() -> None:
    c = check(readiness.DeviceFacts(udid=UDID, connection=None))
    e = c.event()
    assert (e["reachable"], e["ready"], e["ddi"], e["txm"]) == (False, False, None, None)
    assert keys(c) == ["usb"]
    assert e["app"]["installed"] is None  # unknown, never "not installed"


def test_an_untrusted_device_on_the_cable_says_to_unlock_and_trust() -> None:
    """Listed by usbmuxd, not read: a failing `reachable` row says why
    (release review J2; `tests/test_jit_read_device.py` reads it from the
    stand-ins), and the cable stays the cable."""
    c = check(readiness.DeviceFacts(udid=UDID, connection="usb", unread="not-trusted"))
    assert not c.ready and c.summary == "Unlocked and trusted: Unlock it, and tap Trust if it asks."
    assert keys(c) == ["usb", "reachable"] and c.event()["connection"] == "usb"
    assert c.event()["app"]["installed"] is None


def test_a_livecontainer_app_checks_livecontainer_not_the_guest() -> None:
    f = facts(apps={LC: {"Path": "/private/var/containers/Bundle/Application/A/LiveContainer.app",
                         "Entitlements": {"get-task-allow": True}}}, livecontainers=[LC])
    c = check(f, target(delivery="livecontainer", get_task_allow=None))
    assert "livecontainer" in keys(c) and "app-installed" not in keys(c)
    e = c.event()
    assert e["app"]["lc_bundle_id"] == LC and e["app"]["installed"] is None
    assert c.lc_path.endswith("LiveContainer.app") and c.ready


def test_no_livecontainer_on_the_device_blocks_in_the_app_s_words() -> None:
    c = check(facts(apps={}, livecontainers=[]), target(delivery="livecontainer", get_task_allow=None))
    row = next(r for r in c.checks if r.key == "livecontainer")
    assert not row.ok and row.blocking and not c.ready
    # The device page's button, by where it is: its label depends on the
    # account (Install LiveContainer… or Set up LiveContainer…).
    assert row.fix == "Set LiveContainer up on this device with the LiveContainer button on its page in Graft."
    assert row.cli_fix and "graft" in row.cli_fix  # Terminal keeps the command


def test_two_livecontainers_and_no_pin_name_edit_app_not_a_flag() -> None:
    other = "com.kdt.livecontainer.ZZZZZXXXXX"
    c = check(facts(apps={}, livecontainers=[LC, other]), target(delivery="livecontainer", get_task_allow=None))
    row = next(r for r in c.checks if r.key == "livecontainer")
    assert "--" not in row.fix and "Edit App" in row.fix


@pytest.mark.parametrize("seen, tested", [("legacy", True), ("both", True), ("universal", False),
                                          ("none", None), (None, None)])
def test_protocol_tested_follows_the_phone_tests(monkeypatch, seen, tested) -> None:
    monkeypatch.setattr(readiness, "protocol_seen", lambda _p, _c: seen)
    e = check(t=target(archive=Path("/a.ipa"))).event()
    assert (e["app"]["protocol_seen"], e["app"]["protocol_tested"]) == (seen, tested)


def test_ios_27_is_said_to_be_untested() -> None:
    assert check(facts(ios_version="27.0", product_type="iPhone16,1")).event()["ios_untested"] is True


def test_the_history_remembers_an_app_that_asked(tmp_path: Path) -> None:
    state = tmp_path / "state"
    assert not readiness.opened_before(state, UDID, "example")
    readiness.remember_success(state, UDID, "example")
    assert readiness.opened_before(state, UDID, "example")
    assert check(tmp_path=tmp_path).event()["app"]["opened_before"] is True


VERSION = "100.1 (TEST1)"
SET_UP_AT = "2026-01-02T03:04:05Z"


def _ours(tmp_path: Path, record: dict | None, **device) -> tuple[bool, str | None]:
    from graft_ipa.jit import records

    if record is not None:
        records.update(tmp_path / "state" / "jit-ddi.json", UDID, "ddi", record)
    e = check(facts(ddi_mounted=True, **device), tmp_path=tmp_path).event()
    return e["ddi_ours"], e["ddi_set_up_at"]


def test_before_ios_27_graft_s_own_mount_is_the_one_with_its_signature(tmp_path: Path) -> None:
    from graft_ipa.jit import ddi

    record = {"kind": "personalized", "build": "27B52", "signature": "abc", "image_version": VERSION,
              "set_up_at": SET_UP_AT}
    assert _ours(tmp_path, record, ddi_signature="abc") == (True, SET_UP_AT)
    # Mounted again since, by someone else: not Graft's to remove, whatever its version.
    assert _ours(tmp_path, None, ddi_signature="xyz", ddi_version=VERSION) == (False, None)
    assert ddi.mounted_by_graft(tmp_path / "state", UDID) is not None


def test_before_ios_27_a_version_alone_is_not_graft_s(tmp_path: Path) -> None:
    record = {"kind": "personalized", "build": "27B52", "signature": None, "image_version": VERSION}
    assert _ours(tmp_path, record, ddi_signature=None, ddi_version=VERSION) == (False, None)


IOS_27 = {"ios_version": "27.0", "product_type": "iPad16,1"}
CRYPTEX_RECORD = {"kind": "cryptex", "build": "27B52", "signature": None, "image_version": VERSION,
                  "cryptex": {"identifier": "com.apple.MobileAsset.DDI", "version": "1.2.3.0"},
                  "set_up_at": SET_UP_AT}


def test_on_ios_27_graft_s_record_and_the_version_the_device_reports_make_it_graft_s(tmp_path: Path) -> None:
    """The device reports no signature there: Graft's record of setting it
    up on this device, at the version it reports, is what Graft goes by."""
    assert _ours(tmp_path, CRYPTEX_RECORD, ddi_version=VERSION, **IOS_27) == (True, SET_UP_AT)


@pytest.mark.parametrize("record, version", [
    (None, VERSION),                                                       # no record
    (CRYPTEX_RECORD, "100.2 (TEST2)"),                                     # another version since
    (CRYPTEX_RECORD, None),                                                # no version reported
    ({k: v for k, v in CRYPTEX_RECORD.items() if k != "image_version"}, VERSION),  # none recorded
])
def test_on_ios_27_anything_less_is_not_graft_s(tmp_path: Path, record, version) -> None:
    assert _ours(tmp_path, record, ddi_version=version, **IOS_27) == (False, None)


def test_a_record_with_nothing_mounted_is_forgotten(tmp_path: Path) -> None:
    from graft_ipa.jit import ddi, records

    records.update(tmp_path / "state" / "jit-ddi.json", UDID, "ddi", {"kind": "personalized", "signature": "abc"})
    assert check(facts(ddi_mounted=False), tmp_path=tmp_path).event()["ddi_ours"] is False
    assert ddi.mounted_by_graft(tmp_path / "state", UDID) is None


@pytest.mark.parametrize("keep, new_id, installed", [
    (True, None, "com.example.app"),
    (False, None, "com.example.app.plus"),
    (False, "org.example.mine", "org.example.mine"),
])
def test_the_installed_bundle_id_is_cyan_s(keep, new_id, installed) -> None:
    app = AppConfig(name="example", bundle_id="com.example.app", preferred_version="latest",
                    tweaks=[], cyan=CyanOptions(keep_bundle_id=keep, new_bundle_id=new_id))
    assert cyan_runner.installed_bundle_id(app) == installed
