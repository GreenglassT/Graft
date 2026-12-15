"""One table of known failures, against the output the tools really print.

Every "tool output, cause, what to do" rule lives in `diagnose.RULES`. Each
case below is real output, trimmed, with where it comes from: bagbak 4.0.3's
own source (bin/bagbak.js, index.js), ssh2 1.17.0 and frida's binding (the
versions bagbak 4.0.3 installs), and frida-ios-dump's dump.py at the pinned
commit with paramiko. The set of rules the cases name must be the table's
(`test_every_rule_has_a_case`), so a rule can't be added, or lose its last
case, without this file noticing.

Whether a failure lets the other backend try is behavior, tested where it
happens: test_dump_flow.py and test_dump_fallback.py.
"""

from __future__ import annotations

from dataclasses import dataclass

import pytest

from graft_ipa.dump import diagnose
from graft_ipa.dump.base import BAGBAK, FRIDA, AppWillNotRunError, DecryptError

APP = "com.example.app"

#: Everything any rule's caller passes.
FACTS = {
    "bundle_id": APP, "need": "read the foreground app", "ours": "16.7.19", "major": "16",
    "pip": "/x/.venv/bin/pip", "what": "the app's version", "value": "../x",
    "bagbak_major": "5", "bagbak_frida": "17.0.2", "bagbak_its_frida": "its frida (17.0.2)",
    "remedy": "the table's remedy", "why": "tar exited 1", "where": "/a and /b",
    "space_needed": "3000", "space_free": "200",
    "bagbak_for": "bagbak 4.x (`npm install -g bagbak@4.0.3`) for frida-server 16",
    "device": "Example iPad", "udid": "PLACEHOLDER-UDID-2",
    "backend": "frida-ios-dump", "stalled_for": "5 minutes",
}

#: bagbak 4.0.3's per-binary progress line (bin/bagbak.js: `[decrypt]`), naming
#: a framework whose name holds words the rules look for.
PASSCODE_FRAMEWORK = "[decrypt] Frameworks/PasscodeLock.framework/PasscodeLock"

#: Node's report of the unhandled rejection bagbak's `main()` ends in.
_NODE = "file:///usr/local/lib/node_modules/bagbak/{file}\n          throw {what};\n          ^\n\n"

#: tqdm 4.70.0's output as dump.py drives it (one bar for the recursive copy of
#: the app, `unit_scale`, `unit_divisor=1024`), every refresh, carriage returns
#: read as line ends.
TQDM_RECURSIVE = [
    "0.00B [00:00, ?B/s]",
    "Example:  50%|#####     | 58.6k/117k [00:00<00:00, 12.0GB/s]",
    "Example: 100%|##########| 117k/117k [00:00<00:00, 4.01GB/s] ",
    "AuthenticationFailedView.nib: 121kB [00:00, 2.04GB/s]      ",
    "AuthenticationFailedView.nib: 124kB [00:00, 1.41GB/s]",
    "CallRefused.caf: 149kB [00:00, 1.56GB/s]             ",
    "CallRefused.caf: 175kB [00:00, 1.77GB/s]",
    "PasscodeLock: 179kB [00:00, 1.36GB/s]   ",
    "PasscodeLock: 184kB [00:00, 1.10GB/s]",
]

TIMEOUT_BOILERPLATE = (
    "For timeout error, there is an edge case that some apps from appstore incorrectly\n"
    "            set the minimum os version requirement. For example WidgetKitExtension of Example app.\n"
    "            We are not able to dump such extensions, because they can not run on your device.\n"
)


#: dump.py's output when the device was unplugged mid-dump (a real iPhone,
#: about 25 s in, 2026-11-29): the copy of a decrypted binary breaks inside
#: dump.py's message handler, and frida prints the traceback. Python 3.13's
#: markers and all; the paths are Graft.app's.
_SITE = "/Applications/Graft.app/Contents/Resources/GraftPython/lib/python3.13/site-packages"
UNPLUGGED = (
    f"Start the target app {APP}\n"
    "Dumping Example to /var/folders/xx/T/graft-fid-placehld\n"
    "start dump /var/containers/Bundle/Application/X/Example.app/Example\n"
    "Example.fid: 100%|##########| 85.3M/85.3M [00:20<00:00, 4.26MB/s]\n"
    "Traceback (most recent call last):\n"
    f'  File "{_SITE}/frida/core.py", line 551, in _on_message\n'
    "    callback(message, data)\n"
    "    ~~~~~~~~^^^^^^^^^^^^^^^\n"
    '  File "/Applications/Graft.app/Contents/Resources/frida-ios-dump/dump.py", line 120, '
    "in on_message\n"
    "    scp.get(scp_from, scp_to)\n"
    "    ~~~~~~~^^^^^^^^^^^^^^^^^^\n"
    f'  File "{_SITE}/scp.py", line 270, in get\n'
    "    self._recv_all()\n"
    "    ~~~~~~~~~~~~~~^^\n"
    f'  File "{_SITE}/scp.py", line 445, in _recv_all\n'
    "    command[code](msg[1:])\n"
    "    ~~~~~~~~~~~~~^^^^^^^^^\n"
    f'  File "{_SITE}/scp.py", line 499, in _recv_file\n'
    '    raise SCPException("Underlying channel was closed")\n'
    "scp.SCPException: Underlying channel was closed\n"
)

#: What the app must never show of a tool's crash.
TRACEBACK_BITS = ("Traceback", 'File "', "~~~", ".py")


@dataclass(frozen=True)
class Seen:
    """A tool's output, and what the table must make of it."""

    id: str
    tool: str
    output: str
    #: The rule it must be read as, or None: no rule, so the tool's own tail.
    key: str | None
    says: tuple[str, ...] = ()
    never: tuple[str, ...] = ()


OUTPUTS = [
    # --- bagbak 4.0.3 ---------------------------------------------------------------
    # iOS's own launch error, which frida passes on.
    Seen("locked", BAGBAK,
         f"Error: Unable to launch {APP} because the device was not, or could not be, unlocked.",
         "device-locked", says=("locked", "unlock")),
    # frida's binding: "Unable to communicate with remote frida-server; please
    # ensure that major versions match …". bagbak 5.x bundles frida 17.
    Seen("frida-major", BAGBAK,
         "Error: Unable to communicate with remote frida-server; please ensure that major "
         "versions match and that the remote Frida has the feature you are trying to use",
         "bagbak-frida-major", says=("bagbak 5.x", "bundles frida 17.0.2", "bagbak@4.0.3"),
         never=("Dopamine",)),
    # frida's binding: "Unable to connect to remote frida-server: %s".
    Seen("no-frida-server", BAGBAK,
         "Error: Unable to connect to remote frida-server: closed", "bagbak-no-frida-server",
         says=("frida-server", "jailbreak")),
    # frida's binding: "Unable to find process with pid %u", from attaching to
    # an extension iOS reaped.
    Seen("extension-reaped", BAGBAK, "Error: Unable to find process with pid 2049",
         "extension-reaped", says=("extension", "already retried", "frida-ios-dump"),
         never=("keep the device unlocked",)),
    # bagbak 5.1.2 with frida 17.28.1, a real iPhone on iOS 16.3.1 (2026-11-28):
    # it decrypts the main app, retries the extension itself, then gives up.
    Seen("extension-reaped-bagbak-5", BAGBAK,
         "[info] Preparing app bundle...\n[info] Decrypting main app...\n"
         f"[info] Decrypting extension {APP}.notificationservice...\n"
         f"[info] Retry 1/3 for {APP}.notificationservice...\n"
         f"[info] Retry 2/3 for {APP}.notificationservice...\n"
         "node:internal/process/promises:324\n    triggerUncaughtException(err, true /* fromPromise */);\n"
         "    ^\n\n[Error: Unable to find process with pid 35334]\n\nNode.js v26.10.0",
         "extension-reaped", says=("already retried",)),
    # bin/bagbak.js:110.
    Seen("not-installed", BAGBAK,
         _NODE.format(file="bin/bagbak.js:110", what="new Error(`Unable to find app ${target}`)")
         + f"Error: Unable to find app {APP}\n    at main (bin/bagbak.js:110:13)",
         "app-not-installed", says=("not installed",)),
    # index.js:279-285: its paragraph about a minimum OS version, printed on
    # every timeout, then the timeout itself. A timeout after the bundle
    # downloaded can't be the locked phone the bare-timeout rule suspects; both
    # causes are offered and neither is asserted.
    Seen("timeout-after-download", BAGBAK,
         "[info] app bundle downloaded\n" + TIMEOUT_BOILERPLATE
         + _NODE.format(file="index.js:285", what="error") + "Error: Timeout was reached",
         "timeout-after-download",
         says=("after downloading the bundle", "extension", "locked or slept", "not evidence"),
         # The bare-timeout hint ends "check the app's extensions against the
         # device's version", so "extension" alone can't tell the two apart.
         never=("most often this is a locked",)),
    # The same, from a real iPhone (iOS 16.3.1, 2026-11-28) under Node 26, which
    # prints the rejection bracketed. Unlocked, every extension's minimum at
    # most 16.2: what was left was bagbak's frida against frida-server's.
    Seen("timeout-after-download-real", BAGBAK,
         "[info] downloaded 1040 files and 475 folders\n[info] app bundle downloaded\n"
         "For timeout error, there is an edge case that some apps from appstore incorrectly\n"
         "            set the minimum os version requirement. For example WidgetKitExtension of Chrome app.\n"
         "            We are not able to dump such extensions, because they can not run on your device.\n"
         "node:internal/process/promises:324\n    triggerUncaughtException(err, true /* fromPromise */);\n"
         "    ^\n\n[Error: Timeout was reached]\n\nNode.js v26.10.0",
         "timeout-after-download",
         says=("its frida (17.0.2) not matching", "after downloading the bundle",
               "may not work on a setup at all", "use frida-ios-dump"),
         never=("most often this is a locked",)),
    # bagbak swallows the launch error that names the lock and says only this.
    Seen("timeout", BAGBAK, "Error: Timeout was reached", "bagbak-timeout",
         says=("locked", "Unlock")),
    # index.js:300.
    Seen("attach-timed-out", BAGBAK, "Error: attach to 2049 timed out", "bagbak-timeout"),
    # ssh2 1.17.0, lib/client.js:863: bagbak 4.x pulls over SSH with the stored
    # password.
    Seen("bagbak-ssh-rejected", BAGBAK,
         "[info] pulling app bundle from device, please be patient\n"
         "Error: All configured authentication methods failed",
         "bagbak-ssh-login-rejected", says=("rejected the SSH login", "Set root password…")),
    # The progress lines name binaries, and a binary's name is no evidence.
    # This was read as a locked phone, which stopped the fallback.
    Seen("progress-is-not-evidence", BAGBAK,
         "[info] app bundle downloaded\n" + PASSCODE_FRAMEWORK + "\n" + TIMEOUT_BOILERPLATE
         + "Error: Timeout was reached",
         "timeout-after-download", never=("the device is locked",)),
    Seen("progress-carriage-returns", BAGBAK,
         "\r[info] downloaded 1 files and 0 folders\r[info] downloaded 2 files and 1 folders\n"
         + PASSCODE_FRAMEWORK + "\nError: something nobody has seen before",
         None, says=("something nobody has seen before",), never=(PASSCODE_FRAMEWORK,)),
    # The timeout rules come last: a specific failure that also mentions a
    # timeout keeps its own advice.
    Seen("specific-beats-timeout", BAGBAK,
         "Error: Unable to find process with pid 9\nError: Timeout was reached",
         "extension-reaped"),
    Seen("unrecognized", BAGBAK, "line one\nsomething specific went wrong",
         None, says=("bagbak failed to dump", "(exit 1)", "something specific")),
    # index.js:232, for a binary in no extension: its path names files too.
    Seen("executable-is-not-evidence", BAGBAK,
         "Executable PlugIns/PasscodeWidget.appex/PasscodeWidget\n"
         "is not within any extension. It is very likely that one of the extensions requires "
         "a MinimumOSVersion\nthat is higher than your OS. This will result in a binary that "
         "is left encrypted.\nError: Timeout was reached",
         "bagbak-timeout"),
    # stdout's `\r[info] downloaded …` has no newline, so stderr glues onto it;
    # the error after the count is kept.
    Seen("glued-to-a-count", BAGBAK,
         "\r[info] downloaded 41 files and 9 folders\r[info] downloaded 42 files and 9 folders"
         "Error: All configured authentication methods failed",
         "bagbak-ssh-login-rejected"),
    Seen("glued-tail-is-the-hint", BAGBAK,
         "\r[info] downloaded 42 files and 9 folders"
         "scp: /var/containers/Bundle/Application/X/Example.app/Example: Permission denied",
         None, says=("Permission denied",), never=("downloaded 42 files",)),
    # Real bagbak 4.0.3 error lines that carry a path: scp's (lib/scp.js) and
    # scan.js's. A file called Passcode-anything is no locked phone.
    Seen("scp-path-is-not-a-lock", BAGBAK,
         "scp: /var/containers/Bundle/Application/X/Example.app/PasscodeKit.bundle/a.png: "
         "Permission denied", None, says=("Permission denied",)),
    Seen("mach-o-path-is-not-a-lock", BAGBAK,
         "invalid mach-o /var/containers/Bundle/Application/X/Example.app/Frameworks/"
         "PasscodeLock.framework/PasscodeLock unexpected end of file\nError: Timeout was reached",
         "bagbak-timeout"),
    Seen("device-locked-path-is-not-a-lock", BAGBAK,
         "Error: Protocol Error, response: scp: /var/mobile/Containers/Data/DeviceLockedState/x: "
         "No such file or directory", None),
    # chalk colors under FORCE_COLOR; the filter reads through them.
    Seen("colored-progress", BAGBAK,
         "\x1b[91m[decrypt]\x1b[39m Frameworks/PasscodeLock.framework/PasscodeLock\n"
         "Error: Timeout was reached",
         "bagbak-timeout"),
    # index.js:131.
    Seen("no-chronod", BAGBAK,
         "Error: chronod service is not running on the device.\n"
         "        At this moment, we haven't implemented the ability to start the service. \n"
         "        Please start it manually with following command on the device and try again:\n"
         '        "launchctl kickstart -p user/foreground/com.apple.chronod"',
         "bagbak-no-chronod", says=("chronod", "launchctl kickstart -p user/foreground/com.apple.chronod")),
    # index.js:288, from frida's "either refused to load frida-agent, or
    # terminated during injection".
    Seen("app-crashed", BAGBAK,
         "Error: Error: app process crashed, please try running the command again.\n"
         "            Original error message: Error: either refused to load frida-agent, "
         "or terminated during injection",
         "bagbak-app-crashed", says=("crashed",)),
    # lib/ssh.js:42: bagbak 4.x looked for sshd on ports 22 and 44, through frida.
    Seen("no-sshd", BAGBAK,
         "Error: Port not found. Target device must be jailbroken and with sshd running.",
         "bagbak-no-sshd", says=("no SSH server", "OpenSSH")),
    # --- frida-ios-dump at the pinned commit, with paramiko ---------------------------
    # dump.py prints the AuthenticationException, then its own advice.
    Seen("ssh-rejected", FRIDA,
         "Authentication failed.\nTry specifying -u/--username and/or -P/--password",
         "ssh-login-rejected", says=("rejected the SSH login", "Set root password…")),
    # NoValidConnectionsError, and a tunnel with no sshd behind it.
    Seen("ssh-no-connection", FRIDA,
         "[Errno None] Unable to connect to port 2222 on 127.0.0.1\n"
         "Try specifying -H/--hostname and/or -p/--port",
         "ssh-unreachable", says=("over SSH", "OpenSSH")),
    Seen("ssh-no-banner", FRIDA,
         "*** Caught exception: <class 'paramiko.ssh_exception.SSHException'>: "
         "Error reading SSH protocol banner",
         "ssh-unreachable"),
    # scp says "Permission denied" about a path it can't read on the phone: a
    # rootless-jailbreak path problem, not a rejected login, and the line naming
    # the file is the only clue there is.
    Seen("scp-permission", FRIDA,
         "scp: /var/containers/Bundle/Application/X/Example.app/Example: Permission denied",
         None, says=("Permission denied",)),
    # tqdm's progress names the file being copied, and dump.py's one recursive
    # bar loses its `NN%|…|` after the first file (real tqdm 4.70.0 output, as
    # dump.py drives it). dump.js names each module it dumps or loads.
    Seen("tqdm-is-not-evidence", FRIDA,
         "Start the target app com.example.app\nDumping Example to /tmp\n"
         "start dump /var/containers/Bundle/Application/X/Example.app/Frameworks/AuthKit.framework/AuthKit\n"
         "[frida-ios-dump]: dlopen PasscodeCore.dylib failed. \n"
         + "\n".join(TQDM_RECURSIVE) + "\n"
         "*** Caught exception: <class 'KeyError'>: 'app'",
         None, says=("KeyError",),
         never=("rejected the SSH login", "over SSH", "AuthenticationFailedView")),
    Seen("glued-to-a-bar", FRIDA,
         "Example: 100%|##########| 117k/117k [00:00<00:00, 1.64GB/s] Authentication failed.",
         "ssh-login-rejected"),
    # The phone locked with the app on screen (2026-11-28): frida reports it
    # frontmost under the lock screen, so dump.py attached and timed out.
    Seen("frida-attach-timeout", FRIDA,
         f"Start the target app {APP}\ntimeout was reached",
         "frida-attach-timeout", says=("locked or slept", "Unlock"), never=("SSH",)),
    # The device gone mid-dump, as each layer says it: scp's (the real one,
    # `UNPLUGGED`), paramiko's and frida's.
    Seen("unplugged-mid-dump", FRIDA, UNPLUGGED, "connection-lost",
         says=("the connection to the device was lost (was it unplugged or locked?)",
               "reconnect it, then retry"),
         never=TRACEBACK_BITS),
    Seen("connection-reset", FRIDA,
         "*** Caught exception: <class 'ConnectionResetError'>: [Errno 54] Connection reset by peer",
         "connection-lost"),
    Seen("socket-closed", FRIDA, "*** Caught exception: <class 'OSError'>: Socket is closed",
         "connection-lost"),
    Seen("server-dropped", FRIDA,
         "*** Caught exception: <class 'paramiko.ssh_exception.SSHException'>: Server connection dropped: ",
         "connection-lost"),
    Seen("frida-device-gone", FRIDA, "frida.InvalidOperationError: device is gone", "connection-lost"),
    Seen("frida-device-lost", FRIDA, "detached: device-lost", "connection-lost"),
    Seen("frida-connection-closed", FRIDA,
         "Failed to enumerate applications: the connection is closed", "connection-lost"),
    # Each tool's rules read that tool's output only.
    Seen("bagbak-rules-only", FRIDA, f"Error: Unable to find app {APP}", None),
    Seen("frida-rules-only", BAGBAK, "Authentication failed.", None),
    # --- Graft's own frida questions ----------------------------------------------------
    Seen("probe-major", diagnose.FRIDA_QUESTIONS,
         "unable to communicate with remote frida-server; please ensure that major versions match",
         "frida-major-mismatch", says=("we have 16.7.19", "the table's remedy")),
    # frida 16.7.19's TransportError when the device has stopped trusting this
    # Mac (2026-11-28; lockdown said "Invalid HostID" too).
    Seen("probe-not-trusted", diagnose.FRIDA_QUESTIONS,
         "frida-server is not reachable: unexpected response: InvalidHostID",
         "device-not-trusted", says=("doesn't trust this Mac", "Trust"), never=("Dopamine",)),
    # --- Graft's own launch of the app: iOS's reasons, as frida passes them -------------
    Seen("launch-locked", diagnose.LAUNCH,
         "unable to launch iOS app via FBS: The operation couldn\u2019t be completed. Unable to "
         f"launch {APP} because the device was not, or could not be, unlocked.",
         "launch-locked", says=("locked", "unlock")),
    Seen("launch-not-installed", diagnose.LAUNCH,
         "unable to launch iOS app via FBS: The operation couldn\u2019t be completed. "
         f'Application info provider (FBSApplicationLibrary) returned nil for "{APP}"',
         "launch-not-installed", says=("not installed",), never=("unlock",)),
    Seen("launch-restricted", diagnose.LAUNCH,
         "unable to launch iOS app via FBS: The operation couldn\u2019t be completed. Unable to "
         f"launch {APP} because it is restricted.",
         "launch-restricted", says=("restricted", "offloaded", "Screen Time"), never=("unlock the device",)),
]


@dataclass(frozen=True)
class Named:
    """A rule Graft raises by its key, from what it saw itself."""

    key: str
    says: str
    never: str | None = None
    cls: type = DecryptError


NAMED = [
    Named("frida-server-unreachable", "couldn't reach frida-server on the device to read the "
          "foreground app"),
    # frida-ios-dump is handed only the device picked, and frida's USB list
    # hasn't got it (`frida_ios_dump.refuse_unless_frida_sees`).
    Named("frida-device-unseen", "frida doesn't see Example iPad", never="unplug"),
    # iOS won't launch an app on a locked phone, or one that isn't installed.
    Named("launch-refused", "unlock the device", never="exited", cls=AppWillNotRunError),
    # It quit under frida and under the phone's own launcher.
    Named("launch-died", "twice", never="unlock", cls=AppWillNotRunError),
    # It quit under frida, and the phone's own launcher was never reached.
    Named("launch-died-once", "could not be reached", never="twice"),
    # Running, just not on screen.
    Named("launch-never-fronted", "never reached the foreground", never="unlock"),
    Named("unsafe-name", "the app's version '../x' can't be used in a filename"),
    # Nothing entered: neither backend that logs in is started (the owner's decision, 2026-11-28).
    Named("ssh-no-credential", "never tries a password you didn't enter"),
    # Graft's own copy of the app, for bagbak 5.x (`pull`).
    Named("pull-unreachable", "Graft copies the rest of the app over SSH"),
    Named("pull-login-rejected", "rejected the SSH login while copying"),
    Named("pull-not-found", "not installed"),
    Named("pull-no-space", "about 3000 MB free and there are 200 MB"),
    Named("pull-no-tar", "install tar on the device"),
    Named("pull-installed-twice", "installed twice on the device (/a and /b)"),
    Named("pull-failed", "failed: tar exited 1"),
    Named("overlay-mismatch", "don't match com.example.app as copied"),
    # Graft's own watch on a backend's output (`base.run_streaming`).
    Named("dump-stalled", "frida-ios-dump printed nothing for 5 minutes"),
]

COVERED = {c.key for c in OUTPUTS if c.key} | {n.key for n in NAMED}


def said(e: DecryptError) -> str:
    return f"{e.message} {e.hint or ''}"


def test_every_rule_has_a_case() -> None:
    assert {rule.key for rule in diagnose.RULES} == COVERED


def test_rule_keys_are_unique() -> None:
    keys = [rule.key for rule in diagnose.RULES]
    assert len(keys) == len(set(keys))


@pytest.mark.parametrize("seen", OUTPUTS, ids=lambda s: s.id)
def test_each_tool_s_output_is_read_as_its_rule(seen: Seen) -> None:
    facts = {k: v for k, v in FACTS.items() if k != "bundle_id"}
    e = diagnose.explain(seen.tool, APP, 1, seen.output, **facts)
    assert e.failure == seen.key
    for words in seen.says:
        assert words in said(e), (words, said(e))
    for words in seen.never:
        assert words not in said(e), (words, said(e))


@pytest.mark.parametrize("named", NAMED, ids=lambda n: n.key)
def test_each_rule_graft_raises_itself(named: Named) -> None:
    e = diagnose.error(named.key, **FACTS)
    assert type(e) is named.cls and e.failure == named.key
    assert named.says.lower() in said(e).lower()
    if named.never:
        assert named.never.lower() not in said(e).lower()


@pytest.mark.parametrize("rule", diagnose.RULES, ids=lambda r: r.key)
def test_every_rule_renders_with_the_facts_its_caller_gives(rule: diagnose.Rule) -> None:
    """A template naming a fact its caller doesn't pass would raise KeyError in
    the middle of reporting a failure, the one moment it must not."""
    e = diagnose.error(rule.key, **FACTS)
    assert e.message and e.hint


@pytest.mark.parametrize("key", ["frida-server-unreachable", "bagbak-no-frida-server"])
def test_frida_server_down_is_fixed_for_either_jailbreak_and_either_cause(key):
    """Graft never knows which jailbreak a device has (only rootless or
    rootful), so "open the Dopamine app" was advice for one of them, and only
    for a restarted device. Both causes, and the jailbreak apps as examples."""
    hint = diagnose.rule(key).hint
    assert "open the Dopamine app" not in hint
    assert "jailbreak it again" in hint and "Dopamine or palera1n" in hint
    assert "restart frida-server" in hint and "userspace reboot" in hint
    assert "--" not in hint and "graft" not in hint.lower()


#: Where iOS sets the age limit for apps, as Settings names each step.
SCREEN_TIME_APPS = (
    "Settings › Screen Time › Content & Privacy Restrictions › App Store, Media, Web & Games › Apps"
)


def test_a_restricted_app_is_told_screen_time_s_age_limit():
    """An app rated above Screen Time's age limit for apps is installed but
    hidden, and iOS won't launch it ("Unable to launch … because it is
    restricted": a 17+ app, in 2.4's end-to-end test). "Limited by Screen
    Time" didn't say which limit, or where: the hint names the age limit and
    the setting, and still names an offloaded app, the other cause."""
    e = diagnose.error("launch-restricted", **FACTS)
    hint = e.hint or ""
    assert "age limit" in hint and "age rating" in hint, hint
    assert SCREEN_TIME_APPS in hint, hint
    assert "offloaded" in hint and "cloud icon" in hint
    assert "unlock" not in hint and "--" not in hint
    assert isinstance(e, AppWillNotRunError), "no backend gets past it"


def test_a_device_lost_mid_dump_is_said_plainly_and_ends_the_fallback():
    """The app showed the tail of dump.py's traceback as the hint, `~~~^^`
    first. The other backend would reach for the same device."""
    from graft_ipa.dump import flow
    from graft_ipa.dump.backends import frida_ios_dump

    e = frida_ios_dump.name_failure(APP, 0, UNPLUGGED)
    assert e.message == "the connection to the device was lost (was it unplugged or locked?)"
    assert e.hint == "reconnect it, then retry"
    for shown in (e.message, e.hint, e.cli_hint or ""):
        for bit in TRACEBACK_BITS:
            assert bit not in shown, (bit, shown)
    assert flow.next_backend(e, FRIDA, {FRIDA}, [FRIDA, BAGBAK]) is None


#: A crash no rule knows: dump.py's own report of it, then the traceback.
UNKNOWN_CRASH = (
    "*** Caught exception: <class 'KeyError'>: 'app'\n"
    "Traceback (most recent call last):\n"
    '  File "/Applications/Graft.app/Contents/Resources/frida-ios-dump/dump.py", line 337, '
    "in <module>\n"
    "    start_dump(session, output_ipa)\n"
    "    ~~~~~~~~~~^^^^^^^^^^^^^^^^^^^^^\n"
    '  File "/Applications/Graft.app/Contents/Resources/frida-ios-dump/dump.py", line 76, '
    "in generate_ipa\n"
    "    app_name = file_dict['app']\n"
    "               ~~~~~~~~~^^^^^^^\n"
    "KeyError: 'app'\n"
)


@pytest.mark.parametrize("returncode", [0, 1])
def test_a_crash_no_rule_knows_is_never_shown_as_its_traceback(returncode):
    """No traceback in the hint: the tool stopped with an error, and its own
    lines are what Verbose shows as the dump runs. The app's words name the
    checkbox, Terminal's the flag."""
    e = diagnose.explain(FRIDA, APP, returncode, UNKNOWN_CRASH)
    assert e.failure is None
    assert e.hint == ("frida-ios-dump stopped with an error. Turn on Verbose in Dump an app's ⋯ "
                      "menu and dump again to see what it printed")
    assert e.cli_hint == ("frida-ios-dump stopped with an error. Run the dump again with "
                          "--verbose to see what it printed")
    for shown in (e.message, e.hint, e.cli_hint):
        for bit in TRACEBACK_BITS:
            assert bit not in shown, (bit, shown)
    assert "--" not in e.hint


def test_a_tail_that_is_no_traceback_is_still_the_hint():
    """A tool's own error line is the best hint there is for a failure no rule
    knows, as before."""
    e = diagnose.explain(FRIDA, APP, 1, "*** Caught exception: <class 'KeyError'>: 'app'")
    assert e.hint == "*** Caught exception: <class 'KeyError'>: 'app'" and e.cli_hint is None


# --- a dump that went quiet (`base.Stalled`) -------------------------------------------

#: dump.py's own lines, then nothing: it waits for the device's next message.
QUIET_AFTER = (
    f"Start the target app {APP}\n"
    "Dumping Example to /var/folders/xx/T/graft-fid-placehld\n"
    "start dump /var/containers/Bundle/Application/X/Example.app/Example\n"
)


def test_a_stalled_dump_names_the_next_step_in_the_app_s_words_and_terminal_s():
    """What a person can do about it: unlock the device and keep it awake,
    open the app, try again. The app's words name the Verbose checkbox, and
    Terminal's the flag (`cli._in_terminals_words`)."""
    e = diagnose.explain(FRIDA, APP, 0, QUIET_AFTER, stalled_after=300)

    assert e.failure == "dump-stalled"
    assert e.message == (
        f"the dump of {APP} stalled: frida-ios-dump printed nothing for 5 minutes, "
        "so Graft stopped it"
    )
    for shown in (e.hint, e.cli_hint):
        assert shown.startswith(
            "unlock the device and keep it awake, open the app on it, then dump again"), shown
    assert "Verbose in Dump an app's ⋯ menu" in e.hint and "--" not in e.hint
    assert "--verbose" in e.cli_hint and "Dump an app" not in e.cli_hint


def test_a_dump_that_went_quiet_after_a_failure_a_rule_knows_is_that_failure():
    """dump.py printed scp's traceback for an unplugged device, then waited
    for good: what it said is the better answer than its silence."""
    e = diagnose.explain(FRIDA, APP, 0, UNPLUGGED, stalled_after=300)

    assert e.failure == "connection-lost"


def test_a_stall_lets_the_other_backend_try():
    """A tool that hangs (bagbak, with a frida a minor version off the
    device's) may be one the other gets past, and a device that locked
    meanwhile is said at once by the other's own launch."""
    from graft_ipa.dump import flow

    e = diagnose.explain(BAGBAK, APP, 0, "", stalled_after=300)

    assert e.failure == "dump-stalled"
    assert flow.next_backend(e, BAGBAK, {BAGBAK}, [BAGBAK, FRIDA]) == (
        FRIDA, f"{e.message} — trying {FRIDA}")


#: The app's hints that send the person to a control, by rule: the control
#: as 2.7 names it (the device page's Dump an app and its Check again, the
#: IPAs page, an app page's IPA section). Terminal's hints (`cli_hint`) name
#: commands and flags.
APP_CONTROLS = {
    "extension-reaped": "add a decrypted IPA from elsewhere yourself, in the app's IPA section",
    "frida-device-unseen": "(Check again in Dump an app)",
    "launch-died-once": "(Check again in Dump an app)",
    "pull-no-space": "(IPAs, in Graft's sidebar, lists the IPAs Graft keeps and their sizes)",
    "dump-stalled": "turn on Verbose in Dump an app's ⋯ menu",
}


@pytest.mark.parametrize("key", sorted(APP_CONTROLS))
def test_the_app_hints_name_the_controls_as_the_app_does(key):
    hint = diagnose.rule(key).hint
    assert APP_CONTROLS[key] in hint, hint
    for retired in ("Decrypt card", "Re-check", "Cache", "pane", "staged IPAs", "Source IPA"):
        assert retired not in hint, (retired, hint)


def test_a_refused_root_password_names_where_the_app_sets_it():
    assert diagnose._SET_THE_PASSWORD == (
        "set the device's root password again with Set root password… in Dump an app on the "
        "device's page"
    )
