"""A whole Open with JIT session against stand-ins (spec §3.1, §3.3, §5):
the steps in order, both routes, the disk image, attach mode and wait mode,
and the failures before Graft is attached. Task 10's file has the ways out."""

from __future__ import annotations

import asyncio

import pytest

from graft_ipa.jit import diagnose, livecontainer, rsp, session
from graft_ipa.jit.protocol import LEGACY, UNIVERSAL
from tests.jit_fake_debugproxy import (
    Brk,
    Exit,
    FakeDebugproxy,
    stand_in_checked,  # noqa: F401  (autouse)
)
from tests.jit_fakes import LC, LC_PATH, UDID, FakeDevice, Said, never_gone

HELD = "tried to attach to process already being debugged"


def plan(**changes) -> session.Plan:
    base = dict(udid=UDID, device="Example iPhone", app="Example", bundle_id="com.example.app",
                livecontainer=False, mode="wait", txm=True)
    return session.Plan(**{**base, **changes})


def run(p: session.Plan, device: FakeDevice, said: Said | None = None) -> session.Result:
    return asyncio.run(session.open_with_jit(p, device, said or Said(), gone=never_gone))


def test_attach_mode_attaches_and_lets_go_at_once() -> None:
    device, said = FakeDevice(), Said()
    result = run(plan(mode="attach", txm=False), device, said)
    assert (result.ok, result.let_go_by, result.asked) == (True, "graft", False)
    assert said.steps() == [("connect", "start"), ("connect", "end"), ("ddi", "start"),
                            ("ddi", "skipped"), ("launch", "start"), ("launch", "end"),
                            ("attach", "start"), ("attach", "end"), ("detach", "start"),
                            ("detach", "end")]
    assert said.has("attached", 4242, "app", "attach")
    assert device.launched == ["com.example.app"] and "vAttach;1092" in device.proxy.packets
    assert device.proxy.detached and device.closed and device.proxy.closed
    assert device.killed == []  # attached and let go: never killed


def test_wait_mode_answers_the_legacy_request_and_lets_go() -> None:
    proxy = FakeDebugproxy([Brk(LEGACY, x0=0x12B400000, x1=0x8000000)])
    device, said = FakeDevice(proxy), Said()
    result = run(plan(), device, said)
    assert (result.ok, result.let_go_by, result.asked, result.regions) == (True, "app", True, 1)
    assert result.prepared_bytes == 0x8000000
    assert said.has("waiting",) and said.has("request", "legacy", True)
    assert ("wait", "end") in said.steps() and proxy.detached and device.closed


def test_an_unmounted_disk_image_is_set_up_and_its_phases_said() -> None:
    device, said = FakeDevice(mounted=False), Said()
    run(plan(mode="attach"), device, said)
    ddi = [(e[2], e[3]) for e in said.events if e[0] == "step" and e[1] == "ddi"]
    assert ddi == [("start", None), ("start", "download"), ("progress", "download"),
                   ("start", "approve"), ("start", "mount"), ("end", None)]


def test_an_app_that_asks_then_ends_is_done() -> None:
    proxy = FakeDebugproxy([Brk(UNIVERSAL, x16=1, x0=0x20000000, x1=0x4000), Exit(0)])
    result = run(plan(), FakeDevice(proxy))
    assert (result.ok, result.let_go_by, result.asked) == (True, "exit", True)
    assert "D" not in proxy.packets


def test_an_app_that_ends_without_asking_is_said() -> None:
    proxy = FakeDebugproxy([Exit(0)])
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(), FakeDevice(proxy))
    assert raised.value.failure == "app-exited"
    assert raised.value.message == "Example closed before it asked for JIT"
    assert "D" not in proxy.packets


def test_e96_is_the_held_app_and_nothing_is_let_go() -> None:
    proxy = FakeDebugproxy(attach_reply=f"E96;{HELD.encode().hex()}")
    device = FakeDevice(proxy)
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(), device)
    assert raised.value.failure == "already-debugged"
    assert raised.value.hint.startswith("Close Example in the App Switcher and open it again")
    assert "D" not in proxy.packets and device.closed


def test_a_refused_attach_after_the_launch_kills_the_frozen_app() -> None:
    """Launched suspended and never attached, the app would stay frozen on
    the device (release review B3)."""
    device = FakeDevice(FakeDebugproxy(attach_reply=f"E01;{b'no'.hex()}"))
    with pytest.raises(diagnose.JitError):
        run(plan(), device)
    assert device.killed == [4242] and device.calls.index("kill") < device.calls.index("close")


def test_a_handshake_failure_after_the_launch_kills_the_frozen_app(monkeypatch) -> None:
    monkeypatch.setattr(rsp, "HANDSHAKE_SECONDS", 0.05)
    device = FakeDevice(FakeDebugproxy(silent=("QSetDetachOnError",)))
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(), device)
    assert raised.value.failure == "tunnel-failed" and device.killed == [4242]


def test_a_stop_during_the_launch_still_learns_the_pid_and_kills_it() -> None:
    device = FakeDevice(launch_delay=0.2)

    async def go():
        task = asyncio.ensure_future(session.open_with_jit(plan(), device, Said(), gone=never_gone))
        while "launch" not in device.calls:
            await asyncio.sleep(0.01)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task

    asyncio.run(go())
    assert device.killed == [4242] and device.closed


def test_a_livecontainer_guest_is_never_killed() -> None:
    proxy = FakeDebugproxy(attach_reply=f"E01;{b'no'.hex()}")
    device = FakeDevice(proxy, listings=[[], [{"pid": 20, "bundleIdentifier": f"{LC}.LiveProcess"}]])
    with pytest.raises(diagnose.JitError):
        run(plan(livecontainer=True, bundle_id=None, lc_bundle_id=LC, lc_path=LC_PATH), device)
    assert device.killed == []


def test_e96_in_livecontainer_says_to_close_livecontainer() -> None:
    proxy = FakeDebugproxy(attach_reply=f"E96;{HELD.encode().hex()}")
    device = FakeDevice(proxy, listings=[[], [{"pid": 20, "bundleIdentifier": f"{LC}.LiveProcess"}]])
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(livecontainer=True, bundle_id=None, lc_bundle_id=LC, lc_path=LC_PATH), device)
    assert raised.value.failure == "lc-already-debugged"


def test_another_attach_refusal_says_debugserver_s_words() -> None:
    proxy = FakeDebugproxy(attach_reply=f"E01;{b'no such process'.hex()}")
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(), FakeDevice(proxy))
    assert raised.value.failure == "attach-failed"
    assert raised.value.message == "Graft couldn't attach to Example: E01: no such process"


class LaunchingApplicationError(Exception):
    """Named as pymobiledevice3's is: rules match on the class name and text."""


@pytest.mark.parametrize("error, key", [
    (LaunchingApplicationError("Unable to launch com.example.app because the device was not, "
                               "or could not be, unlocked"), "launch-locked"),
    (LaunchingApplicationError("The operation couldn't be completed"), "launch-refused"),
])
def test_a_launch_that_fails_is_said(error, key) -> None:
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(), FakeDevice(launch_error=error))
    assert raised.value.failure == key
    if key == "launch-refused":  # the device's own words are kept
        assert "The operation couldn't be completed" in raised.value.message


class PasswordRequiredError(Exception):
    pass


def test_a_device_that_hasn_t_trusted_this_mac_says_how() -> None:
    device = FakeDevice(open_error=PasswordRequiredError())
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(), device)
    assert raised.value.failure == "not-paired" and "re-run" not in (raised.value.hint or "")
    assert device.closed


def test_a_tunnel_that_doesn_t_open_in_time(monkeypatch) -> None:
    monkeypatch.setattr(session, "TUNNEL_SECONDS", 0.05)
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(), FakeDevice(open_hangs=True))
    assert raised.value.failure == "tunnel-failed"


def test_livecontainer_watches_and_never_launches() -> None:
    proxy = FakeDebugproxy([Brk(LEGACY, x0=0x20000000, x1=0x4000)])
    existing = {"pid": 10, "bundleIdentifier": f"{LC}.LiveProcess"}
    new = {"pid": 20, "bundleIdentifier": f"{LC}.LiveProcess"}
    device, said = FakeDevice(proxy, listings=[[existing], [existing, new]]), Said()
    result = run(plan(livecontainer=True, bundle_id=None, lc_bundle_id=LC, lc_path=LC_PATH),
                 device, said)
    assert result.ok and device.launched == [] and "vAttach;14" in proxy.packets
    assert said.has("attached", 20, "liveprocess", "wait")
    assert ("watch", "start") in said.steps() and ("watch", "end") in said.steps()


def test_a_pid_that_isn_t_a_liveprocess_after_the_attach_is_let_go() -> None:
    """Re-checked once attached: the pid could have ended and been reused."""
    proxy = FakeDebugproxy()
    new = {"pid": 20, "bundleIdentifier": f"{LC}.LiveProcess"}
    device = FakeDevice(proxy, listings=[[], [new], []])
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(livecontainer=True, bundle_id=None, lc_bundle_id=LC, lc_path=LC_PATH), device)
    assert raised.value.failure == "lc-process-changed" and proxy.detached


def test_livecontainer_with_nothing_started_says_what_to_check(monkeypatch) -> None:
    monkeypatch.setattr(livecontainer, "WATCH_SECONDS", 0.05)
    monkeypatch.setattr(livecontainer, "POLL_SECONDS", 0.01)
    with pytest.raises(diagnose.JitError) as raised:
        run(plan(livecontainer=True, bundle_id=None, lc_bundle_id=LC, lc_path=LC_PATH), FakeDevice())
    assert raised.value.failure == "lc-no-process"
    assert "Multitask is set to Yes" in raised.value.hint
    assert "when Graft says it's watching" in raised.value.hint
