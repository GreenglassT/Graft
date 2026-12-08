"""One userspace RSD tunnel to a device: no root, no daemon, no listening
socket, and gone when the CLI exits.

pymobiledevice3's `UserspaceRsdTunnel` runs a TCP/IP stack in this process
and hands back a connected `RemoteServiceDiscoveryService`, which is a
lockdown-service provider like a usbmux lockdown session: InstallationProxy
and AFC run over it unchanged (`device_install`). What reaches the device is
the caller's `provider_factory`, an async callable returning a
`TunnelProvider`:

- Apple TV (2.6): RemotePairing to the TV's address over Wi-Fi
  (`appletv.locate`), since an Apple TV is never on usbmux;
- Open with JIT: CoreDeviceProxy over a USB lockdown session.

Whichever feature landed first wrote this module; the other uses it.

`Tunnel` adds what Graft needs around pymobiledevice3's handle:

- the open has a limit (`OPEN_SECONDS`). A device that answers the first
  packet and then nothing held the open with no word, as a half-open
  lockdown handshake once held every verb (`device_session.open_lockdown`).
  Measured on an Apple TV at a known address: 0.97 s;
- the close is on one clean-up budget (`device_session.Teardown`), so a
  device that stopped answering can't hold a Stop past the app's grace;
- one tunnel per process. pymobiledevice3's stack is a process-wide
  singleton and refuses a second one too, but only after the second's
  provider has dialed the device; this refuses before.

A Stop (`device_session.run`) cancels an open in progress: the open is
abandoned on the clean-up budget and the slot is freed, then the
cancellation goes on.
"""

from __future__ import annotations

import asyncio
import contextlib
from collections.abc import Awaitable, Callable
from typing import Any

from .device_session import Teardown

#: How long opening the tunnel may take, the provider's dial included.
OPEN_SECONDS = 20.0

ProviderFactory = Callable[[], Awaitable[Any]]


class TunnelTimedOut(Exception):
    """The tunnel didn't open within `OPEN_SECONDS`."""


class TunnelBusy(Exception):
    """This process already has a tunnel open."""


_active: Tunnel | None = None


def active() -> Tunnel | None:
    """The tunnel this process has open (or is opening), if any."""
    return _active


def default_tunnel_class() -> type:
    """pymobiledevice3's `UserspaceRsdTunnel`, imported only when a tunnel
    is opened: it pulls in the userspace TCP stack."""
    from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel

    return UserspaceRsdTunnel


class Tunnel:
    """`async with Tunnel(provider_factory) as rsd:`: the connected RSD,
    within `open_seconds`; closed on the way out, whatever happened.

    `tunnel_class` is a seam for tests: anything built as
    `tunnel_class(provider_factory=…)` with `aopen()` and `aclose()`.
    """

    def __init__(
        self, provider_factory: ProviderFactory, *, open_seconds: float = OPEN_SECONDS,
        tunnel_class: Callable[..., Any] | None = None, teardown: Teardown | None = None,
    ) -> None:
        self.provider_factory = provider_factory
        self.open_seconds = open_seconds
        self._tunnel_class = tunnel_class
        #: The clean-up budget the close shares: the install's, when the
        #: tunnel serves one, so a Stop spends one budget, not two (review P4).
        self._teardown = teardown
        self._tunnel: Any = None
        self.rsd: Any = None

    async def open(self) -> Any:
        global _active
        if _active is not None:
            raise TunnelBusy("a tunnel to a device is already open in this process")
        _active = self
        try:
            make = self._tunnel_class or default_tunnel_class()
            self._tunnel = make(provider_factory=self.provider_factory)
            opening = asyncio.ensure_future(self._tunnel.aopen())
            try:
                done, _ = await asyncio.wait({opening}, timeout=self.open_seconds)
            except BaseException:  # a Stop mid-open
                await self._abandon(opening)
                raise
            if not done:
                await self._abandon(opening)
                raise TunnelTimedOut(
                    f"the device didn't open a connection within {self.open_seconds:.0f} s"
                )
            self.rsd = opening.result()
            return self.rsd
        except BaseException:
            self._tunnel = None
            _active = None
            raise

    async def _abandon(self, opening: asyncio.Future[Any]) -> None:
        """Cancel an open in progress and wait for it to unwind (pymobiledevice3
        closes what it had acquired), then close the handle: all on one budget."""
        opening.cancel()
        teardown = self._teardown or Teardown()
        await teardown(asyncio.wait({opening}))
        if self._tunnel is not None:
            await teardown(self._tunnel.aclose())
        if opening.done() and not opening.cancelled():
            # Retrieved, so asyncio doesn't log an exception nobody read.
            with contextlib.suppress(BaseException):
                opening.exception()

    async def close(self) -> None:
        global _active
        tunnel, self._tunnel, self.rsd = self._tunnel, None, None
        try:
            if tunnel is not None:
                await (self._teardown or Teardown())(tunnel.aclose())
        finally:
            if _active is self:
                _active = None

    async def __aenter__(self) -> Any:
        return await self.open()

    async def __aexit__(self, *_exc: object) -> None:
        await self.close()
