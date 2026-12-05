"""`--jit` from the options to `jit-end` (spec §4, §4.2, §5.6): the mode
TXM picks, what's refused before anything changes, the lock, keeping the Mac
awake, the dry run, and exactly one `jit-end` on every way out."""

from __future__ import annotations

import asyncio
import copy
import fcntl
import time
from pathlib import Path

import pytest

from graft_ipa import developer_mode, installer
from graft_ipa.config import add_app, load_config
from graft_ipa.errors import ConfigError, DeveloperModeOffError, Stopped
from graft_ipa.jit import command, diagnose, readiness
from graft_ipa.jit.protocol import LEGACY
from tests.config_fixtures import TEST_APP
from tests.jit_fake_debugproxy import (
    Brk,
    Exit,
    FakeDebugproxy,
    stand_in_checked,  # noqa: F401  (autouse)
)
from tests.jit_fakes import UDID, FakeDevice
from tests.test_jit_command import Heard


@pytest.fixture
def cfg(temp_config_env: Path):
    return load_config(temp_config_env)


@pytest.fixture
def phone(monkeypatch):
    monkeypatch.setattr(installer, "resolve_target",
                        lambda cfg, app, udid=None: installer.Target(UDID, "Example iPhone", "usb"))
    found = {"facts": readiness.DeviceFacts(
        udid=UDID, reachable=True, name="Example iPhone", ios_version="26.1", product_type="iPhone16,1",
        connection="usb", developer_mode=True, ddi_mounted=True, apps={"com.example.app": {}})}
    monkeypatch.setattr(readiness, "read_device", lambda *a, **k: found["facts"])
    monkeypatch.setattr(developer_mode, "needed", lambda cfg, app: True)
    monkeypatch.setattr(developer_mode, "require_on", lambda *a, **k: None)
    awake: list[str] = []

    class Child:
        def terminate(self):
            awake.append("ended")

        def wait(self, timeout=None):
            return 0

    def caffeinate():
        awake.append("started")
        return Child()

    monkeypatch.setattr(command, "_spawn_caffeinate", caffeinate)
    found["awake"] = awake
    return found


def run(cfg, monkeypatch, device: FakeDevice, *, heard: Heard | None = None, **kw) -> Heard:
    heard = heard or Heard()
    monkeypatch.setattr(command, "_device", lambda *a, **k: device)
    monkeypatch.setattr(command, "_gone", session_never_gone)
    options = dict(device=None, app_name="example", bundle_id=None, livecontainer=False,
                   lc_bundle_id=None, protocol="auto", wait=None, dry_run=False)
    command.open_with_jit(cfg, out=heard.out(), **{**options, **kw})
    return heard


async def session_never_gone(_udid: str) -> None:
    await asyncio.sleep(3600)


def test_a_txm_device_waits_for_the_request_and_ends_once(cfg, phone, monkeypatch) -> None:
    device = FakeDevice(FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=0x4000)]))
    heard = run(cfg, monkeypatch, device)
    assert heard.kinds().count("jit-end") == 1 and heard.kinds()[-1] == "jit-end"
    end = heard.last("jit-end")
    assert (end["ok"], end["mode"], end["asked"], end["let_go_by"], end["failure"]) == (
        True, "wait", True, "app", None)
    assert end["app"] == "example" and end["udid"] == UDID
    assert phone["awake"] == ["started", "ended"]
    assert readiness.opened_before(cfg.state_dir, UDID, "example")


def test_an_app_renamed_by_extra_args_is_opened_by_that_id(temp_config_env: Path, phone, monkeypatch) -> None:
    """A `-b` in `cyan.extra_args` is the id the build installed it under
    (`cyan_runner.renamed_bundle_id`): the one to find, and to launch."""
    renamed = copy.deepcopy(TEST_APP)
    renamed["cyan"]["extra_args"] = ["-b", "com.example.renamed"]
    add_app(temp_config_env, "renamed", renamed)
    phone["facts"].apps = {"com.example.renamed": {}}
    device = FakeDevice(FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=0x4000)]))
    heard = run(load_config(temp_config_env), monkeypatch, device, app_name="renamed")
    assert device.launched == ["com.example.renamed"]
    end = heard.last("jit-end")
    assert (end["ok"], end["bundle_id"]) == (True, "com.example.renamed")


def test_a_device_without_txm_attaches_and_lets_go_without_keeping_the_mac_awake(cfg, phone, monkeypatch) -> None:
    phone["facts"].product_type = "iPhone13,2"  # A14 on 26.1: no TXM
    device = FakeDevice()
    heard = run(cfg, monkeypatch, device)
    end = heard.last("jit-end")
    assert (end["ok"], end["mode"], end["let_go_by"]) == (True, "attach", "graft")
    assert phone["awake"] == []


def test_unknown_txm_is_treated_as_txm(cfg, phone, monkeypatch) -> None:
    phone["facts"].product_type = "iPad14,1"
    device = FakeDevice(FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=0x4000)]))
    assert run(cfg, monkeypatch, device).last("jit-attached")["mode"] == "wait"


@pytest.mark.parametrize("protocol, mode", [("attach", "attach"), ("wait", "wait")])
def test_the_protocol_flag_overrides_the_table(cfg, phone, monkeypatch, protocol, mode) -> None:
    device = FakeDevice(FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=0x4000)]))
    assert run(cfg, monkeypatch, device, protocol=protocol).last("jit-end")["mode"] == mode


def test_a_failure_ends_once_with_its_rule_and_exits_23(cfg, phone, monkeypatch) -> None:
    heard = Heard()
    with pytest.raises(diagnose.JitError) as raised:
        run(cfg, monkeypatch, FakeDevice(FakeDebugproxy([Exit(0)])), heard=heard)
    assert raised.value.exit_code == 23
    end = heard.last("jit-end")
    assert (end["ok"], end["failure"], end["error"]) == (False, "app-exited",
                                                         "Example+ closed before it asked for JIT")
    assert heard.kinds().count("jit-end") == 1


@pytest.mark.parametrize("changes, failure", [
    ({"connection": "network"}, "needs-usb"),
    ({"ios_version": "17.2"}, "ios-too-old"),
    ({"apps": {}}, "app-not-installed"),
])
def test_what_s_refused_before_anything_changes(cfg, phone, monkeypatch, changes, failure) -> None:
    for key, value in changes.items():
        setattr(phone["facts"], key, value)
    if failure == "needs-usb":
        monkeypatch.setattr(installer, "resolve_target",
                            lambda cfg, app, udid=None: installer.Target(UDID, "Example iPhone", "network"))
    device = FakeDevice()
    heard = Heard()
    with pytest.raises(diagnose.JitError) as raised:
        run(cfg, monkeypatch, device, heard=heard)
    assert raised.value.failure == failure and device.calls == []
    assert heard.last("jit-end")["failure"] == failure


def test_a_profile_without_debugging_is_refused(cfg, phone, monkeypatch) -> None:
    monkeypatch.setattr(developer_mode, "needed", lambda cfg, app: False)
    with pytest.raises(diagnose.JitError) as raised:
        run(cfg, monkeypatch, FakeDevice())
    assert raised.value.failure == "no-get-task-allow"


def test_developer_mode_off_is_a_next_step(cfg, phone, monkeypatch) -> None:
    def off(*_a, **_k):
        raise DeveloperModeOffError("Developer Mode is off on Example iPhone", hint="Turn it on.")

    monkeypatch.setattr(developer_mode, "require_on", off)
    heard = Heard()
    with pytest.raises(DeveloperModeOffError):
        run(cfg, monkeypatch, FakeDevice(), heard=heard)
    assert heard.last("jit-end")["next_step"] == "developer-mode"


def test_a_second_session_on_the_device_is_busy(cfg, phone, monkeypatch) -> None:
    udid_lock = cfg.cache_dir / ".locks" / f"jit-{UDID}.lock"
    udid_lock.parent.mkdir(parents=True, exist_ok=True)
    # An app that closes at once: without the lock, the run ends (as
    # app-exited) instead of waiting for a request that never comes.
    device = FakeDevice(FakeDebugproxy([Exit(0)]))

    with udid_lock.open("w") as held:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with pytest.raises(diagnose.JitError) as raised:
            run(cfg, monkeypatch, device)
    assert raised.value.failure == "busy" and device.calls == []


def test_a_dry_run_plans_and_touches_nothing(cfg, phone, monkeypatch) -> None:
    phone["facts"].ddi_mounted = False
    device = FakeDevice()
    heard = run(cfg, monkeypatch, device, dry_run=True)
    assert heard.kinds() == ["jit-plan"] and device.calls == [] and phone["awake"] == []
    plan = heard.last("jit-plan")
    assert (plan["route"], plan["ddi"], plan["mode"], plan["txm"]) == ("launch", "would-mount", "wait", True)


def test_a_stop_ends_once_as_stopped(cfg, phone, monkeypatch) -> None:
    def stopped(coro, **_k):
        coro.close()  # never started: no "was never awaited"
        raise Stopped(15)

    monkeypatch.setattr(command.device_session, "run", stopped)
    heard = Heard()
    with pytest.raises(Stopped):
        run(cfg, monkeypatch, FakeDevice(), heard=heard)
    end = heard.last("jit-end")
    assert (end["ok"], end["stopped"]) == (False, True) and heard.kinds().count("jit-end") == 1


@pytest.mark.parametrize("options", [
    {"app_name": None},                                     # nothing named
    {"bundle_id": "com.example.other"},                     # two named
    {"protocol": "sometimes"},
    {"wait": 0},
    {"wait": float("nan")},                                  # passes "<= 0" (release review)
    {"wait": float("inf")},
    {"wait": -float("inf")},
])
def test_options_that_don_t_make_sense_are_refused(cfg, phone, monkeypatch, options) -> None:
    # An app that closes at once: an option let through ends the run, not hangs it.
    with pytest.raises(ConfigError):
        run(cfg, monkeypatch, FakeDevice(FakeDebugproxy([Exit(0)])), **options)


def test_ios_27_is_warned_about_and_tried(cfg, phone, monkeypatch) -> None:
    phone["facts"].ios_version = "27.0"
    heard = run(cfg, monkeypatch, FakeDevice(FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=0x4000)])))
    assert any("isn't tested on iOS 27 yet" in w for w in heard.warnings)
    assert heard.last("jit-end")["ok"] is True


def test_an_unexpected_exception_still_ends_once_as_loop_failed(cfg, phone, monkeypatch) -> None:
    class Broken(FakeDebugproxy):
        async def sendall(self, data: bytes) -> None:
            raise RuntimeError("a bug")

    heard = Heard()
    with pytest.raises(RuntimeError):
        run(cfg, monkeypatch, FakeDevice(Broken()), heard=heard)
    assert heard.kinds().count("jit-end") == 1 and heard.last("jit-end")["failure"] == "loop-failed"


def test_an_app_that_asked_and_got_no_memory_isn_t_told_jit_is_on(cfg, phone, monkeypatch) -> None:
    proxy = FakeDebugproxy([Brk(LEGACY, x0=0, x1=0x4000)], alloc_reply="E04")
    heard = Heard()
    run(cfg, monkeypatch, FakeDevice(proxy), heard=heard)
    end = heard.last("jit-end")
    assert end["ok"] is True and end["regions"] == 0
    assert any("couldn't set aside" in w for w in heard.warnings)


def test_a_waiting_jit_whose_starter_is_gone_stops_itself(monkeypatch) -> None:
    parents = iter([100, 100, 1])
    stopped: list[str] = []
    monkeypatch.setattr(command, "_parent_pid", lambda: next(parents, 1))
    monkeypatch.setattr(command, "_stop_self", lambda: stopped.append("stop"))
    monkeypatch.setattr(command, "ORPHAN_POLL_SECONDS", 0.01)
    with command._orphan_watch(True):
        deadline = time.monotonic() + 2
        while not stopped and time.monotonic() < deadline:
            time.sleep(0.01)
    assert stopped == ["stop"]


def _held(cfg):
    lock = cfg.cache_dir / ".locks" / f"jit-{UDID}.lock"
    lock.parent.mkdir(parents=True, exist_ok=True)
    return lock.open("w")


def _watch_reads_and_reveals(phone, monkeypatch) -> list[tuple]:
    seen: list[tuple] = []

    def read_device(udid, bundle_ids, *, livecontainers, pair):
        seen.append(("read", pair))
        return phone["facts"]

    monkeypatch.setattr(readiness, "read_device", read_device)
    monkeypatch.setattr(developer_mode, "require_on", lambda *a, **k: seen.append(("reveal", k.get("reveal"))))
    return seen


def test_jit_takes_its_lock_before_trust_and_developer_mode(cfg, phone, monkeypatch) -> None:
    """A second `--jit` on the device is refused before it pairs (a Trust
    prompt) or reveals Developer Mode's switch (release review)."""
    seen = _watch_reads_and_reveals(phone, monkeypatch)
    with _held(cfg) as held:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with pytest.raises(diagnose.JitError) as raised:
            # An app that closes at once: without the lock, the run ends.
            run(cfg, monkeypatch, FakeDevice(FakeDebugproxy([Exit(0)])))
    assert raised.value.failure == "busy" and seen == []


def test_prepare_takes_the_same_lock_first(cfg, phone, monkeypatch) -> None:
    seen = _watch_reads_and_reveals(phone, monkeypatch)
    device = FakeDevice(mounted=False)
    monkeypatch.setattr(command, "_device", lambda *a, **k: device)
    with _held(cfg) as held:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with pytest.raises(diagnose.JitError) as raised:
            command.prepare(cfg, device=None, out=Heard().out())
    assert raised.value.failure == "busy" and seen == [] and device.calls == []


def test_removal_takes_the_lock_before_it_reads(cfg, phone, monkeypatch) -> None:
    seen = _watch_reads_and_reveals(phone, monkeypatch)
    with _held(cfg) as held:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with pytest.raises(diagnose.JitError) as raised:
            command.remove_ddi(cfg, device=None, out=Heard().out())
    assert raised.value.failure == "busy" and seen == []


def test_a_dry_run_reads_without_pairing_and_needs_no_lock(cfg, phone, monkeypatch) -> None:
    """A Trust prompt from a dry run is a surprise (release review); and a
    dry run during a session on the device still plans."""
    seen = _watch_reads_and_reveals(phone, monkeypatch)
    with _held(cfg) as held:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
        heard = run(cfg, monkeypatch, FakeDevice(), dry_run=True)
    assert seen == [("read", False)] and heard.kinds() == ["jit-plan"]


@pytest.mark.parametrize("bundle_id", ["com.apple.example", "COM.Apple.Example"])
def test_an_apple_bundle_id_is_refused_before_anything_reaches_the_device(cfg, phone, monkeypatch,
                                                                       bundle_id) -> None:
    """Launching it closes and relaunches a part of iOS until debugserver
    refuses (release review): refused first, as a usage error."""
    seen = _watch_reads_and_reveals(phone, monkeypatch)
    device = FakeDevice(FakeDebugproxy([Exit(0)]))
    with pytest.raises(ConfigError) as raised:
        run(cfg, monkeypatch, device, app_name=None, bundle_id=bundle_id)
    assert "com.apple." in raised.value.message and seen == [] and device.calls == []


def test_a_bundle_id_that_only_starts_like_apple_s_is_not_refused(cfg, phone, monkeypatch) -> None:
    phone["facts"].apps = {"com.applesauce.example": {}}
    device = FakeDevice(FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=0x4000)]))
    heard = run(cfg, monkeypatch, device, app_name=None, bundle_id="com.applesauce.example")
    assert device.launched == ["com.applesauce.example"] and heard.last("jit-end")["ok"] is True



# --- the words of a refusal say what's really going on (docs pass, 2026-12-01) ----


@pytest.mark.parametrize("holder, words", [
    ("open", "Graft is already opening an app with JIT on Example iPhone"),
    ("prepare", "Graft is already setting up the developer disk image on Example iPhone"),
    ("remove", "Graft is already removing the developer disk image from Example iPhone"),
])
def test_busy_names_what_holds_the_device(cfg, phone, monkeypatch, holder: str, words: str) -> None:
    """`--jit-prepare` and `--jit-remove-ddi` hold the same lock as `--jit`:
    a second run says which of the three it's waiting on."""
    monkeypatch.setattr(command, "_device", lambda *a, **k: FakeDevice())
    with command._one_session(cfg, UDID, {"device": "Example iPhone", "udid": UDID}, holder):
        with pytest.raises(diagnose.JitError) as raised:
            command.remove_ddi(cfg, device=None, out=Heard().out())
    assert raised.value.failure == "busy" and raised.value.message == words


def test_a_busy_device_s_holder_survives_a_second_open_of_the_lock(cfg, phone, monkeypatch) -> None:
    """The second run mustn't wipe what the first wrote (opening the lock
    with "w" truncated it before the lock was tried)."""
    lock = cfg.cache_dir / ".locks" / f"jit-{UDID}.lock"
    with command._one_session(cfg, UDID, {"device": "Example iPhone", "udid": UDID}, "prepare"):
        with pytest.raises(diagnose.JitError):
            command.prepare(cfg, device=None, out=Heard().out())
        assert lock.read_text().split()[1] == "prepare"


def test_a_dry_run_refused_for_trust_says_a_real_run_asks(cfg, phone, monkeypatch) -> None:
    """A dry run never pairs, so "tap Trust if it asks" never comes true there."""
    phone["facts"] = readiness.DeviceFacts(udid=UDID, connection="usb", unread="not-trusted")
    with pytest.raises(diagnose.JitError) as raised:
        run(cfg, monkeypatch, FakeDevice(), dry_run=True)
    assert raised.value.failure == "not-paired"
    assert "--dry-run" in (raised.value.hint or "") and "if it asks" not in (raised.value.hint or "")
    with pytest.raises(diagnose.JitError) as real:
        run(cfg, monkeypatch, FakeDevice())
    assert real.value.hint == "Unlock it, and tap Trust if it asks."
