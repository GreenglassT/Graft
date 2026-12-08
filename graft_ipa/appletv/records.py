"""Graft's own Apple TV pair records (spec §7, Decision 2).

A pair record lets this Mac use a TV's developer services (install and
remove apps) until it is removed on either side. pymobiledevice3 keeps them
in `~/.pymobiledevice3`, shared with every tool built on it. Graft keeps its
own in its data folder instead (`<data dir>/appletv`, 0700, each record
0600), so Forget This Apple TV and Remove Graft's Data remove them, and no
other tool picks them up.

The folder is set per connection, on the two pymobiledevice3 services Graft
uses (`tunnel_service`, `manual_pairing_service`), not by moving
pymobiledevice3's home folder for the whole process: that folder also holds
the lockdown records an iPhone's usbmux connection can fall back on, which
this must not move.

Beside the records, `paired.json` says which TV each record is for: a record
is named by the pairing identifier the TV advertised, and Graft names a
device by its UDID, which the TV only says once a tunnel is open. Written
under a lock, read only when it's a regular file that parses with the right
types; anything else reads as nothing paired.
"""

from __future__ import annotations

import contextlib
import json
import os
import plistlib
import re
import stat
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .. import data_dirs
from ..data_dirs import private_write

DIRNAME = "appletv"
INDEX = "paired.json"
_FORMAT = 1
#: Far above any real index: anything larger isn't one Graft wrote.
_MAX_INDEX_BYTES = 64 * 1024
#: A record's plist: a few hundred bytes.
_MAX_RECORD_BYTES = 64 * 1024
#: What a pairing identifier may be, as a file name (pymobiledevice3's
#: `validate_device_filename` allows the same and refuses path separators).
_IDENTIFIER = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")


class TrustLost(Exception):
    """The TV refused this Mac's pair record: it was reset, or this Mac was
    removed under Remote App and Devices."""


@dataclass(frozen=True)
class PairedTV:
    udid: str
    pairing_id: str
    name: str
    #: Earlier pairings with the TV this UDID names, kept until Forget: a
    #: UDID match alone isn't proof enough to delete another record (P5).
    earlier: tuple[str, ...] = ()


def folder() -> Path:
    return data_dirs.data_dir() / DIRNAME


def ensure_folder() -> Path:
    """The records folder, made owner-only (and made so again if it wasn't)."""
    path = folder()
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(path, 0o700)
    return path


def _check_identifier(pairing_id: str) -> str:
    if not isinstance(pairing_id, str) or not _IDENTIFIER.fullmatch(pairing_id):
        raise ValueError(f"not a pairing identifier Graft can name a file by: {pairing_id!r}")
    return pairing_id


def record_path(pairing_id: str) -> Path:
    """Where the record for `pairing_id` is: pymobiledevice3's file name
    (`remote_<id>.plist`), in Graft's folder."""
    return folder() / f"remote_{_check_identifier(pairing_id)}.plist"


def load_record(pairing_id: str) -> dict[str, Any] | None:
    """The record for `pairing_id`, or None when there's none Graft can read."""
    data = _read_small(record_path(pairing_id), _MAX_RECORD_BYTES)
    if data is None:
        return None
    try:
        record = plistlib.loads(data)
    except Exception:
        return None
    return record if isinstance(record, dict) else None


def drop_record(pairing_id: str) -> None:
    """Remove the record for `pairing_id`, if there is one."""
    with contextlib.suppress(FileNotFoundError):
        record_path(pairing_id).unlink()


def paired() -> dict[str, PairedTV]:
    """Every paired TV Graft knows, by UDID."""
    data = _read_small(folder() / INDEX, _MAX_INDEX_BYTES)
    if data is None:
        return {}
    try:
        raw = json.loads(data)
    except (ValueError, RecursionError):
        return {}
    if not isinstance(raw, dict) or raw.get("format") != _FORMAT or not isinstance(raw.get("tvs"), dict):
        return {}
    found: dict[str, PairedTV] = {}
    for udid, row in raw["tvs"].items():
        if not isinstance(udid, str) or not udid or not isinstance(row, dict):
            continue
        pairing_id, name = row.get("pairing_id"), row.get("name")
        if not isinstance(pairing_id, str) or not _IDENTIFIER.fullmatch(pairing_id):
            continue
        earlier = row.get("earlier")
        kept = tuple(e for e in earlier if isinstance(e, str) and _IDENTIFIER.fullmatch(e)) \
            if isinstance(earlier, list) else ()
        found[udid] = PairedTV(udid=udid, pairing_id=pairing_id,
                               name=name if isinstance(name, str) else "", earlier=kept)
    return found


def by_udid(udid: str) -> PairedTV | None:
    """The paired TV `udid` names, whatever its case, or None."""
    for found, tv in paired().items():
        if found.casefold() == udid.casefold():
            return tv
    return None


def remember(udid: str, pairing_id: str, name: str, *, earlier: tuple[str, ...] = ()) -> None:
    """Record that `pairing_id`'s record is the TV `udid`, called `name`:
    in place of any row for `udid` whatever its case, and kept as spelled
    (a UDID is never re-cased: an older device's is lowercase hex).
    `earlier`: older pairings with it, whose records Forget removes too."""
    _check_identifier(pairing_id)
    for e in earlier:
        _check_identifier(e)
    wanted = udid.casefold()
    row: dict[str, Any] = {"pairing_id": pairing_id, "name": name}
    if earlier:
        row["earlier"] = [e for e in dict.fromkeys(earlier) if e != pairing_id]
    _change(lambda tvs: {**{u: r for u, r in tvs.items() if u.casefold() != wanted}, udid: row})


def forget(udid: str) -> bool:
    """Remove `udid`'s record and its row. False when Graft had none."""
    tv = by_udid(udid)
    if tv is None:
        return False
    for pairing_id in (tv.pairing_id, *tv.earlier):
        drop_record(pairing_id)
    _change(lambda tvs: {u: row for u, row in tvs.items() if u != tv.udid})
    return True


def _change(edit) -> None:
    path = ensure_folder() / INDEX
    with data_dirs.locked(path):
        current = {tv.udid: {"pairing_id": tv.pairing_id, "name": tv.name,
                             **({"earlier": list(tv.earlier)} if tv.earlier else {})}
                   for tv in paired().values()}
        body = json.dumps({"format": _FORMAT, "tvs": edit(current)}, indent=2, sort_keys=True)
        private_write(body.encode(), path)


def _read_small(path: Path, limit: int) -> bytes | None:
    """`path`'s bytes when it's a regular file, not a link, of at most
    `limit`; else None. Non-blocking, so a FIFO there can't hang."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
            return None
        data = os.read(fd, limit + 1)
    except OSError:
        return None
    finally:
        os.close(fd)
    return data if len(data) <= limit else None


# --- pymobiledevice3's services, on Graft's folder --------------------------

def _classes() -> tuple[type, type]:
    """The two services, built on first use: pymobiledevice3 is imported
    only when a TV is paired or reached."""
    global _CLASSES
    if _CLASSES is not None:
        return _CLASSES
    from pymobiledevice3.exceptions import ConnectionTerminatedError
    from pymobiledevice3.remote.tunnel_service import (
        RemotePairingManualPairingService,
        RemotePairingTunnelService,
    )

    class _InGraftsFolder:
        #: Set when the TV answered pair-verify with an error: it doesn't
        #: accept this Mac's record.
        refused = False

        @property
        def pair_record_path(self) -> Path:
            return record_path(self.remote_identifier)

        def save_pair_record(self) -> None:
            """pymobiledevice3 11.61's record, plus `host_identifier`: the
            identifier this Mac paired under, which pair-verify presents
            whatever `platform.node()` says later (a DHCP or Bonjour rename
            would otherwise make this Mac a stranger to the TV). Written
            owner-only and atomically (`private_write`), never through a
            link at the record's path."""
            from pymobiledevice3.remote.tunnel_service import PEER_ALT_IRK_KEY

            ensure_folder()
            record: dict[str, Any] = {
                "public_key": self.ed25519_private_key.public_key().public_bytes_raw(),
                "private_key": self.ed25519_private_key.private_bytes_raw(),
                "remote_unlock_host_key": self.remote_unlock_host_key,
                "host_identifier": self.identifier,
            }
            if self.peer_alt_irk is not None:
                record[PEER_ALT_IRK_KEY] = self.peer_alt_irk
            private_write(plistlib.dumps(record), self.pair_record_path)

        async def _validate_pairing(self) -> bool:
            ok = await super()._validate_pairing()
            if not ok:
                self.refused = True
            return ok

    class GraftTunnelService(_InGraftsFolder, RemotePairingTunnelService):
        """RemotePairing to a paired TV at a known address. Never pairs:
        pairing is the manual service's, with the person at the TV."""

        async def connect(self, autopair: bool = False) -> None:
            try:
                await super().connect(autopair=False)
            except ConnectionTerminatedError:
                if self.refused:
                    raise TrustLost("the Apple TV doesn't trust this Mac anymore") from None
                raise

    class GraftManualPairingService(_InGraftsFolder, RemotePairingManualPairingService):
        """The PIN pairing, saving its record in Graft's folder."""

    _CLASSES = (GraftTunnelService, GraftManualPairingService)
    return _CLASSES


_CLASSES: tuple[type, type] | None = None


def tunnel_service(pairing_id: str, host: str, port: int, *, connect_timeout: float | None = None) -> Any:
    """A RemotePairing service to the paired TV `pairing_id` at `host`:`port`,
    reading its record from Graft's folder. Not connected yet."""
    cls, _ = _classes()
    return cls(_check_identifier(pairing_id), host, port, connect_timeout=connect_timeout)


def manual_pairing_service(pairing_id: str, host: str, port: int, *,
                           connect_timeout: float | None = None) -> Any:
    """A manual-pairing service to a TV showing its pairing screen, saving
    its record in Graft's folder. Not connected yet."""
    _, cls = _classes()
    return cls(_check_identifier(pairing_id), host, port, connect_timeout=connect_timeout)
