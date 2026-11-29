"""The readiness check both backends share: what it says about each backend.

The SSH reasons the app branches on are pinned in test_decrypt_check_keys.py,
and the frida questions end to end in test_frida_via_dump_venv.py.
"""

from __future__ import annotations

import io
import json
from types import SimpleNamespace

import pytest

from graft_ipa import cli, decrypt_ready
from graft_ipa.dump.backends import bagbak, frida_ios_dump
from graft_ipa.dump.base import BAGBAK, FRIDA, BackendStatus, DeviceFacts
from graft_ipa.json_output import JsonEmitter


class TestKeyAuthAndBagbak:
    """A key authenticates frida-ios-dump, which takes `-K`. bagbak has none:
    `bagbak.env` sends SSH_PASSWORD and nothing else."""

    def _backends(self, monkeypatch, *, key_only):
        monkeypatch.setattr(bagbak, "installed", lambda: "/usr/bin/bagbak")
        monkeypatch.setattr(frida_ios_dump, "installed", lambda: "/x/dump.py")
        monkeypatch.setattr(bagbak, "logs_in_itself", lambda *_a: True)
        monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "16.6.6")
        return {
            b.name: b for b in decrypt_ready._backends(True, True, "16.6.6", key_only=key_only)
        }

    def test_bagbak_is_not_offered_to_a_key_only_device(self, monkeypatch):
        """Reporting it usable greenlit the Decrypt button for a dump that dies
        on an ssh2 auth error a minute later."""
        found = self._backends(monkeypatch, key_only=True)[BAGBAK]
        assert not found.usable
        assert "key auth" in (found.reason or "")

    def test_a_password_device_still_gets_bagbak(self, monkeypatch):
        assert self._backends(monkeypatch, key_only=False)[BAGBAK].usable


# --- each backend answers from the same facts --------------------------------------


class TestEachBackendSaysWhetherItCanRun:
    """The checks run once; each backend reads the same facts and says whether
    it can run (`status`). `_backends` asks them rather than deciding for them,
    so the rule for a backend lives beside the backend, once."""

    def _installed(self, monkeypatch, *, bagbak_major: int):
        monkeypatch.setattr(frida_ios_dump, "installed", lambda: "/x/.venv/bin/python")
        monkeypatch.setattr(bagbak, "installed", lambda: "/x/bagbak")
        monkeypatch.setattr(bagbak, "major", lambda: bagbak_major)
        monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "16.6.6")

    @pytest.mark.parametrize("frida_ok, ssh_ok, key_only", [
        (True, True, False), (True, False, False), (False, True, False), (True, True, True),
    ])
    def test_the_list_is_each_backend_s_own_answer(self, monkeypatch, frida_ok, ssh_ok, key_only):
        self._installed(monkeypatch, bagbak_major=4)
        facts = DeviceFacts(frida_ok=frida_ok, frida_unchecked=False, ssh_ok=ssh_ok,
                            key_only=key_only, server_version="16.6.6")
        assert decrypt_ready._backends(frida_ok, ssh_ok, "16.6.6", key_only=key_only) == [
            frida_ios_dump.status(facts), bagbak.status(facts),
        ]

    def test_frida_ios_dump_needs_frida_and_ssh(self, monkeypatch):
        self._installed(monkeypatch, bagbak_major=4)
        ok = DeviceFacts(True, False, True, False, "16.6.6")
        assert frida_ios_dump.status(ok).usable
        assert not frida_ios_dump.status(DeviceFacts(True, False, False, False, None)).usable
        assert not frida_ios_dump.status(DeviceFacts(False, False, True, False, None)).usable

    def test_bagbak_5_needs_ssh_for_graft_s_copy_of_the_app(self, monkeypatch):
        """5.x is run for the main app alone, and Graft copies the rest over SSH:
        with no SSH it can't dump, and Graft's check is that copy's own answer."""
        self._installed(monkeypatch, bagbak_major=5)
        monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "17.0.2")
        found = bagbak.status(DeviceFacts(True, False, False, False, "17.0.2"))
        assert not found.usable and found.certain and "SSH" in (found.reason or "")

    def test_bagbak_5_is_fine_with_a_key(self, monkeypatch):
        """Graft's copy logs in with the key (`tunnel.over_ssh`); only 4.x needs
        a password in its environment."""
        self._installed(monkeypatch, bagbak_major=5)
        monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "17.0.2")
        assert bagbak.status(DeviceFacts(True, False, True, True, "17.0.2")).usable

    def test_bagbak_s_frida_must_match_the_phone_s_major(self, monkeypatch):
        self._installed(monkeypatch, bagbak_major=5)
        monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "17.0.2")
        found = bagbak.status(DeviceFacts(True, False, True, False, "16.6.6", frida_major=16))
        assert not found.usable and bagbak.INSTALL in (found.reason or "")


# --- the one-line summary ---------------------------------------------------------------


def _readiness(checks, backends) -> decrypt_ready.Readiness:
    return decrypt_ready.Readiness(device="U", device_name=None, checks=checks, backends=backends)


def _check(key, label, ok, detail, fix=None, blocking=True, short_fix=None):
    return decrypt_ready.Check(key=key, label=label, ok=ok, detail=detail, fix=fix,
                               blocking=blocking, short_fix=short_fix)


FRIDA_OK = _check("frida", "frida reachable", True, "reachable, 113 processes")
SSH_OK = _check("ssh", "SSH login", True, "SSH-2.0-OpenSSH_9.6, authenticated as root")


class TestTheSummary:
    """One line for the card: "Ready", or what's in the way and a short fix.
    The long fixes (a setup command, a pip command) stay in `checks[]`."""

    def test_ready_when_any_backend_can_run(self):
        report = _readiness(
            [FRIDA_OK, SSH_OK, _check("foreground", "App on screen", False, "nothing on screen",
                                      fix="nothing to fix", blocking=False)],
            [BackendStatus(FRIDA, True), BackendStatus(BAGBAK, False, "bagbak is not installed")],
        )
        # Nothing on screen is no obstacle: the dump launches the app itself.
        assert report.summary == "Ready"

    def test_the_first_blocking_check_its_detail_and_its_short_fix(self):
        rejected = _check("ssh", "SSH login", False, "SSH-2.0-OpenSSH_9.6, but the login was rejected",
                          fix="set the device's root password again: Set root password… on the "
                              "device's Decrypt card, or from Terminal `graft --set-ssh-password`",
                          short_fix="set the root password again")
        report = _readiness([FRIDA_OK, rejected], [BackendStatus(FRIDA, False, "it pulls the app over SSH")])
        assert report.summary == (
            "SSH-2.0-OpenSSH_9.6, but the login was rejected — "
            "set the root password again"
        )

    def test_checks_are_read_in_order(self):
        report = _readiness(
            [_check("frida", "frida reachable", False, "the frida module is needed to check the jailbreak",
                    fix="git clone …"),
             _check("ssh", "SSH login", False, "no SSH server answered on the device", fix="install OpenSSH")],
            [],
        )
        assert report.summary.startswith("the frida module is needed")

    def test_a_check_with_no_fix_says_what_is_wrong(self):
        report = _readiness([_check("frida", "frida reachable", False, "frida-server is not reachable: x")], [])
        assert report.summary == "frida-server is not reachable: x"

    def test_every_check_passing_with_no_backend_names_the_first_backend(self):
        report = _readiness(
            [FRIDA_OK, SSH_OK],
            [BackendStatus(FRIDA, False, "frida-ios-dump is not set up"),
             BackendStatus(BAGBAK, False, "bagbak is not installed")],
        )
        assert report.summary == "No dump tool can run here — frida-ios-dump is not set up"

    def test_a_long_detail_gives_way_to_the_fix(self):
        long = _check("frida", "frida reachable", False, "x" * 400, fix="restart the jailbreak")
        summary = _readiness([long], []).summary
        assert len(summary) <= decrypt_ready.SUMMARY_MAX
        assert summary.endswith("… — restart the jailbreak")


#: Every state the summary has to fit, through the real check: each failure
#: each check can report, as the probes would answer.
_STATES = {
    "frida-ios-dump not set up, bagbak missing": dict(),
    "frida-ios-dump's frida won't import": dict(frida=decrypt_ready.FridaCheck(
        False, "the frida module is needed to check the jailbreak, and frida-ios-dump's "
        "virtualenv can't import frida: No module named 'frida._frida'",
        fix="reinstall it there: `/x/.venv/bin/pip install 'frida==16.*'` (the phone is fine), or "
        + "git clone https://example.invalid/frida-ios-dump /x && " * 6)),
    "frida majors differ, the phone's unread": dict(frida=decrypt_ready.FridaCheck(
        False, "frida-server's major version differs from ours (we have 16.7.19)",
        refused_ours="16.7.19")),
    "frida-server down": dict(frida=decrypt_ready.FridaCheck(
        False, "frida-server is not reachable: " + "unable to connect " * 6)),
    "the device doesn't trust this Mac": dict(frida=decrypt_ready.FridaCheck(
        False, "frida-server is not reachable: unexpected response: InvalidHostID")),
    "no SSH server": dict(ssh=(False, "no SSH server answered on the device", "x" * 200, "no_server")),
    "login rejected": dict(ssh=(False, "SSH-2.0-OpenSSH_9.6, but the login was rejected", "x" * 200,
                                "login_rejected")),
    "ready": dict(frida=decrypt_ready.FridaCheck(True, "reachable, 113 processes",
                                                 server_version="16.6.6"), bagbak=True),
}


@pytest.mark.parametrize("state", list(_STATES), ids=list(_STATES))
def test_the_summary_fits_a_card_line_in_every_state(monkeypatch, tmp_path, state):
    from graft_ipa.dump import frida_client, frida_venv

    found = _STATES[state]
    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "no-frida-ios-dump")
    if "frida" in found:
        monkeypatch.setattr(decrypt_ready, "_check_frida", lambda _u: found["frida"])
    monkeypatch.setattr(decrypt_ready, "_check_ssh",
                        lambda _u: found.get("ssh", (True, "SSH-2.0", None, None)))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(frida_client, "ssh_read", lambda _u: frida_client.SSHRead())
    monkeypatch.setattr(bagbak, "installed", lambda: "/x/bagbak" if found.get("bagbak") else None)
    monkeypatch.setattr(bagbak, "major", lambda: 5)
    monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: None)
    summary = decrypt_ready.check("U").summary
    assert len(summary) <= decrypt_ready.SUMMARY_MAX, (len(summary), summary)
    assert "\n" not in summary and not summary.startswith(("frida reachable", "SSH login"))


def test_a_device_that_no_longer_trusts_this_mac_is_told_to_trust_it(monkeypatch, tmp_path):
    """frida 16's words on a real iPhone that had stopped trusting this Mac
    (2026-11-28). The jailbreak was fine; "open the Dopamine app" was not the
    fix, re-trusting was."""
    from graft_ipa.dump import frida_client, frida_venv

    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "no-frida-ios-dump")
    monkeypatch.setattr(decrypt_ready, "_check_frida", lambda _u: decrypt_ready.FridaCheck(
        False, "frida-server is not reachable: unexpected response: InvalidHostID"))
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (True, "SSH-2.0", None, None))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(frida_client, "ssh_read", lambda _u: frida_client.SSHRead())
    monkeypatch.setattr(bagbak, "installed", lambda: None)

    report = decrypt_ready.check("U")
    (frida,) = [c for c in report.checks if c.key == "frida"]
    assert "tap Trust" in frida.fix and "Dopamine" not in frida.fix
    assert "Dopamine" not in report.summary


# --- the event -------------------------------------------------------------------------------

#: Every field `decrypt-check` carried before the summary, which must not move,
#: and the two 2.4 added.
EVENT_FIELDS = {
    "type", "device", "device_name", "ready", "can_dump_from_list", "recommended_backend",
    "frontmost_bundle_id", "frontmost_name", "checks", "backends",
    "jailbreak_type", "frida_server_setup",
}


def _event(monkeypatch, report) -> dict:
    monkeypatch.setattr(decrypt_ready, "check", lambda _udid, _name=None: report)
    monkeypatch.setattr("graft_ipa.devices.list_devices",
                        lambda: SimpleNamespace(devices=[SimpleNamespace(udid="U", name="Example Phone")]))
    out = io.StringIO()
    cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device=None,
                          emitter=JsonEmitter(stream=out))
    return json.loads(out.getvalue().splitlines()[-1])


def test_the_event_adds_the_summary_and_keeps_every_field(monkeypatch):
    rejected = _check("ssh", "SSH login", False, "the login was rejected", fix="store the password")
    event = _event(monkeypatch, _readiness([FRIDA_OK, rejected],
                                           [BackendStatus(FRIDA, False, "it pulls the app over SSH")]))
    assert set(event) == EVENT_FIELDS | {"summary"}
    assert event["summary"] == "the login was rejected — store the password"
    assert set(event["checks"][0]) == {"key", "label", "ok", "detail", "fix", "blocking", "reason"}
    assert set(event["backends"][0]) == {"name", "usable", "reason", "note", "proven"}


def test_the_event_carries_the_setup_steps(monkeypatch):
    from graft_ipa.dump import compat

    report = decrypt_ready.Readiness(device="U", device_name=None)
    report.jailbreak_type = "rootful"
    report.frida_server_setup = compat.frida_server_setup("rootful", "U")
    event = _event(monkeypatch, report)
    setup = event["frida_server_setup"]
    assert event["jailbreak_type"] == "rootful"
    assert setup["deb"] == "frida_16.6.6_iphoneos-arm.deb" and setup["tested"] is False
    assert setup["sha256"].startswith("e0a58b8b") and setup["steps"][0].startswith("curl -fLO")


def test_the_terminal_ends_with_the_summary(monkeypatch, capsys):
    rejected = _check("ssh", "SSH login", False, "the login was rejected", fix="store the password")
    monkeypatch.setattr(decrypt_ready, "check",
                        lambda _udid, _name=None: _readiness([FRIDA_OK, rejected], []))
    monkeypatch.setattr("graft_ipa.devices.list_devices", lambda: SimpleNamespace(devices=[]))
    cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device=None, emitter=None)
    assert "not ready — the login was rejected — store the password" in " ".join(
        capsys.readouterr().out.split())


@pytest.mark.parametrize("kind", ["rootless", "rootful"])
def test_the_terminal_prints_the_steps_and_says_graft_doesn_t_run_them(monkeypatch, capsys, kind):
    """Each step whole on a line of its own, to copy, under a heading that
    says they're the person's to run."""
    from graft_ipa.dump import compat

    report = _readiness([FRIDA_OK, SSH_OK], [BackendStatus(FRIDA, True)])
    report.jailbreak_type = kind
    report.frida_server_setup = compat.frida_server_setup(kind, "UDID-1")
    monkeypatch.setattr(decrypt_ready, "check", lambda _udid, _name=None: report)
    monkeypatch.setattr("graft_ipa.devices.list_devices", lambda: SimpleNamespace(devices=[]))
    cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device=None, emitter=None)
    lines = [line.strip() for line in capsys.readouterr().out.splitlines()]
    heading = next(i for i, line in enumerate(lines) if "frida-server 16.6.6" in line)
    assert "Graft doesn't run them" in lines[heading]
    found = [lines.index(step) for step in report.frida_server_setup.steps]
    assert found == sorted(found) and found[0] > heading
    assert ("untested" in " ".join(lines)) is (kind == "rootful")


def test_the_terminal_prints_no_steps_when_there_are_none(monkeypatch, capsys):
    monkeypatch.setattr(decrypt_ready, "check",
                        lambda _udid, _name=None: _readiness([FRIDA_OK, SSH_OK], []))
    monkeypatch.setattr("graft_ipa.devices.list_devices", lambda: SimpleNamespace(devices=[]))
    cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device=None, emitter=None)
    assert "frida-server 16.6.6" not in capsys.readouterr().out


# --- the jailbreak type and the steps to the proven frida-server -------------------------------


@pytest.mark.parametrize("path, kind", [
    ("/private/preboot/ABC/dopamine-XYZ/procursus/usr/sbin/frida-server", "rootless"),
    ("/var/jb/usr/sbin/frida-server", "rootless"),
    ("/usr/sbin/frida-server", "rootful"),
    ("/somewhere/else/frida-server", None),
    (None, None),
])
def test_the_jailbreak_type_is_read_from_frida_server_s_path(path, kind):
    assert decrypt_ready.jailbreak_type_of(path) == kind


def test_the_check_carries_the_jailbreak_type_and_the_setup_steps(monkeypatch, tmp_path):
    from graft_ipa.dump import frida_client, frida_venv

    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "none")
    monkeypatch.setattr(decrypt_ready, "_check_frida", lambda _u: decrypt_ready.FridaCheck(
        True, "reachable", server_version="17.28.1"))
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (True, "SSH-2.0", None, None))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(frida_client, "server_path", lambda _u: "/var/jb/usr/sbin/frida-server")
    report = decrypt_ready.check("U")
    assert report.jailbreak_type == "rootless"
    assert report.frida_server_setup is not None and report.frida_server_setup.deb.tested


def test_no_setup_steps_when_the_proven_frida_server_runs(monkeypatch, tmp_path):
    from graft_ipa.dump import frida_client, frida_venv

    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "none")
    monkeypatch.setattr(decrypt_ready, "_check_frida", lambda _u: decrypt_ready.FridaCheck(
        True, "reachable", server_version="16.6.6"))
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (True, "SSH-2.0", None, None))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(frida_client, "server_path", lambda _u: "/var/jb/usr/sbin/frida-server")
    assert decrypt_ready.check("U").frida_server_setup is None


def _logins(monkeypatch, answers: dict) -> list:
    """`tunnel.over_ssh` as a login that worked, answering each command from
    `answers`; the list it returns grows by one per login."""
    from graft_ipa.dump import tunnel

    logins: list = []

    class Client:
        def exec_command(self, command, timeout=None):
            return None, io.BytesIO(answers.get(command, "").encode()), io.BytesIO()

    def over_ssh(udid, work, *, key=None, failed=None):
        logins.append(udid)
        return work(Client())

    monkeypatch.setattr(tunnel, "over_ssh", over_ssh)
    return logins


def _without_frida_s_path(monkeypatch, tmp_path, frida):
    from graft_ipa.dump import frida_client, frida_venv

    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "none")
    monkeypatch.setattr(decrypt_ready, "_check_frida", lambda _u: frida)
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (True, "SSH-2.0", None, None))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)

    def no_frida(_u):
        raise AssertionError("frida-server's path was asked of a frida that didn't answer")

    monkeypatch.setattr(frida_client, "server_path", no_frida)


@pytest.mark.parametrize("frida", [
    decrypt_ready.FridaCheck(False, "frida-server's major version differs from ours (we have 16.7.19)",
                             refused_ours="16.7.19"),
    decrypt_ready.FridaCheck(False, "frida-server is not reachable: unable to connect"),
], ids=["frida-server 17", "no frida-server"])
def test_when_frida_can_t_say_the_jailbreak_type_comes_over_the_ssh_login(monkeypatch, tmp_path, frida):
    """The cases that need the steps are the ones frida can't name a path
    for (the owner's decision, 2026-11-28): the type is read in the same login
    as frida-server's version, and the steps follow from it."""
    from graft_ipa.dump import frida_client

    _without_frida_s_path(monkeypatch, tmp_path, frida)
    logins = _logins(monkeypatch, {"frida-server --version 2>/dev/null": "17.28.1",
                                   frida_client.JAILBREAK_TYPE_COMMAND: "rootful\n"})
    report = decrypt_ready.check("U")
    assert report.jailbreak_type == "rootful" and logins == ["U"]
    assert report.frida_server_setup.deb.filename == "frida_16.6.6_iphoneos-arm.deb"


def test_with_nothing_entered_no_login_is_tried_and_no_steps_are_offered(monkeypatch, tmp_path):
    """No key, no password: the type stays unknown, so no deb can be picked;
    the sheet asks for the root password first, and a recheck fills it in."""
    from graft_ipa.dump import tunnel

    _without_frida_s_path(monkeypatch, tmp_path, decrypt_ready.FridaCheck(
        False, "frida-server is not reachable: unable to connect"))
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
    monkeypatch.setattr("graft_ipa.keychain.read_ssh_password", lambda _udid: None)

    def no_login(*_a, **_k):
        raise AssertionError("a login was tried with nothing entered")

    monkeypatch.setattr(tunnel, "with_tunnel", no_login)
    monkeypatch.setattr(tunnel, "import_paramiko", no_login)
    report = decrypt_ready.check("U")
    assert report.jailbreak_type is None and report.frida_server_setup is None


@pytest.mark.parametrize("path, kind", [
    ("/somewhere/else/frida-server", "rootful"),
    ("/var/jb/usr/sbin/frida-server", "rootless"),
], ids=["a path naming neither", "frida-server's path first"])
def test_with_frida_the_path_decides_and_the_ssh_login_fills_in(monkeypatch, tmp_path, path, kind):
    from graft_ipa.dump import frida_client, frida_venv

    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "none")
    monkeypatch.setattr(decrypt_ready, "_check_frida", lambda _u: decrypt_ready.FridaCheck(
        True, "reachable", server_version="17.28.1", jailbreak_type="rootful"))
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (True, "SSH-2.0", None, None))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(frida_client, "server_path", lambda _u: path)
    assert decrypt_ready.check("U").jailbreak_type == kind


#: (what frida said, frida-server's version over SSH) -> whether the steps are
#: offered, on a device whose jailbreak type is known (rootless, over SSH).
_REACHED = decrypt_ready.FridaCheck(True, "reachable, 113 processes")
_SILENT = decrypt_ready.FridaCheck(False, "frida-server is not reachable: unable to connect")
_REFUSED = decrypt_ready.FridaCheck(
    False, "frida-server's major version differs from ours (we have 16.7.19)", refused_ours="16.7.19")
_THIS_MAC = decrypt_ready.FridaCheck(False, "the frida module is needed to check the jailbreak",
                                     this_mac=True)
_OFFERED = {
    "frida answered, 17.28.1": (_REACHED, "17.28.1", True),
    "frida answered, 16.6.6": (_REACHED, "16.6.6", False),
    # The reported case: a 16.6.6 device with no stored password was told to
    # reinstall, because None isn't "16.6.6".
    "frida answered, version unknown": (_REACHED, None, False),
    "frida-server refused ours, 17.28.1": (_REFUSED, "17.28.1", True),
    "frida-server refused ours, version unknown": (_REFUSED, None, False),
    "no frida-server answered, none installed": (_SILENT, None, True),
    "no frida-server answered, 17.28.1": (_SILENT, "17.28.1", True),
    # Installed and stopped: the frida check's own fix restarts it.
    "no frida-server answered, 16.6.6": (_SILENT, "16.6.6", False),
    "this Mac couldn't ask frida, version unknown": (_THIS_MAC, None, False),
}


@pytest.mark.parametrize("state", list(_OFFERED), ids=list(_OFFERED))
def test_the_steps_are_offered_only_when_frida_server_isn_t_known_to_be_16_6_6(
        monkeypatch, tmp_path, state):
    """The version decides when it's known; unknown, only a frida-server that
    didn't answer at all is one to install. Never when frida answered and only
    the exact version is unknown."""
    import dataclasses

    from graft_ipa.dump import frida_client, frida_venv

    frida, version, offered = _OFFERED[state]
    if frida.ok:
        frida = dataclasses.replace(frida, server_version=version, jailbreak_type="rootless")
    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "none")
    monkeypatch.setattr(decrypt_ready, "_check_frida", lambda _u: frida)
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (True, "SSH-2.0", None, None))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(frida_client, "server_path", lambda _u: None)
    monkeypatch.setattr(frida_client, "ssh_read", lambda _u: frida_client.SSHRead(version, "rootless"))
    report = decrypt_ready.check("U")
    assert report.jailbreak_type == "rootless"
    assert (report.frida_server_setup is not None) is offered


# --- frida-server not running -------------------------------------------------------------------

#: frida 16's fallback when nothing answers for frida-server on a device:
#: it tries the developer-disk-image route instead. What an end-to-end test
#: showed, cut off, after frida-server was stopped on the device (2026-11-29).
FRIDA_FALLBACK = ("this feature requires an iOS Developer Disk Image to be mounted; run Xcode "
                  "briefly or use ideviceimagemounter to mount one manually")


def _frida_says(monkeypatch, tmp_path, text: str) -> None:
    """The real `_check_frida`, with frida's question to the device failing
    with `text`; SSH fine (the jailbreak's OpenSSH answers), no backend set up."""
    from graft_ipa.dump import frida_client, frida_venv

    class Device:
        def enumerate_processes(self):
            raise RuntimeError(text)

    monkeypatch.setattr(frida_venv, "FIXED_HOME", tmp_path / "no-frida-ios-dump")
    monkeypatch.setattr(frida_client, "import_frida", lambda _why: SimpleNamespace())
    monkeypatch.setattr(frida_client, "frida_device", lambda _frida, _udid: Device())
    monkeypatch.setattr(frida_client, "ssh_read", lambda _u: frida_client.SSHRead())
    monkeypatch.setattr(decrypt_ready, "_check_ssh",
                        lambda _u: (True, "SSH-2.0-OpenSSH_9.6, authenticated as root", None, None))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(bagbak, "installed", lambda: None)


def _app_text(report) -> str:
    """Everything the app shows of the frida check: its row, and the card line."""
    (frida,) = [c for c in report.checks if c.key == "frida"]
    return " ".join([frida.detail, frida.fix or "", report.summary])


def test_frida_server_not_running_is_said_plainly_without_frida_s_words(monkeypatch, tmp_path):
    """frida's fallback text ("this feature requires an iOS Developer Disk
    Image to be…", cut off) was the card's whole explanation."""
    _frida_says(monkeypatch, tmp_path, FRIDA_FALLBACK)
    report = decrypt_ready.check("U")
    (frida,) = [c for c in report.checks if c.key == "frida"]

    assert frida.detail == "frida-server isn't running on the device"
    assert "Developer Disk Image" not in _app_text(report)
    assert report.summary.startswith("frida-server isn't running on the device — ")
    assert "…" not in report.summary and len(report.summary) <= decrypt_ready.SUMMARY_MAX


def test_the_fix_covers_a_restarted_device_and_frida_server_alone_stopping(monkeypatch, tmp_path):
    """Graft can't tell which jailbreak a device has (only rootless or
    rootful), so no one jailbreak's app is the fix: a device that restarted
    needs jailbreaking again, and frida-server alone stopped needs restarting.
    Both, in the row's fix and in the card line, naming no flag."""
    _frida_says(monkeypatch, tmp_path, FRIDA_FALLBACK)
    report = decrypt_ready.check("U")
    (frida,) = [c for c in report.checks if c.key == "frida"]

    for said in (frida.fix, report.summary):
        assert "restart" in said and "jailbreak" in said, said
        assert "restart frida-server" in said, said
        assert "userspace reboot" in said, said
        # A reinstall from a repo could move it off the tested 16.6.6, so it
        # is never the advice (the owner's decision, 2026-11-29).
        assert "reinstall it in" not in said, said
        assert "open the Dopamine app" not in said, said
        assert "--" not in said and "graft" not in said.lower(), said
    assert "Dopamine or palera1n" in frida.fix, "the jailbreak apps are examples, never the one"


def test_the_event_carries_none_of_frida_s_words_and_terminal_does(monkeypatch, tmp_path, capsys):
    """The app reads the event; frida's own words are for Terminal's report,
    where someone debugging wants them."""
    _frida_says(monkeypatch, tmp_path, FRIDA_FALLBACK)
    monkeypatch.setattr("graft_ipa.devices.list_devices", lambda: SimpleNamespace(devices=[]))
    out = io.StringIO()
    cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device=None,
                          emitter=JsonEmitter(stream=out))
    assert "Developer Disk Image" not in out.getvalue()

    cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device=None, emitter=None)
    terminal = " ".join(capsys.readouterr().out.split())
    assert "frida-server isn't running on the device" in terminal
    assert f"frida said: {FRIDA_FALLBACK}" in terminal


def test_a_device_that_no_longer_trusts_this_mac_is_not_said_to_have_no_frida_server(
    monkeypatch, tmp_path
):
    """frida's own words still decide: a device that stopped trusting this
    Mac fails here too, with frida-server running."""
    _frida_says(monkeypatch, tmp_path, "unexpected response: InvalidHostID")
    report = decrypt_ready.check("U")
    (frida,) = [c for c in report.checks if c.key == "frida"]

    assert "isn't running" not in frida.detail and "doesn't trust this Mac" in frida.detail
    assert "tap Trust" in frida.fix
