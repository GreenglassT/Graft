"""Custom exception classes for graft pipeline stages."""

from __future__ import annotations

import errno
import os


class GraftError(Exception):
    """Base class for all graft errors. Carries an exit code + a hint."""

    exit_code: int = 1
    #: A failure that is a step only the person can take, named for
    #: `build-end`'s `next_step` (`cli._BuildReport`): the app shows it as
    #: what to do next, not as a failure. None for every other failure.
    next_step: str | None = None

    def __init__(self, message: str, *, hint: str | None = None) -> None:
        super().__init__(message)
        self.message = message
        self.hint = hint

    def __str__(self) -> str:
        if self.hint:
            return f"{self.message}\n  hint: {self.hint}"
        return self.message


class Stopped(SystemExit):
    """The run was stopped by a signal: the GUI's Stop (SIGTERM), or a hang-up.

    Raised by `lc_manage.exit_on_termination` in place of the default
    disposition, which kills the process where it stands and runs no
    `finally`. A `SystemExit`, with the shell's status for the signal
    (128 + its number), so it passes every `except Exception` on its way out
    — a stopped multi-app build attempts no further app — and the process
    still exits 143 for a SIGTERM. Its own class because the build envelope
    must tell a stop from a failure: a stopped build records no history row
    and ends `build-end {ok: false, stopped: true, error: null}` (C-STOP).
    """

    def __init__(self, signum: int) -> None:
        super().__init__(128 + signum)
        self.signum = signum


#: What `open` fails with when macOS won't let Graft read a file: EPERM
#: when its privacy controls refuse it (a file in Downloads, Desktop,
#: Documents or iCloud Drive whose prompt was denied), EACCES for plain
#: permissions.
NOT_LET_READ = frozenset({errno.EPERM, errno.EACCES})


def not_let_read_hint(shown: str, code: int = errno.EPERM) -> str:
    """The hint for a file the user chose that macOS wouldn't let Graft
    read (`NOT_LET_READ`), by `code`, the `open` failure's errno.

    EPERM is macOS's privacy controls: the app hands the CLI the file's
    path, and the prompt that raises is Graft's to allow (the whole-diff
    review's app-2). macOS asks on behalf of the app that started the CLI,
    which from Terminal is Terminal, so both are named.

    EACCES is the file's own owner and permissions, which no privacy
    setting changes: a .p12 copied with sudo belongs to root (the try14
    delta audit's d14-cli-5).
    """
    if code == errno.EACCES:
        return (
            f"your user can't read {shown}: it may belong to another user, root for one if it "
            "was copied with sudo, or have no read permission. Check its owner in Finder › Get Info "
            "› Sharing & Permissions, or copy it somewhere as yourself and choose the copy"
        )
    return (
        f"macOS didn't let Graft read {shown}: allow Graft (or Terminal, if you ran graft there) in "
        "System Settings › Privacy & Security › Files and Folders, or move the file out of "
        "Downloads/Desktop/Documents and choose it again"
    )


class ConfigError(GraftError):
    """Raised when the config file is missing, malformed, or references missing paths."""

    exit_code = 2


class PaidAccountRequiredError(ConfigError):
    """Raised when a free-Apple-ID config asks for something only a paid
    Apple Developer Program membership can do: signing with a .p12 and
    profile, installing LiveContainer, App Store Connect provisioning.

    A ConfigError, and the same exit code, because what is missing is a
    `signing:` section in config.yaml. Every refusal is built by
    `config.paid_account_required`, so the message and the way out read the
    same whichever path the user hit.
    """


class FreeAccountRequiredError(ConfigError):
    """Raised when a paid config asks for something only a free Apple ID uses
    (the Apple TV through the person's own Xcode). The opposite of
    `PaidAccountRequiredError`, and the same exit code."""


class PreflightError(GraftError):
    """Raised when a required CLI tool, cert, profile, or device is missing."""

    exit_code = 3


class DeveloperModeOffError(PreflightError):
    """The device a development-signed build installs on has Developer Mode
    off (iOS 16 and later): the app would install and then not open. Raised
    before the build starts (`developer_mode.require_on`). A device that
    isn't ready, so a `PreflightError`, with no code of its own; the build
    that hits it exits 1, as any failed build does, with the message and the
    hint in its `build-end.error`, and `next_step` "developer-mode"
    (`developer_mode.NEXT_STEP`): a first development-signed build is how
    the switch appears, so the app shows the hint as the next step."""

    next_step = "developer-mode"


class DeviceIOSTooOldError(PreflightError):
    """A Sideload build for a device whose iOS is older than the app's
    minimum: its own `MinimumOSVersion`, a `-m` in `cyan.extra_args`, or Edit
    App's Minimum iOS. installd refuses it (DeviceOSVersionTooLow, seen on a
    device) after minutes of work, in words that name a staging path. Raised
    before cyan (`min_ios.refuse_if_below`), and before Re-install's install
    (`min_ios.refuse_if_archive_below`). A device that isn't ready, so a
    `PreflightError`, with no code of its own."""

    def __init__(self, message: str, *, hint: str | None = None,
                 cli_hint: str | None = None) -> None:
        super().__init__(message, hint=hint)
        #: The hint as Terminal says it, naming commands where the app's
        #: names its buttons; the CLI swaps it in when no app is reading.
        self.cli_hint = cli_hint


class IPANotFoundError(GraftError):
    """Raised when a build has no decrypted IPA to start from in the cache."""

    exit_code = 4


class IPAInspectionError(GraftError):
    """Raised when an IPA is malformed or fails decryption verification."""

    exit_code = 5


class CyanError(GraftError):
    """Raised when cyan fails to inject tweaks."""

    exit_code = 6

    def __init__(self, message: str, *, hint: str | None = None,
                 cli_hint: str | None = None) -> None:
        super().__init__(message, hint=hint)
        #: The hint as Terminal says it, naming a command where the app's
        #: names none (`cli._build_one` swaps it in); None when `hint`
        #: serves both.
        self.cli_hint = cli_hint


class SigningError(GraftError):
    """Raised when zsign fails to sign the IPA."""

    exit_code = 7


class DeviceNotRegisteredError(SigningError):
    """The device an install targets isn't registered (enabled) in the Apple
    developer account, so no profile can include it. Graft never registers
    one itself: that would spend one of the account's yearly device slots."""


class InstallError(GraftError):
    """Raised when installing the IPA on the device fails."""

    exit_code = 8
    #: The device's (or pymobiledevice3's) own words, when the install got
    #: that far (`installer.refusal`); None otherwise.
    output: str | None = None


class NoDeviceConnectedError(InstallError):
    """No iPhone or iPad is on usbmux, so a build has nowhere to install
    (`installer.resolve_target`, `installer.select_device`)."""


class SeveralDevicesError(InstallError):
    """Several devices are connected, none of them the default, and none was
    picked for this build: the person chooses (spec §5b's table).

    An `InstallError`, for the callers that catch every "nowhere to install"
    (`installer.resolve_target`'s three), with a code of its own: nothing
    was installed, and nothing failed but the choice of device."""

    exit_code = 22


class DeviceNotConnectedError(InstallError):
    """The device named for this install (`--device`, a pick on the app's
    bar, the device `--update` goes to) isn't on usbmux.

    `udid` is that device and `label` what to call it: its last-known name
    (`devices_seen`), else the UDID. The message stays "requested device …
    not connected", which the app's bar quotes; `--update` says
    "<label> isn't connected" (spec §11.6)."""

    def __init__(self, udid: str, *, label: str | None = None, hint: str | None = None) -> None:
        super().__init__(f"requested device {udid} not connected", hint=hint)
        self.udid = udid
        self.label = label or udid


class AppleTVError(InstallError):
    """Pairing with, or reaching, an Apple TV failed (2.6). The device-error
    exit code, with its own `kind` (`appletv-none-waiting`,
    `appletv-pin-refused`, …), which `--pair-apple-tv --json` also sends as
    `appletv-pair-failed`."""

    def __init__(self, message: str, *, kind: str, hint: str | None = None) -> None:
        super().__init__(message, hint=hint)
        self.kind = kind


class DeviceStoppedAnsweringError(InstallError):
    """A device verb's lockdown session opened, and then the device said
    nothing more within `device_session.READ_SECONDS`: a Wi-Fi-paired phone
    that dropped off the network with the connection half-open, or a locked
    one. Raised where a verb has no quieter answer (`--device-apps`)."""


class RepoError(GraftError):
    """Raised when an APT repository is unreachable, malformed, or not a valid repo."""

    exit_code = 12


class ITunesError(GraftError):
    """Raised when an iTunes lookup fails or an App Store URL is malformed."""

    exit_code = 13


class IPAValidationError(GraftError):
    """Raised when a user-supplied IPA fails to validate (missing fields,
    wrong bundle id, unreadable zip)."""

    exit_code = 14


class IPAUnusableError(IPAValidationError):
    """An IPA Graft can't use, with the reason the app picks its own sentence
    by (`ipa-info`'s `reason`, `CLIContract.IPAUnusable` on the Swift side):
    no file there, one macOS won't let Graft read (`NOT_LET_READ`), not an
    IPA, damaged, no app in it, app details that can't be read, or a link
    that could lead outside the app (`archive_links`). The message is for
    Terminal."""

    REASONS = frozenset({
        "missing", "not-allowed", "not-ipa", "damaged", "no-app", "bad-info", "unsafe-links",
        "bad-layout",
    })

    def __init__(self, reason: str, message: str, *, hint: str | None = None) -> None:
        if reason not in self.REASONS:
            raise ValueError(f"unknown reason {reason!r}")
        super().__init__(message, hint=hint)
        self.reason = reason


class TweakNotFoundError(GraftError):
    """Raised when a tweak filename can't be found in `cfg.tweaks_dir`."""

    exit_code = 15


class TweakInUseError(GraftError):
    """Raised when deleting a tweak that's still attached to one or more apps."""

    exit_code = 16


class StagedIPAInUseError(GraftError):
    """Raised when deleting the last staged IPA an app has to build from.

    A sibling of `TweakInUseError` rather than a reuse of it: that one is about
    a tweak attached to apps and its docstring says so, and the two carry
    different sentences and different exit codes. Unlike a tweak-in-use this is
    overridable — deleting the file and re-acquiring later is a legitimate
    thing to want — which is why the verb takes a force flag and this is a
    refusal rather than a prohibition.
    """

    exit_code = 17


class AppStoreError(GraftError):
    """Raised when getting an app from the App Store, or decrypting one, fails.

    Covers both of the user's own tools — ipatool (download) and UnfairPlay
    (decrypt) — because to the person reading the hint they are one step:
    "get this app". Every raise carries a hint, and hints name the place in
    Graft.app and the Terminal command, since both front-ends can sign in and
    enroll (see `appstore.py`).

    20, not 18: another branch was adding error classes at the same time, and
    two branches each taking "the next free number" merge cleanly as text and
    collide as meaning.
    """

    exit_code = 20


# The status for "the thing reading our stdout hung up" — `graft --json
# ... | head`. Not an exception class, because a reader that stops reading is
# not a failure of the pipeline; it is what `| head` means. It lives here
# anyway because this file is the only place that answers "which exit codes are
# taken?", and the person who adds the next `exit_code = ` above needs to see
# this number while they do it.
#
# 141 is 128 + SIGPIPE (13), the status a shell reports for a child that SIGPIPE
# actually killed — measured here, not recalled: under bash, `git log | head`
# and `yes | head` both leave 141 in `PIPESTATUS[0]`. Python sets SIGPIPE to
# SIG_IGN at startup and raises `BrokenPipeError` instead, so nothing in this
# process produces 141 unless we choose it. Choosing it makes graft
# answer a hung-up reader with the same number every other tool on the box
# does, and puts that answer far enough from the 1-17 taxonomy above that it
# can never be misread as a pipeline error — 1 in particular, the generic
# `GraftError` code, would have been indistinguishable from a real one.
#
# Not 0: the output really was cut off mid-stream. A script that captured
# `--json` into a consumer which then died has an incomplete event stream, and
# saying "success" to that is a lie it cannot detect any other way. Non-zero
# does mean `set -o pipefail` treats `graft ... | head` as a failed
# pipeline — but that is true of `git log | head` too, and is the shell
# behavior users of `pipefail` already expect.
EXIT_BROKEN_PIPE = 141

# Five error classes live beside the code that raises them; their codes live
# here, so this file stays the one answer to "which exit codes are taken?".
EXIT_CANISTER = 9
EXIT_PORTAL = 10
EXIT_DECRYPT = 11
#: LiveContainer's own, since it shared 11 with decrypt failures. 21, not 18
#: or 19, for the reason AppStoreError's docstring gives for skipping them.
EXIT_LIVECONTAINER = 21
#: Open with JIT's own (`jit/diagnose.py`): every failure of `--jit`,
#: `--jit-prepare` and `--jit-remove-ddi` that has no class of its own.
EXIT_JIT = 23

#: Every exit status graft uses, and what it means. Checked against every
#: `exit_code` in the package (tests/test_exit_codes_and_usbmuxd.py), so a
#: class with a code not listed here, or two classes with one code, fails.
EXIT_CODES: dict[int, str] = {
    1: "GraftError: a failure with no code of its own, or one graft has no translation for",
    2: "ConfigError (PaidAccountRequiredError too); Click's usage errors also exit 2",
    3: "PreflightError, and `--check` with a failing row",
    4: "IPANotFoundError",
    5: "IPAInspectionError",
    6: "CyanError",
    7: "SigningError",
    8: "InstallError",
    EXIT_CANISTER: "CanisterError (canister.py)",
    EXIT_PORTAL: "PortalError (apple_portal.py)",
    EXIT_DECRYPT: "DecryptError (dump/base.py)",
    12: "RepoError",
    13: "ITunesError",
    14: "IPAValidationError",
    15: "TweakNotFoundError",
    16: "TweakInUseError — the app keys on it",
    17: "StagedIPAInUseError — the app keys on it",
    20: "AppStoreError",
    EXIT_LIVECONTAINER: "LiveContainerError (lc_runner.py)",
    22: "SeveralDevicesError: several devices are connected, and none was named or picked",
    EXIT_JIT: "JitError (jit/diagnose.py): Open with JIT failed",
    64: "a build with no app named (usage)",
    EXIT_BROKEN_PIPE: "the reader of stdout hung up",
    128 + 1: "Stopped by SIGHUP",
    128 + 15: "Stopped by SIGTERM: the app's Stop",
}


# --- A full disk, said as one -----------------------------------------------------

#: What Graft says when a full disk stops it, wherever that was (the 2.3.1
#: review's T2-B6): staging, a tweak update, ipatool's download, a config or
#: log write. Mapped once, where errors are shown (`presented`), rather than
#: at every place that writes a file.
OUT_OF_SPACE = "Your Mac is out of disk space: free some and click Try again"

#: A full disk: no space left, or the user's quota used up.
_FULL_ERRNOS = frozenset({errno.ENOSPC, errno.EDQUOT})

#: How Graft's own words say it: Python's "[Errno 28]", the text of the
#: OSError a local write raised, as Graft puts it in a message of its own;
#: and SQLite's, for Graft's own databases. Matched without regard to case.
_FULL_WORDS = (
    *(f"[errno {n}]" for n in sorted(_FULL_ERRNOS)),
    "database or disk is full",
)

#: The system's sentence for it, as a tool on this Mac says it of its own
#: write (`tool_out_of_space`), lowercase in Go's. Not matched in just any
#: error: another program's "No space left on device" can be any disk's, a
#: phone's or a server's.
_SYSTEM_WORDS = tuple(os.strerror(n).lower() for n in sorted(_FULL_ERRNOS))

#: The errors whose words are the device's: an install, a LiveContainer push,
#: a dump from a jailbroken device, or Open with JIT. "No space left on
#: device" there is the phone's disk, not this Mac's.
_DEVICE_EXIT_CODES = frozenset({InstallError.exit_code, EXIT_DECRYPT, EXIT_LIVECONTAINER, EXIT_JIT})


def _chain(exc: BaseException) -> list[BaseException]:
    """`exc` and what it was raised from or during, nearest first."""
    seen: list[BaseException] = []
    pending: list[BaseException | None] = [exc]
    while pending and len(seen) < 16:
        node = pending.pop(0)
        if node is None or any(node is s for s in seen):
            continue
        seen.append(node)
        pending += [node.__cause__, node.__context__]
    return seen


def out_of_space(exc: BaseException) -> bool:
    """Whether `exc` is this Mac's disk being full, said in no words of
    Graft's own yet: an OSError for it (ENOSPC, EDQUOT), a local write's,
    anywhere it was raised from, or that OSError's own words, or SQLite's, in
    what it says (`_FULL_WORDS`). Another program's words for it alone
    (`_SYSTEM_WORDS`) aren't enough: they can be about any disk.

    Not when what it says already talks about the space once those words
    are taken out (an export's "free some space on the disk … is on, or
    choose another folder", which names the disk), nor for the words in a
    device's error (`_DEVICE_EXIT_CODES`): its full disk is the phone's.
    """
    if isinstance(exc, GraftError):
        said = f"{exc.message} {exc.hint or ''}".lower()
        rest = said
        for words in (*_FULL_WORDS, *_SYSTEM_WORDS):
            rest = rest.replace(words, "")
        if "space" in rest:
            return False
        if exc.exit_code not in _DEVICE_EXIT_CODES and any(w in said for w in _FULL_WORDS):
            return True
    elif any(w in str(exc).lower() for w in _FULL_WORDS):
        return True
    return any(isinstance(e, OSError) and e.errno in _FULL_ERRNOS for e in _chain(exc))


def tool_out_of_space(said: str) -> bool:
    """Whether a tool that writes only to this Mac (ipatool, writing its
    download) says this Mac's disk is full: the system's sentence for it,
    or Graft's own words for it, in `said`."""
    said = said.lower()
    return any(w in said for w in (*_FULL_WORDS, *_SYSTEM_WORDS))


def presented(exc: BaseException) -> BaseException:
    """`exc` as Graft shows it: `OUT_OF_SPACE` for a full disk
    (`out_of_space`), with `exc`'s exit status, else `exc` itself.

    Where errors are shown: the CLI's error boundary (`cli._reported`), a
    build's `build-end`, a multi-app build's summary line, and an update's
    results (`update_run._message`)."""
    if not out_of_space(exc):
        return exc
    shown = GraftError(OUT_OF_SPACE)
    shown.exit_code = getattr(exc, "exit_code", GraftError.exit_code)
    return shown
