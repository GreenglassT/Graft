"""`--devices` with paired Apple TVs (spec §2.2): each TV from a short browse
plus what Graft remembers of it, listed whether or not it answers; `--brief`
from the pairing index alone, with no network. Nothing is browsed here: the
reachability is a stand-in."""

from __future__ import annotations

import json
import plistlib
from io import StringIO
from pathlib import Path
from unittest.mock import patch

import pytest

from graft_ipa import devices_seen
from graft_ipa.appletv import locate, records
from graft_ipa.config import load_config
from graft_ipa.devices import BriefDevice, DeviceInfo, DeviceListing
from graft_ipa.json_output import JsonEmitter

TV = "0000XXXX-XXXXXXXXXXXXXX0A"
PHONE = "0000XXXX-XXXXXXXXXXXXXX01"


def _pair_tv(cfg, udid=TV, name="Example TV") -> None:
    records.ensure_folder()
    records.record_path("Example-Pairing-1").write_bytes(plistlib.dumps({"peer_alt_irk": b"I" * 16}))
    records.remember(udid, "Example-Pairing-1", name)
    devices_seen.remember(cfg.state_dir, udid, name=name, model="AppleTV14,1", os_version="27.0",
                          device_class="appletv", developer_mode=True)


def _phone() -> DeviceInfo:
    return DeviceInfo(udid=PHONE, name="Example iPhone", model="iPhone16,1", ios_version="26.1",
                      connection_type="USB", livecontainer_bundle_id=None, livecontainer_known=True)


def _events(cfg, *, phones=(), heard=frozenset(), brief=False) -> tuple[list[dict], list]:
    from graft_ipa import cli as cli_mod

    asked: list[float] = []

    async def reachable(*, browse=None, seconds=locate.REACHABLE_SECONDS):
        asked.append(seconds)
        return set(heard)

    buf = StringIO()
    with patch.object(cli_mod, "list_devices", return_value=DeviceListing(list(phones), [])), \
            patch.object(cli_mod, "list_devices_brief",
                         return_value=[BriefDevice(p.udid, p.connection_type) for p in phones]), \
            patch.object(locate, "reachable", reachable):
        if brief:
            cli_mod._do_devices_brief(JsonEmitter(stream=buf))
        else:
            cli_mod._do_devices(cfg, emitter=JsonEmitter(stream=buf))
    return [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()], asked


def test_a_paired_tv_that_answered_is_a_network_device_with_its_tvos_version(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    _pair_tv(cfg)
    events, asked = _events(cfg, heard={TV})
    (tv,) = [e for e in events if e["type"] == "device"]
    assert tv["udid"] == TV and tv["name"] == "Example TV"
    assert tv["connection_type"] == "Network"
    assert tv["device_class"] == "appletv"
    assert tv["os_version"] == "27.0"
    assert tv["ios_version"] is None, "an older app must not take a TV for an iPhone"
    assert tv["model"] == "AppleTV14,1"
    assert tv["model_name"] == "Apple TV 4K (3rd generation)"
    assert tv["reachable"] is True
    assert tv["developer_mode"] is True
    assert tv["livecontainer_bundle_id"] is None and tv["livecontainer_known"] is False
    assert asked == [2.0]
    assert events[-1] == {"type": "devices-end", "count": 1, "failed": 0}


def test_a_paired_tv_that_didn_t_answer_is_listed_not_reachable(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    _pair_tv(cfg)
    events, _ = _events(cfg, heard=set())
    (tv,) = [e for e in events if e["type"] == "device"]
    assert tv["reachable"] is False
    assert not [e for e in events if e["type"] == "device-seen" and e["udid"] == TV]


def test_an_iphone_says_its_class_and_os_version(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    events, asked = _events(cfg, phones=[_phone()])
    (phone,) = [e for e in events if e["type"] == "device"]
    assert phone["device_class"] == "iphone"
    assert phone["os_version"] == "26.1" == phone["ios_version"]
    assert phone["reachable"] is True
    assert asked == [], "no TV paired, so nothing is browsed"


@pytest.mark.parametrize(("model", "kind"), [("iPad13,16", "ipad"), ("iPod9,1", "ipod"),
                                             ("unknown", None)])
def test_each_ios_family_has_its_class(model, kind) -> None:
    from graft_ipa import cli as cli_mod

    assert cli_mod._device_class(model) == kind


def test_brief_lists_paired_tvs_from_the_index_without_browsing(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    _pair_tv(cfg)
    events, asked = _events(cfg, phones=[_phone()], brief=True)
    briefs = [e for e in events if e["type"] == "device-brief"]
    assert {(e["udid"], e["connection_type"]) for e in briefs} == {(PHONE, "USB"), (TV, "Network")}
    assert asked == []
    assert events[-1] == {"type": "devices-end", "count": 2, "failed": 0}


def test_a_listing_keeps_what_graft_remembers_of_a_paired_tv(temp_config_env: Path) -> None:
    """`--devices` forgets devices Graft has no reason to name: a paired TV
    is one it has, so its address and facts stay."""
    cfg = load_config(temp_config_env)
    _pair_tv(cfg)
    devices_seen.remember(cfg.state_dir, TV, address="192.0.2.30", port=49152)
    _events(cfg, phones=[_phone()], heard=set())
    assert devices_seen.seen(cfg.state_dir, TV)["address"] == "192.0.2.30"


def test_the_terminal_listing_shows_a_tv_and_says_when_it_isn_t_reachable(temp_config_env: Path, capsys) -> None:
    from graft_ipa import cli as cli_mod

    cfg = load_config(temp_config_env)
    _pair_tv(cfg)

    async def reachable(**_):
        return set()

    with patch.object(cli_mod, "list_devices", return_value=DeviceListing([_phone()], [])), \
            patch.object(locate, "reachable", reachable):
        cli_mod._do_devices(cfg, emitter=None)
    out = capsys.readouterr().out
    assert "Example TV" in out and "tvOS 27.0" in out and "not reachable" in out
    assert "iOS 26.1" in out


def test_a_tv_s_event_says_when_graft_last_reached_it(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    _pair_tv(cfg)
    devices_seen.remember(cfg.state_dir, TV, last_seen="2026-12-01T08:00:00+00:00")
    events, _ = _events(cfg, heard=set())
    (tv,) = [e for e in events if e["type"] == "device"]
    assert tv["last_seen"] == "2026-12-01T08:00:00+00:00"


# --- whether the developer account has it, from the saved list (2.6) ----------

def _key(config: Path, tv_udids=None) -> None:
    import yaml

    raw = yaml.safe_load(config.read_text())
    raw["app_store_connect"] = {"key_id": "ABCDE12345", "issuer_id": "00000000-0000-0000-0000-000000000000",
                                "key_file": str(config.parent / "k.p8"), "device_udids": []}
    if tv_udids is not None:
        raw["app_store_connect"]["tv_udids"] = tv_udids
    config.write_text(yaml.safe_dump(raw, sort_keys=False))


@pytest.mark.parametrize("tv_udids, registered", [([TV.lower()], True), ([], False), (None, None)])
def test_a_tv_s_event_says_whether_the_saved_list_has_it(temp_config_env: Path, monkeypatch,
                                                        tv_udids, registered) -> None:
    from graft_ipa import apple_portal

    _key(temp_config_env, tv_udids)
    monkeypatch.setattr(apple_portal, "ASCClient",
                        lambda *a, **k: pytest.fail("a listing asks App Store Connect nothing"))
    cfg = load_config(temp_config_env)
    _pair_tv(cfg)
    events, _ = _events(cfg, heard={TV})
    (tv,) = [e for e in events if e["type"] == "device"]
    assert tv["registered"] is registered


def test_with_no_key_a_tv_s_registration_is_unknown(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    _pair_tv(cfg)
    events, _ = _events(cfg, heard={TV})
    (tv,) = [e for e in events if e["type"] == "device"]
    assert tv["registered"] is None
