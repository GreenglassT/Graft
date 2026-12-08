"""`--pair-apple-tv` and `--forget-device` (spec §2.1, §2.6, §4): the events,
the PIN on stdin, the failures with their kinds, and Forget. The browse,
the pairing and the first tunnel are stand-ins."""

from __future__ import annotations

import io
import json
import plistlib
from pathlib import Path

import pytest

from graft_ipa import devices_seen
from graft_ipa.appletv import facts, flow, pairing, records
from graft_ipa.config import load_config
from graft_ipa.errors import InstallError
from graft_ipa.json_output import JsonEmitter

UDID = "0000XXXX-XXXXXXXXXXXXXX0A"
PIN = "123456"


def _tv(name="Example TV", ident="Example-Pairing-1"):
    return pairing.WaitingTV(name=name, identifier=ident, port=49153, addresses=["192.0.2.10"])


def _facts(**over):
    base = dict(udid=UDID, name="Example TV", product_type="AppleTV14,1",
                model="Apple TV 4K (3rd generation)", os_version="27.0", build_version="24J000",
                device_class="AppleTV", developer_mode=True)
    base.update(over)
    return facts.TVFacts(**base)


class World:
    """Stand-ins for the three network steps, recording what they were told."""

    def __init__(self, waiting=None, pair_error=None, read_error=None, tv_facts=None,
                 unchanged=False):
        self.waiting = [_tv()] if waiting is None else waiting
        self.pair_error, self.read_error = pair_error, read_error
        self.tv_facts = tv_facts or _facts()
        self.unchanged = unchanged
        self.browses: list[str | None] = []
        self.pins: list[str] = []
        self.read_hosts: list[str | None] = []

    async def find(self, *, name=None, seconds=pairing.BROWSE_SECONDS, browse=None):
        self.browses.append(name)
        return [t for t in self.waiting if name is None or t.name == name]

    async def pair(self, tv, *, read_pin, on_pin_shown=None, service_factory=None):
        if on_pin_shown:
            on_pin_shown(tv.name)
        self.pins.append(await read_pin(tv.name))
        if self.pair_error is not None:
            raise self.pair_error
        if self.unchanged:
            # The TV still trusts the record already here: nothing is written.
            return pairing.Paired(pairing_id=tv.identifier, name=tv.name,
                                  host=tv.addresses[0], wrote=False)
        records.ensure_folder()
        records.record_path(tv.identifier).write_bytes(plistlib.dumps({"peer_alt_irk": b"I" * 16}))
        return pairing.Paired(pairing_id=tv.identifier, name=tv.name, host=tv.addresses[0],
                              wrote=True)

    async def read(self, pairing_id, *, name, state_dir, host=None):
        self.read_hosts.append(host)
        if self.read_error is not None:
            raise self.read_error
        return self.tv_facts, "192.0.2.30", 49152


def _run(cfg, world, *, json_mode=True, name=None, pin=PIN):
    buf = io.StringIO()

    async def read_pin(_name):
        return pin

    emitter = JsonEmitter(stream=buf) if json_mode else None
    error = None
    try:
        flow.pair_apple_tv(cfg, name=name, emitter=emitter, read_pin=read_pin,
                           find=world.find, pair=world.pair, read=world.read, rounds=2)
    except InstallError as e:
        error = e
    events = [json.loads(line) for line in buf.getvalue().splitlines() if line.strip()]
    return events, error


def test_found_then_pin_then_paired_then_the_device(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    world = World()
    events, error = _run(cfg, world)
    assert error is None
    types = [e["type"] for e in events]
    assert types == ["appletv-found", "appletv-pin", "appletv-paired", "device"]
    assert events[0] == {"type": "appletv-found", "name": "Example TV", "identifier": "Example-Pairing-1"}
    assert events[1] == {"type": "appletv-pin", "name": "Example TV"}
    assert events[2] == {"type": "appletv-paired", "udid": UDID, "replaced": False, "registered": None}
    device = events[3]
    assert device["udid"] == UDID and device["device_class"] == "appletv"
    assert device["os_version"] == "27.0" and device["reachable"] is True
    assert world.pins == [PIN]
    assert records.by_udid(UDID).pairing_id == "Example-Pairing-1"
    seen = devices_seen.seen(cfg.state_dir, UDID)
    assert seen["address"] == "192.0.2.30" and seen["port"] == 49152
    assert seen["os_version"] == "27.0" and seen["model"] == "AppleTV14,1"
    assert seen["developer_mode"] is True and seen["device_class"] == "appletv"


def test_the_pin_is_in_no_event(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    events, _ = _run(cfg, World())
    assert PIN not in json.dumps(events)


def test_no_tv_waiting_after_every_round_fails_with_its_kind(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    world = World(waiting=[])
    events, error = _run(cfg, world)
    assert len(world.browses) == 2
    assert error is not None and error.exit_code == InstallError.exit_code
    assert error.kind == "appletv-none-waiting"
    assert error.message.startswith("No Apple TV is waiting to pair.")
    assert events[-1] == {"type": "appletv-pair-failed", "kind": "appletv-none-waiting",
                          "message": error.message}


def test_several_tvs_and_no_name_lists_them_and_asks_for_one(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    world = World(waiting=[_tv(), _tv("Example TV 2", "Example-Pairing-2")])
    events, error = _run(cfg, world)
    assert [e["name"] for e in events if e["type"] == "appletv-found"] == ["Example TV", "Example TV 2"]
    assert error.kind == "appletv-several"
    assert world.pins == []


def test_a_name_picks_one_of_several(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    world = World(waiting=[_tv(), _tv("Example TV 2", "Example-Pairing-2")])
    events, error = _run(cfg, world, name="Example TV 2")
    assert error is None and world.browses[0] == "Example TV 2"


@pytest.mark.parametrize(("problem", "kind"), [
    (pairing.PinRefused(), "appletv-pin-refused"),
    (pairing.PairingTimedOut(), "appletv-pairing-timed-out"),
    (pairing.PairingCancelled(), "appletv-pairing-canceled"),
    (pairing.TVUnreachable("Example TV"), "appletv-unreachable"),
])
def test_each_pairing_failure_has_its_kind_and_words(temp_config_env: Path, problem, kind) -> None:
    cfg = load_config(temp_config_env)
    events, error = _run(cfg, World(pair_error=problem))
    assert error.kind == kind and error.message == str(problem)
    assert events[-1]["type"] == "appletv-pair-failed" and events[-1]["kind"] == kind


def test_a_tv_unreachable_after_pairing_drops_the_record_this_pairing_wrote(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    events, error = _run(cfg, World(read_error=pairing.TVUnreachable("Example TV")))
    assert error.kind == "appletv-unreachable"
    assert not records.record_path("Example-Pairing-1").exists()
    assert records.paired() == {}


def test_pairing_again_keeps_the_earlier_record_until_forget(temp_config_env: Path) -> None:
    """A TV reset and paired again advertises a new identifier. Its UDID
    isn't proof enough to delete another identifier's record (review P5):
    the new pairing is used, the earlier record kept, and Forget removes
    both."""
    cfg = load_config(temp_config_env)
    records.ensure_folder()
    records.record_path("Old-Pairing").write_bytes(b"stale")
    records.remember(UDID, "Old-Pairing", "Example TV")
    events, error = _run(cfg, World())
    assert error is None
    assert records.record_path("Old-Pairing").exists()
    assert records.by_udid(UDID).pairing_id == "Example-Pairing-1"
    assert "Old-Pairing" in records.by_udid(UDID).earlier
    flow.forget_device(cfg, UDID, emitter=None)
    assert not records.record_path("Old-Pairing").exists()
    assert not records.record_path("Example-Pairing-1").exists()


# --- a re-pair that wrote nothing never removes the record (review P2) ------

def test_a_re_pair_that_wrote_nothing_keeps_the_record_when_the_tunnel_fails(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    records.ensure_folder()
    records.record_path("Example-Pairing-1").write_bytes(b"working")
    records.remember(UDID, "Example-Pairing-1", "Example TV")
    _, error = _run(cfg, World(unchanged=True, read_error=pairing.TVUnreachable("Example TV")))
    assert error.kind == "appletv-unreachable"
    assert records.record_path("Example-Pairing-1").read_bytes() == b"working"
    assert records.by_udid(UDID).pairing_id == "Example-Pairing-1"


def test_a_re_pair_that_wrote_nothing_keeps_the_record_on_a_udid_conflict(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    records.ensure_folder()
    records.record_path("Example-Pairing-1").write_bytes(b"working")
    devices_seen.remember(cfg.state_dir, UDID, name="Example iPhone", model="iPhone16,1",
                          ios_version="26.1")
    _, error = _run(cfg, World(unchanged=True))
    assert error.kind == "appletv-udid-conflict"
    assert records.record_path("Example-Pairing-1").read_bytes() == b"working"


def test_a_re_pair_that_wrote_nothing_keeps_the_record_when_stopped(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    records.ensure_folder()
    records.record_path("Example-Pairing-1").write_bytes(b"working")
    with pytest.raises(KeyboardInterrupt):
        _run(cfg, World(unchanged=True, read_error=KeyboardInterrupt()))
    assert records.record_path("Example-Pairing-1").read_bytes() == b"working"


def test_the_first_tunnel_is_opened_at_the_host_that_paired(temp_config_env: Path) -> None:
    """Review P5: the TV's UDID is read from the host that did the PIN
    exchange, not from whoever answers a browse first."""
    cfg = load_config(temp_config_env)
    world = World()
    _run(cfg, world)
    assert world.read_hosts == ["192.0.2.10"]


def test_a_failed_pairing_leaves_an_existing_pairing_alone(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    records.ensure_folder()
    records.record_path("Old-Pairing").write_bytes(b"working")
    records.remember(UDID, "Old-Pairing", "Example TV")
    _run(cfg, World(pair_error=pairing.PinRefused()))
    assert records.record_path("Old-Pairing").read_bytes() == b"working"
    assert records.by_udid(UDID).pairing_id == "Old-Pairing"


def test_terminal_mode_asks_for_the_pin_on_stderr_and_prints_the_tv(temp_config_env: Path, capsys) -> None:
    cfg = load_config(temp_config_env)
    _run(cfg, World(), json_mode=False)
    out, err = capsys.readouterr()
    assert "Example TV" in out and "paired" in out.lower()
    assert "PIN" in err
    assert PIN not in out + err


# --- the verb itself ---------------------------------------------------------

def test_no_option_takes_the_pin_as_an_argument() -> None:
    """The PIN is never in argv, where `ps` would show it."""
    import inspect

    from graft_ipa import cli as cli_mod

    for param in inspect.signature(cli_mod.main).parameters.values():
        default = param.default
        names = getattr(default, "param_decls", None) or ()
        assert not any("pin" in n.lower() for n in names), names


def test_the_verbs_are_registered() -> None:
    from graft_ipa import cli as cli_mod

    flags = {v.flag for v in cli_mod._VERBS}
    assert {"--pair-apple-tv", "--forget-device"} <= flags


# --- forget ------------------------------------------------------------------

def test_forget_an_apple_tv_removes_its_record_and_what_graft_remembers(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    records.ensure_folder()
    records.record_path("Example-Pairing-1").write_bytes(b"record")
    records.remember(UDID, "Example-Pairing-1", "Example TV")
    devices_seen.remember(cfg.state_dir, UDID, name="Example TV", address="192.0.2.30")
    buf = io.StringIO()
    flow.forget_device(cfg, UDID.lower(), emitter=JsonEmitter(stream=buf))
    assert records.paired() == {} and not records.record_path("Example-Pairing-1").exists()
    assert devices_seen.seen(cfg.state_dir, UDID) == {}
    (event,) = [json.loads(line) for line in buf.getvalue().splitlines()]
    assert event["type"] == "device-forgotten" and event["udid"] == UDID
    assert event["note"] == flow.FORGET_NOTE
    assert flow.FORGET_NOTE == ("To remove this Mac from the Apple TV too, open Settings › Remotes "
                                "and Devices › Remote App and Devices on the TV.")


def test_forget_an_iphone_says_macos_manages_its_pairing(temp_config_env: Path) -> None:
    from graft_ipa.errors import ConfigError

    cfg = load_config(temp_config_env)
    devices_seen.remember(cfg.state_dir, "0000XXXX-XXXXXXXXXXXXXX01", name="Example iPhone",
                          model="iPhone16,1", ios_version="26.1")
    with pytest.raises(ConfigError, match="usbmux pairing is managed by macOS"):
        flow.forget_device(cfg, "0000XXXX-XXXXXXXXXXXXXX01", emitter=None)


def test_forget_a_udid_graft_never_paired(temp_config_env: Path) -> None:
    from graft_ipa.errors import ConfigError

    cfg = load_config(temp_config_env)
    with pytest.raises(ConfigError, match="no Apple TV paired"):
        flow.forget_device(cfg, UDID, emitter=None)


# --- the UDID the TV reports (authenticated by the PIN pairing) --------------

@pytest.mark.parametrize("known", [
    {"name": "Example iPhone", "model": "iPhone16,1", "ios_version": "26.1"},
    {"name": "Example iPad", "device_class": "ipad", "os_version": "27.0"},
])
def test_a_tv_reporting_an_iphone_s_udid_is_refused_and_nothing_changes(temp_config_env: Path, known) -> None:
    cfg = load_config(temp_config_env)
    devices_seen.remember(cfg.state_dir, UDID, **known)
    before = devices_seen.seen(cfg.state_dir, UDID)
    events, error = _run(cfg, World())
    assert error is not None and error.kind == "appletv-udid-conflict"
    assert error.message == ("This device reports the ID of an iPhone or iPad Graft knows; "
                             "not pairing it.")
    assert records.paired() == {}
    assert not records.record_path("Example-Pairing-1").exists()
    assert devices_seen.seen(cfg.state_dir, UDID) == before
    assert events[-1]["type"] == "appletv-pair-failed"
    assert "appletv-paired" not in [e["type"] for e in events]


def test_pairing_an_already_paired_tv_again_is_said_on_the_event_and_in_the_log(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    records.ensure_folder()
    records.record_path("Old-Pairing").write_bytes(b"stale")
    records.remember(UDID, "Old-Pairing", "Example TV")
    devices_seen.remember(cfg.state_dir, UDID, device_class="appletv", name="Example TV")
    events, error = _run(cfg, World())
    assert error is None
    paired = next(e for e in events if e["type"] == "appletv-paired")
    assert paired == {"type": "appletv-paired", "udid": UDID, "replaced": True, "registered": None}
    logs = [e["line"] for e in events if e["type"] == "log"]
    assert "Replaced the earlier pairing for Example TV" in logs


def test_replacing_is_said_in_terminal_mode_too(temp_config_env: Path, capsys) -> None:
    cfg = load_config(temp_config_env)
    records.ensure_folder()
    records.record_path("Example-Pairing-1").write_bytes(b"older")
    records.remember(UDID, "Example-Pairing-1", "Example TV")
    _run(cfg, World(), json_mode=False)
    assert "Replaced the earlier pairing for Example TV" in capsys.readouterr().out


# --- the conflict check ignores case, and nothing is re-cased on write -------
#
# Older iPhones have 40-character lowercase-hex UDIDs, which devices_seen keeps
# as usbmux reports them; newer ones are `00008xxx-…` in capitals. Built at
# run time: no device-shaped literal in the source.

_OLD_STYLE = "a1" * 20
_NEW_STYLE = "00008130-" + "0A" * 8


@pytest.mark.parametrize(("stored", "reported"), [
    (_OLD_STYLE, _OLD_STYLE.upper()),
    (_NEW_STYLE, _NEW_STYLE.lower()),
])
def test_a_tv_reporting_a_known_iphone_s_udid_in_another_case_is_refused(
    temp_config_env: Path, stored, reported,
) -> None:
    cfg = load_config(temp_config_env)
    devices_seen.remember(cfg.state_dir, stored, name="Example iPhone", model="iPhone10,3",
                          ios_version="16.3")
    events, error = _run(cfg, World(tv_facts=_facts(udid=reported)))
    assert error is not None and error.kind == "appletv-udid-conflict"
    assert records.paired() == {}
    assert devices_seen.load(cfg.state_dir) == {stored: {
        "name": "Example iPhone", "model": "iPhone10,3", "ios_version": "16.3"}}


def test_replacing_finds_the_earlier_pairing_whatever_its_case(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    records.ensure_folder()
    records.record_path("Old-Pairing").write_bytes(b"stale")
    records.remember(UDID.lower(), "Old-Pairing", "Example TV")
    events, error = _run(cfg, World())
    assert error is None
    assert next(e for e in events if e["type"] == "appletv-paired")["replaced"] is True
    assert list(records.paired()) == [UDID]
    # Kept until Forget (review P5), and found under the new spelling.
    assert records.by_udid(UDID).earlier == ("Old-Pairing",)


def test_a_tv_s_udid_is_kept_as_the_tv_reports_it(temp_config_env: Path) -> None:
    cfg = load_config(temp_config_env)
    reported = _NEW_STYLE.lower()
    _run(cfg, World(tv_facts=_facts(udid=reported)))
    assert list(records.paired()) == [reported]
    assert reported in devices_seen.load(cfg.state_dir)


# --- whether the developer account has the TV (Decision 4 reversed, 2026-12-01) -
#
# Graft never registers a device. After pairing it says whether the account
# has the TV, from the saved list, read again when the TV is new to it, so
# the sheet knows to show the UDID and the developer-portal steps.

def _with_key(config: Path, tv_udids=None) -> None:
    import yaml

    raw = yaml.safe_load(config.read_text())
    raw["app_store_connect"] = {
        "key_id": "ABCDE12345", "issuer_id": "00000000-0000-0000-0000-000000000000",
        "key_file": str(config.parent / "AuthKey_ABCDE12345.p8"), "device_udids": [],
    }
    if tv_udids is not None:
        raw["app_store_connect"]["tv_udids"] = tv_udids
    config.write_text(yaml.safe_dump(raw, sort_keys=False))


class _Account:
    def __init__(self, *tvs, fail=None):
        from graft_ipa import apple_portal

        self.listings = 0
        self.fail = fail
        self.devices = [apple_portal.Device(id=u, udid=u, name=u, platform="IOS", status="ENABLED",
                                            device_class="APPLE_TV") for u in tvs]

    def list_devices(self, *, platform="IOS"):
        self.listings += 1
        if self.fail is not None:
            raise self.fail
        return self.devices


@pytest.fixture
def account(monkeypatch):
    from graft_ipa import apple_portal

    def install(*tvs, fail=None):
        client = _Account(*tvs, fail=fail)
        monkeypatch.setattr(apple_portal, "ASCClient", lambda creds, session=None: client)
        return client
    return install


def _paired(events):
    return next(e for e in events if e["type"] == "appletv-paired")


def test_with_no_key_the_account_isn_t_asked(temp_config_env: Path, account) -> None:
    client = account(UDID)
    events, error = _run(load_config(temp_config_env), World())
    assert error is None and _paired(events)["registered"] is None
    assert client.listings == 0


def test_a_tv_in_the_saved_list_is_registered_with_no_listing(temp_config_env: Path, account) -> None:
    _with_key(temp_config_env, tv_udids=[UDID.lower()])
    client = account()
    events, _ = _run(load_config(temp_config_env), World())
    assert _paired(events)["registered"] is True
    assert client.listings == 0


def test_a_tv_new_to_the_saved_list_reads_the_account_again_and_saves_it(temp_config_env: Path, account) -> None:
    import yaml

    _with_key(temp_config_env, tv_udids=[])
    client = account(UDID)
    events, _ = _run(load_config(temp_config_env), World())
    assert _paired(events)["registered"] is True
    assert client.listings == 1
    assert yaml.safe_load(temp_config_env.read_text())["app_store_connect"]["tv_udids"] == [UDID]


def test_a_tv_the_account_doesn_t_have_says_so_and_how_to_add_it(temp_config_env: Path, account) -> None:
    _with_key(temp_config_env)
    account()
    events, error = _run(load_config(temp_config_env), World())
    assert error is None and _paired(events)["registered"] is False
    logs = [e["line"] for e in events if e["type"] == "log"]
    assert any(flow.NOT_IN_ACCOUNT_START in line and "Graft never registers a device" in line
               for line in logs), logs


def test_an_account_that_can_t_be_read_leaves_it_unknown_and_pairs(temp_config_env: Path, account) -> None:
    from graft_ipa.apple_portal import PortalError

    _with_key(temp_config_env, tv_udids=[])
    account(fail=PortalError("App Store Connect didn't answer"))
    events, error = _run(load_config(temp_config_env), World())
    assert error is None and _paired(events)["registered"] is None
    assert records.by_udid(UDID) is not None, "paired all the same"
