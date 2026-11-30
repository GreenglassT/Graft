"""The frida-ios-dump backend: puts the app on screen (`launch`), attaches
to it, and pulls the bundle over SSH, through a local port that carries one
connection to the device for the length of the dump (`tunnel.forward_once`).
How it differs from bagbak is said once, in `base`."""

from __future__ import annotations

import contextlib
import shutil
import tempfile
from collections.abc import Callable, Iterator
from pathlib import Path

from ... import data_dirs, devices_seen, stop_deferral
from ...child_env import child_env
from .. import compat, diagnose, frida_client, frida_venv, launch, tunnel
from ..base import (
    FRIDA,
    BackendStatus,
    DecryptError,
    DecryptResult,
    DeviceFacts,
    Stalled,
    run_streaming,
)

NAME = FRIDA

#: Where frida-ios-dump's launcher reads the device's root password from.
PASSWORD_ENV = "GRAFT_FRIDA_DUMP_SSH_PASSWORD"

#: Where it reads the UDID of the device to dump from: dump.py has no option
#: for one (`LAUNCHER`).
UDID_ENV = "GRAFT_DUMP_UDID"

#: dump.py takes its SSH password as an option, and a command line is
#: readable by every user on the Mac (`ps -axww`) for the whole dump. So it is
#: never started that way: this runs as `python -c`, takes the password out of
#: the environment (so nothing dump.py starts inherits it either), puts it into
#: `sys.argv` in-process, and runs dump.py as the script it expects to be. `ps`
#: shows the exec argv, `python -c <this> dump.py -o … <bundle>`, only.
#: `--password=<it>`, one argument, because argparse reads `-P -x…` as a
#: missing value and another option.
#: dump.py, from 2021, has string escapes Python 3.12 warns about as it compiles
#: it ("SyntaxWarning: invalid escape sequence"), on stderr, so the warning and
#: the line it quotes became the tail of every unrecognized failure's hint.
#: With neither a password nor `-K`, dump.py would log in with its own default,
#: the stock password: the launcher refuses instead, whatever its caller did.
#:
#: That default is also a module global (`Password = 'alpine'`), replaced only
#: by `-P`, and dump.py hands it to `paramiko.SSHClient.connect` beside the
#: key: so a key-only dump tried the key, then the stock password. And
#: paramiko's own defaults (`allow_agent`, `look_for_keys`) offered the agent's
#: keys and every `~/.ssh/id_*` before the password entered, which can use up
#: the device's MaxAuthTries or ask 1Password or Secretive mid-dump. dump.py's
#: globals are set as `runpy` runs it, so they can't be changed beforehand;
#: the launcher wraps `connect` instead, before dump.py runs. Every call gets
#: the password entered, or None (never dump.py's default), and the key named
#: alone, as `tunnel.over_ssh` connects: `allow_agent=False`,
#: `look_for_keys=False`.
#:
#: dump.py has no device option either. Its `get_usb_iphone()` takes the first
#: of frida's USB devices (`frida.get_device_manager().enumerate_devices()`,
#: then `devices[0]`), so with two plugged in it dumped whichever frida listed
#: first. With a UDID in `UDID_ENV` (taken out of the environment like the
#: password), the launcher wraps `frida.get_device_manager` before dump.py
#: runs: the manager's `enumerate_devices()` lists only the device whose id is
#: that UDID, in any case, and everything else (`on`, `off`) is frida's own.
#: dump.py imports the same frida module, so it picks that device, with its
#: file unchanged. No UDID: frida untouched, as before.
LAUNCHER = (
    "import os, runpy, sys, warnings\n"
    "warnings.filterwarnings('ignore', category=SyntaxWarning)\n"
    "script = sys.argv[1]\n"
    f"password = os.environ.pop({PASSWORD_ENV!r}, None)\n"
    f"udid = os.environ.pop({UDID_ENV!r}, None)\n"
    "if password is None and '-K' not in sys.argv:\n"
    "    sys.exit('graft: no SSH key or password was given, and dump.py would try its default')\n"
    "import inspect, paramiko\n"
    "connect = paramiko.SSHClient.connect\n"
    "def connect_with_what_was_entered(*args, **kwargs):\n"
    "    call = inspect.signature(connect).bind(*args, **kwargs)\n"
    "    call.arguments.update(password=password, allow_agent=False, look_for_keys=False)\n"
    "    return connect(*call.args, **call.kwargs)\n"
    "paramiko.SSHClient.connect = connect_with_what_was_entered\n"
    "if udid:\n"
    "    import frida\n"
    "    class OneDevice:\n"
    "        def __init__(self, manager):\n"
    "            self.manager = manager\n"
    "        def enumerate_devices(self):\n"
    "            return [d for d in self.manager.enumerate_devices() if d.id.lower() == udid.lower()]\n"
    "        def __getattr__(self, name):\n"
    "            return getattr(self.manager, name)\n"
    "    every_device = frida.get_device_manager\n"
    "    frida.get_device_manager = lambda: OneDevice(every_device())\n"
    "sys.argv = [script, *([f'--password={password}'] if password is not None else []), *sys.argv[2:]]\n"
    "sys.path.insert(0, os.path.dirname(os.path.abspath(script)))\n"
    "runpy.run_path(script, run_name='__main__')\n"
)

#: dump.py unpacks the app it pulls into `Payload` in `tempfile.gettempdir()`,
#: one folder every run shares, and removes it only as a run starts or once
#: it succeeds. A stopped or crashed dump left the app there, decrypted, until
#: the next one (129 MB after a Stop, 2026-11-29), and two at once would have
#: shared it. So each run hands dump.py a folder of its own (`private_tmp`)
#: as its temp folder, under every name `tempfile` reads, and dump.py's
#: file stays as it is.
TEMP_PREFIX = "graft-fid-"
TEMP_ENV = ("TMPDIR", "TEMP", "TMP")


@contextlib.contextmanager
def private_tmp() -> Iterator[Path]:
    """A new 0700 folder in the user's temp folder (`mkdtemp`), gone when the
    block exits however it exits: success, a failure, an exception, or a Stop,
    which a dump takes as `Stopped` (`cli._dispatch_decrypt`). Entered outside
    `run_streaming`, whose own `finally` ends dump.py first, so the folder is
    removed once dump.py has gone, never while it writes."""
    path = Path(tempfile.mkdtemp(prefix=TEMP_PREFIX))
    try:
        yield path
    finally:
        remove_private_tmp(path)


def remove_private_tmp(path: Path) -> None:
    """`path` and everything in it, and nothing outside it: a link in it is
    removed, never followed (`shutil.rmtree`), and so is a link that has taken
    the folder's own place. Stops are held for the removal itself
    (`stop_deferral.held`): a second Stop mid-way would leave part of the app
    behind; held, it takes effect once the folder is gone."""
    with stop_deferral.held():
        if path.is_symlink():
            path.unlink()
        else:
            shutil.rmtree(path, ignore_errors=True)


def installed() -> Path | None:
    """The Python that runs frida-ios-dump (Graft.app's own, or a clone's
    virtualenv's), or None: whether it is set up here."""
    return frida_venv.python()


def pulls_over_ssh() -> bool:
    """Always: it pulls the app bundle over SSH (`run`)."""
    return True


def status(facts: DeviceFacts) -> BackendStatus:
    """Whether frida-ios-dump can dump from this phone, from the readiness
    check's facts: set up here, a frida-server major the table gives it
    (`compat`), frida-server reachable, and SSH."""
    if installed() is None:
        # The command alone in `note`, which the app offers to copy; the
        # alternative is prose, so it goes in `reason`.
        return BackendStatus(
            NAME, False,
            f"frida-ios-dump is not set up: run the setup command, {frida_venv.ELSEWHERE}",
            note=frida_venv.setup_command(),
        )
    if not compat.supports(facts.frida_major, NAME):
        return BackendStatus(
            NAME, False,
            f"the device runs frida-server {facts.frida_major}, and the frida-ios-dump "
            "Graft sets up speaks only frida 16",
        )
    if facts.frida_major_not is not None:
        return BackendStatus(
            NAME, False,
            f"its frida ({facts.frida_major_not}.x) and the device's frida-server are "
            "another major apart (the frida check says what to install)",
        )
    if facts.frida_unchecked:
        # Graft's frida *is* frida-ios-dump's Python's: the dump would
        # meet the same failure.
        return BackendStatus(NAME, False, "Graft couldn't ask frida from this Mac (the frida check says why)")
    if not facts.frida_ok:
        return BackendStatus(NAME, False, "frida-server is not reachable")
    if not facts.ssh_ok:
        return BackendStatus(NAME, False, "it pulls the app over SSH, and no root password is "
                             "stored for the device" if facts.ssh_no_password else
                             "it pulls the app over SSH")
    return BackendStatus(NAME, True)


def refuse_unless_frida_sees(udid: str | None) -> None:
    """Fail when frida doesn't list the device asked for among its USB devices.

    dump.py is handed only that device (`LAUNCHER`), so another one listed
    first no longer matters: two iPhones on USB, a jailbroken one to dump and
    the owner's everyday one, used to stop every dump here with "frida-ios-dump
    would dump iPhone, not the device you asked for". But dump.py takes USB
    devices only, and handed none it waits for one forever ("Waiting for USB
    device..."): a device frida doesn't list there is said here instead,
    before the app is launched. Compared in any case, as the launcher does.

    Silent with no udid, and when frida can't be asked at all: reaching frida
    is the dump's problem, and it says so in its own words.
    """
    if not udid:
        return
    try:
        frida = frida_client.import_frida("find the device to dump")
        usb = [d.id.lower() for d in frida.enumerate_devices() if d.type == "usb"]
    except Exception:
        return
    if udid.lower() in usb:
        return
    # frida can't name a device it doesn't see: the name Graft last saw it by
    # (`devices_seen`, in the default state folder; a dump never sees the
    # config), else its UDID.
    raise diagnose.error(
        "frida-device-unseen", device=devices_seen.label(data_dirs.state_dir(), udid), udid=udid,
    )


def zipping(out_ipa: Path) -> Callable[[str], bool]:
    """Whether a line of dump.py's is the one it prints before zipping the
    app into `out_ipa`: `Generating "<-o less .ipa>.ipa"` (its
    `generate_ipa`), which names `out_ipa` itself. After it, dump.py runs
    `zip -qr` on this Mac and says nothing until it ends: minutes for a large
    app, and nothing there waits on the device, so `run_streaming`'s watch
    is off for it (`quiet_after`). The end of the line, since stderr glues
    tqdm's bar, left with no newline, in front of it."""
    said = f'Generating "{out_ipa}"'
    return lambda line: line.rstrip().endswith(said)


def name_failure(
    bundle_id: str, returncode: int, output: str, *, stalled_after: float | None = None,
) -> DecryptError:
    """What a failed dump.py run means, from the table of known failures;
    `stalled_after` for one that went quiet and was ended (`base.Stalled`)."""
    return diagnose.explain(NAME, bundle_id, returncode, output, stalled_after=stalled_after)


def run(
    bundle_id: str, output_dir: Path, *, udid: str | None, dry_run: bool = False,
    on_line=None,
) -> DecryptResult:
    """Dump `bundle_id` into `output_dir` with frida-ios-dump. The caller checks
    the result is decrypted (`result`); a backend's job is to produce a file."""
    python = installed()
    if python is None:
        raise DecryptError("frida-ios-dump is not set up", hint=frida_venv.setup_hint())
    output_dir.mkdir(parents=True, exist_ok=True)
    out_ipa = output_dir / f"{bundle_id}.ipa"
    script = frida_venv.home() / "dump.py"
    # A key (GRAFT_SSH_KEY) takes precedence over a password, since a device
    # whose root password was changed is otherwise unreachable. A key is a path
    # and goes on argv; a password never does (`LAUNCHER`), so it is handed
    # over in the child's environment, beside the device to dump.
    ssh_key = tunnel.ssh_key()
    password = None if ssh_key else tunnel.resolve_ssh_password(udid)
    launcher_env = {
        **({PASSWORD_ENV: password} if password is not None else {}),
        **({UDID_ENV: udid} if udid else {}),
    }

    def build_cmd(port: int | str) -> list[str]:
        # Graft.app's own Python runs isolated and writes nothing into the
        # app (frida_venv.command); a clone's virtualenv's runs as it always has.
        # `-u`, for either: dump.py narrates with print(), which Python holds
        # in a block buffer when stdout is a pipe (and `-I` ignores
        # PYTHONUNBUFFERED), so its lines reached `run_streaming` in chunks,
        # late, and the stall watch (`base.STALL_SECONDS`) timed a silence
        # that wasn't there. dump.py's alone: frida's questions answer once.
        argv = [
            *frida_venv.command(python), "-u", "-c", LAUNCHER, str(script),
            "-o", str(out_ipa),
            # The forwarder's own address, not `localhost`, which may be ::1,
            # where nothing listens.
            "-H", tunnel.FORWARD_HOST, "-p", str(port),
            "-u", tunnel.ssh_user(),
        ]
        if ssh_key:
            argv += ["-K", ssh_key]
        # dump.py's argparse reads everything after `--` as the target, so the
        # bundle id can never pass for an option.
        return [*argv, "--", bundle_id]

    if dry_run:
        # The launcher's source is noise in a rendered command; what it does
        # with the password is the part worth showing. No port: the dump's
        # own is opened only for the dump, and a dry run reaches no device.
        shown = [a for a in build_cmd("<port>") if a not in ("-c", LAUNCHER)]
        if not ssh_key:
            shown.insert(-2, f"--password=<from ${PASSWORD_ENV}, set in-process>")
        return DecryptResult(ipa_path=out_ipa, bundle_id=bundle_id, stdout=" ".join(shown))

    # After the dry run, which reaches no device, and before the app is launched.
    refuse_unless_frida_sees(udid)
    if not ssh_key and password is None:
        # Before the app is launched: there is nothing to pull it with.
        raise diagnose.error("ssh-no-credential", bundle_id=bundle_id)
    outcome = launch.ensure_frontmost(bundle_id, udid, on_line=on_line)
    if outcome != launch.LAUNCH_OK:
        raise launch.launch_error(bundle_id, outcome)

    # Opened after the launch, which can take eighteen seconds, and closed
    # with the dump. A device refusing port 22 fails as dump.py would have
    # said it, from the table; no connection at all is the tunnel's own error.
    # dump.py's temp folder is the run's own (`TEMP_ENV`), removed after
    # `run_streaming` has ended dump.py, on every way out.
    try:
        with private_tmp() as tmp, tunnel.forward_once(udid) as port:
            returncode, combined = run_streaming(
                build_cmd(port), cwd=str(frida_venv.home()),
                env=child_env({**launcher_env, **{name: str(tmp) for name in TEMP_ENV}}),
                on_line=on_line, quiet_after=zipping(out_ipa),
            )
    except tunnel.PortRefused:
        raise diagnose.error("ssh-unreachable", bundle_id=bundle_id) from None
    except Stalled as stalled:
        # dump.py is gone by now, and so is its temp folder (above).
        raise name_failure(bundle_id, 0, stalled.output, stalled_after=stalled.seconds) from None

    produced = sorted(output_dir.glob("*.ipa"))
    if returncode != 0 or not produced:
        raise name_failure(bundle_id, returncode, combined)
    return DecryptResult(ipa_path=produced[0], bundle_id=bundle_id, stdout=combined)
