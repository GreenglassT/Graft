"""A Wi-Fi device usbmux lists by its network service name, not its UDID (the
2.6 hands-on's F3).

A locked iPhone on Wi-Fi sync showed in the sidebar named by a fragment of a
network address, with "Unlock it and tap Trust". The name is the usbmux
record's serial (`MuxDevice.serial`, usbmuxd's `SerialNumber`), which for a
UDID-paired device is its UDID, and which this record carried as the
device's Bonjour service name instead: `<Wi-Fi MAC>@<IPv6 address>`.
pymobiledevice3 passes it through as it came (its usbmux.py is the same in
11.59 and 11.61). Lockdown then fails on it, as on any locked or untrusted
phone, so Graft reported a `device-error` whose `udid` was that name, and the
row shows the UDID when Graft remembers no name for it.

The device's Wi-Fi MAC is what links the two: lockdown's `WiFiAddress`, kept
in `devices-seen.json` when the device is described, names the device a later
service name belongs to (`seen_as`), and the app names it from that.
"""

from __future__ import annotations

import asyncio
import json
from io import StringIO
from pathlib import Path
from unittest.mock import patch

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import devices as devices_mod
from graft_ipa import devices_seen
from graft_ipa.config import load_config
from graft_ipa.devices import DeviceInfo, DeviceListing, DeviceLookupFailure
from graft_ipa.json_output import JsonEmitter

PHONE = "0000XXXX-XXXXXXXXXXXXXX01"
OTHER = "0000XXXX-XXXXXXXXXXXXXX02"
#: A made-up, locally administered MAC, as a Wi-Fi device's service name
#: carries it, and the IPv6 link-local address usbmuxd puts after it.
MAC = "02:00:00:00:00:01"
SERVICE_NAME = f"{MAC}@fe80::ff:fe00:1"
TRUST = "PairingDialogResponsePendingError: unlock it and tap Trust"


class _MuxRecord:
    """A usbmux record as pymobiledevice3's `MuxDevice` has it."""

    def __init__(self, serial: str, connection_type: str) -> None:
        self.serial = serial
        self.connection_type = connection_type


def _list(records: list[_MuxRecord], describe):
    async def mux_list():
        return records

    async def fake_describe(_mux, udid):
        return describe(udid)

    with patch("pymobiledevice3.usbmux.list_devices", mux_list), \
            patch.object(devices_mod, "_describe_device", fake_describe):
        return asyncio.run(devices_mod._list_devices_async())


def _devices(cfg, listing: DeviceListing) -> list[dict]:
    buf = StringIO()
    with patch.object(cli_mod, "list_devices", return_value=listing):
        cli_mod._do_devices(cfg, emitter=JsonEmitter(stream=buf))
    return [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()]


def _locked(udid: str) -> DeviceInfo:
    raise ConnectionError("the device is locked")


# --- the record, as usbmux lists it -------------------------------------------------


def test_the_record_is_reported_under_its_service_name_as_it_came() -> None:
    """The shape behind the finding: a Network record whose serial is the
    service name, and a lockdown that fails on it. Graft keeps it (a phone
    that answers usbmux is never dropped), under the name it came by."""
    listing = _list([_MuxRecord(SERVICE_NAME, "Network")], _locked)

    assert listing.devices == []
    assert [f.udid for f in listing.failures] == [SERVICE_NAME]


@pytest.mark.parametrize(("serial", "mac"), [
    (SERVICE_NAME, MAC),
    ("02:00:00:00:00:01@fe80::ff:fe00:1%en0", MAC),
    ("02:00:00:00:00:0A@fe80::1", "02:00:00:00:00:0a"),
    ("2:0:0:0:0:1@fe80::1", MAC),
    (PHONE, None),
    ("00008030-0000000000000001", None),
    ("02:00:00:00:00:01", None),
    ("@fe80::1", None),
    ("02:00:00:00:00@fe80::1", None),
    ("", None),
])
def test_a_service_name_gives_its_mac_and_a_udid_none(serial: str, mac: str | None) -> None:
    assert devices_mod.service_name_mac(serial) == mac


# --- what the device said of itself, kept --------------------------------------------


def test_the_wifi_mac_a_described_device_gives_is_remembered(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    phone = DeviceInfo(udid=PHONE, name="Example iPhone", model="iPhone16,1", ios_version="26.1",
                       connection_type="USB", livecontainer_bundle_id=None, wifi_mac=MAC)

    _devices(cfg, DeviceListing([phone], []))

    assert devices_seen.seen(cfg.state_dir, PHONE)["wifi_mac"] == MAC


def test_a_listing_reads_the_wifi_mac_lockdown_gives() -> None:
    """Through `_describe_device`, with pymobiledevice3's own lockdown client
    holding the values a device gave, as `test_device_names` does."""
    from unittest.mock import AsyncMock

    from .test_device_names import _session

    lockdown = _session({"ProductType": "iPhone16,1", "DeviceName": "Example iPhone",
                         "ProductVersion": "26.1", "WiFiAddress": "02:00:00:00:00:0A"})
    lockdown.close = AsyncMock()

    async def mux_list():
        return [_MuxRecord(PHONE, "Network")]

    with patch("pymobiledevice3.usbmux.list_devices", mux_list), \
            patch("pymobiledevice3.lockdown.create_using_usbmux", new=AsyncMock(return_value=lockdown)), \
            patch.object(devices_mod, "_livecontainer_on_device_async",
                         new=AsyncMock(return_value=(None, False))):
        (described,) = asyncio.run(devices_mod._list_devices_async()).devices

    assert described.wifi_mac == "02:00:00:00:00:0a"


@pytest.mark.parametrize(("said", "kept"), [
    ("02:00:00:00:00:01", MAC), ("02:00:00:00:00:0A", "02:00:00:00:00:0a"),
    ("", None), ("not a mac", None), (None, None), (5, None),
])
def test_lockdowns_wifi_address_is_read_as_a_mac_or_not_at_all(said, kept) -> None:
    class Lockdown:
        def __init__(self) -> None:
            self.all_values = {"WiFiAddress": said}

    assert devices_mod.wifi_mac_from_lockdown(Lockdown()) == kept


# --- the failure, named ---------------------------------------------------------------


def test_a_service_name_is_matched_to_the_device_its_mac_was_seen_on(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    devices_seen.remember(cfg.state_dir, PHONE, name="Example iPhone", model="iPhone16,1", wifi_mac=MAC)
    devices_seen.remember(cfg.state_dir, OTHER, name="Example iPad", model="iPad13,16",
                          wifi_mac="02:00:00:00:00:02")

    events = _devices(cfg, DeviceListing([], [DeviceLookupFailure(udid=SERVICE_NAME, error=TRUST)]))

    (failure,) = [e for e in events if e["type"] == "device-error"]
    assert failure == {"type": "device-error", "udid": SERVICE_NAME, "error": TRUST, "seen_as": PHONE}
    # And the device it was seen as is named among the remembered ones.
    assert {"udid": PHONE, "name": "Example iPhone"}.items() <= next(
        e for e in events if e["type"] == "device-seen" and e["udid"] == PHONE).items()


def test_the_device_a_service_name_was_seen_as_is_kept(temp_config_env: Path) -> None:
    """Graft forgets devices it has no reason to name (`_forget_strangers`):
    connected, default or delivered to. One connected under its service name
    is connected."""
    cfg = load_config(temp_config_env)
    devices_seen.remember(cfg.state_dir, PHONE, name="Example iPhone", wifi_mac=MAC)
    assert not (cfg.state_dir / "log.sqlite").exists(), "premise: no delivery keeps it"

    _devices(cfg, DeviceListing([], [DeviceLookupFailure(udid=SERVICE_NAME, error=TRUST)]))

    assert devices_seen.name_of(cfg.state_dir, PHONE) == "Example iPhone"


@pytest.mark.parametrize("remembered", [
    {},  # never seen
    {OTHER: "02:00:00:00:00:02"},  # another device's MAC
    {PHONE: MAC, OTHER: MAC},  # two devices gave it: no one answer
])
def test_a_service_name_no_one_device_was_seen_with_is_seen_as_nothing(
    temp_config_env: Path, remembered: dict[str, str]
) -> None:
    cfg = load_config(temp_config_env)
    for udid, mac in remembered.items():
        devices_seen.remember(cfg.state_dir, udid, name="Example", wifi_mac=mac)

    events = _devices(cfg, DeviceListing([], [DeviceLookupFailure(udid=SERVICE_NAME, error=TRUST)]))

    (failure,) = [e for e in events if e["type"] == "device-error"]
    assert failure["seen_as"] is None


def test_a_udid_is_seen_as_nothing_else(temp_config_env: Path) -> None:
    """A locked phone usbmux lists by its UDID needs no link: the app names
    it by that UDID's own memory, as it always has."""
    cfg = load_config(temp_config_env)
    devices_seen.remember(cfg.state_dir, PHONE, name="Example iPhone", wifi_mac=MAC)

    events = _devices(cfg, DeviceListing([], [DeviceLookupFailure(udid=PHONE, error=TRUST)]))

    (failure,) = [e for e in events if e["type"] == "device-error"]
    assert failure["seen_as"] is None
