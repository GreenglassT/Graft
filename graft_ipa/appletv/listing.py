"""Paired Apple TVs as `--devices` lists them (spec §2.2).

Each TV Graft has paired (`records.paired`), with what Graft remembers of it
(`devices_seen`: the name, product type, tvOS version and Developer Mode it
last gave, which pairing and each tunnel save), and whether it answered a
short browse (`locate.reachable`, 2 s, no connection). A TV that didn't
answer is still listed: "Not reachable" is something the app says, not a
reason to drop the TV. `--brief` asks no network at all (`reachable=None`).
"""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from pathlib import Path

from .. import devices_seen
from . import facts, locate, records

DEVICE_CLASS = "appletv"


@dataclass(frozen=True)
class TVDevice:
    udid: str
    name: str
    product_type: str | None
    model_name: str
    os_version: str | None
    developer_mode: bool | None
    #: Whether it answered the browse; None when nothing was asked (`--brief`).
    reachable: bool | None
    #: When Graft last reached it over a tunnel (UTC, ISO 8601), or None.
    last_seen: str | None = None


def paired_tvs(state_dir: Path, *, probe: bool = True) -> list[TVDevice]:
    """Every paired TV, by name. `probe` asks which answer a 2 s browse;
    nothing is browsed when no TV is paired."""
    paired = records.paired()
    heard: set[str] | None = None
    if probe and paired:
        try:
            heard = asyncio.run(locate.reachable())
        except Exception:
            heard = set()
    out = []
    for udid, tv in paired.items():
        seen = devices_seen.seen(state_dir, udid)
        product_type = seen.get("model")
        out.append(TVDevice(
            udid=udid,
            name=tv.name or seen.get("name") or "Apple TV",
            product_type=product_type,
            model_name=facts.model_name(product_type),
            os_version=seen.get("os_version"),
            developer_mode=seen.get("developer_mode"),
            reachable=None if heard is None else udid in heard,
            last_seen=seen.get("last_seen"),
        ))
    return sorted(out, key=lambda t: (t.name.casefold(), t.udid))


def event_fields(t: TVDevice, *, is_default: bool, registered: bool | None = None) -> dict:
    """A paired TV's `device` event (`--devices`, and `--pair-apple-tv`'s
    last event): the fields an iPhone's has, with `ios_version` null so an
    app from before 2.6 (which needs it) drops the event rather than offer
    an iPhone app's build to a TV."""
    return {
        "udid": t.udid,
        "name": t.name,
        "model": t.product_type or "AppleTV",
        "model_name": t.model_name,
        "ios_version": None,
        "os_version": t.os_version,
        "connection_type": "Network",
        "device_class": DEVICE_CLASS,
        "reachable": bool(t.reachable),
        "livecontainer_bundle_id": None,
        "livecontainer_known": False,
        "is_default": is_default,
        "developer_mode": t.developer_mode,
        # When Graft last reached it (spec §2.6's "last seen"), or null.
        "last_seen": t.last_seen,
        # Whether the developer account has it, by the saved list
        # (`app_store_connect.tv_udids`); null with no key or no list yet, and on
        # a free Apple ID not set up for Xcode.
        # The app shows the UDID and the developer-portal steps unless true.
        "registered": registered,
    }


def registered_in(cfg, udid: str) -> bool | None:
    """`registered` for a listing, from the saved list alone: no App Store
    Connect call. A free Apple ID never reads App Store Connect, even with a
    key left from a paid account: set up for Xcode, whether the newest
    profile Graft saw Xcode make for the team lists the TV
    (`xcode_tv.registry.registered`); otherwise None."""
    if cfg.free_account:
        if not cfg.tv_through_xcode:
            return None
        from ..xcode_tv import registry

        return registry.registered(cfg, udid)
    asc = cfg.app_store_connect
    if asc is None or asc.tv_udids is None:
        return None
    return udid.lower() in {u.lower() for u in asc.tv_udids}

