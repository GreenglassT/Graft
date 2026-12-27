"""`--pair-apple-tv` and `--forget-device` (spec §2.1, §2.6, §4).

Pairing, end to end:

1. browse for a TV showing its pairing screen, in `BROWSE_SECONDS` rounds
   until one answers (`rounds` of them), sending `appletv-found` for each;
2. with several and no `--name`, stop and ask for one (`appletv-several`):
   the app shows the list and runs the verb again with the name chosen;
3. pair: `appletv-pin` when the TV shows its PIN, which is then read as one
   line on stdin, never from argv;
4. open a first tunnel and read the TV's facts (UDID, model, tvOS version,
   Developer Mode); record the pairing under that UDID and remember the
   facts and the address; `appletv-paired`, then the TV's `device` event.

A pairing that worked replaces an older record for the same TV (a TV reset
and paired again advertises a new identifier); a pairing that failed leaves
every existing record alone (`pairing.pair`), and one whose first tunnel
failed removes only the record it just wrote.

Every failure is an `AppleTVError` (the device-error exit code) with its
`kind`, sent first as `appletv-pair-failed` under --json.
"""

from __future__ import annotations

import asyncio
import sys
from collections.abc import Awaitable, Callable
from datetime import UTC, datetime
from pathlib import Path
from typing import TYPE_CHECKING, Any

from .. import device_session, devices_seen
from ..errors import AppleTVError, ConfigError
from ..terminal_text import terminal_safe
from . import facts, locate, pairing, records
from .listing import TVDevice, event_fields

if TYPE_CHECKING:
    from ..config import Config
    from ..json_output import JsonEmitter

#: How many browse rounds `--pair-apple-tv` waits for a TV to show its
#: pairing screen (`pairing.BROWSE_SECONDS` each): 30 s.
ROUNDS = 6

FORGET_NOTE = (
    "Also remove this Mac on the TV: Settings › Remotes and Devices › Remote App and Devices."
)

_KINDS: dict[type, str] = {
    pairing.NoTVWaiting: "appletv-none-waiting",
    pairing.PinRefused: "appletv-pin-refused",
    pairing.PairingTimedOut: "appletv-pairing-timed-out",
    pairing.PairingCancelled: "appletv-pairing-canceled",
    pairing.TVUnreachable: "appletv-unreachable",
    pairing.UnusableTV: "appletv-unusable",
    locate.TVNoLongerTrusts: "appletv-no-longer-trusted",
    locate.NotPaired: "appletv-not-paired",
}
#: Also: `appletv-several` (several TVs and no `--name`) and
#: `appletv-udid-conflict` (the TV reported a UDID Graft knows as an iPhone's).

SEVERAL_HINT = "run it again with --name and the TV's name, as listed above"


def kind_of(problem: BaseException) -> str:
    """The `kind` an `AppleTVError` for `problem` carries."""
    return _KINDS.get(type(problem), "appletv-unreachable")


def _say(text: str) -> None:
    print(terminal_safe(text), flush=True)


def _fail(emitter: JsonEmitter | None, message: str, kind: str, hint: str | None = None) -> AppleTVError:
    if emitter is not None:
        emitter.emit("appletv-pair-failed", kind=kind, message=message)
    return AppleTVError(message, kind=kind, hint=hint)


async def read_facts_after_pairing(pairing_id: str, *, name: str, state_dir: Path,
                                   host: str | None = None) -> tuple[facts.TVFacts, str, int]:
    """The TV's facts over a first tunnel, and the address it answered at:
    `host`, the one the PIN exchange happened at, when it's given."""
    from pymobiledevice3.remote.userspace_tunnel import TunnelProvider

    from .. import rsd_tunnel

    where: dict[str, Any] = {}

    async def provider() -> Any:
        found = await locate.connect(pairing_id, name=name, state_dir=state_dir, host=host)
        where.update(host=found.host, port=found.port)
        return TunnelProvider(service=found.service)

    from pymobiledevice3.exceptions import PyMobileDevice3Exception

    try:
        async with rsd_tunnel.Tunnel(provider) as rsd:
            tv_facts = await facts.read(rsd)
    except pairing.PairingProblem:
        raise
    except (rsd_tunnel.TunnelTimedOut, OSError, asyncio.IncompleteReadError,
            PyMobileDevice3Exception):
        # A tunnel that timed out, dropped or garbled is the TV not answering (P7).
        raise pairing.TVUnreachable(name) from None
    return tv_facts, where["host"], where["port"]


def pair_apple_tv(
    cfg: Config, *, name: str | None, emitter: JsonEmitter | None,
    read_pin: Callable[[str], Awaitable[str]] | None = None,
    find: Callable[..., Awaitable[list[pairing.WaitingTV]]] = pairing.find_waiting,
    pair: Callable[..., Awaitable[pairing.Paired]] = pairing.pair,
    read: Callable[..., Awaitable[tuple[facts.TVFacts, str, int]]] = read_facts_after_pairing,
    rounds: int = ROUNDS,
) -> TVDevice:
    """Pair with the TV showing its pairing screen (`name`, or the only one)."""
    if read_pin is None:
        read_pin = _read_pin_line
    if emitter is None:
        _say("Looking for an Apple TV waiting to pair (on the TV: Settings › Remotes and Devices "
             "› Remote App and Devices)…")

    async def browse() -> list[pairing.WaitingTV]:
        for _ in range(max(1, rounds)):
            found = await find(name=name, seconds=pairing.BROWSE_SECONDS)
            if found:
                return found
        return []

    waiting = device_session.run(browse())
    for tv in waiting:
        if emitter is not None:
            emitter.emit("appletv-found", name=tv.name, identifier=tv.identifier)
        else:
            _say(f"found {tv.name}")
    if not waiting:
        raise _fail(emitter, str(pairing.NoTVWaiting()), "appletv-none-waiting")
    if len(waiting) > 1:
        raise _fail(emitter, "Several Apple TVs are waiting to pair: choose one.",
                    "appletv-several", hint=SEVERAL_HINT)
    tv = waiting[0]

    def pin_shown(tv_name: str) -> None:
        if emitter is not None:
            emitter.emit("appletv-pin", name=tv_name)
        else:
            # Terminal's prompt, on stderr so stdout stays the listing.
            print(terminal_safe(f"Enter the PIN {tv_name} shows: "), end="", file=sys.stderr,
                  flush=True)

    try:
        paired = device_session.run(pair(tv, read_pin=read_pin, on_pin_shown=pin_shown))

        def drop_if_written() -> None:
            # Only a record this attempt wrote: a TV that still trusted the
            # record already here wrote nothing, and that record works (P2).
            if paired.wrote:
                records.drop_record(paired.pairing_id)

        try:
            tv_facts, host, port = device_session.run(
                read(paired.pairing_id, name=tv.name, state_dir=cfg.state_dir,
                     host=paired.host or None)
            )
        except BaseException:
            drop_if_written()
            raise
    except pairing.PairingProblem as e:
        raise _fail(emitter, str(e), _KINDS.get(type(e), "appletv-unreachable")) from None
    if not tv_facts.udid:
        drop_if_written()
        raise _fail(emitter, str(pairing.TVUnreachable(tv.name)), "appletv-unreachable")

    tv_name = tv_facts.name or tv.name
    # What the UDID is worth (review P5): it's what the TV says over the
    # first tunnel, opened at the host the PIN exchange happened at. The PIN
    # pairing authenticates the TV to this Mac only partly (pymobiledevice3
    # doesn't check the TV's own signature in pair-verify), so the UDID is
    # not proof of which TV this is. Hence: a UDID Graft knows as an iPhone's
    # or iPad's is refused with nothing changed (in any case,
    # `devices_seen.seen_any_case`), and an earlier record under the same
    # UDID is never deleted on that match alone; it's kept, said aloud below,
    # until the person's Forget.
    if any(_known_as_ios(f) for f in devices_seen.seen_any_case(cfg.state_dir, tv_facts.udid)):
        drop_if_written()
        raise _fail(emitter, UDID_CONFLICT, "appletv-udid-conflict")
    # `by_udid` and `remember` match the UDID whatever its case.
    old = records.by_udid(tv_facts.udid)
    earlier: tuple[str, ...] = ()
    if old is not None:
        earlier = tuple(e for e in (*old.earlier, old.pairing_id) if e != paired.pairing_id)
    records.remember(tv_facts.udid, paired.pairing_id, tv_name, earlier=earlier)
    devices_seen.remember(
        cfg.state_dir, tv_facts.udid, name=tv_name, model=tv_facts.product_type,
        os_version=tv_facts.os_version, device_class="appletv",
        developer_mode=tv_facts.developer_mode, address=host, port=port,
        last_seen=datetime.now(UTC).replace(microsecond=0).isoformat(),
    )
    device = TVDevice(
        udid=tv_facts.udid, name=tv_name, product_type=tv_facts.product_type,
        model_name=tv_facts.model, os_version=tv_facts.os_version,
        developer_mode=tv_facts.developer_mode, reachable=True,
    )
    replaced = old is not None
    registered = registered_now(cfg, tv_facts.udid, emitter=emitter)
    # The developer portal's steps are for a paid account's TV: on a free
    # Apple ID, Xcode registers it on the first build (spec §11.1), and a
    # leftover App Store Connect key isn't read.
    portal = registered is False and not cfg.free_account
    note = f"Replaced the earlier pairing for {old.name or tv_name}" if old is not None else None
    kept = (f"The earlier pairing record is kept until you Forget {tv_name}"
            if old is not None and old.pairing_id != paired.pairing_id else None)
    if emitter is not None:
        if note:
            emitter.emit("log", source="graft", line=note)
        if kept:
            emitter.emit("log", source="graft", line=kept)
        if portal:
            emitter.emit("log", source="graft", line=not_in_account(tv_name, device.udid))
        emitter.emit("appletv-paired", udid=device.udid, replaced=replaced, registered=registered)
        emitter.emit("device", **event_fields(device, is_default=cfg.is_default_tv(device.udid),
                                              registered=registered))
    else:
        if note:
            _say(note)
        if kept:
            _say(kept)
        _say(f"paired with {device.name} ({device.model_name}, tvOS "
             f"{device.os_version or 'unknown'}), UDID {device.udid}")
        if portal:
            _say(not_in_account(tv_name, device.udid))
    return device


#: How the line for a TV the developer account doesn't have begins.
NOT_IN_ACCOUNT_START = "isn't in your developer account's devices"


def not_in_account(name: str, udid: str) -> str:
    """What pairing says of a TV the developer account doesn't have: how the
    person adds it. Graft never registers a device (Decision 4 reversed,
    2026-12-01): a registration takes a yearly device slot that removing the
    device doesn't give back."""
    return (f"{name} {NOT_IN_ACCOUNT_START} yet. Graft never registers a device: add it at "
            f"developer.apple.com under Devices › +, with the platform that includes tvOS and "
            f"the UDID {udid}. Then make a tvOS App Development profile for it, or turn on "
            "automatic profiles for the app.")


def registered_now(cfg: Config, udid: str, *, emitter: JsonEmitter | None) -> bool | None:
    """Whether the developer account has the Apple TV `udid`. A free Apple ID
    never reads App Store Connect, even with a key left from a paid account:
    set up for Xcode, whether the newest profile Graft saw Xcode make for the
    team lists the TV (`xcode_tv.registry.registered`), since Xcode registers
    it on the first build; otherwise None. A paid account goes by the saved
    list (`app_store_connect.tv_udids`), read again when the TV is new to it
    (`setup_portal.refresh_registered_tvs`, a GET), as for a phone. None
    with no App Store Connect key, or when the account couldn't be read:
    pairing goes on either way."""
    if cfg.free_account:
        if not cfg.tv_through_xcode:
            return None
        from ..xcode_tv import registry

        return registry.registered(cfg, udid)
    asc = cfg.app_store_connect
    if asc is None:
        return None
    if asc.tv_udids is not None and udid.lower() in {u.lower() for u in asc.tv_udids}:
        return True
    from .. import setup_portal

    try:
        tvs = setup_portal.refresh_registered_tvs(cfg.path)
    except Exception as e:  # any failure of the read: the pairing stands
        line = f"Couldn't read your registered devices from App Store Connect: {e}"
        if emitter is not None:
            emitter.emit("log", source="graft", line=line)
        else:
            _say(line)
        return None
    return udid.lower() in {u.lower() for u in tvs}


UDID_CONFLICT = "This device reports the ID of an iPhone or iPad Graft knows; not pairing it."


def _known_as_ios(seen: dict[str, Any]) -> bool:
    """Whether what Graft remembers of a UDID is an iPhone's, iPad's or iPod
    touch's: its class says so, or (before 2.6 kept a class) its iOS
    version or product type does."""
    kind = seen.get("device_class")
    if kind is not None:
        return kind != "appletv"
    model = seen.get("model") or ""
    return bool(seen.get("ios_version")) or model.startswith(("iPhone", "iPad", "iPod"))


async def _read_pin_line(_tv_name: str) -> str:
    """The PIN, as one line on stdin: from the app's sheet, or typed in
    Terminal."""
    return await pairing.read_pin_line()


def forget_device(cfg: Config, udid: str, *, emitter: JsonEmitter | None) -> None:
    """Forget This Apple TV: its pair record and what Graft remembers of it.
    An iPhone or iPad is refused: macOS keeps its pairing (usbmux)."""
    tv = records.by_udid(udid)
    if tv is None:
        seen = devices_seen.seen(cfg.state_dir, udid) or next(
            (f for u, f in devices_seen.load(cfg.state_dir).items() if u.casefold() == udid.casefold()),
            {},
        )
        if seen and seen.get("device_class") != "appletv":
            raise ConfigError(
                f"{devices_seen.label(cfg.state_dir, udid)} is an iPhone or iPad: usbmux pairing "
                "is managed by macOS, not Graft",
                hint="to stop trusting this Mac on the device, use Settings › General › Transfer or "
                "Reset › Reset › Reset Location & Privacy on it",
            )
        raise ConfigError(f"Graft has no Apple TV paired with UDID {udid}",
                          hint="graft --devices lists the paired ones")
    records.forget(tv.udid)
    devices_seen.forget(cfg.state_dir, tv.udid)
    if emitter is not None:
        emitter.emit("device-forgotten", udid=tv.udid, note=FORGET_NOTE)
    else:
        _say(f"forgot {tv.name or tv.udid}. {FORGET_NOTE}")

