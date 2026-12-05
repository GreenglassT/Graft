"""What every part of a dump shares: the backends' names, the errors, the
result, and the way a backend's output is read as it arrives."""

from __future__ import annotations

import queue
import subprocess
import threading
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from rich.markup import escape

from ..child_env import child_env
from ..errors import EXIT_DECRYPT, GraftError

# The two backends, and why both exist. They differ by *coverage*, not by
# reliability, which is the thing to get right before choosing between them.
#
#   frida-ios-dump  attaches to the already-running app and decrypts the
#                   modules loaded into its process. Reliable for the main
#                   binary and the frameworks. Cannot touch app extensions at
#                   all: an .appex runs in its own process, so it is never
#                   enumerated and is copied from disk still encrypted.
#                   Measured on a smart-home app: 36 binaries, 11 left
#                   encrypted, all of them PlugIns/*.appex.
#
#   bagbak          attaches to every extension process too, so it is the
#                   only one that can produce a complete bundle, and that is
#                   exactly why it is the flaky one: iOS reaps short-lived
#                   extension processes mid-dump. It also *spawns* the app,
#                   which is why its main binary is hit-or-miss.
#
# So an app with encrypted extensions can only ever be completed by bagbak,
# and an app without them is better served by frida-ios-dump.
#
# The names are the values `--decrypt-backend` takes, and the app spells them
# too (`CLIContract.DecryptBackend`).
BAGBAK = "bagbak"
FRIDA = "frida-ios-dump"

#: What a second run of the same dump can fix, as a failed dump's `retry`
#: (`DecryptError.retry`, the `decrypt-failed` event's): a stable word the
#: app offers its retry on, so no hint's wording is load-bearing. It used to
#: find the flag names in the hint, which kept the hint from naming its
#: button. Pinned from both sides: tests/test_decrypt_failed_event.py reads
#: `CLIContract.DecryptRetry`, and `DecryptRetryContractTests` reads these.
#:
#: App extensions left encrypted, which this dump was told to keep or which
#: the app can't work without: dump it again, dropping them
#: (`--strip-encrypted-extensions`).
RETRY_STRIP_EXTENSIONS = "strip-extensions"
RETRIES = frozenset({RETRY_STRIP_EXTENSIONS})


class DecryptError(GraftError):
    """A dump that failed.

    `failure` is the key of the rule in `diagnose.RULES` that explained it, or
    None when no rule recognized it. The fallback reads the rule's scope from
    it (`flow.next_backend`), so whether the other backend is worth a try is
    decided by data rather than by the wording of the message.

    `cli_hint`: the hint as Terminal says it, when it needs a command where
    the app has a button. The app runs a dump with --json and shows `hint` as
    printed; a run without --json prints this instead (`cli._dispatch_decrypt`).

    `retry`: what a second run of the same dump can fix (`RETRIES`), or None.
    """

    exit_code = EXIT_DECRYPT

    def __init__(
        self, message: str, *, hint: str | None = None, failure: str | None = None,
        cli_hint: str | None = None, retry: str | None = None,
    ) -> None:
        super().__init__(message, hint=hint)
        self.failure = failure
        self.cli_hint = cli_hint
        self.retry = retry


class AppWillNotRunError(DecryptError):
    """The app could not be got onto the screen, so no dump could start.

    Distinct because it ends the fallback. Switching backends is the right
    move when a *dump* fails, and useless when the app itself quits on launch,
    or the phone is locked, or the app isn't installed: bagbak launches it the
    same way and meets the same wall, having spent a minute and opened the
    crashing app a third time in front of the user.
    """


class StillEncryptedError(DecryptError):
    """The dump ran, but some binaries came back with cryptid set.

    A distinct type, and one that carries *what* was left encrypted, because the
    answer differs entirely by which: leftovers inside `.appex` bundles are a
    structural limit that another attempt with the same tool will reproduce
    exactly, while an encrypted main binary or framework means the dump itself
    came back incomplete and the other backend may well succeed. The fallback
    has to tell those apart, and re-parsing the human sentence to do it would
    make the message's wording load-bearing.
    """

    def __init__(
        self, message: str, *, hint: str | None = None,
        paths: list[str] | None = None, extensions_only: bool = False,
        cli_hint: str | None = None, retry: str | None = None,
    ) -> None:
        super().__init__(message, hint=hint, cli_hint=cli_hint, retry=retry)
        self.paths = paths or []
        self.extensions_only = extensions_only


class DumpInProgressError(DecryptError):
    """Another dump already owns this device."""


@dataclass
class DecryptResult:
    ipa_path: Path
    bundle_id: str
    stdout: str


@dataclass
class BackendStatus:
    """Whether one backend can dump from this device right now, and why not."""

    name: str
    usable: bool
    #: Why not, in the user's terms. None when usable.
    reason: str | None = None
    #: Whether `usable: False` is known, or only what Graft could check: bagbak
    #: 4.x reaches the phone's sshd through frida's own channel, so an SSH
    #: check Graft makes through usbmux (USB only) can't rule it out. A dump
    #: still tries a backend that is unusable but not certainly so.
    certain: bool = True
    #: Something true and worth knowing that is *not* a reason it cannot run.
    #:
    #: Separate from `reason` so a suspicion never gets promoted to a verdict.
    #: A minor-version skew between bagbak's frida and the device's is the
    #: current example: frida's documented rule is that *majors* must match, so
    #: refusing to offer the backend would be asserting more than is known.
    #: But when a dump hangs right after "spawned app pid", this is the first
    #: thing to look at, and the user cannot see it otherwise.
    note: str | None = None
    #: False when the device's frida-server major is known and this backend
    #: hasn't dumped against it on a real device (`compat.PROVEN`). Usable but
    #: unproven is still tried; the card says so rather than "Ready". True when
    #: the major is unknown: nothing is claimed either way.
    proven: bool = True


@dataclass(frozen=True)
class DeviceFacts:
    """What the readiness check learned about the phone, once, for both backends.

    Each backend reads these to say whether it can run (`status`), so the
    checks are made once and shared rather than repeated per backend.
    """

    #: frida-server answered Graft's question.
    frida_ok: bool
    #: Graft couldn't ask frida-server at all, for a reason on this Mac
    #: (frida-ios-dump not set up, or its frida broken), so frida-server's state
    #: is unknown rather than bad.
    frida_unchecked: bool
    #: The phone's SSH answered and accepted the login (or a key is configured).
    ssh_ok: bool
    #: The login is a key (`GRAFT_SSH_KEY`), which only frida-ios-dump can use.
    key_only: bool
    #: The phone's frida-server version, when SSH could read it.
    server_version: str | None
    #: The phone's frida-server major, when it could be told
    #: (`frida_client.server_major`). Each backend checks it against `compat`.
    frida_major: int | None = None
    #: A major the phone's frida-server is known *not* to run: Graft's frida's,
    #: when frida-server refused it for another major.
    frida_major_not: int | None = None
    #: The phone's sshd answered and refused the stored login.
    ssh_refused: bool = False
    #: The phone's sshd answered, and no password was entered for it, nor a key
    #: set: Graft won't log in (it never sends a password nobody entered).
    ssh_no_password: bool = False


#: How long a backend may print nothing before its dump is ended as stalled
#: (`Stalled`). Both tools print as they work: bagbak a line per file and
#: per binary, dump.py a line per module and tqdm's bar through each copy.
#: The longest quiet step on the device is bagbak pulling one large file
#: without a line: ten minutes is some 20 GB at USB speed. dump.py zipping
#: the app after its "Generating" line is quieter still, for as long as the
#: app is large, but on this Mac, so the watch is off for it (`quiet_after`,
#: `frida_ios_dump.zipping`). The tools' own frida timeouts end a run
#: sooner, and their rules say more than a stall can. A stall has no end of
#: its own: dump.py waits for a message from the device that never comes,
#: with the device's dump lock held, until someone force-quits the app,
#: which is what left the lock and the temp folders behind.
STALL_SECONDS = 10 * 60


class Stalled(Exception):
    """A backend printed nothing for `seconds`, so `run_streaming` ended it.

    Not a DecryptError: which rule explains it is the backend's to say, from
    what it printed before it went quiet (`output`), as for a failed run
    (`diagnose.explain`'s `stalled_after`)."""

    def __init__(self, seconds: float, output: str) -> None:
        super().__init__(f"no output for {seconds:g} seconds")
        self.seconds = seconds
        self.output = output


def run_streaming(
    cmd: list[str], *, cwd: str | None = None, env: dict[str, str] | None = None,
    on_line=None, stall_seconds: float | None = None,
    quiet_after: Callable[[str], bool] | None = None,
) -> tuple[int, str]:
    """Run `cmd`, handing each output line to `on_line` as it arrives.

    Streamed rather than captured because these dumps take a minute or more and
    the interesting question while one runs is "is it progressing or stuck",
    which `capture_output=True` can only answer after it has already finished.
    bagbak in particular prints its per-file download progress, so a live view
    is the difference between a hung dump and a slow one.

    stderr is folded into stdout: both tools narrate on stderr and report
    results on stdout, interleaved, and reordering them would make the
    transcript harder to read than either stream alone.

    A run that prints nothing for `stall_seconds` (`STALL_SECONDS` unless
    given) raises `Stalled`, and is ended on the way out as a Stop ends it:
    the `finally` below, then the caller's own clean-up as the exception
    passes (the temp folders, the device's dump lock). The output is read on
    a thread of its own so the wait can end; `on_line` is still called here,
    on the caller's thread, so what it raises ends the run as before.

    `quiet_after`: true of the line after which the run may say nothing to
    its end (dump.py's `Generating`, before its zip on this Mac): the watch
    is off from that line on. The wait is still the same timed one, so a
    Stop still ends it as before.
    """
    limit = STALL_SECONDS if stall_seconds is None else stall_seconds
    watching = True
    proc = subprocess.Popen(
        # A caller that hands over credentials builds them into `child_env`
        # itself; with none, the child still gets the scrubbed environment.
        cmd, cwd=cwd, env=child_env() if env is None else env,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        # `errors="replace"`, because strict decoding turns one stray byte into
        # a crash. Device-side filenames are not guaranteed UTF-8 and bagbak
        # echoes them per file, so a single odd character in an app's bundle
        # would raise UnicodeDecodeError mid-dump, losing the dump *and*,
        # before the `finally` below, leaving bagbak running.
        text=True, errors="replace", bufsize=1,
    )
    collected: list[str] = []
    assert proc.stdout is not None
    lines: queue.SimpleQueue[str | BaseException | None] = queue.SimpleQueue()

    def read(stream) -> None:
        # Each line, then None at the end, or what reading raised, for the
        # caller's thread to raise. A daemon: a grandchild that keeps the pipe
        # open after the child has gone must not keep the CLI from exiting.
        try:
            for line in stream:
                lines.put(line)
        except BaseException as e:
            lines.put(e)
        else:
            lines.put(None)

    threading.Thread(target=read, args=(proc.stdout,), name="run_streaming", daemon=True).start()
    try:
        while True:
            try:
                # Interrupted by a Stop: SIGTERM's `Stopped` is raised here
                # as it was in the read this replaced.
                item = lines.get(timeout=limit)
            except queue.Empty:
                if watching:
                    raise Stalled(limit, "".join(collected)) from None
                continue
            if item is None:
                break
            if isinstance(item, BaseException):
                raise item
            collected.append(item)
            if watching and quiet_after is not None and quiet_after(item.rstrip("\n")):
                watching = False
            if on_line:
                on_line(item.rstrip("\n"))
        proc.wait()
    finally:
        # Anything escaping the loop (a decode error, or `on_line` raising
        # because the GUI closed the pipe it writes events to) must not leave
        # the backend running. A detached bagbak keeps a frida session open on
        # the app it spawned, so the *next* dump fails with a timeout that
        # names nothing and the user has to find and kill it by hand.
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
    return proc.returncode, "".join(collected)


def _no_warning(_message: str) -> None:
    pass


@dataclass
class Narration:
    """How a dump talks: `log` events under `--json`, the console otherwise.

    The CLI makes one and hands it down, so nothing in a dump prints by itself
    and a warning still goes the one way the CLI warns (`cli._warn`, both
    channels at once). Event types stay literal at each `emit`, which is what
    lets the contract check read them (`tests/cli_ast.py`).
    """

    #: The JSON event stream (`json_output.JsonEmitter`), or None on a terminal.
    emitter: Any = None
    #: Where a terminal run prints (a rich Console), or None to stay quiet.
    console: Any = None
    warn: Callable[[str], None] = field(default=_no_warning)
    #: Whether the backends' own output is shown as it arrives.
    verbose: bool = False

    def say(self, markup: str) -> None:
        """A line for a person at a terminal; nothing under `--json`."""
        if self.emitter is None and self.console is not None:
            self.console.print(markup)

    def tool_line(self, source: str, line: str) -> None:
        """One line of a backend's own output, under `--verbose`.

        Worth having because these tools are the opaque part: a dump that has
        pulled 200 files and a dump that is wedged look identical from outside.
        """
        if not self.verbose:
            return
        if self.emitter is not None:
            self.emitter.emit("log", source=source, line=line)
        elif self.console is not None:
            self.console.print(f"[dim]{escape(line)}[/dim]")

    def decided(self, why: str) -> None:
        """Something the dump decided on the user's behalf, like switching
        backends. Always said, not only under `--verbose`: a minute of silence
        followed by a different tool's output is how automatic behavior becomes
        inexplicable behavior. `source` is `graft`, the app's
        `CLIContract.selfLogSource`, which it shows apart from the tools' lines.
        """
        if self.emitter is not None:
            self.emitter.emit("log", source="graft", line=why)
        elif self.console is not None:
            self.console.print(f"[yellow]→[/yellow] {escape(why)}")
