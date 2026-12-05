"""The automatic fallback, against stand-in tools that fail in each known way.

A dump tries the preferred backend; when it fails in a way the other can get
past, it tries the other once and says so. When the failure is the phone's or
the app's (locked, not installed, an app that won't run), or an SSH login the
other backend would be refused too, it stops at once rather than spend another
minute meeting the same wall. `--decrypt-backend` forces one, with no fallback.

The stand-ins (tests/dump_standins.py) are real executables started exactly as
the real tools are: bagbak, and frida-ios-dump's dump.py and virtualenv
python, with usbmuxd stood in for in-process. Only the readiness check's choice of the first backend, and the
cryptid check of the result, are stood in for here.
"""

from __future__ import annotations

import io
import json
from types import SimpleNamespace

import pytest

from graft_ipa import decrypt_ready
from graft_ipa.dump import flow, result
from graft_ipa.dump.base import BAGBAK, FRIDA, AppWillNotRunError, DecryptError, Narration, StillEncryptedError
from graft_ipa.json_output import JsonEmitter
from tests.conftest import assert_temp_folder_is_the_test_s_own
from tests.dump_standins import APP, UDID, StandIns, standins_fixture  # noqa: F401 — the fixture

#: Every test here may run frida-ios-dump's backend, whose `graft-fid-*`
#: folder goes in `tempfile.gettempdir()`: this test's own, never the real
#: $TMPDIR (`private_tempdir`).
pytestmark = pytest.mark.usefixtures("private_tempdir")

#: What each tool prints when it fails a known way: the real texts
#: test_dump_diagnose.py traces to bagbak 4.0.3, ssh2, frida and paramiko.
BAGBAK_SAYS = {
    "extension-reaped": "Error: Unable to find process with pid 2049\n",
    "timeout-after-download": (
        "[info] app bundle downloaded\nFor timeout error, there is an edge case that some "
        "apps from appstore incorrectly\n set the minimum os version requirement.\n We are "
        "not able to dump such extensions, because they can not run on your device.\n"
        "Error: Timeout was reached\n"
    ),
    "bagbak-timeout": "Error: Timeout was reached\n",
    "bagbak-frida-major": (
        "Error: Unable to communicate with remote frida-server; please ensure that major "
        "versions match and that the remote Frida has the feature you are trying to use\n"
    ),
    "bagbak-no-frida-server": "Error: Unable to connect to remote frida-server: closed\n",
    "device-locked": f"Error: Unable to launch {APP} because the device was not, or could not be, unlocked.\n",
    "app-not-installed": f"Error: Unable to find app {APP}\n",
    "bagbak-ssh-login-rejected": "Error: All configured authentication methods failed\n",
}
DUMP_PY_SAYS = {
    "ssh-login-rejected": "Authentication failed.\nTry specifying -u/--username and/or -P/--password\n",
    "ssh-unreachable": (
        "[Errno None] Unable to connect to port 2222 on 127.0.0.1\n"
        "Try specifying -H/--hostname and/or -p/--port\n"
    ),
    None: "*** Caught exception: <class 'KeyError'>: 'app'\n",
}


@pytest.fixture(autouse=True)
def every_binary_decrypted(monkeypatch):
    """The stand-ins' app has no FairPlay to check; the result check isn't
    what's under test here (test_dump_result.py is)."""
    monkeypatch.setattr(result, "verify_decrypted", lambda _d: [])


def opens_with(monkeypatch, *usable: str) -> None:
    """The readiness check's usable backends, best first: the plan."""
    if len(usable) == 1:
        usable = (usable[0], BAGBAK if usable[0] == FRIDA else FRIDA)
    monkeypatch.setattr(decrypt_ready, "check", lambda *_a, **_k: SimpleNamespace(
        usable_backends=list(usable), summary="Ready"))


def dump(tmp_path, *, backend=None, talk=None) -> None:
    flow.dump(tmp_path / "cache", APP, udid=UDID, backend=backend, talk=talk)


def staged(tmp_path) -> list[str]:
    return sorted(p.name for p in (tmp_path / "cache").glob("*.ipa"))


# --- bagbak first: the failures frida-ios-dump gets past --------------------------


@pytest.mark.parametrize("failure", [
    # frida-ios-dump never touches extensions.
    "extension-reaped", "timeout-after-download",
    # A timeout, or frida-server not answering bagbak's frida: frida-ios-dump
    # asks with its own frida, and launches the app its own way.
    "bagbak-timeout", "bagbak-no-frida-server",
    # bagbak's frida is the wrong major; frida-ios-dump's is its own.
    "bagbak-frida-major",
])
def test_bagbak_failing_a_way_frida_ios_dump_gets_past(
    standins: StandIns, monkeypatch, tmp_path, failure
):
    opens_with(monkeypatch, BAGBAK)
    standins.bagbak(BAGBAK_SAYS[failure], 1)
    said = io.StringIO()
    dump(tmp_path, talk=Narration(emitter=JsonEmitter(stream=said)))
    assert standins.ran() == ["bagbak", "frida-ios-dump"]
    assert staged(tmp_path) == [f"{APP}_1.0.ipa"]
    # Said once, as Graft's own line, naming what failed and what's next.
    decided = [e for e in map(json.loads, said.getvalue().splitlines())
               if e["type"] == "log" and e["source"] == "graft"]
    assert len(decided) == 1 and decided[0]["line"].endswith(f"trying {FRIDA}")


@pytest.mark.parametrize("failure", ["device-locked", "app-not-installed"])
def test_bagbak_failing_on_the_phone_stops_at_once(
    standins: StandIns, monkeypatch, tmp_path, failure
):
    """A locked phone or an app that isn't there stops frida-ios-dump at the
    same wall, a minute later and with the app put on screen again."""
    opens_with(monkeypatch, BAGBAK)
    standins.bagbak(BAGBAK_SAYS[failure], 1)
    with pytest.raises(DecryptError) as e:
        dump(tmp_path)
    assert e.value.failure == failure
    assert standins.ran() == ["bagbak"]
    assert staged(tmp_path) == []


def test_a_binary_s_name_in_bagbak_s_progress_is_not_a_locked_phone(
    standins: StandIns, monkeypatch, tmp_path
):
    """bagbak prints `[decrypt] <binary>` per binary. A framework called
    PasscodeLock before an extension's timeout was read as a locked phone,
    which stopped the fallback that would have dumped the app."""
    opens_with(monkeypatch, BAGBAK)
    standins.bagbak(
        "[decrypt] Frameworks/PasscodeLock.framework/PasscodeLock\n"
        + BAGBAK_SAYS["timeout-after-download"], 1,
    )
    dump(tmp_path)
    assert standins.ran() == ["bagbak", "frida-ios-dump"]
    assert staged(tmp_path) == [f"{APP}_1.0.ipa"]


def test_a_rejected_bagbak_login_stops_before_frida_ios_dump_logs_in(
    standins: StandIns, monkeypatch, tmp_path
):
    """bagbak 4.x and frida-ios-dump log in with the same stored password."""
    opens_with(monkeypatch, BAGBAK)
    standins.bagbak(BAGBAK_SAYS["bagbak-ssh-login-rejected"], 1)
    with pytest.raises(DecryptError) as e:
        dump(tmp_path)
    assert e.value.failure == "bagbak-ssh-login-rejected"
    assert standins.ran() == ["bagbak"]


# --- frida-ios-dump first ---------------------------------------------------------


def test_a_file_s_name_in_dump_py_s_progress_is_not_a_rejected_login(
    standins: StandIns, monkeypatch, tmp_path
):
    """dump.py's recursive tqdm bar names each file it copies (real tqdm 4.70.0
    lines); one called AuthenticationFailedView.nib was read as a rejected SSH
    login, which stops the fallback to a bagbak that logs in too."""
    opens_with(monkeypatch, FRIDA)
    standins.frida_ios_dump(
        "Example: 100%|##########| 117k/117k [00:00<00:00, 4.01GB/s] \n"
        "AuthenticationFailedView.nib: 121kB [00:00, 2.04GB/s]      \n"
        "CallRefused.caf: 149kB [00:00, 1.56GB/s]             \n"
        + DUMP_PY_SAYS[None], 1,
    )
    dump(tmp_path)
    assert standins.ran() == ["frida-ios-dump", "bagbak"]


@pytest.mark.parametrize("failure", ["ssh-unreachable", None])
def test_frida_ios_dump_failing_a_way_bagbak_may_get_past(
    standins: StandIns, monkeypatch, tmp_path, failure
):
    """An unrecognized failure is this tool's until shown otherwise, and
    "Connection refused" is also what frida's own attach says."""
    opens_with(monkeypatch, FRIDA)
    standins.frida_ios_dump(DUMP_PY_SAYS[failure], 1)
    dump(tmp_path)
    assert standins.ran() == ["frida-ios-dump", "bagbak"]
    assert staged(tmp_path) == [f"{APP}_1.0.ipa"]


def test_a_rejected_login_stops_when_bagbak_logs_in_too(standins: StandIns, monkeypatch, tmp_path):
    """bagbak 4.x pulls over SSH with the same stored password, so it would
    be refused the same way: the fix is the password, said once."""
    opens_with(monkeypatch, FRIDA)
    standins.bagbak(version="4.0.3")
    standins.frida_ios_dump(DUMP_PY_SAYS["ssh-login-rejected"], 1)
    with pytest.raises(DecryptError) as e:
        dump(tmp_path)
    assert e.value.failure == "ssh-login-rejected"
    # The card's button; Terminal's own run names the command (`cli_hint`).
    assert "Set root password…" in (e.value.hint or "")
    assert "--set-ssh-password" in (e.value.cli_hint or "")
    assert standins.ran() == ["frida-ios-dump"]


def test_a_rejected_login_ends_it_even_with_bagbak_5(
    standins: StandIns, monkeypatch, tmp_path
):
    """bagbak 5.x decrypts over frida's own transport, but Graft copies the rest
    of the app over SSH for it, so the login frida-ios-dump was refused is one
    bagbak 5.x needs as well."""
    opens_with(monkeypatch, FRIDA)
    standins.bagbak(version="5.1.2")
    standins.frida_ios_dump(DUMP_PY_SAYS["ssh-login-rejected"], 1)
    with pytest.raises(DecryptError) as e:
        dump(tmp_path)
    assert e.value.failure == "ssh-login-rejected"
    assert standins.ran() == ["frida-ios-dump"]


def test_bagbak_5_dumps_the_main_app_onto_the_app_copied_off_the_device(
    standins: StandIns, monkeypatch, tmp_path
):
    """frida 17 (the owner's decision, 2026-11-28): bagbak 5.x is asked for the main app alone,
    and its decrypted binary is what's staged, inside the app Graft copied."""
    import zipfile

    from tests.dump_standins import DECRYPTED_BY_BAGBAK

    monkeypatch.setattr(decrypt_ready, "check", lambda *_a, **_k: SimpleNamespace(
        usable_backends=[BAGBAK], summary="Ready"))
    standins.bagbak(version="5.1.2")
    dump(tmp_path)
    assert standins.ran() == ["bagbak", "copy"], "bagbak's binaries first, then the copy"
    (ipa,) = (tmp_path / "cache").glob("*.ipa")
    with zipfile.ZipFile(ipa) as z:
        assert z.read("Payload/Example.app/Example") == DECRYPTED_BY_BAGBAK


def test_a_device_unplugged_mid_dump_stops_at_once_and_says_so(
    standins: StandIns, monkeypatch, tmp_path
):
    """dump.py's traceback ending in scp's "Underlying channel was closed" (a
    real iPhone unplugged mid-dump): bagbak would reach for the same device,
    and the app is told plainly, with none of the traceback."""
    from tests.test_dump_diagnose import TRACEBACK_BITS, UNPLUGGED

    opens_with(monkeypatch, FRIDA)
    standins.frida_ios_dump(UNPLUGGED, 1)
    with pytest.raises(DecryptError) as e:
        dump(tmp_path)
    assert e.value.failure == "connection-lost"
    assert standins.ran() == ["frida-ios-dump"]
    shown = f"{e.value.message} {e.value.hint}"
    assert "unplugged or locked" in shown and "reconnect it" in shown
    assert not [bit for bit in TRACEBACK_BITS if bit in shown], shown


def test_an_app_the_phone_will_not_launch_stops_at_once(standins: StandIns, monkeypatch, tmp_path):
    """frida-ios-dump puts the app on screen first; a locked phone refuses, and
    bagbak's launch would be refused the same way."""
    opens_with(monkeypatch, FRIDA)
    standins.frida_ios_dump(on_screen=False, launches=False)
    with pytest.raises(AppWillNotRunError) as e:
        dump(tmp_path)
    assert "unlock the device" in (e.value.hint or "")
    assert standins.ran() == [], "neither tool should have dumped"


# --- the fallback's limits ----------------------------------------------------------


def test_it_falls_back_once_and_reports_the_second_failure(
    standins: StandIns, monkeypatch, tmp_path
):
    opens_with(monkeypatch, FRIDA)
    standins.frida_ios_dump(DUMP_PY_SAYS[None], 1)
    standins.bagbak(BAGBAK_SAYS["bagbak-timeout"], 1)
    with pytest.raises(DecryptError) as e:
        dump(tmp_path)
    assert standins.ran() == ["frida-ios-dump", "bagbak"]
    assert e.value.failure == "bagbak-timeout"


@pytest.mark.parametrize("forced, says", [
    (BAGBAK, lambda s: s.bagbak(BAGBAK_SAYS["extension-reaped"], 1)),
    (FRIDA, lambda s: s.frida_ios_dump(DUMP_PY_SAYS[None], 1)),
])
def test_a_forced_backend_never_falls_back(standins: StandIns, monkeypatch, tmp_path, forced, says):
    """`--decrypt-backend` is an answer, not a hint."""
    opens_with(monkeypatch, BAGBAK if forced == FRIDA else FRIDA)  # ignored when forced
    says(standins)
    with pytest.raises(DecryptError):
        dump(tmp_path, backend=forced)
    assert standins.ran() == [forced]


def test_no_fallback_to_a_backend_the_phone_s_frida_rules_out(
    standins: StandIns, monkeypatch, tmp_path
):
    """On a frida 17 phone the readiness check finds the pinned frida-ios-dump
    unusable (`compat`, provisional), so a bagbak failure it would otherwise
    get past is reported."""
    monkeypatch.setattr(decrypt_ready, "check", lambda *_a, **_k: SimpleNamespace(
        usable_backends=[BAGBAK], summary="Ready"))
    standins.bagbak(BAGBAK_SAYS["extension-reaped"], 1, version="5.1.2")
    with pytest.raises(DecryptError) as e:
        dump(tmp_path)
    assert e.value.failure == "extension-reaped"
    assert standins.ran() == ["bagbak"]


def test_the_common_path_is_one_dump(standins: StandIns, monkeypatch, tmp_path):
    opens_with(monkeypatch, FRIDA)
    dump(tmp_path)
    assert standins.ran() == ["frida-ios-dump"]
    assert staged(tmp_path) == [f"{APP}_1.0.ipa"]


def test_bagbak_5_s_untaken_decryption_is_caught_before_the_app_is_copied(
    standins: StandIns, monkeypatch, tmp_path
):
    """On a real iPhone bagbak 5.1.2 handed back the installed binary at
    cryptid 1. Its 10 MB zip says so; copying a multi-GB app to learn it is
    the expensive way."""
    import zipfile

    from tests.appstore_fakes import macho

    monkeypatch.setattr(decrypt_ready, "check", lambda *_a, **_k: SimpleNamespace(
        usable_backends=[BAGBAK], summary="Ready"))
    standins.bagbak(version="5.1.2")
    with zipfile.ZipFile(standins.root / "app-main.zip", "w") as z:
        z.writestr("binaries/Example", macho(1))
        z.writestr("binaries/Info.plist", b"plist")
    with pytest.raises(StillEncryptedError) as e:
        dump(tmp_path)
    assert standins.ran() == ["bagbak"], "the app was never copied"
    assert e.value.paths == ["Payload/Example.app/Example"]
    assert "didn't take" in (e.value.hint or "") and "frida-server 16.6.6" in (e.value.hint or "")


def test_bagbak_5_with_no_binary_in_its_zip_stops_before_the_copy(standins: StandIns, monkeypatch, tmp_path):
    """Only plists in bagbak's zip: nothing to lay over the app, so the app
    isn't copied to find that out."""
    import zipfile

    monkeypatch.setattr(decrypt_ready, "check", lambda *_a, **_k: SimpleNamespace(
        usable_backends=[BAGBAK], summary="Ready"))
    standins.bagbak(version="5.1.2")
    with zipfile.ZipFile(standins.root / "app-main.zip", "w") as z:
        z.writestr("binaries/Info.plist", b"plist")
    with pytest.raises(DecryptError) as e:
        dump(tmp_path)
    assert e.value.failure == "overlay-mismatch" and "decrypted nothing" in e.value.message
    assert standins.ran() == ["bagbak"], "the app was never copied"


def test_the_temp_folder_here_is_the_test_s_own(tmp_path_factory) -> None:
    """Every test here may run frida-ios-dump's backend, whose `graft-fid-*`
    folder goes in `tempfile.gettempdir()`: the suite's, never the real
    $TMPDIR (`private_tempdir`)."""
    assert_temp_folder_is_the_test_s_own(tmp_path_factory)


# --- a dump that goes quiet (2.4.1: `base.STALL_SECONDS`) ---------------------------


@pytest.fixture
def quiet_limit(monkeypatch, tmp_path):
    """A stall is a second of silence here, and the dump's temp folders are
    made in a folder of the test's own, never the user's."""
    import tempfile

    from graft_ipa.dump import base

    monkeypatch.setattr(base, "STALL_SECONDS", 1.0)
    users_tmp = tmp_path / "users-tmp"
    users_tmp.mkdir()
    monkeypatch.setattr(tempfile, "tempdir", str(users_tmp))
    return users_tmp


def _alive(pid: int) -> bool:
    import os

    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


@pytest.mark.parametrize("backend", [FRIDA, BAGBAK])
def test_a_dump_that_goes_quiet_is_ended_and_lets_go_of_the_device(
    standins: StandIns, monkeypatch, tmp_path, quiet_limit, backend
):
    """As a Stop ends one: the tool's process, its temp folders, and the
    device's dump lock, so the next dump can start. The hint is the next
    step, plainly."""
    if backend == FRIDA:
        standins.frida_ios_dump("Start the target app\nDumping Example\n", hangs=True)
    else:
        standins.bagbak("[info] app bundle downloaded\n", hangs=True)

    with pytest.raises(DecryptError) as e:
        dump(tmp_path, backend=backend)

    assert e.value.failure == "dump-stalled"
    assert "unlock the device and keep it awake, open the app on it" in (e.value.hint or "")
    assert standins.ran() == [backend]
    assert not _alive(standins.hung(backend)), "the stalled tool was left running"
    assert list(quiet_limit.iterdir()) == [], "a temp folder was left behind"
    with flow.device_dump_lock(tmp_path / "cache" / ".locks" / f"{UDID}.lock", UDID):
        pass  # the device is free for the next dump


def test_after_a_stall_the_other_backend_gets_its_try(
    standins: StandIns, monkeypatch, tmp_path, quiet_limit
):
    opens_with(monkeypatch, FRIDA)
    standins.frida_ios_dump("Start the target app\n", hangs=True)
    said = io.StringIO()

    dump(tmp_path, talk=Narration(emitter=JsonEmitter(stream=said)))

    assert standins.ran() == ["frida-ios-dump", "bagbak"]
    assert staged(tmp_path) == [f"{APP}_1.0.ipa"]
    decided = [e["line"] for e in map(json.loads, said.getvalue().splitlines())
               if e["type"] == "log" and e["source"] == "graft"]
    assert len(decided) == 1 and "stalled" in decided[0] and decided[0].endswith(f"trying {BAGBAK}")


# --- dump.py's zip, after its `Generating` line: quiet, and not a stall ------------


@pytest.fixture
def zip_limit(monkeypatch, quiet_limit):
    """`quiet_limit`, at two seconds: the stand-in's start, before its first
    line, must not pass for a stall in a test about what comes after."""
    from graft_ipa.dump import base

    monkeypatch.setattr(base, "STALL_SECONDS", 2.0)
    return quiet_limit


def test_dump_py_s_zip_after_its_generating_line_is_not_a_stall(
    standins: StandIns, monkeypatch, tmp_path, zip_limit
):
    """dump.py prints `Generating "…"` and then zips the app on this Mac
    without a word: minutes for a large app, and a local zip can't hang on
    the device. Quiet past the limit, the dump still finishes."""
    standins.frida_ios_dump("Start the target app\nDumping Example\n", zips_for=4.5)

    dump(tmp_path, backend=FRIDA)

    assert standins.ran() == ["frida-ios-dump"]
    assert staged(tmp_path) == [f"{APP}_1.0.ipa"]


def test_a_generating_line_for_another_file_is_still_a_stall(
    standins: StandIns, monkeypatch, tmp_path, zip_limit
):
    """Only dump.py's own line, naming the IPA it was told to write: a
    `Generating` line that names another file doesn't switch the watch off."""
    standins.frida_ios_dump('Dumping Example\nGenerating "/elsewhere/Example.ipa"\n', hangs=True)

    with pytest.raises(DecryptError) as e:
        dump(tmp_path, backend=FRIDA)

    assert e.value.failure == "dump-stalled"
    assert not _alive(standins.hung(FRIDA))


def test_a_stop_still_ends_a_dump_zipping_after_its_generating_line(
    standins: StandIns, monkeypatch, tmp_path, zip_limit, stop_safety_net
):
    """The watch off, a Stop (SIGTERM) arriving past the limit that would
    have ended it still ends dump.py, removes the temp folders and frees the
    device."""
    import os
    import signal
    import threading
    import time

    from graft_ipa import lc_manage
    from graft_ipa.errors import Stopped

    standins.frida_ios_dump("Dumping Example\n", zips_for=0, hangs=True)
    hung = standins.clone / "dump.pid"
    done = threading.Event()

    def stop_once_well_past_the_limit() -> None:
        # dump.pid is written after the Generating line is flushed.
        while not hung.exists() and not done.is_set():
            time.sleep(0.05)
        if not done.wait(4.0):
            os.kill(os.getpid(), signal.SIGTERM)

    stopper = threading.Thread(target=stop_once_well_past_the_limit, daemon=True)
    stopper.start()
    try:
        with lc_manage.exit_on_termination(), pytest.raises(Stopped):
            dump(tmp_path, backend=FRIDA)
    finally:
        done.set()
        stopper.join()

    assert not _alive(standins.hung(FRIDA)), "the Stop left dump.py running"
    assert list(zip_limit.iterdir()) == [], "a temp folder was left behind"
    with flow.device_dump_lock(tmp_path / "cache" / ".locks" / f"{UDID}.lock", UDID):
        pass  # the device is free for the next dump
