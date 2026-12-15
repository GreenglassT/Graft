"""Can this device dump an app right now, and if not, what is stopping it?

A dump has seven preconditions and every one of them used to be discovered the
same way: run it, wait, read "Timeout was reached". The device has to be
reachable, jailbroken, unlocked and awake; frida's client and server majors have
to match; the frida-ios-dump path needs OpenSSH and the right root password; and
the app has to be *foreground-active*, not merely running. Any one missing costs
around thirty seconds and tells you nothing.

This checks them up front, in about two seconds, and names the one that is in
the way. It is deliberately read-only — no spawning, no dumping — so it is safe
to run whenever a pane appears.

What it does **not** claim is worth stating. There is no cheap, honest way to
ask iOS "are you locked": frida reports no frontmost application both for a
locked phone and for one sitting on the home screen, and a passcode-set flag
answers a different question. So this reports *what is on screen*, which is the
thing that actually decides whether a dump can run, and the advice for an empty
answer covers both cases. Better one true line than two, one of which is a
guess.
"""

from __future__ import annotations

import re
import shlex
import socket
from dataclasses import dataclass, field
from typing import NamedTuple

from .dump import backends, compat, diagnose, frida_client, frida_venv, tunnel
from .dump.backends import bagbak, frida_ios_dump
from .dump.base import BackendStatus, DecryptError, DeviceFacts


@dataclass
class Check:
    """One precondition, and what to do about it when it fails."""

    key: str
    label: str
    ok: bool
    detail: str
    #: What the user should do. None when `ok`, since there is nothing to fix.
    fix: str | None = None
    #: Whether failing this stops *every* dump, or only one route to one.
    #:
    #: "App on screen" is the reason this exists. Both backends can launch the
    #: app themselves — frida-ios-dump spawns when there is no pid, bagbak
    #: spawns unconditionally — so a foreground app is not required to dump at
    #: all. What it buys is quality: a spawned app's main binary is often still
    #: encrypted, because the kernel decrypts pages as they execute and a
    #: freshly launched app has not run enough. Rendering that as a hard
    #: failure told people the feature was broken when it was merely going to
    #: be less reliable.
    blocking: bool = True
    #: Which failure this is, as a stable word, for a check whose failures
    #: need different responses — today only `ssh` (the `SSH_*` values
    #: below). None when `ok`, and for every other check.
    reason: str | None = None
    #: The fix in a few words, for `Readiness.summary`, when `fix` is too long
    #: for one line (a setup command, say). Not in the event: `fix` is.
    short_fix: str | None = None
    #: The fix as the CLI's own output says it, when Terminal needs a command
    #: where the app has a button. Not in the event: the app shows `fix`,
    #: which names no flag.
    cli_fix: str | None = None
    #: A line for Terminal's report only, for whoever is debugging: a tool's
    #: own words, which `detail` says in Graft's. Not in the event.
    debug: str | None = None


#: At most this long, `Readiness.summary`: one line of the app's card.
SUMMARY_MAX = 150


def _card_line(what: str, fix: str | None) -> str:
    """`what` and its fix as one line of at most SUMMARY_MAX characters: the
    fix kept whole, `what` shortened to make room."""
    what, fix = " ".join(what.split()), " ".join((fix or "").split())
    if fix:
        room = SUMMARY_MAX - len(fix) - len(" — ")
        if len(what) > room:
            what = what[: max(room - 1, 0)].rstrip() + "…"
        line = f"{what} — {fix}"
    else:
        line = what
    if len(line) > SUMMARY_MAX:
        line = line[: SUMMARY_MAX - 1].rstrip() + "…"
    # Not capitalized: details often open with a tool's name (frida-server).
    return line


#: Why the `ssh` check failed, reported as its `reason`. The Mac app's decrypt
#: card collapses to "needs a jailbroken device" on `SSH_NO_SERVER` alone: the
#: others are fixable from here on a phone that *is* jailbroken (store the
#: right root password; put the key in root's authorized_keys), and hiding the
#: checks hid the fix. Pinned against `CLIContract.DecryptCheck.SSHReason` by
#: tests/test_decrypt_check_keys.py.
#:
#: There was a fifth, `no_iproxy`, while every read of port 22 went through
#: Homebrew's iproxy. It goes through pymobiledevice3's usbmux now (`tunnel`),
#: which Graft carries, so nothing on this Mac can be missing.
SSH_NO_SERVER = "no_server"
#: OpenSSH answered and refused the stored root password.
SSH_LOGIN_REJECTED = "login_rejected"
#: `SSH_LOGIN_REJECTED`'s short fix, the card's summary line, which the app
#: shows with Set root password… right under it: what to do, with no command
#: to type. How to do it from Terminal is the long fix's to say (`_check_ssh`),
#: and `--decrypt-check` prints that one too.
LOGIN_REJECTED_SHORT_FIX = "set the root password again"

#: The SSH check's fixes as the app shows them, with the button that does it
#: and no command, and as the CLI's own output says them (`Check.cli_fix`).
#: The Decrypt card and the setup sheet show `fix` as it is, and a flag means
#: nothing on a page with a button.
NO_PASSWORD_FIX = (
    "set the device's root password with Set root password…, or set GRAFT_SSH_KEY to a "
    "key file. Graft never tries a password you didn't enter"
)
NO_PASSWORD_CLI_FIX = (
    "set the device's root password with `graft --set-ssh-password` (or Set root password… "
    "on the device's page in Graft), or set GRAFT_SSH_KEY to a key file. Graft never tries "
    "a password you didn't enter"
)
LOGIN_REJECTED_FIX = (
    "set the device's root password again with Set root password… in Dump an app on the "
    "device's page"
)
#: The frida check's detail when frida-server doesn't answer, said plainly.
#: frida's own words for it are its fallback, "this feature requires an iOS
#: Developer Disk Image to be mounted; …", which reads as another problem and,
#: cut to the card's line, as half of one (2026-11-29). They go to Terminal's
#: report only (`Check.debug`).
FRIDA_SERVER_DOWN = "frida-server isn't running on the device"
#: Its fix in a few words, for the card's line; the whole one is
#: `diagnose.FRIDA_SERVER_DOWN_FIX`, which the row shows.
FRIDA_SERVER_DOWN_SHORT_FIX = (
    "re-jailbreak the device if it restarted, else restart frida-server with a userspace reboot"
)

LOGIN_REJECTED_CLI_FIX = (
    "set the device's root password again: `graft --set-ssh-password` (or GRAFT_SSH_PASS), or "
    "Set root password… in Dump an app on the device's page in Graft"
)

#: `SSH_NO_SERVER`'s fix, plain enough for the app, where "pass --device"
#: means nothing: the step for a jailbroken device, and for one whose OpenSSH
#: has stopped. That the device may have no jailbreak at all is the short
#: fix's to say (`check`).
NO_SERVER_FIX = (
    "Install OpenSSH from Sileo or Zebra on the jailbroken device, then check again. "
    "If it's installed, it has stopped: respring the device"
)
#: OpenSSH answered and refused the key `GRAFT_SSH_KEY` names. Its own word,
#: not `SSH_LOGIN_REJECTED`: a key login has no password to set, so the app
#: offers Set root password… for a refused password only.
SSH_KEY_REJECTED = "key_rejected"
#: OpenSSH answered, and no root password was entered for the device, nor a
#: key set: Graft doesn't log in with a password nobody gave it.
SSH_NO_PASSWORD = "no_password"


@dataclass
class Readiness:
    device: str | None
    device_name: str | None
    checks: list[Check] = field(default_factory=list)
    backends: list[BackendStatus] = field(default_factory=list)
    #: The app on screen, or None. `(bundle_id, name)`.
    frontmost: tuple[str, str] | None = None
    #: The phone's frida-server major, or None when it couldn't be read
    #: (`frida_client.server_major`). Picks the backend (`compat`).
    frida_server_major: int | None = None
    #: rootless or rootful: from frida-server's own path (`jailbreak_type_of`)
    #: when frida can name it, else over the SSH login Graft already makes
    #: (`frida_client.ssh_read`, the stored password or the key, never a
    #: default); None when neither could say.
    jailbreak_type: str | None = None
    #: The steps to the proven frida-server (`compat.frida_server_setup`), when
    #: its jailbreak type picks the deb and the device is known not to run it
    #: (see the end of `check`); else None.
    frida_server_setup: compat.FridaServerSetup | None = None

    @property
    def ready(self) -> bool:
        """Whether the *app on screen* can be dumped right now.

        This is the frontmost button's precondition specifically, not the
        feature's: see `can_dump_from_list`.
        """
        return self.can_dump_from_list and self.frontmost is not None

    @property
    def can_dump_from_list(self) -> bool:
        """Whether any app could be dumped, foreground or not.

        True whenever a backend can run, because both of them launch the app
        themselves. The frontmost route is the *reliable* one, not the only one.
        """
        return any(b.usable for b in self.backends)

    @property
    def usable_backends(self) -> list[str]:
        """The backends that can run, best first (`backends.ordered`): what a
        dump opens with and may fall back to (`flow.plan`)."""
        return backends.ordered(
            [b.name for b in self.backends if b.usable], frida_major=self.frida_server_major,
        )

    @property
    def recommended_backend(self) -> str | None:
        """The backend a dump opens with, so the card names the one that runs."""
        usable = self.usable_backends
        return usable[0] if usable else None

    @property
    def blockers(self) -> list[Check]:
        return [c for c in self.checks if not c.ok]

    @property
    def summary(self) -> str:
        """One line for the app's card (at most SUMMARY_MAX characters):
        "Ready", or what's in the way and a short fix.

        "Ready" whenever a backend can run (`can_dump_from_list`): an empty
        screen is no obstacle, since the dump launches the app itself.
        Otherwise the first check that blocks, in the order they are listed,
        with its short fix; and when those passed yet no backend can run, the
        reason of the backend the table ranks first for the phone. Not "App on
        screen": it blocks only *because* no backend can run, and the backend's
        reason is why. The full fixes stay in `checks`.
        """
        if self.can_dump_from_list:
            first = next((b for b in self.backends if b.name == self.recommended_backend), None)
            if first is not None and not first.proven:
                # Usable, so a dump tries it; but no device has shown it works,
                # and "Ready" would promise what it may not do.
                return _card_line(
                    f"Ready to try with {first.name}",
                    f"untested against frida-server {self.frida_server_major}",
                )
            return "Ready"
        for c in self.checks:
            if not c.ok and c.blocking and c.key != "foreground":
                # The row is "frida: not reachable: …", the label naming the tool;
                # said alone on the card, the line names it itself.
                what = f"frida-server is {c.detail}" if c.key == "frida" and c.detail.startswith("not reachable") else c.detail
                return _card_line(what, c.short_fix or c.fix)
        ranked = backends.ordered([b.name for b in self.backends], frida_major=self.frida_server_major)
        for b in sorted(self.backends, key=lambda b: ranked.index(b.name) if b.name in ranked else len(ranked)):
            if not b.usable:
                # The row says "<name>: <reason>", so the reason leaves its name out;
                # said alone on the card, the name goes back in front.
                said = b.reason if not b.reason or b.reason.startswith(b.name) else f"{b.name}: {b.reason}"
                return _card_line("No dump tool can run here", said)
        return "No dump tool can run here"


#: A failed frida check about *this* Mac (a missing module, a version skew)
#: rather than the phone, read from the check's detail line, which carries
#: frida's error. Such a failure must never be read as "no jailbreak", and
#: bagbak, which brings its own frida, isn't blocked by it. A word list, seen on
#: one phone: a phone-side error that happens to say "version" reads as this
#: Mac's.
_ON_THIS_MAC = re.compile(r"version|install|module|import", re.I)


@dataclass(frozen=True)
class FridaCheck:
    """What asking the phone's frida-server found (`_check_frida`)."""

    ok: bool
    detail: str
    #: This Mac's fix, for a failure that is this Mac's (frida-ios-dump not set
    #: up, or its frida broken): never "restart the jailbreak".
    fix: str | None = None
    #: frida-server's own version, read over SSH, when frida answered.
    server_version: str | None = None
    #: The jailbreak type, read in that same SSH login (`frida_client.ssh_read`).
    jailbreak_type: str | None = None
    #: Graft's frida's version, when frida-server refused it for another major.
    refused_ours: str | None = None
    #: The failure is this Mac's, so frida-server's state is unknown, not bad.
    this_mac: bool = False
    #: frida's own words, for a failure `detail` says in Graft's: what `check`
    #: reads the cause from, and Terminal's report shows (`Check.debug`).
    said: str | None = None


#: The Decrypt card's button whose sheet lists the steps to the proven
#: frida-server (`CLIContract.DecryptLabel.setUp`).
SET_UP_LABEL = "Set up…"


def _other_major_fix(
    major: int | None, refused: int | None, *, brief: bool = False, steps: bool = False,
    cli: bool = False,
) -> str:
    """What dumps against the phone's frida-server major, from the table, when
    Graft's frida (major `refused`) was refused for another one. `brief`, for
    the summary: the names alone.

    A major no backend has dumped against on a real device (`compat.PROVEN`;
    17, today) is told the proven frida-server first, and the table's backend
    as unproven: "dump it with bagbak 5.x" sent the person down the path that
    had failed, right under the steps to 16.6.6. `steps`: Graft has those
    steps for this device (`compat.frida_server_setup`), which the app lists
    under Set up… and Terminal's `--decrypt-check` prints below its checks
    (`cli`). The brief one names neither: it is the card's line, with Set up…
    right under it, and Terminal prints that line too."""
    pip = shlex.quote(str(frida_venv.pip()))
    if major is not None:
        need = compat.needs(major, pip=pip, brief=brief)
        if need is None:
            return f"the device runs frida-server {major}, which no backend Graft knows dumps against"
        if not any(compat.proven(major, b) for b in compat.order_for(major)):
            where = ("" if brief or not steps
                     else " with the steps below" if cli else f" with {SET_UP_LABEL}")
            if brief:
                return f"install frida-server {compat.PROVEN_SERVER}, or try {need} (untested)"
            return (f"This device runs frida-server {major}. Graft is tested with {compat.PROVEN_SERVER}: "
                    f"install it{where}, or try {need} (untested).")
        return f"the device runs frida-server {major}: " + (f"install {need}" if brief else f"dump it with {need}")
    each = compat.each_major(besides=refused, pip=pip, brief=brief)
    if brief:
        return f"install {each}" if each else "its frida-server's version couldn't be read"
    return (f"Graft couldn't read the device's frida-server version, only that it isn't "
            f"frida {refused} like Graft's: {each}")


def check(udid: str | None = None, device_name: str | None = None) -> Readiness:
    """Probe everything a dump needs, without starting one."""
    r = Readiness(device=udid, device_name=device_name)

    frida = _check_frida(udid)
    frida_ok, frida_detail = frida.ok, frida.detail
    # Over SSH when frida couldn't ask: a frida-server of another major than
    # Graft's frida is exactly the one worth naming. One login, read once:
    # `_check_frida` made it when frida answered.
    over_ssh = (frida_client.SSHRead(frida.server_version, frida.jailbreak_type) if frida_ok
                else frida_client.ssh_read(udid))
    server_version = over_ssh.server_version
    r.frida_server_major = frida_client.server_major(udid, server_version, reached=frida_ok)
    refused = compat.major_of(frida.refused_ours)
    # frida's own words decide the cause, where it said any.
    frida_said = frida.said or frida_detail
    on_this_mac = not frida_ok and (frida.this_mac or bool(_ON_THIS_MAC.search(frida_said)))
    # frida-server's own path first, with no login; when frida can't name it
    # (frida-server 17, or none: the cases that need the steps, the owner's
    # decision, 2026-11-28), the SSH login above. With nothing entered that
    # login wasn't tried, so the type is None and no deb is picked.
    r.jailbreak_type = (
        (jailbreak_type_of(frida_client.server_path(udid)) if frida_ok else None)
        or over_ssh.jailbreak_type
    )
    # The steps install the proven frida-server, so they're offered only on a
    # device known not to run it: its version, when that was read, decides;
    # unknown, only a frida-server that didn't answer at all (none, or
    # stopped). Never when frida answered and only the exact version is
    # unknown (no password stored, say): that device may run it already.
    # Before the frida check's fix, which names them when there are some.
    silent = not frida_ok and not on_this_mac and refused is None
    if (server_version != compat.PROVEN_SERVER) if server_version is not None else silent:
        r.frida_server_setup = compat.frida_server_setup(r.jailbreak_type, udid)
    steps = r.frida_server_setup is not None
    frida_fix = frida_short = frida_cli_fix = None
    if refused is not None:
        mismatch = diagnose.rule("frida-major-mismatch").hint
        frida_fix = mismatch.format(remedy=_other_major_fix(r.frida_server_major, refused, steps=steps))
        frida_short = _other_major_fix(r.frida_server_major, refused, brief=True, steps=steps)
        # Terminal's says where its own report puts the steps.
        frida_cli_fix = mismatch.format(
            remedy=_other_major_fix(r.frida_server_major, refused, steps=steps, cli=True))
        if frida_cli_fix == frida_fix:
            frida_cli_fix = None
    elif on_this_mac:
        frida_fix = frida.fix
        frida_short = "fix frida-ios-dump on this Mac (the frida check says how)"
    elif not frida_ok:
        # A device that no longer trusts this Mac fails here too, before any
        # frida-server is reached, and restarting the jailbreak can't fix it.
        trust = diagnose.rule("device-not-trusted")
        if trust.pattern.search(frida_said):
            frida_fix = trust.hint
        else:
            frida_fix = diagnose.rule("frida-server-unreachable").hint
            frida_short = FRIDA_SERVER_DOWN_SHORT_FIX

    ssh_ok, ssh_detail, ssh_fix, ssh_reason = _check_ssh(udid)
    # A key authenticates the dump, not bagbak: see `_check_ssh`.
    key_only = bool(tunnel.ssh_key())
    # Nothing answered on port 22, which is what an *un-jailbroken* phone
    # looks like — and `_check_ssh` cannot tell, because on its own "no
    # banner" is equally a stopped or missing OpenSSH. Its fix is the step for
    # a jailbroken device (`NO_SERVER_FIX`), which on a stock phone is a fix
    # for a problem it does not have and cannot acquire: that hint once sent a
    # whole session chasing SSH on an iOS 26 phone with no jailbreak available
    # for it. So the short fix, the card's summary line, names both, and the
    # app collapses the card to "needs a jailbroken device" on this reason.
    #
    # A rejected login is a jailbroken phone with the wrong stored password,
    # and keeps `_check_ssh`'s own fix, which is the one that works.
    ssh_short = {
        SSH_NO_SERVER: "this device has no jailbreak, or OpenSSH has stopped on it",
        SSH_LOGIN_REJECTED: LOGIN_REJECTED_SHORT_FIX,
        # A refused key has no password to store: name the key.
        SSH_KEY_REJECTED: "check the key GRAFT_SSH_KEY names is in root's authorized_keys",
        SSH_NO_PASSWORD: "no root password is stored: set it, or add a key",
    }.get(ssh_reason)
    if ssh_reason == SSH_NO_SERVER:
        # Both possibilities, in the short fix, because nothing here can tell
        # them apart and an earlier wording picked the wrong one by default.
        #
        # It cannot be settled by asking frida either, which an earlier version
        # of this branch tried. **frida reachability is not a jailbreak test on
        # iOS 17+.** Measured on two phones: a jailbroken one on iOS 16
        # enumerated 113 applications, and a *stock* one on iOS 26 enumerated
        # 105 — frida reaches the latter over RemoteXPC with no frida-server
        # involved at all. So `frida_ok` is true
        # on phones that can never dump, and gating this sentence on it left it
        # unreachable for exactly the modern devices that most need it.
        if not frida_ok and not on_this_mac:
            frida_fix, frida_short = ssh_fix, ssh_short

    r.checks.append(Check(
        key="frida",
        # Named for what it measures. It was "Jailbreak (frida-server)", which
        # it is not: see the note in `check` — frida answers on stock iOS 17+
        # devices too, so a green line here says the phone is reachable, not
        # that it can be dumped. SSH below is the line that gates every backend.
        label="frida",
        ok=frida_ok,
        detail=frida_detail,
        fix=frida_fix,
        short_fix=frida_short,
        cli_fix=frida_cli_fix,
        debug=f"frida said: {frida.said}" if frida.said else None,
    ))
    r.checks.append(Check(
        key="ssh", label="SSH login", ok=ssh_ok, detail=ssh_detail, fix=ssh_fix,
        reason=ssh_reason, short_fix=ssh_short,
        cli_fix={SSH_NO_PASSWORD: NO_PASSWORD_CLI_FIX,
                 SSH_LOGIN_REJECTED: LOGIN_REJECTED_CLI_FIX}.get(ssh_reason),
    ))

    front = _frontmost(udid) if frida_ok else None
    r.frontmost = front
    r.backends = _backends(frida_ok, ssh_ok, server_version, key_only=key_only,
                           frida_unchecked=on_this_mac,
                           frida_major=r.frida_server_major, frida_major_not=refused,
                           ssh_refused=ssh_reason in (SSH_LOGIN_REJECTED, SSH_KEY_REJECTED),
                           ssh_no_password=ssh_reason == SSH_NO_PASSWORD)
    # Read through frida, so without it the screen is unknown, not empty.
    screen = "nothing on screen" if frida_ok else "can't be read without frida (see the frida check)"
    r.checks.append(Check(
        key="foreground",
        label="App on screen",
        ok=front is not None,
        detail=f"{front[1]} ({front[0]})" if front else screen,
        # Not blocking while a backend is available: the dump launches the app
        # itself, so an empty screen costs nothing but the ability to say
        # "whatever is in front of me". Saying otherwise reads as "decryption is
        # broken" when the truth is "name the app instead".
        blocking=not any(b.usable for b in r.backends),
        # The app shows it as it is, so no flag: what the CLI's
        # `--decrypt-frontmost` would pick is its own output's to say.
        fix=None if front else (
            "nothing to fix: Graft opens the app itself when you dump it"
            if r.can_dump_from_list else
            "unlock the device and open the app you want to decrypt"
        ),
    ))
    return r


#: Why `probe` couldn't ask, as its `reason`: there was no connection to the
#: device's port 22 through usbmux (usbmuxd didn't answer, or no device, or
#: more than one, answers to the UDID over USB). Once also `no_iproxy`, while
#: the connection went through Homebrew's iproxy.
PROBE_NO_TUNNEL = "no_tunnel"


class Probe(NamedTuple):
    """What `probe` found on the device's port 22."""

    #: The SSH server's identification line, which starts `SSH-`, or None.
    ssh_banner: str | None
    #: True: an SSH server answered. False: the device was reached and none
    #: did, which a stock iPhone or iPad looks like. None: Graft couldn't ask.
    jailbroken: bool | None
    #: Why Graft couldn't ask (`PROBE_*`), or None when it could.
    reason: str | None = None


def probe(udid: str | None) -> Probe:
    """Whether an SSH server answers on port 22 through usbmux, read only,
    with no login. A stock iPhone or iPad has none. frida answering isn't
    used: stock iOS 17+ devices answer it too.

    "Couldn't ask" is its own answer: no connection to the device says
    nothing about it, and read as "not jailbroken" it hid the card from a
    jailbroken one. A device that *refused* port 22 did answer, though: nothing
    listens there, which is what a stock one says (and what iproxy, which
    accepted locally and then closed, read as silence, as this does)."""
    try:
        sock = tunnel.connect(udid)
    except tunnel.PortRefused:
        return Probe(None, False)
    except tunnel.NoTunnel:
        return Probe(None, None, PROBE_NO_TUNNEL)
    with sock:
        read = _read_banner(sock)
    banner = read if read and read.startswith("SSH-") else None
    return Probe(banner, banner is not None)


def jailbreak_type_of(path: str | None) -> str | None:
    """rootless or rootful, from frida-server's own path, or None."""
    if not path:
        return None
    if path.startswith("/var/jb/") or ("/private/preboot/" in path and "/procursus/" in path):
        return "rootless"
    if path in ("/usr/sbin/frida-server", "/usr/bin/frida-server"):
        return "rootful"
    return None


def _check_frida(udid: str | None) -> FridaCheck:
    """Whether frida-server answers, and what version it is.

    Enumerating *processes* rather than applications on purpose: frida can list
    applications on a stock device over lockdown with no jailbreak at all, so
    that would pass on a phone that cannot dump anything.
    """
    try:
        frida = frida_client.import_frida("check the jailbreak")
    except DecryptError as e:
        # A missing or skewed `frida` module is *our* problem, not the phone's:
        # never "restart the jailbreak" about a healthy device. The message
        # alone: the hint is the fix, shown on its own line.
        return FridaCheck(False, e.message, fix=e.hint, this_mac=True)
    try:
        device = frida_client.frida_device(frida, udid)
        count = len(device.enumerate_processes())
    except frida_client.FridaNotImportable as e:
        err = frida_client.frida_not_importable(e, "check the jailbreak")
        return FridaCheck(False, err.message, fix=err.hint, this_mac=True)
    except frida_client.ProbeFailed as e:
        # Graft's own question failed (frida-ios-dump's Python didn't run or
        # answer): this Mac's, and bagbak, with its own frida, may still dump.
        return FridaCheck(
            False, f"Graft couldn't ask frida here: {e}", this_mac=True,
            fix="the device may be fine: check frida-ios-dump's Python runs "
            f"(`{shlex.quote(str(frida.python))} -c 'import frida'`), or set frida-ios-dump up "
            f"again: {frida_venv.setup_hint()}",
        )
    except Exception as e:
        text = str(e)
        rule = diagnose.match(diagnose.FRIDA_QUESTIONS, text)
        if rule is not None and rule.key == "frida-major-mismatch":
            # Not "restart the jailbreak": the phone is fine, and the two ends
            # are different majors. Ours is frida-ios-dump's virtualenv's; what
            # to install comes from the table, for the phone's major (`check`).
            ours = getattr(frida, "__version__", "unknown")
            return FridaCheck(False, rule.message.format(ours=ours), refused_ours=ours)
        if rule is not None and rule.key == "device-not-trusted":
            # Before any frida-server is reached: it may well be running.
            return FridaCheck(False, rule.message, said=text)
        if _ON_THIS_MAC.search(text):
            # Read as this Mac's failure (`check`), and frida's words are all
            # that says which.
            return FridaCheck(False, f"not reachable: {text[:90]}", said=text)
        return FridaCheck(False, FRIDA_SERVER_DOWN, said=text)
    over_ssh = frida_client.ssh_read(udid)
    return FridaCheck(True, f"reachable, {count} processes",
                      server_version=over_ssh.server_version, jailbreak_type=over_ssh.jailbreak_type)


def _check_ssh(udid: str | None) -> tuple[bool, str, str | None, str | None]:
    """Whether the device answers SSH, and whether our credential is accepted.

    Returns `(ok, detail, fix, reason)`; `reason` is one of the `SSH_*` words
    for a failure, None otherwise.

    Four distinguishable outcomes, because they need four different responses
    and collapsing any two of them produces a message that sends people the
    wrong way:

        no banner            OpenSSH is not running on the phone, or the
                             phone couldn't be reached through usbmux
        banner, auth failed  it is running and the password is wrong
                             (`SSH_LOGIN_REJECTED`), or the key (`SSH_KEY_REJECTED`)
        banner, auth OK      nothing to do

    The banner is read over a raw socket rather than with a library, so this
    stage has no dependencies at all. Authentication needs `paramiko`, which
    the CLI does *not* ship — it lives in frida-ios-dump's own virtualenv — and
    when it is missing this says so instead of guessing. The first version of
    this function swallowed that ImportError and reported "no SSH server
    answered", which was a flat lie about a phone whose SSH was fine, and
    exactly the sort of error this whole check exists to abolish.
    """
    banner = _ssh_banner(udid)
    if banner is None:
        # Not necessarily "never installed": silence here means nothing on
        # the phone answered on port 22 (or the phone refused it) — which
        # covers a missing OpenSSH *and* one that was running an
        # hour ago and has since stopped. Both were being told to install
        # software they already had, so the advice names both.
        return False, "no SSH server answered on the device", NO_SERVER_FIX, SSH_NO_SERVER

    if tunnel.ssh_key():
        # Answered for the *frida-ios-dump* route, which takes `-K`. bagbak has
        # no key support at all — `bagbak.env` sends SSH_PASSWORD and nothing
        # else — so `_backends` is told separately (`key_only`) rather than
        # reading this as "SSH works for everyone". Reporting bagbak usable here
        # reopened exactly the auth failure the guard below it was added to
        # pre-empt.
        # The frida-ios-dump backend prefers a key over the password, so a phone
        # configured that way authenticates fine while a password attempt fails.
        # Reporting that as "the login was rejected" greys out the only backend
        # that reliably decrypts the main binary, and advises storing a password
        # the user deliberately does not use.
        auth = tunnel.over_ssh(udid, lambda _client: True, key=tunnel.ssh_key(), failed=False)
        if auth is True:
            return True, f"{banner}, authenticated as root with the key (GRAFT_SSH_KEY)", None, None
        if auth is False:
            return False, f"{banner}, but the key was refused", (
                "check GRAFT_SSH_KEY names the key whose public half is in root's "
                "authorized_keys on the device"
            ), SSH_KEY_REJECTED
        # Couldn't ask (no paramiko, no tunnel): reachable, unverified, as
        # with a password below. Not a failure.
        return True, f"{banner} — key auth configured (GRAFT_SSH_KEY), not verified here", None, None

    if tunnel.resolve_ssh_password(udid) is None:
        return False, f"{banner}, but no root password is stored for it", NO_PASSWORD_FIX, SSH_NO_PASSWORD

    auth = _ssh_auth(udid)
    if auth is None:
        # Reachable, unverified. Not a failure: the dump may well work, and
        # calling it one would send the user to fix something that isn't broken.
        return True, f"{banner} — password not verified here", None, None
    if auth is True:
        return True, f"{banner}, authenticated as root", None, None
    return False, f"{banner}, but the login was rejected", LOGIN_REJECTED_FIX, SSH_LOGIN_REJECTED


def _ssh_banner(udid: str | None) -> str | None:
    """The SSH server's identification string, or None if nothing answers.

    A raw read of the usbmux connection, so "is SSH up" needs no library. The
    banner, which only the device's sshd can send, is the test.
    """
    return tunnel.with_tunnel(udid, _read_banner)


def _read_banner(sock: socket.socket) -> str | None:
    """The first line the device sent on `sock`, or None for none."""
    try:
        sock.settimeout(tunnel.PROBE_TIMEOUT)
        data = sock.recv(255)
    except OSError:
        return None
    text = data.decode(errors="replace").strip()
    return text.splitlines()[0] if text else None


def _ssh_auth(udid: str | None) -> bool | None:
    """True/False if we could test the login, None if we could not.

    None is a real answer here, not an error swallowed: see `_check_ssh`.
    """
    return tunnel.over_ssh(udid, lambda _client: True, failed=False)


def _frontmost(udid: str | None) -> tuple[str, str] | None:
    """The app on screen as `(bundle_id, display name)`, or None."""
    try:
        bundle = frida_client.frontmost_app(udid)
    except Exception:
        return None
    if not bundle:
        return None
    try:
        frida = frida_client.import_frida("read the foreground app")
        device = frida_client.frida_device(frida, udid)
        for app in device.enumerate_applications():
            if app.identifier == bundle:
                return bundle, app.name
    except Exception:
        pass
    return bundle, bundle


def _backends(
    frida_ok: bool, ssh_ok: bool, server_version: str | None, *, key_only: bool = False,
    frida_unchecked: bool = False, frida_major: int | None = None,
    frida_major_not: int | None = None, ssh_refused: bool = False, ssh_no_password: bool = False,
) -> list[BackendStatus]:
    """Which backends could run, given what the checks found: each backend's
    own answer (`status`) to the same facts, gathered once here."""
    facts = DeviceFacts(
        frida_ok=frida_ok, frida_unchecked=frida_unchecked, ssh_ok=ssh_ok,
        key_only=key_only, server_version=server_version, frida_major=frida_major,
        frida_major_not=frida_major_not, ssh_refused=ssh_refused,
        ssh_no_password=ssh_no_password,
    )
    return [frida_ios_dump.status(facts), bagbak.status(facts)]
