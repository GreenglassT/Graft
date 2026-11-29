"""`graft --usbmux-connect <udid> <port>`: stdin and stdout relayed to one
port on one device, through usbmux, as ssh's ProxyCommand.

Run for real, in a subprocess, against a usbmuxd that speaks the real plist
protocol on a private socket (`tests/fake_usbmuxd.py`), so pymobiledevice3's
own code is what connects. As a ProxyCommand its stdout *is* the SSH stream:
a stray byte there breaks the session, so every case checks that nothing but
the device's bytes reach it.
"""

from __future__ import annotations

import os
import select
import subprocess
import sys
import time
from pathlib import Path

import pytest

from tests.fake_usbmuxd import fake_usbmuxd  # noqa: F401  (the fixture)

IPHONE = "00008110-0000000000PHONE1"
IPAD = "00008110-00000000000IPAD1"
GREETING = b"SSH-2.0-OpenSSH_9.7\r\n"
REPO = Path(__file__).resolve().parents[1]


def _env(tmp_path: Path, usbmuxd) -> dict[str, str]:
    return {
        "PATH": "/usr/bin:/bin",
        "HOME": str(tmp_path),
        "XDG_CONFIG_HOME": str(tmp_path / "cfg"),
        "XDG_CACHE_HOME": str(tmp_path / "cache"),
        "XDG_STATE_HOME": str(tmp_path / "state"),
        "GRAFT_NO_KEYCHAIN": "1",
        "USBMUXD_SOCKET_ADDRESS": usbmuxd.path,
    }


def _start(tmp_path: Path, usbmuxd, *args: str) -> subprocess.Popen[bytes]:
    return subprocess.Popen(
        [sys.executable, "-m", "graft_ipa", "--usbmux-connect", *args],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        env=_env(tmp_path, usbmuxd), cwd=str(REPO),
    )


def _read(stream, size: int, timeout: float = 20) -> bytes:
    """Exactly `size` bytes from `stream`, or what came before the deadline."""
    got = b""
    deadline = time.monotonic() + timeout
    while len(got) < size and time.monotonic() < deadline:
        ready, _, _ = select.select([stream], [], [], 0.2)
        if ready:
            chunk = os.read(stream.fileno(), size - len(got))
            if not chunk:
                break
            got += chunk
    return got


def _run(tmp_path: Path, usbmuxd, *args: str) -> subprocess.CompletedProcess[bytes]:
    proc = _start(tmp_path, usbmuxd, *args)
    out, err = proc.communicate(timeout=60)
    return subprocess.CompletedProcess(proc.args, proc.returncode, out, err)


def test_it_relays_both_ways_to_the_device_named_and_writes_nothing_else(tmp_path, fake_usbmuxd):
    ipad = fake_usbmuxd.plug(IPAD, greeting=b"not me\r\n")
    iphone = fake_usbmuxd.plug(IPHONE, greeting=GREETING)
    proc = _start(tmp_path, fake_usbmuxd, IPHONE, "22")
    try:
        assert _read(proc.stdout, len(GREETING)) == GREETING
        proc.stdin.write(b"client hello\n")
        proc.stdin.flush()
        # The device's echo, upper-cased: it went there and came back.
        assert _read(proc.stdout, len(b"CLIENT HELLO\n")) == b"CLIENT HELLO\n"
        proc.stdin.close()
        rest, err = proc.stdout.read(), proc.stderr.read()
        assert proc.wait(timeout=20) == 0, err
    finally:
        proc.kill()
        proc.wait()
    assert rest == b"" and err == b""
    assert (iphone.connects, ipad.connects) == ([22], [])


def test_it_ends_when_the_device_closes(tmp_path, fake_usbmuxd):
    """ssh's stdin stays open; the device hanging up is what ends it."""
    fake_usbmuxd.plug(IPHONE, greeting=GREETING, hangs_up=True)
    proc = _start(tmp_path, fake_usbmuxd, IPHONE, "22")
    try:
        assert proc.wait(timeout=30) == 0, proc.stderr.read()
        assert proc.stdout.read() == GREETING
    finally:
        proc.kill()
        proc.wait()


def test_it_reaches_the_port_asked_for(tmp_path, fake_usbmuxd):
    device = fake_usbmuxd.plug(IPHONE, greeting=GREETING, hangs_up=True)
    assert _run(tmp_path, fake_usbmuxd, IPHONE, "2222").returncode == 0
    assert device.connects == [2222]


@pytest.mark.parametrize("udid, port, plugged, said", [
    ("", "22", [IPHONE], "needs the device's UDID"),
    ("  ", "22", [IPHONE], "needs the device's UDID"),
    (IPAD, "22", [IPHONE], f"no device with UDID {IPAD} is connected"),
    # Two serials that both answer to it (dashes are ignored): neither is
    # picked, which would be "the first device" by another name.
    (IPHONE, "22", [IPHONE, IPHONE.replace("-", "")], f"more than one USB device answers to {IPHONE}"),
    (IPHONE, "0", [IPHONE], "a port from 1 to 65535"),
    (IPHONE, "65536", [IPHONE], "a port from 1 to 65535"),
], ids=["empty", "blank", "no such device", "ambiguous", "port 0", "port 65536"])
def test_it_refuses_with_a_sentence_and_nothing_on_stdout(tmp_path, fake_usbmuxd, udid, port,
                                                          plugged, said):
    devices = [fake_usbmuxd.plug(serial, greeting=GREETING) for serial in plugged]
    got = _run(tmp_path, fake_usbmuxd, udid, port)
    err = " ".join(got.stderr.decode().split())
    assert got.returncode != 0 and said in err, err
    assert got.stdout == b""
    assert all(d.connects == [] for d in devices), "it connected anyway"


@pytest.mark.parametrize("args", [["UDID", "ssh"], ["UDID"]], ids=["a port that isn't a number", "no port"])
def test_a_malformed_command_is_a_usage_error_on_stderr(tmp_path, fake_usbmuxd, args):
    got = _run(tmp_path, fake_usbmuxd, *args)
    assert got.returncode == 2 and got.stdout == b"" and got.stderr


def test_a_device_refusing_the_port_says_so(tmp_path, fake_usbmuxd):
    device = fake_usbmuxd.plug(IPHONE, listening=False)
    got = _run(tmp_path, fake_usbmuxd, IPHONE, "22")
    err = " ".join(got.stderr.decode().split())
    assert got.returncode != 0 and f"{IPHONE} refused a connection on port 22" in err, err
    assert got.stdout == b"" and device.connects == [22]


def test_no_usbmuxd_says_so(tmp_path, fake_usbmuxd):
    fake_usbmuxd.path = str(tmp_path / "nothing-listens-here.sock")
    got = _run(tmp_path, fake_usbmuxd, IPHONE, "22")
    assert got.returncode != 0 and b"usbmuxd" in got.stderr and got.stdout == b""


def test_describe_lists_it(contract):
    assert "--usbmux-connect" in contract["flags"]
