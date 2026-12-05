"""`readiness.read_device` against usbmuxd and lockdown stand-ins (release
review J2): a device usbmuxd lists keeps its connection when the lockdown
read fails, and the record says why, in a check row, rather than "not on
USB". Faked where `read_device` reaches out: usbmuxd's listing,
pymobiledevice3's `create_using_usbmux`, Graft's `open_lockdown`, and the
plists on a service's wire; never a hand-built record."""

from __future__ import annotations

from pathlib import Path

import pytest

from graft_ipa import developer_mode, device_session, installer
from graft_ipa.config import load_config
from graft_ipa.jit import command, diagnose, readiness
from tests.jit_fake_debugproxy import stand_in_checked  # noqa: F401  (autouse)
from tests.jit_fakes import UDID, FakeDevice
from tests.jit_lockdown_standins import FakeLockdown, mounter, never
from tests.test_jit_command import Heard
from tests.usbmux_standins import usbmux_fixture  # noqa: F401  (the `usbmux` fixture)

APP = ["com.example.app"]


def _check(facts: readiness.DeviceFacts) -> readiness.JitCheck:
    target = readiness.Target("example", "Example", "com.example.app", "sideload", True)
    return readiness.check(facts, target, state_dir=Path("/nonexistent"), cache_dir=None, team=None,
                           free_account=False)


def _row(result: readiness.JitCheck, key: str) -> readiness.Row:
    return next(r for r in result.checks if r.key == key)


def _lockdown_fails(monkeypatch, error: BaseException) -> None:
    """`--jit-check`'s read: pymobiledevice3's own lockdown, without pairing."""
    from pymobiledevice3 import lockdown

    async def create_using_usbmux(**_kw):
        raise error

    monkeypatch.setattr(lockdown, "create_using_usbmux", create_using_usbmux)


def _lockdown_is(monkeypatch, session: FakeLockdown) -> None:
    from pymobiledevice3 import lockdown

    async def create_using_usbmux(**kw):
        assert kw.get("autopair") is False  # a check never asks for Trust
        return session

    monkeypatch.setattr(lockdown, "create_using_usbmux", create_using_usbmux)


def test_a_locked_device_on_the_cable_stays_on_the_cable_and_says_why(usbmux, monkeypatch) -> None:
    from pymobiledevice3.exceptions import PasswordRequiredError

    usbmux.plug(UDID)
    _lockdown_fails(monkeypatch, PasswordRequiredError("The device is protected with a passcode."))
    facts = readiness.read_device(UDID, APP, livecontainers=False, pair=False)
    assert (facts.connection, facts.reachable, facts.unread) == ("usb", False, "locked")
    result = _check(facts)
    event = result.event()
    assert (event["connection"], event["reachable"], event["ready"]) == ("usb", False, False)
    row = _row(result, "reachable")
    assert (row.ok, row.blocking, row.detail) == (False, True, "locked")
    assert row.fix == "Unlock it, then try again."
    assert _row(result, "usb").ok and event["summary"].startswith(row.label)
    assert event["app"]["installed"] is None  # unknown, never "not installed"


def test_a_device_that_refused_trust_stays_on_the_cable_and_says_why(usbmux, monkeypatch) -> None:
    """`--jit`'s read pairs (`open_lockdown`), and a tap on Don't Trust is
    pymobiledevice3's UserDeniedPairingError."""
    from pymobiledevice3.exceptions import UserDeniedPairingError

    usbmux.plug(UDID)

    async def open_lockdown(udid, **_kw):
        raise UserDeniedPairingError()

    monkeypatch.setattr(device_session, "open_lockdown", open_lockdown)
    facts = readiness.read_device(UDID, APP, livecontainers=False, pair=True)
    assert (facts.connection, facts.reachable, facts.unread) == ("usb", False, "trust-denied")
    row = _row(_check(facts), "reachable")
    assert row.detail == "told not to trust this Mac" and "Trust" in row.fix


def test_a_device_that_never_trusted_this_mac_is_not_read_as_reachable(usbmux, monkeypatch) -> None:
    """Without pairing, pymobiledevice3 hands back an unpaired session that
    still has a few values: that isn't a device Graft can read."""
    usbmux.plug(UDID)
    session = FakeLockdown(paired=False, services={"installation_proxy": never})
    _lockdown_is(monkeypatch, session)
    facts = readiness.read_device(UDID, APP, livecontainers=False, pair=False)
    assert (facts.connection, facts.reachable, facts.unread) == ("usb", False, "not-trusted")
    assert session.closed and session.wires == []


def test_a_slow_installation_proxy_is_not_read_as_not_installed(usbmux, monkeypatch) -> None:
    usbmux.plug(UDID)
    monkeypatch.setattr(readiness, "READ_SECONDS", 0.05)
    session = FakeLockdown(services={"installation_proxy": never})
    _lockdown_is(monkeypatch, session)
    facts = readiness.read_device(UDID, APP, livecontainers=False, pair=False)
    assert (facts.connection, facts.reachable, facts.unread) == ("usb", False, "slow")
    assert facts.apps == {}
    result = _check(facts)
    assert "app-installed" not in [r.key for r in result.checks]
    assert _row(result, "reachable").detail == "didn't answer in time"
    assert session.closed


def test_a_wi_fi_device_that_can_t_be_read_keeps_its_connection(usbmux, monkeypatch) -> None:
    from pymobiledevice3.exceptions import PasswordRequiredError

    usbmux.plug(UDID, "Network")
    _lockdown_fails(monkeypatch, PasswordRequiredError())
    facts = readiness.read_device(UDID, APP, livecontainers=False, pair=False)
    assert (facts.connection, facts.unread) == ("network", "locked")
    result = _check(facts)
    assert [r.key for r in result.checks] == ["usb", "reachable"] and not _row(result, "usb").ok


def test_a_device_usbmuxd_doesn_t_list_is_simply_not_connected(usbmux) -> None:
    facts = readiness.read_device(UDID, APP, livecontainers=False, pair=False)
    assert (facts.connection, facts.reachable, facts.unread) == (None, False, None)
    assert [r.key for r in _check(facts).checks] == ["usb"]


def test_a_readable_device_has_no_reachable_row(usbmux, monkeypatch) -> None:
    usbmux.plug(UDID)
    session = FakeLockdown(services={
        "installation_proxy": lambda _r: {"LookupResult": {"com.example.app": {"Path": "/x"}}},
        "mobile_image_mounter": mounter(lookup={"ImagePresent": False}, devices=[]),
    })
    _lockdown_is(monkeypatch, session)
    facts = readiness.read_device(UDID, APP, livecontainers=False, pair=False)
    assert (facts.reachable, facts.unread, facts.apps) == (True, None, {"com.example.app": {"Path": "/x"}})
    assert "reachable" not in [r.key for r in _check(facts).checks]


def test_on_ios_27_the_read_has_the_image_s_version_and_no_signature(usbmux, monkeypatch) -> None:
    """The image mounter's answers as an iPad on iOS 27.0 gave them right
    after Graft's own mount (placeholder values): LookupImage empty, and one
    CopyDevices entry with the version and no `ImageSignature`."""
    usbmux.plug(UDID)
    entry = {"DiskImageType": "Personalized", "PersonalizedImageType": "DeveloperDiskImage",
             "PersonalizedImageVersion": "100.1",
             "PersonalizedImageVersionInfo": {"BuildVersion": "1", "Platform": "iOS", "ProductBuildVersion": "TEST1"},
             "IsMounted": True, "MountPath": "/System/Developer", "BackingImage": "/private/var/db/example/gdmg"}
    session = FakeLockdown(ios="27.0", product="iPad16,1", services={
        "installation_proxy": lambda _r: {"LookupResult": {}},
        "mobile_image_mounter": mounter(lookup={"ImagePresent": True, "ImageSignature": []}, devices=[entry]),
    })
    _lockdown_is(monkeypatch, session)
    facts = readiness.read_device(UDID, APP, livecontainers=False, pair=False)
    assert (facts.ddi_mounted, facts.ddi_signature, facts.ddi_version) == (True, None, "100.1 (TEST1)")


@pytest.fixture
def cfg(temp_config_env: Path):
    return load_config(temp_config_env)


def test_jit_on_a_locked_device_says_unlock_not_plug_it_in(cfg, usbmux, monkeypatch) -> None:
    """The whole `--jit` path, from usbmuxd: `not-paired` with the row's
    words, never `needs-usb` for a device already on the cable."""
    from pymobiledevice3.exceptions import PasswordRequiredError

    usbmux.plug(UDID)
    monkeypatch.setattr(installer, "resolve_target",
                        lambda cfg, app, udid=None: installer.Target(UDID, "Example iPhone", "usb"))
    monkeypatch.setattr(developer_mode, "needed", lambda cfg, app: True)
    monkeypatch.setattr(developer_mode, "require_on", lambda *a, **k: None)

    async def open_lockdown(udid, **_kw):
        raise PasswordRequiredError()

    monkeypatch.setattr(device_session, "open_lockdown", open_lockdown)
    device = FakeDevice()
    monkeypatch.setattr(command, "_device", lambda *a, **k: device)
    heard = Heard()
    with pytest.raises(diagnose.JitError) as raised:
        command.open_with_jit(cfg, device=None, app_name="example", bundle_id=None, livecontainer=False,
                              lc_bundle_id=None, protocol="auto", wait=None, dry_run=False, out=heard.out())
    assert raised.value.failure == "not-paired" and "Unlock" in (raised.value.hint or "")
    assert device.calls == [] and heard.last("jit-end")["failure"] == "not-paired"


def test_the_check_of_a_locked_device_reaches_the_app_s_can_t_read_branch(cfg, usbmux, monkeypatch) -> None:
    """The app says "Graft can't read …" for `reachable: false` with
    `connection: "usb"` (JITStore.disabledReason)."""
    from pymobiledevice3.exceptions import PasswordRequiredError

    usbmux.plug(UDID)
    monkeypatch.setattr(installer, "resolve_target",
                        lambda cfg, app, udid=None: installer.Target(UDID, "Example iPhone", "usb"))
    _lockdown_fails(monkeypatch, PasswordRequiredError())
    heard = Heard()
    command.check(cfg, device=None, app_name=None, bundle_id=None, livecontainer=False,
                  lc_bundle_id=None, out=heard.out())
    event = heard.last("jit-check")
    assert (event["reachable"], event["connection"]) == (False, "usb")
    assert [c["key"] for c in event["checks"]] == ["usb", "reachable"]


def test_removal_on_a_device_graft_can_t_read_says_so(cfg, usbmux, monkeypatch) -> None:
    """Not "a restart takes it off", which an unread iOS version would say."""
    from pymobiledevice3.exceptions import PasswordRequiredError

    usbmux.plug(UDID)
    monkeypatch.setattr(installer, "resolve_target",
                        lambda cfg, app, udid=None: installer.Target(UDID, "Example iPhone", "usb"))

    async def open_lockdown(udid, **_kw):
        raise PasswordRequiredError()

    monkeypatch.setattr(device_session, "open_lockdown", open_lockdown)
    heard = Heard()
    command.remove_ddi(cfg, device=None, out=heard.out())
    said = heard.last("jit-ddi-removed")
    assert said["removed"] is False and "locked" in said["reason"] and "restart" not in said["reason"]
