"""The two backends, behind one interface.

Each module (`frida_ios_dump`, `bagbak`) has the same few functions:

    installed()        whether it is set up on this Mac
    status(facts)      whether it can dump from this device (`decrypt_ready`)
    pulls_over_ssh()   whether a dump needs SSH to the device (it, or Graft's
                       copy of the app for bagbak 5.x, logs in)
    run(...)           dump an app into a folder, returning a DecryptResult
    name_failure(...)  what a failed run means (`diagnose`)

so the flow can treat them alike and ask by name.
"""

from __future__ import annotations

from types import ModuleType

from .. import compat
from ..base import BAGBAK, FRIDA
from . import bagbak, frida_ios_dump

#: By name, in the order `available` lists them.
_BY_NAME: dict[str, ModuleType] = {BAGBAK: bagbak, FRIDA: frida_ios_dump}

NAMES: tuple[str, ...] = tuple(_BY_NAME)


def get(name: str) -> ModuleType:
    """The backend module called `name`; KeyError for one that doesn't exist."""
    return _BY_NAME[name]


def other(name: str) -> str:
    """The backend that isn't `name`."""
    return BAGBAK if name == FRIDA else FRIDA


def available() -> list[str]:
    """Which backends are installed on this Mac."""
    return [name for name, module in _BY_NAME.items() if module.installed()]


def ordered(names: list[str], *, frida_major: int | None = None) -> list[str]:
    """`names`, best first, as the table orders them for the phone's
    frida-server major (`compat`; today's order when it's unknown), leaving
    out any the table rules out. The one ranking: the readiness check's
    recommendation and a dump's opening backend both come from it.
    """
    return [name for name in compat.order_for(frida_major) if name in names]

