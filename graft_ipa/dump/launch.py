"""Put the app on screen before frida-ios-dump attaches to it.

What makes a dump one action instead of two. Attaching to a live, foreground
app is the only reliable way to get a decrypted main binary, but it used to
mean the user had to pick up the device, open the app, and come back, because
a dump of a backgrounded app fails: iOS *freezes* it, so it keeps its pid and
passes a "is it running" check while the attach times out.
"""

from __future__ import annotations

import shlex
import time

from . import diagnose, frida_client, tunnel
from .base import DecryptError

#: How long to wait for a launched app to reach the foreground, and how long to
#: let it settle once there. The launch itself takes about a second on a recent
#: iPhone; the settle is for frida-ios-dump, which decrypts the modules the
#: process has actually *loaded*, and an app one frame old has loaded fewer of
#: its frameworks than one that has drawn its first screen.
FOREGROUND_TIMEOUT = 15.0
FOREGROUND_SETTLE = 2.5

#: Why an app is not on screen. Four answers, because they need four different
#: responses: each failure is its own rule in `diagnose.RULES`, by this key.
LAUNCH_OK = "ok"
LAUNCH_REFUSED = "launch-refused"           # the launch itself did not take
LAUNCH_DIED = "launch-died"                 # it started, then exited on its own
LAUNCH_SLOW = "launch-never-fronted"        # alive, but never came to the front
LAUNCH_DIED_ONCE = "launch-died-once"       # died under frida; the second launcher was unreachable


def ensure_frontmost(bundle_id: str, udid: str | None, *, on_line=None) -> str:
    """Put `bundle_id` on screen, launching it if it is not, and say what happened.

    Two ways to launch it, tried in that order:

      frida spawn+resume   a real launch, about a second, and needs nothing but
                           the frida connection the dump already has.
      uiopen over SSH      the device's own launcher, with no frida present at
                           startup. An app that inspects its process for a
                           debugger *as it boots* sees a clean one this way.

    Already-frontmost apps are left strictly alone: respawning one would kill
    and relaunch it, throwing away whatever state made the user open it.

    Returns a `LAUNCH_*` outcome rather than raising, because the caller phrases
    the error (`launch_error`) and these four need four different sentences.
    """
    if frida_client.frontmost_app(udid) == bundle_id:
        return LAUNCH_OK

    frida = frida_client.import_frida("launch the app to dump it")
    if on_line:
        on_line(f"launching {bundle_id} on the device")
    try:
        device = frida_client.frida_device(frida, udid)
        pid = device.spawn([bundle_id])
        device.resume(pid)
    except Exception as e:
        # A locked phone refuses the launch, as does an app that is not
        # installed or one iOS holds back. iOS's own reason, which frida
        # passes on, says which; the generic refusal only when it names none.
        known = diagnose.match(diagnose.LAUNCH, str(e))
        return known.key if known else LAUNCH_REFUSED

    outcome = wait_for_foreground(bundle_id, udid, pid=pid)
    if outcome != LAUNCH_DIED:
        return outcome

    # It killed itself under a spawn. Worth one clean launch: some apps only
    # look for a debugger while they boot, and `uiopen` gives them a boot with
    # no frida in it.
    if on_line:
        on_line(f"{bundle_id} exited on launch — retrying with the device's own launcher")
    if not launch_via_uiopen(bundle_id, udid):
        # The second launcher was never reached: no SSH, no credential, no
        # `uiopen`. Saying LAUNCH_DIED here claimed the app "quit twice, once
        # from the device's own launcher" about an attempt that never happened,
        # and ended the fallback on that word, so bagbak (which launches over
        # frida's transport and needs no device SSH) was never tried.
        return LAUNCH_DIED_ONCE
    return wait_for_foreground(bundle_id, udid)


def wait_for_foreground(bundle_id: str, udid: str | None, *, pid: int | None = None) -> str:
    """Watch for `bundle_id` to reach the front, and notice if it dies instead.

    Liveness is polled as well as the frontmost app, because "this app refuses to
    run" and "this app is slow to start" look identical from a timeout and want
    opposite advice.

    By pid when we spawned it, by bundle id when the device's own launcher did.
    Not a detail: passing no pid there meant the second launch could not be
    seen to die, so an app that quits within a second every time was reported
    as "still running, just slow".

    A missing process is only a death after two consecutive misses. One is what a
    launch that has not registered yet looks like.
    """
    misses = 0
    deadline = time.time() + FOREGROUND_TIMEOUT
    while time.time() < deadline:
        time.sleep(0.5)
        # `frontmost_app` *raises* when frida is unreachable, and this polls it
        # thirty times over a phone that was just told to spawn an app, so one
        # blip (a Wi-Fi device leaving usbmux, frida-server busy over the spawn)
        # aborted the dump with "restart the jailbreak" about a healthy one.
        # The liveness probes beside this already swallow the same exception; a
        # poll is not the place to decide the device is gone, and if it really
        # is, the dump says so properly.
        try:
            on_screen = frida_client.frontmost_app(udid)
        except DecryptError:
            on_screen = None
        if on_screen == bundle_id:
            time.sleep(FOREGROUND_SETTLE)
            return LAUNCH_OK
        running = (
            pid_alive(pid, udid) if pid is not None
            else app_pid(bundle_id, udid) is not None
        )
        misses = 0 if running else misses + 1
        if misses >= 2:
            return LAUNCH_DIED
    return LAUNCH_SLOW


def app_pid(bundle_id: str, udid: str | None) -> int | None:
    """The live pid of `bundle_id`, or None if it is not running."""
    try:
        frida = frida_client.import_frida("check the app is still running")
        device = frida_client.frida_device(frida, udid)
        for app in device.enumerate_applications():
            if app.identifier == bundle_id:
                return app.pid or None
    except Exception:
        return None
    return None


def pid_alive(pid: int, udid: str | None) -> bool:
    try:
        frida = frida_client.import_frida("check the app is still running")
        device = frida_client.frida_device(frida, udid)
        return any(p.pid == pid for p in device.enumerate_processes())
    except Exception:
        # Can't tell; assume it is alive rather than report a death we did not
        # observe.
        return True


def launch_via_uiopen(bundle_id: str, udid: str | None) -> bool:
    """Launch through the device's own launcher, over SSH. False if we can't.

    `uiopen` ships with the jailbreak (`/var/jb/usr/bin/uiopen` on a rootless
    one) and is what a tap on the icon amounts to: no frida, no injection,
    nothing for a startup check to find.

    The same credentials the dump itself uses, in the same order: a key when
    `GRAFT_SSH_KEY` names one, the password otherwise. Sending only the
    password meant a key-configured phone (whose stored password is the
    "alpine" default) failed at auth, and the caller then reported the app as
    having died a second time.
    """
    def run(client) -> bool:
        # `shlex.quote` because a bundle id is device data, not ours.
        client.exec_command(f"uiopen --bundleid {shlex.quote(bundle_id)}",
                            timeout=tunnel.PROBE_TIMEOUT)[1].read()
        return True

    return bool(tunnel.over_ssh(udid, run, key=tunnel.ssh_key(), failed=False))


def launch_error(bundle_id: str, outcome: str) -> DecryptError:
    """The error for a launch that did not end on screen.

    An AppWillNotRunError, which ends the fallback, when no backend can do
    better: a death seen through *both* launchers, and a refused launch (bagbak
    spawns over frida's transport too, so a locked phone or a missing app stops
    it at the same wall). A slow app is running, and one that died with the
    second launcher merely unreachable has not been shown to refuse anything;
    both are ordinary failures the other backend may get past.
    """
    return diagnose.error(outcome, bundle_id=bundle_id)
