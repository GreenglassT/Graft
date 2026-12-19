"""`appletv.locate`: reaching a paired TV. The last address first, then a
`_remotepairing._tcp` browse matched to the record by `authTag`; a record
the TV refuses is removed. Every browse and service is a stand-in."""

from __future__ import annotations

import asyncio
import base64
import plistlib
from dataclasses import dataclass, field
from typing import ClassVar

import pytest

from graft_ipa import devices_seen
from graft_ipa.appletv import locate, records

UDID = "0000XXXX-XXXXXXXXXXXXXX0A"
OTHER = "0000XXXX-XXXXXXXXXXXXXX0B"
PAIRING = "Example-Pairing-1"
IRK = b"I" * 16


@dataclass
class Addr:
    ip: str
    iface: str | None = "en0"


@dataclass
class Answer:
    instance: str
    host: str | None
    port: int
    addresses: list[Addr] = field(default_factory=list)
    properties: dict[str, str] = field(default_factory=dict)


def _tag(irk: bytes, identifier: str) -> str:
    from pymobiledevice3.remote.siphash import compute_auth_tag

    return base64.b64encode(compute_auth_tag(irk, identifier)).decode()


def _answer(irk=IRK, ident="svc-1", port=49152, addrs=None):
    addrs = [Addr("192.0.2.30")] if addrs is None else addrs
    return Answer("x._remotepairing._tcp.local.", "tv.local", port, addrs,
                  {"identifier": ident, "authTag": _tag(irk, ident)})


def _browser(answers, seen=None):
    async def browse(timeout):
        if seen is not None:
            seen.append(timeout)
        for a in answers:
            yield a
    return browse


class FakeService:
    """`records.tunnel_service`'s shape: built with the address, then
    `connect()`; a host in `dead` doesn't answer, one in `refusing` answers
    pair-verify with an error."""

    dead: ClassVar[set[str]] = set()
    refusing: ClassVar[set[str]] = set()
    made: ClassVar[list[FakeService]] = []

    def __init__(self, pairing_id, host, port, *, connect_timeout=None):
        self.pairing_id, self.host, self.port, self.connect_timeout = pairing_id, host, port, connect_timeout
        self.closed = False
        FakeService.made.append(self)

    async def connect(self, autopair=False):
        if self.host in FakeService.refusing:
            raise records.TrustLost("refused")
        if self.host in FakeService.dead:
            raise OSError("no route")

    async def close(self):
        self.closed = True


@pytest.fixture(autouse=True)
def _paired(tmp_path):
    FakeService.dead, FakeService.refusing, FakeService.made = set(), set(), []
    records.ensure_folder()
    records.record_path(PAIRING).write_bytes(plistlib.dumps({"private_key": b"k", "peer_alt_irk": IRK}))
    records.remember(UDID, PAIRING, "Example TV")


@pytest.fixture
def state(tmp_path):
    return tmp_path / "state"


def _connect(state, *, browse, udid=UDID):
    return asyncio.run(locate.connect(PAIRING, name="Example TV", udid=udid, state_dir=state,
                                      browse=browse, service_factory=FakeService))


def test_the_last_address_is_tried_first_and_no_browse_happens(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    seen: list[float] = []
    found = _connect(state, browse=_browser([], seen))
    assert (found.host, found.port) == ("192.0.2.30", 49152)
    assert seen == []
    assert FakeService.made[0].connect_timeout == locate.LAST_ADDRESS_SECONDS == 3.0


def test_a_silent_last_address_falls_back_to_the_browse_and_saves_the_new_one(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    FakeService.dead = {"192.0.2.30"}
    seen: list[float] = []
    found = _connect(state, browse=_browser([_answer(addrs=[Addr("192.0.2.31")], port=49999)], seen))
    assert (found.host, found.port) == ("192.0.2.31", 49999)
    assert seen == [locate.BROWSE_SECONDS] == [5.0]
    assert devices_seen.seen(state, UDID)["address"] == "192.0.2.31"
    assert devices_seen.seen(state, UDID)["port"] == 49999


def test_the_browse_only_dials_a_tv_whose_auth_tag_matches_this_record(state) -> None:
    answers = [_answer(irk=b"O" * 16, addrs=[Addr("192.0.2.40")]),
               _answer(addrs=[Addr("fe80::5", "lo0"), Addr("192.0.2.41")])]
    found = _connect(state, browse=_browser(answers))
    assert found.host == "192.0.2.41"
    assert [s.host for s in FakeService.made] == ["192.0.2.41"]


def test_a_tv_that_answers_nowhere_is_unreachable_by_name(state) -> None:
    with pytest.raises(locate.TVUnreachable) as e:
        _connect(state, browse=_browser([]))
    assert str(e.value).startswith("Couldn't reach Example TV. Make sure it's on and on the same "
                                   "network as this Mac.")
    assert records.by_udid(UDID) is not None, "an unreachable TV keeps its pairing"


def test_a_refused_record_says_pair_again_and_is_kept_until_a_pairing_replaces_it(state) -> None:
    """Removed only by a later pairing that replaces it, or by Forget: never
    on a refusal alone, which an impostor at the TV's address could send."""
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    FakeService.refusing = {"192.0.2.30"}
    with pytest.raises(locate.TVNoLongerTrusts) as e:
        _connect(state, browse=_browser([]))
    assert str(e.value) == "Example TV doesn't trust this Mac anymore. Pair it again."
    assert records.by_udid(UDID) is not None
    assert records.record_path(PAIRING).exists()




def test_a_tv_with_no_record_is_not_paired(state) -> None:
    records.drop_record(PAIRING)
    with pytest.raises(locate.NotPaired):
        _connect(state, browse=_browser([]))


def test_a_record_with_no_alt_irk_can_t_be_found_by_browsing_but_its_last_address_works(state) -> None:
    records.record_path(PAIRING).write_bytes(plistlib.dumps({"private_key": b"k"}))
    with pytest.raises(locate.TVUnreachable):
        _connect(state, browse=_browser([_answer()]))
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    assert _connect(state, browse=_browser([])).host == "192.0.2.30"


def test_services_that_didn_t_connect_are_closed(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    FakeService.dead = {"192.0.2.30"}
    _connect(state, browse=_browser([_answer(addrs=[Addr("192.0.2.31")])]))
    assert FakeService.made[0].closed and not FakeService.made[1].closed


# --- reachability, for --devices: a browse, no connection -------------------

def test_reachable_names_the_paired_tvs_that_answered_a_browse(state) -> None:
    records.ensure_folder()
    records.record_path("Example-Pairing-2").write_bytes(plistlib.dumps({"peer_alt_irk": b"T" * 16}))
    records.remember(OTHER, "Example-Pairing-2", "Example TV 2")
    seen: list[float] = []
    got = asyncio.run(locate.reachable(browse=_browser([_answer()], seen)))
    assert got == {UDID}
    assert seen == [locate.REACHABLE_SECONDS] == [2.0]
    assert FakeService.made == []


def test_reachable_with_nothing_paired_browses_nothing() -> None:
    records.forget(UDID)
    seen: list[float] = []
    assert asyncio.run(locate.reachable(browse=_browser([_answer()], seen))) == set()
    assert seen == []


def test_reachable_with_no_paired_tv_never_browses() -> None:
    """With no TV paired, `--devices` makes no browse at all: a browse is what
    shows macOS's Local Network prompt, and someone without an Apple TV must
    never see it (2.6, Settings › Apple TV). The stand-in counts calls, not
    answers read: the test above can't tell a browse started and never read
    from one never started."""
    records.forget(UDID)
    assert records.paired() == {}
    calls: list[float] = []

    def fake(timeout):
        calls.append(timeout)
        return _browser([_answer()])(timeout)

    assert asyncio.run(locate.reachable(browse=fake)) == set()
    assert calls == []


def test_a_browse_that_fails_reads_as_none_reachable() -> None:
    async def broken(timeout):
        raise OSError("no network")
        yield

    assert asyncio.run(locate.reachable(browse=broken)) == set()


# --- the provider a tunnel opens --------------------------------------------

def test_the_provider_factory_hands_the_tunnel_the_connected_service(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    factory = locate.provider_factory(UDID, state_dir=state, browse=_browser([]),
                                      service_factory=FakeService)
    provider = asyncio.run(factory())
    assert provider.service is FakeService.made[0] and provider.lockdown is None
    assert devices_seen.seen(state, UDID).get("last_seen")


def test_a_session_opens_one_tunnel_over_that_provider_and_closes_it(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    made: list = []

    class Tunnel:
        def __init__(self, *, provider_factory):
            self.factory, self.closed = provider_factory, False
            made.append(self)

        async def aopen(self):
            self.provider = await self.factory()
            return "rsd"

        async def aclose(self):
            self.closed = True

    async def go():
        async with locate.session(UDID, state_dir=state, tunnel_class=Tunnel, browse=_browser([]),
                                  service_factory=FakeService) as rsd:
            return rsd

    assert asyncio.run(go()) == "rsd"
    assert made[0].provider.service is FakeService.made[0] and made[0].closed


def test_a_session_to_a_udid_graft_never_paired_is_not_paired(state) -> None:
    async def go():
        async with locate.session(OTHER, state_dir=state, browse=_browser([]),
                                  service_factory=FakeService,
                                  tunnel_class=lambda *, provider_factory: _Opening(provider_factory)):
            pass

    with pytest.raises(locate.NotPaired):
        asyncio.run(go())


class _Opening:
    def __init__(self, factory):
        self.factory = factory

    async def aopen(self):
        return await self.factory()

    async def aclose(self):
        pass


def test_probe_reads_the_facts_over_a_session_and_remembers_them(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)

    class RSD:
        peer_info = {"Properties": {"UniqueDeviceID": UDID, "ProductType": "AppleTV14,1",
                                    "OSVersion": "27.0", "DeviceClass": "AppleTV"}}
        all_values = {"DeviceName": "Example TV"}

        async def get_value(self, domain=None, key=None):
            return False

    class Tunnel:
        def __init__(self, *, provider_factory):
            self.factory = provider_factory

        async def aopen(self):
            await self.factory()
            return RSD()

        async def aclose(self):
            pass

    found = asyncio.run(locate.probe(UDID, state_dir=state, tunnel_class=Tunnel,
                                     browse=_browser([]), service_factory=FakeService))
    assert found.os_version == "27.0" and found.developer_mode is False
    seen = devices_seen.seen(state, UDID)
    assert seen["os_version"] == "27.0" and seen["developer_mode"] is False
    assert seen["device_class"] == "appletv" and seen["model"] == "AppleTV14,1"



def test_a_connect_bound_to_the_paired_host_ignores_other_hosts(state) -> None:
    """Review P5: right after pairing, only the host that did the PIN
    exchange is dialed, whatever else answers with the same authTag."""
    answers = [_answer(addrs=[Addr("198.51.100.66")]), _answer(addrs=[Addr("192.0.2.31")])]
    found = asyncio.run(locate.connect(PAIRING, name="Example TV", state_dir=state,
                                       browse=_browser(answers), service_factory=FakeService,
                                       host="192.0.2.31"))
    assert found.host == "192.0.2.31"
    assert [s.host for s in FakeService.made] == ["192.0.2.31"]



# --- a refusal at the last address browses before concluding (P9) ------------

def test_a_refusal_at_the_last_address_still_browses_and_takes_a_working_address(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    FakeService.refusing = {"192.0.2.30"}
    found = _connect(state, browse=_browser([_answer(addrs=[Addr("192.0.2.31")])]))
    assert found.host == "192.0.2.31"


def test_a_refusal_with_nothing_else_answering_is_no_longer_trusted(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    FakeService.refusing = {"192.0.2.30"}
    with pytest.raises(locate.TVNoLongerTrusts):
        _connect(state, browse=_browser([]))


# MARK: the last address, as an answer without a browse (`--resign-tv`)


def _answers_at_last_address(state, **kw) -> bool:
    return asyncio.run(locate.answers_at_last_address(UDID, state_dir=state, service_factory=FakeService, **kw))


def test_a_tv_whose_last_address_answers_is_heard_without_a_browse_and_the_service_is_closed(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    assert _answers_at_last_address(state) is True
    (service,) = FakeService.made
    assert (service.host, service.port) == ("192.0.2.30", 49152)
    assert service.connect_timeout == locate.LAST_ADDRESS_SECONDS
    assert service.closed, "nothing is left connected"


def test_a_silent_refusing_or_unknown_last_address_is_no_answer(state) -> None:
    assert _answers_at_last_address(state) is False, "no address remembered"
    assert FakeService.made == []
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    FakeService.dead = {"192.0.2.30"}
    assert _answers_at_last_address(state) is False
    FakeService.dead, FakeService.refusing = set(), {"192.0.2.30"}
    assert _answers_at_last_address(state) is False, "something else may have that address now"


def test_a_tv_that_isnt_paired_has_no_last_address_to_try(state) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    records.forget(UDID)
    assert _answers_at_last_address(state) is False
    assert FakeService.made == []


def test_a_last_address_that_hangs_is_given_up_after_the_short_attempt(state, monkeypatch) -> None:
    devices_seen.remember(state, UDID, address="192.0.2.30", port=49152)
    monkeypatch.setattr(locate, "LAST_ADDRESS_SECONDS", 0.05)

    class Hanging(FakeService):
        async def connect(self, autopair=False):
            await asyncio.sleep(30)

    assert asyncio.run(locate.answers_at_last_address(UDID, state_dir=state, service_factory=Hanging)) is False
