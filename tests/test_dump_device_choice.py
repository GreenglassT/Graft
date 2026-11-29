"""Which device `--decrypt-check` and `--set-ssh-password` mean without a
`--device`, when one connected device can't be described.

On 2026-11-28 a jailbroken iPhone on USB had stopped trusting this Mac, so
its lockdown lookup failed, and an iPad sat on Wi-Fi beside it. Both verbs
took the first device `list_devices` could *describe*: the check examined
the iPad (and told its owner the iPhone might have no jailbreak), and
`--set-ssh-password` would have filed the iPhone's root password under the
iPad. A dump with no `--device` reaches the iPhone (frida's USB device,
`dump.flow.device_for`), so the check must too, and a password must never
go to a guess.
"""

from __future__ import annotations

import io
import json
from types import SimpleNamespace

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import decrypt_ready
from graft_ipa import devices as devices_mod
from graft_ipa.json_output import JsonEmitter

IPHONE, IPAD = "00000000-IPHONEONUSB0001", "00000000-IPADONWIFI00002"


def _bench(monkeypatch, *, connected=(IPAD, IPHONE)):
    """The iPhone fails its lookup; the iPad describes fine. usbmux lists the
    iPad on Wi-Fi first, so "first device" and "the device a dump reaches"
    differ, as they can on a real bench."""
    listing = SimpleNamespace(
        devices=[SimpleNamespace(udid=IPAD, name="Example iPad")] if IPAD in connected else [],
        failures=[SimpleNamespace(udid=IPHONE, error="InvalidHostID")] if IPHONE in connected else [],
    )
    monkeypatch.setattr(devices_mod, "list_devices", lambda: listing)
    monkeypatch.setattr(devices_mod, "list_devices_brief", lambda: [
        SimpleNamespace(udid=u, connection_type="USB" if u == IPHONE else "Network") for u in connected
    ])
    monkeypatch.setattr("graft_ipa.preflight.list_connected_devices_with_transport", lambda: [
        (u, "usb" if u == IPHONE else "network") for u in connected
    ])


def _checked(monkeypatch, cfg) -> tuple[str | None, str | None]:
    asked: dict = {}

    def check(udid, name=None):
        asked["udid"], asked["name"] = udid, name
        return decrypt_ready.Readiness(device=udid, device_name=name)

    monkeypatch.setattr(decrypt_ready, "check", check)
    out = io.StringIO()
    cli_mod._do_decrypt_check(cfg, device=None, emitter=JsonEmitter(stream=out))
    event = json.loads(out.getvalue().splitlines()[-1])
    assert (event["device"], event["device_name"]) == (asked["udid"], asked["name"])
    return asked["udid"], asked["name"]


def test_the_check_examines_the_device_a_dump_would_reach(monkeypatch):
    _bench(monkeypatch)
    assert _checked(monkeypatch, SimpleNamespace(default_device_udid=None)) == (IPHONE, None)


def test_the_check_still_names_a_device_it_could_describe(monkeypatch):
    _bench(monkeypatch, connected=(IPAD,))
    assert _checked(monkeypatch, SimpleNamespace(default_device_udid=None)) == (IPAD, "Example iPad")


def test_the_check_keeps_the_configured_default(monkeypatch):
    _bench(monkeypatch)
    assert _checked(monkeypatch, SimpleNamespace(default_device_udid=IPAD)) == (IPAD, "Example iPad")


def test_the_check_with_nothing_connected_asks_about_no_device(monkeypatch):
    _bench(monkeypatch, connected=())
    assert _checked(monkeypatch, SimpleNamespace(default_device_udid=None)) == (None, None)


def _set_password(monkeypatch, cfg) -> str:
    from graft_ipa import keychain

    stored: dict = {}
    monkeypatch.setattr(keychain, "write_ssh_password", lambda udid, pw: stored.update({udid: pw}))
    monkeypatch.setattr("sys.stdin", io.StringIO("not-a-real-password\n"))
    cli_mod._do_set_ssh_password(cfg, device=None)
    (udid,) = stored
    return udid


def test_a_password_is_never_filed_under_a_guess(monkeypatch, capsys):
    """Two devices connected, one of them undescribable: ambiguous, nothing
    stored, and the hint names both, the iPhone by its UDID."""
    import typer

    _bench(monkeypatch)
    with pytest.raises(typer.Exit):
        _set_password(monkeypatch, SimpleNamespace(default_device_udid=None))
    said = " ".join(capsys.readouterr()).replace("\n", " ")
    assert "ambiguous" in said and IPHONE in said and "Example iPad" in said and IPAD in said


def test_the_only_device_gets_the_password_even_when_it_cant_be_described(monkeypatch):
    _bench(monkeypatch, connected=(IPHONE,))
    assert _set_password(monkeypatch, SimpleNamespace(default_device_udid=None)) == IPHONE


def test_the_dump_goes_to_the_device_the_check_examined(monkeypatch):
    """The other half: a dump with no --device is pointed at the same device
    the check names, explicitly, so the backends can't pick another."""
    from graft_ipa.dump import flow

    _bench(monkeypatch)
    sent: dict = {}
    monkeypatch.setattr(flow, "dump", lambda _cache, _bundle, *, udid, **_k: sent.update(udid=udid))
    cli_mod._dispatch_decrypt(
        SimpleNamespace(default_device_udid=None, cache_dir="/nonexistent", apps={}), "com.example.app",
        device=None, decrypt_backend=None, strip_encrypted_extensions=None, verbose=False, json_mode=True,
    )
    assert sent["udid"] == IPHONE
    assert flow.lock_key(None) == IPHONE, "and the lock is taken under the same name"


def test_with_usbmuxd_unreachable_the_check_asks_about_no_device(monkeypatch):
    """The real `list_connected_devices_with_transport` reads an unreachable
    usbmuxd as no devices, so the check goes on without one, not a crash."""
    from graft_ipa import preflight

    real = preflight.list_connected_devices_with_transport
    _bench(monkeypatch)
    monkeypatch.setattr(preflight, "list_connected_devices_with_transport", real)

    def unreachable():
        raise ConnectionRefusedError("usbmuxd")

    monkeypatch.setattr(devices_mod, "list_devices_brief", unreachable)
    assert _checked(monkeypatch, SimpleNamespace(default_device_udid=None))[0] is None


def test_a_dump_runs_where_a_stop_cleans_up(monkeypatch):
    """A Stop (SIGTERM) inside `exit_on_termination` is `Stopped`, so the
    dump's temporary directory goes with it; it holds the app copied off the
    device for bagbak 5.x, which can be gigabytes."""
    import contextlib

    from graft_ipa import lc_manage
    from graft_ipa.dump import flow

    _bench(monkeypatch)
    inside = {"now": False, "dumped": None}

    @contextlib.contextmanager
    def guarded():
        inside["now"] = True
        try:
            yield
        finally:
            inside["now"] = False

    monkeypatch.setattr(lc_manage, "exit_on_termination", guarded)
    monkeypatch.setattr(flow, "dump", lambda *_a, **_k: inside.update(dumped=inside["now"]))
    cli_mod._dispatch_decrypt(
        SimpleNamespace(default_device_udid=None, cache_dir="/nonexistent", apps={}), "com.example.app",
        device=None, decrypt_backend=None, strip_encrypted_extensions=None, verbose=False, json_mode=True,
    )
    assert inside["dumped"] is True
