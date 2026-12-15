"""Every known Open with JIT failure, as data (spec §8, as the 2026-11-29
phone tests changed it): what Graft saw, what it means, what to do.

Shaped like `dump/diagnose.py`. A rule with a `pattern` is matched against
one source's error text (`match`), in table order, so a specific rule comes
before a catch-all; a rule without one is raised by its key (`error`) from
something Graft saw itself. `scope` says who can fix it: the person, on the
device; this Mac or its network; the app itself; or a newer Graft.

Patterns marked *capture* are written from what pymobiledevice3 and
debugserver are known to say, but haven't been seen for that case on a
device (spec §11 T8 wasn't run). E96 was seen (T3).

Messages and hints are the app's words: they name buttons, never flags.
`cli_hint` is Terminal's, when it needs a command. The `lc-` rules are a
LiveContainer session's versions of the rule without the prefix
(`for_route`): what to close or reinstall is LiveContainer, not the app.
"""

from __future__ import annotations

import re
from dataclasses import dataclass

from ..errors import EXIT_JIT, GraftError

# Whose error text a rule reads.
CHECK = "check"    # Graft's own read-only checks, before anything changes
TUNNEL = "tunnel"  # the userspace tunnel and its lockdown session
DDI = "ddi"        # Apple's developer disk image
LAUNCH = "launch"  # DVT's launch of the app
ATTACH = "attach"  # debugserver's reply to vAttach, with its error string
LOOP = "loop"      # the request loop
LC = "lc"          # the LiveProcess watch

# Who can fix it.
DEVICE, MAC, APP, GRAFT = "device", "mac", "app", "graft"


class JitError(GraftError):
    """Open with JIT failed. `failure` is the rule's key (`jit-end.failure`);
    `cli_hint` is Terminal's hint when it needs a command."""

    exit_code = EXIT_JIT

    def __init__(
        self, message: str, *, hint: str | None = None, failure: str | None = None,
        cli_hint: str | None = None,
    ) -> None:
        super().__init__(message, hint=hint)
        self.failure = failure
        self.cli_hint = cli_hint


@dataclass(frozen=True)
class Rule:
    key: str
    source: str
    #: What in that source's text means this, or None for a rule raised by its key.
    pattern: re.Pattern[str] | None
    message: str
    hint: str
    scope: str
    cli_hint: str | None = None


def _re(pattern: str) -> re.Pattern[str]:
    return re.compile(pattern, re.I)


_CLOSE_IT = "Close {app} in the App Switcher and open it again, then try again."

RULES: tuple[Rule, ...] = (
    # --- before anything changes (`command`, `readiness`) ---
    Rule("needs-usb", CHECK, None,
         "Open with JIT needs {device} connected with a USB cable",
         "Plug it in with a cable, then try again.", DEVICE),
    Rule("ios-too-old", CHECK, None,
         "{device} has iOS {version}; JIT from Graft needs iOS 17.4 or later",
         "Update it in Settings › General › Software Update, then try again.", DEVICE),
    Rule("app-not-installed", CHECK, None,
         "{app} isn't installed on {device}",
         "Build & Install it first, then try again.", DEVICE,
         cli_hint="Build and install it first (`graft {name} --device {udid}`), then try again."),
    Rule("busy", CHECK, None,
         "Graft is already {holding}",
         "Wait for it to finish, or press Stop there.", MAC,
         cli_hint="Wait for it to finish, or stop that run (Ctrl-C in its window)."),
    # --- the tunnel ---
    # Graft's own pairing (`device_session.open_lockdown`); the hint is
    # `installer.connection_hint`'s, without "re-run".
    Rule("not-paired", TUNNEL,
         _re(r"PasswordRequiredError|PairingDialogResponsePendingError|UserDeniedPairingError"
             r"|NotPairedError"),
         "Graft couldn't connect to {device}", "{hint}", DEVICE),
    Rule("tunnel-failed", TUNNEL, _re(r"UserspaceTunnel|RemoteXPC|StartServiceError|CoreDeviceProxy"),
         "Graft couldn't open a developer connection to {device}",
         "Unlock it and keep it on the Home Screen, unplug it and plug it back in, then try again. "
         "If another developer tool on this Mac is connected to it, quit that first.", DEVICE),
    # The usbmux watcher (`link`), or debugproxy's connection closing under it.
    Rule("link-dropped", TUNNEL, None,
         "The connection to {device} dropped while Graft was opening {app} with JIT",
         "Graft has let go. If {app} asks for JIT now, it closes. Reconnect the cable, close {app} "
         "in the App Switcher, and open it with JIT again.", DEVICE),
    # --- the developer disk image (`ddi`) ---
    Rule("ddi-download-failed", DDI, None,
         "Graft couldn't download Apple's developer disk image",
         "Check that this Mac is online (it comes from GitHub, about 18 MB, once), then try again.",
         MAC),
    Rule("ddi-checksum", DDI, None,
         "The developer disk image Graft downloaded isn't the one it expects, so Graft didn't use it",
         "Try again later. If it keeps happening, update Graft.", GRAFT),
    Rule("ddi-tss-refused", DDI, _re(r"TSSError|signing server"),
         "Apple didn't approve the developer disk image for {device}",
         "This iOS version may need a newer Graft. Update Graft, then try again.", GRAFT),
    Rule("ddi-no-identity", DDI, _re(r"NoSuchBuildIdentity"),
         "The developer disk image Graft has doesn't list {device}",
         "A newer Graft is needed for this model.", GRAFT),
    # A reply with no MESSAGE=: most often a network's sign-in page answering
    # in Apple's place (release review).
    Rule("ddi-tss-unexpected", DDI, None,
         "Apple's approval server sent an answer Graft can't read",
         "If this Mac is on a network with a sign-in page, such as a hotel's or a café's, sign in "
         "first, then try again.", MAC),
    # T2: TSS is assumed to need the network, and said so.
    Rule("ddi-tss-unreachable", DDI, None,
         "Graft couldn't reach Apple to approve the developer disk image for {device}",
         "Apple approves it for each device after the device restarts, so this step needs this "
         "Mac online. Check that it is, then try again.", MAC),
    # capture
    Rule("ddi-locked", DDI, _re(r"PasswordRequired|device is locked"),
         "{device} is locked, so the developer disk image couldn't be set up",
         "Unlock it and try again.", DEVICE),
    Rule("ddi-mount-failed", DDI, None,
         "{device} didn't accept the developer disk image: {reason}",
         "Restart it, then try again.", DEVICE),
    # iOS 27: a DDI cryptex installed, its image not mounted. Graft didn't
    # mount it, so it doesn't uninstall it (spec §9); a restart keeps it.
    Rule("ddi-not-ours", DDI, None,
         "{device} has a developer disk image installed that Graft didn't set up, and it isn't in use",
         "Graft leaves it alone. Remove it with the tool that set it up, then try again.", DEVICE),
    # --- opening the app ---
    Rule("launch-locked", LAUNCH, _re(r"could not be,? unlocked"),
         "{device} is locked, so {app} couldn't be opened", "Unlock it and try again.", DEVICE),
    Rule("launch-refused", LAUNCH, None,
         "{device} wouldn't open {app}: {reason}",
         "Open {app} from the Home Screen once to check it starts. If iOS says its developer isn't "
         "trusted, trust it in Settings › General › VPN & Device Management. Then try again.",
         DEVICE),
    Rule("lc-no-process", LC, None,
         "{app} didn't start in LiveContainer within 2 minutes",
         "Check that Multitask is set to Yes in {app}'s settings in LiveContainer. If {app} was "
         "already open there, close it first. Then try again, and tap {app} when Graft says it's "
         "watching.", DEVICE),
    # After the attach, the pid is no longer this LiveContainer's LiveProcess.
    Rule("lc-process-changed", LC, None,
         "The process LiveContainer started for {app} ended before Graft attached",
         "Try again, and tap {app} in LiveContainer when Graft says it's watching.", DEVICE),
    Rule("lc-several-processes", LC, None,
         "Two apps started in LiveContainer at once, so Graft can't tell which is {app}",
         "Close the other one, then try again.", DEVICE),
    # --- attaching ---
    # T3: E96 after a pulled cable, or a killed Mac process, until the app
    # relaunches, QSetDetachOnError:1 or not.
    Rule("already-debugged", ATTACH, _re(r"^E96\b|already being debugged"),
         "{app} is still held by an earlier debugging session",
         _CLOSE_IT + " If another debugger on this Mac is attached to it, quit that first.", DEVICE),
    Rule("lc-already-debugged", ATTACH, None,
         "{app} is still held by an earlier debugging session",
         "Close LiveContainer in the App Switcher and open it again, then try again.", DEVICE),
    # capture
    Rule("no-get-task-allow", ATTACH, _re(r"not allowed|not permitted|denied|get-task-allow"),
         "{app} can't use JIT: it wasn't signed for debugging",
         "Graft's Sideload builds signed with a development profile are. Choose one in Edit App "
         "(or let Graft make the profile), Build & Install, then try again.", APP),
    Rule("lc-no-get-task-allow", ATTACH, None,
         "LiveContainer can't use JIT: it wasn't signed for debugging",
         "Install LiveContainer again with the LiveContainer button on {device}'s page, then try again.",
         APP,
         cli_hint="Install LiveContainer again with `graft --lc-install --device {udid}`, "
         "then try again."),
    Rule("attach-failed", ATTACH, None, "Graft couldn't attach to {app}: {reason}", _CLOSE_IT, DEVICE),
    # --- the request loop ---
    Rule("app-exited", LOOP, None,
         "{app} closed before it asked for JIT",
         "If it closed by itself as soon as it opened, it may not support JIT on {device}, or its "
         "JIT setting may need to be the one that waits for a debugger.", APP),
    Rule("protocol-page-failed", LOOP, None,
         "{device} refused part of {app}'s JIT setup",
         "Close {app} on {device} and open it with JIT again. If it happens again, restart {device}.",
         DEVICE),
    Rule("detach-failed", LOOP, None,
         "Graft couldn't let go of {app} cleanly: {reason}",
         "Close {app} in the App Switcher before you open it again.", DEVICE),
    Rule("loop-failed", LOOP, None,
         "Graft lost track of {app} while it was attached: {reason}", _CLOSE_IT, DEVICE),
    Rule("wait-cap", LOOP, None,
         "{app} didn't ask for JIT within {wait}",
         "Graft has let go. If {app} asks now, it closes.", APP),
    # The same limit, after Graft answered a request (release review).
    Rule("wait-cap-answered", LOOP, None,
         "Graft answered {app}'s request for JIT, then stopped waiting after {wait}",
         "Graft has let go. If {app} asks for JIT again, it closes.", APP),
    # --- warnings (`WARNINGS`): said, and the session carries on ---
    Rule("alloc-failed", LOOP, None,
         "{device} couldn't set aside {size} for {app}'s JIT",
         "Close other apps on {device}, then open {app} with JIT again.", DEVICE),
    Rule("region-too-large", LOOP, None,
         "{app} asked for {size} of JIT memory, more than Graft prepares",
         "Graft answered that it couldn't, as when memory runs out.", APP),
    # Said once per session at the first, and with `times` (" 5 times in
    # all") when the session ends, if it came again (`protocol.serve`).
    Rule("app-script", LOOP, None,
         "{app} asked Graft to run a script of its own{times}; Graft doesn't run app scripts",
         "JIT may not work for it from Graft.", APP),
    Rule("unknown-command", LOOP, None,
         "{app} asked for something Graft doesn't know{times} (command {command})",
         "Graft let it carry on. JIT may not work for it from Graft.", APP),
    # T1: the universal protocol's prepare hasn't passed on a device.
    Rule("universal-untested", LOOP, None,
         "Graft hasn't been tested yet with apps that ask for JIT the way {app} does",
         "Graft attempts it anyway and reports the result.", GRAFT),
    Rule("ios-untested", CHECK, None,
         "Opening apps with JIT isn't tested on iOS {version} yet",
         "Graft attempts it anyway and reports the result.", GRAFT),
)

#: The rules that are said as a warning, never raised.
WARNINGS = frozenset({
    "alloc-failed", "region-too-large", "app-script", "unknown-command",
    "universal-untested", "ios-untested",
})

_BY_KEY = {r.key: r for r in RULES}


def rule(key: str) -> Rule:
    """The rule with this key; KeyError for one the table doesn't have."""
    return _BY_KEY[key]


def match(source: str, text: str) -> Rule | None:
    """The first of `source`'s rules whose pattern is in `text`."""
    for r in RULES:
        if r.source == source and r.pattern is not None and r.pattern.search(text):
            return r
    return None


class _Facts(dict):
    """A rule's facts, with plain words for the two any message may name,
    and nothing for a count that isn't given."""

    def __missing__(self, key: str) -> str:
        if key == "app":
            return "the app"
        if key == "device":
            return "the iPhone or iPad"
        if key == "times":
            return ""
        if key == "holding":  # what holds the device's JIT lock (`command._one_session`)
            return f"opening an app with JIT on {self['device']}"
        raise KeyError(key)


def describe(r: Rule, **facts: object) -> tuple[str, str]:
    """The rule's message and hint, filled in with `facts`."""
    known = _Facts(facts)
    return r.message.format_map(known), r.hint.format_map(known)


def error(key: str | Rule, **facts: object) -> JitError:
    """The error rule `key` describes, carrying its key as `failure`."""
    r = key if isinstance(key, Rule) else rule(key)
    message, hint = describe(r, **facts)
    cli = r.cli_hint.format_map(_Facts(facts)) if r.cli_hint else None
    return JitError(message, hint=hint or None, failure=r.key, cli_hint=cli)


def warning(key: str, **facts: object) -> str:
    """A warning rule as one line: its message, then its hint."""
    message, hint = describe(rule(key), **facts)
    return f"{message}. {hint}" if hint else message


def for_route(key: str, *, livecontainer: bool) -> str:
    """`key`, or its LiveContainer version when the session is one and there is one."""
    return f"lc-{key}" if livecontainer and f"lc-{key}" in _BY_KEY else key
