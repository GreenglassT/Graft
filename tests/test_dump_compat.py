"""Which backends suit which frida-server major: one small, provisional table.

The table is applied in one place, each backend's own `status`: a backend the
table rules out for the phone's major is unusable, with a reason. Everything
else reads that answer: the summary, the recommended backend, the backend a
dump opens with, and the one it may fall back to. Today's frida 16 setup must
come out exactly as it did before there was a table.
"""

from __future__ import annotations

import shlex
from pathlib import Path
from types import SimpleNamespace

import pytest

from graft_ipa import cli, decrypt_ready, tools
from graft_ipa.dump import backends, compat, flow, frida_client
from graft_ipa.dump.backends import bagbak, frida_ios_dump
from graft_ipa.dump.base import BAGBAK, FRIDA, DecryptError
from tests.test_appstore_contract_pins import _swift_enum

#: The Decrypt card's button to Set up jailbreak dumping, whose sheet lists the
#: steps to frida-server 16.6.6: the app's own spelling.
SET_UP = _swift_enum("DecryptLabel")["setUp"]

# --- the table ------------------------------------------------------------------


def test_frida_16_keeps_today_s_order():
    """frida-ios-dump first, bagbak second: what every dump did before."""
    assert compat.order_for(16) == compat.DEFAULT_ORDER == (FRIDA, BAGBAK)


@pytest.mark.parametrize("major", [None, 15, 18])
def test_a_major_the_table_does_not_know_keeps_today_s_order(major):
    assert compat.order_for(major) == compat.DEFAULT_ORDER


def test_frida_17_is_bagbak_s_alone():
    """The pinned frida-ios-dump speaks only frida 16; bagbak 5.x bundles 17."""
    assert compat.order_for(17) == (BAGBAK,)
    assert compat.supports(17, BAGBAK) and not compat.supports(17, FRIDA)


@pytest.mark.parametrize("version, major", [
    ("16.7.19", 16), ("17.0.1", 17), ("16", 16), (" 16.6.6\n", 16),
    ("unknown", None), ("", None), (None, None),
])
def test_a_version_s_major(version, major):
    assert compat.major_of(version) == major


@pytest.mark.parametrize("names, major, expected", [
    ([BAGBAK, FRIDA], 16, [FRIDA, BAGBAK]),
    ([BAGBAK, FRIDA], None, [FRIDA, BAGBAK]),
    ([BAGBAK, FRIDA], 17, [BAGBAK]),
    ([FRIDA], 17, []),
])
def test_backends_are_ordered_by_the_table(names, major, expected):
    assert backends.ordered(names, frida_major=major) == expected


# --- reading the major ------------------------------------------------------------


def test_the_major_comes_from_frida_server_s_own_version_when_ssh_read_it(monkeypatch):
    def must_not_ask(_need):
        raise AssertionError("the version over SSH is the answer")

    monkeypatch.setattr(frida_client, "import_frida", must_not_ask)
    assert frida_client.server_major("U", "17.0.2", reached=False) == 17


def test_otherwise_it_is_the_major_of_the_frida_that_reached_it(monkeypatch):
    """frida refuses a session between different majors, so a frida-server
    that just answered Graft's frida runs that frida's major."""
    monkeypatch.setattr(frida_client, "import_frida",
                        lambda _need: SimpleNamespace(__version__="16.7.19"))
    assert frida_client.server_major("U", None, reached=True) == 16
    assert frida_client.server_major("U", None, reached=False) is None


def test_without_frida_ios_dump_the_major_is_unknown(monkeypatch):
    def not_set_up(_need):
        raise DecryptError("the frida module is needed")

    monkeypatch.setattr(frida_client, "import_frida", not_set_up)
    assert frida_client.server_major("U", None, reached=True) is None


# --- one answer, read everywhere ----------------------------------------------------


@pytest.fixture
def phone(monkeypatch):
    """A phone whose frida-server version a test sets, with both backends
    installed and SSH working; the checks themselves stood in for."""
    state = SimpleNamespace(server=None, bagbak_major=4, bagbak_frida="16.7.19", frida_ok=True)

    def check_frida(_udid):
        if not state.frida_ok:
            # What frida-ios-dump's frida 16 says to a 17.x frida-server.
            return decrypt_ready.FridaCheck(
                False, "frida-server's major version differs from ours (we have 16.7.19)",
                refused_ours="16.7.19")
        return decrypt_ready.FridaCheck(True, "reachable, 113 processes", server_version=state.server)

    monkeypatch.setattr(decrypt_ready, "_check_frida", check_frida)
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (True, "SSH-2.0", None, None))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(frida_client, "ssh_read", lambda _u: frida_client.SSHRead(state.server))
    monkeypatch.setattr(frida_client, "import_frida",
                        lambda _need: SimpleNamespace(__version__="16.7.19"))
    monkeypatch.setattr(frida_ios_dump, "installed", lambda: "/x/.venv/bin/python")
    monkeypatch.setattr(bagbak, "installed", lambda: "/x/bagbak")
    monkeypatch.setattr(bagbak, "major", lambda: state.bagbak_major)
    monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: state.bagbak_frida)
    return state


def test_the_check_rows_do_not_repeat_their_label(phone, capsys):
    """A row prints "<label>: <detail>", so neither side says the other's word:
    "frida: reachable, 113 processes" and "bagbak: not installed"."""
    phone.server = "16.6.6"
    report = decrypt_ready.check("U")
    frida = next(c for c in report.checks if c.key == "frida")
    assert (frida.label, frida.detail) == ("frida", "reachable, 113 processes")
    cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device="U", emitter=None)
    assert "frida: reachable, 113 processes" in capsys.readouterr().out


def test_a_failing_frida_row_does_not_repeat_the_tool(monkeypatch, capsys):
    """"frida: not reachable: …" in the row; the card line says whose server."""
    class Phone:
        def enumerate_processes(self):
            raise RuntimeError("cannot import module")

    monkeypatch.setattr(frida_client, "import_frida", lambda _need: SimpleNamespace(__version__="16.7.19"))
    monkeypatch.setattr(frida_client, "frida_device", lambda _frida, _udid: Phone())
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (True, "SSH-2.0", None, None))
    monkeypatch.setattr(decrypt_ready, "_frontmost", lambda _u: None)
    monkeypatch.setattr(frida_client, "ssh_read", lambda _u: frida_client.SSHRead())
    monkeypatch.setattr(frida_client, "server_path", lambda _u: None)
    monkeypatch.setattr(frida_ios_dump, "installed", lambda: "/x/.venv/bin/python")
    monkeypatch.setattr(bagbak, "installed", lambda: None)
    report = decrypt_ready.check("U")
    frida = next(c for c in report.checks if c.key == "frida")
    assert (frida.label, frida.detail) == ("frida", "not reachable: cannot import module")
    assert report.summary.startswith("frida-server is not reachable: cannot import module")
    cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device="U", emitter=None)
    assert "frida: not reachable: cannot import module" in capsys.readouterr().out


def test_a_missing_bagbak_is_not_installed_without_its_own_name(phone, monkeypatch):
    phone.server = "16.6.6"
    monkeypatch.setattr(bagbak, "installed", lambda: None)
    rows = {b.name: b for b in decrypt_ready.check("U").backends}
    assert rows[BAGBAK].reason == "not installed"


@pytest.mark.parametrize("server, bagbak_frida, bagbak_gone, ios_dump_gone", [
    ("16.6.6", "16.7.19", True, True),     # neither tool is set up
    ("16.6.6", "17.0.2", False, False),    # bagbak's frida is another major
    ("17.0.2", "16.7.19", False, False),   # bagbak 4.x cannot speak 17
    ("18.0.0", "17.0.2", False, False),    # a major the table doesn't know
])
def test_no_backend_row_repeats_its_own_name(phone, monkeypatch, server, bagbak_frida,
                                            bagbak_gone, ios_dump_gone):
    """The row prints "<name>: <reason>": no reason opens with its name, in
    every state a backend can be refused in."""
    phone.server, phone.bagbak_frida = server, bagbak_frida
    if bagbak_gone:
        monkeypatch.setattr(bagbak, "installed", lambda: None)
    if ios_dump_gone:
        monkeypatch.setattr(frida_ios_dump, "installed", lambda: None)
    refused = [b for b in decrypt_ready.check("U").backends if b.reason]
    assert refused, "premise: some backend is refused"
    assert [b.name for b in refused if b.reason.startswith(b.name)] == []


def test_the_card_line_for_a_refused_backend_names_it(phone, monkeypatch):
    """Said without its row's name, the reason is named again on the card."""
    phone.server = "16.6.6"
    monkeypatch.setattr(frida_ios_dump, "installed", lambda: None)
    monkeypatch.setattr(bagbak, "installed", lambda: None)
    summary = decrypt_ready.check("U").summary
    assert summary.startswith("No dump tool can run here — frida-ios-dump: not set up"), summary


def test_the_untested_note_takes_the_tested_version_from_compat(phone, monkeypatch):
    phone.server, phone.bagbak_major, phone.bagbak_frida = "17.0.2", 5, "17.0.2"
    monkeypatch.setattr(compat, "PROVEN_SERVER", "9.9.9")
    row = {b.name: b for b in decrypt_ready.check("U").backends}[BAGBAK]
    assert "frida-server 9.9.9 with frida-ios-dump" in row.note and "16.6.6" not in row.note


def test_frida_16_opens_with_frida_ios_dump_and_falls_back_to_bagbak(phone):
    phone.server = "16.6.6"
    report = decrypt_ready.check("U")
    assert report.frida_server_major == 16
    assert report.recommended_backend == FRIDA and report.summary == "Ready"
    assert flow.plan("U") == [FRIDA, BAGBAK]


def test_an_unknown_major_keeps_today_s_order(phone, monkeypatch):
    """No version over SSH, and no frida here to read the handshake with."""
    def not_set_up(_need):
        raise DecryptError("the frida module is needed")

    monkeypatch.setattr(frida_client, "import_frida", not_set_up)
    report = decrypt_ready.check("U")
    assert report.frida_server_major is None
    assert flow.plan("U") == [FRIDA, BAGBAK]


def test_frida_17_opens_with_a_bagbak_that_speaks_it(phone):
    """frida-ios-dump's frida 16 can't even ask a 17.x frida-server, so the
    version is read over SSH; bagbak 5.x bundles frida 17."""
    phone.server, phone.frida_ok = "17.0.2", False
    phone.bagbak_major, phone.bagbak_frida = 5, "17.0.2"
    report = decrypt_ready.check("U")
    assert report.frida_server_major == 17
    rows = {b.name: b for b in report.backends}
    assert not rows[FRIDA].usable and "frida-server 17" in rows[FRIDA].reason
    assert rows[BAGBAK].usable and not rows[BAGBAK].proven
    # Usable, and tried, but not "Ready": on the one device tested, bagbak 5.x
    # against frida-server 17 handed back the installed binary (2026-11-28).
    assert report.recommended_backend == BAGBAK
    assert report.summary == "Ready to try with bagbak — untested against frida-server 17"
    assert rows[BAGBAK].note.startswith("untested against frida-server 17")
    assert flow.plan("U") == [BAGBAK], "and no fallback to frida-ios-dump"


def test_frida_17_with_only_a_frida_16_bagbak_is_not_ready_and_does_not_dump(phone, capsys):
    """The review's case: every part must say the same thing, and nothing may
    open with a backend the check just rejected."""
    phone.server = "17.0.2"
    report = decrypt_ready.check("U")
    assert not report.can_dump_from_list and report.recommended_backend is None
    assert report.summary != "Ready"
    with pytest.raises(DecryptError) as e:
        flow.plan("U")
    assert e.value.hint == report.summary
    # The remedy itself, in the line: a bagbak that speaks 17.
    assert "bagbak 5.x" in report.summary and len(report.summary) <= decrypt_ready.SUMMARY_MAX

    cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device="U", emitter=None)
    assert "with ?" not in capsys.readouterr().out


def test_a_check_that_cannot_run_opens_with_what_is_installed(monkeypatch):
    """No answer at all is no major either: today's order, of what's here."""
    def boom(*_a, **_k):
        raise RuntimeError("frida-server is not reachable")

    monkeypatch.setattr(decrypt_ready, "check", boom)
    monkeypatch.setattr(bagbak, "installed", lambda: "/x/bagbak")
    monkeypatch.setattr(frida_ios_dump, "installed", lambda: None)
    assert flow.plan("U") == [BAGBAK]
    monkeypatch.setattr(bagbak, "installed", lambda: None)
    # Nothing at all: frida-ios-dump, whose own error says how to set it up.
    assert flow.plan("U") == [FRIDA]


# --- a frida-server of another major than Graft's frida --------------------------------


class TestAnotherMajor:
    """frida-ios-dump's frida (Graft's) is refused by the phone's frida-server.
    What the check says must be the table's remedy for the phone's major, and
    each backend must judge itself by the best major known."""

    @pytest.fixture
    def refused(self, monkeypatch, phone):
        """The probe is refused for another major: Graft's frida is `ours`."""
        def check_frida(_udid):
            return decrypt_ready.FridaCheck(
                False, f"frida-server's major version differs from ours (we have {phone.ours})",
                refused_ours=phone.ours,
            )

        phone.ours = "16.7.19"
        monkeypatch.setattr(decrypt_ready, "_check_frida", check_frida)
        return phone

    def test_a_frida_17_phone_is_told_what_dumps_against_17(self, refused):
        refused.server = "17.0.2"
        frida = next(c for c in decrypt_ready.check("U").checks if c.key == "frida")
        assert "frida-server 17" in frida.fix and "bagbak 5.x" in frida.fix
        assert "'frida==16.*'" not in frida.fix, "reinstalling our own major changes nothing"

    @pytest.fixture
    def rootless(self, refused, monkeypatch):
        """SSH read the jailbreak type with the version, so Set up… lists the
        steps to frida-server 16.6.6 (`compat.frida_server_setup`)."""
        monkeypatch.setattr(frida_client, "ssh_read",
                            lambda _u: frida_client.SSHRead(refused.server, "rootless"))
        return refused

    def test_a_frida_17_phone_is_pointed_at_the_proven_setup_first(self, rootless):
        """No dump is proven against frida-server 17, and the setup sheet
        shows this fix right under the steps to 16.6.6: "dump it with bagbak
        5.x" sent the person down the unproven path. The proven frida-server,
        and the button with its steps, come first; bagbak 5 is called untested.
        The app shows it, so no flag."""
        rootless.server = "17.0.2"
        report = decrypt_ready.check("U")
        assert report.frida_server_setup is not None, "premise: Set up… lists the steps"
        fix = next(c for c in report.checks if c.key == "frida").fix
        assert fix == (f"This device runs frida-server 17. Graft is tested with {compat.PROVEN_SERVER}: "
                       f"install it with {SET_UP}, or try bagbak 5.x (untested)."), fix
        assert fix.index("16.6.6") < fix.index("bagbak 5")
        assert "dump it with" not in fix and "--" not in fix

    def test_the_card_s_line_says_the_same_in_short(self, rootless):
        """bagbak 4.x can't speak frida 17, so nothing can dump: the card's
        one line is the frida check's short fix. Set up… is right under it on
        the card, and Terminal prints the line too, so it names no button."""
        rootless.server = "17.0.2"
        report = decrypt_ready.check("U")
        assert not report.can_dump_from_list, "premise: the frida check leads the line"
        assert report.summary.endswith(
            f"— install frida-server {compat.PROVEN_SERVER}, or try bagbak 5.x (untested)"), report.summary
        assert len(report.summary) <= decrypt_ready.SUMMARY_MAX

    def test_terminal_names_the_steps_it_prints(self, rootless, capsys):
        """Terminal has no Set up…: `--decrypt-check` prints the steps
        themselves, under the checks."""
        rootless.server = "17.0.2"
        frida = next(c for c in decrypt_ready.check("U").checks if c.key == "frida")
        assert frida.cli_fix is not None and SET_UP not in frida.cli_fix
        assert "install it with the steps below, or try bagbak 5.x (untested)" in frida.cli_fix
        cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device="U", emitter=None)
        out = " ".join(capsys.readouterr().out.split())
        assert "with the steps below" in out and SET_UP not in out
        assert out.index("with the steps below") < out.index("Steps to frida-server 16.6.6")

    def test_with_no_steps_to_show_it_names_no_button(self, refused):
        """The jailbreak type wasn't read, so there is no deb to pick and no
        steps behind Set up…: still the proven setup first, with no button."""
        refused.server = "17.0.2"
        report = decrypt_ready.check("U")
        assert report.frida_server_setup is None, "premise"
        fix = next(c for c in report.checks if c.key == "frida").fix
        assert "install it, or try bagbak 5.x (untested)" in fix
        assert SET_UP not in fix

    def test_a_frida_16_phone_with_a_drifted_virtualenv_is_told_to_put_16_back(self, refused):
        refused.server, refused.ours = "16.6.6", "17.1.0"
        frida = next(c for c in decrypt_ready.check("U").checks if c.key == "frida")
        assert "frida-server 16" in frida.fix
        assert "install 'frida==16.*'" in frida.fix and "bagbak@4.0.3" in frida.fix

    def test_an_unreadable_version_names_the_remedy_of_each_major_left(self, refused):
        """It isn't frida 16 (it refused it), so 16's remedy isn't offered."""
        refused.server = None
        report = decrypt_ready.check("U")
        frida = next(c for c in report.checks if c.key == "frida")
        assert "couldn't read" in frida.fix and "isn't frida 16" in frida.fix
        assert "frida-server 17" in frida.fix and "bagbak 5.x" in frida.fix
        assert "bagbak 4.x" not in frida.fix and "'frida==16.*'" not in frida.fix
        assert "bagbak 5.x" in report.summary and "bagbak 4.x" not in report.summary
        assert len(report.summary) <= decrypt_ready.SUMMARY_MAX

    def test_a_frida_17_phone_and_a_frida_16_bagbak_is_not_ready(self, refused):
        """Version unreadable, but the phone refused frida 16: bagbak 4.x
        bundles frida 16, so it can't work either."""
        refused.server = None
        report = decrypt_ready.check("U")
        rows = {b.name: b for b in report.backends}
        assert not rows[BAGBAK].usable and "another major" in rows[BAGBAK].reason
        assert "bagbak@4.0.3" not in rows[BAGBAK].reason and "bagbak 5.x" in rows[BAGBAK].reason
        assert not rows[FRIDA].usable and "another major" in rows[FRIDA].reason
        assert report.summary != "Ready"

    def test_a_refused_major_is_known_even_when_ssh_is_not(self, refused, monkeypatch):
        """The phone refused frida 16, which is certain, so bagbak 4.x (frida
        16) is not tried just because Graft's SSH check couldn't reach the
        phone."""
        monkeypatch.setattr(decrypt_ready, "_check_ssh",
                            lambda _u: (False, "no SSH server answered on the device", "fix", "no_server"))
        refused.server = None
        bag = {b.name: b for b in decrypt_ready.check("U").backends}[BAGBAK]
        assert not bag.usable and bag.certain and "another major" in bag.reason
        with pytest.raises(DecryptError):
            flow.plan("U")

    def test_its_note_says_what_happened_not_that_frida_ios_dump_isn_t_set_up(self, refused):
        refused.server, refused.bagbak_major, refused.bagbak_frida = "17.0.2", 5, "17.0.2"
        bag = {b.name: b for b in decrypt_ready.check("U").backends}[BAGBAK]
        assert bag.usable and bag.note.endswith(bagbak.FRIDA_SERVER_OTHER_MAJOR)
        assert bag.note.startswith("untested against frida-server 17")
        assert "isn't set up" not in bag.note

    def test_the_app_on_screen_is_said_to_be_unreadable_not_absent(self, refused, capsys):
        refused.server, refused.bagbak_major, refused.bagbak_frida = "17.0.2", 5, "17.0.2"
        report = decrypt_ready.check("U")
        front = next(c for c in report.checks if c.key == "foreground")
        assert front.detail != "nothing on screen" and "can't be read" in front.detail
        cli._do_decrypt_check(SimpleNamespace(default_device_udid="U"), device="U", emitter=None)
        out = " ".join(capsys.readouterr().out.split())
        assert "by attaching" not in out and "can't be read" in out


@pytest.mark.parametrize("why", ["sshd stopped", "a stock phone frida reaches over RemoteXPC"])
def test_a_bagbak_5_against_a_frida_16_phone_is_not_ready(phone, monkeypatch, why):
    """No version over SSH, but frida-ios-dump's frida 16 reached the phone, so
    it runs (or answers as) frida 16, and bagbak 5.x bundles 17."""
    monkeypatch.setattr(decrypt_ready, "_check_ssh",
                        lambda _u: (False, "no SSH server answered on the device", "fix", "no_server"))
    phone.server, phone.bagbak_major, phone.bagbak_frida = None, 5, "17.0.2"
    report = decrypt_ready.check("U")
    assert report.frida_server_major == 16
    bag = {b.name: b for b in report.backends}[BAGBAK]
    assert not bag.usable and "frida-server 16" in bag.reason
    assert report.summary != "Ready"


def test_bagbak_s_own_major_error_names_the_table_s_bagbaks(monkeypatch):
    """bagbak 4.x against a frida 17 phone used to be told to install the
    bagbak@4.0.3 it already was."""
    from graft_ipa.dump import diagnose

    monkeypatch.setattr(bagbak, "major", lambda: 4)
    monkeypatch.setattr(bagbak, "bundled_frida_version", lambda: "16.7.19")
    e = bagbak.name_failure(
        "com.x", 1, "Error: Unable to communicate with remote frida-server; please ensure "
        "that major versions match and that the remote Frida has the feature you are trying to use")
    assert e.failure == "bagbak-frida-major" and diagnose.rule(e.failure)
    assert "bundles frida 16.7.19" in e.hint
    # The phone refused bagbak's own frida 16, so 16's bagbak isn't the remedy.
    assert "frida-server 17" in e.hint and "bagbak 5.x" in e.hint
    assert "bagbak@4.0.3" not in e.hint


# --- refuse only what's known not to work ----------------------------------------------


def test_an_ssh_check_graft_couldn_t_make_doesn_t_refuse_bagbak(phone, monkeypatch):
    """Graft's SSH check goes through usbmux over USB only; bagbak 4.x
    reaches sshd through frida's own channel. A Wi-Fi-only phone it could
    dump must not be refused because Graft's check couldn't reach it."""
    monkeypatch.setattr(decrypt_ready, "_check_ssh",
                        lambda _u: (False, "no SSH server answered on the device", "fix", "no_server"))
    phone.server = "16.6.6"
    report = decrypt_ready.check("U")
    assert report.usable_backends == [] and report.summary != "Ready"
    # frida-ios-dump needs Graft's own SSH, so it is known not to work; bagbak
    # is not, and is tried.
    assert flow.plan("U") == [BAGBAK]


def test_a_rejected_login_is_known_and_refused(phone, monkeypatch):
    monkeypatch.setattr(decrypt_ready, "_check_ssh", lambda _u: (
        False, "SSH-2.0-OpenSSH_9.6, but the login was rejected", "fix", "login_rejected"))
    phone.server = "16.6.6"
    with pytest.raises(DecryptError):
        flow.plan("U")


def test_on_frida_16_only_frida_ios_dump_is_proven(phone):
    """bagbak 4.0.3 against frida-server 16.6.6 timed out after the download on
    the one device tested, every time, so it is usable but unproven; the card
    still says "Ready", since the dump opens with frida-ios-dump."""
    phone.server, phone.frida_ok = "16.6.6", True
    phone.bagbak_major, phone.bagbak_frida = 4, "16.7.19"
    report = decrypt_ready.check("U")
    rows = {b.name: b for b in report.backends}
    assert rows[FRIDA].proven and not rows[BAGBAK].proven
    assert report.recommended_backend == FRIDA and report.summary == "Ready"


# --- the frida-server debs and their steps ---------------------------------------


def test_the_rootless_deb_is_pinned_and_tested():
    deb = compat.FRIDA_SERVER_DEBS["rootless"]
    assert deb.filename == "frida_16.6.6_iphoneos-arm64.deb"
    assert deb.sha256 == "2049b5a22f41997f253481788de0fc61d222de95b65383f1b321af9fb4b30a70"
    assert deb.tested is True


def test_the_rootful_deb_is_pinned_and_says_it_is_untested():
    deb = compat.FRIDA_SERVER_DEBS["rootful"]
    assert deb.filename == "frida_16.6.6_iphoneos-arm.deb"
    assert deb.sha256 == "e0a58b8b050c895ddb76b09131917e7ecce9cbfa735e79370588952e308e8536"
    assert deb.tested is False


def _commands(step: str) -> list[list[str]]:
    """One step's words as the shell reads them, split at each `&&`."""
    found: list[list[str]] = [[]]
    for word in shlex.split(step):
        if word == "&&":
            found.append([])
        else:
            found[-1].append(word)
    return found


@pytest.mark.parametrize("kind, plist", [
    ("rootless", "/var/jb/Library/LaunchDaemons/re.frida.server.plist"),
    ("rootful", "/Library/LaunchDaemons/re.frida.server.plist"),
])
def test_the_steps_download_then_check_copy_install_hold_and_reload(kind, plist):
    """Two steps: the download, then one `&&` chain, so nothing is copied or
    installed unless the pinned SHA-256 matched. Read as the shell reads them:
    a quote lost around the device's command splits it into words of its own."""
    setup = compat.frida_server_setup(kind, "UDID-1")
    deb = compat.FRIDA_SERVER_DEBS[kind]
    assert setup.deb is deb
    download, install = setup.steps
    assert shlex.split(download) == [
        "curl", "-fLO", f"https://github.com/frida/frida/releases/download/16.6.6/{deb.filename}"]
    check, copy, ssh = _commands(install)
    assert check == ["echo", f"{deb.sha256}  {deb.filename}", "|", "shasum", "-a", "256", "-c", "-"]
    # Neither in Graft.app nor on PATH (the suite's own case): plain `graft`.
    proxy = "ProxyCommand=graft --usbmux-connect UDID-1 22"
    assert copy == ["scp", "-o", proxy, deb.filename, "root@device:/var/tmp/"]
    assert ssh[:4] == ["ssh", "-o", proxy, "root@device"] and len(ssh) == 5
    # `apt-mark unhold` fails when frida-server didn't come from a deb, and
    # that mustn't stop the install; dpkg failing stops the hold and the unload.
    assert [part.strip() for part in ssh[4].split(";")] == [
        "apt-mark unhold re.frida.server",
        f"dpkg -i /var/tmp/{deb.filename} && apt-mark hold re.frida.server "
        f"&& launchctl unload {plist}",
        f"launchctl load {plist}",
    ]


def test_the_steps_reach_the_phone_by_its_udid_not_a_local_port():
    """A local port (`iproxy … 2222:22`, then 127.0.0.1:2222) reaches whatever
    holds it, as root, when it's taken. Graft's own relay pins the device and
    has none, and needs nothing installed, as inetcat did."""
    text = "\n".join(compat.frida_server_setup("rootless", "UDID-1").steps)
    assert "iproxy" not in text and "127.0.0.1" not in text and "2222" not in text
    assert "inetcat" not in text
    assert "kill %1" not in text and "&\n" not in text and not text.endswith("&")


def _proxy_commands(udid: str | None) -> list[list[str]]:
    """The ProxyCommand of the copy and of the install, as ssh's shell reads it."""
    _check, copy, ssh = _commands(compat.frida_server_setup("rootless", udid).steps[1])
    found = []
    for words in (copy, ssh):
        option, value = words[1:3]
        assert option == "-o" and value.startswith("ProxyCommand=")
        found.append(shlex.split(value.removeprefix("ProxyCommand=")))
    return found


@pytest.fixture
def in_graft_app(monkeypatch, tmp_path) -> str:
    """This CLI as Graft.app's own, in an app whose path has a space."""
    helpers = tmp_path / "My Apps" / "Graft.app" / "Contents" / "Helpers"
    (helpers / "bin").mkdir(parents=True)
    launcher = helpers / "graft"
    launcher.write_text("#!/bin/sh\n")
    launcher.chmod(0o755)
    monkeypatch.setattr(tools, "bundled_tools_dir", lambda: helpers / "bin")
    return str(launcher)


def test_inside_graft_app_the_proxy_command_is_its_own_launcher(in_graft_app, monkeypatch):
    """By its absolute path, quoted for ssh's shell: the space stays inside one
    word. Not the `graft` on PATH, which may be another install."""
    monkeypatch.setattr(tools, "which", lambda _name: "/opt/elsewhere/bin/graft")
    assert " " in in_graft_app
    assert _proxy_commands("UDID-1") == [[in_graft_app, "--usbmux-connect", "UDID-1", "22"]] * 2


def test_with_a_pipx_install_it_is_the_graft_on_path_by_its_absolute_path(monkeypatch, tmp_path):
    found = tmp_path / "pipx bin" / "graft"
    monkeypatch.setattr(tools, "which", lambda name: str(found) if name == "graft" else None)
    assert _proxy_commands("UDID-1") == [[str(found), "--usbmux-connect", "UDID-1", "22"]] * 2


def test_with_no_graft_found_it_is_plain_graft(monkeypatch):
    monkeypatch.setattr(tools, "which", lambda _name: None)
    assert _proxy_commands("UDID-1") == [["graft", "--usbmux-connect", "UDID-1", "22"]] * 2


def test_a_percent_in_the_launcher_s_path_survives_ssh_s_tokens(monkeypatch, tmp_path):
    """ssh expands `%h`, `%p` and the like in a ProxyCommand, and `%%` is a
    literal `%`: a path with one in it would otherwise run something else."""
    found = tmp_path / "100%" / "graft"
    monkeypatch.setattr(tools, "which", lambda _name: str(found))
    (copy, _ssh) = _proxy_commands("UDID-1")
    assert copy[0] == str(found).replace("%", "%%")


def test_the_udid_is_quoted_inside_the_proxy_command():
    """The `-o` value is one word for this shell, and the UDID one word for the
    shell ssh runs the ProxyCommand with."""
    assert _proxy_commands("odd udid'1") == [["graft", "--usbmux-connect", "odd udid'1", "22"]] * 2


def test_with_no_udid_the_steps_name_a_quoted_placeholder():
    _check, copy, ssh = _commands(compat.frida_server_setup("rootful", None).steps[1])
    assert copy[2] == ssh[2] == "ProxyCommand=graft --usbmux-connect '<udid>' 22"


def test_no_steps_without_a_known_jailbreak_type():
    assert compat.frida_server_setup(None, "UDID-1") is None
