"""Graft's questions to frida on the device, asked through frida-ios-dump's
own Python.

The CLI never imports frida itself. The frida it asks is the one that runs
frida-ios-dump's `dump.py` (`frida_venv.python`): Graft.app's own Python,
whose frida 16.6.6 is in the app, for the copy the app carries; that copy's
virtualenv's for one set up elsewhere. So each question runs
`graft_ipa/frida_probe.py` under that interpreter, one subprocess per
question, argv only, no shell; the answer is the probe's last stdout line, as
JSON.

The few calls Graft makes are shaped like frida's own objects
(`get_device(...).enumerate_processes()`), so the code that asks them reads as
it did when frida was imported here.
"""

from __future__ import annotations

import json
import re
import shlex
import subprocess
from dataclasses import dataclass
from pathlib import Path

from ..child_env import child_env
from . import compat, diagnose, frida_venv, tunnel
from .base import DecryptError

#: Graft's questions to frida, run by frida-ios-dump's own interpreter.
FRIDA_PROBE = Path(__file__).resolve().parent.parent / "frida_probe.py"
#: How long one question may take: frida's own connect timeout is 10s.
QUESTION_TIMEOUT = 30


class FridaProbeError(Exception):
    """frida, asked through `frida_probe.py`, failed or gave no answer."""


class ProbeFailed(FridaProbeError):
    """Graft's own question failed on this Mac: frida-ios-dump's Python didn't
    run, didn't answer in time, or printed no answer (a dyld error, say). Says
    nothing about the phone."""


class FridaNotImportable(FridaProbeError):
    """frida-ios-dump's Python has no frida that imports (the probe's reply
    says `frida: null`): this Mac's problem, never the phone's."""


def frida_not_importable(e: FridaNotImportable, need: str) -> DecryptError:
    """The error for `e`: what needed frida, and how to put it back in
    frida-ios-dump's virtualenv, or, for Graft.app's own, the app. Every
    caller that asks frida and would read a failure as the phone's says this
    instead, before its own words."""
    if frida_venv.uses_bundled():
        return DecryptError(
            f"the frida module is needed to {need}, and Graft.app's own Python can't import frida: {e}",
            hint=f"the device is fine: {frida_venv.BUNDLED_FIX}",
        )
    pip = shlex.quote(str(frida_venv.pip()))
    return DecryptError(
        f"the frida module is needed to {need}, and frida-ios-dump's virtualenv can't import frida: {e}",
        hint=f"reinstall it there: `{pip} install 'frida==16.*'` (the device is fine), or "
        f"{frida_venv.setup_hint()}",
    )


class _Answer:
    """One record of a probe's answer, read as frida's objects are."""

    def __init__(self, fields: dict) -> None:
        self.__dict__.update(fields)


class ProbedFrida:
    """The few calls Graft makes on frida, each asked of `frida_probe.py`
    under frida-ios-dump's Python (`frida_venv.python`)."""

    def __init__(self, python: Path) -> None:
        self.python = python

    def ask(self, question: str, *, device: str | None = None, bundle_id: str | None = None):
        argv = [*frida_venv.command(self.python, isolated=True), str(FRIDA_PROBE), question]
        if device:
            argv += ["--device", device]
        if bundle_id is not None:
            argv.append(bundle_id)
        try:
            proc = subprocess.run(argv, capture_output=True, text=True, timeout=QUESTION_TIMEOUT,
                                  env=child_env())
        except (OSError, subprocess.SubprocessError) as e:
            raise ProbeFailed(f"couldn't ask frida through {self.python}: {e}") from e
        lines = [line for line in (proc.stdout or "").splitlines() if line.startswith("{")]
        try:
            reply = json.loads(lines[-1]) if lines else None
        except ValueError:
            reply = None
        if not isinstance(reply, dict):
            tail = ((proc.stderr or "") + (proc.stdout or "")).strip().splitlines()[-3:]
            raise ProbeFailed(f"frida-ios-dump's Python gave no answer (exit {proc.returncode}): "
                              + (" / ".join(tail) or "no output"))
        if not reply.get("ok"):
            error = str(reply.get("error") or "frida failed")
            # The probe names frida's version on every answer it could import
            # frida for, and null when it couldn't.
            if "frida" in reply and reply["frida"] is None:
                raise FridaNotImportable(error)
            raise FridaProbeError(error)
        return reply.get("result")

    @property
    def __version__(self) -> str:
        try:
            return str(self.ask("version"))
        except FridaProbeError:
            return "unknown"

    def enumerate_devices(self) -> list[_Answer]:
        return [_Answer(d) for d in self.ask("devices")]

    def get_device(self, udid: str, timeout: int = 10) -> ProbedDevice:
        return ProbedDevice(self, udid)

    def get_usb_device(self, timeout: int = 10) -> ProbedDevice:
        return ProbedDevice(self, None)


class ProbedDevice:
    """One device, asked through `ProbedFrida`. Nothing is connected until a
    question is asked, so a missing device fails there, inside the caller's
    own try, as `frida.get_device` failing would have."""

    def __init__(self, frida: ProbedFrida, udid: str | None) -> None:
        self.frida, self.udid = frida, udid
        self._launched: set[int] = set()

    def enumerate_processes(self) -> list[_Answer]:
        return [_Answer(p) for p in self.frida.ask("processes", device=self.udid)]

    def enumerate_applications(self) -> list[_Answer]:
        return [_Answer(a) for a in self.frida.ask("applications", device=self.udid)]

    def get_frontmost_application(self) -> _Answer | None:
        app = self.frida.ask("frontmost", device=self.udid)
        return _Answer(app) if app else None

    def spawn(self, argv: list[str]) -> int:
        """Launch the app: spawned *and resumed*, in one probe. A spawned
        process is frida's to hold suspended, and the probe that spawned it
        exits straight after, so the resume can't wait for another."""
        (bundle_id,) = argv
        pid = int(self.frida.ask("launch", device=self.udid, bundle_id=bundle_id)["pid"])
        self._launched.add(pid)
        return pid

    def resume(self, pid: int) -> None:
        if pid not in self._launched:
            raise FridaProbeError(f"pid {pid} wasn't launched here, and only a launch resumes")


def import_frida(need: str) -> ProbedFrida:
    """frida, as frida-ios-dump's Python has it, or a DecryptError naming
    what needed it and how to set frida-ios-dump up.

    Every frida caller goes through here, bar the noun: one copy of the hint.
    """
    python = frida_venv.python()
    if python is None:
        raise DecryptError(
            f"the frida module is needed to {need}",
            hint="Graft asks frida through frida-ios-dump's own Python, and frida-ios-dump is not set up: "
            f"{frida_venv.setup_hint()}",
        )
    return ProbedFrida(python)


def frida_device(frida, udid: str | None):
    """Select the target device: the named one, or the sole USB device.

    Beside `import_frida` so a change to the connect (the 10s timeout, a new
    selection case) lands once. Called *inside* each caller's own try, because
    the callers disagree on what a connection failure means: `launch.app_pid`
    reads it as "not running", `frontmost_app` as an error worth a hint.
    """
    return frida.get_device(udid, timeout=10) if udid else frida.get_usb_device(timeout=10)


def frontmost_app(udid: str | None) -> str | None:
    """Bundle id of the app on screen right now, or None if there is none.

    "Has a live pid" is not enough: iOS *freezes* a backgrounded app without
    killing it, so a suspended app keeps its pid while a frida attach against
    it times out. The frontmost app is the one guaranteed foreground-active, so
    targeting it is what makes the attach reliable. It also drops the bundle id
    the user would otherwise type: open the app, dump what's frontmost.

    None for the home or lock screen (no frontmost app), a normal state the
    caller turns into "open an app first", distinct from the device being
    unreachable, which raises with its own hint.
    """
    frida = import_frida("read the foreground app")
    try:
        device = frida_device(frida, udid)
        app = device.get_frontmost_application()
    except FridaNotImportable as e:
        raise frida_not_importable(e, "read the foreground app") from e
    except Exception as e:
        # The device not trusting this Mac stops frida before frida-server,
        # and restarting the jailbreak, the generic advice, can't help it.
        if diagnose.rule("device-not-trusted").pattern.search(str(e)):
            raise diagnose.error("device-not-trusted") from e
        raise diagnose.error("frida-server-unreachable", need="read the foreground app") from e
    return app.identifier if app else None


def server_path(udid: str | None) -> str | None:
    """frida-server's own path on the device, read through frida with no login,
    or None if frida can't be asked. It names the jailbreak's layout."""
    try:
        return import_frida("read frida-server's path").ask("server-path", device=udid)
    except Exception:
        return None


#: The jailbreak's layout, read over SSH when frida can't name frida-server's
#: path: a rootless jailbreak lives under /var/jb.
JAILBREAK_TYPE_COMMAND = "test -d /var/jb && echo rootless || echo rootful"


@dataclass(frozen=True)
class SSHRead:
    """What one SSH login to the device read (`ssh_read`)."""

    #: frida-server's own `--version`, or None.
    server_version: str | None = None
    #: rootless or rootful, from whether /var/jb is there: None unless that
    #: command ran and said one of the two.
    jailbreak_type: str | None = None


def ssh_read(udid: str | None) -> SSHRead:
    """The device's frida-server version and its jailbreak type, both read in
    one SSH login; each None when it couldn't be read.

    `frida-server --version` on the phone: the one place the exact version is
    written down. The type is for when frida can't name frida-server's path
    (frida-server 17, or none: the owner's decision, 2026-11-28). With no key
    and no password entered, nothing is tried (`tunnel.over_ssh`). A failure
    here costs a sentence, never a check.
    """
    def run(client, command: str) -> str | None:
        try:
            _in, out, _err = client.exec_command(command, timeout=tunnel.PROBE_TIMEOUT)
            return out.read().decode(errors="replace")
        except Exception:
            return None

    def read(client) -> SSHRead:
        version = re.search(r"(\d+\.\d+\.\d+)", run(client, "frida-server --version 2>/dev/null") or "")
        # "rootful" only from the command itself: no answer is no answer.
        layout = (run(client, JAILBREAK_TYPE_COMMAND) or "").strip()
        return SSHRead(version.group(1) if version else None,
                       layout if layout in ("rootless", "rootful") else None)

    # With the key when one is set, as the device's own launcher does: a
    # device set up for a key has no password Graft should try, and without
    # one stored that meant root and the stock default.
    return tunnel.over_ssh(udid, read, key=tunnel.ssh_key()) or SSHRead()


def server_major(udid: str | None, version: str | None, *, reached: bool) -> int | None:
    """The phone's frida-server major, or None if it can't be told.

    From `version`, frida-server's own `--version` read over SSH
    (`ssh_read`), when there is one. Otherwise, when Graft's frida has
    just `reached` the phone, from the handshake: frida refuses a session
    between different majors ("please ensure that major versions match"), so
    that frida-server runs Graft's frida's major (frida-ios-dump's Python's,
    `frida_probe.py`).
    """
    if version:
        return compat.major_of(version)
    if not reached:
        return None
    try:
        return compat.major_of(import_frida("read frida's version").__version__)
    except DecryptError:
        return None
