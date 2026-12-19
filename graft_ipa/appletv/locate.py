"""Reaching a paired Apple TV (spec §2.2).

A paired TV advertises `_remotepairing._tcp` on the local network. Its
answer carries an opaque identifier and an `authTag` derived from the
`altIRK` the TV gave this Mac when it paired (`peer_alt_irk` in the record),
so a TV is recognized without connecting to anything else.

`connect` tries the TV's last address first (`devices_seen` `address` and
`port`, under a second on Phase 0's TV), then browses for up to
`BROWSE_SECONDS` and dials the addresses of the answer whose `authTag`
matches, best first (`pairing.order_addresses`). The address that worked is
saved for next time.

A TV that answers pair-verify with an error (reset, or this Mac removed
under Remote App and Devices) raises `TVNoLongerTrusts`. Its record is kept:
a refusal alone could come from an impostor at the TV's address, so the
record goes only when a later pairing replaces it, or with Forget.

`reachable` is `--devices`' question: which paired TVs answered a short
browse. It connects to nothing. `answers_at_last_address` is the other way
`connect` finds a TV, asked alone: one short attempt at the TV's last
address, for the check before `--resign-tv` signs anything.
"""

from __future__ import annotations

import asyncio
import contextlib
from collections.abc import AsyncIterator, Callable
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from .. import devices_seen
from . import records
from .pairing import PairingProblem, TVUnreachable, order_addresses

#: How long the last address may take to accept the connection.
LAST_ADDRESS_SECONDS = 3.0
#: How long a connection, pair-verify included, may take at one address.
VERIFY_SECONDS = 10.0
#: How long the fallback browse listens.
BROWSE_SECONDS = 5.0
#: How long `--devices`' browse listens.
REACHABLE_SECONDS = 2.0

__all__ = [
    "BROWSE_SECONDS", "LAST_ADDRESS_SECONDS", "REACHABLE_SECONDS", "Found", "NotPaired",
    "PairingProblem", "answers_at_last_address", "probe",
    "TVNoLongerTrusts", "TVUnreachable", "connect", "provider_factory", "reachable", "session",
]


class TVNoLongerTrusts(PairingProblem):
    def __init__(self, name: str) -> None:
        super().__init__(f"{name} doesn't trust this Mac anymore. Pair it again.")


class NotPaired(PairingProblem):
    def __init__(self, name: str) -> None:
        super().__init__(f"{name} isn't paired with this Mac. Pair it first.")


@dataclass
class Found:
    """A connected RemotePairing service to the TV, and where it answered."""

    service: Any
    host: str
    port: int


def _browser() -> Callable[..., Any]:
    from pymobiledevice3.bonjour import iter_browse_remotepairing

    return iter_browse_remotepairing


def _matches(answer: Any, alt_irk: bytes) -> bool:
    from pymobiledevice3.remote.siphash import validate_auth_tag

    props = getattr(answer, "properties", None) or {}
    ident, tag = props.get("identifier"), props.get("authTag")
    if not isinstance(ident, str) or not isinstance(tag, str):
        return False
    return validate_auth_tag(alt_irk, ident, tag)


async def _try(service_factory: Callable[..., Any], pairing_id: str, host: str, port: int,
               timeout: float) -> Any | None:
    """The service connected at `host`:`port`, or None when nothing useful
    answered there. A refused pair-verify is `records.TrustLost`, raised."""
    service = service_factory(pairing_id, host, port, connect_timeout=timeout)
    try:
        await asyncio.wait_for(service.connect(), VERIFY_SECONDS)
    except records.TrustLost:
        with contextlib.suppress(Exception):
            await service.close()
        raise
    except Exception:
        with contextlib.suppress(Exception):
            await service.close()
        return None
    return service


async def connect(
    pairing_id: str, *, name: str, state_dir: Path, udid: str | None = None,
    browse: Callable[..., Any] | None = None,
    service_factory: Callable[..., Any] = records.tunnel_service,
    host: str | None = None,
) -> Found:
    """A connected RemotePairing service to the paired TV `pairing_id`
    (called `name`; `udid` when Graft knows it, for its last address).

    `host`, right after pairing: only that address is dialed, the one the
    PIN exchange happened at, so the UDID the first tunnel reads is that
    TV's, not another host's that copied its Bonjour answer (review P5)."""
    record = records.load_record(pairing_id)
    if record is None:
        raise NotPaired(name)
    paired_host = host
    refused = False
    try:
        last = devices_seen.seen(state_dir, udid) if udid and paired_host is None else {}
        host, port = last.get("address"), last.get("port")
        if isinstance(host, str) and isinstance(port, int):
            try:
                service = await _try(service_factory, pairing_id, host, port, LAST_ADDRESS_SECONDS)
            except records.TrustLost:
                # Something else may have that address now: browse for the
                # TV's own authTag before concluding (review P9).
                refused, service = True, None
            if service is not None:
                return Found(service, host, port)
        alt_irk = record.get("peer_alt_irk")
        if isinstance(alt_irk, bytes) and len(alt_irk) == 16:
            found = await _browse_and_connect(
                browse or _browser(), alt_irk, pairing_id, service_factory, only=paired_host
            )
            if found is not None:
                if udid:
                    devices_seen.remember(state_dir, udid, address=found.host, port=found.port)
                return found
    except records.TrustLost:
        raise TVNoLongerTrusts(name) from None
    if refused:
        raise TVNoLongerTrusts(name)
    raise TVUnreachable(name)


def _same_host(a: str, b: str) -> bool:
    return a.split("%", 1)[0].casefold() == b.split("%", 1)[0].casefold()


async def _browse_and_connect(browse: Callable[..., Any], alt_irk: bytes, pairing_id: str,
                              service_factory: Callable[..., Any],
                              only: str | None = None) -> Found | None:
    answers = browse(timeout=BROWSE_SECONDS)
    try:
        async for answer in answers:
            if not _matches(answer, alt_irk):
                continue
            for host in order_addresses(getattr(answer, "addresses", None) or []):
                if only is not None and not _same_host(host, only):
                    continue
                service = await _try(service_factory, pairing_id, host, int(answer.port),
                                     LAST_ADDRESS_SECONDS)
                if service is not None:
                    return Found(service, host, int(answer.port))
    except records.TrustLost:
        raise
    except Exception:
        return None
    finally:
        with contextlib.suppress(Exception):
            await answers.aclose()
    return None


def _now() -> str:
    return datetime.now(UTC).replace(microsecond=0).isoformat()


def provider_factory(
    udid: str, *, state_dir: Path, browse: Callable[..., Any] | None = None,
    service_factory: Callable[..., Any] = records.tunnel_service,
) -> Callable[[], Any]:
    """What `rsd_tunnel.Tunnel` builds its tunnel from, for the paired TV
    `udid`: the connected RemotePairing service (it owns its transport, so
    there's no lockdown session to keep). Each success saves the address and
    when the TV was last seen."""
    tv = records.by_udid(udid)

    async def make() -> Any:
        if tv is None:
            raise NotPaired(devices_seen.label(state_dir, udid))
        found = await connect(tv.pairing_id, name=tv.name or devices_seen.label(state_dir, udid),
                              state_dir=state_dir, udid=tv.udid, browse=browse,
                              service_factory=service_factory)
        devices_seen.remember(state_dir, tv.udid, address=found.host, port=found.port,
                              last_seen=_now())
        from pymobiledevice3.remote.userspace_tunnel import TunnelProvider

        return TunnelProvider(service=found.service)

    return make


@contextlib.asynccontextmanager
async def session(udid: str, *, state_dir: Path, tunnel_class: Callable[..., Any] | None = None,
                  teardown: Any = None, **kwargs: Any) -> AsyncIterator[Any]:
    """`async with session(udid, state_dir=…) as rsd:` a connected RSD to
    the paired TV `udid`, over one userspace tunnel (`rsd_tunnel`).
    `teardown` is the caller's clean-up budget, which the tunnel's close
    shares (an install's: review P4)."""
    from .. import rsd_tunnel

    async with rsd_tunnel.Tunnel(provider_factory(udid, state_dir=state_dir, **kwargs),
                                 tunnel_class=tunnel_class, teardown=teardown) as rsd:
        yield rsd


async def reachable(*, browse: Callable[..., Any] | None = None,
                    seconds: float = REACHABLE_SECONDS) -> set[str]:
    """The UDIDs of the paired TVs that answered a browse of `seconds`. No
    connection is made; a browse that fails reads as none answering."""
    irks: dict[str, bytes] = {}
    for udid, tv in records.paired().items():
        record = records.load_record(tv.pairing_id) or {}
        irk = record.get("peer_alt_irk")
        if isinstance(irk, bytes) and len(irk) == 16:
            irks[udid] = irk
    if not irks:
        return set()
    heard: set[str] = set()
    answers = (browse or _browser())(timeout=seconds)
    try:
        async for answer in answers:
            heard.update(udid for udid, irk in irks.items() if _matches(answer, irk))
            if heard == set(irks):
                break
    except Exception:
        pass
    finally:
        with contextlib.suppress(Exception):
            await answers.aclose()
    return heard


async def answers_at_last_address(
    udid: str, *, state_dir: Path,
    service_factory: Callable[..., Any] = records.tunnel_service,
) -> bool:
    """Whether the paired TV `udid` answers at the address it was last
    reached at (`devices_seen`), as `connect` dials it first: one connection
    attempt, pair-verify included, given up after `LAST_ADDRESS_SECONDS`
    whatever it is doing, and closed at once. False for a TV that isn't
    paired or has no address on record, and for one that refuses
    pair-verify: something else may have that address now. Never browses."""
    tv = records.by_udid(udid)
    if tv is None:
        return False
    last = devices_seen.seen(state_dir, tv.udid)
    host, port = last.get("address"), last.get("port")
    if not isinstance(host, str) or not isinstance(port, int):
        return False
    service = None
    try:
        service = await asyncio.wait_for(
            _try(service_factory, tv.pairing_id, host, port, LAST_ADDRESS_SECONDS), LAST_ADDRESS_SECONDS)
    except Exception:
        return False
    if service is None:
        return False
    with contextlib.suppress(Exception):
        await service.close()
    return True


async def probe(udid: str, *, state_dir: Path, **kwargs: Any) -> Any:
    """Open a tunnel to the paired TV `udid`, read its facts
    (`facts.read`), remember them, and close: the build's look at the TV
    before its pre-flight. Raises what `connect` raises, or
    `rsd_tunnel.TunnelTimedOut`."""
    from . import facts as facts_mod

    async with session(udid, state_dir=state_dir, **kwargs) as rsd:
        found = await facts_mod.read(rsd)
    devices_seen.remember(
        state_dir, udid, name=found.name, model=found.product_type, os_version=found.os_version,
        device_class="appletv", developer_mode=found.developer_mode,
    )
    return found

