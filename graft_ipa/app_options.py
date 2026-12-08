"""Graft's advanced app options: which builds use each one, how each is
checked, and the Info.plist keys Edit App knows (spec §3, §4, §7, §9.1).

Every reader asks this module, never its own copy: the config loader, the
cyan command (`cyan_runner.build_command`, through `for_target`), the check
after cyan (`cyan_runner.verify_applied`), the delivery digest, the build
log, `--set-app-options`' warnings, and `--describe`, which the app's locks
and notes are pinned to (`CLIContractTests`). When LiveContainer changes what
it reads from a guest app, this is the one place to edit.

It imports nothing of Graft's but `errors`, so `config` can use its checks.
"""

from __future__ import annotations

import dataclasses
import json
import math
import re
from dataclasses import dataclass, field
from typing import Any

from . import cyan_flags
from .errors import ConfigError

#: Where a build goes: into LiveContainer, signed and installed (sideload),
#: written to a file (`--export-ipa`), or made for this Mac (`--for-playcover`).
TARGETS: tuple[str, ...] = ("livecontainer", "sideload", "export", "mac")

TARGET_LABELS: dict[str, str] = {
    "livecontainer": "LiveContainer",
    "sideload": "Sideload",
    "export": "Export IPA",
    "mac": "this Mac",
}

#: The advanced fields under an app's `cyan:` block, in the order cyan 1.4.4
#: applies their flags (`-v -m -k -l -x`, then `-w -d -s -q`).
FIELDS: tuple[str, ...] = (
    "app_version", "minimum_ios", "icon", "info_plist", "export_entitlements",
    "remove_watch_app", "enable_documents", "export_fakesign", "thin",
)

#: What each field is called in a sentence: the build log's line.
LABELS: dict[str, str] = {
    "app_version": "version",
    "minimum_ios": "minimum iOS",
    "icon": "icon",
    "info_plist": "Info.plist keys",
    "export_entitlements": "entitlements",
    "remove_watch_app": "Remove the Apple Watch app",
    "enable_documents": "Show its Documents in Files",
    "export_fakesign": "fakesign",
    "thin": "Keep only arm64 code",
}

_EXPORT_ONLY = "only Export IPA… uses it"
#: The fields only an export uses.
EXPORT_ONLY: frozenset[str] = frozenset({"export_fakesign", "export_entitlements"})

#: Why a field does nothing for a build target (spec §4.2, phase 0). A field
#: missing here, or a target missing under it, is used.
NOT_USED: dict[str, dict[str, str]] = {
    "minimum_ios": {
        "livecontainer": "LiveContainer doesn't check an app's minimum iOS",
        "mac": "PlayCover lowers any minimum iOS above 11 to 11",
    },
    "enable_documents": {
        "livecontainer": (
            "in LiveContainer, iOS uses LiveContainer's own Files setting, which is already on"
        ),
        "mac": "a Mac has no Files app for iOS apps",
    },
    "export_fakesign": {t: _EXPORT_ONLY for t in ("livecontainer", "sideload", "mac")},
    "export_entitlements": {t: _EXPORT_ONLY for t in ("livecontainer", "sideload", "mac")},
}

#: The build targets that use each field.
APPLIES: dict[str, frozenset[str]] = {
    f: frozenset(t for t in TARGETS if t not in NOT_USED.get(f, {})) for f in FIELDS
}

#: Each field's value while unset: what `for_target` puts back.
DEFAULTS: dict[str, Any] = {
    "app_version": None, "minimum_ios": None, "icon": None, "info_plist": {},
    "export_entitlements": {}, "remove_watch_app": False, "enable_documents": False,
    "export_fakesign": False, "thin": False,
}


#: What an Apple TV app can't use (2.6), whatever its target: the icon (cyan's
#: `-k` writes iOS icon files; a tvOS icon is a layered image stack in an
#: asset catalog), the Apple Watch app, Files, LiveContainer, Strip
#: supported devices (`-u`: UISupportedDevices is an iOS key), and an
#: export's Fakesign (`-s`, for TrollStore, which installs iPhone and iPad
#: apps only: the 2.6 hands-on's P2). Edit App locks them, with
#: `TVOS_REASON` (Fakesign in its own words); `--set-app-options` refuses
#: them.
TVOS_LOCKED: frozenset[str] = frozenset({
    "icon", "remove_watch_app", "enable_documents", "lc_bundle_id", "strip_supported_devices",
    "export_fakesign",
})
TVOS_REASON = "Not for Apple TV apps"


def for_platform(opts: Any, platform: str) -> Any:
    """`opts` with what an Apple TV app can't use put back to its default:
    what cyan is given for a tvOS build or export. Unchanged for iOS."""
    if platform != "tvos":
        return opts
    return dataclasses.replace(opts, icon=None, remove_watch_app=False, enable_documents=False,
                               strip_supported_devices=False, export_fakesign=False)


def applies(name: str, target: str) -> bool:
    return target in APPLIES[name]


def not_used_reason(name: str, target: str) -> str | None:
    return NOT_USED.get(name, {}).get(target)


def is_set(value: Any) -> bool:
    """Whether a field's value asks cyan for anything: not None, "", False or {}."""
    if value is None or value is False:
        return False
    return value != "" and value != {}


def for_target(opts: Any, target: str) -> Any:
    """`opts` (a `CyanOptions`) with every field `target` doesn't use put back
    to its default: what cyan is given. The app's own options stay as they
    are, in config.yaml, for when its delivery uses them again."""
    return dataclasses.replace(
        opts, **{f: _fresh(DEFAULTS[f]) for f in FIELDS if not applies(f, target)}
    )


def _fresh(value: Any) -> Any:
    return dict(value) if isinstance(value, dict) else value


def report(opts: Any, target: str, *, platform: str = "ios") -> tuple[list[str], list[dict[str, str]]]:
    """The set fields `target` uses, and the set fields it doesn't, each with
    why: the `stage` event `cyan`/`end`'s `options_applied` and
    `options_skipped` (spec §9.3). An Apple TV app's locked fields are
    skipped with `TVOS_REASON`."""
    applied: list[str] = []
    skipped: list[dict[str, str]] = []
    for name in FIELDS:
        if not is_set(getattr(opts, name)):
            continue
        reason = (TVOS_REASON if platform == "tvos" and name in TVOS_LOCKED
                  else not_used_reason(name, target))
        if reason is None:
            applied.append(name)
        else:
            skipped.append({"field": name, "reason": reason})
    return applied, skipped


def log_line(applied: list[str], skipped: list[dict[str, str]], target: str) -> str | None:
    """The build log's line after cyan, or None when there's nothing to say.
    The export-only fields aren't named as not used: their names say so, and
    every other build would name them. `options_skipped` still lists them."""
    parts: list[str] = []
    if applied:
        parts.append("Applied: " + ", ".join(LABELS[f] for f in applied) + ".")
    named = [s["field"] for s in skipped if s["field"] not in EXPORT_ONLY]
    if named:
        parts.append(f"Not used for {TARGET_LABELS[target]}: "
                     + ", ".join(LABELS[f] for f in named) + ".")
    return " ".join(parts) or None


# --- cyan's own spellings ---------------------------------------------------------

#: cyan 1.4.4's flag for each field, short then long (`cyan/__main__.py`).
CYAN_FLAGS: dict[str, tuple[str, ...]] = {
    "app_version": ("-v",), "minimum_ios": ("-m",), "icon": ("-k",), "info_plist": ("-l",),
    "export_entitlements": ("-x",), "remove_watch_app": ("-w", "--no-watch"),
    "enable_documents": ("-d", "--enable-documents"), "export_fakesign": ("-s", "--fakesign"),
    "thin": ("-q", "--thin"),
}

#: Every cyan flag a set field passes, by its short spelling: its own, and
#: `-l` too for Show its Documents in Files, which merges
#: LSSupportsOpeningDocumentsInPlace through it (`cyan_runner.plist_to_merge`).
#: A .cyan file (`-z`) too, beside a field whose value it can set: it sets
#: `v`, `m`, `k`, `l` and `x` after cyan's argparse has read the flags, so
#: it overlaps them as their own flags do (`l` covers Files' merge).
PASSES: dict[str, tuple[str, ...]] = {
    **{f: (CYAN_FLAGS[f][0],) for f in FIELDS},
    "enable_documents": ("-d", "-l", "-z"),
    **{f: (CYAN_FLAGS[f][0], "-z")
       for f in ("app_version", "minimum_ios", "icon", "info_plist", "export_entitlements")},
}


def extra_args_overlap(name: str, extra_args: list[str]) -> str | None:
    """The `cyan.extra_args` entry that passes a cyan flag `name` passes too
    (`PASSES`), or None. cyan takes the last value it's given, which would be
    `extra_args`'. Read as cyan reads them (`cyan_flags`): the entry is the
    one that names the option, not its value."""
    wanted = set(PASSES[name])
    for i, arg in enumerate(extra_args):
        # The first entry whose prefix gives the option is the one naming it.
        if any(g.option in wanted for g in cyan_flags.parse(extra_args[: i + 1])):
            return arg
    return None


# --- versions ---------------------------------------------------------------------

_VERSION = re.compile(r"[0-9]{1,9}(?:\.[0-9]{1,9}){0,2}")
_MINIMUM = re.compile(r"[0-9]{1,2}(?:\.[0-9]{1,2}){0,2}")


def check_app_version(text: str, *, where: str = "--app-version") -> str:
    value = text.strip()
    if not (value.isascii() and _VERSION.fullmatch(value)):
        raise ConfigError(
            f"{where} must be one to three whole numbers with periods between, "
            f"such as 99.0, not {text!r}"
        )
    return value


def check_minimum_ios(text: str, *, where: str = "--minimum-ios") -> str:
    value = text.strip()
    if not (value.isascii() and _MINIMUM.fullmatch(value)) or not 9 <= int(value.split(".")[0]) <= 40:
        raise ConfigError(f"{where} must be an iOS version from 9 to 40, such as 15.0, not {text!r}")
    return value


# --- Info.plist keys (spec §4.3, §7; phase 0) -------------------------------------

ORIENTATIONS: tuple[str, ...] = (
    "UIInterfaceOrientationPortrait",
    "UIInterfaceOrientationPortraitUpsideDown",
    "UIInterfaceOrientationLandscapeLeft",
    "UIInterfaceOrientationLandscapeRight",
)

#: What a key's type takes, in a sentence.
_TYPE_WORDS = {
    "boolean": "a Boolean", "number": "a number", "text": "text",
    "number-list": "a list of numbers", "text-list": "a list of text",
}


@dataclass(frozen=True)
class KnownKey:
    #: "boolean", "number", "text", "number-list" or "text-list".
    type: str
    #: What a list may hold, or None.
    allowed: tuple[Any, ...] | None
    #: Per target: "works", "untested", "conditional", "partial" or "none".
    effects: dict[str, str] = field(hash=False)
    #: Per target, the note the app shows on the key's row, or None.
    notes: dict[str, str | None] = field(hash=False)


def _ios(lc: Any, ios: Any, mac: Any) -> dict[str, Any]:
    """One value per target; Export IPA installs as Sideload does."""
    return {"livecontainer": lc, "sideload": ios, "export": ios, "mac": mac}


_PLAYCOVER = "Untested with PlayCover."
_GAME_MODE_LC = "No effect in LiveContainer: iOS reads Game Mode from LiveContainer's own Info.plist."
_GAME_MODE = KnownKey("boolean", None, _ios("none", "works", "untested"),
                      _ios(_GAME_MODE_LC, None, _PLAYCOVER))

#: The keys Edit App knows: each one's type, and its effect and note per target.
KNOWN_KEYS: dict[str, KnownKey] = {
    "UIRequiresFullScreen": KnownKey(
        "boolean", None, _ios("none", "untested", "untested"),
        _ios("No effect in LiveContainer: iOS uses LiveContainer's own setting.",
             "On iPad only. Graft hasn't tried it on one yet.", _PLAYCOVER),
    ),
    "UIDeviceFamily": KnownKey(
        "number-list", (1, 2), _ios("conditional", "untested", "untested"),
        _ios("In LiveContainer, only with the app's Compatibility Mode on. With it off, "
             "every app already runs at LiveContainer's size.",
             "The app's layout may not fit an iPad. Graft hasn't tried it on one yet.",
             "Untested with PlayCover, which has its own window settings."),
    ),
    "CADisableMinimumFrameDurationOnPhone": KnownKey(
        "boolean", None, _ios("untested", "untested", "none"),
        _ios("LiveContainer already allows 120 Hz. Either way, the app has to ask for more "
             "than 60 Hz itself.",
             "Lifts iOS's 60 Hz cap on ProMotion iPhones. The app still has to ask for more "
             "than 60 Hz itself.",
             "No effect on a Mac."),
    ),
    "GCSupportsGameMode": _GAME_MODE,
    "LSSupportsGameMode": _GAME_MODE,
    "LSApplicationCategoryType": dataclasses.replace(_GAME_MODE, type="text"),
    "UISupportedInterfaceOrientations": KnownKey(
        "text-list", ORIENTATIONS, _ios("partial", "works", "untested"),
        _ios("In LiveContainer, LiveContainer's own list limits what iOS allows on iPhone. "
             "Its Orientation Lock is the sure way.", None, _PLAYCOVER),
    ),
}


@dataclass(frozen=True)
class MenuEntry:
    label: str
    #: What choosing it adds, key by key.
    adds: dict[str, Any] = field(hash=False)


#: Edit App's Add key menu, in order. "Other key…" is the app's own.
ADD_MENU: tuple[MenuEntry, ...] = (
    MenuEntry("Full screen only on iPad", {"UIRequiresFullScreen": True}),
    MenuEntry("Run as an iPad app on iPad", {"UIDeviceFamily": [1, 2]}),
    MenuEntry("Allow 120 Hz on ProMotion iPhones", {"CADisableMinimumFrameDurationOnPhone": True}),
    # All three: two alone didn't turn Game Mode on (phase 0), as with
    # LiveContainer's own "Allow Game Mode" plus "Set Category as Game".
    MenuEntry("Allow Game Mode", {
        "GCSupportsGameMode": True, "LSSupportsGameMode": True,
        "LSApplicationCategoryType": "public.app-category.games",
    }),
    MenuEntry("Screen orientations", {"UISupportedInterfaceOrientations": list(ORIENTATIONS)}),
)

#: The note on a key Graft doesn't know, per target.
OTHER_KEY_NOTES: dict[str, str | None] = _ios(
    "Graft doesn't know if LiveContainer uses this key. iOS reads most keys that change how "
    "it treats an app from LiveContainer's own Info.plist.",
    None, None,
)


@dataclass(frozen=True)
class Reserved:
    #: In the app's words: the option to use instead.
    reason: str
    #: The CLI's flag for it, for the CLI's hint, or None.
    flag: str | None


def _reserving(keys: tuple[str, ...], reason: str, flag: str | None) -> dict[str, Reserved]:
    return {k: Reserved(reason, flag) for k in keys}


_SETS = "Graft sets this itself: use "

#: The keys `-l` may not set (spec §7, and phase 0's documents key). cyan
#: merges `-l` after `-n`, `-v`, `-b`, `-m` and `-k`, so these would undo them.
RESERVED: dict[str, Reserved] = {
    **_reserving(("CFBundleIdentifier",), _SETS + "Keep bundle id.", "--[no-]keep-bundle-id"),
    **_reserving(("CFBundleDisplayName", "CFBundleName"), _SETS + "Display name.", "--display-name"),
    **_reserving(("CFBundleShortVersionString", "CFBundleVersion"), _SETS + "Version.",
                 "--app-version"),
    **_reserving(("MinimumOSVersion",), _SETS + "Minimum iOS.", "--minimum-ios"),
    **_reserving(("CFBundleIcons", "CFBundleIcons~ipad", "CFBundleIconFiles", "CFBundleIconFile",
                  "CFBundleIconName"), _SETS + "Icon.", "--icon"),
    **_reserving(("UISupportedDevices",), _SETS + "Strip supported devices.",
                 "--[no-]strip-supported-devices"),
    **_reserving(("UIFileSharingEnabled", "UISupportsDocumentBrowser",
                  "LSSupportsOpeningDocumentsInPlace"),
                 _SETS + "Show its Documents in Files.", "--[no-]enable-documents"),
    **_reserving(("CFBundleExecutable", "CFBundlePackageType", "CFBundleSupportedPlatforms",
                  "CFBundleInfoDictionaryVersion"),
                 "Changing this stops the app from installing.", None),
}
#: Prefixes, case-sensitive: LiveContainer moves `LCPatchRevision` and its
#: kin out of a guest's Info.plist, and reads `LCBundleIdentifier` over
#: `CFBundleIdentifier` (spec §4.1).
RESERVED_PREFIXES: dict[str, Reserved] = {
    "LC": Reserved("LiveContainer uses keys that start with LC for itself.", None),
}


def reserved(key: str) -> Reserved | None:
    if key in RESERVED:
        return RESERVED[key]
    return next((r for p, r in RESERVED_PREFIXES.items() if key.startswith(p)), None)


MAX_KEYS = 32
MAX_BYTES = 16 * 1024
_CONTROL = re.compile(r"[\x00-\x1f\x7f]")
#: What text in a value may not hold: every C0 control but a tab and a line
#: feed. plistlib can't write the others, and a carriage return comes back
#: from the plist as a line feed, so cyan's output would never match.
_TEXT_CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f]")


def parse_json_object(text: str, *, flag: str) -> dict[str, Any]:
    """`text` as a JSON object, refusing a key named twice and NaN, each a
    `ConfigError` naming `flag`."""

    def no_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
        seen: dict[str, Any] = {}
        for key, value in pairs:
            if key in seen:
                raise ConfigError(f"{flag} names {key} twice")
            seen[key] = value
        return seen

    def no_constant(name: str) -> Any:
        raise ValueError(f"{name} isn't a number a plist can hold")

    try:
        value = json.loads(text, object_pairs_hook=no_duplicates, parse_constant=no_constant)
    except ValueError as e:
        raise ConfigError(
            f"{flag} isn't valid JSON: {e}",
            hint="pass a JSON object of keys and values, or '{}' to clear it",
        ) from None
    if not isinstance(value, dict):
        raise ConfigError(f"{flag} must be a JSON object, not {type(value).__name__}")
    return value


def _utf8(text: str) -> bool:
    """Whether `text` encodes as UTF-8: not when it holds a lone surrogate,
    which is how invalid UTF-8 in argv arrives (surrogateescape). Such text
    saves and reloads, then fails every plist write, and an event carrying it
    is one Swift's JSONDecoder refuses."""
    try:
        text.encode("utf-8")
    except UnicodeEncodeError:
        return False
    return True


def check_key(key: Any, *, where: str) -> str:
    if not isinstance(key, str) or not key:
        raise ConfigError(f"{where} has an empty key")
    if not _utf8(key):
        raise ConfigError(f"{where}: {key!r} isn't valid UTF-8 text")
    if key != key.strip() or _CONTROL.search(key):
        raise ConfigError(f"{where}: {key!r} starts or ends with a space, or holds a control character")
    if len(key) > 128:
        raise ConfigError(f"{where}: {key[:32]}… is longer than 128 characters")
    return key


def plist_value(value: Any, *, where: str) -> Any:
    """`value` when a plist can hold it: Booleans, numbers, text, lists and
    dictionaries. No null, and nothing YAML reads that JSON can't carry."""
    if value is None:
        raise ConfigError(f"{where} is null, and Info.plist has no null")
    if isinstance(value, str) and not _utf8(value):
        raise ConfigError(f"{where} isn't valid UTF-8 text")
    if isinstance(value, str) and _TEXT_CONTROL.search(value):
        raise ConfigError(
            f"{where} holds a control character: text can hold a tab or a line feed, no other")
    if isinstance(value, (bool, str)):
        return value
    if isinstance(value, int):
        # 64 signed bits: the app reads anything past 2^63-1 as a real, and
        # its next save would send that lossy real back.
        if not -(2**63) <= value <= 2**63 - 1:
            raise ConfigError(f"{where} is too large a number for a plist")
        return value
    if isinstance(value, float):
        if not math.isfinite(value):
            raise ConfigError(f"{where} isn't a finite number")
        return value
    if isinstance(value, list):
        return [plist_value(v, where=f"{where}[{i}]") for i, v in enumerate(value)]
    if isinstance(value, dict):
        return {check_key(k, where=where): plist_value(v, where=f"{where}.{k}")
                for k, v in value.items()}
    raise ConfigError(f"{where} is a {type(value).__name__}, which a plist can't hold")


def _check_known(key: str, value: Any, known: KnownKey, where: str) -> None:
    fits = {
        "boolean": isinstance(value, bool),
        "number": type(value) is int,
        "text": isinstance(value, str),
        "number-list": isinstance(value, list) and all(type(v) is int for v in value),
        "text-list": isinstance(value, list) and all(isinstance(v, str) for v in value),
    }[known.type]
    if not fits:
        raise ConfigError(f"{where}: {key} takes {_TYPE_WORDS[known.type]}, not {json.dumps(value)}")
    if known.allowed is not None and not set(value) <= set(known.allowed):
        raise ConfigError(f"{where}: {key} takes only {', '.join(map(str, known.allowed))}")


def _check_size(mapping: dict[str, Any], where: str) -> None:
    if len(json.dumps(mapping, separators=(",", ":"))) > MAX_BYTES:
        raise ConfigError(f"{where} is larger than 16 KB")


def within_caps(mapping: dict[str, Any], *, max_keys: int | None) -> tuple[dict[str, Any], list[str]]:
    """`mapping`'s keys that fit, in order, under `max_keys` (None: no count
    limit) and `MAX_BYTES`, and the keys left out. For a list config.yaml
    holds: each key there is checked alone, so a hand edit can be past the
    limits the CLI checks a whole list against, and the app's Save, which
    checks them too, would then refuse every edit of the app."""
    kept: dict[str, Any] = {}
    for key, value in mapping.items():
        if max_keys is not None and len(kept) >= max_keys:
            continue
        trial = {**kept, key: value}
        if len(json.dumps(trial, separators=(",", ":"))) <= MAX_BYTES:
            kept = trial
    return kept, [key for key in mapping if key not in kept]


def check_info_plist(mapping: Any, *, where: str = "--info-plist") -> dict[str, Any]:
    """`mapping` as Graft merges it into Info.plist, or a `ConfigError`
    naming the first key that's wrong (spec §7)."""
    if not isinstance(mapping, dict):
        raise ConfigError(f"{where} must be a mapping of Info.plist keys")
    if len(mapping) > MAX_KEYS:
        raise ConfigError(f"{where} has {len(mapping)} keys; Graft takes at most {MAX_KEYS}")
    out: dict[str, Any] = {}
    for key, value in mapping.items():
        check_key(key, where=where)
        refused = reserved(key)
        if refused is not None:
            raise ConfigError(
                f"{where} can't set {key}: {refused.reason}",
                hint=f"use {refused.flag}" if refused.flag else None,
            )
        if value == "" or value == [] or value == {}:
            raise ConfigError(f"{where}: {key} has an empty value")
        value = plist_value(value, where=f"{where}: {key}")
        known = KNOWN_KEYS.get(key)
        if known is not None:
            _check_known(key, value, known, where)
        out[key] = value
    _check_size(out, where)
    return out


def check_entitlements(mapping: Any, *, where: str = "--export-entitlements") -> dict[str, Any]:
    """`mapping` as cyan's `-x` merges it: keys that aren't empty, values that
    aren't null, 16 KB at most. No refused keys: an export's entitlements are
    the person's to choose (spec §3)."""
    if not isinstance(mapping, dict):
        raise ConfigError(f"{where} must be a mapping of entitlements")
    out: dict[str, Any] = {}
    for k, v in mapping.items():
        check_key(k, where=where)
        # Empty text says nothing, and the app's row can't hold it ("This key
        # needs a value"); an empty list or dictionary can be meant.
        if v == "":
            raise ConfigError(f"{where}: {k} has an empty value")
        out[k] = plist_value(v, where=f"{where}: {k}")
    _check_size(out, where)
    return out


def same_value(a: Any, b: Any) -> bool:
    """Whether `a` and `b` are the same value as a plist holds it: of one
    type, so a Boolean is no number and an integer no real (Python's `==`
    takes `True == 1 == 1.0`), with each item or entry the same. A list and
    a tuple are both an array."""
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        return len(a) == len(b) and all(same_value(x, y) for x, y in zip(a, b, strict=True))
    if type(a) is not type(b):
        return False
    if isinstance(a, dict):
        return a.keys() == b.keys() and all(same_value(a[k], b[k]) for k in a)
    return bool(a == b)


def keep_reals(old: Any, new: Any) -> Any:
    """`new`, with each whole number that was a real at the same place in
    `old` a real again. The app decodes JSON with JSONDecoder, which reads
    `2.0` as the integer 2, so a save from Edit App would otherwise turn a
    stored real into an integer."""
    if isinstance(old, float) and type(new) is int and new == old:
        return old
    if isinstance(old, dict) and isinstance(new, dict):
        return {k: keep_reals(old.get(k), v) for k, v in new.items()}
    if isinstance(old, list) and isinstance(new, list) and len(old) == len(new):
        return [keep_reals(o, n) for o, n in zip(old, new, strict=True)]
    return new


def save_warnings(
    app: str, delivery: str, updates: dict[str, Any], *, before: dict[str, Any] | None = None,
) -> list[str]:
    """What `--set-app-options` warns about: each field set in this save that
    `delivery` doesn't use, and each Info.plist key this save adds or changes
    (from `before`, the list as it was) that does nothing there. The
    export-only fields aren't named: their names say so."""
    out: list[str] = []
    for name, value in updates.items():
        if name not in FIELDS or name in EXPORT_ONLY or not is_set(value):
            continue
        reason = not_used_reason(name, delivery)
        if reason is not None:
            out.append(
                f"{app} is delivered by {TARGET_LABELS[delivery]}, and {name} has no effect "
                f"there: {reason}. It's kept, and applies if its delivery is sideload"
            )
    was = before or {}
    for key, value in (updates.get("info_plist") or {}).items():
        if key in was and same_value(was[key], value):
            continue
        known = KNOWN_KEYS.get(key)
        if known is not None and known.effects[delivery] == "none":
            out.append(f"{app}'s {key}: {known.notes[delivery]}")
    return out


def describe() -> dict[str, Any]:
    """`--describe`'s five tables, which the app's copy is pinned to."""
    return {
        "app_option_targets": {f: sorted(APPLIES[f]) for f in FIELDS},
        "info_plist_keys": {
            key: {
                "type": k.type,
                "allowed": list(k.allowed) if k.allowed is not None else None,
                "effects": dict(k.effects),
                "notes": dict(k.notes),
            }
            for key, k in KNOWN_KEYS.items()
        },
        "info_plist_add_menu": [{"label": e.label, "adds": dict(e.adds)} for e in ADD_MENU],
        "info_plist_other_key_notes": dict(OTHER_KEY_NOTES),
        "info_plist_reserved": [
            *({"key": k, "reason": r.reason, "flag": r.flag} for k, r in RESERVED.items()),
            *({"prefix": p, "reason": r.reason, "flag": r.flag} for p, r in RESERVED_PREFIXES.items()),
        ],
    }
