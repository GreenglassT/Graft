"""Which Apple certificates can sign an app for a device.

A Developer ID certificate signs Mac apps outside the App Store and is never
in an iPhone, iPad or Apple TV profile: it's refused always. A distribution
certificate ("Apple Distribution", "iPhone Distribution") signs with an Ad
Hoc or Enterprise profile, which Graft supports, but is never in a
development profile: it's refused only with one. Before this, either was
caught only as "not in the profile", which sent the person looking in the
wrong place. A development certificate ("Apple Development: …", or the older
"iPhone Developer: …") is never refused here.
"""

from __future__ import annotations

#: Never for a device.
_DEVELOPER_ID = ("Developer ID", "a Developer ID certificate, for Mac apps outside the App Store")
#: For a device only through an Ad Hoc or Enterprise profile.
_DISTRIBUTION: tuple[tuple[str, str], ...] = (
    ("Apple Distribution", "a distribution certificate, for Ad Hoc, Enterprise and App Store profiles"),
    ("iPhone Distribution", "a distribution certificate, for Ad Hoc, Enterprise and App Store profiles"),
)

HINT = ("in Keychain Access, under My Certificates, export the one named "
        "Apple Development: …, with its key")


def refusal(common_name: str | None, *, development_profile: bool | None = None) -> str | None:
    """Why a certificate named `common_name` can't sign for a device with
    this profile, or None when it can, or when there's nothing to tell by.
    `development_profile`: the profile grants `get-task-allow`
    (`mobileprovision.is_development`); None when no profile is in hand, so
    only a Developer ID certificate is refused."""
    if not common_name:
        return None
    prefix, what = _DEVELOPER_ID
    if common_name.startswith(prefix):
        return f"this is {what}; installing on a device needs an Apple Development certificate"
    if development_profile:
        for prefix, what in _DISTRIBUTION:
            if common_name.startswith(prefix):
                return f"this is {what}; a development profile needs an Apple Development certificate"
    return None
