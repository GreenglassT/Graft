"""`RsdDevice`'s wiring to pymobiledevice3, with pymobiledevice3's classes
replaced: the tunnel opens through Graft's own lockdown (its Trust prompt
and limit), never pymobiledevice3's silent autopair, and closing takes the
debugger, the DVT channel and the tunnel down."""

from __future__ import annotations

import asyncio
from pathlib import Path

from graft_ipa import device_session
from graft_ipa.jit import session

UDID = "0000XXXX-XXXXXXXXXXXXJIT1"


def test_the_tunnel_opens_through_graft_s_own_lockdown(monkeypatch, tmp_path: Path) -> None:
    from pymobiledevice3.remote import tunnel_service, userspace_tunnel

    seen: dict = {}

    async def open_lockdown(udid, **_kw):
        seen["lockdown_for"] = udid
        return "lockdown"

    async def create(cls, lockdown):
        seen["proxy_over"] = lockdown
        return "core-device-proxy"

    class FakeTunnel:
        def __init__(self, **kwargs):
            seen["tunnel_kwargs"] = kwargs
            self.closed = False

        async def aopen(self):
            seen["provider"] = await seen["tunnel_kwargs"]["provider_factory"]()
            return "rsd"

        async def aclose(self):
            seen["tunnel_closed"] = True

    monkeypatch.setattr(device_session, "open_lockdown", open_lockdown)
    monkeypatch.setattr(tunnel_service.CoreDeviceTunnelProxy, "create", classmethod(create))
    monkeypatch.setattr(userspace_tunnel, "UserspaceRsdTunnel", FakeTunnel)

    device = session.RsdDevice(UDID, name="Example iPhone", ios_version="26.1", state_dir=tmp_path)
    asyncio.run(device.open())
    assert seen["lockdown_for"] == UDID and seen["proxy_over"] == "lockdown"
    assert set(seen["tunnel_kwargs"]) == {"provider_factory"}
    assert seen["provider"].service == "core-device-proxy" and seen["provider"].lockdown == "lockdown"

    asyncio.run(device.close())
    assert seen["tunnel_closed"]
