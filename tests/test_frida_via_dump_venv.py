"""Graft's frida questions go to frida-ios-dump's virtualenv (review #3).

Graft.app has no frida. `dump.frida_client` asks frida through
`graft_ipa/frida_probe.py`, run by frida-ios-dump's own `.venv/bin/python`.
These tests stand in for that interpreter with a script that records its
argv and answers each question with canned JSON, so they check both ends of
the contract: the argv Graft sends, and what it makes of the answers. Then
the same calls with no frida-ios-dump at all, which must fail plainly (and
leave the readiness card listing what's missing), and bagbak, which never
needed Graft's frida and must still dump.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

from graft_ipa import decrypt_ready
from graft_ipa.dump import frida_client, frida_venv, launch
from graft_ipa.dump.backends import bagbak, frida_ios_dump
from graft_ipa.dump.base import BAGBAK, FRIDA, DecryptError

UDID = "00008160-0000000000C0FFEE"
OTHER = "00008030-001234567890802E"

ANSWERS = {
    "version": {"ok": True, "result": "16.7.19", "frida": "16.7.19"},
    "devices": {"ok": True, "frida": "16.7.19", "result": [
        {"id": OTHER, "name": "iPad", "type": "usb"}, {"id": UDID, "name": "iPhone", "type": "usb"},
        {"id": "local", "name": "Local System", "type": "local"}]},
    "processes": {"ok": True, "frida": "16.7.19", "result": [{"pid": 1, "name": "launchd"},
                                                             {"pid": 42, "name": "Front"}]},
    "applications": {"ok": True, "frida": "16.7.19", "result": [
        {"identifier": "com.example.front", "name": "Front", "pid": 42},
        {"identifier": "com.example.idle", "name": "Idle", "pid": 0}]},
    "frontmost": {"ok": True, "frida": "16.7.19",
                  "result": {"identifier": "com.example.front", "name": "Front", "pid": 42}},
    "launch": {"ok": True, "frida": "16.7.19", "result": {"pid": 77}},
}


def _dump_venv(tmp_path: Path, monkeypatch, answers: dict) -> Path:
    """A frida-ios-dump clone whose venv `python` records its argv (one JSON
    list per line in the returned log) and prints answers[question]."""
    home = tmp_path / "frida-ios-dump"
    (home / ".venv" / "bin").mkdir(parents=True)
    (home / "dump.py").write_text("# frida-ios-dump's dump.py\n")
    log = tmp_path / "probe-argv.jsonl"
    python = home / ".venv" / "bin" / "python"
    python.with_suffix(".py").write_text(
        "import json, sys\n"
        "argv = sys.argv[1:]\n"
        f"open({str(log)!r}, 'a').write(json.dumps(argv) + '\\n')\n"
        f"answers = json.loads({json.dumps(answers)!r})\n"
        "reply = answers.get(argv[2] if len(argv) > 2 else '', {'ok': False, 'error': 'no answer'})\n"
        "print('a line frida printed first')\n"
        "print(json.dumps(reply))\n"
        "sys.exit(0 if reply.get('ok') else 1)\n")
    python.write_text(f'#!/bin/sh\nexec "{sys.executable}" "$0.py" "$@"\n')
    python.chmod(0o755)
    monkeypatch.setattr(frida_venv, "FIXED_HOME", home)
    return log


def _asked(log: Path) -> list[list[str]]:
    probe = str(frida_client.FRIDA_PROBE)
    rows = [json.loads(line) for line in log.read_text().splitlines()]
    assert all(r[:2] == ["-I", probe] for r in rows), rows
    return [r[2:] for r in rows]


# -------------------------------------------------- (a) through the dump venv

def test_frida_questions_run_the_probe_with_the_dump_venvs_python(tmp_path, monkeypatch):
    log = _dump_venv(tmp_path, monkeypatch, ANSWERS)
    assert frida_client.frontmost_app(UDID) == "com.example.front"
    assert launch.app_pid("com.example.front", UDID) == 42
    assert launch.app_pid("com.example.idle", UDID) is None, "pid 0 is not running"
    assert launch.pid_alive(42, UDID) is True and launch.pid_alive(9, UDID) is False
    device = frida_client.frida_device(frida_client.import_frida("launch the app to dump it"), UDID)
    pid = device.spawn(["com.example.app"])
    device.resume(pid)
    assert pid == 77
    assert _asked(log) == [
        ["frontmost", "--device", UDID],
        ["applications", "--device", UDID], ["applications", "--device", UDID],
        ["processes", "--device", UDID], ["processes", "--device", UDID],
        ["launch", "--device", UDID, "com.example.app"]], "launch spawns and resumes: one probe, no resume"


def test_the_device_check_reads_the_dump_venvs_device_list(tmp_path, monkeypatch):
    """Both USB devices are seen, the second as well as the first; the Mac
    itself, frida's local device, is never one of them."""
    log = _dump_venv(tmp_path, monkeypatch, ANSWERS)
    frida_ios_dump.refuse_unless_frida_sees(UDID)
    frida_ios_dump.refuse_unless_frida_sees(OTHER)
    with pytest.raises(DecryptError, match="frida doesn't see local"):
        frida_ios_dump.refuse_unless_frida_sees("local")
    assert _asked(log) == [["devices"], ["devices"], ["devices"]]


def test_the_readiness_probe_counts_processes_through_the_dump_venv(tmp_path, monkeypatch):
    _dump_venv(tmp_path, monkeypatch, ANSWERS)
    monkeypatch.setattr(frida_client, "ssh_read", lambda udid: frida_client.SSHRead("16.7.19", "rootless"))
    assert decrypt_ready._check_frida(UDID) == decrypt_ready.FridaCheck(
        True, "reachable, 2 processes", server_version="16.7.19", jailbreak_type="rootless")
    assert decrypt_ready._frontmost(UDID) == ("com.example.front", "Front")


def test_frida_server_s_path_is_asked_of_the_dump_venv_and_none_when_it_fails(tmp_path, monkeypatch):
    path = "/var/jb/usr/sbin/frida-server"
    log = _dump_venv(tmp_path, monkeypatch, {
        **ANSWERS, "server-path": {"ok": True, "frida": "16.7.19", "result": path}})
    assert frida_client.server_path(UDID) == path
    assert _asked(log) == [["server-path", "--device", UDID]]
    _dump_venv(tmp_path / "again", monkeypatch, ANSWERS)  # no answer to it: frida failed
    assert frida_client.server_path(UDID) is None


def test_a_frida_major_mismatch_names_the_dump_venvs_frida(tmp_path, monkeypatch):
    """What to install is the table's for the phone's major (test_dump_compat.py)."""
    answers = {**ANSWERS, "processes": {"ok": False, "frida": "16.7.19", "error":
                                        "unable to communicate with remote frida-server; please ensure "
                                        "that major versions match"}}
    _dump_venv(tmp_path, monkeypatch, answers)
    found = decrypt_ready._check_frida(UDID)
    assert not found.ok and "we have 16.7.19" in found.detail
    assert found.refused_ours == "16.7.19"


def test_an_unreachable_device_is_frida_servers_problem_not_the_probes(tmp_path, monkeypatch):
    answers = {**ANSWERS, "frontmost": {"ok": False, "frida": "16.7.19", "error": "unable to connect"}}
    _dump_venv(tmp_path, monkeypatch, answers)
    with pytest.raises(DecryptError, match="couldn't reach frida-server"):
        frida_client.frontmost_app(UDID)


def test_a_probe_that_prints_no_answer_is_an_error_with_its_output(tmp_path, monkeypatch):
    _dump_venv(tmp_path, monkeypatch, {})
    (tmp_path / "frida-ios-dump" / ".venv" / "bin" / "python.py").write_text(
        "import sys\nprint('Traceback: frida exploded', file=sys.stderr)\nsys.exit(1)\n")
    frida = frida_client.import_frida("read the foreground app")
    with pytest.raises(frida_client.FridaProbeError, match="frida exploded"):
        frida.enumerate_devices()


# ---------------------------------------------------- (b) no frida-ios-dump

def _no_dump_venv(tmp_path, monkeypatch) -> None:
    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "no-frida-ios-dump")


def test_without_frida_ios_dump_a_frida_question_says_what_to_set_up(tmp_path, monkeypatch):
    _no_dump_venv(tmp_path, monkeypatch)
    with pytest.raises(DecryptError) as e:
        frida_client.frontmost_app(UDID)
    assert e.value.message == "the frida module is needed to read the foreground app"
    assert frida_venv.setup_command() in e.value.hint
    with pytest.raises(DecryptError, match="the frida module is needed"):
        launch.ensure_frontmost("com.example.app", UDID)
    assert launch.app_pid("com.example.app", UDID) is None
    assert launch.pid_alive(42, UDID) is True, "can't tell, so not reported dead"
    frida_ios_dump.refuse_unless_frida_sees(UDID)  # no frida to ask: the dump says so


def test_without_frida_ios_dump_the_readiness_card_lists_what_is_missing(tmp_path, monkeypatch):
    _no_dump_venv(tmp_path, monkeypatch)
    monkeypatch.setattr(bagbak, "installed", lambda: None)
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda udid: (True, "SSH-2.0-OpenSSH", None, None))
    report = decrypt_ready.check(UDID)  # never raises
    frida_row = next(c for c in report.checks if c.key == "frida")
    assert not frida_row.ok and frida_row.detail == "the frida module is needed to check the jailbreak"
    assert frida_venv.setup_command() in frida_row.fix
    rows = {b.name: b for b in report.backends}
    assert not rows[FRIDA].usable
    assert rows[FRIDA].note == frida_venv.setup_command()
    assert not rows[BAGBAK].usable and rows[BAGBAK].reason == "bagbak is not installed"
    assert report.recommended_backend is None and not report.can_dump_from_list


# ------------------------------------------------------- (c) bagbak, no venv

def _fake_bagbak(tmp_path, monkeypatch) -> Path:
    """A bagbak that writes an IPA, and the only one on PATH: the dump runs
    `bagbak` by name, and this Mac may have the real one (which would reach
    for a device)."""
    exe = tmp_path / "bin" / "bagbak"
    exe.parent.mkdir()
    exe.write_text('#!/bin/sh\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done\n'
                   'printf "PK" > "$out/com.example.app.ipa"\n')
    exe.chmod(0o755)
    monkeypatch.setenv("PATH", f"{exe.parent}:/usr/bin:/bin:/usr/sbin:/sbin")
    monkeypatch.setattr(bagbak, "installed", lambda: str(exe))
    monkeypatch.setattr(bagbak, "major", lambda: 4)
    monkeypatch.setenv("GRAFT_SSH_PASS", "not-a-real-password")
    return exe


def test_bagbak_still_dumps_without_frida_ios_dump(tmp_path, monkeypatch):
    """bagbak brings its own frida (Node's); it never used Graft's."""
    _no_dump_venv(tmp_path, monkeypatch)
    exe = _fake_bagbak(tmp_path, monkeypatch)
    out = tmp_path / "out"
    result = bagbak.run("com.example.app", out, udid=UDID)
    assert result.ipa_path == out / "com.example.app.ipa" and exe.is_file()


def test_without_frida_ios_dump_bagbak_is_usable_but_unverified(tmp_path, monkeypatch):
    """bagbak brings its own frida: a check Graft can no longer run without
    frida-ios-dump must not block it. If frida-server is down, the dump says so."""
    _no_dump_venv(tmp_path, monkeypatch)
    _fake_bagbak(tmp_path, monkeypatch)
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda udid: (True, "SSH-2.0-OpenSSH", None, None))
    monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "16.7.19")
    report = decrypt_ready.check(UDID)
    rows = {b.name: b for b in report.backends}
    bag = rows[BAGBAK]
    assert bag.usable and bag.note == bagbak.FRIDA_SERVER_UNCHECKED
    # This Mac's, not the phone's, in words the card can show.
    assert "frida-server not checked" in bag.note and "this Mac" in bag.note
    assert report.recommended_backend == BAGBAK and report.can_dump_from_list
    assert not rows[FRIDA].usable


def test_bagbak_unverified_still_needs_what_it_can_be_checked_for(tmp_path, monkeypatch):
    """Unverified is about frida-server only: a 4.x bagbak still needs SSH."""
    _no_dump_venv(tmp_path, monkeypatch)
    _fake_bagbak(tmp_path, monkeypatch)
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda udid: (False, "no SSH server answered", "fix", "x"))
    monkeypatch.setattr(bagbak, "logs_in_itself", lambda *_a: True)
    bag = {b.name: b for b in decrypt_ready.check(UDID).backends}[BAGBAK]
    assert not bag.usable and "SSH" in bag.reason


def test_in_graft_app_bagbak_runs_with_its_own_folder_on_path(tmp_path, monkeypatch):
    """Graft.app gives children its Helpers/bin and the system's folders only,
    but bagbak is `#!/usr/bin/env node`, with node beside it in npm's folder."""
    from graft_ipa import tools
    _no_dump_venv(tmp_path, monkeypatch)
    bindir = tmp_path / "npm" / "bin"
    bindir.mkdir(parents=True)
    (bindir / "fakenode").write_text('#!/bin/sh\nexec /bin/sh "$@"\n')
    (bindir / "bagbak").write_text('#!/usr/bin/env fakenode\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; '
                                   'shift; done\nprintf "PK" > "$out/com.example.app.ipa"\n')
    for f in ("fakenode", "bagbak"):
        (bindir / f).chmod(0o755)
    helpers = tmp_path / "Graft.app" / "Contents" / "Helpers" / "bin"
    helpers.mkdir(parents=True)
    monkeypatch.setattr(tools, "bundled_tools_dir", lambda: helpers)
    monkeypatch.setenv("PATH", f"{bindir}:/usr/bin:/bin")
    monkeypatch.setattr(bagbak, "major", lambda: 4)
    monkeypatch.setenv("GRAFT_SSH_PASS", "not-a-real-password")
    out = tmp_path / "out"
    result = bagbak.run("com.example.app", out, udid=UDID)
    assert result.ipa_path == out / "com.example.app.ipa"


# --------------------------- cli-10: a frida that won't import in the dump venv

#: What `frida_probe.py` answers when its interpreter has no working frida.
UNIMPORTABLE = {"ok": False, "error": "frida can't be imported here: No module named 'frida._frida'",
                "frida": None}


def _broken_frida(tmp_path, monkeypatch) -> None:
    _dump_venv(tmp_path, monkeypatch, {q: UNIMPORTABLE for q in ANSWERS})


def _pip(tmp_path) -> str:
    return str(tmp_path / "frida-ios-dump" / ".venv" / "bin" / "pip")


def test_a_broken_frida_in_the_dump_venv_is_said_as_that_not_as_the_phone(tmp_path, monkeypatch):
    """It was "couldn't reach frida-server", with "open the Dopamine app":
    advice for a healthy phone, and the one thing to fix was this Mac's
    virtualenv (the whole-diff review's cli-10). 1.1 said so at the import."""
    _broken_frida(tmp_path, monkeypatch)
    with pytest.raises(DecryptError) as e:
        frida_client.frontmost_app(UDID)
    assert "can't import frida" in e.value.message and "couldn't reach" not in e.value.message
    assert _pip(tmp_path) in (e.value.hint or "") and "'frida==16.*'" in e.value.hint
    assert "Dopamine" not in e.value.hint


def test_the_readiness_card_says_a_broken_frida_is_this_mac_s(tmp_path, monkeypatch):
    _broken_frida(tmp_path, monkeypatch)
    found = decrypt_ready._check_frida(UDID)
    assert not found.ok and "can't import frida" in found.detail
    assert found.fix is not None and _pip(tmp_path) in found.fix and "Dopamine" not in found.fix


def test_a_probe_failing_on_the_device_still_points_at_the_phone(tmp_path, monkeypatch):
    """The other side of it: frida imported (its version is in the reply)."""
    answers = {**ANSWERS, "processes": {"ok": False, "frida": "16.7.19", "error": "unable to connect"}}
    _dump_venv(tmp_path, monkeypatch, answers)
    found = decrypt_ready._check_frida(UDID)
    assert not found.ok and found.fix is None
    # Said plainly; frida's words are kept for Terminal's report (`Check.debug`).
    assert found.detail == "frida-server isn't running on the device"
    assert found.said == "unable to connect"


# ------------------------- Graft's own probe failing is this Mac's, not the phone's


@pytest.mark.parametrize("how", ["no answer", "timed out"])
def test_a_probe_that_fails_here_leaves_bagbak_to_try(tmp_path, monkeypatch, how):
    """frida-ios-dump's Python that can't load its frida (dyld), or doesn't
    answer in time, says nothing about the phone: bagbak brings its own frida
    and stays usable, unverified, rather than refused with "open the Dopamine
    app"."""
    from graft_ipa.dump import flow

    _dump_venv(tmp_path, monkeypatch, ANSWERS)
    python = tmp_path / "frida-ios-dump" / ".venv" / "bin" / "python.py"
    if how == "no answer":
        python.write_text("import sys\nprint('dyld[4242]: Library not loaded: @rpath/libexample.dylib',"
                          " file=sys.stderr)\nsys.exit(1)\n")
    else:
        python.write_text("import time\ntime.sleep(5)\n")
        monkeypatch.setattr(frida_client, "QUESTION_TIMEOUT", 0.5)
    found = decrypt_ready._check_frida(UDID)
    assert not found.ok and found.this_mac and "not reachable" not in found.detail

    _fake_bagbak(tmp_path, monkeypatch)
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda udid: (True, "SSH-2.0-OpenSSH", None, None))
    monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "16.7.19")
    monkeypatch.setattr(decrypt_ready, "_check_frida", lambda _u: found)
    report = decrypt_ready.check(UDID)
    rows = {b.name: b for b in report.backends}
    assert rows[BAGBAK].usable and rows[BAGBAK].note == bagbak.FRIDA_SERVER_UNCHECKED
    assert "not reachable" not in (rows[FRIDA].reason or "")
    frida_row = next(c for c in report.checks if c.key == "frida")
    assert "Dopamine" not in (frida_row.fix or "")
    assert flow.plan(UDID) == [BAGBAK]
