"""Whether a device needs apps to ask for JIT (spec §6.1): every row of the
table, unknown read as TXM, and the switches the phone tests set."""

from __future__ import annotations

import pytest

from graft_ipa.jit import readiness


@pytest.mark.parametrize("ios, product, txm", [
    ("17.4", "iPhone16,1", False),
    ("18.3.1", "iPad13,16", False),
    ("26.1", "iPhone16,1", True),    # A17 Pro: the phone the tests ran on
    ("26.1", "iPhone14,6", True),    # SE 3rd generation, A15
    ("26.1", "iPhone13,2", False),   # A14
    ("26.1", "iPhone11,8", False),   # A12
    ("26.1", "iPad14,8", True),      # M2 Air
    ("26.1", "iPad14,5", True),
    ("26.1", "iPad16,1", True),
    ("26.1", "iPad14,1", None),      # A15 mini: Apple and the device-side tool disagree
    ("26.1", "iPad14,3", None),      # M2 Pro 11": the same
    ("26.1", "iPad13,16", False),    # M1 Air
    ("26.5.1", "iPhone13,2", False),  # the last 26.x before 26.6: older devices still no TXM
    ("26.5.1", "iPad13,4", False),
    ("26.5.1", "iPhone16,1", True),
    ("26.6", "iPhone13,2", None),    # 26.6 reportedly widened TXM
    ("26.6.1", "iPhone13,2", None),
    ("26.6", "iPad13,4", None),
    ("26.6", "iPhone16,1", True),
    ("26.6", "iPad14,8", True),      # M2 Air: TXM on 26.6 as before it
    ("26.6", "iPad14,5", True),
    ("26.6", "iPad14,1", None),      # the disputed iPads stay disputed on 26.6
    ("26.6", "iPad14,4", None),
    ("27.0", "iPhone11,8", True),
    ("27.1", "iPad16,1", True),
])
def test_every_row(ios: str, product: str, txm) -> None:
    assert readiness.txm_for(ios, product) == (txm, "table")


@pytest.mark.parametrize("product", ["iPad8,9", "iPad8,10", "iPad8,11", "iPad8,12"])
@pytest.mark.parametrize("ios", ["27.0", "27.2"])
def test_every_a12z_ipad_is_can_t_tell_on_ios_27(ios: str, product: str) -> None:
    """All four share the A12Z: the device-side tool's exception for 8,11
    and 8,12 alone looks like an oversight, so the table can't tell for any
    of them (release review). Either answer waits for the app to ask."""
    assert readiness.txm_for(ios, product) == (None, "table")


@pytest.mark.parametrize("product", ["iPad8,8", "iPad8,13"])
def test_the_a12z_rule_takes_only_the_a12z(product: str) -> None:
    assert readiness.txm_for("27.0", product) == (True, "table")


@pytest.mark.parametrize("ios, product", [
    ("26.1", "Watch7,1"), ("26.1", ""), (None, "iPhone16,1"), ("20.0", "iPhone16,1"),
    ("17.3", "iPhone16,1"), ("26.1", None),
])
def test_what_the_table_doesn_t_know_is_unknown(ios, product) -> None:
    assert readiness.txm_for(ios, product) == (None, None)


def test_the_phone_tests_switches() -> None:
    assert readiness.PROTOCOL_TESTED == {"legacy": True, "universal": False}  # T1 partial
    assert readiness.MIN_IOS == (17, 4) and readiness.IOS_TESTED_BELOW == (27, 0)


@pytest.mark.parametrize("ios, ok", [("17.4", True), ("17.3.1", False), ("26.1", True), (None, False)])
def test_the_ios_floor(ios, ok) -> None:
    assert readiness.ios_supported(ios) is ok


@pytest.mark.parametrize("ios, untested", [("26.1", False), ("27.0", True), (None, False)])
def test_ios_27_is_untested(ios, untested) -> None:
    assert readiness.ios_untested(ios) is untested
