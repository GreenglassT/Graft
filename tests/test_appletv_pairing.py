"""`appletv.pairing`: the manual-pairing browse, the address order, the PIN
exchange and the record save, against stand-ins (nothing is browsed or
dialed: the device guard refuses both)."""

from __future__ import annotations

import asyncio
import base64
import builtins
import logging
import os
import threading
from dataclasses import dataclass, field
from typing import ClassVar

import pytest

from graft_ipa.appletv import pairing, records

PIN = "123456"
IDENT = "Example-Pairing-1"


@dataclass
class Addr:
    """pymobiledevice3's `bonjour.Address`."""

    ip: str
    iface: str | None

    @property
    def full_ip(self) -> str:
        if self.iface and self.ip.lower().startswith("fe80:"):
            return f"{self.ip}%{self.iface}"
        return self.ip


@dataclass
class Answer:
    """pymobiledevice3's `bonjour.ServiceInstance`."""

    instance: str
    host: str | None
    port: int
    addresses: list[Addr] = field(default_factory=list)
    properties: dict[str, str] = field(default_factory=dict)


# --- the address order ------------------------------------------------------

def test_ipv4_first_then_global_ipv6_then_link_local_on_a_real_interface() -> None:
    got = pairing.order_addresses([
        Addr("fe80::1", "en0"),
        Addr("2001:db8::5", "en0"),
        Addr("192.0.2.10", "en0"),
        Addr("fe80::2", "lo0"),
        Addr("192.0.2.11", "en1"),
    ])
    assert got == ["192.0.2.10", "192.0.2.11", "2001:db8::5", "fe80::1%en0"]


@pytest.mark.parametrize("iface", ["lo0", "awdl0", "llw0", None, ""])
def test_a_link_local_address_on_loopback_awdl_llw_or_no_interface_is_never_used(iface) -> None:
    assert pairing.order_addresses([Addr("fe80::9", iface), Addr("192.0.2.10", "en0")]) == ["192.0.2.10"]


def test_an_ipv4_link_local_address_comes_last_and_duplicates_once() -> None:
    got = pairing.order_addresses([Addr("169.254.3.4", "en0"), Addr("192.0.2.10", "en0"),
                                   Addr("192.0.2.10", "en0"), Addr("not an address", "en0")])
    assert got == ["192.0.2.10", "169.254.3.4"]


# --- the browse -------------------------------------------------------------

def _answer(name="Example TV", ident=IDENT, port=49153, addrs=None):
    addrs = [Addr("192.0.2.10", "en0")] if addrs is None else addrs
    return Answer(f"{name}._remotepairing-manual-pairing._tcp.local.", "example.local", port,
                  list(addrs), {"name": name, "identifier": ident})


def test_one_entry_per_tv_with_its_name_and_addresses_in_order() -> None:
    answers = [
        _answer(addrs=[Addr("fe80::1", "en0")]),
        _answer(addrs=[Addr("192.0.2.10", "en0")]),
        _answer(name="Example TV 2", ident="Example-Pairing-2", addrs=[Addr("192.0.2.20", "en0")]),
    ]
    seen: list[float] = []

    async def browse(timeout):
        seen.append(timeout)
        return answers

    found = asyncio.run(pairing.find_waiting(browse=browse, seconds=5.0))
    assert seen == [5.0]
    assert found == [
        pairing.WaitingTV(name="Example TV", identifier=IDENT, port=49153,
                          addresses=["192.0.2.10", "fe80::1%en0"]),
        pairing.WaitingTV(name="Example TV 2", identifier="Example-Pairing-2", port=49153,
                          addresses=["192.0.2.20"]),
    ]


def test_an_answer_without_a_name_or_identifier_or_address_is_skipped() -> None:
    async def browse(timeout):
        return [Answer("x", None, 1, [Addr("192.0.2.1", "en0")], {"name": "No id"}),
                Answer("y", None, 1, [], {"name": "No address", "identifier": "Y-1"}),
                _answer()]

    found = asyncio.run(pairing.find_waiting(browse=browse))
    assert [t.identifier for t in found] == [IDENT]


def test_the_browse_can_be_narrowed_to_one_name() -> None:
    async def browse(timeout):
        return [_answer(), _answer(name="Example TV 2", ident="Example-Pairing-2")]

    found = asyncio.run(pairing.find_waiting(browse=browse, name="Example TV 2"))
    assert [t.name for t in found] == ["Example TV 2"]


# --- pairing, with a stand-in service ---------------------------------------

class FakeService:
    """The manual-pairing service's shape: `open_stream`, then `connect`,
    which asks for the PIN (`ask_pin`) and ends with pymobiledevice3's
    RemotePairingCompletedError once the record is saved."""

    dead: ClassVar[set[str]] = set()
    made: ClassVar[list[FakeService]] = []
    behaviour = "pair"

    def __init__(self, identifier, host, port, *, connect_timeout=None, ask_pin=None):
        self.identifier, self.host, self.port = identifier, host, port
        self.connect_timeout, self.ask_pin = connect_timeout, ask_pin
        self.closed = False
        FakeService.made.append(self)

    async def open_stream(self):
        if self.host in FakeService.dead:
            raise OSError("no route")

    async def connect(self, autopair=True):
        from pymobiledevice3.exceptions import PairingError, RemotePairingCompletedError

        if FakeService.behaviour == "refuse-before-pin":
            raise PairingError("pairing is not allowed now")
        if FakeService.behaviour == "already-trusted":
            return  # pair-verify passed with the record here: nothing written
        if FakeService.behaviour == "hang-before-pin":
            await asyncio.sleep(3600)
        if FakeService.behaviour == "protocol-error-before-pin":
            from pymobiledevice3.exceptions import ProtocolError

            raise ProtocolError("garbled handshake")
        if FakeService.behaviour == "connection-error-before-pin":
            from pymobiledevice3.exceptions import ConnectionTerminatedError

            raise ConnectionTerminatedError()
        pin = await self.ask_pin("Example TV")
        if FakeService.behaviour == "hang-after-pin":
            await asyncio.sleep(3600)
        if FakeService.behaviour == "json-error-after-pin":
            import json

            json.loads("{not json")
        if FakeService.behaviour == "write-then-fail":
            records.ensure_folder()
            records.record_path(self.identifier).write_bytes(b"half-made record")
            raise PairingError("the TV went away after the record was saved")
        if FakeService.behaviour == "drop-after-pin":
            raise KeyError(6)  # pymobiledevice3's error TLV with no proof, for a wrong PIN
        if pin != PIN:
            raise PairingError("Pair-Setup failed: authentication")
        records.ensure_folder()
        records.record_path(self.identifier).write_bytes(b"record")
        raise RemotePairingCompletedError()

    async def close(self):
        self.closed = True


@pytest.fixture(autouse=True)
def _fresh_fake():
    FakeService.dead, FakeService.made, FakeService.behaviour = set(), [], "pair"


def _tv(*hosts):
    return pairing.WaitingTV(name="Example TV", identifier=IDENT, port=49153,
                             addresses=list(hosts or ["192.0.2.10"]))


def _pair(tv, pin=PIN, **kwargs):
    shown: list[str] = []

    async def read_pin(name):
        return pin

    result = asyncio.run(pairing.pair(tv, read_pin=read_pin, on_pin_shown=shown.append,
                                      service_factory=FakeService, **kwargs))
    return result, shown


def test_pairing_tries_each_address_saves_the_record_and_says_when_the_pin_is_up() -> None:
    FakeService.dead = {"192.0.2.10"}
    result, shown = _pair(_tv("192.0.2.10", "192.0.2.11"))
    assert result == pairing.Paired(pairing_id=IDENT, name="Example TV", host="192.0.2.11",
                                    wrote=True)
    assert shown == ["Example TV"]
    assert [s.host for s in FakeService.made] == ["192.0.2.10", "192.0.2.11"]
    assert FakeService.made[1].connect_timeout == pairing.CONNECT_SECONDS == 3.0
    assert records.record_path(IDENT).exists()
    assert all(s.closed for s in FakeService.made[1:])


def test_no_address_answering_is_unreachable() -> None:
    FakeService.dead = {"192.0.2.10"}
    with pytest.raises(pairing.TVUnreachable):
        _pair(_tv("192.0.2.10"))


def test_a_wrong_pin_is_refused_and_leaves_no_record() -> None:
    with pytest.raises(pairing.PinRefused) as e:
        _pair(_tv(), pin="654321")
    assert str(e.value) == "The Apple TV didn't accept that PIN. Try again with the number the TV shows now."
    assert not records.record_path(IDENT).exists()


def test_an_exchange_that_breaks_after_the_pin_is_a_refusal_too() -> None:
    FakeService.behaviour = "drop-after-pin"
    with pytest.raises(pairing.PinRefused):
        _pair(_tv())


def test_a_tv_that_refuses_before_the_pin_is_a_refusal() -> None:
    FakeService.behaviour = "refuse-before-pin"
    with pytest.raises(pairing.PinRefused):
        _pair(_tv())


@pytest.mark.parametrize("pin", ["12a456", "", "1" * 20, "12 34"])
def test_a_pin_that_isn_t_digits_is_refused_before_it_is_sent(pin) -> None:
    with pytest.raises(pairing.PinRefused):
        _pair(_tv(), pin=pin)


def test_a_pin_not_typed_in_time_times_out(monkeypatch) -> None:
    monkeypatch.setattr(pairing, "PIN_SECONDS", 0.05)

    async def never(name):
        await asyncio.sleep(3600)

    with pytest.raises(pairing.PairingTimedOut, match=r"Pairing timed out\."):
        asyncio.run(pairing.pair(_tv(), read_pin=never, service_factory=FakeService))


def test_the_pin_limit_is_two_minutes() -> None:
    assert pairing.PIN_SECONDS == 120.0


def test_the_pin_is_never_logged(caplog) -> None:
    caplog.set_level(logging.DEBUG)
    _pair(_tv())
    assert PIN not in caplog.text


# --- reading the PIN: one line on stdin -------------------------------------

def test_the_pin_is_read_as_one_line_and_trimmed() -> None:
    r, w = os.pipe()
    os.write(w, b"  123456 \nrest\n")
    with os.fdopen(r, "r") as stream:
        assert asyncio.run(pairing.read_pin_line(stream)) == PIN
    os.close(w)


def test_stdin_closed_with_no_pin_is_a_cancel() -> None:
    r, w = os.pipe()
    os.close(w)
    with os.fdopen(r, "r") as stream, pytest.raises(pairing.PairingCancelled):
        asyncio.run(pairing.read_pin_line(stream))


def test_the_reader_is_a_daemon_thread_so_an_abandoned_read_can_t_hold_exit() -> None:
    r, w = os.pipe()
    before = set(threading.enumerate())

    async def go():
        with pytest.raises(TimeoutError):
            await asyncio.wait_for(pairing.read_pin_line(os.fdopen(r, "r", closefd=False)), 0.05)

    asyncio.run(go())
    new = [t for t in threading.enumerate() if t not in before]
    assert new and all(t.daemon for t in new)
    os.close(w)
    os.close(r)


# --- the PIN step inside pymobiledevice3's pairing --------------------------

def _consent_service(ask_pin, response):
    from pymobiledevice3.remote.pair_setup import (
        PairingDataComponentTLV8,
        PairingDataComponentTLVBuf,
        PairingDataComponentType,
    )

    service = pairing.manual_pairing_service(IDENT, "192.0.2.10", 49153, ask_pin=ask_pin)
    service.handshake_info = {"peerDeviceInfo": {"identifier": IDENT, "model": "AppleTV14,1"}}
    sent: list[dict] = []

    async def send(data):
        sent.append(data)

    async def receive():
        return response

    service._send_pairing_data = send
    service._receive_plain_response = receive
    tlv = PairingDataComponentTLVBuf.build([
        PairingDataComponentTLV8(PairingDataComponentType.PUBLIC_KEY, b"pk"),
        PairingDataComponentTLV8(PairingDataComponentType.SALT, b"salt"),
    ])
    return service, sent, base64.b64encode(tlv).decode()


def test_the_pin_comes_from_graft_never_from_input(monkeypatch) -> None:
    def no_input(*_a):
        raise AssertionError("pymobiledevice3's input() was called")

    monkeypatch.setattr(builtins, "input", no_input)
    asked: list[str] = []

    async def ask_pin(name):
        asked.append(name)
        return PIN

    service, sent, data = _consent_service(ask_pin, None)

    async def receive():
        return {"event": {"_0": {"pairingData": {"_0": {"data": data}}}}}

    service._receive_plain_response = receive
    result = asyncio.run(service._request_pair_consent())
    assert (result.public_key, result.salt, result.pin) == (b"pk", b"salt", PIN)
    assert asked and sent[0]["kind"] == "setupManualPairing"
    assert PIN not in repr(sent)


def test_a_tv_that_rejects_the_pairing_raises_pymobiledevice3_s_pairing_error() -> None:
    from pymobiledevice3.exceptions import PairingError

    async def ask_pin(name):
        raise AssertionError("no PIN is asked for a rejected pairing")

    response = {"event": {"_0": {"pairingRejectedWithError": {"wrappedError": {"userInfo": {
        "NSLocalizedDescription": "not now"}}}}}}
    service, _, _ = _consent_service(ask_pin, response)
    with pytest.raises(PairingError, match="not now"):
        asyncio.run(service._request_pair_consent())


def test_the_pin_service_saves_its_record_in_graft_s_folder() -> None:
    async def ask_pin(name):
        return PIN

    service = pairing.manual_pairing_service(IDENT, "192.0.2.10", 49153, ask_pin=ask_pin)
    assert service.pair_record_path == records.record_path(IDENT)


# --- a failed attempt never removes a record it didn't write -----------------
#
# A spoofed Bonjour answer, another device at that address, or a network
# hiccup must not wipe a TV's working pairing: only a record written during
# this attempt is removed when the attempt fails.

def _existing_record() -> bytes:
    records.ensure_folder()
    body = b"working record"
    records.record_path(IDENT).write_bytes(body)
    return body


@pytest.mark.parametrize("behaviour", ["refuse-before-pin", "drop-after-pin"])
def test_a_record_that_was_there_before_survives_a_failed_attempt(behaviour) -> None:
    body = _existing_record()
    FakeService.behaviour = behaviour
    with pytest.raises(pairing.PinRefused):
        _pair(_tv())
    assert records.record_path(IDENT).read_bytes() == body


def test_a_record_that_was_there_before_survives_a_wrong_pin() -> None:
    body = _existing_record()
    with pytest.raises(pairing.PinRefused):
        _pair(_tv(), pin="654321")
    assert records.record_path(IDENT).read_bytes() == body


def test_a_record_that_was_there_before_survives_a_connection_error() -> None:
    body = _existing_record()
    FakeService.behaviour = "connection-error-before-pin"
    with pytest.raises(pairing.TVUnreachable):
        _pair(_tv())
    assert records.record_path(IDENT).read_bytes() == body


def test_a_record_written_during_a_failed_attempt_is_removed() -> None:
    FakeService.behaviour = "write-then-fail"
    with pytest.raises(pairing.PinRefused):
        _pair(_tv())
    assert not records.record_path(IDENT).exists()


def test_a_record_rewritten_during_a_failed_attempt_is_removed() -> None:
    _existing_record()
    FakeService.behaviour = "write-then-fail"
    with pytest.raises(pairing.PinRefused):
        _pair(_tv())
    assert not records.record_path(IDENT).exists()


# --- answers that disagree aren't pooled -------------------------------------

def test_two_answers_with_one_identifier_but_another_port_stay_separate() -> None:
    async def browse(timeout):
        return [_answer(addrs=[Addr("192.0.2.10", "en0")]),
                _answer(port=40000, addrs=[Addr("198.51.100.66", "en0")])]

    found = asyncio.run(pairing.find_waiting(browse=browse))
    assert [(t.port, t.addresses) for t in found] == [
        (49153, ["192.0.2.10"]), (40000, ["198.51.100.66"]),
    ]


def test_two_answers_with_one_identifier_but_another_name_stay_separate() -> None:
    async def browse(timeout):
        return [_answer(addrs=[Addr("192.0.2.10", "en0")]),
                _answer(name="Not the TV", addrs=[Addr("198.51.100.66", "en0")])]

    found = asyncio.run(pairing.find_waiting(browse=browse))
    assert [(t.name, t.addresses) for t in found] == [
        ("Example TV", ["192.0.2.10"]), ("Not the TV", ["198.51.100.66"]),
    ]



# --- what a pairing reports (review P2, P5) ----------------------------------

def test_a_tv_that_still_trusts_the_record_writes_nothing_and_says_so() -> None:
    records.ensure_folder()
    records.record_path(IDENT).write_bytes(b"working")
    FakeService.behaviour = "already-trusted"
    result, _ = _pair(_tv())
    assert result.wrote is False and result.host == "192.0.2.10"
    assert records.record_path(IDENT).read_bytes() == b"working"


def test_a_waiting_tv_can_be_picked_by_its_identifier() -> None:
    async def browse(timeout):
        return [_answer(), _answer(ident="Example-Pairing-2", addrs=[Addr("192.0.2.20", "en0")])]

    found = asyncio.run(pairing.find_waiting(browse=browse, name="Example-Pairing-2"))
    assert [t.identifier for t in found] == ["Example-Pairing-2"]



# --- every step of the exchange has a limit, and every error has words (P6, P7)

def test_a_tv_that_goes_quiet_before_the_pin_is_unreachable(monkeypatch) -> None:
    monkeypatch.setattr(pairing, "EXCHANGE_SECONDS", 0.05)
    FakeService.behaviour = "hang-before-pin"
    with pytest.raises(pairing.TVUnreachable):
        _pair(_tv())


def test_a_tv_that_goes_quiet_after_the_pin_times_out(monkeypatch) -> None:
    monkeypatch.setattr(pairing, "EXCHANGE_SECONDS", 0.05)
    FakeService.behaviour = "hang-after-pin"
    with pytest.raises(pairing.PairingTimedOut):
        _pair(_tv())


def test_the_pin_wait_itself_isn_t_cut_short_by_the_exchange_limit(monkeypatch) -> None:
    monkeypatch.setattr(pairing, "EXCHANGE_SECONDS", 0.05)

    async def slow_pin(name):
        await asyncio.sleep(0.2)
        return PIN

    result = asyncio.run(pairing.pair(_tv(), read_pin=slow_pin, service_factory=FakeService))
    assert result.wrote


def test_a_garbled_exchange_before_the_pin_is_unreachable() -> None:
    FakeService.behaviour = "protocol-error-before-pin"
    with pytest.raises(pairing.TVUnreachable):
        _pair(_tv())


def test_a_garbled_exchange_after_the_pin_is_a_refusal() -> None:
    FakeService.behaviour = "json-error-after-pin"
    with pytest.raises(pairing.PinRefused):
        _pair(_tv())


def test_an_identifier_graft_can_t_name_a_file_by_is_said_so() -> None:
    tv = pairing.WaitingTV(name="Example TV", identifier="../escape", port=49153,
                           addresses=["192.0.2.10"])

    async def read_pin(name):
        return PIN

    with pytest.raises(pairing.UnusableTV, match="Example TV"):
        asyncio.run(pairing.pair(tv, read_pin=read_pin))


# --- loopback is never dialed (P8) --------------------------------------------

@pytest.mark.parametrize("addr", [Addr("127.0.0.1", "en0"), Addr("::1", None), Addr("192.0.2.9", "lo0"),
                                  Addr("2001:db8::9", "awdl0")])
def test_loopback_and_off_network_interfaces_are_never_dialed(addr) -> None:
    assert pairing.order_addresses([addr, Addr("192.0.2.10", "en0")]) == ["192.0.2.10"]
