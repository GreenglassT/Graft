"""A locked iPhone on Wi-Fi that usbmux lists by its network service name
(`<Wi-Fi MAC>@<IPv6>`, the 2.6 hands-on's F3) is the phone Graft remembers
with that Wi-Fi MAC (`devices_seen.known_udid`): connected, as a locked phone
on USB is, wherever Build & Install, Re-install or an update asks which
device (`installer._require_connected`, `resolve_target`, `select_device`).
Then whatever a locked phone on USB meets, it meets: the update's "connected
but couldn't be read", a build and a Re-install that go on to the device.

Only that: a UDID, a service name tied to another phone, and a service name
with no devices-seen to ask, are as they were.

Every test here runs each phone two ways, `usb` (usbmux lists it by its
UDID) and `wifi` (by its service name), and the two must agree."""

from __future__ import annotations

import json
from io import StringIO
from pathlib import Path
from unittest.mock import patch

import pytest

from graft_ipa import devices_seen, installer, update_readiness
from graft_ipa.build_log import BuildLog
from graft_ipa.config import Config, load_config
from graft_ipa.errors import DeviceNotConnectedError, GraftError, InstallError
from graft_ipa.installer import Target
from graft_ipa.json_output import JsonEmitter
from graft_ipa.update_readiness import FullProbe

from .update_fakes import PHONE, FakePhone, plan_of

#: Another phone Graft remembers, with a Wi-Fi MAC of its own.
OTHER = "00008130-FAKE00000000PHONE2"
MAC = "02:00:00:00:00:01"
OTHER_MAC = "02:00:00:00:00:02"
#: How usbmux lists each phone while it's locked on Wi-Fi.
SERVICE_NAME = f"{MAC}@fe80::ff:fe00:1"
OTHER_SERVICE_NAME = f"{OTHER_MAC}@fe80::ff:fe00:2"

#: The phone as usbmux lists it, locked, on each transport.
LISTED = {"usb": (PHONE, "usb"), "wifi": (SERVICE_NAME, "network")}
TRANSPORTS = sorted(LISTED)


def _cfg(tmp_path: Path, default: str | None = None) -> Config:
    return Config(
        path=tmp_path / "config.yaml", signing=None, cache_dir=tmp_path / "cache",
        built_dir=tmp_path / "built", tweaks_dir=tmp_path / "tweaks",
        state_dir=tmp_path / "state", apps={}, default_device_udid=default,
    )


def _remember(state_dir: Path) -> None:
    """What a listing that could read each phone kept: its name and Wi-Fi MAC."""
    devices_seen.remember(state_dir, PHONE, name="Example iPhone", wifi_mac=MAC)
    devices_seen.remember(state_dir, OTHER, name="Example iPad", wifi_mac=OTHER_MAC)


@pytest.fixture
def bench(monkeypatch: pytest.MonkeyPatch):
    """Say what usbmux lists, as (serial, transport) pairs."""

    def connect(*listed: tuple[str, str]) -> None:
        monkeypatch.setattr(installer, "list_connected_devices_with_transport", lambda: list(listed))

    return connect


# --- which device (installer) ----------------------------------------------------


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_a_locked_phone_picked_by_its_udid_is_that_phone(tmp_path: Path, bench, transport: str) -> None:
    cfg = _cfg(tmp_path)
    _remember(cfg.state_dir)
    bench(LISTED[transport])

    target = installer.resolve_target(cfg, None, explicit_udid=PHONE)

    assert target == Target(PHONE, "Example iPhone", LISTED[transport][1])


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_a_locked_default_is_the_default_beside_another_device(tmp_path: Path, bench, transport: str) -> None:
    """Not "several devices are connected: pick one", nor the default "isn't
    connected": the build bar says it's the default and couldn't be read."""
    cfg = _cfg(tmp_path, default=PHONE)
    _remember(cfg.state_dir)
    bench((OTHER, "usb"), LISTED[transport])

    target = installer.resolve_target(cfg, None)

    assert target == Target(PHONE, "Example iPhone", LISTED[transport][1])
    assert target.reason is None


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_select_device_finds_a_locked_phone_by_its_udid(tmp_path: Path, bench, transport: str) -> None:
    cfg = _cfg(tmp_path)
    _remember(cfg.state_dir)
    bench((OTHER, "usb"), LISTED[transport])

    assert installer.select_device(PHONE, state_dir=cfg.state_dir) == (PHONE, LISTED[transport][1])


def test_the_phone_listed_by_its_udid_too_is_found_by_its_udid(tmp_path: Path, bench) -> None:
    """A UDID that matches comes first, wherever usbmux listed it."""
    cfg = _cfg(tmp_path, default=PHONE)
    _remember(cfg.state_dir)
    bench((SERVICE_NAME, "network"), (PHONE, "usb"))

    assert installer.resolve_target(cfg, None, explicit_udid=PHONE).transport == "usb"
    assert installer.resolve_target(cfg, None).transport == "usb"
    assert installer.select_device(PHONE, state_dir=cfg.state_dir) == (PHONE, "usb")


# --- as it was: a UDID, another phone's name, no devices-seen ----------------------


def _not_connected(cfg: Config, *, state_dir: Path | None) -> None:
    """Each way of naming PHONE says it isn't connected, as before."""
    with pytest.raises(DeviceNotConnectedError) as picked:
        installer.resolve_target(cfg, None, explicit_udid=PHONE)
    assert picked.value.message == f"requested device {PHONE} not connected"
    with pytest.raises(DeviceNotConnectedError) as selected:
        installer.select_device(PHONE, state_dir=state_dir)
    assert selected.value.message == f"requested device {PHONE} not connected"


def test_a_plain_udid_is_only_itself(tmp_path: Path, bench) -> None:
    """Another phone's UDID is never PHONE, even with PHONE the one device
    Graft remembers without a Wi-Fi MAC."""
    cfg = _cfg(tmp_path, default=PHONE)
    devices_seen.remember(cfg.state_dir, PHONE, name="Example iPhone")
    bench((OTHER, "usb"))

    _not_connected(cfg, state_dir=cfg.state_dir)
    target = installer.resolve_target(cfg, None)
    assert target.udid == OTHER
    assert target.reason == f"Example iPhone, the default, isn't connected: installing to {OTHER}"


def test_a_service_name_tied_to_another_phone_is_that_phone(tmp_path: Path, bench) -> None:
    cfg = _cfg(tmp_path, default=PHONE)
    _remember(cfg.state_dir)
    bench((OTHER_SERVICE_NAME, "network"))

    _not_connected(cfg, state_dir=cfg.state_dir)
    target = installer.resolve_target(cfg, None)
    assert target.udid != PHONE
    assert target.reason is not None, "the default isn't connected"


def test_a_service_name_with_no_devices_seen_is_no_phone_graft_knows(tmp_path: Path, bench) -> None:
    cfg = _cfg(tmp_path, default=PHONE)
    bench((SERVICE_NAME, "network"))

    _not_connected(cfg, state_dir=cfg.state_dir)
    assert installer.resolve_target(cfg, None).udid != PHONE


def test_a_devices_seen_that_cant_be_read_is_as_none(tmp_path: Path, bench) -> None:
    cfg = _cfg(tmp_path, default=PHONE)
    _remember(cfg.state_dir)
    devices_seen.path(cfg.state_dir).write_bytes(b"\xff not json")
    bench((SERVICE_NAME, "network"))

    _not_connected(cfg, state_dir=cfg.state_dir)
    assert installer.resolve_target(cfg, None).udid != PHONE


def test_select_device_without_a_state_dir_is_as_before(tmp_path: Path, bench) -> None:
    """`--reconcile`'s call names no state folder: nothing to ask."""
    cfg = _cfg(tmp_path)
    _remember(cfg.state_dir)
    bench((SERVICE_NAME, "network"))

    with pytest.raises(DeviceNotConnectedError, match=f"requested device {PHONE} not connected"):
        installer.select_device(PHONE)


# --- Update: connected, and couldn't be read --------------------------------------


def _lock(world, transport: str) -> None:
    """The world's phone, locked, listed as usbmux lists it on `transport`."""
    devices_seen.remember(world.cfg.state_dir, PHONE, name="Example iPhone", wifi_mac=MAC)
    world.phones.clear()
    world.phones[LISTED[transport][0]] = FakePhone(unreadable="PasswordRequiredError")


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_an_update_target_locked_is_connected_but_couldnt_be_read(world, transport: str) -> None:
    _lock(world, transport)
    cfg = world.cfg

    ready = update_readiness.readiness_for(cfg, [(cfg.get_app("example"), PHONE)],
                                           FullProbe(cfg.state_dir))[("example", PHONE)]

    assert ready.waiting is None
    assert ready.blocked_reason == f"{PHONE} is connected but couldn't be read: PasswordRequiredError"
    assert ready.target.device_name == "Example iPhone"


@pytest.mark.parametrize("quick", [False, True], ids=["full", "quick"])
@pytest.mark.parametrize("transport", TRANSPORTS)
def test_an_update_plan_says_a_locked_target_is_connected(world, transport: str, quick: bool) -> None:
    """The plan's own `connected`, which the app's Update chip reads, agrees."""
    _lock(world, transport)
    world.store["com.example.app"] = "2.0"

    (target,) = plan_of(world, ["example"], quick=quick)["example"]["targets"]

    assert target["connected"] is True
    assert target["waiting"] is None
    assert target["blocked_reason"] == (
        None if quick else f"{PHONE} is connected but couldn't be read: PasswordRequiredError")


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_an_update_install_goes_to_a_locked_phone(temp_config_env: Path, tmp_path: Path, bench,
                                                  transport: str) -> None:
    """`--update`'s install on a later device (`_do_update_install`) asks
    `select_device` too."""
    from graft_ipa import cli as cli_mod
    from graft_ipa import update_run
    from graft_ipa.lc_runner import LCDeliveryResult

    from .test_cli_reinstall import _seed_app_in_config

    _seed_app_in_config(temp_config_env, "echo", delivery="livecontainer")
    cfg = load_config(temp_config_env)
    _remember(cfg.state_dir)
    bench(LISTED[transport])
    archive = tmp_path / "echo.ipa"
    archive.write_bytes(b"x" * 1024)
    built = update_run.Built()
    built.archived(archive, None, "1.0")
    pushed = LCDeliveryResult(udid=PHONE, bundle_id="com.kdt.livecontainer",
                              documents_path="Documents/echo.ipa", size_bytes=1024)

    with patch.object(cli_mod.lc_runner, "push_ipa_to_livecontainer", return_value=pushed) as push:
        cli_mod._do_update_install(cfg, app_name="echo", device=PHONE, built=built, emitter=None)

    assert push.call_args.kwargs["udid"] == PHONE


# --- Re-install: goes to the device, as on USB -------------------------------------


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_a_reinstall_goes_to_a_locked_phone(temp_config_env: Path, tmp_path: Path, bench,
                                            transport: str) -> None:
    """Not "requested device … not connected": Builds › Re-install offers
    Confirm for it, as for a locked phone on USB, and the push asks the
    phone."""
    from graft_ipa import cli as cli_mod
    from graft_ipa.lc_runner import LCDeliveryResult

    from .test_cli_reinstall import _seed_app_in_config

    _seed_app_in_config(temp_config_env, "echo", delivery="livecontainer")
    cfg = load_config(temp_config_env)
    _remember(cfg.state_dir)
    bench((OTHER, "usb"), LISTED[transport])
    ipa = tmp_path / "echo.ipa"
    ipa.write_bytes(b"x" * 1024)
    BuildLog(cfg.state_dir / "log.sqlite").record(
        app="echo", bundle_id="com.example.echo", version="1.0", tweaks=[], ipa_path=ipa,
        signing_team=None, udid=PHONE, success=True, target="device", delivery="livecontainer",
    )
    (row,) = BuildLog(cfg.state_dir / "log.sqlite").recent(app="echo")
    pushed = LCDeliveryResult(udid=PHONE, bundle_id="com.kdt.livecontainer",
                              documents_path="Documents/echo.ipa", size_bytes=1024)
    out = StringIO()

    with patch.object(cli_mod.lc_runner, "push_ipa_to_livecontainer", return_value=pushed) as push:
        cli_mod._do_reinstall_build(cfg, row["id"], emitter=JsonEmitter(stream=out))

    events = [json.loads(line) for line in out.getvalue().splitlines() if line.strip()]
    (end,) = [e for e in events if e["type"] == "build-end"]
    assert end["ok"] is True, end
    assert push.call_args.kwargs["udid"] == PHONE
    assert not any("not connected" in json.dumps(e) for e in events)


# --- Build & Install: goes on to the device, as on USB -----------------------------


class DeviceNotFoundError(Exception):
    """pymobiledevice3's, by name: `connection_hint` reads the name."""


def _real_push_that_fails(*args, **kwargs):
    """`lc_runner.push_ipa_to_livecontainer`, for real, over a session whose
    phone can't be found by its UDID."""
    from graft_ipa import device_session, lc_runner

    def run(coro):
        coro.close()
        raise DeviceNotFoundError("no such device")

    with patch.object(device_session, "run", run):
        return lc_runner.push_ipa_to_livecontainer(*args, **kwargs)


def _build(tmp_path: Path, capsys, *, device: str | None, default: str | None = None,
           push_fails: bool = False):
    """A LiveContainer build, everything stubbed but which device it goes to
    (`installer.resolve_target`, for real), as `test_target_choice` builds one."""
    from graft_ipa import cli as cli_mod

    from .test_cli_build_json import _stub_config

    cfg = _stub_config(tmp_path)
    cfg.default_device_udid = default
    _remember(cfg.state_dir)
    error: InstallError | None = None
    with patch.object(cli_mod, "run_all_checks", return_value=[]), \
         patch.object(cli_mod, "acquire_ipa") as acquire, \
         patch.object(cli_mod, "extract_ipa"), \
         patch.object(cli_mod, "verify_decrypted", return_value=[]), \
         patch.object(cli_mod, "run_cyan") as cyan, \
         patch.object(cli_mod, "lc_runner") as lc:
        acquire.return_value.path = tmp_path / "in.ipa"
        acquire.return_value.version = "1.0"
        cyan.return_value.output_ipa = tmp_path / "tweaked.ipa"
        cyan.return_value.output_ipa.write_bytes(b"x")
        cyan.return_value.stdout = cyan.return_value.stderr = ""
        pushed = lc.push_ipa_to_livecontainer.return_value
        pushed.size_bytes, pushed.bundle_id = 1024, "com.kdt.livecontainer"
        pushed.documents_path, pushed.others = "Documents/example.ipa", []
        if push_fails:
            # The real push, with the phone's answer a DeviceNotFoundError.
            lc.push_ipa_to_livecontainer.side_effect = _real_push_that_fails
        try:
            cli_mod._build_one(
                cfg=cfg, log=BuildLog(tmp_path / "log.sqlite"), app_name="example",
                dry_run=False, skip_install=False, skip_decrypt_check=False,
                verbose=False, device=device, emitter=JsonEmitter(),
            )
        except GraftError as e:
            error = e
    events = [json.loads(line) for line in capsys.readouterr().out.splitlines()
              if line.startswith("{")]
    return events, lc, error


@pytest.mark.parametrize("picked", [True, False], ids=["picked", "default"])
@pytest.mark.parametrize("transport", TRANSPORTS)
def test_a_build_goes_on_to_a_locked_phone(tmp_path: Path, capsys, bench, transport: str,
                                           picked: bool) -> None:
    """Picked on the bar (`--device`) or the default: resolved as the phone,
    not refused "requested device … not connected" before it starts, and the
    early LiveContainer check and the push ask that phone by its UDID."""
    bench((OTHER, "usb"), LISTED[transport])

    events, lc, error = _build(tmp_path, capsys, device=PHONE if picked else None,
                               default=None if picked else PHONE)

    assert error is None, error
    (end,) = [e for e in events if e["type"] == "build-end"]
    assert end["ok"] is True, end
    assert lc.check_push_target.call_args.args[0] == PHONE
    assert lc.push_ipa_to_livecontainer.call_args.kwargs["udid"] == PHONE
    assert not [e for e in events if e.get("source") == "graft"], "no word of another device"
    (row,) = BuildLog(tmp_path / "log.sqlite").recent(app="example")
    assert row["udid"] == PHONE


def test_the_build_harness_refuses_a_phone_that_isnt_there(tmp_path: Path, capsys, bench) -> None:
    """The harness above can fail: a phone Graft can't tie to anything
    listed is still "not connected"."""
    bench((OTHER_SERVICE_NAME, "network"))

    events, lc, error = _build(tmp_path, capsys, device=PHONE)

    assert isinstance(error, DeviceNotConnectedError)
    lc.push_ipa_to_livecontainer.assert_not_called()
    (end,) = [e for e in events if e["type"] == "build-end"]
    assert f"requested device {PHONE} not connected" in end["error"]



# --- the leftovers: the install step, a lone phone, --reconcile, preflight ---------

LOCKED_LINE = "the device is locked or hasn't trusted this Mac — unlock it, tap Trust if asked, and re-run."
NOT_THERE_LINE = "the device is not connected — plug it in by USB (or keep it on the same Wi-Fi) and re-run."


def test_canonical_udid_maps_a_remembered_service_name(tmp_path: Path) -> None:
    state = tmp_path / "state"
    _remember(state)

    assert installer.canonical_udid(SERVICE_NAME, state) == PHONE
    assert installer.canonical_udid(OTHER_SERVICE_NAME, state) == OTHER


def test_canonical_udid_leaves_a_udid_another_devices_name_and_no_state(tmp_path: Path) -> None:
    state = tmp_path / "state"
    devices_seen.remember(state, PHONE, name="Example iPhone", wifi_mac=MAC)

    assert installer.canonical_udid(PHONE, state) == PHONE
    assert installer.canonical_udid(OTHER_SERVICE_NAME, state) == OTHER_SERVICE_NAME, "no phone has it"
    assert installer.canonical_udid(SERVICE_NAME, None) == SERVICE_NAME
    devices_seen.path(state).write_bytes(b"\xff not json")
    assert installer.canonical_udid(SERVICE_NAME, state) == SERVICE_NAME


def test_only_a_remembered_service_name_has_a_udid_behind_it(tmp_path: Path) -> None:
    state = tmp_path / "state"
    _remember(state)

    assert installer._service_name_udid(SERVICE_NAME, state) == PHONE
    assert installer._service_name_udid(PHONE, state) is None
    assert installer._service_name_udid("02:00:00:00:00:09@fe80::1", state) is None
    assert installer._service_name_udid(SERVICE_NAME, None) is None


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_found_by_service_name_only_when_listed_by_nothing_else(tmp_path: Path, transport: str) -> None:
    state = tmp_path / "state"
    _remember(state)

    found = installer.found_by_service_name(PHONE, [(OTHER, "usb"), LISTED[transport]], state)

    assert found is (transport == "wifi")
    assert not installer.found_by_service_name(PHONE, [(SERVICE_NAME, "network"), (PHONE, "usb")], state)
    assert not installer.found_by_service_name(PHONE, [(SERVICE_NAME, "network")], None)
    assert not installer.found_by_service_name(PHONE, [(OTHER_SERVICE_NAME, "network")], state)


def test_a_phone_still_locked_on_wifi_at_install_gets_the_locked_line() -> None:
    assert installer.connection_hint("DeviceNotFoundError: x", locked_on_wifi=True) == LOCKED_LINE
    assert installer.connection_hint("NoDeviceConnectedError", locked_on_wifi=True) == LOCKED_LINE
    assert installer.connection_hint("DeviceNotFoundError: x") == NOT_THERE_LINE
    assert installer.connection_hint("NoDeviceConnectedError", locked_on_wifi=False) == NOT_THERE_LINE
    assert installer.connection_hint("PasswordRequiredError", locked_on_wifi=True) == LOCKED_LINE


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_install_step_uses_the_locked_line_for_a_service_name_target(
    tmp_path: Path, bench, monkeypatch: pytest.MonkeyPatch, transport: str
) -> None:
    """Stage 5 installs on PHONE, the UDID. Only a phone usbmux lists by its
    service name gets the locked wording; the class and the output are the
    same either way."""
    cfg = _cfg(tmp_path)
    _remember(cfg.state_dir)
    bench(LISTED[transport])

    def fail(*_a, **_k):
        raise installer.device_install.DeviceInstallError("DeviceNotFoundError: no such device")

    monkeypatch.setattr(installer.device_install, "install_ipa", fail)
    with pytest.raises(InstallError) as raised:
        installer.install(tmp_path / "x.ipa", PHONE, state_dir=cfg.state_dir)

    assert raised.value.hint == (LOCKED_LINE if transport == "wifi" else NOT_THERE_LINE)
    assert raised.value.message == "installing on the device failed"
    assert raised.value.output == "DeviceNotFoundError: no such device"


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_lone_locked_wifi_phone_is_targeted_by_its_udid(tmp_path: Path, bench, transport: str) -> None:
    cfg = _cfg(tmp_path)
    _remember(cfg.state_dir)
    bench(LISTED[transport])

    assert installer.select_device(None, state_dir=cfg.state_dir) == (PHONE, LISTED[transport][1])


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_a_lone_phone_with_no_pick_and_no_default_is_targeted_and_named(
    tmp_path: Path, bench, transport: str
) -> None:
    cfg = _cfg(tmp_path)
    _remember(cfg.state_dir)
    bench(LISTED[transport])

    assert installer.resolve_target(cfg, None) == Target(
        PHONE, "Example iPhone", LISTED[transport][1])


def test_a_lone_service_name_stays_as_it_was_where_nothing_ties_it(tmp_path: Path, bench) -> None:
    cfg = _cfg(tmp_path)
    bench((OTHER_SERVICE_NAME, "network"))
    assert installer.select_device(None, state_dir=cfg.state_dir) == (OTHER_SERVICE_NAME, "network")
    assert installer.select_device(None) == (OTHER_SERVICE_NAME, "network")
    assert installer.resolve_target(cfg, None).udid == OTHER_SERVICE_NAME

    _remember(cfg.state_dir)
    bench((SERVICE_NAME, "network"))
    assert installer.select_device(None) == (SERVICE_NAME, "network"), "no state folder to ask"
    bench((PHONE, "usb"))
    assert installer.select_device(None, state_dir=cfg.state_dir) == (PHONE, "usb")


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_reconcile_says_a_remembered_locked_wifi_phone_is_locked(
    tmp_path: Path, bench, monkeypatch: pytest.MonkeyPatch, transport: str
) -> None:
    from graft_ipa import cli as cli_mod

    state = tmp_path / "state"
    _remember(state)
    bench(LISTED[transport])
    said: list[str] = []
    monkeypatch.setattr(cli_mod, "_warn", lambda _emitter, message, **_k: said.append(message))

    class Log:
        def latest_delivery(self, _app):
            return {"delivery": "livecontainer", "udid": PHONE}

    udid = cli_mod._reconcile_device(Log(), "example", device=None, emitter=None, state_dir=state)

    if transport == "usb":
        assert udid == PHONE and said == []
    else:
        assert udid is None
        assert said == ["no device checked for example: Example iPhone is locked: unlock it to check."]
    assert not any("isn't connected" in m for m in said)


def test_reconcile_still_says_a_phone_that_isnt_there_isnt_connected(
    tmp_path: Path, bench, monkeypatch: pytest.MonkeyPatch
) -> None:
    from graft_ipa import cli as cli_mod

    state = tmp_path / "state"
    _remember(state)
    bench((OTHER_SERVICE_NAME, "network"))
    said: list[str] = []
    monkeypatch.setattr(cli_mod, "_warn", lambda _emitter, message, **_k: said.append(message))

    class Log:
        def latest_delivery(self, _app):
            return {"delivery": "livecontainer", "udid": PHONE}

    assert cli_mod._reconcile_device(Log(), "example", device=None, emitter=None,
                                     state_dir=state) is None
    assert said == ["no device checked for example: Example iPhone isn't connected"]


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_preflight_devices_row_names_a_locked_wifi_phone(tmp_path: Path, transport: str) -> None:
    from graft_ipa import preflight

    cfg = _cfg(tmp_path)
    _remember(cfg.state_dir)

    (row,) = preflight.check_devices(cfg, check_profile=False, udids=[LISTED[transport][0]])

    if transport == "wifi":
        assert row.detail == "Example iPhone (locked)"
    else:
        assert row.detail == PHONE
    assert SERVICE_NAME not in row.detail


def test_preflight_devices_row_names_an_unremembered_phone_by_its_udid(tmp_path: Path) -> None:
    from graft_ipa import preflight

    cfg = _cfg(tmp_path)
    devices_seen.remember(cfg.state_dir, PHONE, wifi_mac=MAC)

    (row,) = preflight.check_devices(
        cfg, check_profile=False, udids=[SERVICE_NAME, OTHER_SERVICE_NAME, OTHER])

    assert row.detail == f"{PHONE} (locked), {OTHER_SERVICE_NAME}, {OTHER}"


# --- the LiveContainer push is the install step, too ---------------------------------


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_a_livecontainer_build_still_locked_on_wifi_gets_the_locked_line(
    tmp_path: Path, capsys, bench, transport: str
) -> None:
    from graft_ipa import lc_runner

    bench(LISTED[transport])

    events, _lc, error = _build(tmp_path, capsys, device=PHONE, push_fails=True)

    assert isinstance(error, lc_runner.LiveContainerError)
    assert error.exit_code == 21
    assert error.message.startswith("failed to push ") and "into LiveContainer" in error.message
    assert error.hint == (LOCKED_LINE if transport == "wifi" else NOT_THERE_LINE)
    (end,) = [e for e in events if e["type"] == "build-end"]
    assert end["ok"] is False
    stages = [(e["name"], e["status"]) for e in events if e["type"] == "stage"]
    assert stages[-1] == ("lc-push", "start"), "the failing step is the push"


def test_a_livecontainer_push_with_no_state_dir_or_an_unknown_name_is_as_before(
    tmp_path: Path, bench
) -> None:
    from graft_ipa import lc_runner

    ipa = tmp_path / "x.ipa"
    ipa.write_bytes(b"x")
    state = tmp_path / "state"
    _remember(state)
    bench((SERVICE_NAME, "network"))
    for kwargs in ({}, {"state_dir": tmp_path / "empty-state"}):
        with pytest.raises(lc_runner.LiveContainerError) as raised:
            _real_push_that_fails(ipa, PHONE, **kwargs)
        assert raised.value.hint == NOT_THERE_LINE


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_a_sandbox_that_wont_open_for_a_phone_locked_on_wifi_says_it_is_locked(
    tmp_path: Path, bench, monkeypatch: pytest.MonkeyPatch, transport: str
) -> None:
    import asyncio

    import pymobiledevice3.services.house_arrest as house_arrest_mod

    from graft_ipa import lc_runner

    from .test_lc_discovery import OTHER as LC_OTHER
    from .test_lc_discovery import fake_device

    state = tmp_path / "state"
    _remember(state)
    bench(LISTED[transport])
    fake_device(monkeypatch, [f"com.kdt.livecontainer.{LC_OTHER}"])

    async def not_found(*, lockdown, bundle_id):
        raise DeviceNotFoundError("no such device")

    monkeypatch.setattr(house_arrest_mod.HouseArrestService, "create", not_found)
    ipa = tmp_path / "x.ipa"
    ipa.write_bytes(b"x")

    def push(**kwargs):
        with pytest.raises(lc_runner.LiveContainerError) as raised:
            asyncio.run(lc_runner._push_async(
                ipa, "x.ipa", PHONE, pinned=None, team=None, free_account=True,
                ours={}, archives=[], **kwargs))
        return raised.value

    err = push(state_dir=state)
    assert err.message.startswith("could not open sandbox")
    assert err.hint == (LOCKED_LINE if transport == "wifi" else NOT_THERE_LINE)
    assert push().hint == NOT_THERE_LINE


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_a_reinstall_passes_its_state_folder_to_the_push(
    temp_config_env: Path, tmp_path: Path, bench, transport: str
) -> None:
    from graft_ipa import cli as cli_mod
    from graft_ipa.lc_runner import LCDeliveryResult

    from .test_cli_reinstall import _seed_app_in_config

    _seed_app_in_config(temp_config_env, "echo", delivery="livecontainer")
    cfg = load_config(temp_config_env)
    _remember(cfg.state_dir)
    bench(LISTED[transport])
    ipa = tmp_path / "echo.ipa"
    ipa.write_bytes(b"x" * 1024)
    BuildLog(cfg.state_dir / "log.sqlite").record(
        app="echo", bundle_id="com.example.echo", version="1.0", tweaks=[], ipa_path=ipa,
        signing_team=None, udid=PHONE, success=True, target="device", delivery="livecontainer",
    )
    (row,) = BuildLog(cfg.state_dir / "log.sqlite").recent(app="echo")
    pushed = LCDeliveryResult(udid=PHONE, bundle_id="com.kdt.livecontainer",
                              documents_path="Documents/echo.ipa", size_bytes=1024)

    with patch.object(cli_mod.lc_runner, "push_ipa_to_livecontainer", return_value=pushed) as push:
        cli_mod._do_reinstall_build(cfg, row["id"], emitter=JsonEmitter(stream=StringIO()))

    assert push.call_args.kwargs["state_dir"] == cfg.state_dir


def test_only_a_not_found_failure_asks_usbmux(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    state = tmp_path / "state"
    _remember(state)
    asked: list[int] = []
    monkeypatch.setattr(installer, "locked_on_wifi", lambda *_a: asked.append(1) or True)

    assert installer.connection_hint_for("BrokenPipeError: x", PHONE, state) is not None
    assert asked == []
    assert installer.connection_hint_for("DeviceNotFoundError: x", PHONE, state) == LOCKED_LINE
    assert asked == [1]
    assert installer.connection_hint_for("DeviceNotFoundError: x", PHONE, None) == NOT_THERE_LINE
    assert asked == [1]


def test_an_unaskable_usbmux_leaves_the_old_words(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    state = tmp_path / "state"
    _remember(state)

    def broken():
        raise RuntimeError("usbmuxd isn't running")

    monkeypatch.setattr(installer, "list_connected_devices_with_transport", broken)

    assert installer.connection_hint_for("DeviceNotFoundError: x", PHONE, state) == NOT_THERE_LINE


@pytest.mark.parametrize("transport", TRANSPORTS)
def test_the_push_hands_its_state_folder_to_the_sandbox_step(
    tmp_path: Path, bench, monkeypatch: pytest.MonkeyPatch, transport: str
) -> None:
    """Through `push_ipa_to_livecontainer` itself, not `_push_async` alone."""
    import pymobiledevice3.services.house_arrest as house_arrest_mod

    from graft_ipa import lc_runner

    from .test_lc_discovery import OTHER as LC_OTHER
    from .test_lc_discovery import fake_device

    state = tmp_path / "state"
    _remember(state)
    bench(LISTED[transport])
    fake_device(monkeypatch, [f"com.kdt.livecontainer.{LC_OTHER}"])

    async def not_found(*, lockdown, bundle_id):
        raise DeviceNotFoundError("no such device")

    monkeypatch.setattr(house_arrest_mod.HouseArrestService, "create", not_found)
    ipa = tmp_path / "x.ipa"
    ipa.write_bytes(b"x")

    with pytest.raises(lc_runner.LiveContainerError) as raised:
        lc_runner.push_ipa_to_livecontainer(ipa, PHONE, free_account=True, state_dir=state)

    assert raised.value.message.startswith("could not open sandbox")
    assert raised.value.hint == (LOCKED_LINE if transport == "wifi" else NOT_THERE_LINE)
