"""The frida-ios-dump backend: attach to the running app, pull over SSH.

What a test can pin without a phone: that it is set up only with both its
script and its virtualenv, the argv dump.py gets, that the app is put on
screen first and its port opened after, that each way the launch fails
gets its own error, that dump.py is told which phone to dump and a phone
frida can't see stops it first, and that a failed run is named from the
table (`diagnose`).
"""

from __future__ import annotations

import contextlib
import types
from pathlib import Path

import pytest

from graft_ipa.dump import frida_client, frida_venv, launch, tunnel
from graft_ipa.dump.backends import frida_ios_dump
from graft_ipa.dump.base import AppWillNotRunError, DecryptError
from tests.conftest import assert_temp_folder_is_the_test_s_own
from tests.dump_standins import launcher_python
from tests.usbmux_standins import usbmux_fixture  # noqa: F401  (the `usbmux` fixture)

#: Every test here may run frida-ios-dump's backend, whose `graft-fid-*`
#: folder goes in `tempfile.gettempdir()`: this test's own, never the real
#: $TMPDIR (`private_tempdir`).
pytestmark = pytest.mark.usefixtures("private_tempdir")


@pytest.fixture
def clone(tmp_path: Path, monkeypatch) -> Path:
    """A frida-ios-dump clone with its virtualenv's python, neither of them
    runnable: enough for `installed()`, never executed."""
    py = tmp_path / ".venv" / "bin" / "python"
    py.parent.mkdir(parents=True)
    py.write_text("x")
    (tmp_path / "dump.py").write_text("x")
    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path)
    return tmp_path


@pytest.fixture
def forwarded(monkeypatch):
    """`forward_once` standing in, recording when it opened and closed and
    for which device; it yields a port that nothing listens on."""
    seen: list[str] = []

    @contextlib.contextmanager
    def forward_once(udid):
        seen.append(f"open {udid}")
        try:
            yield 40000
        finally:
            seen.append("closed")

    monkeypatch.setattr(tunnel, "forward_once", forward_once)
    return seen


def test_it_is_set_up_only_with_both_script_and_venv(monkeypatch, tmp_path: Path):
    """A clone without its venv would fail deep in paramiko; the preflight
    requires both the script and the interpreter."""
    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path)
    assert frida_ios_dump.installed() is None
    (tmp_path / "dump.py").write_text("x")
    assert frida_ios_dump.installed() is None
    (tmp_path / ".venv" / "bin").mkdir(parents=True)
    (tmp_path / ".venv" / "bin" / "python").write_text("x")
    assert frida_ios_dump.installed() is not None


def test_the_dry_run_argv_uses_ssh_over_its_own_port(clone, no_tunnel_opened):
    """`dump.py -o <ipa> -H 127.0.0.1 -p <port> -u root -P … <bundle>`, the SSH
    form frida-ios-dump documents, over the port the dump's own forwarder
    opens. The password is set in-process by its launcher, never shown
    (`test_frida_dump_password`).

    The port is the dump's own, opened for it alone, so a dry run, which
    reaches no device, shows none: two dumps at once used to fight over 2222,
    and the loser's iproxy exited silently while its dump read from the
    winner's tunnel."""
    argv = frida_ios_dump.run("com.x", clone / "out", udid="U", dry_run=True).stdout
    assert "dump.py" in argv and "-H 127.0.0.1 -p <port>" in argv and "2222" not in argv
    assert "-u root" in argv and "--password=<from $" in argv and "com.x" in argv
    assert "entered-by-the-owner" not in argv
    # dump.py's argparse takes everything after `--` as the target, so the
    # bundle id can never be read as an option; the password goes before it.
    assert argv.endswith("--password=<from $GRAFT_FRIDA_DUMP_SSH_PASSWORD, set in-process> -- com.x")


def test_ssh_creds_come_from_the_environment(clone, monkeypatch, no_tunnel_opened):
    """A device whose root password was changed (common, good practice) is
    otherwise unreachable; a key takes precedence over a password."""
    monkeypatch.setenv("GRAFT_SSH_USER", "mobile")
    monkeypatch.setenv("GRAFT_SSH_PASS", "hunter2")
    argv = frida_ios_dump.run("com.x", clone / "o", udid="U", dry_run=True).stdout
    # The user from the environment; the password reaches dump.py through its
    # launcher, never on argv or in this rendering.
    assert "-u mobile" in argv and "hunter2" not in argv

    monkeypatch.setenv("GRAFT_SSH_KEY", "/home/me/.ssh/id_ed25519")
    argv = frida_ios_dump.run("com.x", clone / "o", udid="U", dry_run=True).stdout
    assert "-K /home/me/.ssh/id_ed25519" in argv and "--password" not in argv


@pytest.mark.parametrize("outcome, must_say, must_not_say", [
    # An app that kills itself on a jailbroken device was being described as
    # a locked phone, sending the user to hunt for a lock that is not there.
    (launch.LAUNCH_DIED, "exited on its own", "unlock"),
    (launch.LAUNCH_SLOW, "never reached the foreground", "unlock"),
    (launch.LAUNCH_REFUSED, "unlock the device", "exited"),
])
def test_each_way_a_launch_can_fail_gets_its_own_advice(
    clone, monkeypatch, outcome, must_say, must_not_say
):
    """Three failures that look identical from a timeout and want opposite
    advice: the reason `ensure_frontmost` answers with an outcome rather than
    a boolean."""
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: outcome)
    with pytest.raises(DecryptError) as e:
        frida_ios_dump.run("com.x", clone / "out", udid="U")
    said = str(e.value).lower()
    assert must_say in said
    assert must_not_say not in said


@pytest.mark.parametrize("outcome, expected", [
    # Seen dead through *both* launchers: nothing else can help.
    (launch.LAUNCH_DIED, AppWillNotRunError),
    # Dead under frida with the second launcher unreachable: not proof the app
    # refuses to run, and bagbak launches over frida's transport.
    (launch.LAUNCH_DIED_ONCE, DecryptError),
    # Running, just not on screen: the other backend may yet get it up.
    (launch.LAUNCH_SLOW, DecryptError),
    # A locked phone stops every backend equally.
    (launch.LAUNCH_REFUSED, AppWillNotRunError),
])
def test_only_a_proven_refusal_to_run_ends_the_fallback(clone, monkeypatch, outcome, expected):
    """The exception *class* is what the fallback reads (`flow.next_backend`),
    so it decides whether another minute is spent on the other backend. Getting
    it wrong is invisible in the message and expensive in the run."""
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: outcome)
    with pytest.raises(DecryptError) as e:
        frida_ios_dump.run("com.x", clone / "out", udid="U")
    assert type(e.value) is expected


def test_it_launches_the_app_it_is_asked_to_dump(clone, monkeypatch):
    """The change that makes a dump one action instead of two."""
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    asked: list[str] = []

    def fake_ensure(bundle_id, _udid, **_kw):
        asked.append(bundle_id)
        # Stop before the tunnel; the launch is what is under test.
        return launch.LAUNCH_REFUSED

    monkeypatch.setattr(launch, "ensure_frontmost", fake_ensure)
    with pytest.raises(DecryptError):
        frida_ios_dump.run("com.x", clone / "out", udid="U")
    assert asked == ["com.x"]


def test_it_needs_nothing_on_path(clone, monkeypatch, usbmux):
    """No iproxy, nor anything else: an empty PATH dumps as well as any."""
    monkeypatch.setenv("PATH", "")
    usbmux.plug("U")
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: launch.LAUNCH_OK)
    ran = []

    def streaming(cmd, **_k):
        ran.append(cmd)
        return 1, "boom"

    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)
    with pytest.raises(DecryptError):
        frida_ios_dump.run("com.x", clone / "out", udid="U")
    assert ran, "dump.py never ran"


def test_one_that_is_not_set_up_says_so(monkeypatch, tmp_path: Path):
    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "nope")
    with pytest.raises(DecryptError) as e:
        frida_ios_dump.run("com.x", tmp_path / "out", udid="U")
    assert "not set up" in str(e.value)


@pytest.mark.parametrize("plugged, failure", [
    ("nothing", None),
    ("refusing port 22", "ssh-unreachable"),
])
def test_a_device_it_can_t_reach_stops_it_before_dump_py_runs(clone, monkeypatch, usbmux,
                                                              plugged, failure):
    """Through the real forwarder: no device is the tunnel's own error, and a
    refused port 22 is the one dump.py's "Connection refused" was named as."""
    if plugged != "nothing":
        usbmux.plug("U", listening=False)
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: launch.LAUNCH_OK)
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")

    def must_not_run(*_a, **_k):
        raise AssertionError("dump.py must not run with no way to the device")

    monkeypatch.setattr(frida_ios_dump, "run_streaming", must_not_run)
    with pytest.raises(DecryptError) as e:
        frida_ios_dump.run("com.x", clone / "out", udid="U")
    assert e.value.failure == failure


def test_dump_py_gets_the_forwarder_s_port_for_the_device_asked(clone, monkeypatch, forwarded):
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: launch.LAUNCH_OK)
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    seen = []

    def streaming(cmd, **_k):
        seen.append((list(cmd), list(forwarded)))
        return 1, "boom"

    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)
    with pytest.raises(DecryptError):
        frida_ios_dump.run("com.x", clone / "out", udid="00008110-0000000000PHONE1")
    (cmd, while_running), = seen
    assert cmd[cmd.index("-H") + 1:cmd.index("-p") + 2] == ["127.0.0.1", "-p", "40000"]
    assert while_running == ["open 00008110-0000000000PHONE1"], "dump.py ran outside the forwarder"
    assert forwarded[-1] == "closed"


@pytest.mark.parametrize("python", ["the clone's", "Graft.app's own"])
def test_dump_py_s_output_is_not_held_back_in_a_buffer(clone, monkeypatch, forwarded, python):
    """dump.py narrates with print(), on stdout, which Python buffers in
    blocks into a pipe (and `-I` ignores PYTHONUNBUFFERED): its lines
    reached the dump in chunks, long after they were printed, and the stall
    watch (`base.STALL_SECONDS`) measured a silence that wasn't there. So
    `-u`, among the interpreter's own options, before the launcher. Only for
    dump.py: Graft's frida questions read one answer at the end."""
    import sys

    if python == "Graft.app's own":
        monkeypatch.setattr(frida_venv, "python", lambda: Path(sys.executable))
        monkeypatch.setattr(frida_venv, "uses_bundled", lambda: True)
    # That Python has frida: nothing here may ask it for devices.
    monkeypatch.setattr(frida_ios_dump, "refuse_unless_frida_sees", lambda _udid: None)
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: launch.LAUNCH_OK)
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    seen = []

    def streaming(cmd, **_k):
        seen.append(list(cmd))
        return 1, "boom"

    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)
    with pytest.raises(DecryptError):
        frida_ios_dump.run("com.x", clone / "out", udid="U")

    (cmd,) = seen
    assert "-u" in cmd[1:cmd.index("-c")], cmd
    assert "-u" not in frida_venv.GRAFT_PYTHON_FLAGS, "dump.py's alone, not every Python Graft starts"


def test_the_dump_port_is_opened_after_the_app_is_on_screen(clone, monkeypatch, forwarded):
    """Getting the app on screen can spend eighteen seconds, and a connection
    held open meanwhile sits in the device's sshd's login grace time."""
    def fake_ensure(*_a, **_k):
        forwarded.append("launch")
        return launch.LAUNCH_OK

    monkeypatch.setattr(launch, "ensure_frontmost", fake_ensure)
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    monkeypatch.setattr(frida_ios_dump, "run_streaming", lambda *_a, **_k: (1, "boom"))
    with pytest.raises(DecryptError):
        frida_ios_dump.run("com.x", clone / "out", udid="U")
    assert forwarded == ["launch", "open U", "closed"], forwarded


@pytest.mark.parametrize("output, failure", [
    ("paramiko.ssh_exception.AuthenticationException: Authentication failed.",
     "ssh-login-rejected"),
    ("Connection refused", "ssh-unreachable"),
    ("something nobody has seen before", None),
])
def test_it_names_its_own_failure(clone, monkeypatch, forwarded, output, failure):
    """From the table, carrying the rule's key for the fallback to read."""
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: launch.LAUNCH_OK)
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    monkeypatch.setattr(frida_ios_dump, "run_streaming", lambda *_a, **_k: (1, output))
    with pytest.raises(DecryptError) as e:
        frida_ios_dump.run("com.x", clone / "out", udid="U")
    assert e.value.failure == failure


class TestTheDeviceFridaMustSee:
    """dump.py is handed only the device asked for (`LAUNCHER`), so another
    one listed first is no reason to refuse any more: two iPhones on USB, one
    jailbroken to dump and the owner's everyday one, used to stop every dump
    with "frida-ios-dump would dump iPhone, not the device you asked for".

    What's left to check is the device frida doesn't list among its USB
    devices at all: handed nothing, dump.py would wait for it forever.
    """

    class _Dev:
        def __init__(self, id, name, type="usb"):
            self.id, self.name, self.type = id, name, type

    def _with_devices(self, monkeypatch, devices):
        fake = types.SimpleNamespace(enumerate_devices=lambda: devices)
        monkeypatch.setattr(frida_client, "import_frida", lambda _reason: fake)

    def test_another_device_listed_first_is_no_reason_to_refuse(self, monkeypatch):
        self._with_devices(monkeypatch, [
            self._Dev("PLACEHOLDER-UDID-1", "Example iPhone"), self._Dev("PLACEHOLDER-UDID-2", "Example iPad"),
        ])
        frida_ios_dump.refuse_unless_frida_sees("PLACEHOLDER-UDID-2")

    @pytest.mark.parametrize("asked", ["placeholder-udid-2", "PLACEHOLDER-UDID-2"])
    def test_the_device_is_found_whatever_the_case_of_its_udid(self, monkeypatch, asked):
        self._with_devices(monkeypatch, [
            self._Dev("PLACEHOLDER-UDID-1", "Example iPhone"), self._Dev("Placeholder-Udid-2", "Example iPad"),
        ])
        frida_ios_dump.refuse_unless_frida_sees(asked)

    def test_a_lone_device_passes(self, monkeypatch):
        self._with_devices(monkeypatch, [self._Dev("PLACEHOLDER-UDID-1", "Example iPhone")])
        frida_ios_dump.refuse_unless_frida_sees("PLACEHOLDER-UDID-1")

    def test_a_device_frida_doesn_t_see_fails_naming_it(self, monkeypatch):
        """By the name Graft last saw it by: frida, which can't see it, can't
        name it."""
        from graft_ipa import data_dirs, devices_seen

        devices_seen.remember(data_dirs.state_dir(), "PLACEHOLDER-UDID-2", name="Example iPad")
        self._with_devices(monkeypatch, [self._Dev("PLACEHOLDER-UDID-1", "Example iPhone")])
        with pytest.raises(DecryptError) as e:
            frida_ios_dump.refuse_unless_frida_sees("PLACEHOLDER-UDID-2")
        assert e.value.message == "frida doesn't see Example iPad"
        assert e.value.hint.startswith("check the cable and that frida-server is running")
        assert e.value.failure == "frida-device-unseen"
        # The app's words name no flag; Terminal's name the command.
        assert "--" not in e.value.hint and "graft" not in e.value.hint
        assert "graft --decrypt-check --device PLACEHOLDER-UDID-2" in e.value.cli_hint
        # Not the old refusal's advice.
        assert "unplug" not in f"{e.value.message} {e.value.hint} {e.value.cli_hint}"

    def test_one_never_seen_is_named_by_its_udid(self, monkeypatch):
        self._with_devices(monkeypatch, [])
        with pytest.raises(DecryptError) as e:
            frida_ios_dump.refuse_unless_frida_sees("PLACEHOLDER-UDID-2")
        assert e.value.message == "frida doesn't see PLACEHOLDER-UDID-2"

    def test_a_device_frida_lists_off_usb_is_not_seen(self, monkeypatch):
        """dump.py takes USB devices only, so one frida lists another way
        (on the network) would leave it waiting too."""
        self._with_devices(monkeypatch, [self._Dev("PLACEHOLDER-UDID-2", "Example iPad", type="remote")])
        with pytest.raises(DecryptError, match="frida doesn't see"):
            frida_ios_dump.refuse_unless_frida_sees("PLACEHOLDER-UDID-2")

    def test_frida_that_can_t_be_asked_is_the_dump_s_to_report(self, monkeypatch):
        def broken(_reason):
            raise DecryptError("the frida module is needed to find the device to dump")

        monkeypatch.setattr(frida_client, "import_frida", broken)
        frida_ios_dump.refuse_unless_frida_sees("PLACEHOLDER-UDID-2")

    def test_no_udid_asks_nothing(self, monkeypatch):
        def must_not_ask(_reason):
            raise AssertionError("frida was asked with no device named")

        monkeypatch.setattr(frida_client, "import_frida", must_not_ask)
        frida_ios_dump.refuse_unless_frida_sees(None)


def test_it_checks_frida_sees_the_device_before_launching_the_app(clone, monkeypatch):
    """A device frida can't see stops the dump before the app is launched."""
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    monkeypatch.setattr(frida_client, "import_frida",
                        lambda _reason: types.SimpleNamespace(enumerate_devices=lambda: []))

    def no_launch(*_a, **_k):
        raise AssertionError("the app was launched on a device frida can't see")

    monkeypatch.setattr(launch, "ensure_frontmost", no_launch)
    with pytest.raises(DecryptError) as e:
        frida_ios_dump.run("com.example.app", clone / "out", udid="PLACEHOLDER-UDID-2")
    assert e.value.failure == "frida-device-unseen"


def test_dump_py_is_told_the_device_in_its_environment(clone, monkeypatch, forwarded):
    """The launcher hands dump.py only this device (`UDID_ENV`); the UDID
    goes in the child's environment, beside the password, not on argv."""
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: launch.LAUNCH_OK)
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    seen = []

    def streaming(cmd, *, env=None, **_k):
        seen.append((list(cmd), dict(env)))
        return 1, "boom"

    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)
    with pytest.raises(DecryptError):
        frida_ios_dump.run("com.example.app", clone / "out", udid="PLACEHOLDER-UDID-2")
    (cmd, env), = seen
    assert env[frida_ios_dump.UDID_ENV] == "PLACEHOLDER-UDID-2"
    assert env[frida_ios_dump.PASSWORD_ENV] == "entered-by-the-owner"
    assert not [a for a in cmd if "PLACEHOLDER-UDID-2" in a], cmd
    assert frida_ios_dump.LAUNCHER in cmd, "dump.py runs through the launcher that reads it"


def test_with_a_key_the_device_is_still_named(clone, monkeypatch, forwarded):
    monkeypatch.setenv("GRAFT_SSH_KEY", "/home/someone/.ssh/id_ed25519")
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: launch.LAUNCH_OK)
    seen = []

    def streaming(cmd, *, env=None, **_k):
        seen.append(dict(env))
        return 1, "boom"

    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)
    with pytest.raises(DecryptError):
        frida_ios_dump.run("com.example.app", clone / "out", udid="PLACEHOLDER-UDID-2")
    (env,) = seen
    assert env[frida_ios_dump.UDID_ENV] == "PLACEHOLDER-UDID-2"
    assert frida_ios_dump.PASSWORD_ENV not in env


def test_the_launcher_keeps_dump_py_s_compile_warnings_out_of_the_output(tmp_path):
    """dump.py at the pinned commit has `re.sub('\\.ipa$', …)`, which Python
    3.12+ warns about as it compiles it, on stderr: the warning and the line it
    quotes became the hint of a real failure on 2026-11-28."""
    import subprocess

    from graft_ipa.dump.backends import frida_ios_dump

    script = tmp_path / "dump.py"
    script.write_text("import re\nprint(re.sub('\\.ipa$', '', 'x.ipa'))\n")
    import os

    env = {**os.environ, frida_ios_dump.PASSWORD_ENV: "entered-by-the-owner"}
    proc = subprocess.run([str(launcher_python(tmp_path)), "-c", frida_ios_dump.LAUNCHER, str(script)],
                          capture_output=True, text=True, timeout=30, env=env)
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.strip() == "x"
    assert "SyntaxWarning" not in proc.stderr


def test_with_nothing_entered_it_refuses_before_launching_anything(clone, monkeypatch):
    """dump.py's `-P` defaults to the stock password, so frida-ios-dump isn't
    started without a key or an entered password (the owner's decision, 2026-11-28)."""
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: None)

    def no_launch(*_a, **_k):
        raise AssertionError("the app was launched with nothing to pull it with")

    monkeypatch.setattr(launch, "ensure_frontmost", no_launch)
    monkeypatch.setattr(frida_ios_dump, "run_streaming", no_launch, raising=False)
    with pytest.raises(DecryptError) as e:
        frida_ios_dump.run("com.example.app", clone / "out", udid="U")
    assert e.value.failure == "ssh-no-credential"


def test_the_launcher_itself_refuses_with_no_key_and_no_password(tmp_path):
    """Whatever its caller did: without `--password=` or `-K`, dump.py would log
    in with its own default."""
    import os
    import subprocess

    script = tmp_path / "dump.py"
    script.write_text("print('dump.py ran')\n")
    env = {k: v for k, v in os.environ.items() if k != frida_ios_dump.PASSWORD_ENV}
    python = str(launcher_python(tmp_path))
    proc = subprocess.run([python, "-c", frida_ios_dump.LAUNCHER, str(script), "-o", "x"],
                          capture_output=True, text=True, timeout=30, env=env)
    assert proc.returncode != 0 and "dump.py ran" not in proc.stdout
    keyed = subprocess.run([python, "-c", frida_ios_dump.LAUNCHER, str(script), "-K", "/k"],
                           capture_output=True, text=True, timeout=30, env=env)
    assert keyed.returncode == 0 and "dump.py ran" in keyed.stdout


# --- its own temp folder -------------------------------------------------------------

#: dump.py's own temp handling, as the pinned file has it: `Payload` in
#: `tempfile.gettempdir()`, cleared as a run starts and the app unpacked into
#: it. Then, by GRAFT_TEST_DUMP_THEN: `crash` exits 1 with the app still
#: there, as a failed or crashed run leaves it; `succeed` writes the IPA and
#: clears `Payload`, as dump.py does; `sleep` waits to be stopped. Where it
#: unpacked, and its pid, go to GRAFT_TEST_DUMP_READY when that is set.
FAKE_DUMP_PY = r'''
import json, os, shutil, sys, tempfile, time, zipfile
TEMP_DIR = tempfile.gettempdir()
PAYLOAD_PATH = os.path.join(TEMP_DIR, 'Payload')
if os.path.exists(PAYLOAD_PATH):
    shutil.rmtree(PAYLOAD_PATH)
os.makedirs(PAYLOAD_PATH)
with open(os.path.join(PAYLOAD_PATH, 'x'), 'w') as f:
    f.write('a decrypted app')
ready = os.environ.get('GRAFT_TEST_DUMP_READY')
if ready:
    with open(ready + '.part', 'w') as f:
        json.dump({'pid': os.getpid(), 'tmp': TEMP_DIR}, f)
    os.replace(ready + '.part', ready)
then = os.environ.get('GRAFT_TEST_DUMP_THEN', 'crash')
if then == 'sleep':
    time.sleep(60)
elif then == 'succeed':
    with zipfile.ZipFile(sys.argv[sys.argv.index('-o') + 1], 'w') as z:
        z.writestr('Payload/Example.app/Info.plist', b'')
    shutil.rmtree(PAYLOAD_PATH)
else:
    sys.exit(1)
'''


@pytest.fixture
def outer_tmp(tmp_path: Path, monkeypatch) -> Path:
    """The user's temp folder, standing in: TMPDIR for this process and what
    it starts, and `tempfile`'s own answer, so nothing reaches the real one."""
    import tempfile

    outer = tmp_path / "users-tmp"
    outer.mkdir()
    monkeypatch.setenv("TMPDIR", str(outer))
    monkeypatch.setattr(tempfile, "tempdir", None)
    return outer


@pytest.fixture
def ready_to_dump(clone, monkeypatch, forwarded, outer_tmp) -> Path:
    """The app on screen, a password entered and a port open: `run` goes as
    far as dump.py."""
    monkeypatch.setattr(launch, "ensure_frontmost", lambda *_a, **_k: launch.LAUNCH_OK)
    monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "entered-by-the-owner")
    return clone


def _unpacks(env: dict, *, link_payload_to: Path | None = None) -> Path:
    """What dump.py does first in the temp folder it was given: the app into
    `Payload` (or, with `link_payload_to`, a link there in its place)."""
    import os

    payload = Path(env["TMPDIR"]) / "Payload"
    if link_payload_to is not None:
        os.symlink(link_payload_to, payload)
    else:
        payload.mkdir()
        (payload / "x").write_text("a decrypted app")
    return payload


def test_dump_py_gets_a_private_temp_folder_of_its_own_each_run(ready_to_dump, monkeypatch, outer_tmp):
    """dump.py's `Payload` is in `tempfile.gettempdir()`, which a shared
    TMPDIR made one folder for every run: two dumps at once would share it,
    and a stopped one left the app there. Each run gets a fresh, empty 0700
    folder in the user's temp folder, by every name `tempfile` reads."""
    import os
    import stat

    seen: list[dict] = []

    def streaming(cmd, *, env=None, **_k):
        tmp = Path(env["TMPDIR"])
        st = os.lstat(tmp)
        seen.append({
            "tmp": tmp, "temp": env.get("TEMP"), "tmp_env": env.get("TMP"),
            "dir": stat.S_ISDIR(st.st_mode), "mode": stat.S_IMODE(st.st_mode),
            "owner": st.st_uid, "empty": not any(tmp.iterdir()),
        })
        return 1, "boom"

    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)
    for _ in range(2):
        with pytest.raises(DecryptError):
            frida_ios_dump.run("com.example.app", ready_to_dump / "out", udid="U")

    first, second = seen
    assert first["tmp"] != second["tmp"], "two runs shared one temp folder"
    for run in seen:
        assert run["tmp"] != outer_tmp and run["tmp"].parent == outer_tmp
        assert run["tmp"].name.startswith("graft-fid-")
        assert run["dir"] and run["mode"] == 0o700 and run["owner"] == os.getuid()
        assert run["empty"]
        assert run["temp"] == run["tmp_env"] == str(run["tmp"])


def _streaming_that(how: str, out_dir: Path, *, link_payload_to: Path | None = None,
                    replace_folder_with_link_to: Path | None = None):
    """dump.py standing in: unpacks into its temp folder, then ends `how`."""
    import os

    from graft_ipa.errors import Stopped

    def streaming(cmd, *, env=None, **_k):
        if replace_folder_with_link_to is not None:
            os.rmdir(env["TMPDIR"])
            os.symlink(replace_folder_with_link_to, env["TMPDIR"])
        else:
            _unpacks(env, link_payload_to=link_payload_to)
        streaming.tmp = Path(env["TMPDIR"])
        if how == "succeed":
            (out_dir / "com.example.app.ipa").write_bytes(b"an ipa")
            return 0, "done"
        if how == "fail":
            return 1, "boom"
        if how == "stop":
            raise Stopped(15)
        raise RuntimeError("the pipe broke mid-dump")

    return streaming


@pytest.mark.parametrize("how", ["succeed", "fail", "raise", "stop"])
def test_the_folder_is_gone_however_the_run_ends(ready_to_dump, monkeypatch, outer_tmp, how):
    """Success, a failed dump.py, an exception mid-run and a Stop (`Stopped`,
    what SIGTERM raises during a dump): the decrypted app goes with it."""
    out = ready_to_dump / "out"
    streaming = _streaming_that(how, out)
    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)

    if how == "succeed":
        frida_ios_dump.run("com.example.app", out, udid="U")
    else:
        with pytest.raises(BaseException):
            frida_ios_dump.run("com.example.app", out, udid="U")

    assert not streaming.tmp.exists(), f"left after a run that ended with {how}"
    assert list(outer_tmp.iterdir()) == []


def test_a_link_in_the_folder_is_removed_never_followed(ready_to_dump, monkeypatch, tmp_path):
    """Whatever dump.py left in its folder goes, and nothing a link in it
    points to: a `Payload` that is a link to another folder takes that
    folder's files with it only if the removal follows links."""
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    (elsewhere / "keep").write_text("not the dump's")
    streaming = _streaming_that("fail", ready_to_dump / "out", link_payload_to=elsewhere)
    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)

    with pytest.raises(DecryptError):
        frida_ios_dump.run("com.example.app", ready_to_dump / "out", udid="U")

    assert (elsewhere / "keep").read_text() == "not the dump's"
    assert not streaming.tmp.exists()


def test_a_link_in_the_folder_s_place_is_removed_never_followed(ready_to_dump, monkeypatch, tmp_path):
    """The folder itself replaced by a link: the link goes, never what it
    points to."""
    import os

    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    (elsewhere / "keep").write_text("not the dump's")
    streaming = _streaming_that("fail", ready_to_dump / "out", replace_folder_with_link_to=elsewhere)
    monkeypatch.setattr(frida_ios_dump, "run_streaming", streaming)

    with pytest.raises(DecryptError):
        frida_ios_dump.run("com.example.app", ready_to_dump / "out", udid="U")

    assert (elsewhere / "keep").read_text() == "not the dump's"
    assert not os.path.lexists(streaming.tmp), "the link was left"


def test_a_second_stop_waits_for_the_folder_to_be_gone(tmp_path, monkeypatch, stop_safety_net):
    """A Stop arriving mid-removal (the app's second Stop) is held until the
    folder is gone, then raised: taken at once, it would leave part of the
    app behind."""
    import os
    import shutil
    import signal

    from graft_ipa import lc_manage
    from graft_ipa.errors import Stopped

    folder = tmp_path / "graft-fid-example"
    (folder / "Payload").mkdir(parents=True)
    (folder / "Payload" / "first").write_text("a decrypted app")
    (folder / "Payload" / "second").write_text("a decrypted app")
    real_rmtree = shutil.rmtree

    def stopped_half_way(path, **kwargs):
        os.unlink(Path(path) / "Payload" / "first")
        os.kill(os.getpid(), signal.SIGTERM)
        real_rmtree(path, **kwargs)

    monkeypatch.setattr(frida_ios_dump.shutil, "rmtree", stopped_half_way)
    with lc_manage.exit_on_termination(), pytest.raises(Stopped) as e:
        frida_ios_dump.remove_private_tmp(folder)

    assert e.value.code == 143
    assert not folder.exists(), "the Stop cut the removal short"


@pytest.fixture
def real_dump_py(ready_to_dump, monkeypatch, tmp_path) -> Path:
    """dump.py standing in (`FAKE_DUMP_PY`), run for real by this Python
    (with `-S` and fakes of frida and paramiko, `launcher_python`) through
    the real launcher and `run_streaming`."""
    (ready_to_dump / "dump.py").write_text(FAKE_DUMP_PY)
    python = launcher_python(tmp_path)
    monkeypatch.setattr(frida_ios_dump, "installed", lambda: python)
    return ready_to_dump


@pytest.mark.parametrize("then", ["crash", "succeed"])
def test_a_payload_already_in_the_user_s_temp_folder_is_never_touched(
    real_dump_py, monkeypatch, outer_tmp, tmp_path, then
):
    """dump.py clears `Payload` in its temp folder as it starts: in the
    user's own, that is whatever anyone put there. Its own folder, and only
    that, goes with the run."""
    import json

    (outer_tmp / "Payload").mkdir()
    (outer_tmp / "Payload" / "keep").write_text("someone else's")
    ready = tmp_path / "dump-ready.json"
    monkeypatch.setenv("GRAFT_TEST_DUMP_READY", str(ready))
    monkeypatch.setenv("GRAFT_TEST_DUMP_THEN", then)

    if then == "succeed":
        frida_ios_dump.run("com.example.app", real_dump_py / "out", udid=None)
    else:
        with pytest.raises(DecryptError):
            frida_ios_dump.run("com.example.app", real_dump_py / "out", udid=None)

    seen = json.loads(ready.read_text())
    assert Path(seen["tmp"]).parent == outer_tmp, seen
    assert (outer_tmp / "Payload" / "keep").read_text() == "someone else's"
    assert not Path(seen["tmp"]).exists()
    assert sorted(p.name for p in outer_tmp.iterdir()) == ["Payload"]


#: The real CLI, `--decrypt` with frida-ios-dump, with the device's side
#: standing in: frida-ios-dump set up in argv[2] and run by the Python in
#: argv[3] (`launcher_python`), the app on screen, a password entered, a
#: port that nothing listens on.
_STOP_DRIVER = r'''
import contextlib, sys
from pathlib import Path

repo, home, python = sys.argv[1:4]
sys.path.insert(0, repo)
from graft_ipa import cli
from graft_ipa.dump import frida_venv, launch, tunnel
from graft_ipa.dump.backends import frida_ios_dump

frida_venv.FIXED_HOME = Path(home)
frida_ios_dump.installed = lambda: Path(python)
frida_ios_dump.refuse_unless_frida_sees = lambda _udid: None
launch.ensure_frontmost = lambda *_a, **_k: launch.LAUNCH_OK
tunnel.resolve_ssh_password = lambda _udid: "entered-by-the-owner"


@contextlib.contextmanager
def forward_once(_udid):
    yield 40000


tunnel.forward_once = forward_once
sys.exit(cli.app(args=sys.argv[4:], prog_name="graft"))
'''


def _gone(pid: int) -> bool:
    import os

    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    return False


def test_a_real_stop_mid_dump_leaves_no_decrypted_files(temp_config_env, tmp_path):
    """End to end, as the app's Stop reaches the CLI: SIGTERM to a real
    `graft --decrypt` whose dump.py has unpacked the app and is still
    running. Seen on a real dump (2026-11-29): 129 MB of the app, decrypted,
    left in the user's temp folder. The Stop must end dump.py, then remove
    its folder, and never touch a `Payload` already in the user's."""
    import json
    import os
    import signal
    import subprocess
    import sys
    import time

    from tests.conftest import REPO_ROOT

    temp = tmp_path / "users-tmp"
    (temp / "Payload").mkdir(parents=True)
    (temp / "Payload" / "keep").write_text("someone else's")
    home = tmp_path / "frida-ios-dump"
    home.mkdir()
    (home / "dump.py").write_text(FAKE_DUMP_PY)
    driver = tmp_path / "driver" / "stop_mid_dump.py"
    driver.parent.mkdir()
    driver.write_text(_STOP_DRIVER)
    ready = tmp_path / "dump-ready.json"
    proc = subprocess.Popen(
        [sys.executable, str(driver), str(REPO_ROOT), str(home), str(launcher_python(tmp_path)),
         "--json", "--decrypt", "com.example.app", "--decrypt-backend", "frida-ios-dump",
         "--device", "PLACEHOLDER-DEVICE"],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, cwd=REPO_ROOT,
        env={**os.environ, "TMPDIR": str(temp), "GRAFT_TEST_DUMP_READY": str(ready),
             "GRAFT_TEST_DUMP_THEN": "sleep"},
    )
    seen: dict = {}
    try:
        deadline = time.monotonic() + 30
        while not ready.exists():
            if proc.poll() is not None:
                pytest.fail(f"the CLI exited {proc.returncode} before dump.py started: {proc.stderr.read()}")
            if time.monotonic() > deadline:
                pytest.fail("dump.py never started")
            time.sleep(0.02)
        seen = json.loads(ready.read_text())
        assert (Path(seen["tmp"]) / "Payload" / "x").is_file(), "the premise: dump.py unpacked the app"

        proc.send_signal(signal.SIGTERM)
        _stdout, stderr = proc.communicate(timeout=30)
        deadline = time.monotonic() + 5
        while not _gone(seen["pid"]) and time.monotonic() < deadline:
            time.sleep(0.02)
        child_gone = _gone(seen["pid"])
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.communicate()
        if seen and not _gone(seen["pid"]):
            os.kill(seen["pid"], signal.SIGKILL)

    assert proc.returncode == 143, stderr
    assert child_gone, "dump.py outlived the Stop"
    assert not Path(seen["tmp"]).exists(), "the decrypted app was left behind"
    assert (temp / "Payload" / "keep").read_text() == "someone else's"
    assert sorted(p.name for p in temp.iterdir()) == ["Payload"], list(temp.iterdir())


def test_the_temp_folder_here_is_the_test_s_own(tmp_path_factory) -> None:
    """Every test here may run frida-ios-dump's backend, whose `graft-fid-*`
    folder goes in `tempfile.gettempdir()`: the suite's, never the real
    $TMPDIR (`private_tempdir`)."""
    assert_temp_folder_is_the_test_s_own(tmp_path_factory)
