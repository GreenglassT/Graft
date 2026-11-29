"""Graft's questions to frida: here, what is on screen.

The probe through frida-ios-dump's virtualenv is tested end to end in
test_frida_via_dump_venv.py; these stand in for frida itself at the seam
(`frida_client.import_frida`) to pin what each answer means.
"""

from __future__ import annotations

import io
import types

import pytest

from graft_ipa.dump import frida_client
from graft_ipa.dump.base import DecryptError


def _install_fake_frida(monkeypatch, *, frontmost: str | None, boom: bool | str = False):
    """A frida for `frontmost_app`: answers `get_frontmost_application` with an
    object carrying `.identifier` (or None for the home screen), and raises on
    connect when `boom` is set, the unreachable-device case."""
    fake = types.ModuleType("frida")

    class _App:
        def __init__(self, identifier: str):
            self.identifier = identifier

    class _Device:
        def get_frontmost_application(self):
            return _App(frontmost) if frontmost else None

    def _connect(*_a, **_k):
        if boom:
            raise RuntimeError(boom if isinstance(boom, str) else "failed to enumerate devices")
        return _Device()

    fake.get_usb_device = _connect
    fake.get_device = _connect
    monkeypatch.setattr(frida_client, "import_frida", lambda _need: fake)


def test_frontmost_app_reports_the_bundle_id_on_screen(monkeypatch):
    _install_fake_frida(monkeypatch, frontmost="com.example.front")
    assert frida_client.frontmost_app(None) == "com.example.front"


def test_frontmost_app_is_none_on_the_home_screen(monkeypatch):
    """No frontmost app is a normal state the caller turns into "open an app
    first": a distinguishable None, not an error and not a crash on the missing
    app's `.identifier`."""
    _install_fake_frida(monkeypatch, frontmost=None)
    assert frida_client.frontmost_app(None) is None


def test_frontmost_app_raises_when_the_device_is_unreachable(monkeypatch):
    """A frida connect failure gets its own error and hint (the table's
    `frida-server-unreachable`), not the same None the home screen returns:
    the two need different advice."""
    _install_fake_frida(monkeypatch, frontmost=None, boom=True)
    with pytest.raises(DecryptError) as e:
        frida_client.frontmost_app("U")
    assert "foreground app" in str(e.value)
    assert e.value.failure == "frida-server-unreachable"


class _Client:
    """A logged-in SSH client: each command's output, or an exception."""

    def __init__(self, answers: dict):
        self.answers, self.ran = answers, []

    def exec_command(self, command, timeout=None):
        self.ran.append(command)
        answer = self.answers.get(command, "")
        if isinstance(answer, Exception):
            raise answer
        return None, io.BytesIO(answer.encode()), io.BytesIO()


def _logged_in(monkeypatch, client, logins: list | None = None):
    """`tunnel.over_ssh` as a login that worked: `work(client)`, once per login."""
    from graft_ipa.dump import tunnel

    def over_ssh(udid, work, *, key=None, failed=None):
        (logins if logins is not None else []).append(key)
        try:
            return work(client)
        except Exception:
            return failed

    monkeypatch.setattr(tunnel, "over_ssh", over_ssh)


VERSION = "frida-server --version 2>/dev/null"


def test_the_version_read_logs_in_with_the_key_when_one_is_set(monkeypatch):
    """With GRAFT_SSH_KEY set, the device is set up for the key: the version
    read used the password instead, and with nothing stored that meant root
    and the stock password, on a phone whose owner had asked for no password
    to be tried (2026-11-28)."""
    from graft_ipa.dump import tunnel

    monkeypatch.setenv("GRAFT_SSH_KEY", "/keys/id_test")

    def no_password(_udid):
        raise AssertionError("the password was asked for with a key configured")

    logins: list = []
    _logged_in(monkeypatch, _Client({VERSION: "17.28.1\n"}), logins)
    monkeypatch.setattr(tunnel, "resolve_ssh_password", no_password)

    assert frida_client.ssh_read("U").server_version == "17.28.1"
    assert logins == ["/keys/id_test"]


def test_the_version_read_still_uses_the_password_without_a_key(monkeypatch):
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)
    logins: list = []
    _logged_in(monkeypatch, _Client({VERSION: "16.6.6"}), logins)
    assert frida_client.ssh_read("U").server_version == "16.6.6"
    assert logins == [None]


@pytest.mark.parametrize("answer, kind", [("rootless\n", "rootless"), ("rootful\n", "rootful")])
def test_one_login_reads_the_version_and_the_jailbreak_type(monkeypatch, answer, kind):
    """When frida can't say (frida-server 17, or none: the owner's decision,
    2026-11-28), the type is read in the login the version read already
    makes: one login, two answers."""
    client = _Client({VERSION: "17.28.1", frida_client.JAILBREAK_TYPE_COMMAND: answer})
    logins: list = []
    _logged_in(monkeypatch, client, logins)
    assert frida_client.ssh_read("U") == frida_client.SSHRead("17.28.1", kind)
    assert len(logins) == 1 and client.ran == [VERSION, frida_client.JAILBREAK_TYPE_COMMAND]
    assert frida_client.JAILBREAK_TYPE_COMMAND == "test -d /var/jb && echo rootless || echo rootful"


@pytest.mark.parametrize("answer", ["", "sh: test: not found\n", OSError("channel closed")])
def test_rootful_only_when_the_command_ran_and_said_so(monkeypatch, answer):
    """No /var/jb reads as rootful only from a command that ran: silence, an
    error or a dropped channel is no answer, and the version still counts."""
    _logged_in(monkeypatch, _Client({VERSION: "17.28.1", frida_client.JAILBREAK_TYPE_COMMAND: answer}))
    assert frida_client.ssh_read("U") == frida_client.SSHRead("17.28.1", None)


def test_no_login_reads_nothing(monkeypatch):
    """No key and no password entered, a refused login or no tunnel:
    `over_ssh` says None, and so does each answer."""
    from graft_ipa.dump import tunnel

    monkeypatch.setattr(tunnel, "over_ssh", lambda *_a, **_k: None)
    assert frida_client.ssh_read("U") == frida_client.SSHRead(None, None)


def test_frontmost_app_names_a_device_that_no_longer_trusts_this_mac(monkeypatch):
    """frida 16.7.19's words for it on a real iPhone (2026-11-28)."""
    _install_fake_frida(monkeypatch, frontmost=None, boom="unexpected response: InvalidHostID")
    with pytest.raises(DecryptError) as e:
        frida_client.frontmost_app(None)
    assert e.value.failure == "device-not-trusted"
    assert "Dopamine" not in (e.value.hint or "")
