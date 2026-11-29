"""Putting the app on screen before frida-ios-dump attaches to it.

`ensure_frontmost` is what turns two actions into one: the user no longer has
to pick up the phone and open the app first. It answers with an outcome rather
than a boolean, because the ways a launch fails want opposite advice.
"""

from __future__ import annotations

from types import SimpleNamespace

import pytest

from graft_ipa.dump import frida_client, launch, tunnel
from graft_ipa.dump.base import DecryptError


class _FakeFrida:
    def __init__(self, spawned):
        self.device = _FakeDevice(spawned)


class _FakeDevice:
    def __init__(self, spawned):
        self._spawned = spawned

    def spawn(self, argv):
        self._spawned.append(argv)
        return 4242

    def resume(self, pid):
        assert pid == 4242


def _no_waiting(monkeypatch):
    monkeypatch.setattr(launch.time, "sleep", lambda _s: None)


class TestLaunchingTheAppToDumpIt:

    def test_an_app_already_on_screen_is_left_alone(self, monkeypatch):
        """Respawning would kill and relaunch it, throwing away whatever state
        made the user open it."""
        monkeypatch.setattr(frida_client, "frontmost_app", lambda _: "com.x")

        def explode(*_a, **_k):
            raise AssertionError("must not relaunch an app that is already on screen")

        monkeypatch.setattr(frida_client, "import_frida", explode)
        assert launch.ensure_frontmost("com.x", None) == launch.LAUNCH_OK

    def test_a_backgrounded_app_is_launched_and_waited_for(self, monkeypatch):
        """iOS freezes a backgrounded app, so it keeps its pid and passes an
        "is it running" check while the attach times out. Launching it is the
        fix; confirming it arrived is what makes the dump reliable."""
        answers = iter([None, None, "com.x"])
        monkeypatch.setattr(frida_client, "frontmost_app", lambda _: next(answers))
        spawned = []
        monkeypatch.setattr(frida_client, "import_frida", lambda _need: _FakeFrida(spawned))
        monkeypatch.setattr(frida_client, "frida_device", lambda f, u: f.device)
        monkeypatch.setattr(launch, "pid_alive", lambda *_a: True)
        _no_waiting(monkeypatch)
        assert launch.ensure_frontmost("com.x", None) == launch.LAUNCH_OK
        assert spawned == [["com.x"]], "launched exactly once"

    def test_a_refused_launch_is_reported_not_raised(self, monkeypatch):
        """iOS will not launch anything while locked. The caller's error names
        that better than this can, so it answers with an outcome."""
        monkeypatch.setattr(frida_client, "frontmost_app", lambda _: None)

        class Refuses:
            def spawn(self, _):
                raise RuntimeError("unable to launch: device is locked")

        monkeypatch.setattr(frida_client, "import_frida", lambda _need: object())
        monkeypatch.setattr(frida_client, "frida_device", lambda f, u: Refuses())
        assert launch.ensure_frontmost("com.x", None) == launch.LAUNCH_REFUSED

    @pytest.mark.parametrize("why, outcome", [
        ("Unable to launch com.x because the device was not, or could not be, unlocked.",
         "launch-locked"),
        ('Application info provider (FBSApplicationLibrary) returned nil for "com.x"',
         "launch-not-installed"),
        ("Unable to launch com.x because it is restricted.", "launch-restricted"),
    ])
    def test_ios_s_own_reason_for_a_refusal_is_kept(self, monkeypatch, why, outcome):
        """frida passes FrontBoard's reason on (a real iPhone, iOS 16.3.1). All
        three were "unlock the device": an app that wasn't installed, and one
        offloaded, were sent to unlock a phone that was already unlocked."""
        monkeypatch.setattr(frida_client, "frontmost_app", lambda _: None)

        class Refuses:
            def spawn(self, _):
                raise frida_client.FridaProbeError(
                    "unable to launch iOS app via FBS: The operation couldn\u2019t be completed. " + why)

        monkeypatch.setattr(frida_client, "import_frida", lambda _need: object())
        monkeypatch.setattr(frida_client, "frida_device", lambda f, u: Refuses())
        got = launch.ensure_frontmost("com.x", None)
        assert got == outcome
        e = launch.launch_error("com.x", got)
        assert type(e).__name__ == "AppWillNotRunError", "no backend can get past iOS's refusal"

    def test_an_app_that_kills_itself_is_retried_through_the_device_launcher(self, monkeypatch):
        """Some apps exit within a second of a frida spawn, because they inspect
        their process for a debugger *as they boot*. `uiopen` gives them a boot
        with no frida in it, so the death is worth one clean retry before it
        becomes a verdict."""
        monkeypatch.setattr(frida_client, "frontmost_app", lambda _: None)
        monkeypatch.setattr(frida_client, "import_frida", lambda _need: _FakeFrida([]))
        monkeypatch.setattr(frida_client, "frida_device", lambda f, u: f.device)
        monkeypatch.setattr(launch, "pid_alive", lambda *_a: False)
        _no_waiting(monkeypatch)
        tried = []
        monkeypatch.setattr(launch, "launch_via_uiopen", lambda b, u: tried.append(b) or False)
        assert launch.ensure_frontmost("com.x", None) == launch.LAUNCH_DIED_ONCE
        assert tried == ["com.x"], "the second launcher must actually be tried"

    def test_an_app_alive_but_never_on_screen_is_not_called_dead(self, monkeypatch):
        """A slow start and a refusal to run want opposite advice."""
        monkeypatch.setattr(frida_client, "frontmost_app", lambda _: None)
        monkeypatch.setattr(frida_client, "import_frida", lambda _need: _FakeFrida([]))
        monkeypatch.setattr(frida_client, "frida_device", lambda f, u: f.device)
        monkeypatch.setattr(launch, "pid_alive", lambda *_a: True)
        _no_waiting(monkeypatch)
        clock = iter(range(0, 200))
        monkeypatch.setattr(launch.time, "time", lambda: next(clock))
        assert launch.ensure_frontmost("com.x", None) == launch.LAUNCH_SLOW


class TestAnUnreachableSecondLauncher:
    """`uiopen` failing to *run* is not the app dying again.

    Reporting it as a second death made the error claim the app "quit twice,
    once from the device's own launcher" about an attempt that never happened,
    and ended the fallback on that word, so bagbak, which launches over frida's
    transport and needs no device SSH, was never tried.
    """

    def _dies_under_frida(self, monkeypatch):
        monkeypatch.setattr(frida_client, "frontmost_app", lambda _: None)
        monkeypatch.setattr(frida_client, "import_frida", lambda _n: _FakeFrida([]))
        monkeypatch.setattr(frida_client, "frida_device", lambda f, u: f.device)
        monkeypatch.setattr(launch, "pid_alive", lambda *_a: False)
        _no_waiting(monkeypatch)

    def test_an_unreachable_launcher_is_its_own_outcome(self, monkeypatch):
        self._dies_under_frida(monkeypatch)
        monkeypatch.setattr(launch, "launch_via_uiopen", lambda *_a: False)
        assert launch.ensure_frontmost("com.x", None) == launch.LAUNCH_DIED_ONCE

    def test_it_does_not_end_the_fallback(self):
        """One death under one launcher has not shown the app refuses to run."""
        e = launch.launch_error("com.x", launch.LAUNCH_DIED_ONCE)
        assert "could not be reached" in (e.hint or "")
        assert "twice" not in (e.hint or ""), "the second launch never happened"
        assert type(e) is DecryptError

    def test_a_death_seen_through_both_launchers_still_ends_it(self):
        e = launch.launch_error("com.x", launch.LAUNCH_DIED)
        assert "twice" in (e.hint or "")


class TestTheFallbackLauncherCredentials:
    """The same credentials the dump uses, in the same order."""

    def _capture(self, monkeypatch):
        seen = {}

        class Client:
            def set_missing_host_key_policy(self, _p): pass
            def connect(self, *_a, **kw): seen.update(kw)
            def exec_command(self, *_a, **_k):
                class S:
                    def read(self): return b""
                return (None, S(), None)
            def close(self): pass

        monkeypatch.setattr(
            tunnel, "import_paramiko",
            lambda: SimpleNamespace(SSHClient=Client, AutoAddPolicy=object),
        )
        # The connected socket, which paramiko is handed as `sock=`.
        monkeypatch.setattr(tunnel, "with_tunnel", lambda _u, work: work(object()))
        return seen

    def test_a_key_is_used_when_one_is_configured(self, monkeypatch):
        """`resolve_ssh_password` falls back to "alpine" rather than returning
        empty, so a key user was silently sending the wrong password, and the
        caller then reported the app as having died a second time."""
        monkeypatch.setenv("GRAFT_SSH_KEY", "/home/me/.ssh/id_ed25519")
        seen = self._capture(monkeypatch)
        assert launch.launch_via_uiopen("com.x", "U") is True
        assert seen["key_filename"] == "/home/me/.ssh/id_ed25519"
        assert seen["password"] is None

    def test_a_password_is_used_when_no_key_is_configured(self, monkeypatch):
        monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
        monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "hunter2")
        seen = self._capture(monkeypatch)
        assert launch.launch_via_uiopen("com.x", "U") is True
        assert seen["password"] == "hunter2" and seen["key_filename"] is None


class TestATransientDeviceBlip:
    """`frontmost_app` raises when frida is unreachable, and the launch wait
    polls it thirty times over a phone that was just told to spawn an app."""

    def test_one_unreachable_poll_does_not_abort_the_dump(self, monkeypatch):
        """It aborted with "restart the jailbreak" about a jailbreak that was
        fine, and, being a plain DecryptError, the fallback then spent another
        minute re-dumping with bagbak."""
        answers = iter([DecryptError("couldn't reach frida-server"), None, "com.x"])

        def flaky(_udid):
            nxt = next(answers)
            if isinstance(nxt, Exception):
                raise nxt
            return nxt

        monkeypatch.setattr(frida_client, "frontmost_app", flaky)
        monkeypatch.setattr(launch, "pid_alive", lambda *_a: True)
        _no_waiting(monkeypatch)
        assert launch.wait_for_foreground("com.x", None, pid=1) == launch.LAUNCH_OK
