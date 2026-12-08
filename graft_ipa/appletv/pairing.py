"""Pairing an Apple TV over Wi-Fi (spec §2.1).

With Settings › Remotes and Devices › Remote App and Devices open, a TV
advertises `_remotepairing-manual-pairing._tcp` on the local network. Graft
finds it (`find_waiting`), connects to the first of its addresses that
answers (`order_addresses`), and runs pymobiledevice3's manual pairing: the
TV shows a 6-digit PIN, the person types it, and the pair record is saved
in Graft's own folder (`records`).

The PIN comes from `read_pin`, an async callable: in the CLI, one line on
stdin (`read_pin_line`), typed in the app's sheet or in Terminal. It is
never an argument (it would show in `ps`), never logged and never in an
event. pymobiledevice3 asks for it with a blocking `input()` on stdout,
which would hold the event loop (and a Stop) for as long as the person
takes and print into the JSON stream, so its one consent step is replaced
(`_PinPairing._request_pair_consent`), the rest of its exchange untouched.
tests/test_dependency_caps.py checks the private steps it relies on.

Address order (Phase 0's first pairing timed out on a link-local address
scoped to `lo0`): IPv4 first, then global IPv6, then link-local only on a
real interface, never `lo0`, `awdl*` or `llw*`.
"""

from __future__ import annotations

import asyncio
import contextlib
import ipaddress
import re
import sys
import threading
from collections.abc import Awaitable, Callable, Iterable
from dataclasses import dataclass
from typing import Any, TextIO

from . import records

#: How long the manual-pairing browse listens.
BROWSE_SECONDS = 5.0
#: How long each address may take to accept the connection.
CONNECT_SECONDS = 3.0
#: How long the person has to type the PIN. The TV closes its PIN itself.
PIN_SECONDS = 120.0
#: How long the exchange may take before the PIN is asked for, and again
#: after it's sent (handshake, verify, setup, the record): the PIN wait has
#: its own limit (review P6).
EXCHANGE_SECONDS = 30.0

_PIN = re.compile(r"[0-9]{4,8}")
#: Interfaces a link-local address is never dialed on: loopback, Apple
#: Wireless Direct Link and its low-latency sibling.
_NOT_A_NETWORK = ("lo", "awdl", "llw")


class PairingProblem(Exception):
    """A pairing that didn't happen, in words for the person."""


class NoTVWaiting(PairingProblem):
    def __init__(self) -> None:
        super().__init__(
            "No Apple TV is waiting to pair. On the TV, open Settings › Remotes and Devices › "
            "Remote App and Devices, and keep it open. The Mac and the TV need to be on the same "
            "network."
        )


class PinRefused(PairingProblem):
    def __init__(self) -> None:
        super().__init__(
            "The Apple TV didn't accept that PIN. Try again with the number the TV shows now."
        )


class PairingTimedOut(PairingProblem):
    def __init__(self) -> None:
        super().__init__("Pairing timed out.")


class PairingCancelled(PairingProblem):
    def __init__(self) -> None:
        super().__init__("Pairing was canceled before a PIN was entered.")


class UnusableTV(PairingProblem):
    def __init__(self, name: str) -> None:
        super().__init__(
            f"{name} sent an identifier Graft can't use, so Graft can't pair with it."
        )


class TVUnreachable(PairingProblem):
    def __init__(self, name: str) -> None:
        super().__init__(
            f"Couldn't reach {name}. Make sure it's on and on the same network as this Mac."
        )


@dataclass(frozen=True)
class WaitingTV:
    """A TV showing its pairing screen."""

    name: str
    identifier: str
    port: int
    addresses: list[str]


@dataclass(frozen=True)
class Paired:
    pairing_id: str
    name: str
    #: The address the PIN exchange happened at: the first tunnel goes there,
    #: not to whoever answers a browse (review P5).
    host: str = ""
    #: Whether this attempt wrote the record. False when the TV still trusted
    #: the one already here, which a failure after this never removes (P2).
    wrote: bool = False


def order_addresses(addresses: Iterable[Any]) -> list[str]:
    """The addresses to dial, best first: each `bonjour.Address` as a host
    string (`full_ip`, scoped for link-local), IPv4 first, then global IPv6,
    then link-local on a real interface; the advertised order within each,
    each once, and nothing that isn't an address."""
    groups: tuple[list[str], list[str], list[str]] = ([], [], [])
    seen: set[str] = set()
    for address in addresses:
        ip, iface = getattr(address, "ip", ""), getattr(address, "iface", None) or ""
        try:
            parsed = ipaddress.ip_address(str(ip).split("%", 1)[0])
        except ValueError:
            continue
        # Never this Mac itself, nor an answer heard on loopback, AWDL or its
        # low-latency sibling, whatever the address (review P8).
        if parsed.is_loopback or iface.startswith(_NOT_A_NETWORK):
            continue
        if parsed.is_link_local:
            if not iface:
                continue
            host = f"{parsed}%{iface}" if parsed.version == 6 else str(parsed)
            group = 2
        else:
            host, group = str(parsed), 0 if parsed.version == 4 else 1
        if host not in seen:
            seen.add(host)
            groups[group].append(host)
    return [*groups[0], *groups[1], *groups[2]]


async def find_waiting(
    *, browse: Callable[..., Awaitable[list[Any]]] | None = None,
    seconds: float = BROWSE_SECONDS, name: str | None = None,
) -> list[WaitingTV]:
    """The TVs showing their pairing screen, one per identifier, in the order
    they answered. `name` keeps only the TV that calls itself that."""
    if browse is None:
        from pymobiledevice3.bonjour import browse_remotepairing_manual_pairing as browse
    answers = await browse(timeout=seconds)
    # Answers are pooled only when they agree on the identifier, the name
    # and the port: a TV on IPv4 and IPv6 answers once per address with the
    # same three. One that disagrees (a spoofed answer, another device
    # reusing the identifier) is a candidate of its own, so it can't add its
    # address to a real TV's list.
    found: dict[tuple[str, str, int], list[Any]] = {}
    for answer in answers:
        props = getattr(answer, "properties", None) or {}
        tv_name, ident = props.get("name"), props.get("identifier")
        if not isinstance(tv_name, str) or not isinstance(ident, str) or not tv_name or not ident:
            continue
        # `name` is the TV's name, or its identifier: two TVs can share a name.
        if name is not None and name not in (tv_name, ident):
            continue
        found.setdefault((ident, tv_name, int(answer.port)), []).extend(
            getattr(answer, "addresses", None) or []
        )
    out = []
    for (ident, tv_name, port), addrs in found.items():
        ordered = order_addresses(addrs)
        if ordered:
            out.append(WaitingTV(name=tv_name, identifier=ident, port=port, addresses=ordered))
    return out


async def read_pin_line(stream: TextIO | None = None) -> str:
    """One line from `stream` (stdin), trimmed: the PIN.

    Read on a daemon thread, so the event loop keeps running (a Stop lands)
    and an abandoned read can't hold the process at exit. A closed stdin is
    a cancel (`PairingCancelled`)."""
    stream = sys.stdin if stream is None else stream
    loop = asyncio.get_running_loop()
    answer: asyncio.Future[str] = loop.create_future()

    def deliver(line: str | BaseException) -> None:
        if answer.done():
            return
        if isinstance(line, BaseException):
            answer.set_exception(line)
        else:
            answer.set_result(line)

    def read() -> None:
        try:
            line: str | BaseException = stream.readline()
        except Exception as e:  # a stream closed under the read
            line = e
        with contextlib.suppress(RuntimeError):  # the loop has gone
            loop.call_soon_threadsafe(deliver, line)

    threading.Thread(target=read, name="graft-pin", daemon=True).start()
    line = await answer
    if not line:
        raise PairingCancelled()
    return line.strip()


def _pin_class() -> type:
    """pymobiledevice3's manual pairing with records in Graft's folder
    (`records`), its PIN asked of Graft's `ask_pin`."""
    global _PIN_CLASS
    if _PIN_CLASS is not None:
        return _PIN_CLASS
    from pymobiledevice3.exceptions import PairingError
    from pymobiledevice3.remote.pair_setup import (
        PairingDataComponentTLV8,
        PairingDataComponentTLVBuf,
        PairingDataComponentType,
        describe_pairing_error,
    )
    from pymobiledevice3.remote.tunnel_service import PIN_PAIRING_MODELS, PairConsentResult

    _, base = records._classes()

    class _PinPairing(base):
        ask_pin: Callable[[str], Awaitable[str]]
        tv_name = "the Apple TV"

        async def _request_pair_consent(self) -> Any:
            """pymobiledevice3 11.61's step, with the PIN from `ask_pin`
            instead of `input()`."""
            import platform

            tlv = PairingDataComponentTLVBuf.build([
                PairingDataComponentTLV8(PairingDataComponentType.METHOD, b"\x00"),
                PairingDataComponentTLV8(PairingDataComponentType.STATE, b"\x01"),
            ])
            await self._send_pairing_data({
                "data": tlv,
                "kind": "setupManualPairing",
                "sendingHost": platform.node(),
                "startNewSession": True,
            })
            response = (await self._receive_plain_response())["event"]["_0"]
            ask = False
            if "pairingRejectedWithError" in response:
                raise PairingError(
                    response["pairingRejectedWithError"]["wrappedError"]["userInfo"]["NSLocalizedDescription"]
                )
            if "awaitingUserConsent" in response:
                pairing_data = await self._receive_pairing_data()
            else:
                # tvOS: no consent dialog; the pairing data comes at once, and
                # the TV shows a PIN.
                pairing_data = self._decode_bytes_if_needed(response["pairingData"]["_0"]["data"])
                ask = any(model in self.remote_device_model for model in PIN_PAIRING_MODELS)
            data = self.decode_tlv(PairingDataComponentTLVBuf.parse(pairing_data))
            if PairingDataComponentType.ERROR in data:
                raise PairingError(describe_pairing_error(data))
            pin = await self.ask_pin(self.tv_name) if ask else None
            return PairConsentResult(
                public_key=data[PairingDataComponentType.PUBLIC_KEY],
                salt=data[PairingDataComponentType.SALT],
                pin=pin,
            )

    _PIN_CLASS = _PinPairing
    return _PIN_CLASS


_PIN_CLASS: type | None = None


def manual_pairing_service(
    identifier: str, host: str, port: int, *, connect_timeout: float | None = None,
    ask_pin: Callable[[str], Awaitable[str]],
) -> Any:
    """The manual-pairing service to `identifier` at `host`:`port`, its
    record saved in Graft's folder and its PIN asked of `ask_pin`."""
    service = _pin_class()(records._check_identifier(identifier), host, port,
                           connect_timeout=connect_timeout)
    service.ask_pin = ask_pin
    return service


class _PinTimedOut(Exception):
    pass


def _record_stamp(pairing_id: str) -> tuple[int, int, int] | None:
    """(inode, size, mtime in ns) of the record at `pairing_id`'s path, or
    None when there's none: whether a write happened since it was taken."""
    try:
        info = records.record_path(pairing_id).stat()
    except (OSError, ValueError):
        return None
    return info.st_ino, info.st_size, info.st_mtime_ns


async def pair(
    tv: WaitingTV, *, read_pin: Callable[[str], Awaitable[str]],
    on_pin_shown: Callable[[str], None] | None = None,
    service_factory: Callable[..., Any] = manual_pairing_service,
) -> Paired:
    """Pair with `tv`. `on_pin_shown(name)` is told when the TV shows its
    PIN, just before `read_pin(name)` is awaited (for `PIN_SECONDS` at
    most). Returns once the record is saved in Graft's folder."""
    from pymobiledevice3.exceptions import (
        ConnectionTerminatedError,
        PairingError,
        PyMobileDevice3Exception,
        RemotePairingCompletedError,
    )

    entered = False
    #: The exchange's limit, paused while the person reads the PIN (P6).
    limit: dict[str, Any] = {}
    # What was at the record's path before this attempt: a failure removes
    # only a record this attempt wrote, never one that was already there (a
    # TV's working pairing, which a spoofed answer, another device at that
    # address or a dropped connection must not wipe). A stale record goes
    # only when a later pairing replaces it, or with Forget.
    before = _record_stamp(tv.identifier)

    def drop_if_written() -> None:
        now = _record_stamp(tv.identifier)
        if now is not None and now != before:
            records.drop_record(tv.identifier)

    async def ask_pin(_name: str) -> str:
        nonlocal entered
        if on_pin_shown is not None:
            on_pin_shown(tv.name)
        timer = limit.get("timer")
        if timer is not None:
            timer.reschedule(None)
        try:
            pin = await asyncio.wait_for(read_pin(tv.name), PIN_SECONDS)
        except TimeoutError:
            raise _PinTimedOut() from None
        pin = (pin or "").strip()
        if not _PIN.fullmatch(pin):
            raise PinRefused()
        entered = True
        if timer is not None:
            timer.reschedule(asyncio.get_running_loop().time() + EXCHANGE_SECONDS)
        return pin

    for host in tv.addresses:
        try:
            service = service_factory(tv.identifier, host, tv.port,
                                      connect_timeout=CONNECT_SECONDS, ask_pin=ask_pin)
        except ValueError:
            # An identifier that isn't a plain name can't name its record.
            raise UnusableTV(tv.name) from None
        try:
            await service.open_stream()
        except (OSError, TimeoutError):
            with contextlib.suppress(Exception):
                await service.close()
            continue
        try:
            async with asyncio.timeout(EXCHANGE_SECONDS) as timer:
                limit["timer"] = timer
                await service.connect(autopair=True)
        except RemotePairingCompletedError:
            pass  # the TV closes the connection once the record is saved
        except _PinTimedOut:
            raise PairingTimedOut() from None
        except PinRefused:
            raise
        except TimeoutError:
            # The exchange went quiet: before the PIN, the TV isn't there;
            # after it, the pairing timed out.
            if entered:
                drop_if_written()
                raise PairingTimedOut() from None
            raise TVUnreachable(tv.name) from None
        except PairingError:
            if entered:
                drop_if_written()
            raise PinRefused() from None
        except (KeyError, AssertionError, ValueError, ConnectionTerminatedError,
                asyncio.IncompleteReadError, PyMobileDevice3Exception, OSError):
            # A wrong PIN ends pymobiledevice3's exchange with an error TLV
            # where the proof should be, or a closed connection; anything
            # garbled (ProtocolError, bad JSON) reads the same (review P7).
            if entered:
                drop_if_written()
                raise PinRefused() from None
            raise TVUnreachable(tv.name) from None
        finally:
            with contextlib.suppress(Exception):
                await service.close()
        now = _record_stamp(tv.identifier)
        return Paired(pairing_id=tv.identifier, name=tv.name, host=host,
                      wrote=now is not None and now != before)
    raise TVUnreachable(tv.name)
