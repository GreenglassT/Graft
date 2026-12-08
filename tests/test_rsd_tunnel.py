"""`rsd_tunnel`: one userspace RSD tunnel, opened within a limit and closed
on a budget, shared by Apple TV (a RemotePairing provider) and Open with JIT
(a USB lockdown provider).

Every tunnel here is a stand-in (`tunnel_class=`): nothing dials a device.
"""

from __future__ import annotations

import asyncio
import time
from typing import ClassVar

import pytest

from graft_ipa import device_session, rsd_tunnel


class FakeTunnel:
    """`UserspaceRsdTunnel`'s shape: built with `provider_factory`, opened
    with `aopen` (which calls the factory), closed with `aclose`."""

    made: ClassVar[list[FakeTunnel]] = []

    def __init__(self, *, provider_factory, open_delay=0.0, close_delay=0.0, fail=None):
        self.provider_factory = provider_factory
        self.open_delay, self.close_delay, self.fail = open_delay, close_delay, fail
        self.opened = self.closed = False
        FakeTunnel.made.append(self)

    async def aopen(self):
        await self.provider_factory()
        if self.open_delay:
            await asyncio.sleep(self.open_delay)
        if self.fail is not None:
            raise self.fail
        self.opened = True
        return ("rsd", self)

    async def aclose(self):
        if self.close_delay:
            await asyncio.sleep(self.close_delay)
        self.closed = True


def _maker(**kwargs):
    def make(*, provider_factory):
        return FakeTunnel(provider_factory=provider_factory, **kwargs)
    return make


async def _provider():
    return "provider"


@pytest.fixture(autouse=True)
def _fresh():
    FakeTunnel.made.clear()
    yield
    assert rsd_tunnel.active() is None, "a test left a tunnel claimed"


def test_it_opens_through_the_factory_yields_the_rsd_and_closes() -> None:
    async def go():
        async with rsd_tunnel.Tunnel(_provider, tunnel_class=_maker()) as rsd:
            assert rsd[0] == "rsd"
            assert rsd_tunnel.active() is not None
            return rsd[1]

    tunnel = asyncio.run(go())
    assert tunnel.opened and tunnel.closed


def test_it_closes_when_the_block_raises() -> None:
    async def go():
        async with rsd_tunnel.Tunnel(_provider, tunnel_class=_maker()):
            raise ValueError("inside")

    with pytest.raises(ValueError, match="inside"):
        asyncio.run(go())
    assert FakeTunnel.made[0].closed


def test_a_failed_open_raises_its_own_error_and_frees_the_slot() -> None:
    async def go():
        async with rsd_tunnel.Tunnel(_provider, tunnel_class=_maker(fail=OSError("refused"))):
            pass

    with pytest.raises(OSError, match="refused"):
        asyncio.run(go())


def test_an_open_past_the_limit_times_out_and_frees_the_slot() -> None:
    async def go():
        async with rsd_tunnel.Tunnel(_provider, tunnel_class=_maker(open_delay=3600),
                                     open_seconds=0.05):
            pass

    started = time.monotonic()
    with pytest.raises(rsd_tunnel.TunnelTimedOut):
        asyncio.run(go())
    assert time.monotonic() - started < 5


def test_the_default_limit_is_twenty_seconds() -> None:
    assert rsd_tunnel.OPEN_SECONDS == 20.0


def test_one_tunnel_per_process_and_the_second_dials_nothing() -> None:
    dialed: list[str] = []

    async def second_provider():
        dialed.append("second")
        return "provider"

    async def go():
        async with rsd_tunnel.Tunnel(_provider, tunnel_class=_maker()):
            with pytest.raises(rsd_tunnel.TunnelBusy):
                async with rsd_tunnel.Tunnel(second_provider, tunnel_class=_maker()):
                    pass

    asyncio.run(go())
    assert dialed == []
    assert len(FakeTunnel.made) == 1


def test_a_close_that_hangs_is_held_to_the_teardown_budget(monkeypatch) -> None:
    monkeypatch.setattr(device_session, "TEARDOWN_SECONDS", 0.1)

    async def go():
        async with rsd_tunnel.Tunnel(_provider, tunnel_class=_maker(close_delay=3600)):
            pass

    started = time.monotonic()
    asyncio.run(go())
    assert time.monotonic() - started < 5


def test_a_stop_while_opening_cancels_the_open_and_frees_the_slot() -> None:
    async def go():
        tunnel = rsd_tunnel.Tunnel(_provider, tunnel_class=_maker(open_delay=3600))
        task = asyncio.ensure_future(tunnel.open())
        await asyncio.sleep(0.05)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task

    asyncio.run(go())


def test_the_real_tunnel_class_is_pymobiledevice3_s_and_takes_only_the_factory() -> None:
    from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel

    assert rsd_tunnel.default_tunnel_class() is UserspaceRsdTunnel



def test_a_close_on_a_budget_already_spent_by_the_install_waits_no_more(monkeypatch) -> None:
    """Review P4: a Stop during a TV install has one clean-up budget, the
    install's, shared with the tunnel's close; two would pass the app's
    grace and end in a SIGKILL."""
    monkeypatch.setattr(device_session, "TEARDOWN_SECONDS", 0.3)

    async def go():
        teardown = device_session.Teardown()
        await teardown(asyncio.sleep(3600))  # the install spent all of it
        started = time.monotonic()
        async with rsd_tunnel.Tunnel(_provider, tunnel_class=_maker(close_delay=3600),
                                     teardown=teardown):
            pass
        return time.monotonic() - started

    assert asyncio.run(go()) < 0.2
