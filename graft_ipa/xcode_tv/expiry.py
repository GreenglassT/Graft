"""When a free Apple ID's Apple TV app stops opening (spec §5.6): its profile
lasts 7 days, and Xcode makes a new one only after the old one has expired.

The expiry is read from the signed profiles (`sign.TVSigned.expires`) and
recorded with each install (`deliveries.profile_expires`), never worked out as
7 days from the current time."""

from __future__ import annotations

from datetime import UTC, datetime

#: What the row says once the profile has ended.
STOPPED = "Stopped opening. Re-sign to fix."
#: A re-sign that got back a profile that has ended: nothing is installed, and
#: the app's hourly check tries again.
NOT_RENEWED = "Xcode didn't make a new profile yet. Graft tries again within the hour."

NORMAL = "normal"
AMBER = "amber"


def profile_expired(expires: datetime, now: datetime) -> bool:
    """True once `now` is at or past `expires`. Automatic re-sign and a
    Re-install's re-sign both go by this, and only this: before it, Xcode hands
    back the same profile, so a re-sign can't extend the app's life."""
    return now >= expires


def expiry_text(expires: datetime, now: datetime) -> tuple[str, str]:
    """The Apple TV page's line for one install, and its tone (`normal` until
    the profile ends, `amber` after). Days count by calendar day in `now`'s
    time zone: "Expires today" until midnight, "Expires in 1 day" the next
    day."""
    if profile_expired(expires, now):
        return STOPPED, AMBER
    days = (expires.astimezone(now.tzinfo).date() - now.date()).days
    if days <= 0:
        return "Expires today", NORMAL
    return ("Expires in 1 day" if days == 1 else f"Expires in {days} days"), NORMAL


def to_iso(at: datetime) -> str:
    """`at` as the log keeps it: ISO 8601 in UTC, ending in `Z`."""
    return at.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def from_iso(text: str | None) -> datetime | None:
    """What `to_iso` wrote, or None for nothing recorded or text that isn't a date."""
    if not text:
        return None
    try:
        return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)
    except ValueError:
        return None
