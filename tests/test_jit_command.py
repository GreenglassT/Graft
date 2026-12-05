"""The verbs' own logic (spec §4), below `cli.py`: which device and app,
what's refused before anything changes, and the events each emits. The
device read and the device side are stand-ins."""

from __future__ import annotations

import copy
import fcntl
from pathlib import Path

import pytest

from graft_ipa import developer_mode, installer
from graft_ipa.config import add_app, load_config
from graft_ipa.errors import DeveloperModeOffError, NoDeviceConnectedError
from graft_ipa.jit import command, diagnose, readiness, records
from tests.config_fixtures import TEST_APP
from tests.jit_fake_debugproxy import stand_in_checked  # noqa: F401  (autouse)
from tests.jit_fakes import UDID, FakeDevice


class _Recorder:
    """A `JsonEmitter`'s `emit`, recorded."""

    def __init__(self, events: list) -> None:
        self.events = events

    def emit(self, event_type: str, **fields) -> None:
        self.events.append((event_type, fields))


class Heard:
    def __init__(self) -> None:
        self.events: list[tuple[str, dict]] = []
        self.lines: list[str] = []
        self.warnings: list[str] = []

    def out(self, *, json: bool = True) -> command.Out:
        return command.Out(emitter=_Recorder(self.events) if json else None,
                           say=self.lines.append, warn=self.warnings.append)

    def kinds(self) -> list[str]:
        return [k for k, _ in self.events]

    def last(self, kind: str) -> dict:
        return [f for k, f in self.events if k == kind][-1]


@pytest.fixture
def cfg(temp_config_env: Path):
    return load_config(temp_config_env)


@pytest.fixture
def phone(monkeypatch):
    """One phone on USB, ready, with the configured app installed."""
    monkeypatch.setattr(installer, "resolve_target",
                        lambda cfg, app, udid=None: installer.Target(UDID, "Example iPhone", "usb"))
    facts = readiness.DeviceFacts(udid=UDID, reachable=True, name="Example iPhone", ios_version="26.1",
                                  product_type="iPhone16,1", connection="usb", developer_mode=True,
                                  ddi_mounted=True, apps={"com.example.app": {}})
    seen: dict = {"facts": facts, "reads": []}

    def read_device(udid, bundle_ids, *, livecontainers, pair):
        seen["reads"].append((udid, tuple(bundle_ids), livecontainers, pair))
        return seen["facts"]

    monkeypatch.setattr(readiness, "read_device", read_device)
    monkeypatch.setattr(developer_mode, "needed", lambda cfg, app: True)
    return seen


def test_the_check_is_one_event_and_reads_without_pairing(cfg, phone) -> None:
    heard = Heard()
    result = command.check(cfg, device=None, app_name="example", bundle_id=None, livecontainer=False,
                           lc_bundle_id=None, out=heard.out())
    assert heard.kinds() == ["jit-check"] and result.ready
    assert phone["reads"] == [(UDID, ("com.example.app",), False, False)]
    event = heard.last("jit-check")
    assert event["ready"] is True and event["app"]["name"] == "example"


def test_the_check_looks_for_the_bundle_id_extra_args_gives_it(temp_config_env: Path, phone) -> None:
    """A `-b` in `cyan.extra_args` wins over Graft's own (`cyan_runner.renamed_bundle_id`):
    the app is installed under that id, so that's the one to look for and open."""
    renamed = copy.deepcopy(TEST_APP)
    renamed["cyan"]["extra_args"] = ["-b", "com.example.renamed"]
    add_app(temp_config_env, "renamed", renamed)
    phone["facts"].apps = {"com.example.renamed": {}}
    heard = Heard()
    result = command.check(load_config(temp_config_env), device=None, app_name="renamed", bundle_id=None,
                           livecontainer=False, lc_bundle_id=None, out=heard.out())
    assert phone["reads"] == [(UDID, ("com.example.renamed",), False, False)]
    assert result.ready and heard.last("jit-check")["app"]["bundle_id"] == "com.example.renamed"


def test_the_check_of_a_device_that_isn_t_connected_says_so(cfg, monkeypatch) -> None:
    def nothing(*_a, **_k):
        raise NoDeviceConnectedError("no device")

    monkeypatch.setattr(installer, "resolve_target", nothing)
    monkeypatch.setattr(readiness, "read_device", lambda udid, *a, **k: readiness.DeviceFacts(udid=udid))
    heard = Heard()
    command.check(cfg, device=None, app_name=None, bundle_id=None, livecontainer=False,
                  lc_bundle_id=None, out=heard.out())
    event = heard.last("jit-check")
    assert event["reachable"] is False and event["ready"] is False


def test_the_check_in_terminal_prints_its_rows(cfg, phone) -> None:
    heard = Heard()
    command.check(cfg, device=None, app_name="example", bundle_id=None, livecontainer=False,
                  lc_bundle_id=None, out=heard.out(json=False))
    text = "\n".join(heard.lines)
    assert "Example iPhone" in text and "USB cable" in text and "Ready" in text


def test_prepare_mounts_and_says_it(cfg, phone, monkeypatch) -> None:
    device = FakeDevice(mounted=False)
    monkeypatch.setattr(command, "_device", lambda *a, **k: device)
    monkeypatch.setattr(developer_mode, "require_on", lambda *a, **k: None)
    heard = Heard()
    command.prepare(cfg, device=None, out=heard.out())
    assert heard.last("jit-prepared") == {"udid": UDID, "ddi": "mounted-now", "developer_mode": True,
                                          "steps": []}
    assert "mount_ddi" in device.calls and device.closed
    assert phone["reads"][0][3] is True  # a change to the device may ask for Trust


def test_prepare_with_developer_mode_off_returns_the_steps(cfg, phone, monkeypatch) -> None:
    def off(*_a, **_k):
        raise DeveloperModeOffError("Developer Mode is off on Example iPhone", hint="Turn it on.")

    monkeypatch.setattr(developer_mode, "require_on", off)
    heard = Heard()
    with pytest.raises(DeveloperModeOffError):
        command.prepare(cfg, device=None, out=heard.out())
    assert heard.last("jit-prepared") == {"udid": UDID, "ddi": "failed", "developer_mode": False,
                                          "steps": ["Turn it on."]}


def test_prepare_over_wifi_is_refused(cfg, phone, monkeypatch) -> None:
    monkeypatch.setattr(installer, "resolve_target",
                        lambda cfg, app, udid=None: installer.Target(UDID, "Example iPhone", "network"))
    with pytest.raises(diagnose.JitError) as raised:
        command.prepare(cfg, device=None, out=Heard().out())
    assert raised.value.failure == "needs-usb"


VERSION = "100.1 (TEST1)"


def _ios27(phone) -> None:
    """iOS 27, as an iPad on 27.0 reported it: an image mounted, its version
    and no signature."""
    phone["facts"].ios_version, phone["facts"].ddi_mounted = "27.0", True
    phone["facts"].ddi_signature, phone["facts"].ddi_version = None, VERSION


def test_removal_only_of_graft_s_own_mount(cfg, phone, monkeypatch) -> None:
    _ios27(phone)
    device = FakeDevice(mounted=True)
    monkeypatch.setattr(command, "_device", lambda *a, **k: device)
    heard = Heard()
    command.remove_ddi(cfg, device=None, out=heard.out())  # no record: not known to be Graft's
    assert heard.last("jit-ddi-removed")["removed"] is False and "remove_ddi" not in device.calls

    records.update(cfg.state_dir / "jit-ddi.json", UDID, "ddi",
                   {"kind": "cryptex", "signature": None, "image_version": "100.2 (TEST2)"})
    command.remove_ddi(cfg, device=None, out=heard.out())  # another version since
    assert heard.last("jit-ddi-removed")["removed"] is False and "remove_ddi" not in device.calls

    records.update(cfg.state_dir / "jit-ddi.json", UDID, "ddi",
                   {"kind": "cryptex", "signature": None, "image_version": VERSION})
    command.remove_ddi(cfg, device=None, out=heard.out())
    assert heard.last("jit-ddi-removed") == {"udid": UDID, "removed": True, "reason": None}
    assert "remove_ddi" in device.calls and device.closed


def test_removal_is_refused_where_a_restart_takes_it_off(cfg, phone, monkeypatch) -> None:
    phone["facts"].ddi_mounted, phone["facts"].ddi_signature = True, "sig"  # iOS 26.1
    records.update(cfg.state_dir / "jit-ddi.json", UDID, "ddi", {"kind": "personalized", "signature": "sig"})
    monkeypatch.setattr(command, "_device", lambda *a, **k: FakeDevice())
    heard = Heard()
    command.remove_ddi(cfg, device=None, out=heard.out())
    assert heard.last("jit-ddi-removed")["reason"] == "This device takes the developer disk image off when it restarts"


def test_removal_waits_for_a_session_on_the_device(cfg, phone, monkeypatch) -> None:
    _ios27(phone)
    records.update(cfg.state_dir / "jit-ddi.json", UDID, "ddi",
                   {"kind": "cryptex", "signature": None, "image_version": VERSION})
    monkeypatch.setattr(command, "_device", lambda *a, **k: FakeDevice())
    lock = cfg.cache_dir / ".locks" / f"jit-{UDID}.lock"
    lock.parent.mkdir(parents=True, exist_ok=True)
    with lock.open("w") as held:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with pytest.raises(diagnose.JitError) as raised:
            command.remove_ddi(cfg, device=None, out=Heard().out())
    assert raised.value.failure == "busy"


CANT_TELL = "Graft can't tell whether the developer disk image on this device is the one it set up: "


def test_removal_on_ios_27_that_isn_t_graft_s_says_graft_can_t_tell(cfg, phone, monkeypatch) -> None:
    """Nothing on the device tells one mount from another there, so with no
    record, or another version, "Graft didn't set it up" may be untrue."""
    _ios27(phone)
    device = FakeDevice(mounted=True)
    monkeypatch.setattr(command, "_device", lambda *a, **k: device)
    heard = Heard()
    command.remove_ddi(cfg, device=None, out=heard.out())
    assert heard.last("jit-ddi-removed")["reason"] == (
        CANT_TELL + "it has no record of setting one up here, so Graft leaves it")

    records.update(cfg.state_dir / "jit-ddi.json", UDID, "ddi",
                   {"kind": "cryptex", "signature": None, "image_version": "100.2 (TEST2)"})
    command.remove_ddi(cfg, device=None, out=heard.out())
    said = heard.last("jit-ddi-removed")
    assert said["removed"] is False and "remove_ddi" not in device.calls
    assert said["reason"] == CANT_TELL + "the device doesn't report the version Graft set up, so Graft leaves it"

    phone["facts"].ddi_version = None  # a version the device doesn't report
    records.update(cfg.state_dir / "jit-ddi.json", UDID, "ddi",
                   {"kind": "cryptex", "signature": None, "image_version": VERSION})
    command.remove_ddi(cfg, device=None, out=heard.out())
    assert heard.last("jit-ddi-removed")["reason"] == said["reason"] and "remove_ddi" not in device.calls


def test_removal_before_ios_27_stays_with_the_restart(cfg, phone, monkeypatch) -> None:
    """iOS 26's own mount, by its signature, still isn't removed: a restart does it."""
    phone["facts"].ddi_mounted, phone["facts"].ddi_signature, phone["facts"].ddi_version = True, "sig", VERSION
    records.update(cfg.state_dir / "jit-ddi.json", UDID, "ddi",
                   {"kind": "personalized", "signature": "sig", "image_version": VERSION})
    device = FakeDevice(mounted=True)
    monkeypatch.setattr(command, "_device", lambda *a, **k: device)
    heard = Heard()
    command.check(cfg, device=None, app_name=None, bundle_id=None, livecontainer=False,
                  lc_bundle_id=None, out=heard.out())
    assert heard.last("jit-check")["ddi_ours"] is True
    command.remove_ddi(cfg, device=None, out=heard.out())
    assert heard.last("jit-ddi-removed")["reason"] == "This device takes the developer disk image off when it restarts"
    assert "remove_ddi" not in device.calls
