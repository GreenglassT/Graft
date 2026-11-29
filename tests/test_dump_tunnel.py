"""The way to the device's SSH: a usbmux connection to its port 22, and the
login over it.

One module for both, because the dump needs the connection too: the readiness
probe was not the only thing that had to reach the phone. It went through
Homebrew's iproxy on a local port; it goes through pymobiledevice3's usbmux now,
pinned to the UDID, with nothing to install and, for paramiko, no local port at
all. No device is reached: usbmuxd is a stand-in (`tests/usbmux_standins.py`).
"""

from __future__ import annotations

import socket
import threading
from types import SimpleNamespace

import pytest

from graft_ipa.dump import tunnel
from tests.usbmux_standins import usbmux_fixture  # noqa: F401  (the `usbmux` fixture)

IPHONE = "00008110-0000000000PHONE1"
IPAD = "00008110-00000000000IPAD1"


# --- the pinned connect --------------------------------------------------------


def test_the_connection_goes_to_the_device_named_and_no_other(usbmux):
    """Two devices on the wire; one connection, to the one asked for."""
    ipad, iphone = usbmux.plug(IPAD), usbmux.plug(IPHONE)
    with tunnel.connect(IPHONE):
        pass
    assert (iphone.connects, ipad.connects) == ([22], [])


def test_no_udid_is_no_connection_not_the_first_device(usbmux):
    """iproxy without `-u` took whichever device usbmuxd listed first."""
    only = usbmux.plug(IPHONE)
    with pytest.raises(tunnel.NoTunnel):
        tunnel.connect(None)
    assert only.connects == [] and usbmux.listings == 0


def test_a_udid_no_device_has_is_no_tunnel(usbmux):
    usbmux.plug(IPAD)
    with pytest.raises(tunnel.NoTunnel) as e:
        tunnel.connect(IPHONE)
    assert IPHONE in e.value.message and not isinstance(e.value, tunnel.PortRefused)


def test_usb_is_used_and_wi_fi_alone_is_not(usbmux):
    """USB only, as iproxy was without `-n`: the same device over Wi-Fi is
    passed over, and one on Wi-Fi alone isn't reached."""
    wifi = usbmux.plug(IPHONE, "Network")
    with pytest.raises(tunnel.NoTunnel):
        tunnel.connect(IPHONE)
    cable = usbmux.plug(IPHONE, "USB")
    with tunnel.connect(IPHONE):
        pass
    assert (cable.connects, wifi.connects) == ([22], [])


def test_two_usb_devices_answering_to_one_udid_is_refused(usbmux):
    """`matches_udid` ignores dashes, so two serials can answer to one UDID.
    Picking one is the "first device" this module exists not to take."""
    one = usbmux.plug("000081100000000000PHONE1")
    two = usbmux.plug(IPHONE)
    with pytest.raises(tunnel.NoTunnel) as e:
        tunnel.connect(IPHONE)
    assert "more than one" in e.value.message
    assert one.connects == two.connects == []


def test_usbmuxd_not_answering_is_no_tunnel(usbmux):
    usbmux.plug(IPHONE)
    usbmux.down = True
    with pytest.raises(tunnel.NoTunnel) as e:
        tunnel.connect(IPHONE)
    assert not isinstance(e.value, tunnel.PortRefused)


def test_a_device_that_refuses_the_port_is_port_refused(usbmux):
    """What a stock iPhone says about port 22: it's there, and nothing listens."""
    usbmux.plug(IPHONE, listening=False)
    with pytest.raises(tunnel.PortRefused):
        tunnel.connect(IPHONE)
    assert issubclass(tunnel.PortRefused, tunnel.NoTunnel)


def test_the_socket_is_blocking_with_the_timeout_asked(usbmux):
    """pymobiledevice3 hands it back non-blocking, for asyncio; paramiko and
    a banner read want a plain blocking socket."""
    usbmux.plug(IPHONE)
    with tunnel.connect(IPHONE, timeout=3) as sock:
        assert sock.gettimeout() == 3
    with tunnel.connect(IPHONE, timeout=None) as sock:
        assert sock.gettimeout() is None and sock.getblocking()


# --- with_tunnel ------------------------------------------------------------------


def test_the_work_gets_the_device_s_port_22(usbmux):
    device = usbmux.plug(IPHONE, greeting=b"SSH-2.0-OpenSSH_9.7\r\n")
    assert tunnel.with_tunnel(IPHONE, lambda sock: sock.recv(64)) == b"SSH-2.0-OpenSSH_9.7\r\n"
    assert device.connects == [22]


@pytest.mark.parametrize("plugged", ["nothing", "refusing"])
def test_no_connection_is_no_answer(usbmux, plugged):
    if plugged == "refusing":
        usbmux.plug(IPHONE, listening=False)
    assert tunnel.with_tunnel(IPHONE, lambda _sock: pytest.fail("worked with no connection")) is None


def test_the_connection_is_closed_even_when_the_work_raises(usbmux):
    """A connection left open holds the device's sshd for its login grace
    time. Asserted from the device's end, which sees the close."""
    device = usbmux.plug(IPHONE)

    def boom(_sock):
        raise RuntimeError("probe blew up")

    with pytest.raises(RuntimeError):
        tunnel.with_tunnel(IPHONE, boom)
    device.far[0].settimeout(2)
    assert device.far[0].recv(1) == b"", "the device's end is still open"


# --- forward_once: dump.py's one local port --------------------------------------


@pytest.fixture
def binds(monkeypatch):
    """Every address a socket is bound to while the test runs."""
    seen: list[object] = []
    real = socket.socket

    class Recording(real):
        def bind(self, address):
            seen.append(address)
            return super().bind(address)

    monkeypatch.setattr(tunnel.socket, "socket", Recording)
    return seen


def _round_trip(port: int, far: socket.socket) -> None:
    with socket.create_connection(("127.0.0.1", port), timeout=2) as client:
        client.sendall(b"from dump.py")
        far.settimeout(2)
        assert far.recv(64) == b"from dump.py"
        far.sendall(b"from the device")
        client.settimeout(2)
        assert client.recv(64) == b"from the device"


def test_it_listens_on_127_0_0_1_only(usbmux, binds):
    """Any address but loopback would hand the device's sshd to the network."""
    usbmux.plug(IPHONE)
    with tunnel.forward_once(IPHONE) as port:
        assert binds == [("127.0.0.1", 0)]
        assert 1024 < port < 65536


def test_it_carries_one_connection_to_the_device_named(usbmux):
    ipad, iphone = usbmux.plug(IPAD), usbmux.plug(IPHONE)
    with tunnel.forward_once(IPHONE) as port:
        _round_trip(port, iphone.far[0])
    assert (iphone.connects, ipad.connects) == ([22], [])


def test_it_accepts_one_connection_and_no_second(usbmux):
    """dump.py makes one; a second is someone else's, and gets nothing."""
    device = usbmux.plug(IPHONE)
    with tunnel.forward_once(IPHONE) as port:
        _round_trip(port, device.far[0])
        with pytest.raises(OSError):
            socket.create_connection(("127.0.0.1", port), timeout=2).close()


def test_a_device_it_can_t_reach_is_no_tunnel_before_anything_listens(usbmux, binds):
    usbmux.plug(IPHONE, listening=False)
    with pytest.raises(tunnel.PortRefused), tunnel.forward_once(IPHONE):
        pytest.fail("the block ran with no connection to the device")
    assert binds == []


@pytest.mark.parametrize("raises", [False, True], ids=["the dump ends", "the dump raises"])
def test_it_is_closed_when_the_dump_is_over(usbmux, raises):
    """The port refuses, the device's end sees the close, and no thread is
    left running: a forwarder outliving its dump is a door to root."""
    device = usbmux.plug(IPHONE)
    before = set(threading.enumerate())

    class Boom(Exception):
        pass

    try:
        with tunnel.forward_once(IPHONE) as port:
            client = socket.create_connection(("127.0.0.1", port), timeout=2)
            client.sendall(b"x")
            device.far[0].settimeout(2)
            assert device.far[0].recv(1) == b"x"
            if raises:
                raise Boom
    except Boom:
        pass
    with pytest.raises(OSError):
        socket.create_connection(("127.0.0.1", port), timeout=2).close()
    assert device.far[0].recv(1) == b"", "the device's end is still open"
    client.settimeout(2)
    assert client.recv(1) == b"", "dump.py's end is still open"
    client.close()
    assert set(threading.enumerate()) <= before, "the forwarder's thread outlived it"


def test_it_closes_with_no_connection_ever_made(usbmux):
    """A dump.py that died before connecting leaves a forwarder waiting in
    accept: the block's end must still close it."""
    device = usbmux.plug(IPHONE)
    before = set(threading.enumerate())
    with tunnel.forward_once(IPHONE) as port:
        pass
    with pytest.raises(OSError):
        socket.create_connection(("127.0.0.1", port), timeout=2).close()
    device.far[0].settimeout(2)
    assert device.far[0].recv(1) == b""
    assert set(threading.enumerate()) <= before


class TestSSHPasswordResolution:
    """Where the device's root SSH password comes from, and in what order.

    The order is the point, and it ends at nothing: Graft never sends a
    password its owner didn't enter (the owner's decision, 2026-11-28), so the stock jailbreak
    password is no fallback. Before the Keychain step, the only way to
    supply one was `GRAFT_SSH_PASS`, which a Dock-launched GUI never sees: it
    inherits the launchd environment. So decryption worked from a shell and
    silently failed from the app.
    """

    def test_the_environment_wins(self, monkeypatch):
        """A one-off run can override stored state without touching it.

        The Keychain is stubbed to a *different* value rather than to None, so
        this fails if the precedence is ever flipped.
        """
        import graft_ipa.keychain as kc

        monkeypatch.setenv("GRAFT_SSH_PASS", "from-env")
        monkeypatch.setattr(kc, "read_ssh_password", lambda udid: "from-keychain")
        assert tunnel.resolve_ssh_password("UDID-1") == "from-env"

    def test_the_keychain_is_used_when_the_environment_is_unset(self, monkeypatch):
        import graft_ipa.keychain as kc

        monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
        monkeypatch.setattr(kc, "read_ssh_password", lambda udid: "from-keychain")
        assert tunnel.resolve_ssh_password("UDID-1") == "from-keychain"

    def test_the_keychain_is_read_per_device(self, monkeypatch):
        """Keyed by UDID because the password belongs to a *device*. A single
        shared entry would send the jailbroken phone's password to whatever
        else is on the bench."""
        import graft_ipa.keychain as kc

        monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
        seen = []
        monkeypatch.setattr(
            kc, "read_ssh_password", lambda udid: seen.append(udid) or f"pw-for-{udid}"
        )
        assert tunnel.resolve_ssh_password("UDID-A") == "pw-for-UDID-A"
        assert tunnel.resolve_ssh_password("UDID-B") == "pw-for-UDID-B"
        assert seen == ["UDID-A", "UDID-B"]

    def test_nothing_entered_is_no_password_not_the_stock_one(self, monkeypatch):
        """It used to fall back to "alpine", which a check then sent, as root, to
        a phone whose owner had asked for no login at all."""
        import graft_ipa.keychain as kc

        monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
        monkeypatch.setattr(kc, "read_ssh_password", lambda udid: None)
        assert tunnel.resolve_ssh_password("UDID-1") is None
        assert not hasattr(tunnel, "DEFAULT_SSH_PASSWORD")

    def test_no_device_means_no_keychain_lookup(self, monkeypatch):
        """There is no per-device entry to read without a UDID, and asking for
        one under a None key would either raise or read a bogus account."""
        import graft_ipa.keychain as kc

        monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
        monkeypatch.setattr(
            kc, "read_ssh_password", lambda udid: pytest.fail("looked up with no udid")
        )
        assert tunnel.resolve_ssh_password(None) is None




class TestTheOneLogin:
    """`over_ssh` is the one copy of the login: the readiness check's auth test
    and frida-server version, the phone's own launcher, and Graft's copy of an
    app, all use it."""

    #: The connected socket `with_tunnel` hands the work.
    SOCK = object()

    def _capture(self, monkeypatch, *, connect_raises=False):
        seen: dict = {}

        class Client:
            def set_missing_host_key_policy(self, _p): pass
            def connect(self, *_a, **kw):
                seen.update(kw)
                if connect_raises:
                    raise OSError("Authentication failed.")
            def close(self): seen["closed"] = True

        monkeypatch.setattr(
            tunnel, "import_paramiko",
            lambda: SimpleNamespace(SSHClient=Client, AutoAddPolicy=object),
        )

        def with_tunnel(udid, work):
            seen["udid"] = udid
            return work(self.SOCK)

        monkeypatch.setattr(tunnel, "with_tunnel", with_tunnel)
        return seen

    def test_paramiko_is_handed_the_connection_and_no_port(self, monkeypatch):
        """No local port at all: the socket usbmux connected is the transport."""
        monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "hunter2")
        seen = self._capture(monkeypatch)
        tunnel.over_ssh("U", lambda _c: True)
        assert seen["sock"] is self.SOCK and seen["udid"] == "U"
        assert seen.get("port", 22) == 22

    def test_a_password_login_uses_the_device_s_password_and_no_keys(self, monkeypatch):
        monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "hunter2")
        seen = self._capture(monkeypatch)
        assert tunnel.over_ssh("U", lambda _c: "answer") == "answer"
        assert seen["password"] == "hunter2" and seen["key_filename"] is None
        assert seen["look_for_keys"] is False and seen["allow_agent"] is False
        assert seen["closed"], "the client was left open"

    def test_a_key_login_sends_no_password(self, monkeypatch):
        seen = self._capture(monkeypatch)
        tunnel.over_ssh("U", lambda _c: True, key="/home/me/.ssh/id_ed25519")
        assert seen["password"] is None and seen["key_filename"] == "/home/me/.ssh/id_ed25519"

    def test_a_key_login_tries_that_key_alone(self, monkeypatch):
        """`look_for_keys` would also offer every `~/.ssh/id_*` on this Mac, as
        root, to the device: a key the person didn't name for it."""
        seen = self._capture(monkeypatch)
        tunnel.over_ssh("U", lambda _c: True, key="/home/me/.ssh/id_ed25519")
        assert seen["look_for_keys"] is False and seen["allow_agent"] is False

    def test_a_refused_login_is_the_caller_s_failed_value(self, monkeypatch):
        monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "wrong")
        self._capture(monkeypatch, connect_raises=True)
        assert tunnel.over_ssh("U", lambda _c: True, failed=False) is False

    def test_no_paramiko_is_no_answer_not_a_refusal(self, monkeypatch):
        """Couldn't ask is not the same as refused: the readiness check reports
        the one as "not verified" and the other as "the login was rejected"."""
        monkeypatch.setattr(tunnel, "import_paramiko", lambda: None)
        assert tunnel.over_ssh("U", lambda _c: True, failed=False) is None

    @pytest.mark.parametrize("plugged", ["nothing", "refusing"])
    def test_no_connection_is_no_answer_either(self, monkeypatch, usbmux, plugged):
        """Through the real connect: no device, or one refusing port 22, is
        "couldn't ask", never the caller's `failed`."""
        if plugged == "refusing":
            usbmux.plug("U", listening=False)
        monkeypatch.setattr(tunnel, "resolve_ssh_password", lambda _u: "hunter2")
        monkeypatch.setattr(tunnel, "import_paramiko", lambda: SimpleNamespace())
        assert tunnel.over_ssh("U", lambda _c: True, failed=False) is None


def test_with_nothing_entered_the_login_opens_no_tunnel_and_tries_nothing(monkeypatch):
    """`over_ssh` with no key and no password entered: "couldn't ask", before a
    tunnel or a connection exists."""
    import graft_ipa.keychain as kc

    monkeypatch.delenv("GRAFT_SSH_PASS", raising=False)
    monkeypatch.setattr(kc, "read_ssh_password", lambda udid: None)

    def no_tunnel(*_a, **_k):
        raise AssertionError("a tunnel was opened with nothing to log in with")

    monkeypatch.setattr(tunnel, "with_tunnel", no_tunnel)
    monkeypatch.setattr(tunnel, "import_paramiko", no_tunnel)
    assert tunnel.over_ssh("UDID-1", lambda _c: "worked", failed="failed") is None
