"""`--jailbreak-probe`: whether an SSH server answers on the device, read as a
banner through usbmux. No login and no password (the owner's decision,
2026-11-28: never a password nobody entered), cheap enough to run on connect.

Three answers: `jailbroken` true (a line starting `SSH-`), false (the device
was reached and no SSH server answered, or it refused port 22), or null when
Graft couldn't ask, with a `reason`. usbmuxd is a stand-in
(`tests/usbmux_standins.py`): no device is reached.
"""

from __future__ import annotations

import io
import json
from types import SimpleNamespace

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import decrypt_ready
from graft_ipa.dump import tunnel
from graft_ipa.json_output import JsonEmitter
from tests.usbmux_standins import usbmux_fixture  # noqa: F401  (the `usbmux` fixture)

UDID = "00008110-0000000000PHONE1"


@pytest.fixture
def device(monkeypatch, usbmux):
    """A device on USB with port 22 open, which sends its `greeting` there; a
    key and a password both set, so a probe that logged in would have
    something to log in with."""
    monkeypatch.setenv("GRAFT_SSH_KEY", "/keys/id_test")
    monkeypatch.setenv("GRAFT_SSH_PASS", "entered-by-the-owner")

    def no_login(*_a, **_k):
        raise AssertionError("the probe logged in")

    monkeypatch.setattr(tunnel, "over_ssh", no_login)
    monkeypatch.setattr(tunnel, "import_paramiko", no_login)
    return usbmux.plug(UDID)


def test_a_banner_is_a_jailbreak_and_nothing_logs_in(device):
    device.greeting = b"SSH-2.0-OpenSSH_9.7\r\n"
    assert decrypt_ready.probe(UDID) == ("SSH-2.0-OpenSSH_9.7", True, None)
    assert device.connects == [22]


def test_silence_from_a_device_reached_is_no_jailbreak(device):
    device.hangs_up = True
    assert decrypt_ready.probe(UDID) == (None, False, None)


def test_only_a_line_starting_ssh_is_a_banner(device):
    """Something else on port 22 isn't an SSH server."""
    device.greeting = b"HTTP/1.1 400 Bad Request\r\n"
    assert decrypt_ready.probe(UDID) == (None, False, None)


def test_a_device_refusing_port_22_is_no_jailbreak(usbmux):
    """What a stock iPhone says. Read as "couldn't ask", it would leave an
    earlier yes standing (the app keeps the last definite answer) on a device
    whose jailbreak a reboot took away."""
    refusing = usbmux.plug(UDID, listening=False)
    assert decrypt_ready.probe(UDID) == (None, False, None)
    assert refusing.connects == [22]


@pytest.mark.parametrize("why", ["no device", "usbmuxd down", "no udid"])
def test_no_connection_is_couldn_t_ask_not_no_jailbreak(usbmux, why):
    """Nothing about the device: never "not jailbroken"."""
    if why == "usbmuxd down":
        usbmux.plug(UDID)
        usbmux.down = True
    assert decrypt_ready.probe(None if why == "no udid" else UDID) == (None, None, "no_tunnel")


def test_there_is_no_no_iproxy_any_more():
    """Nothing on this Mac can be missing: the reason is gone, not unused."""
    assert not hasattr(decrypt_ready, "PROBE_NO_IPROXY")
    assert not hasattr(decrypt_ready, "SSH_NO_IPROXY")


def _event(monkeypatch, found) -> dict:
    monkeypatch.setattr(decrypt_ready, "probe", lambda _u: found)
    monkeypatch.setattr("graft_ipa.dump.flow.device_for", lambda u: u or "U")
    out = io.StringIO()
    cli_mod._do_jailbreak_probe(SimpleNamespace(default_device_udid=None), device="U",
                                emitter=JsonEmitter(stream=out))
    return json.loads(out.getvalue().splitlines()[-1])


def test_the_event(monkeypatch):
    event = _event(monkeypatch, decrypt_ready.Probe("SSH-2.0-OpenSSH_9.7", True))
    assert set(event) == {"type", "device", "ssh_banner", "jailbroken", "reason", "checked_at"}
    assert event["type"] == "jailbreak-probe" and event["device"] == "U"
    assert event["jailbroken"] is True and event["ssh_banner"] == "SSH-2.0-OpenSSH_9.7"
    assert event["reason"] is None and event["checked_at"].endswith("Z")


def test_the_event_says_when_graft_couldn_t_ask(monkeypatch):
    event = _event(monkeypatch, decrypt_ready.Probe(None, None, "no_tunnel"))
    assert event["jailbroken"] is None and event["reason"] == "no_tunnel"
    assert event["ssh_banner"] is None


@pytest.mark.parametrize("found, said", [
    (decrypt_ready.Probe("SSH-2.0-OpenSSH_9.7", True), "looks jailbroken"),
    (decrypt_ready.Probe(None, False), "no SSH server answered"),
    (decrypt_ready.Probe(None, None, "no_tunnel"), "couldn't ask: the tunnel to the device didn't come up"),
])
def test_the_terminal_says_which(monkeypatch, capsys, found, said):
    monkeypatch.setattr(decrypt_ready, "probe", lambda _u: found)
    monkeypatch.setattr("graft_ipa.dump.flow.device_for", lambda u: u or "U")
    cli_mod._do_jailbreak_probe(SimpleNamespace(default_device_udid=None), device="U", emitter=None)
    assert said in " ".join(capsys.readouterr().out.split())
