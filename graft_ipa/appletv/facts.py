"""What an Apple TV says about itself over the tunnel (spec §2.1 step 5,
§2.6): its UDID, model, tvOS version and Developer Mode.

The RSD handshake's `peer_info` carries the UDID, product type, OS version
and build; the remote lockdown session RSD opens carries the name the TV
gives itself; Developer Mode is `com.apple.security.mac.amfi`
`DeveloperModeStatus`, read as Phase 0 read it. A read that fails or takes
too long is no answer (None), never an error: the facts are for naming the
TV and for the build's checks, which treat unknown as their own case.
"""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from typing import Any

#: How long the Developer Mode read may take.
READ_SECONDS = 10.0

DEVELOPER_MODE_DOMAIN = "com.apple.security.mac.amfi"
DEVELOPER_MODE_KEY = "DeveloperModeStatus"

#: What to call each Apple TV that runs tvOS 17 or later (the ones that pair
#: over RemotePairing), by product type. A newer one is "Apple TV".
MODELS: dict[str, str] = {
    "AppleTV5,3": "Apple TV HD",
    "AppleTV6,2": "Apple TV 4K",
    "AppleTV11,1": "Apple TV 4K (2nd generation)",
    "AppleTV14,1": "Apple TV 4K (3rd generation)",
}


@dataclass(frozen=True)
class TVFacts:
    udid: str
    name: str | None
    product_type: str | None
    model: str
    os_version: str | None
    build_version: str | None
    device_class: str | None
    developer_mode: bool | None


def model_name(product_type: str | None) -> str:
    return MODELS.get(product_type or "", "Apple TV")


def _text(value: Any) -> str | None:
    return (value.strip() or None) if isinstance(value, str) else None


async def developer_mode(rsd: Any) -> bool | None:
    """True or False as the TV says it, or None for no answer."""
    try:
        value = await asyncio.wait_for(
            rsd.get_value(domain=DEVELOPER_MODE_DOMAIN, key=DEVELOPER_MODE_KEY), READ_SECONDS
        )
    except Exception:
        return None
    return value if isinstance(value, bool) else None


async def read(rsd: Any) -> TVFacts:
    """The facts of the TV `rsd` (a connected RSD) is open to."""
    props = (rsd.peer_info or {}).get("Properties", {}) if isinstance(rsd.peer_info, dict) else {}
    values = rsd.all_values if isinstance(getattr(rsd, "all_values", None), dict) else {}
    product_type = _text(props.get("ProductType"))
    return TVFacts(
        udid=str(props.get("UniqueDeviceID") or ""),
        name=_text(values.get("DeviceName")),
        product_type=product_type,
        model=model_name(product_type),
        os_version=_text(props.get("OSVersion")),
        build_version=_text(props.get("BuildVersion")),
        device_class=_text(props.get("DeviceClass")),
        developer_mode=await developer_mode(rsd),
    )
