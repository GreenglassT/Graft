"""Every known dump failure, as data: what the tool printed, what it means,
what to do, and whether the other backend can get past it.

The tools' own output for these is a Node stack trace or a paramiko
exception, and "unlock the device" is more use than either. Each rule in
`RULES` is one such translation, matched against the tool's error lines: its
progress lines (`_PROGRESS`) name files and apps, and a binary called
PasscodeLock is no evidence of a locked iPhone or iPad. Rules are tried in table order
within a tool, so a specific rule comes before a catch-all that would also
match (the timeout rules are last on purpose).

A rule's `scope` says how far the failure reaches, which is what the fallback
reads (`flow.next_backend`):

    TOOL    this tool's own limit; the other backend may well get past it
    SSH     the device's SSH login; only a backend that doesn't log in over SSH
            gets past it (bagbak 4.x logs in with the same password)
    DEVICE  the device or the app itself; no backend gets past it

A rule with no `pattern` is raised by its key (`error`), from something Graft
saw itself: its own frida questions, its own launch of the app, its own check
of what a backend produced, its own watch on a backend that went quiet.

Seen on one phone only, and kept working as they were until a second phone
confirms or drops each: bagbak-no-frida-server, extension-reaped and
timeout-after-download (both rewritten from that phone's own output on
2026-11-28), bagbak-timeout ("most often a locked phone"),
frida-attach-timeout, device-not-trusted and the three launch reasons (each
from one iPhone on iOS 16.3.1), ssh-unreachable ("timed out" and "refused" are
also what frida's own attach says), frida-server-unreachable, and launch-died
(the second launcher is a rootless jailbreak's `uiopen`).
"""

from __future__ import annotations

import re
from dataclasses import dataclass

from .base import BAGBAK, FRIDA, AppWillNotRunError, DecryptError

TOOL = "tool"
SSH = "ssh"
DEVICE = "device"

#: Whose output a rule reads, beside the two backends: Graft's own frida
#: questions (`frida_client`), Graft's own launch of the app (`launch`), and
#: Graft's own check of what a backend produced (`result`).
FRIDA_QUESTIONS = "frida"
LAUNCH = "launch"
RESULT = "result"
#: Graft's own SSH credential, before a backend that logs in is started.
CREDENTIAL = "credential"
#: Graft's own copy of an app's bundle over SSH, for bagbak 5.x (`pull`).
PULL = "pull"
#: Graft's own watch on a backend's output (`base.run_streaming`): a backend
#: that printed nothing for `base.STALL_SECONDS`.
WATCH = "watch"


#: The fix when frida-server doesn't answer. Graft can't tell which jailbreak a
#: device has (only rootless or rootful, `decrypt_ready.jailbreak_type_of`), so
#: no one jailbreak's app is the fix: it was "open the Dopamine app to
#: (re)start the jailbreak", advice for one jailbreak and for a device that
#: restarted, when frida-server alone may have stopped. Both causes, and the
#: jailbreak apps as examples. No flag: the app shows it as it is.
FRIDA_SERVER_DOWN_FIX = (
    "if the device has restarted, jailbreak it again with your jailbreak app (such as Dopamine "
    "or palera1n); if it hasn't, restart frida-server with a userspace reboot from your "
    "jailbreak app, which restarts it without changing its version (a reinstall from Sileo or "
    "Zebra could move it off the tested 16.6.6). Then retry"
)


@dataclass(frozen=True)
class Rule:
    key: str
    #: Whose output this reads: BAGBAK, FRIDA, FRIDA_QUESTIONS, LAUNCH or RESULT.
    tool: str
    #: What in that output means this, or None for a rule raised by its key.
    pattern: re.Pattern[str] | None
    #: What happened, and what to do, filled in with the facts the caller
    #: passes (`describe`): `{bundle_id}` and the like.
    message: str
    hint: str
    scope: str
    #: The hint as Terminal says it, when it needs a command where the app has
    #: a button (`DecryptError.cli_hint`); None when `hint` serves both.
    cli_hint: str | None = None


def _re(pattern: str) -> re.Pattern[str]:
    return re.compile(pattern, re.I)


#: What a tool prints while it works, naming the files and the app as it goes:
#: never evidence of a failure. Each is cut from the start of a line, and what
#: is left is kept, since stderr glues onto a progress line written without a
#: newline. bagbak 4.0.3: `[decrypt] <binary>`, `[info] …` (its counts come
#: with carriage returns and no newline), `Executable <path>` (index.js), and
#: `Saved to`. frida-ios-dump: dump.py's own lines, dump.js's `start dump
#: <path>` and `[frida-ios-dump]: …` per module, and tqdm's bar, which after
#: the first file of the app's recursive copy loses its `NN%|…|`:
#: `<file>: 121kB [00:00, 2.04GB/s]`.
_PROGRESS = {
    BAGBAK: _re(r"\s*(\[info\] downloaded \d+ files and \d+ folders"
                r"|(\[(decrypt|info)\] |Executable |Saved to ).*)"),
    FRIDA: _re(r"\s*((.*?: )?(\s*\d+%\|[^|]*\| )?\S+ \[\d+:\d+(:\d+)?(<[\d:?]+)?, [^\]]*\]"
               r"|(Start the target app |Dumping |Generating |start dump |\[frida-ios-dump\]: "
               r"|cannot find |parse error |Cannot open file).*)"),
}

#: chalk's colors, under FORCE_COLOR (`child_env` drops it for bagbak anyway).
_ANSI = re.compile(r"\x1b\[[0-9;]*m")

#: A stored root password the device refused: the button, as the app shows it
#: (the card runs the dump), and the command, as Terminal does.
_SET_THE_PASSWORD = (
    "set the device's root password again with Set root password… in Dump an app on the "
    "device's page"
)
_SET_THE_PASSWORD_CLI = (
    "store the device's root password with `graft --set-ssh-password` (it is "
    "kept in the Keychain, per device, so the GUI can use it too)"
)

RULES: tuple[Rule, ...] = (
    # --- bagbak ----------------------------------------------------------------
    # bagbak has to *launch* the app to read its decrypted pages, and iOS won't
    # launch anything while the phone is locked: iOS's own launch error, which
    # frida passes on ("Unable to launch <app> because the device was not, or
    # could not be, unlocked"). Only that: "passcode" and "device … locked"
    # matched paths on bagbak's own error lines (scp's, scan.js's), and no
    # real output backed them.
    Rule(
        "device-locked", BAGBAK,
        _re(r"could not be,? unlocked"),
        "the device is locked, so {bundle_id} could not be launched to dump it",
        "unlock the device (and keep it awake), then retry",
        DEVICE,
    ),
    # frida's own words: bagbak's frida and the phone's frida-server are
    # different majors. The jailbreak is fine. The fix is the table's bagbak for
    # each major (`compat`), since the phone's major isn't known here.
    Rule(
        "bagbak-frida-major", BAGBAK,
        _re(r"ensure that major versions match|unable to communicate with remote frida"),
        "bagbak's frida cannot talk to the frida-server on the device (bagbak {bagbak_major}.x)",
        "this bagbak bundles frida {bagbak_frida}, another major than the device's "
        "frida-server. Install the bagbak for the device's: {bagbak_for}",
        TOOL,
    ),
    # frida's "Unable to connect to remote frida-server: …". Broad: "failed to
    # spawn" is also what an extension that won't launch prints, so the other
    # backend stays worth a try.
    Rule(
        "bagbak-no-frida-server", BAGBAK,
        _re(r"unable to connect|failed to spawn"),
        "couldn't reach frida-server on the device to dump {bundle_id}",
        FRIDA_SERVER_DOWN_FIX,
        TOOL,
    ),
    # frida's "Unable to find process with pid N": an extension that died as
    # bagbak started it. bagbak 5.x retries each one itself ("Retry 2/3 for
    # <id>…") before printing this, and on an iPhone on iOS 16.3.1 every
    # extension died so, under bagbak 5.0.3 and 5.1.2 with frida-server 17.17.0
    # and 17.28.1 (2026-08-12, 2026-11-28), so "retry" was advice the evidence
    # contradicts. frida-ios-dump never touches extensions.
    Rule(
        "extension-reaped", BAGBAK,
        _re(r"find process with pid"),
        "an app extension of {bundle_id} died as bagbak started it",
        "bagbak has already retried it, and on some devices every extension dies "
        "this way, so another try rarely helps. Graft dumps the app without its "
        "extensions instead with frida-ios-dump (frida-server 16) or bagbak 5.x "
        "(frida-server 17); if you need them, add a decrypted IPA from elsewhere "
        "yourself, in the app's IPA section",
        TOOL,
        cli_hint="bagbak has already retried it, and on some devices every extension dies "
        "this way, so another try rarely helps. Graft dumps the app without its "
        "extensions instead with frida-ios-dump (frida-server 16) or bagbak 5.x "
        "(frida-server 17); a decrypted IPA from elsewhere (`--provide-ipa`) is "
        "the route if you need them",
    ),
    # bin/bagbak.js: "Unable to find app <id>".
    Rule(
        "app-not-installed", BAGBAK,
        _re(r"unable to find app|(app|application|bundle).{0,20}not found|no such app"),
        "{bundle_id} is not installed on the device",
        "install it from the App Store first, then dump it",
        DEVICE,
    ),
    # lib/ssh.js: no sshd on port 22 or 44, looked for through frida's own
    # channel to the phone. frida-ios-dump needs it too.
    Rule(
        "bagbak-no-sshd", BAGBAK,
        _re(r"port not found\. target device must be jailbroken and with sshd running"),
        "bagbak found no SSH server on the device to pull {bundle_id} from",
        "install OpenSSH on the device from Sileo, or restart it (respring); "
        "bagbak 4.x pulls the app over it, on port 22 or 44",
        SSH,
    ),
    # ssh2's "All configured authentication methods failed": bagbak 4.x pulls
    # the bundle over SSH with the stored root password.
    Rule(
        "bagbak-ssh-login-rejected", BAGBAK,
        _re(r"all configured authentication methods failed"),
        "the device rejected the SSH login while dumping {bundle_id}",
        _SET_THE_PASSWORD,
        SSH,
        cli_hint=_SET_THE_PASSWORD_CLI,
    ),
    # index.js: bagbak starts each extension through the phone's chronod, and
    # says how to start it. frida-ios-dump never touches extensions.
    Rule(
        "bagbak-no-chronod", BAGBAK,
        _re(r"chronod service is not running"),
        "bagbak needs the device's chronod service to dump {bundle_id}'s extensions, "
        "and it isn't running",
        "start it on the device, as root over SSH: `launchctl kickstart -p "
        "user/foreground/com.apple.chronod`, then retry",
        TOOL,
    ),
    # index.js, from frida's "either refused to load frida-agent, or terminated
    # during injection". bagbak's own advice is to run it again; frida-ios-dump
    # attaches its own way, so it stays worth a try.
    Rule(
        "bagbak-app-crashed", BAGBAK,
        _re(r"app process crashed, please try running the command again"),
        "{bundle_id} crashed as bagbak attached to it",
        "try again; if it keeps crashing, the app may refuse frida, and there is "
        "no dump of an app that won't stay running",
        TOOL,
    ),
    # index.js prints a paragraph about an extension's minimum OS version on
    # every timeout, so it is boilerplate, not a finding about this app: an
    # earlier version said it as fact and a second, unrelated app printed the
    # same paragraph. So this says only what is certain (the download finished,
    # then the dump stalled) and offers the causes it can't tell apart. On a
    # real iPhone (iOS 16.3.1, 2026-11-28) it did this on every run with all of
    # them ruled out: unlocked before and after, every extension's minimum at
    # most 16.2, and bagbak 4.0.3 run with its frida pinned to the device's
    # 16.6.6 exactly. So the hint says it may not work on a setup at all, and
    # sends people to frida-ios-dump. Before the bare timeout, which it also is.
    Rule(
        "timeout-after-download", BAGBAK,
        _re(r"minimum os version requirement|can ?not run on your device"),
        "bagbak timed out dumping {bundle_id} after downloading the bundle",
        "bagbak can't tell its causes apart: a device that locked or slept "
        "mid-dump, an app extension declaring a minimum iOS newer than this "
        "device's (bagbak prints that possibility on every timeout, so it is not "
        "evidence about this app), or {bagbak_its_frida} not matching the device's "
        "frida-server. On the device Graft was tested with it stalled here every "
        "time with all three ruled out, so it may not work on a setup at all: if "
        "it repeats, use frida-ios-dump, which does not touch extensions",
        TOOL,
    ),
    # frida's "Timeout was reached", and index.js's "attach to N timed out".
    # bagbak swallows the launch error that names a lock and says only this.
    Rule(
        "bagbak-timeout", BAGBAK,
        _re(r"timeout was reached|timed? ?out"),
        "bagbak timed out dumping {bundle_id}",
        "most often this is a locked iPhone or iPad: bagbak has to launch the app and iOS "
        "won't launch anything while the device is locked, but bagbak reports "
        "only a timeout. Unlock it, keep it awake, and retry. Failing that, an "
        "extension that can't run on this iOS version will also hang the dump — "
        "check the app's extensions against the device's version.",
        TOOL,
    ),
    # --- frida-ios-dump --------------------------------------------------------
    # paramiko's "Authentication failed.", which dump.py prints. Not a bare
    # "permission denied": scp says that about a path on the phone it can't
    # read, and the line naming the file is the only clue there is.
    Rule(
        "ssh-login-rejected", FRIDA,
        _re(r"authentication failed|permission denied \(publickey|auth.{0,10}fail|bad password"),
        "the device rejected the SSH login while dumping {bundle_id}",
        _SET_THE_PASSWORD + ", or set GRAFT_SSH_KEY to a key file",
        SSH,
        cli_hint=_SET_THE_PASSWORD_CLI + ", or set GRAFT_SSH_KEY to a key file",
    ),
    # The device gone mid-dump: unplugged, or locked and asleep. A real iPhone
    # unplugged about 25 s into a dump (2026-11-29) ended in scp's "Underlying
    # channel was closed", at the foot of a traceback from dump.py's message
    # handler, which the app showed as the hint. paramiko's resets and closed
    # sockets, and frida's "device is gone", `device-lost` and closed
    # connection, are the same loss seen from the other layers. Before
    # ssh-unreachable, whose "timed out" a lost copy can print too. DEVICE:
    # the other backend would reach for the same device.
    Rule(
        "connection-lost", FRIDA,
        _re(r"underlying channel was closed|connection reset by peer|socket is closed"
            r"|server connection dropped|device is gone|device[- ]lost"
            r"|connection (is |was |has been )?closed"),
        "the connection to the device was lost (was it unplugged or locked?)",
        "reconnect it, then retry",
        DEVICE,
    ),
    # paramiko's "Unable to connect to port …" and "Error reading SSH protocol
    # banner" (a tunnel with no sshd behind it). "timed out" and "refused" are
    # broader, so the other backend stays worth a try.
    Rule(
        "ssh-unreachable", FRIDA,
        _re(r"unable to connect to port|error reading ssh protocol banner"
            r"|no route to host|timed out|refused"),
        "couldn't reach the device over SSH to dump {bundle_id}",
        "install OpenSSH on the device from Sileo — this backend needs it",
        TOOL,
    ),
    # frida's "timeout was reached", which dump.py prints when frida can't
    # attach: the app was suspended. Seen with the phone locked while the app
    # was on screen (2026-11-28): frida reports it frontmost under the lock
    # screen, so Graft's own launch had nothing to do. Last among dump.py's
    # rules, being the catch-all a specific failure may also print.
    Rule(
        "frida-attach-timeout", FRIDA,
        _re(r"timeout was reached"),
        "frida-ios-dump timed out attaching to {bundle_id}",
        "frida couldn't attach because the app wasn't running: most often the "
        "device locked or slept with the app on screen. Unlock it, keep it awake, "
        "and retry",
        TOOL,
    ),
    # --- Graft's own frida questions -------------------------------------------
    # Graft's frida (frida-ios-dump's virtualenv's) and the phone's frida-server
    # are different majors. The phone is fine; the remedy is the table's for the
    # phone's major (`decrypt_ready`, from `compat`).
    Rule(
        "frida-major-mismatch", FRIDA_QUESTIONS,
        _re(r"major versions match"),
        "frida-server's major version differs from ours (we have {ours})",
        "{remedy}",
        TOOL,
    ),
    # frida's TransportError from usbmux/lockdown when the device no longer
    # accepts this Mac's pairing record: "unexpected response: InvalidHostID"
    # (frida 16.7.19, and lockdown's own "Invalid HostID", 2026-11-28). The
    # jailbreak was fine, and "open Dopamine" sent its owner the wrong way.
    Rule(
        "device-not-trusted", FRIDA_QUESTIONS,
        _re(r"invalid ?host ?id"),
        "the device doesn't trust this Mac any more, so Graft couldn't ask it anything",
        "unlock it, unplug it and plug it back in, and tap Trust (with the passcode) "
        "when it asks. If it never asks: Settings › General › Transfer or Reset › "
        "Reset › Reset Location & Privacy, then plug it in again",
        DEVICE,
    ),
    Rule(
        "frida-server-unreachable", FRIDA_QUESTIONS, None,
        "couldn't reach frida-server on the device to {need}",
        FRIDA_SERVER_DOWN_FIX,
        TOOL,
    ),
    # frida's USB devices don't include the one a dump was asked for
    # (`frida_ios_dump.refuse_unless_frida_sees`): dump.py, handed only that
    # device, would wait for it forever. TOOL, so bagbak, which asks frida for
    # the device by its id (`-D`), still gets a try.
    Rule(
        "frida-device-unseen", FRIDA_QUESTIONS, None,
        "frida doesn't see {device}",
        "check the cable and that frida-server is running (Check again in Dump an app), then retry",
        TOOL,
        cli_hint="check the cable and that frida-server is running (`graft --decrypt-check "
        "--device {udid}`), then retry",
    ),
    # --- Graft's own launch of the app (`launch.ensure_frontmost`) -------------
    # Four outcomes that look identical from a timeout and want different
    # advice: "unlock the phone" was said about an app that quits within a
    # second of launching on a jailbroken phone, with the phone awake.
    # iOS's own reasons for refusing a launch, as frida passes them on from
    # FrontBoard (2026-11-28, iOS 16.3.1). Matched before the generic refusal,
    # which said "unlock the device" to all three.
    Rule(
        "launch-locked", LAUNCH,
        _re(r"could not be,? unlocked"),
        "the device is locked, so {bundle_id} could not be launched to dump it",
        "unlock the device (and keep it awake), then retry",
        DEVICE,
    ),
    # "Application info provider (FBSApplicationLibrary) returned nil for …".
    Rule(
        "launch-not-installed", LAUNCH,
        _re(r"returned nil for"),
        "{bundle_id} is not installed on the device",
        "install it from the App Store first, or check the bundle id, then dump it",
        DEVICE,
    ),
    # "Unable to launch <id> because it is restricted": an app iOS knows but
    # won't open, and that frida's app list leaves out. In 2.4's end-to-end
    # test, a 17+ app behind Screen Time's age limit for apps: installed, but
    # hidden from the Home Screen. The limit is named, and where it is set,
    # step by step as Settings names them; "limited by Screen Time" said
    # neither.
    Rule(
        "launch-restricted", LAUNCH,
        _re(r"because it is restricted"),
        "iOS won't launch {bundle_id}: it is restricted on the device",
        "Screen Time hides an app rated above its age limit for apps, and won't "
        "open it: raise the limit in Settings › Screen Time › Content & Privacy "
        "Restrictions › App Store, Media, Web & Games › Apps (to Allow All, or to "
        "the app's age rating). An offloaded app won't open either: tap the cloud "
        "icon by its name to download it again. Then open it once by tapping its "
        "icon, and retry",
        DEVICE,
    ),
    Rule(
        "launch-refused", LAUNCH, None,
        "{bundle_id} could not be launched on the device",
        "unlock the device and keep it awake — iOS will not launch an app while "
        "the device is locked. If it is unlocked, check the app is still installed.",
        DEVICE,
    ),
    Rule(
        "launch-died", LAUNCH, None,
        "{bundle_id} started and then exited on its own",
        "the app quit within a second of launching, twice — once under frida and "
        "once from the device's own launcher. Apps that refuse to run on a "
        "jailbroken device do exactly this, and there is no dump of an app that "
        "will not run. Check whether it opens normally by tapping its icon.",
        DEVICE,
    ),
    Rule(
        "launch-died-once", LAUNCH, None,
        "{bundle_id} started and then exited on its own",
        "the app quit within a second of launching under frida. The device's own "
        "launcher would have been the second opinion, but it could not be reached "
        "— check SSH on the device (Check again in Dump an app). Apps that refuse "
        "to run on a jailbroken device quit exactly like this.",
        TOOL,
        cli_hint="the app quit within a second of launching under frida. The device's own "
        "launcher would have been the second opinion, but it could not be reached "
        "— check SSH on the device (`--decrypt-check`). Apps that refuse to run on "
        "a jailbroken device quit exactly like this.",
    ),
    Rule(
        "launch-never-fronted", LAUNCH, None,
        "{bundle_id} launched but never reached the foreground",
        "it is still running, so this is not a crash — something is in front of it "
        "(a system alert, an incoming call) or it is unusually slow to start. Clear "
        "the screen and retry.",
        TOOL,
    ),
    # --- Graft's own SSH credential -----------------------------------------------
    # Neither a key nor a password the person entered. Both backends that log
    # in fall back to the stock password themselves (dump.py's `-P`, bagbak
    # 4.x's mobile:alpine), so neither is started: Graft never sends a password
    # its owner didn't enter. SSH, so bagbak 5.x, which doesn't log in, can
    # still take over.
    Rule(
        "ssh-no-credential", CREDENTIAL, None,
        "no root password is stored for the device, so {bundle_id} can't be pulled over SSH",
        "set it with Set root password… on the device's page, or set GRAFT_SSH_KEY "
        "to a key file. Graft never tries a password you didn't enter",
        SSH,
        cli_hint="set it with Set root password… on the device's page, or `graft "
        "--set-ssh-password --device <udid>`, or set GRAFT_SSH_KEY to a key file. "
        "Graft never tries a password you didn't enter",
    ),
    # --- Graft's own copy of the app's bundle (`pull`), for bagbak 5.x ----------
    # bagbak 5.x decrypts the main app's binaries and hands back only those;
    # Graft copies the rest over SSH. Raised by key, from Graft's own login.
    Rule(
        "pull-unreachable", PULL, None,
        "couldn't reach the device over SSH to copy {bundle_id}'s app",
        "bagbak 5.x decrypts the app's own binaries, and Graft copies the rest of "
        "the app over SSH: install OpenSSH on the device from Sileo, or restart it "
        "(respring)",
        SSH,
    ),
    Rule(
        "pull-login-rejected", PULL, None,
        "the device rejected the SSH login while copying {bundle_id}'s app",
        _SET_THE_PASSWORD + ", or set GRAFT_SSH_KEY to a key file",
        SSH,
        cli_hint=_SET_THE_PASSWORD_CLI + ", or set GRAFT_SSH_KEY to a key file",
    ),
    Rule(
        "pull-not-found", PULL, None,
        "{bundle_id} is not installed on the device",
        "install it from the App Store first, or check the bundle id, then dump it",
        DEVICE,
    ),
    Rule(
        "pull-no-space", PULL, None,
        "there isn't room on this Mac to copy {bundle_id}'s app",
        "it needs about {space_needed} MB free and there are {space_free} MB: free some space "
        "(IPAs, in Graft's sidebar, lists the IPAs Graft keeps and their sizes), then retry",
        DEVICE,
    ),
    # Two app folders on the device claim one bundle id: a leftover of an
    # interrupted reinstall. One is stale and nothing says which.
    Rule(
        "pull-installed-twice", PULL, None,
        "{bundle_id} is installed twice on the device ({where}), so Graft can't tell "
        "which copy is current",
        "delete the app on the device and install it again, then dump it",
        DEVICE,
    ),
    Rule(
        "pull-no-tar", PULL, None,
        "the device has no tar to copy {bundle_id}'s app with",
        "install tar on the device from Sileo, then retry",
        DEVICE,
    ),
    Rule(
        "pull-failed", PULL, None,
        "copying {bundle_id}'s app over SSH failed: {why}",
        "retry, keeping the device awake and connected; frida-ios-dump, on "
        "frida-server 16, copies the app its own way",
        TOOL,
    ),
    # bagbak's decrypted files are laid over the copy, and each must replace a
    # file the copied app has: anything else is not this app as installed.
    Rule(
        "overlay-mismatch", PULL, None,
        "bagbak's decrypted files don't match {bundle_id} as copied from the device: {why}",
        "the app may have been updated or reinstalled during the dump; retry",
        TOOL,
    ),
    # --- Graft's own watch on a backend's output (`base.run_streaming`) --------
    # A backend that said nothing for `base.STALL_SECONDS`, ended as a Stop
    # ends one: dump.py, for one, waits for good for a message from the device
    # that doesn't come, most often because the device locked or slept, or the
    # app left the screen. Raised only when what it printed before going quiet
    # matches no other rule (`explain`'s `stalled_after`). TOOL: a tool that
    # hangs (bagbak, with a frida a minor version off the device's) may be one
    # the other gets past, and a device that locked meanwhile is said at once
    # by the other backend's own launch.
    Rule(
        "dump-stalled", WATCH, None,
        "the dump of {bundle_id} stalled: {backend} printed nothing for {stalled_for}, "
        "so Graft stopped it",
        "unlock the device and keep it awake, open the app on it, then dump again. If it "
        "stalls again, turn on Verbose in Dump an app's ⋯ menu to see where it stops",
        TOOL,
        cli_hint="unlock the device and keep it awake, open the app on it, then dump again. "
        "If it stalls again, run the dump with --verbose to see where it stops",
    ),
    # --- Graft's own check of the result (`result.dump_and_stage`) -------------
    # The staged name is `<bundle_id>_<version>.ipa`, and the lock's is the
    # device id: a `/`, `\`, NUL or `..` would write outside Graft's folders, and
    # a leading `-` would pass for an option where the bundle id is an argument.
    # The app's own name, so another dump would read the same.
    Rule(
        "unsafe-name", RESULT, None,
        "{what} {value!r} can't be used in a filename, so nothing was staged",
        "it is malformed, or was made to write outside Graft's folders or to pass "
        "for an option; another dump would read the same",
        DEVICE,
    ),
)

_BY_KEY = {r.key: r for r in RULES}

#: A Python traceback's own lines, as `_evidence` keeps them: its header, and
#: a frame's `File "…", line N`. A tail with either is a crash's, and is code
#: and paths that the app would show as the hint (`explain`).
_TRACEBACK = _re(r'traceback \(most recent call last\)|^file ".*", line \d+')


def rule(key: str) -> Rule:
    """The rule with this key; KeyError for one the table doesn't have."""
    return _BY_KEY[key]


def _evidence(tool: str, output: str) -> list[str]:
    """`output`'s lines (carriage returns end one too) with the tool's progress
    cut out: what's left of each, when anything is."""
    progress = _PROGRESS.get(tool)
    kept = []
    for line in _ANSI.sub("", output).splitlines():
        while progress and line and (m := progress.match(line)) and m.end():
            line = line[m.end():]
        if line.strip():
            kept.append(line.strip())
    return kept


def match(tool: str, output: str) -> Rule | None:
    """The first of `tool`'s rules whose pattern is in `output`'s error lines."""
    text = "\n".join(_evidence(tool, output))
    for r in RULES:
        if r.tool == tool and r.pattern is not None and r.pattern.search(text):
            return r
    return None


def describe(r: Rule, **facts: object) -> tuple[str, str]:
    """The rule's message and hint, filled in with `facts`."""
    return r.message.format(**facts), r.hint.format(**facts)


def error(key: str | Rule, **facts: object) -> DecryptError:
    """The error rule `key` describes, carrying its key as `failure`.

    An AppWillNotRunError for Graft's own launch when no backend can get past
    it: that class is what says the app never got on screen.
    """
    r = key if isinstance(key, Rule) else rule(key)
    message, hint = describe(r, **facts)
    cls = AppWillNotRunError if r.tool == LAUNCH and r.scope == DEVICE else DecryptError
    return cls(message, hint=hint, failure=r.key,
               cli_hint=r.cli_hint.format(**facts) if r.cli_hint else None)


def _duration(seconds: float) -> str:
    """`seconds` as a stall's message says it: "10 minutes", "1 second"."""
    if seconds >= 60:
        n, unit = round(seconds / 60), "minute"
    else:
        n, unit = round(seconds), "second"
    return f"{n} {unit}" if n == 1 else f"{n} {unit}s"


def explain(
    tool: str, bundle_id: str, returncode: int, output: str, *,
    stalled_after: float | None = None, **facts: object,
) -> DecryptError:
    """The error for a dump by `tool` that exited `returncode` printing `output`:
    its rule's, or for a failure no rule knows, the tool's last error lines.

    `stalled_after`: the run printed nothing for that many seconds and was
    ended (`base.Stalled`). What it said before it went quiet still comes
    first, when a rule knows it: dump.py prints scp's error for a device
    unplugged mid-copy and then waits for good. Otherwise it stalled."""
    r = match(tool, output)
    if r is not None:
        return error(r, bundle_id=bundle_id, **facts)
    if stalled_after is not None:
        return error("dump-stalled", bundle_id=bundle_id, backend=tool,
                     stalled_for=_duration(stalled_after))
    tail = _evidence(tool, output) or [line for line in output.splitlines() if line.strip()]
    tail = tail[-8:]
    # dump.py exits 0 on a failure it caught, which "(exit 0)" made read as a
    # contradiction.
    said = (f"{tool} failed to dump {bundle_id} (exit {returncode})" if returncode
            else f"{tool} finished without dumping {bundle_id}")
    if any(_TRACEBACK.search(line) for line in tail):
        # Never a traceback as the hint: the tool's own lines are Verbose's,
        # as the dump runs. The app's words name its checkbox, Terminal's the flag.
        return DecryptError(
            said,
            hint=f"{tool} stopped with an error. Turn on Verbose in Dump an app's ⋯ menu and "
            "dump again to see what it printed",
            cli_hint=f"{tool} stopped with an error. Run the dump again with --verbose to see "
            "what it printed",
        )
    return DecryptError(said, hint="\n".join(tail) if tail else None)
