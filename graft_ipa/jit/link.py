"""Whether the device is still on the cable (phone test T3).

pymobiledevice3's userspace TCP never errors when the cable is pulled: the
tunnel's own watcher didn't fire, and a session stayed "attached" 75 s after
the pull. A heartbeat over the tunnel can't see it either: it rides the same
TCP, and its relay's peer is this very process, so it's always answered.
usbmuxd is macOS's own daemon and knows the cable, so the session asks it.

Polled (one short usbmux connection a second) rather than usbmux's `Listen`
stream, whose `Detached` names only a usbmux device id. USB only: 2.5 opens
JIT over a cable alone (spec Decision 3), so a device that stays reachable
over Wi-Fi sync has still left.
"""

from __future__ import annotations

import asyncio

POLL_SECONDS = 1.0
#: Each poll's own limit: pymobiledevice3's plist `get_device_list` ignores
#: the timeout it's given. A poll that runs out is a miss.
LIST_SECONDS = 2.0
#: Polls in a row without the device on USB that make a drop: one miss is a
#: blip (usbmuxd busy), three are a cable out, about 3 s after the pull.
MISSES = 3


async def gone_from_usb(
    udid: str, *, poll: float | None = None, misses: int | None = None, sleep=asyncio.sleep,
) -> None:
    """Return once `udid` hasn't been on USB for `misses` polls in a row; a
    usbmuxd that doesn't answer, or not within `LIST_SECONDS`, counts as a miss."""
    from pymobiledevice3 import usbmux

    poll = POLL_SECONDS if poll is None else poll
    misses = MISSES if misses is None else misses
    missed = 0
    while True:
        try:
            listed = await asyncio.wait_for(usbmux.list_devices(), LIST_SECONDS)
            here = any(d.is_usb and d.matches_udid(udid) for d in listed)
        except Exception:  # TimeoutError included
            here = False
        missed = 0 if here else missed + 1
        if missed >= misses:
            return
        await sleep(poll)
