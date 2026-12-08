"""`appletv.facts`: what a TV says about itself over RSD, from a stand-in
RSD (nothing is dialed)."""

from __future__ import annotations

import asyncio

import pytest

from graft_ipa.appletv import facts

UDID = "0000XXXX-XXXXXXXXXXXXXX0A"


class FakeRSD:
    def __init__(self, *, properties=None, all_values=None, developer_mode=True, fail=None, slow=False):
        self.peer_info = {"Properties": properties if properties is not None else {
            "UniqueDeviceID": UDID, "ProductType": "AppleTV14,1", "OSVersion": "27.0",
            "BuildVersion": "24J000", "DeviceClass": "AppleTV",
        }}
        self.all_values = all_values if all_values is not None else {"DeviceName": "Example TV"}
        self._developer_mode, self._fail, self._slow = developer_mode, fail, slow
        self.asked: list[tuple] = []

    async def get_value(self, domain=None, key=None):
        self.asked.append((domain, key))
        if self._slow:
            await asyncio.sleep(3600)
        if self._fail is not None:
            raise self._fail
        return self._developer_mode


def test_the_facts_come_from_peer_info_and_the_remote_lockdown() -> None:
    rsd = FakeRSD()
    got = asyncio.run(facts.read(rsd))
    assert got == facts.TVFacts(
        udid=UDID, name="Example TV", product_type="AppleTV14,1",
        model="Apple TV 4K (3rd generation)", os_version="27.0", build_version="24J000",
        device_class="AppleTV", developer_mode=True,
    )
    assert rsd.asked == [("com.apple.security.mac.amfi", "DeveloperModeStatus")]


@pytest.mark.parametrize(("product_type", "model"), [
    ("AppleTV5,3", "Apple TV HD"),
    ("AppleTV6,2", "Apple TV 4K"),
    ("AppleTV11,1", "Apple TV 4K (2nd generation)"),
    ("AppleTV14,1", "Apple TV 4K (3rd generation)"),
    ("AppleTV99,9", "Apple TV"),
    (None, "Apple TV"),
])
def test_the_model_table(product_type, model) -> None:
    assert facts.model_name(product_type) == model


@pytest.mark.parametrize("answer", [False, None, "yes"])
def test_developer_mode_is_true_false_or_unknown(answer) -> None:
    got = asyncio.run(facts.read(FakeRSD(developer_mode=answer)))
    assert got.developer_mode is (answer if isinstance(answer, bool) else None)


def test_a_developer_mode_read_that_fails_is_unknown_not_an_error() -> None:
    got = asyncio.run(facts.read(FakeRSD(fail=OSError("no lockdown"))))
    assert got.developer_mode is None and got.udid == UDID


def test_a_developer_mode_read_that_hangs_is_unknown(monkeypatch) -> None:
    monkeypatch.setattr(facts, "READ_SECONDS", 0.05)
    got = asyncio.run(facts.read(FakeRSD(slow=True)))
    assert got.developer_mode is None


def test_a_tv_with_no_name_or_lockdown_values_still_has_facts() -> None:
    got = asyncio.run(facts.read(FakeRSD(all_values={})))
    assert got.name is None and got.model == "Apple TV 4K (3rd generation)"


def test_a_name_that_isn_t_text_is_no_name() -> None:
    got = asyncio.run(facts.read(FakeRSD(all_values={"DeviceName": 5})))
    assert got.name is None
