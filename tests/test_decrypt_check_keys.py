"""The `--decrypt-check` key and reasons the Mac app branches on.

The device pane's decrypt card collapses to one line on a phone that cannot be
dumped, and decides that from the check whose `key` is
`CLIContract.DecryptCheck.ssh` — and, since the SSH check fails for fixable
reasons too, from that check's `reason`: only `SSH_NO_SERVER` collapses.
Renaming either here would leave the card wrong with no Swift test able to
notice, so both are pinned from this side against the Swift literals.
"""

from __future__ import annotations

import io
import json
import re
from types import SimpleNamespace
from unittest import mock

import pytest

from graft_ipa import cli, decrypt_ready
from graft_ipa.json_output import JsonEmitter
from tests.cli_ast import contract_swift_source

UDID = "00008030-0000000000000003"


def _swift_check_key(name: str) -> str:
    match = re.search(
        r"enum DecryptCheck \{.*?static let " + name + r" = \"([^\"\\]*)\"",
        contract_swift_source(),
        re.S,
    )
    assert match, f"CLIContract.DecryptCheck.{name} is gone from CLIContract.swift"
    return match.group(1)


def _swift_ssh_key() -> str:
    return _swift_check_key("ssh")


def _swift_ssh_reason(name: str) -> str:
    match = re.search(
        r"enum SSHReason \{.*?static let " + name + r" = \"([^\"\\]*)\"",
        contract_swift_source(),
        re.S,
    )
    assert match, f"CLIContract.DecryptCheck.SSHReason.{name} is gone from CLIContract.swift"
    return match.group(1)


def _report(ssh: tuple[bool, str, str | None, str | None]) -> decrypt_ready.Readiness:
    with (
        mock.patch.object(decrypt_ready, "_check_frida",
                          return_value=decrypt_ready.FridaCheck(True, "reachable")),
        mock.patch.object(decrypt_ready, "_check_ssh", return_value=ssh),
        mock.patch.object(decrypt_ready, "_frontmost", return_value=None),
    ):
        return decrypt_ready.check(UDID)


def _ssh(report: decrypt_ready.Readiness) -> decrypt_ready.Check:
    found = [c for c in report.checks if c.key == _swift_ssh_key()]
    assert len(found) == 1, [c.key for c in report.checks]
    return found[0]


def test_the_ssh_check_carries_the_key_the_app_reads() -> None:
    report = _report((False, "no SSH server answered on the device", "fix", decrypt_ready.SSH_NO_SERVER))
    assert _ssh(report).ok is False
    assert report.ready is False, "the state the card collapses on"


def test_the_foreground_check_carries_the_key_the_app_reads() -> None:
    """"App on screen" is never a row of the app's Set up jailbreak dumping
    sheet (a dump opens the app itself), which it tells by this key."""
    report = _report((True, "SSH-2.0-OpenSSH_9.6, authenticated as root", None, None))
    found = [c for c in report.checks if c.key == _swift_check_key("foreground")]
    assert len(found) == 1, [c.key for c in report.checks]
    assert found[0].label == "App on screen"


def test_the_ssh_reasons_are_the_words_the_app_reads() -> None:
    assert decrypt_ready.SSH_NO_SERVER == _swift_ssh_reason("noServer")
    assert decrypt_ready.SSH_LOGIN_REJECTED == _swift_ssh_reason("loginRejected")
    assert decrypt_ready.SSH_KEY_REJECTED == _swift_ssh_reason("keyRejected")
    assert decrypt_ready.SSH_NO_PASSWORD == _swift_ssh_reason("noPassword")
    assert len({decrypt_ready.SSH_NO_SERVER,
                decrypt_ready.SSH_LOGIN_REJECTED, decrypt_ready.SSH_KEY_REJECTED,
                decrypt_ready.SSH_NO_PASSWORD}) == 4


def test_the_app_has_exactly_these_reasons() -> None:
    """From the Swift side too: a reason the CLI can no longer send (as
    `no_iproxy` can't, now that nothing on this Mac can be missing) is a case
    the app keeps for nothing."""
    block = re.search(r"enum SSHReason \{(.*?)\n        \}", contract_swift_source(), re.S)
    assert block, "CLIContract.DecryptCheck.SSHReason is gone from CLIContract.swift"
    swift = set(re.findall(r'static let \w+ = "([^"\\]*)"', block.group(1)))
    assert swift == {decrypt_ready.SSH_NO_SERVER, decrypt_ready.SSH_LOGIN_REJECTED,
                     decrypt_ready.SSH_KEY_REJECTED, decrypt_ready.SSH_NO_PASSWORD}


# --- `_check_ssh` names each outcome ---------------------------------------


def test_nothing_on_this_mac_can_be_missing(monkeypatch: pytest.MonkeyPatch) -> None:
    """No tool on PATH decides anything: with none at all, the check still
    asks the device (here, a device that answered)."""
    monkeypatch.setenv("PATH", "")
    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _udid: "SSH-2.0-OpenSSH_9.6")
    monkeypatch.setenv("GRAFT_SSH_PASS", "entered-by-the-owner")
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    monkeypatch.setattr(decrypt_ready, "_ssh_auth", lambda _udid: True)
    assert decrypt_ready._check_ssh(UDID)[0] is True


def test_silence_on_port_22_is_no_server(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _udid: None)
    ok, _detail, _fix, reason = decrypt_ready._check_ssh(UDID)
    assert (ok, reason) == (False, decrypt_ready.SSH_NO_SERVER)


def test_a_refused_password_is_login_rejected(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _udid: "SSH-2.0-OpenSSH_9.6")
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    monkeypatch.setenv("GRAFT_SSH_PASS", "entered-by-the-owner")
    monkeypatch.setattr(decrypt_ready, "_ssh_auth", lambda _udid: False)
    ok, _detail, fix, reason = decrypt_ready._check_ssh(UDID)
    assert (ok, reason) == (False, decrypt_ready.SSH_LOGIN_REJECTED)
    # Where the password is set now: the card's button, which the app shows;
    # the CLI's own output names its flag and variable (`cli_fix`). The
    # Devices pane it named is gone.
    assert fix == decrypt_ready.LOGIN_REJECTED_FIX and "Set root password…" in fix
    assert fix == ("set the device's root password again with Set root password… in Dump an "
                   "app on the device's page")
    assert "--set-ssh-password" not in fix and "GRAFT_SSH_PASS" not in fix
    cli_fix = decrypt_ready.LOGIN_REJECTED_CLI_FIX
    assert "--set-ssh-password" in cli_fix and "GRAFT_SSH_PASS" in cli_fix
    assert cli_fix.endswith("Set root password… in Dump an app on the device's page in Graft")
    assert "Decrypt card" not in fix + cli_fix
    assert "Devices pane" not in fix and "row" not in fix


@pytest.mark.parametrize("auth", [True, None])
def test_a_passing_ssh_check_has_no_reason(monkeypatch: pytest.MonkeyPatch, auth: bool | None) -> None:
    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _udid: "SSH-2.0-OpenSSH_9.6")
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    monkeypatch.setenv("GRAFT_SSH_PASS", "entered-by-the-owner")
    monkeypatch.setattr(decrypt_ready, "_ssh_auth", lambda _udid: auth)
    ok, _detail, fix, reason = decrypt_ready._check_ssh(UDID)
    assert (ok, fix, reason) == (True, None, None)


# --- `check` keeps the right fix for each ------------------------------------


def test_no_server_gets_plain_advice_an_app_user_can_follow(monkeypatch: pytest.MonkeyPatch) -> None:
    """Not "pass --device", which means nothing in the app, on the SSH check
    or on the frida check that shares its fix; the summary's short fix still
    says the device may have no jailbreak at all."""
    from graft_ipa.dump import frida_client

    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _udid: None)
    monkeypatch.setattr(decrypt_ready, "_check_frida", lambda _udid: decrypt_ready.FridaCheck(
        False, "frida-server is not reachable: unable to connect"))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _udid: None)
    monkeypatch.setattr(frida_client, "ssh_read", lambda _udid: frida_client.SSHRead())
    report = decrypt_ready.check(UDID)
    ssh = _ssh(report)
    frida = next(c for c in report.checks if c.key == "frida")
    assert ssh.reason == decrypt_ready.SSH_NO_SERVER
    for fix in (ssh.fix, frida.fix):
        assert fix is not None and fix.startswith(
            "Install OpenSSH from Sileo or Zebra on the jailbroken device, then check again"), fix
        assert "--device" not in fix
    assert "no jailbreak" in ssh.short_fix


def test_silence_on_port_22_says_the_same_from_the_ssh_check_itself(monkeypatch) -> None:
    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _udid: None)
    fix = decrypt_ready._check_ssh(UDID)[2]
    assert fix is not None and fix.startswith("Install OpenSSH from Sileo or Zebra")
    assert "--device" not in fix


def test_a_rejected_login_keeps_its_password_fix() -> None:
    """A jailbroken phone with the wrong stored password: telling its owner the
    phone may have no jailbreak sends them away from the one fix that works."""
    fix = "set the device's root password with `graft --set-ssh-password`"
    ssh = _ssh(_report((False, "SSH-2.0-OpenSSH_9.6, but the login was rejected", fix,
                        decrypt_ready.SSH_LOGIN_REJECTED)))
    assert (ssh.reason, ssh.fix) == (decrypt_ready.SSH_LOGIN_REJECTED, fix)


def test_a_rejected_logins_summary_says_what_to_do_in_plain_words(monkeypatch: pytest.MonkeyPatch) -> None:
    """The card's summary line is the app's, where a command means nothing:
    it says to set the root password again, and Set root password… sits under
    it. The CLI's own output still says how from Terminal (`cli_fix`)."""
    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _udid: "SSH-2.0-OpenSSH_9.6")
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    monkeypatch.setenv("GRAFT_SSH_PASS", "entered-by-the-owner")
    monkeypatch.setattr(decrypt_ready, "_ssh_auth", lambda _udid: False)
    report = _report(decrypt_ready._check_ssh(UDID))

    assert _ssh(report).short_fix == "set the root password again"
    assert report.summary == "SSH-2.0-OpenSSH_9.6, but the login was rejected — set the root password again"
    assert "graft" not in report.summary and "--" not in report.summary
    assert "`graft --set-ssh-password`" in (_ssh(report).cli_fix or "")
    assert "--set-ssh-password" not in (_ssh(report).fix or "")


def test_only_the_ssh_check_carries_a_reason() -> None:
    report = _report((False, "SSH-2.0-OpenSSH_9.6, but the login was rejected", "fix",
                      decrypt_ready.SSH_LOGIN_REJECTED))
    assert {c.key: c.reason for c in report.checks if c.key != "ssh"} == {
        "frida": None, "foreground": None,
    }


# --- the event the app decodes ----------------------------------------------


def test_the_event_reports_each_checks_reason(monkeypatch: pytest.MonkeyPatch) -> None:
    report = _report((False, "SSH-2.0-OpenSSH_9.6, but the login was rejected", "fix",
                      decrypt_ready.SSH_LOGIN_REJECTED))
    monkeypatch.setattr(decrypt_ready, "check", lambda _udid, _name=None: report)
    monkeypatch.setattr(
        "graft_ipa.devices.list_devices",
        lambda: SimpleNamespace(devices=[SimpleNamespace(udid=UDID, name="Example Phone")]),
    )
    out = io.StringIO()
    cli._do_decrypt_check(
        SimpleNamespace(default_device_udid=UDID), device=None, emitter=JsonEmitter(stream=out)
    )
    event = json.loads(out.getvalue().splitlines()[-1])
    assert event["type"] == "decrypt-check"
    reasons = {c["key"]: c["reason"] for c in event["checks"]}
    assert reasons["ssh"] == decrypt_ready.SSH_LOGIN_REJECTED
    assert reasons["frida"] is None and "reason" in event["checks"][0]


def test_with_no_password_entered_the_check_says_so_and_logs_in_with_nothing(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """The owner's decision, 2026-11-28: "it shouldn't ever send a pass you didn't enter". OpenSSH
    answered and nothing was entered: no login is tried, and the check says
    what to do, which a backend that logs in then can't get past."""
    from graft_ipa.dump import tunnel

    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _udid: "SSH-2.0-OpenSSH_9.7")
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
    monkeypatch.setattr("graft_ipa.keychain.read_ssh_password", lambda _udid: None)

    def no_login(*_a, **_k):
        raise AssertionError("a login was tried with nothing entered")

    monkeypatch.setattr(decrypt_ready, "_ssh_auth", no_login)
    monkeypatch.setattr(tunnel, "with_tunnel", no_login)
    ok, detail, fix, reason = decrypt_ready._check_ssh(UDID)
    assert (ok, reason) == (False, decrypt_ready.SSH_NO_PASSWORD)
    assert "no root password is stored" in detail
    assert fix is not None and "Set root password…" in fix and "never tries" in fix
    assert "--set-ssh-password" not in fix, "the app shows it: the CLI's output names the flag"


def test_with_no_password_both_backends_say_so_and_the_summary_is_short(monkeypatch) -> None:
    """On a real iPhone (2026-11-28) the summary read "… — set the device's root
    password …" cut mid-sentence, and bagbak said SSH "couldn't be reached"."""
    from graft_ipa.dump.backends import bagbak, frida_ios_dump

    monkeypatch.setattr(decrypt_ready, "_check_frida",
                        lambda _u: decrypt_ready.FridaCheck(True, "reachable", server_version="16.6.6"))
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (
        False, "SSH-2.0-OpenSSH_9.7, but no root password is stored for it", "x" * 200,
        decrypt_ready.SSH_NO_PASSWORD))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(bagbak, "installed", lambda: "/x/bagbak")
    monkeypatch.setattr(bagbak, "major", lambda: 4)
    monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "16.7.19")
    monkeypatch.setattr(frida_ios_dump, "installed", lambda: "/x/dump.py")
    report = decrypt_ready.check(UDID)
    rows = {b.name: b for b in report.backends}
    assert all("no root password is stored" in (b.reason or "") for b in rows.values()), rows
    assert not report.summary.startswith("…")
    assert "set it, or add a key" in report.summary


@pytest.mark.parametrize("answer, ok, reason", [
    (True, True, None),
    (False, False, decrypt_ready.SSH_KEY_REJECTED),
])
def test_a_key_is_really_tried(monkeypatch, answer, ok, reason):
    from graft_ipa.dump import tunnel

    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _u: "SSH-2.0-OpenSSH_9.7")
    monkeypatch.setenv("GRAFT_SSH_KEY", "/keys/id_test")
    seen = {}

    def over_ssh(udid, work, *, key=None, failed=None):
        seen["key"] = key
        return answer

    monkeypatch.setattr(tunnel, "over_ssh", over_ssh)
    got_ok, detail, _fix, got_reason = decrypt_ready._check_ssh(UDID)
    assert (got_ok, got_reason) == (ok, reason) and seen["key"] == "/keys/id_test"
    assert "not verified" not in detail


def test_a_refused_key_is_not_told_to_store_a_password(monkeypatch):
    """A device set up for a key has no password to store: the card names the
    key, as the check's own fix does."""
    monkeypatch.setenv("GRAFT_SSH_KEY", "/keys/id_test")
    report = _report((False, "SSH-2.0-OpenSSH_9.7, but the key was refused",
                      "check GRAFT_SSH_KEY names the key", decrypt_ready.SSH_KEY_REJECTED))
    assert _ssh(report).reason == decrypt_ready.SSH_KEY_REJECTED
    assert "password" not in report.summary and "GRAFT_SSH_KEY" in report.summary


def test_a_refused_key_is_its_own_reason_not_a_refused_password(monkeypatch):
    """The app offers Set root password… for `login_rejected`; a refused key
    has no password to set, so it says `key_rejected` instead."""
    from graft_ipa.dump import tunnel

    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _u: "SSH-2.0-OpenSSH_9.7")
    monkeypatch.setenv("GRAFT_SSH_KEY", "/keys/id_test")
    monkeypatch.setattr(tunnel, "over_ssh", lambda *_a, **_k: False)
    ok, detail, fix, reason = decrypt_ready._check_ssh(UDID)
    assert (ok, reason) == (False, decrypt_ready.SSH_KEY_REJECTED)
    assert "key was refused" in detail
    assert fix is not None and "GRAFT_SSH_KEY" in fix and "password" not in fix


def test_a_refused_key_still_refuses_the_backends(monkeypatch):
    """Refused is refused, key or password: the backends that need the login
    hear it the same way."""
    seen = {}

    def backends(*_a, **kwargs):
        seen.update(kwargs)
        return []

    monkeypatch.setenv("GRAFT_SSH_KEY", "/keys/id_test")
    monkeypatch.setattr(decrypt_ready, "_backends", backends)
    _report((False, "SSH-2.0-OpenSSH_9.7, but the key was refused", "fix",
             decrypt_ready.SSH_KEY_REJECTED))
    assert seen["ssh_refused"] is True and seen["ssh_no_password"] is False


def test_a_key_graft_couldn_t_try_is_reachable_not_verified(monkeypatch):
    """`over_ssh` says None when it couldn't ask (no paramiko, no tunnel):
    not a refusal, so the check passes, and says the key wasn't verified."""
    from graft_ipa.dump import tunnel

    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _u: "SSH-2.0-OpenSSH_9.7")
    monkeypatch.setenv("GRAFT_SSH_KEY", "/keys/id_test")
    monkeypatch.setattr(tunnel, "over_ssh", lambda *_a, **_k: None)
    ok, detail, fix, reason = decrypt_ready._check_ssh(UDID)
    assert (ok, fix, reason) == (True, None, None)
    assert "not verified here" in detail and "GRAFT_SSH_KEY" in detail


# --- what the card and the setup sheet show names no flag (2.4) -------------
#
# The app shows each check's detail, fix and short fix, each backend's reason
# and note, and the summary, as the CLI words them. "App on screen" said
# "This only names what `--decrypt-frontmost` would pick", and two SSH fixes
# named `graft --set-ssh-password`: a flag means nothing on a page with a
# button. The CLI's own output keeps the command where it has no button
# (`Check.cli_fix`).


def _graft_flags() -> set[str]:
    import typer

    return {opt for param in typer.main.get_command(cli.app).params
            for opt in (*param.opts, *param.secondary_opts) if opt.startswith("--")}


def _shown(report: decrypt_ready.Readiness) -> list[str]:
    """Everything of `report` the Decrypt card or the setup sheet can show."""
    return ([s for c in report.checks for s in (c.detail, c.fix, c.short_fix) if s]
            + [s for b in report.backends for s in (b.reason, b.note) if s] + [report.summary])


def _flags_in(texts: list[str]) -> list[tuple[str, str]]:
    flags = _graft_flags()
    return [(flag, text) for text in texts for flag in flags
            if re.search(rf"(?<![\w-]){re.escape(flag)}(?![\w-])", text)]


def _with_tools(monkeypatch: pytest.MonkeyPatch) -> None:
    """Both backends installed, as Graft.app carries them."""
    from graft_ipa.dump.backends import bagbak, frida_ios_dump

    monkeypatch.setattr(bagbak, "installed", lambda: "/x/bagbak")
    monkeypatch.setattr(bagbak, "major", lambda: 4)
    monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "16.7.19")
    monkeypatch.setattr(frida_ios_dump, "installed", lambda: "/x/dump.py")


@pytest.mark.parametrize("frida_ok", [True, False])
def test_an_empty_screen_names_no_flag(monkeypatch: pytest.MonkeyPatch, frida_ok: bool) -> None:
    """Nothing on screen, and a dump can still run: the app opens the app
    itself, which the fix says, with no `--decrypt-frontmost`."""
    _with_tools(monkeypatch)
    report = _report((True, "SSH-2.0-OpenSSH_9.6, authenticated as root", None, None)) if frida_ok else None
    if not frida_ok:
        with (
            mock.patch.object(decrypt_ready, "_check_frida", return_value=decrypt_ready.FridaCheck(
                False, "Graft couldn't ask frida here: no answer", this_mac=True)),
            mock.patch.object(decrypt_ready, "_check_ssh",
                              return_value=(True, "SSH-2.0-OpenSSH_9.6, authenticated as root", None, None)),
            mock.patch.object(decrypt_ready, "_frontmost", return_value=None),
        ):
            report = decrypt_ready.check(UDID)
    assert report is not None and report.can_dump_from_list, "premise: a dump can run"
    front = next(c for c in report.checks if c.key == "foreground")
    assert front.fix == "nothing to fix: Graft opens the app itself when you dump it"
    assert _flags_in(_shown(report)) == []


@pytest.mark.parametrize("reason", [decrypt_ready.SSH_NO_PASSWORD, decrypt_ready.SSH_LOGIN_REJECTED])
def test_the_ssh_fixes_name_the_button_not_the_flag(monkeypatch: pytest.MonkeyPatch, reason: str) -> None:
    """No root password stored, or the stored one refused: the app's fix names
    Set root password…, and the CLI's own output names the command."""
    _with_tools(monkeypatch)
    monkeypatch.setattr(decrypt_ready, "_ssh_banner", lambda _udid: "SSH-2.0-OpenSSH_9.6")
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    if reason == decrypt_ready.SSH_NO_PASSWORD:
        monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
        monkeypatch.setattr("graft_ipa.keychain.read_ssh_password", lambda _udid: None)
    else:
        monkeypatch.setenv("GRAFT_SSH_PASS", "entered-by-the-owner")
        monkeypatch.setattr(decrypt_ready, "_ssh_auth", lambda _udid: False)
    with (
        mock.patch.object(decrypt_ready, "_check_frida",
                          return_value=decrypt_ready.FridaCheck(True, "reachable", server_version="16.6.6")),
        mock.patch.object(decrypt_ready, "_frontmost", return_value=None),
    ):
        report = decrypt_ready.check(UDID)
    ssh = _ssh(report)
    assert ssh.reason == reason, "premise"
    assert ssh.fix is not None and "Set root password…" in ssh.fix
    assert _flags_in(_shown(report)) == []
    assert "Terminal" not in ssh.fix and "GRAFT_SSH_PASS" not in ssh.fix

    monkeypatch.setattr(decrypt_ready, "check", lambda _udid, _name=None: report)
    monkeypatch.setattr("graft_ipa.devices.list_devices",
                        lambda: SimpleNamespace(devices=[SimpleNamespace(udid=UDID, name="Example Phone")]))
    from rich.console import Console

    out = io.StringIO()
    monkeypatch.setattr(cli, "console", Console(file=out, width=400))
    cli._do_decrypt_check(SimpleNamespace(default_device_udid=UDID), device=None, emitter=None)
    assert "graft --set-ssh-password" in out.getvalue(), out.getvalue()


# --- a failed dump says what to do in the app's words (2.4) -----------------
#
# The card shows a failed dump's `error:` and `hint:` as the CLI prints them,
# and the app always runs the dump with --json. So the hint names the button
# or the action there, and the terminal's own run, without --json, names the
# command (`DecryptError.cli_hint`).


@pytest.mark.parametrize("rule", __import__("graft_ipa.dump.diagnose", fromlist=["RULES"]).RULES,
                         ids=lambda r: r.key)
def test_a_failed_dump_names_no_flag(rule) -> None:
    from graft_ipa.dump import diagnose
    from tests.test_dump_diagnose import FACTS

    e = diagnose.error(rule.key, **FACTS)
    assert _flags_in([e.message, e.hint or ""]) == []


def test_a_device_frida_doesn_t_see_names_no_flag(monkeypatch: pytest.MonkeyPatch) -> None:
    """frida-ios-dump dumps the device picked, whatever else is plugged in
    (`frida_ios_dump.LAUNCHER`), so another one listed first refuses nothing.
    One frida can't see fails, in the app's words with no flag, and in
    Terminal's with the command."""
    from graft_ipa.dump import frida_client
    from graft_ipa.dump.backends import frida_ios_dump
    from graft_ipa.dump.base import DecryptError

    other = SimpleNamespace(type="usb", id="PLACEHOLDER-UDID-1", name="Example iPad")
    target = SimpleNamespace(type="usb", id="PLACEHOLDER-UDID-2", name="Example iPhone")
    listed = [other, target]
    monkeypatch.setattr(frida_client, "import_frida",
                        lambda _need: SimpleNamespace(enumerate_devices=lambda: listed))
    frida_ios_dump.refuse_unless_frida_sees(target.id)
    listed.remove(target)
    with pytest.raises(DecryptError) as e:
        frida_ios_dump.refuse_unless_frida_sees(target.id)
    assert _flags_in([e.value.message, e.value.hint or ""]) == []
    assert "--decrypt-check" in (e.value.cli_hint or "")
    shown = f"{e.value.message} {e.value.hint} {e.value.cli_hint}"
    assert "unplug" not in shown and "bagbak" not in shown


@pytest.mark.parametrize("key, command", [
    ("ssh-no-credential", "--set-ssh-password"),
    ("ssh-login-rejected", "--set-ssh-password"),
    ("bagbak-ssh-login-rejected", "--set-ssh-password"),
    ("pull-login-rejected", "--set-ssh-password"),
    ("extension-reaped", "--provide-ipa"),
    ("launch-died-once", "--decrypt-check"),
    ("frida-device-unseen", "--decrypt-check"),
])
@pytest.mark.parametrize("json_mode", [True, False])
def test_the_terminal_keeps_the_command(monkeypatch: pytest.MonkeyPatch, key: str, command: str,
                                        json_mode: bool) -> None:
    from graft_ipa.dump import diagnose
    from graft_ipa.dump import flow as dump_flow
    from graft_ipa.dump.base import DecryptError
    from tests.test_dump_diagnose import FACTS

    def fails(*_a, **_k):
        raise diagnose.error(key, **FACTS)

    monkeypatch.setattr(dump_flow, "dump", fails)
    cfg = SimpleNamespace(apps={}, cache_dir=None, default_device_udid=UDID)
    with pytest.raises(DecryptError) as e:
        cli._dispatch_decrypt(cfg, "com.example.app", device=None, decrypt_backend=None,
                              strip_encrypted_extensions=None, verbose=False, json_mode=json_mode)
    hint = e.value.hint or ""
    if json_mode:
        assert command not in hint, "the app's run: the button or the action"
    else:
        assert command in hint, "Terminal's run: the command"


# Two USB devices answering to one UDID (`tunnel._pinned`): frida-ios-dump's
# dump forwards its SSH through the tunnel, so the refusal reaches the card
# as a failed dump's hint. ssh's ProxyCommand (`--usbmux-connect`) is
# Terminal's, and keeps the command.


def _ambiguous_udid() -> Exception:
    from graft_ipa.dump import tunnel

    twins = [SimpleNamespace(is_usb=True, matches_udid=lambda _udid: True) for _ in range(2)]
    try:
        tunnel._pinned(twins, UDID)
    except tunnel.NoTunnel as e:
        return e
    raise AssertionError("premise: two devices answer to one UDID")


def test_two_devices_on_one_udid_names_no_flag() -> None:
    e = _ambiguous_udid()
    assert _flags_in([e.message, e.hint or ""]) == []
    assert "`graft --devices`" in (e.cli_hint or "")


@pytest.mark.parametrize("json_mode", [True, False])
def test_two_devices_on_one_udid_terminal_keeps_the_command(monkeypatch: pytest.MonkeyPatch,
                                                            json_mode: bool) -> None:
    from graft_ipa.dump import flow as dump_flow
    from graft_ipa.dump.base import DecryptError

    def fails(*_a, **_k):
        raise _ambiguous_udid()

    monkeypatch.setattr(dump_flow, "dump", fails)
    cfg = SimpleNamespace(apps={}, cache_dir=None, default_device_udid=UDID)
    with pytest.raises(DecryptError) as e:
        cli._dispatch_decrypt(cfg, "com.example.app", device=None, decrypt_backend=None,
                              strip_encrypted_extensions=None, verbose=False, json_mode=json_mode)
    assert ("graft --devices" in (e.value.hint or "")) is not json_mode


def test_the_relay_says_it_in_terminals_words(monkeypatch: pytest.MonkeyPatch) -> None:
    """`--usbmux-connect` runs as ssh's ProxyCommand, in Terminal."""
    from graft_ipa.dump import tunnel

    def fails(_udid, _port):
        raise _ambiguous_udid()

    monkeypatch.setattr(tunnel, "relay", fails)
    with pytest.raises(tunnel.NoTunnel) as e:
        cli._verb_usbmux_connect(usbmux_connect=(UDID, 22))
    assert "`graft --devices`" in (e.value.hint or "")
