"""The bagbak backend: spawns the app and dumps it, extensions included.
How it differs from frida-ios-dump is said once, in `base`."""

from __future__ import annotations

import json
import os
import re
import shutil
import stat
import subprocess
import tempfile
import zipfile
from pathlib import Path, PurePosixPath

from ...child_env import child_env
from ...child_env import which as child_which
from ...ipa_inspect import repack_ipa
from .. import compat, diagnose, pull, tunnel
from ..base import (
    BAGBAK,
    BackendStatus,
    DecryptError,
    DecryptResult,
    DeviceFacts,
    Stalled,
    StillEncryptedError,
    run_streaming,
)

NAME = BAGBAK

#: The bagbak install command for a missing bagbak: 4.x, which speaks the
#: frida 16 today's setup runs (`compat`, which names it per major).
INSTALL = compat.BAGBAK_4_INSTALL

#: bagbak's argv and its transport both changed at 5.0, and the two majors need
#: *different frida majors on the device*, which is the constraint that
#: actually decides which one you can run:
#:
#:   bagbak 4.x   frida ^16   argv `-D <udid> -o <out> <bundle>`, pulls over SSH
#:                            (SSH_USERNAME/SSH_PASSWORD, default mobile:alpine)
#:   bagbak 5.x   frida ^17   argv `-D <udid> -o <dir> <bundle> main`: the main
#:                            app's binaries only, and Graft copies the rest of
#:                            the app over SSH itself (`pull`)
#:
#: frida-ios-dump's agent uses pre-17 APIs, so the phone runs a 16.x
#: frida-server, which 5.x cannot connect to ("please ensure that major
#: versions match"); 4.x is the one that works. Detected rather than assumed,
#: so a later move to frida 17 does not silently build 4.x argv for a 5.x
#: binary.
SSH_MAJOR = 4

#: 5.x's mode: the main app's binaries, decrypted, zipped with their
#: Info.plists, and nothing else. Its `all` decrypts every extension as well,
#: and on a real iPhone (iOS 16.3.1, frida-server 17) every extension died as
#: it started, ending the dump with nothing (2026-08-12, 2026-11-28). The app
#: around those binaries is copied off the device (`pull`) and its extensions,
#: still encrypted, are the result check's to strip, as for frida-ios-dump
#: (the owner's decision, 2026-11-28). `--decrypt-mode` stays `all` only: what is staged is
#: still the whole app (`cli._require_whole_app_mode`).
MAIN_APP_MODE = "main"


#: Variables that change what bagbak prints, which the failure table reads:
#: FORCE_COLOR colors it (chalk), DEBUG turns on its debug lines (lib/utils.js).
QUIET = ("FORCE_COLOR", "DEBUG")


def installed() -> str | None:
    """The bagbak executable, or None: whether this backend can run at all.

    On absolute PATH entries only (`child_env.which`): 4.x is handed the
    device's root password, so a `bagbak` in the current directory must not be
    the one that gets it.
    """
    return child_which("bagbak")


def path_folders(exe: str) -> list[Path]:
    """The folders a bagbak run needs on its PATH (`child_env`'s `path_also`):
    bagbak's own and the user's node's. bagbak is `#!/usr/bin/env node`, and in
    Graft.app a child's PATH is otherwise the app's and the system's. npm puts
    bagbak beside node only when its prefix is node's; a custom prefix puts it
    elsewhere, and node is wherever the login PATH has it (Homebrew's, nvm's),
    so env found no node: exit 127, and `major` None, so a 4.x bagbak got 5.x's
    argv.
    """
    folders = [Path(exe).parent]
    node = child_which("node")
    if node is not None and Path(node).parent not in folders:
        folders.append(Path(node).parent)
    return folders


def major(_cache: dict[str, int | None] = {}) -> int | None:  # noqa: B006 — the dict is the memo
    """bagbak's major version, or None if it can't be determined.

    Cached because it costs a Node startup (~200ms) and cannot change inside a
    run. Both majors answer `--version`; anything unparseable returns None and
    the caller falls back to the newest argv, on the grounds that a bagbak we
    can't identify is more likely to be newer than 4.x.
    """
    if "v" in _cache:
        return _cache["v"]
    _cache["v"] = None
    exe = installed()
    if exe:
        try:
            proc = subprocess.run([exe, "--version"], capture_output=True, text=True, timeout=30,
                                  env=child_env(path_also=path_folders(exe)))
            m = re.search(r"(\d+)\.\d+", (proc.stdout or "") + (proc.stderr or ""))
            if m:
                _cache["v"] = int(m.group(1))
        except (OSError, subprocess.SubprocessError):
            pass
    return _cache["v"]


def logs_in_itself(known_major: int | None = None) -> bool:
    """Whether this bagbak logs in to the device over SSH itself, with the
    password in its environment (`env`): 4.x. `known_major` is for the tests;
    None means ask the installed binary."""
    return (known_major if known_major is not None else major()) == SSH_MAJOR


def pulls_over_ssh(known_major: int | None = None) -> bool:
    """Whether a bagbak dump needs SSH to the device: every major does. 4.x logs
    in itself; for 5.x, Graft copies the app over SSH (`pull`).

    What the fallback asks after a rejected SSH login, and what the readiness
    check asks before offering bagbak to a device without SSH.
    """
    return True


def build_command(
    bundle_id: str, output_dir: Path, *, udid: str | None, major: int | None = None,
) -> list[str]:
    """The bagbak argv for whichever major is installed (`major` for the
    tests; None asks the installed binary): the argv shapes are in SSH_MAJOR's
    comment.

    `-D` pins the device rather than letting `-U` guess, with two phones on the
    wire. `-o` is a *directory*, and bagbak names the .ipa inside it: a filename
    tripped an internal assertion. 5.x's mode is always `main`
    (`MAIN_APP_MODE`); 4.x has no mode, and dumps the whole app.
    """
    cmd = ["bagbak", *(["-D", udid] if udid else []), "-o", str(output_dir)]
    if logs_in_itself(major):
        # 4.x parses with commander 5.1, which reads everything after `--` as
        # an operand: the bundle id can never pass for an option.
        return [*cmd, "--", bundle_id]
    return [*cmd, bundle_id, MAIN_APP_MODE]


def env(udid: str | None, major: int | None = None, *, bundle_id: str = "the app") -> dict[str, str]:
    """Extra environment for a bagbak run: SSH credentials, on the majors that use them.

    4.x pulls the bundle over SSH (`ssh2`) and reads `SSH_USERNAME` /
    `SSH_PASSWORD`, defaulting to **mobile:alpine**: note the user, which is not
    the `root` frida-ios-dump defaults to. It insists on both or neither, so
    they are always set together, and with no password entered it isn't run at
    all (rule `ssh-no-credential`): its own default is a password nobody gave.

    5.x dumps over Frida's own transport and ignores these entirely; setting
    them there would be harmless but misleading, so it doesn't. Its SSH is
    Graft's own copy of the app (`pull`), through `tunnel.over_ssh`.

    The password comes from the same per-device Keychain entry frida-ios-dump
    uses, so a phone whose root password was changed is set up once for both
    backends rather than once each.
    """
    if not logs_in_itself(major):
        return {}
    password = tunnel.resolve_ssh_password(udid)
    if password is None:
        raise diagnose.error("ssh-no-credential", bundle_id=bundle_id)
    return {"SSH_USERNAME": tunnel.ssh_user(), "SSH_PASSWORD": password}


#: The note for a major with no bagbak dump on a real device
#: (`compat.PROVEN`): still tried, and said plainly. `{tested}` is
#: `compat.PROVEN_SERVER`. The constant's name stays: it is used across the
#: dump package.
UNPROVEN = ("untested against frida-server {major}: it didn't dump on the device Graft "
            "was tested with. The tested setup is frida-server {tested} with frida-ios-dump")

#: The note when frida-server couldn't be checked from this Mac.
FRIDA_SERVER_UNCHECKED = ("frida-server not checked: Graft couldn't ask it from this Mac (the frida "
                          "check says why)")
#: …and when Graft's frida asked, and frida-server refused it for another major.
FRIDA_SERVER_OTHER_MAJOR = ("frida-server answered in another major than frida-ios-dump's frida, so "
                            "Graft couldn't check it further")


def bundled_frida_version() -> str | None:
    """The frida version bagbak ships with, read from its own package tree."""
    exe = installed()
    if not exe:
        return None
    root = Path(exe).resolve().parent.parent / "lib" / "node_modules" / "bagbak"
    for candidate in (root, Path(exe).resolve().parent.parent):
        pkg = candidate / "node_modules" / "frida" / "package.json"
        if pkg.is_file():
            try:
                return json.loads(pkg.read_text()).get("version")
            except (OSError, ValueError):
                return None
    return None


def status(facts: DeviceFacts) -> BackendStatus:
    """Whether bagbak can dump from this phone, from the readiness check's facts.

    `facts.frida_unchecked`: Graft couldn't ask frida-server from this Mac
    (frida-ios-dump not set up, or its frida broken), so its state is unknown,
    not bad. bagbak brings its own frida and needs none of Graft's, so a check
    Graft can't run doesn't block it: it is usable, unverified, and an
    unreachable frida-server is its own error to report when it runs. Its own
    frida must still match the best major known for the phone's frida-server.
    """
    if installed() is None:
        return BackendStatus(NAME, False, "not installed")
    if not compat.supports(facts.frida_major, NAME):
        return BackendStatus(NAME, False, f"can't dump against frida-server {facts.frida_major}")
    if not facts.frida_ok and not facts.frida_unchecked:
        return BackendStatus(NAME, False, "frida-server is not reachable")
    # Its frida against the phone's major before SSH: a major is known for
    # certain, where Graft's SSH check may only have missed a way in.
    ours = bundled_frida_version()
    ours_major = compat.major_of(ours)
    if ours_major is not None and facts.frida_major not in (None, ours_major):
        need = compat.needs(facts.frida_major, only=NAME)
        return BackendStatus(
            NAME, False,
            f"bundles frida {ours}, and the device runs frida-server "
            f"{facts.frida_major}: "
            + (f"install {need}" if need else "no bagbak Graft knows dumps against it"),
        )
    if ours_major is not None and facts.frida_major is None and ours_major == facts.frida_major_not:
        return BackendStatus(
            NAME, False,
            f"bundles frida {ours}, and the device's frida-server runs another "
            f"major: install the bagbak for it ("
            + compat.each_major(besides=ours_major, only=NAME) + ")",
        )
    four = logs_in_itself()
    if not facts.ssh_ok or (four and facts.key_only):
        # 4.x pulls the bundle over SSH with a password (`env`). Reporting it
        # usable without that enabled the Decrypt button for a dump that dies on
        # an ssh2 auth error a minute later, the exact failure the readiness
        # check exists to pre-empt.
        #
        # For 4.x, known only when the login was refused, or can't be a
        # password: it reaches sshd through frida's own channel to the phone,
        # so Graft's check through usbmux (USB only) failing doesn't rule it
        # out. 5.x's SSH is Graft's own copy, through that same usbmux, so the
        # check's answer is its answer.
        if facts.ssh_no_password:
            reason = "it needs SSH to the device, and no root password is stored for it"
        elif four and facts.key_only:
            reason = ("this bagbak pulls the app over SSH with a password, and this "
                      "device is set up for key auth (GRAFT_SSH_KEY)")
        elif four:
            reason = "this bagbak pulls the app over SSH, which Graft couldn't reach"
        else:
            reason = "Graft copies the app over SSH for bagbak 5.x, and the SSH check says why it can't"
        return BackendStatus(
            NAME, False, reason,
            certain=(not four) or facts.key_only or facts.ssh_refused or facts.ssh_no_password,
        )
    proven = compat.proven(facts.frida_major, NAME)
    if facts.frida_major_not is not None:
        note = FRIDA_SERVER_OTHER_MAJOR
    elif facts.frida_unchecked:
        note = FRIDA_SERVER_UNCHECKED
    else:
        note = _version_skew_note(ours, facts.server_version)
    if facts.frida_major is not None and not proven:
        # First: whether it has ever worked here matters more than how the
        # check got its answer.
        unproven = UNPROVEN.format(major=facts.frida_major, tested=compat.PROVEN_SERVER)
        note = f"{unproven}. {note}" if note else unproven
    return BackendStatus(NAME, True, note=note,
                         proven=proven or facts.frida_major is None)


def _version_skew_note(client: str | None, server: str | None) -> str | None:
    """A same-major, different-version pairing worth mentioning but not blocking.

    Observed once: bagbak with frida 16.7.19 against frida-server 16.6.6
    connects fine (the handshake only checks majors), pulls the bundle, spawns
    the app, and then its injected agent never reports. Whether the skew causes
    that is unproven, which is exactly why this is a note and not a `reason`.
    """
    if not client or not server or client == server:
        return None
    if client.split(".")[0] != server.split(".")[0]:
        return None
    return (
        f"bagbak bundles frida {client}, the device runs {server}. Majors match so it "
        f"connects — but if a dump hangs just after \"spawned app pid\", try matching "
        f"them exactly."
    )


def name_failure(
    bundle_id: str, returncode: int, output: str, *, stalled_after: float | None = None,
) -> DecryptError:
    """What a failed bagbak run means, from the table of known failures;
    `stalled_after` for one that went quiet and was ended (`base.Stalled`)."""
    frida = bundled_frida_version()
    return diagnose.explain(
        NAME, bundle_id, returncode, output, stalled_after=stalled_after,
        bagbak_major=major() or "?", bagbak_frida=frida or "?",
        bagbak_its_frida=f"its frida ({frida})" if frida else "its bundled frida",
        # The phone refused this bagbak's own frida, so not that major's bagbak.
        bagbak_for=compat.each_major(
            besides=compat.major_of(bundled_frida_version()), only=NAME,
        ) or "a bagbak whose frida is the device's frida-server's major",
    )


def run(
    bundle_id: str, output_dir: Path, *, udid: str | None, dry_run: bool = False,
    on_line=None,
) -> DecryptResult:
    """Dump `bundle_id` into `output_dir` with bagbak. The caller checks the
    result is decrypted (`result`); a backend's job is to produce a file."""
    exe = installed()
    if exe is None:
        raise DecryptError(
            "bagbak not found in PATH",
            hint=f"install it with: {INSTALL} (needs Node)",
        )
    output_dir.mkdir(parents=True, exist_ok=True)
    four = logs_in_itself()
    cmd = build_command(bundle_id, output_dir, udid=udid)
    if dry_run:
        return DecryptResult(ipa_path=output_dir, bundle_id=bundle_id, stdout=" ".join(cmd))

    # Before bagbak starts: with no password entered, 4.x would send its own.
    extra = env(udid, bundle_id=bundle_id)
    located = None
    payload = output_dir / "assembled" / "Payload"
    if not four:
        # The light half before bagbak (a login, a missing app, a full disk
        # are said before an app is launched); the copy itself only after
        # bagbak has shown it decrypted something. Under `output_dir`, which
        # the caller deletes on every way out.
        if on_line:
            on_line(f"finding {bundle_id} on the device over SSH")
        located = pull.locate(udid, bundle_id, payload)
    try:
        returncode, combined = run_streaming(
            # bagbak's own folder and node's on its PATH: it is
            # `#!/usr/bin/env node` (`path_folders`).
            cmd, env=child_env(extra, path_also=path_folders(exe), without=QUIET),
            on_line=on_line,
            # `cwd` is not incidental. bagbak 4.x makes a `.bagbak` scratch
            # directory *in its current working directory*, so where it runs
            # decides whether it can run at all:
            #
            #   from a shell   the CWD is the user's project, and bagbak
            #                  quietly litters a `.bagbak/` into it
            #   from the GUI   a Dock-launched app inherits `/` as its CWD,
            #                  which is not writable, so every dump died on
            #                  `ENOENT: mkdir '.bagbak'` before touching the
            #                  device, and only from the app
            #
            # The output directory (a temp dir the caller made and deletes)
            # fixes both: nothing to clean up, and nowhere unwritable to land.
            cwd=str(output_dir),
        )
    except FileNotFoundError as e:
        raise DecryptError("bagbak not found in PATH") from e
    except Stalled as stalled:
        raise name_failure(bundle_id, 0, stalled.output, stalled_after=stalled.seconds) from None

    # `.ipa` and `.zip`: bagbak's `all` mode writes a `.ipa`, but `main` mode
    # names its archive `<bundle>-<version>-main.zip`. Both are zip containers;
    # whether one is a usable app bundle is the result check's to decide.
    produced = sorted(output_dir.glob("*.ipa")) + sorted(output_dir.glob("*.zip"))
    if returncode != 0 or not produced:
        raise name_failure(bundle_id, returncode, combined)
    if located is None:
        return DecryptResult(ipa_path=produced[0], bundle_id=bundle_id, stdout=combined)
    # Before the copy, which can be gigabytes: on a real iPhone bagbak 5.x
    # handed back the installed binary, its decryption untaken, and copying
    # the whole app only to have the result check refuse it is the expensive
    # way to learn that.
    _refuse_what_is_still_encrypted(produced[0], PurePosixPath(located.path).name)
    if on_line:
        on_line(f"copying {bundle_id}'s app off the device over SSH")
    copied = pull.copy(udid, located, bundle_id, payload)
    return DecryptResult(
        ipa_path=_assemble(bundle_id, produced[0], copied, output_dir / f"{bundle_id}.ipa"),
        bundle_id=bundle_id, stdout=combined,
    )


#: A Mach-O's first four bytes: thin 32/64-bit, either byte order, and fat.
_MACHO_MAGIC = {b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf", b"\xce\xfa\xed\xfe",
                b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"}


def _refuse_what_is_still_encrypted(binaries: Path, app_name: str) -> None:
    """Raise a StillEncryptedError for any Mach-O in bagbak's zip that's still
    encrypted, named as the result check would name it (`Payload/<app>/…`)."""
    from ...ipa_inspect import check_cryptid
    from ..result import still_encrypted_hint

    left: list[str] = []
    binaries_seen = 0
    with zipfile.ZipFile(binaries) as z, tempfile.TemporaryDirectory(prefix="graft-bagbak-check-") as tmp:
        for m in z.infolist():
            if m.is_dir():
                continue
            with z.open(m) as src:
                if src.read(4) not in _MACHO_MAGIC:
                    continue
            binaries_seen += 1
            one = Path(tmp) / "binary"
            with z.open(m) as src, one.open("wb") as dst:
                shutil.copyfileobj(src, dst)
            if not check_cryptid(one).is_decrypted:
                inside = PurePosixPath(m.filename)
                left.append(str(PurePosixPath("Payload", app_name, *inside.parts[1:])))
    if not binaries_seen:
        # Only plists: nothing to lay over the app, so no reason to copy it.
        raise diagnose.error("overlay-mismatch", bundle_id=app_name, why="bagbak decrypted nothing")
    if left:
        raise StillEncryptedError(
            f"bagbak left {len(left)} of the app's own binaries encrypted: {', '.join(left[:3])}",
            hint=still_encrypted_hint(left, NAME), paths=left, extensions_only=False,
        )


#: The one folder bagbak 5.x's `main` zip holds. Its agent copies each binary,
#: named from the app's root, into `<tmp>/binaries/` and zips that folder with
#: NSFileCoordinator's "for uploading" (springboard.js, `zipFiles`), which puts
#: the folder itself at the top, as its whole-app zip puts `Payload/`.
ZIP_FOLDER = "binaries"


def _assemble(bundle_id: str, binaries: Path, app: Path, out: Path) -> Path:
    """The IPA of `app` (copied off the device) with bagbak 5.x's decrypted
    `binaries` laid over it: `out`.

    Every member is under `ZIP_FOLDER/` and must replace a regular file the
    copied app already has, keeping that file's mode (an executable stays one):
    bagbak's zip is a tool's output, read like anything else from outside. A
    member outside that folder or the app, a link, or a name the app doesn't
    have means this isn't the app as copied. Each is written beside its target
    and moved over it, so a hard link the copy holds is never written through,
    and a failed write leaves no half a binary.
    Whether what's laid over is decrypted is the result check's, on every
    binary, before anything is staged (`result.dump_and_stage`).
    """
    def mismatch(why: str) -> DecryptError:
        return diagnose.error("overlay-mismatch", bundle_id=bundle_id, why=why)

    root = app.resolve()
    with zipfile.ZipFile(binaries) as z:
        members = [m for m in z.infolist() if not m.is_dir()]
        if not members:
            raise mismatch("bagbak decrypted nothing")
        for m in members:
            whole = PurePosixPath(m.filename)
            if whole.is_absolute() or ".." in whole.parts or "\\" in m.filename:
                raise mismatch(f"{m.filename!r} is outside the app")
            if len(whole.parts) < 2 or whole.parts[0] != ZIP_FOLDER:
                raise mismatch(f"{m.filename!r} isn't in bagbak's {ZIP_FOLDER}/")
            if stat.S_ISLNK(m.external_attr >> 16):
                raise mismatch(f"{m.filename} is a link")
            name = PurePosixPath(*whole.parts[1:])
            target = app.joinpath(*name.parts)
            if target.is_symlink() or not target.is_file() or not target.resolve().is_relative_to(root):
                raise mismatch(f"the app has no file {name}")
            mode = stat.S_IMODE(target.stat().st_mode)
            beside = target.with_name(f".{target.name}.graft-overlay")
            try:
                with z.open(m) as src, beside.open("xb") as dst:
                    shutil.copyfileobj(src, dst)
                os.chmod(beside, mode)
                os.replace(beside, target)
            finally:
                beside.unlink(missing_ok=True)
    return repack_ipa(app.parent.parent, out)
