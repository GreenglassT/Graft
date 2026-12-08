"""`appletv.records`: Graft's own Apple TV pair records (Decision 2): in its
data folder, owner-only, removed by Forget and by Remove Graft's Data, and
never in pymobiledevice3's shared `~/.pymobiledevice3`."""

from __future__ import annotations

import asyncio
import json
import stat
from pathlib import Path

import pytest

from graft_ipa import data_dirs
from graft_ipa.appletv import records

UDID = "0000XXXX-XXXXXXXXXXXXXX0A"
OTHER = "0000XXXX-XXXXXXXXXXXXXX0B"
PAIRING = "Example-Pairing-1"


def _mode(path: Path) -> int:
    return stat.S_IMODE(path.stat().st_mode)


def test_the_folder_is_in_graft_s_data_folder_and_owner_only() -> None:
    folder = records.ensure_folder()
    assert folder == data_dirs.data_dir() / "appletv"
    assert _mode(folder) == 0o700
    assert ".pymobiledevice3" not in str(folder)


def test_a_record_path_is_pymobiledevice3_s_name_inside_graft_s_folder() -> None:
    path = records.record_path(PAIRING)
    assert path == data_dirs.data_dir() / "appletv" / f"remote_{PAIRING}.plist"


@pytest.mark.parametrize("bad", ["../x", "a/b", "", "a b", "x\0"])
def test_a_pairing_identifier_that_isn_t_a_plain_name_is_refused(bad) -> None:
    with pytest.raises(ValueError):
        records.record_path(bad)


def test_remember_then_read_back_and_find_by_udid_in_any_case() -> None:
    records.remember(UDID, PAIRING, "Example TV")
    tv = records.by_udid(UDID.lower())
    assert tv == records.PairedTV(udid=UDID, pairing_id=PAIRING, name="Example TV")
    assert list(records.paired()) == [UDID]
    index = records.ensure_folder() / records.INDEX
    assert _mode(index) == 0o600


def test_a_hand_edited_index_reads_as_nothing_paired() -> None:
    folder = records.ensure_folder()
    (folder / records.INDEX).write_text("{not json")
    assert records.paired() == {}
    (folder / records.INDEX).write_text(json.dumps({"format": 1, "tvs": {UDID: {"pairing_id": 5}}}))
    assert records.paired() == {}
    (folder / records.INDEX).write_text(json.dumps({"format": 1, "tvs": {UDID: {"pairing_id": "../up"}}}))
    assert records.paired() == {}


def test_a_link_in_place_of_the_index_is_not_followed(tmp_path) -> None:
    folder = records.ensure_folder()
    elsewhere = tmp_path / "elsewhere.json"
    elsewhere.write_text(json.dumps({"format": 1, "tvs": {UDID: {"pairing_id": PAIRING, "name": "x"}}}))
    (folder / records.INDEX).symlink_to(elsewhere)
    assert records.paired() == {}


def test_forget_removes_the_record_and_the_index_row_and_nothing_else() -> None:
    records.remember(UDID, PAIRING, "Example TV")
    records.remember(OTHER, "Example-Pairing-2", "Example TV 2")
    records.record_path(PAIRING).write_bytes(b"record")
    records.record_path("Example-Pairing-2").write_bytes(b"record 2")
    assert records.forget(UDID) is True
    assert not records.record_path(PAIRING).exists()
    assert records.record_path("Example-Pairing-2").exists()
    assert list(records.paired()) == [OTHER]
    assert records.forget(UDID) is False


def test_drop_record_removes_a_record_with_no_index_row() -> None:
    records.ensure_folder()
    records.record_path(PAIRING).write_bytes(b"record")
    records.drop_record(PAIRING)
    assert not records.record_path(PAIRING).exists()


def test_load_record_reads_the_plist_or_none() -> None:
    import plistlib

    records.ensure_folder()
    assert records.load_record(PAIRING) is None
    records.record_path(PAIRING).write_bytes(plistlib.dumps({"peer_alt_irk": b"k" * 16}))
    assert records.load_record(PAIRING) == {"peer_alt_irk": b"k" * 16}
    records.record_path(PAIRING).write_bytes(b"not a plist")
    assert records.load_record(PAIRING) is None


# --- the pymobiledevice3 services, reading and writing Graft's folder -------

def test_the_tunnel_service_reads_its_record_from_graft_s_folder() -> None:
    service = records.tunnel_service(PAIRING, "192.0.2.10", 49152)
    assert service.pair_record_path == records.record_path(PAIRING)
    assert service.remote_identifier == PAIRING
    assert service.hostname == "192.0.2.10" and service.port == 49152


def test_a_saved_record_is_owner_only_in_graft_s_folder() -> None:
    service = records.manual_pairing_service(PAIRING, "192.0.2.10", 49153)
    service.remote_unlock_host_key = ""
    service.save_pair_record()
    path = records.record_path(PAIRING)
    assert path.exists() and _mode(path) == 0o600
    assert not (Path.home() / ".pymobiledevice3").exists()


def test_a_record_the_tv_refuses_becomes_trust_lost(monkeypatch) -> None:
    """pymobiledevice3 raises ConnectionTerminatedError for a refused
    pair-verify and for a dropped connection alike; Graft tells them apart."""
    from pymobiledevice3.remote import tunnel_service as ts

    service = records.tunnel_service(PAIRING, "192.0.2.10", 49152)

    async def opened(self):
        self._reader, self._writer = object(), _Writer()

    async def handshake(self):
        self.handshake_info = {"peerDeviceInfo": {"identifier": PAIRING, "model": "AppleTV14,1"}}

    async def refused(self):
        return False

    # The parent's connect, past its socket: stand-ins for the dial and the
    # exchange, so nothing is dialed.
    monkeypatch.setattr(ts.RemotePairingTunnelService, "connect", _parent_connect)
    monkeypatch.setattr(ts.RemotePairingProtocol, "_attempt_pair_verify", handshake)
    monkeypatch.setattr(ts.RemotePairingProtocol, "_validate_pairing", refused)
    with pytest.raises(records.TrustLost):
        asyncio.run(service.connect())


def test_a_dropped_connection_stays_a_connection_error(monkeypatch) -> None:
    from pymobiledevice3.exceptions import ConnectionTerminatedError
    from pymobiledevice3.remote import tunnel_service as ts

    service = records.tunnel_service(PAIRING, "192.0.2.10", 49152)

    async def dropped(self, autopair=True):
        raise ConnectionTerminatedError()

    monkeypatch.setattr(ts.RemotePairingTunnelService, "connect", dropped)
    with pytest.raises(ConnectionTerminatedError):
        asyncio.run(service.connect())


class _Writer:
    def close(self):
        pass

    async def wait_closed(self):
        pass


async def _parent_connect(self, autopair=True):
    """`RemotePairingTunnelService.connect`'s exchange, with no socket."""
    from pymobiledevice3.exceptions import ConnectionTerminatedError

    await self._attempt_pair_verify()
    if not await self._validate_pairing():
        raise ConnectionTerminatedError()


def test_nothing_is_written_under_the_home_s_pymobiledevice3() -> None:
    records.remember(UDID, PAIRING, "Example TV")
    assert not (Path.home() / ".pymobiledevice3").exists()


def test_remove_graft_s_data_says_it_removes_the_apple_tv_pairings() -> None:
    """The records are in Graft's data folder, which Remove Graft's Data
    removes whole; its description says so."""
    from graft_ipa import remove_data

    (data_item,) = [f for f in remove_data._FOLDERS if f[0] == "data"]
    assert data_item[1]() / data_dirs.APP_DIRNAME == records.folder().parent
    assert "Apple TV" in data_item[3]


def test_remember_replaces_a_row_for_the_same_udid_in_another_case_and_keeps_the_new_spelling() -> None:
    records.remember(UDID.lower(), PAIRING, "Example TV")
    records.remember(UDID, "Example-Pairing-2", "Example TV")
    assert list(records.paired()) == [UDID]
    assert records.by_udid(UDID.lower()).pairing_id == "Example-Pairing-2"


# --- the record carries this Mac's host identifier, written atomically (P3) --

def test_the_record_keeps_this_mac_s_host_identifier_and_verify_uses_it_after_a_rename(monkeypatch) -> None:
    """pymobiledevice3 presents `uuid3(platform.node())` in pair-verify unless
    the record says otherwise: without `host_identifier` a renamed Mac (DHCP,
    Bonjour's "-2") is a stranger to the TV."""
    import platform
    import plistlib

    from pymobiledevice3.remote.pair_setup import (
        PairingDataComponentTLV8,
        PairingDataComponentTLVBuf,
        PairingDataComponentType,
    )
    from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey

    monkeypatch.setattr(platform, "node", lambda: "example-mac")
    first = records.tunnel_service(PAIRING, "192.0.2.10", 49152)
    first.remote_unlock_host_key = ""
    first.save_pair_record()
    saved = plistlib.loads(records.record_path(PAIRING).read_bytes())
    assert saved["host_identifier"] == first.identifier

    monkeypatch.setattr(platform, "node", lambda: "example-mac-2")
    later = records.tunnel_service(PAIRING, "192.0.2.10", 49152)
    assert later.identifier != first.identifier, "premise: the hostname changed the default id"
    peer = X25519PrivateKey.generate().public_key().public_bytes_raw()
    answers = [
        PairingDataComponentTLVBuf.build([
            PairingDataComponentTLV8(PairingDataComponentType.STATE, b"\x02"),
            PairingDataComponentTLV8(PairingDataComponentType.PUBLIC_KEY, peer),
        ]),
        PairingDataComponentTLVBuf.build([
            PairingDataComponentTLV8(PairingDataComponentType.STATE, b"\x04"),
        ]),
    ]

    async def exchange(data):
        return answers.pop(0)

    later._send_receive_pairing_data = exchange
    assert asyncio.run(later._validate_pairing()) is True
    assert later.identifier == first.identifier


def test_the_record_is_written_atomically_never_through_a_link(tmp_path) -> None:
    records.ensure_folder()
    elsewhere = tmp_path / "elsewhere"
    elsewhere.write_bytes(b"untouched")
    records.record_path(PAIRING).symlink_to(elsewhere)
    service = records.tunnel_service(PAIRING, "192.0.2.10", 49152)
    service.remote_unlock_host_key = ""
    service.save_pair_record()
    assert elsewhere.read_bytes() == b"untouched"
    assert not records.record_path(PAIRING).is_symlink()
    assert _mode(records.record_path(PAIRING)) == 0o600
