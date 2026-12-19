"""Config loader and validation.

Reads ~/.config/graft/config.yaml (XDG-compliant) into typed dataclasses.
"""

from __future__ import annotations

import contextlib
import fcntl
import functools
import os
import re
import shlex
import tempfile
import textwrap
import threading
import time
from collections.abc import Callable, Collection, Iterator
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Literal, TypeVar

import yaml

from . import app_icons, app_options, child_env, data_dirs, mobileprovision, storefronts
from .errors import ConfigError, FreeAccountRequiredError, PaidAccountRequiredError

T = TypeVar("T")


def _atomic_write_yaml(path: Path, raw: Any) -> None:
    """Serialize ``raw`` to YAML and replace ``path`` atomically.

    config.yaml holds every app entry, every repo, and the signing/cert
    configuration, and nothing backs it up. ``path.write_text()`` truncates
    the file and *then* writes, so anything that interrupts the write — a
    crash, a SIGKILL'd GUI, power loss — can leave an empty or half-written
    config that no longer parses. Serializing first (so a dump failure never
    touches the file), writing to a sibling temp file, fsync'ing it, and then
    ``os.replace()``-ing onto the target means a reader always sees either the
    complete old file or the complete new one. ``os.replace`` is atomic within
    a filesystem, which the sibling temp file guarantees.

    The temp file inherits the target's permissions when the target already
    exists; a brand-new config keeps mkstemp's owner-only mode.
    """
    _atomic_write_text(path, yaml.safe_dump(raw, sort_keys=False))


def _atomic_write_text(path: Path, text: str) -> None:
    """The write half of `_atomic_write_yaml`, for text already serialized —
    the starter config, whose commented example `yaml.safe_dump` cannot
    produce.

    Resolved first, so a symlinked config.yaml (a dotfiles repo, say) is
    rewritten where it really lives: `os.replace` onto the link itself would
    swap the link for a regular file and quietly fork the config away from the
    one the user edits. The temp file goes beside the real target too, which
    is what keeps the replace on one filesystem.

    UTF-8 and newline-exact, so a config's own non-ASCII text and line endings
    come back as they went in rather than as the locale decides.
    """
    path = Path(os.path.realpath(path))
    directory = path.parent
    directory.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=directory)
    tmp = Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        try:
            os.chmod(tmp, path.stat().st_mode & 0o7777)
        except OSError:
            pass  # target doesn't exist yet (or chmod unsupported) — keep 0600
        os.replace(tmp, path)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise
    try:
        dir_fd = os.open(directory, os.O_RDONLY)
    except OSError:
        return  # can't fsync the directory; the replace itself is still atomic
    try:
        os.fsync(dir_fd)
    except OSError:
        pass
    finally:
        os.close(dir_fd)


def _sweep_stale_temps(path: Path) -> list[Path]:
    """Remove the temp files `_atomic_write_text` left beside `path` (its
    real file, as it writes them) when a SIGKILL, a crash or a power cut cut
    a write short: `.<name>.<mkstemp random>.tmp`, a day old
    (`data_dirs.STALE_PARTIAL_SECONDS`), so another process's write in
    progress is never touched. Never raises; returns what it removed."""
    real = Path(os.path.realpath(path))
    name = re.compile(rf"\.{re.escape(real.name)}\.[a-z0-9_]{{8}}\.tmp")
    cutoff = time.time() - data_dirs.STALE_PARTIAL_SECONDS
    removed: list[Path] = []
    try:
        entries = list(os.scandir(real.parent))
    except OSError:
        return removed
    for entry in entries:
        try:
            if (name.fullmatch(entry.name) and entry.is_file(follow_symlinks=False)
                    and entry.stat(follow_symlinks=False).st_mtime < cutoff):
                os.unlink(entry.path)
                removed.append(Path(entry.path))
        except OSError:
            continue
    return removed


# Which config locks this thread already holds, by lock-file path. `flock` is
# per open file description, so taking the same lock again through a second
# `open` in one process would wait on itself forever.
_locks_held = threading.local()


def _lock_file(path: Path) -> Path:
    """The sidecar lock for `path`: beside the real file, so two symlinks to
    one config share one lock."""
    real = Path(os.path.realpath(path))
    return real.with_name(f"{real.name}.lock")


def _config_lock_held(path: Path) -> bool:
    return str(_lock_file(path)) in getattr(_locks_held, "paths", set())


@contextlib.contextmanager
def _config_lock(path: Path) -> Iterator[None]:
    """Hold an exclusive `flock` on `config.yaml.lock` for a read-modify-write.

    Every mutator in this module takes it around the whole of its read,
    change and write, so two of them — the GUI's `--set-app-options` racing an
    `--add-app`, say — cannot each read the same file and have the second
    write erase the first's change. Advisory, so it binds only code that asks.

    A sidecar rather than the config itself, because every write *replaces*
    config.yaml with a new inode and a lock on the old one would guard
    nothing. Re-entrant within a thread.

    Proceeds unlocked when locking is impossible rather than refusing the
    edit: the lock file cannot be created (a read-only directory — nothing
    can write the config there either), or the filesystem does not do `flock`
    (NFS without a lock daemon: ENOTSUP, ENOLCK).

    Never waits forever. A holder that is stuck — SIGSTOP'd, wedged — would
    otherwise hang every caller behind it, the GUI's panes included, so the
    wait is non-blocking attempts for `_LOCK_TIMEOUT` seconds and then a
    ConfigError that names the lock and who is likely holding it.
    """
    lock = _lock_file(path)
    held: set[str] = getattr(_locks_held, "paths", None) or set()
    _locks_held.paths = held
    if str(lock) in held:
        yield
        return
    try:
        lock.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(lock, os.O_RDWR | os.O_CREAT, 0o600)
    except OSError:
        fd = None
    if fd is None:
        yield
        return
    try:
        if _take_flock(fd, lock):
            held.add(str(lock))
        try:
            yield
        finally:
            held.discard(str(lock))
    finally:
        os.close(fd)  # closing the descriptor releases the flock


#: How long a config writer waits for another to finish, and how often it
#: looks. Ten seconds is far longer than any real edit holds the lock (a
#: read, a small dump, an fsync) and short enough that a stuck holder reads
#: as an error rather than as the GUI freezing.
_LOCK_TIMEOUT = 10.0
_LOCK_POLL = 0.05


def _take_flock(fd: int, lock: Path) -> bool:
    """`LOCK_EX` on `fd`, bounded. True when held, False when this filesystem
    cannot lock at all; ConfigError when someone else holds it too long."""
    deadline = time.monotonic() + _LOCK_TIMEOUT
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except BlockingIOError:
            # Held elsewhere. Before the generic OSError below, which it is a
            # subclass of: this one means "wait", that one "cannot lock here".
            if time.monotonic() >= deadline:
                raise ConfigError(
                    f"another graft process is editing the config (lock held: {lock})",
                    hint="let it finish and try again; if no graft is running, "
                    "the process holding the lock is stopped or stuck",
                ) from None
            time.sleep(_LOCK_POLL)
        except OSError:
            return False



def _locked(fn: Callable[..., T]) -> Callable[..., T]:
    """Run a config mutator under `_config_lock(path)`, `path` being its first
    argument — the whole read, change and write, so no other writer's change
    can land between the read and the write and be erased by it."""

    @functools.wraps(fn)
    def wrapper(path: Path, *args: Any, **kwargs: Any) -> T:
        with _config_lock(path):
            return fn(path, *args, **kwargs)

    return wrapper

# Where each directory lives, and the move from the pre-rename names, belong
# to `data_dirs`; these name what goes inside them.


def default_config_path() -> Path:
    return data_dirs.config_dir() / "config.yaml"


def default_cache_dir() -> Path:
    return data_dirs.cache_dir() / "ipas"


def default_built_dir() -> Path:
    return data_dirs.cache_dir() / "built"


def default_tweaks_dir() -> Path:
    return data_dirs.config_dir() / "tweaks"


def default_state_dir() -> Path:
    return data_dirs.state_dir()


def _expand(p: str | Path) -> Path:
    return Path(os.path.expandvars(str(p))).expanduser()


# How many archived IPAs to keep per (app, version) in built_dir. Every
# successful build appends one (~270 MB), so without a cap a single debugging
# session leaves a dozen near-identical copies behind.
#
# Two, and the count now means something different than it did under the old
# per-app grouping. There, N was "rebuilds of one version to keep" *and* the
# app's entire history budget, so 3 was a compromise between two unrelated
# jobs. Per (app, version), version history is no longer competing for these
# slots — each version keeps its own — so N answers one question: how far back
# within a single version is worth keeping?
#
# One step. Rebuilds of the same version differ only in the tweaks injected,
# and the sweep runs at the end of a *successful* build, which means keep=1
# would trash the last build that worked the moment a build with a new tweak
# succeeds-but-misbehaves-on-device. Keeping 2 costs ~270 MB per version and
# buys exactly the rollback that failure mode needs; a third rebuild of the
# same version has no story attached to it.
DEFAULT_ARCHIVE_KEEP = 2


def _archive_keep(raw: Any) -> int:
    """Validate the optional top-level `archive_keep:` setting.

    Unlike the other optional settings this one drives a *destructive* action,
    so a value we can't read has to be an error rather than a silent fallback:
    `archive_keep: "ten"` quietly becoming the default would trash the builds
    the user meant to keep. `bool` is rejected explicitly because it is an
    `int` subclass, and `archive_keep: true` meaning "keep 1" helps nobody.
    """
    if raw is None:
        return DEFAULT_ARCHIVE_KEEP
    if isinstance(raw, bool) or not isinstance(raw, int):
        raise ConfigError(
            f"archive_keep must be a non-negative integer, got {raw!r}",
            hint=f"remove the key to use the default of {DEFAULT_ARCHIVE_KEEP}",
        )
    if raw < 0:
        raise ConfigError(
            f"archive_keep must be a non-negative integer, got {raw!r}",
            hint="use 0 to keep only the archive the current build just produced",
        )
    return raw


# --- account mode -----------------------------------------------------------
#
# Two kinds of user, told apart by one thing: whether config.yaml has a
# `signing:` section.
#
# * **paid** — a paid Apple Developer Program membership. `signing:` names the
#   .p12, the profile and the team, and everything works: `delivery: sideload`,
#   `--lc-install`, App Store Connect provisioning.
# * **free** — a free Apple ID. LiveContainer is already on the device,
#   installed and refreshed every 7 days by SideStore, AltStore, iloader or
#   Impactor with that Apple ID. Graft pushes unsigned IPAs into it and never
#   signs anything or touches the Apple ID, so there is nothing for a
#   `signing:` section to say. Absent means free.
#
# Free is a mode, not a broken paid config: it loads, `--check` reports it as
# information, and each paid-only path refuses with the same sentence
# (`paid_account_required`).

ACCOUNT_FREE = "free"
ACCOUNT_PAID = "paid"

#: The delivery modes an app can have.
DELIVERIES = ("sideload", "livecontainer")

#: What `--init` writes for a team id it could not read off a profile. A team
#: id of this value is "not configured", the same as an empty one.
TEAM_ID_PLACEHOLDER = "REPLACEME"


# --- what a free Apple ID is told -------------------------------------------
#
# One copy of each, formatted by everything that says it: the free starter's
# header (`_free_account_header`), `--init`'s closing steps, the "no
# LiveContainer found" hint (`lc_discovery.FREE_SETUP_HINT`) and the paid-only
# refusal (`paid_account_required`). There were four hand-written copies, and
# tests/test_free_account_text.py now checks they agree.

SIDESTORE_URL = "https://sidestore.io"
ILOADER_URL = "https://github.com/nab138/iloader"
LIVECONTAINER_SETUP_URL = "https://livecontainer.github.io/docs/installation/lc_sidestore"
#: What installs LiveContainer with a free Apple ID and refreshes it every 7 days.
FREE_INSTALLERS = "SideStore, AltStore, iloader or Impactor"

#: What a free Apple ID sets up outside Graft, in order: LiveContainer, with
#: the installer that keeps it signed, and the step that lets it sign guest
#: apps; then Graft. The installer and LiveContainer are one step: the
#: installer is how LiveContainer goes on.
FREE_SETUP_STEPS = (
    f"Install LiveContainer with SideStore ({SIDESTORE_URL}) or iloader "
    f"({ILOADER_URL}), using your free Apple ID. They refresh it every 7 days. "
    f"LiveContainer's guide ({LIVECONTAINER_SETUP_URL}) has the "
    "LiveContainer+SideStore build, which uses one app slot for both.",
    # iOS 26 made this the step nothing works without, and iloader skips it
    # although its README says otherwise: every app LiveContainer opens fails
    # its first launch ("JITLess mode is required since iOS 26") until it is done.
    "In LiveContainer: Settings › Import Certificate from SideStore. iloader doesn't do this "
    "step. On iOS 26 and later, apps won't open until the certificate is imported.",
    "Add an app: `graft --add-app <App Store URL>`, then run `graft --check`.",
)
#: The steps that happen on the device, without the last one (Graft's own).
FREE_DEVICE_STEPS = FREE_SETUP_STEPS[:-1]

#: How a free config becomes a paid one, after "with a paid membership, ":
#: exactly what `--init` does to an existing free config when the answer is
#: yes (`init_flow._upgrade_to_paid`, `add_signing_section`). A template:
#: `paid_upgrade` fills in the command and the file.
PAID_UPGRADE = (
    "run `{init}` and answer yes{app}: it asks for your .p12 and profile and adds a "
    "signing: section to {config}, keeping its apps, repos and settings. Apps "
    "with no delivery: key are given delivery: livecontainer, so they stay in "
    "LiveContainer"
)
#: `PAID_UPGRADE` cut to what fits an error banner: the paid-only refusal and
#: the `--check` row for a sideload app. The app's banner shows 420
#: characters and cuts the rest from the middle; the long form, with a config
#: path named twice, ran past it on its own.
PAID_UPGRADE_SHORT = (
    "run `{init}` and answer yes{app}: it adds a signing: section and keeps your apps"
)
#: How a free Apple ID builds instead.
FREE_ALTERNATIVE = "With a free Apple ID, use delivery: livecontainer"
#: What `--init` says of the iPhone and iPad apps a switch to a free Apple ID
#: left on Sideload, which it can't build, with the switch that fixes them.
FREE_SIDELOADS = ("still delivery: sideload, which a free Apple ID cannot build: {apps}. Switch each "
                  "with `graft --set-app-options --app <name> --delivery livecontainer`.")
#: An Apple TV app on a free Apple ID: Sideload only, which builds through the
#: person's own Xcode once its setup is done (`xcode_tv`), as the app's line
#: for those apps says it (`AccountSetupView.appleTVSideloadsLine`). There's
#: no LiveContainer to switch it to.
FREE_TV_SETUP = "Apple TV apps build through Xcode once the Apple TV setup is done"
#: Where a terminal sees what's left of that setup: the checklist's rows.
FREE_TV_STATUS = "`graft --xcode-tv-status` lists what's left"
#: Where the Mac app sets up and changes the account, for every hint that
#: sends someone to `graft --init`: the app has no Terminal to run it in.
#: (`\u203a` is the right-pointing angle quote the app's own panes use.)
APP_ACCOUNT_SETTINGS = "Settings \u203a Account and signing in Graft.app"


def paid_upgrade(
    path: Path | None = None, *, config: str | None = None, short: bool = False
) -> str:
    """`PAID_UPGRADE` for the config at `path` (`PAID_UPGRADE_SHORT` with `short`).

    `--init` edits the default config unless given `--config`, so a config
    anywhere else is named in the command too; `config` replaces how the file
    is referred to (the starter's own header says "this file").

    The default config is also the Mac app's, which has no Terminal to run
    `--init` in, so the way there names the app's Account settings too
    (`APP_ACCOUNT_SETTINGS`). A config anywhere else is one the app never
    opens, and its way stays the command alone.
    """
    if path is None or os.path.realpath(path) == os.path.realpath(default_config_path()):
        init, app = "graft --init", f", or use {APP_ACCOUNT_SETTINGS}"
    else:
        init, app = f"graft --config {shlex.quote(str(path))} --init", ""
    if short:
        return PAID_UPGRADE_SHORT.format(init=init, app=app)
    where = config or (str(path) if path is not None else "your config.yaml")
    return PAID_UPGRADE.format(init=init, app=app, config=where)


#: The keys of a `signing:` section, all required.
SIGNING_KEYS = ("cert", "cert_password_env", "profile", "team_id")


def _signing_section(raw: dict[str, Any]) -> dict[str, Any] | None:
    """config.yaml's `signing:` mapping, or None when the config has none.

    Absent, `signing:` with nothing under it (YAML null) and `signing: {}` all
    mean free mode: each says "no signing identity", and a user who comments
    out every key under the heading should not get a different answer from one
    who deletes the heading. The loader, `set_settings` and `account_of` read
    the mode through this one function so they cannot disagree about it.

    Unless signing keys sit at the top level instead (`_misplaced_signing_keys`).
    """
    section = raw.get("signing")
    if section is None or section == {}:
        _misplaced_signing_keys(raw, {})
        return None
    if not isinstance(section, dict):
        raise ConfigError(
            "'signing' must be a mapping (cert, cert_password_env, profile, team_id)",
            hint="remove the section to use a free Apple ID with LiveContainer delivery",
        )
    _misplaced_signing_keys(raw, section)
    return section


def _declares_signing(raw: dict[str, Any]) -> bool:
    """Whether config.yaml has a `signing:` section at all, usable or not.

    For `set_settings`, which repairs as well as edits. A free config declares
    none (absent, null or `{}`, as `_signing_section` reads it). One that is
    present but broken, a bare string or a list, is a paid config somebody is
    repairing, and refusing it as free would leave the editor no way to.
    Signing keys stranded at the top level still raise.
    """
    section = raw.get("signing")
    if section is None or section == {}:
        _misplaced_signing_keys(raw, {})
        return False
    return True


def _misplaced_signing_keys(raw: dict[str, Any], section: dict[str, Any]) -> None:
    """Refuse signing keys at the top level that the section is missing.

    Lose the indent under `signing:` and YAML reads the heading as null and
    `cert:`, `profile:`, `team_id:` as stray top-level keys. Read that way,
    the paid config is a free one: Graft says there is no signing identity,
    and every app without `delivery:` silently becomes a LiveContainer app.
    Only keys the section lacks count, so a stray copy of one it has (noise
    that has always loaded) still loads.
    """
    stray = [k for k in SIGNING_KEYS if k in raw and k not in section]
    if stray:
        raise ConfigError(
            f"{', '.join(stray)} {'is' if len(stray) == 1 else 'are'} at the top level of "
            "config.yaml, but belong under signing:",
            hint="indent them under `signing:` (two spaces). A free Apple ID has no "
            "signing keys at all: delete them instead",
        )


def _default_delivery(*, free_account: bool) -> str:
    """See `Config.default_delivery`; shared with the loader, which needs the
    answer before there is a Config to ask."""
    return "livecontainer" if free_account else "sideload"


def account_of(path: Path) -> str:
    """`free` or `paid` for the config at `path`, without validating the rest.

    For the paths that must answer before (or without) a full `load_config`:
    `--setup-portal` runs with no loaded config at all.
    """
    return ACCOUNT_PAID if _signing_section(_load_raw(path)) is not None else ACCOUNT_FREE


def tv_kwargs(platform: str) -> dict[str, str]:
    """`require_delivery`'s `platform=` for a caller that knows it, only when it
    is tvOS: an iPhone or iPad caller makes the very call it always made."""
    return {"platform": platform} if platform == "tvos" else {}


def paid_account_required(what: str, path: Path | None = None) -> PaidAccountRequiredError:
    """The one refusal every paid-only path raises in free mode.

    `what` names the thing that was asked for, as the user would recognize it
    (`--lc-install`, `delivery: sideload (app 'example')`). The hint gives both
    ways forward, because which one applies depends on whether the user has
    the membership: add it, or stay on LiveContainer delivery. Adding it is
    `paid_upgrade`, the path `--init` really takes, in its short form: the
    message is a whole sentence on its own, and with the hint it fits the
    app's error banner (420 characters).
    """
    return PaidAccountRequiredError(
        f"{what} needs a paid Apple Developer Program membership; this config is "
        "set up for a free Apple ID (it has no signing: section)",
        hint=f"with a paid membership, {paid_upgrade(path, short=True)}. {FREE_ALTERNATIVE}",
    )


def xcode_tv_setup_required(app: str | None = None) -> PaidAccountRequiredError:
    """A free config's refusal of an Apple TV app before its Xcode setup is
    saved (`xcode_tv`): never a paid membership's to give, nor a switch to
    LiveContainer, which has nothing for a TV. It builds through the
    person's own Xcode once the setup is done: the terminal sees what's left
    with `--xcode-tv-status`, the app in Settings › Apple TV. The class every
    free-config refusal shares, so it exits 2, and `--check` makes it a row
    (`preflight._delivery_refusal`)."""
    what = f"Apple TV app '{app}'" if app else "An Apple TV app"
    return PaidAccountRequiredError(
        f"{what} builds through Xcode once the Apple TV setup is done",
        hint=f"{FREE_TV_STATUS}; in Graft.app, Settings \u203a Apple TV walks you through it",
    )


def free_account_required(what: str, path: Path | None = None) -> FreeAccountRequiredError:
    """The refusal for a free-only setting on a paid config. No way forward to
    offer: the paid account already signs everything itself."""
    return FreeAccountRequiredError(
        f"{what} is for a free Apple ID. This config signs with a paid Apple Developer account.")


@dataclass
class SigningConfig:
    cert: Path
    cert_password_env: str
    profile: Path
    team_id: str
    #: The profile a tvOS app signs with when it has none of its own and
    #: automatic profiles are off (2.6): a tvOS App Development profile.
    #: Optional; `profile` stays the iPhone and iPad one.
    tvos_profile: Path | None = None

    def __post_init__(self) -> None:
        # The variable holds the .p12 password, so no tool Graft runs inherits
        # it (`child_env`). Registered here rather than in `load_config`, so a
        # `SigningConfig` built any other way is covered too.
        child_env.register_secret(self.cert_password_env)

    @classmethod
    def from_dict(cls, data: dict[str, Any]) -> SigningConfig:
        missing = [k for k in SIGNING_KEYS if k not in data]
        if missing:
            raise ConfigError(f"signing section missing keys: {', '.join(missing)}")
        return cls(
            cert=_expand(data["cert"]),
            cert_password_env=str(data["cert_password_env"]),
            profile=_expand(data["profile"]),
            # A bare `team_id:` is YAML null, which `str()` makes "None": a
            # team id that passed every check and named no team. Empty is
            # what it means, and `Config.team_id` reads empty as unset.
            team_id="" if data["team_id"] is None else str(data["team_id"]),
            tvos_profile=_expand(data["tvos_profile"]) if data.get("tvos_profile") else None,
        )


@dataclass
class AppStoreConnectConfig:
    """Optional. When present, enables auto-provisioning per app."""

    key_id: str
    issuer_id: str
    key_file: Path
    device_udids: list[str]
    profile_cache_dir: Path
    #: `device_udids_pinned: true`: the list is curated by hand, and
    #: `--set-portal` / `--setup-portal` leave it alone (`set_app_store_connect`).
    device_udids_pinned: bool = False
    #: The Apple TVs registered and enabled in the account (2.6), saved from
    #: the same listing as `device_udids` and read again when a TV isn't in
    #: it. None for a key saved before 2.6, which never listed them.
    tv_udids: list[str] | None = None

    @classmethod
    def from_dict(
        cls, data: dict[str, Any] | None, *, default_cache_dir: Path
    ) -> AppStoreConnectConfig | None:
        if not data:
            return None
        missing = [k for k in ("key_id", "issuer_id", "key_file") if k not in data]
        if missing:
            raise ConfigError(
                f"app_store_connect section missing keys: {', '.join(missing)}"
            )
        return cls(
            key_id=str(data["key_id"]),
            issuer_id=str(data["issuer_id"]),
            key_file=_expand(data["key_file"]),
            device_udids=[str(u) for u in (data.get("device_udids") or [])],
            profile_cache_dir=_expand(data.get("profile_cache_dir") or default_cache_dir),
            device_udids_pinned=_udids_pinned(data),
            tv_udids=([str(u) for u in data["tv_udids"]]
                      if isinstance(data.get("tv_udids"), list) else None),
        )


def _udids_pinned(section: dict[str, Any]) -> bool:
    """Whether an `app_store_connect:` section pins its `device_udids`.

    Only a real YAML `true` pins: the loader and the writer that honours it
    read it through this one rule, so they cannot disagree about a quoted
    `"false"`.
    """
    return section.get("device_udids_pinned") is True


def _default_unfairplay_models() -> Path:
    """UnfairPlay's own default, honouring its own override.

    `UNFAIRPLAY_MODEL_DIR` is the tool's variable, not ours: a user who set it
    for `unfairplay` by hand gets the same directory here without saying it
    twice. Read at load time because a GUI-launched CLI inherits the launchd
    environment, where it is never set — the config key is the way to say it
    there.
    """
    env = os.environ.get("UNFAIRPLAY_MODEL_DIR")
    if env:
        return _expand(env)
    return Path.home() / "Library" / "Application Support" / "unfairplay" / "models"


@dataclass
class AppStoreToolsConfig:
    """Optional `appstore:` section: where the user's own ipatool and UnfairPlay live.

    Both are installed by hand, outside this project, or come bundled in
    Graft.app, and are only ever *run* by it; the app signs in and enrolls
    through them since 2.0 (see `appstore.py`). The defaults are the paths
    they were installed at on 2026-11-17, so a missing section means "where
    they are".

    Every field is a full path, `~`-expanded. A value that isn't text is
    refused, as 1.1 did; one that stays relative once expanded (a typo'd
    `ipatool: 2.8.0`, `bin/ipatool`, a `$VAR` that isn't set) is ignored with
    a notice (`Config.notices`), as a `store_country` that isn't a store is:
    it would resolve against whatever directory the CLI started in (`/` for
    the app), and failing the whole config over it failed every verb on a
    config 1.1 loaded (the whole-diff review's upgrade-2).

    `explicit` names the tools the user pointed somewhere on purpose; the
    resolver (`tools.resolve`) lets only those beat a bundled copy. A 1.x
    config that spells out the old defaults is not a choice, so the app's
    bundled tools take over.
    """

    ipatool: Path = field(default_factory=lambda: Path.home() / ".local" / "bin" / "ipatool")
    unfairplay: Path = field(
        default_factory=lambda: data_dirs.data_dir() / "unfairplay" / "unfairplay"
    )
    unfairplay_models: Path = field(default_factory=_default_unfairplay_models)
    explicit: frozenset[str] = field(default_factory=frozenset)
    #: Tools set in config.yaml to exactly the old default, and so not in
    #: `explicit`: read as no choice, which `appstore.ipatool_setting_note`
    #: says out loud when it is what let a bundled copy win.
    spelled_default: frozenset[str] = field(default_factory=frozenset)

    @classmethod
    def from_dict(cls, data: Any, *, notices: list[str] | None = None) -> AppStoreToolsConfig:
        if data is None:
            return cls()
        if not isinstance(data, dict):
            raise ConfigError("'appstore' must be a mapping of tool name -> path")
        paths: dict[str, Path] = {}
        for key in ("ipatool", "unfairplay", "unfairplay_models"):
            value = data.get(key)
            if value is None:
                continue
            if not isinstance(value, str) or not value.strip():
                raise ConfigError(
                    f"appstore.{key} must be a path, got {value!r}",
                    hint="remove the key to use the default location",
                )
            path = _expand(value)
            # The guard the docstring promises. Kept, a relative value
            # (`ipatool`, `2.8.0`, `bin/ipatool`) would count as explicit, so
            # it would beat the bundled copy and never fall back, and resolve
            # against the CLI's cwd, which is `/` for the app: "ipatool not
            # found at ipatool". So it isn't kept, and the notice says so.
            if not path.is_absolute():
                if notices is not None:
                    notices.append(
                        f"appstore.{key} {value!r} in config.yaml isn't a full path; ignoring it "
                        "(start it with / or ~/, or remove it to use the default)"
                    )
                continue
            paths[key] = path
        old_defaults = {
            "ipatool": Path.home() / ".local" / "bin" / "ipatool",
            "unfairplay": data_dirs.data_dir() / "unfairplay" / "unfairplay",
        }
        explicit = frozenset(
            key for key in ("ipatool", "unfairplay")
            if key in paths and paths[key] != old_defaults[key]
        )
        spelled_default = frozenset(
            key for key in ("ipatool", "unfairplay")
            if key in paths and paths[key] == old_defaults[key]
        )
        return cls(**paths, explicit=explicit, spelled_default=spelled_default)


def _text(value: Any) -> str | None:
    """A text field as text. YAML types what it finds — `display_name: 2048`
    is an int — and the app decodes every one of these as a string: a number
    there made its `AppRecord` throw, and `try?` dropped the app unseen."""
    return None if value is None else str(value)


def _names(value: Any, *, where: str) -> list[str]:
    """A list of names (tweak files, cyan arguments), each as text.

    A bare string is a list of one: `list("a.deb")` is five tweaks named after
    its letters. Anything else that is not a list is refused, naming `where`.
    """
    if value is None:
        return []
    if isinstance(value, str):
        return [value]
    if not isinstance(value, list):
        raise ConfigError(f"{where} must be a list, got {type(value).__name__}: {value!r}")
    return [str(v) for v in value if v is not None]


@dataclass
class CyanOptions:
    display_name: str | None = None
    keep_bundle_id: bool = True
    new_bundle_id: str | None = None
    strip_extensions: bool = False
    strip_supported_devices: bool = True
    compression_level: int = 6
    extra_args: list[str] = field(default_factory=list)
    # The advanced options (`app_options.FIELDS`). Each is absent from
    # config.yaml until set, so a config from before them reads as it did.
    app_version: str | None = None
    minimum_ios: str | None = None
    icon: str | None = None
    info_plist: dict[str, Any] = field(default_factory=dict)
    export_entitlements: dict[str, Any] = field(default_factory=dict)
    remove_watch_app: bool = False
    enable_documents: bool = False
    export_fakesign: bool = False
    thin: bool = False

    @classmethod
    def from_dict(
        cls, data: dict[str, Any] | None, *, app: str = "?", notices: list[str] | None = None,
    ) -> CyanOptions:
        data = data or {}
        level = data.get("compression_level", 6)
        try:
            compression_level = int(level)
        except (TypeError, ValueError):
            raise ConfigError(
                f"app '{app}': cyan.compression_level must be a whole number from 0 "
                f"to 9, got {level!r}"
            ) from None
        return cls(
            display_name=_text(data.get("display_name")),
            keep_bundle_id=bool(data.get("keep_bundle_id", True)),
            new_bundle_id=_text(data.get("new_bundle_id")),
            strip_extensions=bool(data.get("strip_extensions", False)),
            strip_supported_devices=bool(data.get("strip_supported_devices", True)),
            compression_level=compression_level,
            extra_args=_names(data.get("extra_args"), where=f"app '{app}': cyan.extra_args"),
            **_advanced_options(data, app=app, notices=notices),
        )


def _advanced_options(
    data: dict[str, Any], *, app: str, notices: list[str] | None,
) -> dict[str, Any]:
    """The advanced fields (`app_options.FIELDS`) as config.yaml has them.

    A value that fails its check reads as unset, with a notice naming it, as
    a `store_country` that isn't a store does: every command loads this file
    first, the one that would fix it included. An Info.plist key or an
    entitlement that fails is dropped alone, and the rest kept.
    """
    out: dict[str, Any] = {}

    def ignore(key: str, why: str) -> None:
        if notices is not None:
            notices.append(f"cyan.{key} for {app} in config.yaml {why}; ignoring it")

    for key, check in (("app_version", app_options.check_app_version),
                       ("minimum_ios", app_options.check_minimum_ios)):
        value = _text(data.get(key))
        if value is None:
            continue
        try:
            out[key] = check(value, where=f"cyan.{key}")
        except ConfigError as e:
            ignore(key, f"isn't usable ({e.message})")
    icon = _text(data.get("icon"))
    if icon is not None:
        if app_icons.is_icon_name(icon):
            out["icon"] = icon
        else:
            ignore("icon", "isn't the name of an icon file Graft wrote")
    for key in ("remove_watch_app", "enable_documents", "export_fakesign", "thin"):
        out[key] = bool(data.get(key, False))
    for key, check in (("info_plist", app_options.check_info_plist),
                       ("export_entitlements", app_options.check_entitlements)):
        raw = data.get(key)
        if raw is None:
            continue
        if not isinstance(raw, dict):
            ignore(key, "isn't a mapping")
            continue
        kept: dict[str, Any] = {}
        for k, v in raw.items():
            try:
                kept.update(check({k: v}, where=f"cyan.{key}"))
            except ConfigError as e:
                ignore(f"{key}.{k}", f"isn't usable ({e.message})")
        kept, left = app_options.within_caps(
            kept, max_keys=app_options.MAX_KEYS if key == "info_plist" else None)
        for k in left:
            ignore(f"{key}.{k}", f"is past Graft's limit of {app_options.MAX_KEYS} keys or 16 KB"
                   if key == "info_plist" else "is past Graft's limit of 16 KB")
        out[key] = kept
    return out


#: The platforms an app can be for (`AppConfig.platform`).
PLATFORMS = ("ios", "tvos")


@dataclass
class AppConfig:
    name: str
    bundle_id: str
    preferred_version: str
    tweaks: list[str]
    cyan: CyanOptions
    auto_profile: bool = False
    exact_app_id: bool = False  # if true, register/use bundle_id directly, not its wildcard
    profile_override: Path | None = None  # explicit per-app profile path
    delivery: str = "sideload"  # "sideload" or "livecontainer"
    lc_bundle_id: str | None = None  # pin which LiveContainer to push into (livecontainer delivery)
    #: What the app runs on (2.6): `ios` (iPhone and iPad, every app before
    #: 2.6, and an entry with no `platform:`) or `tvos` (Apple TV). A tvOS
    #: app is Sideload only and builds for Apple TVs (`ipa_platform`).
    platform: str = "ios"
    #: The App Store this app was found in, as a two-letter code (`DE`): the
    #: store Add App's Search asked, or the one its App Store URL named.
    #: `--appstore-check` and `--artwork` look it up there. None asks this
    #: Mac's region's store, then the US (`host.look_up`).
    store_country: str | None = None
    #: The App Store version id (`--version-id`) of the build `preferred_version`
    #: holds, when a get of a chosen version set the hold. None for `latest`,
    #: for a version set by hand (Edit App), which holds by display version
    #: only, and for a hold from before 2.3. Two builds can share a display
    #: version (2026.42.0 twice); only this says which one is held, and builds
    #: then use that build's own file (`ipa_cache.admits`).
    #:
    #: Written as `preferred_build: {version, version_id}`, and read only
    #: while that `version` is `preferred_version` (`_held_build_id`).
    preferred_version_id: str | None = None

    @classmethod
    def from_dict(
        cls, name: str, data: dict[str, Any], *, default_delivery: str = "sideload",
        notices: list[str] | None = None,
    ) -> AppConfig:
        """`default_delivery` is what an entry with no `delivery:` key means,
        which depends on the account: `Config.default_delivery`.

        `notices` collects what the entry got wrong but was loaded anyway
        (`Config.notices`): a `store_country` that isn't an App Store."""
        store_country, notice = _store_country(data.get("store_country"), app=name)
        if notice is not None and notices is not None:
            notices.append(notice)
        if "bundle_id" not in data:
            raise ConfigError(f"app '{name}': missing bundle_id")
        profile_override = data.get("profile")
        delivery = str(data.get("delivery", default_delivery)).lower()
        if delivery not in ("sideload", "livecontainer"):
            raise ConfigError(
                f"app '{name}': invalid delivery '{delivery}' (must be 'sideload' or 'livecontainer')"
            )
        preferred_version = str(data.get("preferred_version", "latest"))
        platform = str(data.get("platform", "ios")).lower()
        if platform not in PLATFORMS:
            raise ConfigError(
                f"app '{name}': invalid platform '{platform}' (must be 'ios' or 'tvos')"
            )
        if platform == "tvos" and delivery != "sideload":
            # A hand edit (Graft never writes it): read as Sideload, said once,
            # rather than failing every command, the fix included.
            if notices is not None:
                notices.append(f"{name} is an Apple TV app, which Graft installs by Sideload only; "
                               f"reading its delivery as sideload")
            delivery = "sideload"
        return cls(
            name=name,
            bundle_id=str(data["bundle_id"]),
            preferred_version=preferred_version,
            tweaks=_names(data.get("tweaks"), where=f"app '{name}': tweaks"),
            cyan=CyanOptions.from_dict(data.get("cyan"), app=name, notices=notices),
            auto_profile=bool(data.get("auto_profile", False)),
            exact_app_id=bool(data.get("exact_app_id", False)),
            profile_override=_expand(profile_override) if profile_override else None,
            delivery=delivery,
            lc_bundle_id=(str(data["lc_bundle_id"]) if data.get("lc_bundle_id") else None),
            platform=platform,
            store_country=store_country,
            preferred_version_id=_held_build_id(data.get("preferred_build"), preferred_version),
        )


#: An App Store external version id: ASCII digits, as
#: `ipatool.is_external_version_id` takes them (this module can't import it).
_EXTERNAL_ID = re.compile(r"[0-9]{1,20}")


def _external_id(value: Any) -> str | None:
    """`preferred_build`'s `version_id` as written: a string of digits, or the
    int YAML reads an unquoted one as. Anything else is no id, and the hold is
    by display version, as before 2.3. (A YAML boolean is an int too, and
    reads as "True" or "False", which aren't digits.)"""
    if isinstance(value, int):
        value = str(value)
    return value if isinstance(value, str) and _EXTERNAL_ID.fullmatch(value) else None


def _held_build_id(value: Any, preferred_version: str) -> str | None:
    """The build a hold names: `preferred_build`'s `version_id`, but only
    while its `version` is `preferred_version`, and never for `latest`.

    The id is written with the version it is a build of, because the
    version can change without it: a hand edit of `preferred_version`, or
    Edit App on 2.2.1, which knows nothing of `preferred_build` and leaves it
    in place. An id honored at another version would hold the app to a file
    that can't exist (`ipa_cache.admits`), and the hint to get that build
    again would move the hold back. So a build of another version is no
    build: the hold is by display version, and the next write of the apps
    removes it (`_drop_unheld_builds`).

    Both sides go through `str`, so `1.2` that YAML read as a float on each
    key still matches. A 2.3 beta's bare `preferred_version_id` says no
    version, so it is never read.
    """
    if preferred_version == "latest" or not isinstance(value, dict):
        return None
    version = value.get("version")
    if version is None or str(version) != preferred_version:
        return None
    return _external_id(value.get("version_id"))


def _store_country(value: Any, *, app: str) -> tuple[str | None, str | None]:
    """An app's `store_country` as the storefront it names, and a notice when
    the value had to be read differently from how it was written.

    Mapped like every other country (`storefronts.store_for`). A territory or
    `UK` reads as the store it shops in, with a notice. A value that names no
    store (`ZZ`, `GBR`, a number) reads as unset, with a notice, rather than
    stopping the whole config from loading: it is a hand edit, and every
    command (the one that would fix it included) loads this file first.
    `--store-country`, typed on a command line, still refuses one.

    `False` is Norway. YAML 1.1 reads an unquoted `NO` as a boolean, and no
    other country code collides, so that is the only thing it can mean.
    Graft's own writer always quotes the value (`_quote_store_countries`).
    """
    if value is None:
        return None, None
    if value is False:
        return "NO", None
    text = value.strip() if isinstance(value, str) else ""
    store = storefronts.store_for(text) if len(text) == 2 and text.isascii() and text.isalpha() else None
    if store is None:
        return None, f"store_country {value!r} for {app} isn't an App Store; ignoring it"
    if store != text.upper():
        return store, f"store_country {value!r} for {app} is the {store} App Store; using {store}"
    return store, None


@dataclass
class ConfiguredRepo:
    url: str
    name: str

    @classmethod
    def from_entry(cls, entry: Any) -> ConfiguredRepo:
        # Lenient: accept either a bare URL string or a {url, name} mapping.
        if isinstance(entry, str):
            return cls(url=entry, name=entry)
        if not isinstance(entry, dict):
            raise ConfigError(
                f"repo entry must be a URL string or mapping, got {type(entry).__name__}"
            )
        url = str(entry.get("url", "")).strip()
        if not url:
            raise ConfigError("repo entry is missing a 'url'")
        return cls(url=url, name=str(entry.get("name") or url))


@dataclass(frozen=True)
class XcodeTVConfig:
    """A free account's `xcode_tv:` section: the team the person's own Xcode
    signs an Apple TV app with. Its presence is the opt-in."""

    team_id: str

    @classmethod
    def from_dict(cls, data: Any, *, notices: list[str]) -> XcodeTVConfig | None:
        """None for no section. A section that is not a mapping is a notice
        and None; a team that is not shaped like one is a ConfigError."""
        if data is None:
            return None
        if not isinstance(data, dict):
            notices.append("xcode_tv must be a mapping with a team_id; ignoring it")
            return None
        team = str(data.get("team_id") or "").strip()
        if not mobileprovision.is_team_id(team):
            raise ConfigError(
                f"xcode_tv.team_id {team!r} is not an Apple team ID",
                hint="a team ID is ten letters and digits, as in ABCDE12345",
            )
        return cls(team_id=team)


@dataclass
class Config:
    path: Path
    #: None in free mode (no `signing:` section). Read it through
    #: `free_account`, `team_id` or `require_paid_account`, never directly on
    #: a path that free mode can reach.
    signing: SigningConfig | None
    cache_dir: Path
    built_dir: Path
    tweaks_dir: Path
    state_dir: Path
    apps: dict[str, AppConfig]
    repos: list[ConfiguredRepo] = field(default_factory=list)
    default_device_udid: str | None = None
    #: The Apple TV a tvOS app's build goes to when none is named (2.6):
    #: the default per platform, `default_device_udid` staying the iPhone
    #: or iPad one.
    default_tv_udid: str | None = None
    app_store_connect: AppStoreConnectConfig | None = None
    #: A free account's Apple TV team, signed with through Xcode. Always None
    #: on a paid config, which signs a TV itself.
    xcode_tv: XcodeTVConfig | None = None
    archive_keep: int = DEFAULT_ARCHIVE_KEEP
    appstore: AppStoreToolsConfig = field(default_factory=AppStoreToolsConfig)
    #: What the file got wrong but was loaded anyway, one sentence each, for
    #: the CLI to warn of once per command (`cli._warn`, `startup`). Today:
    #: a hand-written `store_country` that isn't an App Store, or is an alias,
    #: and an `appstore:` path that isn't a full one.
    notices: list[str] = field(default_factory=list)

    @property
    def free_account(self) -> bool:
        """A free Apple ID: no `signing:` section, LiveContainer delivery only."""
        return self.signing is None

    @property
    def tv_through_xcode(self) -> bool:
        """A free account that set up Apple TV through its own Xcode."""
        return self.free_account and self.xcode_tv is not None

    @property
    def account(self) -> str:
        """`"free"` or `"paid"` — the spelling the JSON events carry."""
        return ACCOUNT_FREE if self.free_account else ACCOUNT_PAID

    @property
    def default_delivery(self) -> str:
        """What an app with no `delivery:` key, or one added without
        `--delivery`, is delivered by. Sideload needs the paid signing
        identity, so a free account's default is the only mode it has."""
        return _default_delivery(free_account=self.free_account)

    @property
    def team_id(self) -> str | None:
        """The configured team id, or None: free mode, blank, or `--init`'s
        placeholder. Callers that find None look for LiveContainer by bundle
        id pattern instead (`lc_discovery`).

        The one definition of "a team id is configured", and the one value
        to key anything by: the `--check` row, the Keychain entry
        `--set-p12-password` writes and every reader of it all ask this, so
        a padded or placeholder `signing.team_id` cannot store a password
        under one name and look for it under another.
        """
        if self.signing is None:
            return None
        team = self.signing.team_id.strip()
        return team if team and team != TEAM_ID_PLACEHOLDER else None

    def is_default_device(self, udid: str | None) -> bool:
        """Whether `udid` is the configured default, however either is
        cased: usbmux spells a UDID in capitals, and one typed into
        config.yaml or given to `--default-device` may not be. Every
        comparison with the default asks this, as `installer.resolve_target`
        matches it."""
        default = self.default_device_udid
        if not default or not udid:
            return False
        return udid.casefold() == default.casefold()

    def is_default_tv(self, udid: str | None) -> bool:
        """`is_default_device` for the Apple TV default (`default_tv_udid`)."""
        default = self.default_tv_udid
        if not default or not udid:
            return False
        return udid.casefold() == default.casefold()

    def require_paid_account(self, what: str) -> SigningConfig:
        """The signing section, or the free-mode refusal naming `what`."""
        if self.signing is None:
            raise paid_account_required(what, self.path)
        return self.signing

    def require_delivery(
        self, delivery: str, *, app: str | None = None, platform: str = "ios"
    ) -> None:
        """Refuse a delivery mode this account cannot do, before anything acts on it.

        The one check behind every door a delivery mode comes through: a
        build or re-install of an app (`app` names it), `--delivery` on
        `--add-app`, `--add-app-manual` and `--set-app-options`, and the
        pre-flight row for a sideload app on a free config. An unknown mode is
        a ConfigError; sideload on a free Apple ID is the paid-only refusal,
        except a tvOS app on a free account set up for Xcode (`xcode_tv`).
        Signing itself keeps a guard of its own at the boundary
        (`signer._signing_for`), for any path that reaches it some other way.
        """
        if delivery not in DELIVERIES:
            raise ConfigError(
                f"invalid delivery {delivery!r} (must be one of: "
                f"{', '.join(sorted(DELIVERIES))})"
            )
        if delivery == "sideload" and not (platform == "tvos" and self.tv_through_xcode):
            if platform == "tvos" and self.free_account:
                # Not a paid account's to give: Xcode's, once set up.
                raise xcode_tv_setup_required(app)
            self.require_paid_account(
                f"delivery: sideload (app '{app}')" if app else "--delivery sideload"
            )

    def get_app(self, name: str) -> AppConfig:
        if name not in self.apps:
            available = ", ".join(sorted(self.apps)) or "(none configured)"
            raise ConfigError(
                f"app '{name}' is not configured",
                hint=f"available apps: {available}. Edit {self.path} to add one.",
            )
        return self.apps[name]

    def tweak_path(self, filename: str) -> Path:
        """Resolve a tweak filename to an absolute path under tweaks_dir."""
        # Allow absolute paths in the config (advanced users), but the typical case
        # is just a filename relative to tweaks_dir.
        p = _expand(filename)
        if p.is_absolute():
            return p
        return self.tweaks_dir / filename

    def tweak_key(self, entry: str) -> tuple[int, int] | str:
        """Stable identity for a tweak reference.

        Inode identity when the file exists, which makes case-insensitive
        volumes, symlinks and hardlinks all resolve to the same tweak; a
        normalized path string when it doesn't, so dangling config entries
        still compare equal to themselves.
        """
        p = self.tweak_path(entry)
        try:
            st = p.stat()
            return (st.st_dev, st.st_ino)
        except OSError:
            return os.path.normcase(os.path.normpath(str(p)))


def load_config(path: Path | None = None) -> Config:
    # Through `_load_raw`, which `read_settings` also uses: the exists/parse/
    # mapping checks were open-coded here with the same three messages, so the
    # strict loader and the lenient reader are now visibly one read with two
    # interpretations rather than two readers that happen to agree.
    cfg_path = path or default_config_path()
    raw = _load_raw(cfg_path)
    _sweep_stale_temps(cfg_path)

    # Optional: no section is a free Apple ID (see "account mode" above), and
    # what an app without `delivery:` means follows from it.
    section = _signing_section(raw)
    signing = SigningConfig.from_dict(section) if section is not None else None
    default_delivery = _default_delivery(free_account=signing is None)
    notices: list[str] = []
    xcode_tv: XcodeTVConfig | None = None
    if signing is None:
        xcode_tv = XcodeTVConfig.from_dict(raw.get("xcode_tv"), notices=notices)
    elif raw.get("xcode_tv") is not None:
        notices.append(
            "xcode_tv is for a free Apple ID; this config has a signing: section, "
            "which signs an Apple TV itself, so xcode_tv is ignored"
        )

    cache_dir = _expand(raw.get("cache_dir") or default_cache_dir())
    built_dir = _expand(raw.get("built_dir") or default_built_dir())
    tweaks_dir = _expand(raw.get("tweaks_dir") or default_tweaks_dir())
    state_dir = _expand(raw.get("state_dir") or default_state_dir())

    apps_raw = raw.get("apps") or {}
    if not isinstance(apps_raw, dict):
        raise ConfigError("'apps' must be a mapping of name -> app config")
    for name, data in apps_raw.items():
        # Not coerced: every writer looks the entry up by the name the user
        # passes, which is text, and would not find `2048` under "2048".
        if not isinstance(name, str):
            raise ConfigError(
                f"app name {name!r} in {cfg_path} must be text",
                hint=f'quote it: "{name}":',
            )
        if not isinstance(data, dict):
            # An edit, not a command: every command that could remove or fix
            # the entry (`--remove-app`, `--set-app-options`) loads this
            # config first, and would fail with this same error.
            raise ConfigError(
                f"app '{name}' in {cfg_path} must be a mapping with at least a bundle_id",
                hint=f"edit {cfg_path}: delete the `{name}:` entry under `apps:`, or make "
                "it a mapping with a `bundle_id:` key",
            )
    apps = {
        name: AppConfig.from_dict(name, data, default_delivery=default_delivery, notices=notices)
        for name, data in apps_raw.items()
    }

    asc = AppStoreConnectConfig.from_dict(
        raw.get("app_store_connect"),
        default_cache_dir=cfg_path.parent / "profiles",
    )

    repos_raw = raw.get("repos") or []
    if not isinstance(repos_raw, list):
        raise ConfigError("'repos' must be a list")
    repos = [ConfiguredRepo.from_entry(e) for e in repos_raw if e]

    return Config(
        path=cfg_path,
        signing=signing,
        cache_dir=cache_dir,
        built_dir=built_dir,
        tweaks_dir=tweaks_dir,
        state_dir=state_dir,
        apps=apps,
        repos=repos,
        default_device_udid=_text(raw.get("default_device_udid")),
        default_tv_udid=_text(raw.get("default_tv_udid")),
        app_store_connect=asc,
        xcode_tv=xcode_tv,
        archive_keep=_archive_keep(raw.get("archive_keep")),
        appstore=AppStoreToolsConfig.from_dict(raw.get("appstore"), notices=notices),
        notices=notices,
    )


@_locked
def write_default_config(
    path: Path, *, free_account: bool = False, only_if_missing: bool = False, **overrides: Any
) -> None:
    """Write a starter config file. Used by --init.

    `free_account` writes the free-Apple-ID starter: no `signing:` section,
    which is what makes it one, and a header saying so and how to change it.

    `only_if_missing` (the setup the app runs, which never overwrites a
    config) looks again once the lock is held, and refuses if a config has
    appeared since the caller last looked: another window's setup, or a
    Terminal `--init`, may have made one meanwhile.
    """
    if only_if_missing and path.exists():
        raise ConfigError(
            f"{path} appeared while the setup ran, so it wasn't overwritten",
            hint="nothing was changed; run the setup again to see what that config is",
        )
    path.parent.mkdir(parents=True, exist_ok=True)
    template: dict[str, Any] = {}
    if not free_account:
        template["signing"] = _signing_template(path.parent, **overrides)
    template["cache_dir"] = str(default_cache_dir())
    template["tweaks_dir"] = str(default_tweaks_dir())
    if "default_device_udid" in overrides:
        template["default_device_udid"] = overrides["default_device_udid"]

    # Written as text so the example can stay a comment: the file configures
    # no apps until the user adds one, and `yaml.safe_dump` has no way to say
    # "here is what one looks like" without configuring it.
    head = _free_account_header(path) if free_account else ""
    tail = _STARTER_APPS.replace(
        "<DELIVERY>",
        "livecontainer       # the only mode a free Apple ID has"
        if free_account
        else "sideload          # or livecontainer",
    )
    _atomic_write_text(path, head + yaml.safe_dump(template, sort_keys=False) + tail)


def _signing_template(cfg_dir: Path, **overrides: Any) -> dict[str, Any]:
    """The `signing:` section `--init` writes: the files it copied into
    `cfg_dir`, the password variable, and the team id it read (or the
    placeholder). Shared by the paid starter and the free-to-paid upgrade."""
    return {
        "cert": str(overrides.get("cert", cfg_dir / "AppleDevelopment.p12")),
        "cert_password_env": "GRAFT_P12_PASS",
        "profile": str(overrides.get("profile", cfg_dir / "wildcard.mobileprovision")),
        "team_id": overrides.get("team_id", TEAM_ID_PLACEHOLDER),
    }


@_locked
def add_signing_section(path: Path, *, write: bool = True, **overrides: Any) -> list[str]:
    """Make the free config at `path` a paid one, keeping everything else in it.

    What `--init` does when a free config exists and the answer to "paid
    membership?" is yes. The section is `_signing_template`'s (`overrides`
    are its cert, profile and team_id); apps, repos, `app_store_connect` and
    every other setting stay as they are, under the same lock and atomic
    write as every other mutator.

    One thing would not stay as it is on its own: an app with no `delivery:`
    key is a LiveContainer app in free mode and a sideload app in paid mode.
    Each such entry is given an explicit `delivery: livecontainer`, so the
    upgrade moves no app; their names are returned, for `--init` to say so.

    `write=False` answers which apps the upgrade would pin (`--init
    --dry-run`) and writes nothing.

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not
    preserved, the free starter's header included (it describes a free
    config, which this no longer is).
    """
    raw = _load_raw(path)
    if _signing_section(raw) is not None:
        raise ConfigError(
            f"{path} already has a signing: section",
            hint="edit it with `graft --set-settings --signing-cert/--signing-profile/"
            "--signing-team-id`",
        )
    apps = raw.get("apps")
    if apps is not None and not isinstance(apps, dict):
        raise ConfigError("'apps' must be a mapping of name -> app config")
    pinned = []
    for name, entry in (apps or {}).items():
        if isinstance(entry, dict) and "delivery" not in entry:
            entry["delivery"] = "livecontainer"
            pinned.append(name)
    if write:
        upgraded: dict[str, Any] = {"signing": _signing_template(path.parent, **overrides)}
        upgraded.update((key, value) for key, value in raw.items() if key != "signing")
        _atomic_write_yaml(path, upgraded)
    return pinned


@_locked
def replace_signing(path: Path, *, cert: Path, profile: Path, team_id: str) -> list[str]:
    """Point the paid config's `signing:` section at a new certificate,
    profile and team (`--init --account paid --replace`), keeping the rest of
    it and of the config.

    A section missing `cert_password_env` (a 1.x config that relied on the
    Keychain alone) is completed with the default the setup uses, since
    `load_config` refuses a section without it and the replace is the one
    repair the app offers. Returns the keys it had to add.
    """
    raw = _load_raw(path)
    section = _signing_section(raw)
    if section is None:
        raise ConfigError(f"{path} has no signing: section to replace")
    added = [key for key in ("cert_password_env",) if not section.get(key)]
    template = _signing_template(path.parent, cert=cert, profile=profile, team_id=team_id)
    section.update(cert=template["cert"], profile=template["profile"], team_id=team_id)
    for key in added:
        section[key] = template[key]
    _atomic_write_yaml(path, raw)
    return added


@_locked
def remove_signing_section(path: Path, *, write: bool = True) -> list[str]:
    """Make the paid config at `path` a free one, keeping everything else in it.

    What `--init` does when a paid config exists, the answer to "paid
    membership?" is no, and the user agrees to switch: the mirror of
    `add_signing_section`. Only `signing:` goes; apps, repos,
    `app_store_connect` and every setting stay (an App Store Connect key is
    inert on a free Apple ID, and needed again if they come back). The
    signing files on disk are not touched.

    Nothing is written into the apps. One with no `delivery:` key becomes a
    LiveContainer app, the free default and the only delivery a free Apple ID
    has. One with an explicit `delivery: sideload` is left as written, so
    `--check` names it with its fix and its builds are refused with the
    paid-only sentence, rather than this quietly rewriting what the user
    chose. Their names are returned, for `--init` to say so.

    `write=False` answers what the switch would do (`--init --dry-run`) and
    writes nothing.

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not
    preserved.
    """
    raw = _load_raw(path)
    if not _declares_signing(raw):
        raise ConfigError(f"{path} has no signing: section; it is already a free Apple ID's")
    apps = raw.get("apps")
    if apps is not None and not isinstance(apps, dict):
        raise ConfigError("'apps' must be a mapping of name -> app config")
    sideloads = [
        name for name, entry in (apps or {}).items()
        if isinstance(entry, dict) and str(entry.get("delivery", "")).lower() == "sideload"
    ]
    if write:
        _atomic_write_yaml(path, {k: v for k, v in raw.items() if k != "signing"})
    return sideloads


def free_sideload_notes(path: Path, apps: Collection[str]) -> list[str]:
    """What `--init` says, in a terminal, of `apps`: those a switch to a free
    Apple ID left on Sideload (`remove_signing_section`). The iPhone and
    iPad apps on one line, which a free Apple ID can't build, with the switch
    that fixes them; the Apple TV apps on another, which build through Xcode
    once its setup is done (`FREE_TV_SETUP`), never with that switch, which
    the CLI refuses for them. An app's platform is config.yaml's at `path`;
    one it doesn't list, or a config that doesn't read, counts as an iPhone
    app."""
    try:
        listed = _load_raw(path).get("apps")
    except ConfigError:
        listed = None
    entries = listed if isinstance(listed, dict) else {}

    def on_tv(name: str) -> bool:
        entry = entries.get(name)
        return isinstance(entry, dict) and str(entry.get("platform", "")).lower() == "tvos"

    phones = [name for name in apps if not on_tv(name)]
    tvs = [name for name in apps if on_tv(name)]
    lines = [FREE_SIDELOADS.format(apps=", ".join(phones))] if phones else []
    if tvs:
        lines.append(f"{FREE_TV_SETUP}: {', '.join(tvs)}. {FREE_TV_STATUS}.")
    return lines


def _comment(text: str) -> str:
    """`text` as YAML comment lines. Never `#   `-indented, which is how the
    starter tests find the commented app example, and never split inside a
    word, so a URL stays whole."""
    lines = textwrap.wrap(text, 76, break_long_words=False, break_on_hyphens=False)
    return "".join(f"# {line}\n" for line in lines)


def _free_account_header(path: Path) -> str:
    """The head of a free-Apple-ID starter config at `path`, from the shared
    text above."""
    return (
        _comment(
            "Free Apple ID: there is no signing: section, so Graft only pushes unsigned "
            "IPAs into LiveContainer (delivery: livecontainer). LiveContainer itself is "
            f"installed and refreshed by {FREE_INSTALLERS}. To set it up on the device:"
        )
        + "".join(_comment(f"{n}. {step}") for n, step in enumerate(FREE_DEVICE_STEPS, 1))
        + _comment(
            "With a paid Apple Developer Program membership, "
            f"{paid_upgrade(path, config='this file')}. Then apps can be signed and "
            "sideloaded too."
        )
        + "\n"
    )

#: The tail of the starter config: no apps, and one commented-out entry made of
#: placeholders. `tests/test_starter_config.py` uncomments it and loads it, so
#: it cannot drift out of the shape `AppConfig.from_dict` accepts.
_STARTER_APPS = """\

# Apps to build. Add one with `graft --add-app <App Store URL>` (or
# --add-app-manual), or by hand — an entry looks like this:
#
# apps:
#   example:
#     bundle_id: com.example.app
#     preferred_version: latest
#     delivery: <DELIVERY>
#     tweaks:
#       - some-tweak.deb          # a file in tweaks_dir
#     cyan:
#       display_name: Example
#       keep_bundle_id: true      # some apps tie sign-in to their bundle id
#       strip_extensions: false
#       strip_supported_devices: true
#       compression_level: 6
apps: {}
"""


def _missing_config_hint(path: Path) -> str:
    """How to make the config at `path`: the default one is also the app's,
    whose first run sets it up; any other is made by `--config <it> --init`,
    which the app never opens (`paid_upgrade`'s rule)."""
    if os.path.realpath(path) == os.path.realpath(default_config_path()):
        return "run `graft --init` to create one, or open Graft.app, whose first run sets up your account"
    return f"run `graft --config {shlex.quote(str(path))} --init` to create it"


def _load_raw(path: Path) -> dict[str, Any]:
    if not path.exists():
        raise ConfigError(f"config file not found at {path}", hint=_missing_config_hint(path))
    try:
        raw = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
    except yaml.YAMLError as e:
        raise ConfigError(f"failed to parse {path}: {e}") from e
    except UnicodeDecodeError:
        raise ConfigError(
            f"{path} isn't UTF-8 text, so it can't be read",
            hint="open it in a text editor and save it as UTF-8, or move it aside",
        ) from None
    except OSError as e:
        raise ConfigError(
            f"can't read {path}: {e.strerror or e}",
            hint="check that it is a file you can read, or move it aside",
        ) from None
    if not isinstance(raw, dict):
        raise ConfigError(f"{path} must contain a YAML mapping at the top level")
    return raw


def _entry_url(entry: Any) -> str | None:
    """URL of a repos: list entry — either a bare string or a {url, ...} mapping."""
    if isinstance(entry, str):
        return entry
    if isinstance(entry, dict):
        return entry.get("url")
    return None


@_locked
def add_repo(path: Path, url: str, name: str) -> None:
    """Append a repo to config.yaml's `repos:` list. No-op if `url` is present.

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not preserved.
    """
    raw = _load_raw(path)
    repos = raw.get("repos") or []
    if not isinstance(repos, list):
        raise ConfigError("'repos' must be a list")
    if any(_entry_url(entry) == url for entry in repos):
        return
    repos.append({"url": url, "name": name})
    raw["repos"] = repos
    _atomic_write_yaml(path, raw)


@_locked
def remove_repo(path: Path, url: str) -> None:
    """Remove the repo whose URL matches `url` from config.yaml. No-op if absent.

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not preserved.
    """
    raw = _load_raw(path)
    repos = raw.get("repos") or []
    if not isinstance(repos, list):
        raise ConfigError("'repos' must be a list")
    raw["repos"] = [e for e in repos if _entry_url(e) != url]
    _atomic_write_yaml(path, raw)


@_locked
def set_app_store_connect(path: Path, section: dict[str, Any]) -> None:
    """Write a new key into config.yaml's `app_store_connect:` section
    (`--set-portal`, `--setup-portal`), keeping what was set by hand.

    Merged, not replaced: `section`'s keys win, and everything else already
    there stays — `profile_cache_dir` in particular, which neither writer
    asks about. `device_udids` comes from `section` too, refreshed from App
    Store Connect on every run: the list is the one these writers made, so
    keeping it meant a re-run never saw a newly registered phone and a key
    from another team inherited the old team's devices. The exception is a
    section with `device_udids_pinned: true`, the user's word that the list
    is curated: then the list stays exactly as it is.
    Under the config lock, so the read the merge starts from is the file it
    replaces.

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not preserved.
    """
    raw = _load_raw(path)
    existing = raw.get("app_store_connect")
    existing = existing if isinstance(existing, dict) else {}
    merged = {**existing, **section}
    if _udids_pinned(existing):
        if "device_udids" in existing:
            merged["device_udids"] = existing["device_udids"]
        else:
            merged.pop("device_udids", None)
    raw["app_store_connect"] = merged
    _atomic_write_yaml(path, raw)


@_locked
def set_xcode_tv_team(path: Path, team_id: str) -> None:
    """Write config.yaml's `xcode_tv.team_id`, the opt-in for an Apple TV
    signed through the person's own Xcode, keeping every other key.

    Free accounts only: a paid config signs a TV itself. Under the config
    lock, like every writer; only the `xcode_tv:` section changes.

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not preserved.
    """
    if not mobileprovision.is_team_id(team_id):
        raise ConfigError(
            f"xcode_tv.team_id {team_id!r} is not an Apple team ID",
            hint="a team ID is ten letters and digits, as in ABCDE12345",
        )
    raw = _load_raw(path)
    if _signing_section(raw) is not None:
        raise free_account_required("xcode_tv", path)
    existing = raw.get("xcode_tv")
    existing = existing if isinstance(existing, dict) else {}
    raw["xcode_tv"] = {**existing, "team_id": team_id}
    _atomic_write_yaml(path, raw)


@_locked
def clear_app_store_connect(path: Path) -> dict[str, Any] | None:
    """Remove config.yaml's `app_store_connect:` section (`--clear-portal`).

    Returns the section that was there, or None when there was none — in which
    case the file is not rewritten. The .p8 it named is left where it is: it
    is the user's key, and the setting is all this removes.
    """
    raw = _load_raw(path)
    if "app_store_connect" not in raw:
        return None
    section = raw.pop("app_store_connect")
    _atomic_write_yaml(path, raw)
    return section if isinstance(section, dict) else {}


def read_app_store_connect(raw: dict[str, Any]) -> dict[str, Any] | None:
    """What `--settings` reports about the App Store Connect key, from raw YAML.

    Who the key is (`key_id`, `issuer_id`), where its .p8 is, and whether that
    file is there — never what is in it. None when there is no section, or one
    that is not a mapping (which `load_config` would refuse; this answers for
    the configs it refuses, like the rest of `--settings`).
    """
    section = raw.get("app_store_connect")
    if not isinstance(section, dict) or not section:
        return None
    key_file = section.get("key_file")
    path = _expand(key_file) if key_file else None
    try:
        exists = bool(path and path.is_file())
    except OSError:
        # Python 3.11-3.13's `is_file()` raises PermissionError for a path in
        # a directory the user cannot search. A key graft cannot reach is as
        # good as missing, and `--settings` must answer whatever the path is.
        exists = False
    return {
        "key_id": None if section.get("key_id") is None else str(section["key_id"]),
        "issuer_id": None if section.get("issuer_id") is None else str(section["issuer_id"]),
        "key_file": str(path) if path else None,
        "key_file_exists": exists,
    }


_SLUG_RE = re.compile(r"[^a-z0-9]+")


def slugify_name(text: str) -> str:
    """Reduce a display name to a YAML-key-safe slug.

    Lowercases, strips non-alphanumerics into single underscores, trims leading
    and trailing underscores. Falls back to ``"app"`` if the result is empty.
    """
    lowered = (text or "").lower()
    slug = _SLUG_RE.sub("_", lowered).strip("_")
    return slug or "app"


#: The longest key `app_key` derives. A key names files (the build's
#: `graft-<key>-` work folder among them, where a file name's 255 bytes end),
#: and a name read from an IPA can be `ipa_inspect.MAX_NAME` long.
MAX_APP_KEY = 64


def app_key(name: str, bundle_id: str) -> str:
    """The YAML key an add derives for an app called `name`.

    `slugify_name(name)`, unless the name has no ASCII letter or digit to slug
    (微信, カカオトーク, Яндекс Карты): then the slug of the bundle id's last
    component (`com.example.xin` → `xin`), and only past that `"app"`. Three
    such apps used to be keyed `app`, `app_2` and `app_3`. `add_app` still
    de-duplicates whatever this returns.
    """
    slug = _SLUG_RE.sub("_", (name or "").lower()).strip("_")
    key = slug or slugify_name((bundle_id or "").rsplit(".", 1)[-1])
    return key[:MAX_APP_KEY].rstrip("_") or "app"


# --- apps: mutator envelope ------------------------------------------------
#
# Every app mutator below is a load / guard / mutate / write sandwich over the
# same `apps:` mapping. These four helpers hold the guard text and the reattach
# in one place so the copies can't drift apart again (they already had: the
# "not found" error grew a `hint` in two of the three call sites that raise it).


def _load_apps(path: Path) -> tuple[dict[str, Any], dict[str, Any]]:
    """Load config.yaml and return ``(raw, apps)`` with ``apps`` guarded.

    Pairs with :func:`_commit_apps`. Deliberately *not* a context manager that
    writes on ``__exit__``: ``set_app_options`` has to be able to decide it has
    nothing to do and leave the file alone, and ``add_repo`` relies on the same
    property on the repos side. Since ``_atomic_write_yaml`` round-trips
    through ``yaml.safe_dump``, a write-on-exit envelope would reformat the
    user's config and drop its comments on a call that changed nothing. Keeping
    the write an explicit call makes a no-op a plain ``return``.
    """
    raw = _load_raw(path)
    apps = raw.get("apps") or {}
    if not isinstance(apps, dict):
        raise ConfigError("'apps' must be a mapping of name -> app config")
    return raw, apps


class _Quoted(str):
    """A string `yaml.safe_dump` writes in single quotes (`_quote_store_countries`)."""


yaml.SafeDumper.add_representer(
    _Quoted, lambda dumper, data: dumper.represent_scalar("tag:yaml.org,2002:str", str(data), style="'")
)


def _quote_store_countries(apps: dict[str, Any]) -> None:
    """Make every app's `store_country` a quoted string before it is written.

    Quoted always, not only when YAML needs it: a person copying the line
    for another app then copies the quotes, and `NO` (Norway) never becomes
    a boolean. A `False` that YAML read from an unquoted `NO` goes back as
    `'NO'`, which is what `_store_country` reads it as.
    """
    for entry in apps.values():
        if not isinstance(entry, dict) or "store_country" not in entry:
            continue
        value = entry["store_country"]
        if value is False:
            entry["store_country"] = _Quoted("NO")
        elif isinstance(value, str):
            entry["store_country"] = _Quoted(value)


def _drop_unheld_builds(apps: dict[str, Any]) -> None:
    """Remove every app's `preferred_build` that `_held_build_id` doesn't
    honor (a build of another version, or one that doesn't read as a build),
    and a 2.3 beta's bare `preferred_version_id`. Neither changes what a build
    uses; left in place, a hand edit back to that version would revive the
    old build without anyone choosing it."""
    for entry in apps.values():
        if not isinstance(entry, dict):
            continue
        entry.pop("preferred_version_id", None)
        if "preferred_build" not in entry:
            continue
        version = str(entry.get("preferred_version", "latest"))
        if _held_build_id(entry["preferred_build"], version) is None:
            del entry["preferred_build"]


def _commit_apps(path: Path, raw: dict[str, Any], apps: dict[str, Any]) -> None:
    """Reattach ``apps`` to ``raw`` and write config.yaml atomically.

    The reattach is load-bearing: ``_load_apps`` substitutes a fresh dict when
    the ``apps:`` key is absent or null, so mutating that dict alone would
    write a config with no apps in it.
    """
    _quote_store_countries(apps)
    _drop_unheld_builds(apps)
    raw["apps"] = apps
    _atomic_write_yaml(path, raw)


def _require_app(apps: dict[str, Any], name: str, path: Path) -> Any:
    """Return the raw ``apps[name]`` entry, or raise naming what *is* configured."""
    if name not in apps:
        raise ConfigError(
            f"app {name!r} not found in {path}",
            hint=f"available apps: {', '.join(sorted(apps)) or '(none configured)'}",
        )
    return apps[name]


def _require_app_mapping(apps: dict[str, Any], name: str, path: Path) -> dict[str, Any]:
    """:func:`_require_app` plus the guard that the entry is a patchable mapping.

    ``remove_app`` deliberately stays on the looser :func:`_require_app`:
    deleting a corrupt entry (a bare ``example:`` with no body) has to keep
    working, since deletion is how you'd fix one.
    """
    entry = _require_app(apps, name, path)
    if not isinstance(entry, dict):
        raise ConfigError(f"app {name!r} entry is not a mapping")
    return entry


def free_app_key(taken: Collection[str], name: str) -> str:
    """`name`, or the first of `name_2`, `name_3`, … not in `taken`: the key
    `add_app` writes for `name` when it de-duplicates. One rule for the add and
    for `--inspect-ipa`, which says that key before anything is written, so
    Add App shows the name the add will make."""
    if name not in taken:
        return name
    i = 2
    while f"{name}_{i}" in taken:
        i += 1
    return f"{name}_{i}"


@_locked
def add_app(
    path: Path,
    name: str,
    app_config: dict[str, Any],
    *,
    dedup: bool = False,
) -> str:
    """Append a new app entry to ``config.yaml``'s ``apps:`` mapping.

    Returns the actual key written. When ``dedup`` is False (the default), a
    collision raises ``ConfigError``. When True, the on-disk apps mapping is
    re-checked atomically and a ``_2`` / ``_3`` / ... suffix is appended until
    unique — so two concurrent ``--add-app`` calls can't race past each other
    (the previous in-memory ``_unique_app_name`` snapshot was TOCTOU-prone).

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not
    preserved.
    """
    raw, apps = _load_apps(path)
    if name in apps and not dedup:
        raise ConfigError(f"an app named {name!r} already exists in {path}")
    final_name = free_app_key(apps, name)
    apps[final_name] = app_config
    _commit_apps(path, raw, apps)
    return final_name


@_locked
def set_app_tweaks(path: Path, name: str, tweaks: list[str]) -> None:
    """Replace the `tweaks:` list of an existing app entry.

    Raises ConfigError if the app name doesn't exist on disk. The caller is
    expected to have resolved via cfg.get_app() first; this is the on-disk
    safety net for the rare race where the config was edited externally.

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not
    preserved (same documented limitation as add_app / add_repo).
    """
    raw, apps = _load_apps(path)
    entry = _require_app_mapping(apps, name, path)
    entry["tweaks"] = list(tweaks)
    _commit_apps(path, raw, apps)


@_locked
def attach_tweak(path: Path, name: str, filename: str, *, key: Callable[[str], object]) -> list[str]:
    """Add `filename` to app `name`'s tweaks as they are on disk, in one
    read-modify-write under `config.yaml.lock`, and return the list as
    written. Nothing is written when the app already lists it (`key` is
    `Config.tweak_key`, so a path-form or mis-cased entry counts).

    Not `set_app_tweaks` with a list built from a `Config` loaded earlier:
    that wrote the whole list as this process first read it, undoing a tweak
    another process attached in between.
    """
    raw, apps = _load_apps(path)
    entry = _require_app_mapping(apps, name, path)
    tweaks = _names(entry.get("tweaks"), where=f"app '{name}': tweaks")
    wanted = key(filename)
    if any(key(t) == wanted for t in tweaks):
        return tweaks
    entry["tweaks"] = [*tweaks, filename]
    _commit_apps(path, raw, apps)
    return list(entry["tweaks"])


@_locked
def detach_tweak(path: Path, name: str, filename: str, *, key: Callable[[str], object]) -> list[str]:
    """Drop every entry for `filename` (by `key`) from app `name`'s tweaks
    as they are on disk, in one locked read-modify-write; return the list as
    written. Nothing is written when it isn't listed."""
    raw, apps = _load_apps(path)
    entry = _require_app_mapping(apps, name, path)
    tweaks = _names(entry.get("tweaks"), where=f"app '{name}': tweaks")
    unwanted = key(filename)
    kept = [t for t in tweaks if key(t) != unwanted]
    if kept != tweaks:
        entry["tweaks"] = kept
        _commit_apps(path, raw, apps)
    return kept


def swapped_tweaks(
    entries: list[str], *, key: Callable[[str], object], old_key: object, new_filename: str,
) -> list[str]:
    """`entries` with every reference to the old tweak (`key(entry) ==
    old_key`) replaced by `new_filename` where it stood, then collapsed by
    identity, so an app that already listed the new file after the old one
    gets it once. `cli._repoint`'s rule, and `repoint_tweak`'s."""
    substituted = [new_filename if key(entry) == old_key else entry for entry in entries]
    seen: set[object] = set()
    out: list[str] = []
    for entry in substituted:
        k = key(entry)
        if k in seen:
            continue
        seen.add(k)
        out.append(entry)
    return out


@_locked
def repoint_tweak(
    path: Path, *, key: Callable[[str], object], old_key: object, new_filename: str,
) -> list[str]:
    """Point every app that lists the old tweak at `new_filename`, in **one**
    write under `config.yaml.lock`: `graft --update`'s tweak step
    (`update_tweaks`), which builds the apps it re-points straight afterward
    and must never leave some on the old build and some on the new.

    Returns the apps changed, in config order. Writes nothing when no app
    lists it. `key` is `Config.tweak_key`, so a path-form or mis-cased entry
    for the same file counts.
    """
    raw, apps = _load_apps(path)
    changed: list[str] = []
    for name, entry in apps.items():
        if not isinstance(entry, dict):
            continue
        tweaks = _names(entry.get("tweaks"), where=f"app '{name}': tweaks")
        if not any(key(t) == old_key for t in tweaks):
            continue
        entry["tweaks"] = swapped_tweaks(tweaks, key=key, old_key=old_key, new_filename=new_filename)
        changed.append(name)
    if changed:
        _commit_apps(path, raw, apps)
    return changed


@_locked
def remove_app(path: Path, name: str) -> None:
    """Delete an app entry from ``config.yaml``'s ``apps:`` mapping.

    Touches config only — cached IPAs, archived builds, and the sqlite build
    history are deliberately left alone.

    Raises ConfigError if the app doesn't exist on disk.

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not
    preserved (same documented limitation as add_app / add_repo).
    """
    raw, apps = _load_apps(path)
    _require_app(apps, name, path)
    del apps[name]
    _commit_apps(path, raw, apps)


@_locked
def set_app_options(
    path: Path,
    name: str,
    *,
    preferred_version: str | None = None,
    delivery: str | None = None,
    cyan: dict[str, Any] | None = None,
    lc_bundle_id: str | None = None,
    auto_profile: bool | None = None,
    store_country: str | None = None,
    platform: str | None = None,
) -> None:
    """Patch an existing app entry's options.

    This is a PATCH, not a replace: only the arguments actually passed are
    written. Passing just ``preferred_version`` leaves ``tweaks``,
    ``lc_bundle_id``, and every cyan key untouched. The
    ``cyan`` mapping merges key-by-key into whatever cyan block already exists.

    Calling it with no options (or with an empty ``cyan={}``) is a no-op that
    doesn't rewrite the file — and performs no validation, so an unknown
    ``name`` will not raise in that case.

    ``cyan={"display_name": ""}`` (or whitespace-only) is deliberately NOT the
    same shape of "empty" as ``preferred_version=""`` above: an empty display
    name has an obvious meaning (unset the custom name, fall back to the
    app's key everywhere) rather than a silent footgun, so it DELETES the
    `display_name` key from the merged cyan block instead of writing an empty
    string. Deleting a key that was already absent is a no-op, not an error.

    Raises ConfigError if the app doesn't exist, ``preferred_version`` is
    empty/whitespace, or ``delivery`` is invalid.

    Note: rewrites config.yaml via yaml.safe_dump — YAML comments are not
    preserved (same documented limitation as add_app / add_repo).
    """
    if (preferred_version is None and delivery is None and not cyan
            and lc_bundle_id is None and auto_profile is None and store_country is None
            and platform is None):
        return
    if platform is not None and platform not in PLATFORMS:
        raise ConfigError(f"invalid platform {platform!r} (must be 'ios' or 'tvos')")
    if preferred_version is not None:
        preferred_version = preferred_version.strip()
        if not preferred_version:
            raise ConfigError(
                "preferred_version can't be empty",
                hint="use 'latest' to always fetch the newest release, or pin a version like '21.16.2'",
            )
    if delivery is not None and delivery not in ("sideload", "livecontainer"):
        raise ConfigError(
            f"invalid delivery {delivery!r} (must be 'sideload' or 'livecontainer')"
        )
    raw, apps = _load_apps(path)
    entry = _require_app_mapping(apps, name, path)

    if preferred_version is not None:
        entry["preferred_version"] = preferred_version
        # A version set by hand (Edit App) holds by display version: the build
        # a get by id recorded goes with the version it was the build of.
        entry.pop("preferred_build", None)
    if platform is not None:
        # `ios` is the default, so it is the key's absence. A tvOS app is
        # Sideload only (2.6).
        if platform == "tvos":
            entry["platform"] = "tvos"
            entry["delivery"] = "sideload"
        else:
            entry.pop("platform", None)
    if delivery is not None:
        if delivery != "sideload" and entry.get("platform") == "tvos":
            raise ConfigError(
                f"{name} is an Apple TV app, which Graft installs by Sideload only",
                hint="LiveContainer runs on iPhone and iPad, not Apple TV",
            )
        entry["delivery"] = delivery
    if store_country is not None:
        # Already checked and mapped by the caller (`storefronts.given`);
        # `_commit_apps` quotes it.
        entry["store_country"] = store_country
    if lc_bundle_id is not None:
        # "" clears the pin, the way an emptied display_name clears that.
        if lc_bundle_id.strip():
            entry["lc_bundle_id"] = lc_bundle_id.strip()
        else:
            entry.pop("lc_bundle_id", None)
    if auto_profile is not None:
        # Off is the default, so it is the key's absence rather than `false`.
        if auto_profile:
            entry["auto_profile"] = True
        else:
            entry.pop("auto_profile", None)
    if cyan:
        existing = entry.get("cyan")
        merged = dict(existing) if isinstance(existing, dict) else {}
        merged.update(cyan)
        # An emptied display_name unsets it rather than blanking the app: every
        # GUI call site falls back to `app.displayName ?? app.name`, and ""
        # is non-nil, so writing "" would win that coalesce and render blank
        # everywhere with no way to restore "unset" from the GUI. Only act
        # when THIS update explicitly touched display_name — an update to
        # unrelated cyan keys must never reach in and delete an existing,
        # non-empty display name that wasn't part of the request.
        if "display_name" in cyan:
            dn = cyan["display_name"]
            if dn is None or (isinstance(dn, str) and not dn.strip()):
                merged.pop("display_name", None)
        # A None removes the key: an advanced field's `""` and `{}` (`cli._advanced_updates`),
        # so a cleared field reads exactly as one never set (spec §3).
        for key in [k for k, v in cyan.items() if v is None]:
            merged.pop(key, None)
        entry["cyan"] = merged

    _commit_apps(path, raw, apps)


@_locked
def swap_preferred_version(
    path: Path, name: str, *,
    expected: tuple[str, str | None], new: tuple[str, str | None],
) -> tuple[str, str | None]:
    """Set app `name`'s hold to `new`, a (`preferred_version`, version id)
    pair, but only if the file still says `expected`; return what it said
    (`("latest", None)` when unset, as `AppConfig` reads it: a
    `preferred_build` of another version is no build, `_held_build_id`).

    Read and written under the config lock, so nothing lands between the
    look and the write. For a change that was decided against a config read
    earlier (`appstore.hold`, after a download that may have taken minutes):
    when the hold is no longer what it was then, someone changed it since (Edit
    App, or another get), and that later choice is kept. Writes nothing when
    it already says `new`. The two keys are written together: an id is
    written as `preferred_build: {version, version_id}`, and an id of None,
    or `latest`, removes `preferred_build`.
    """
    raw, apps = _load_apps(path)
    entry = _require_app_mapping(apps, name, path)
    version = str(entry.get("preferred_version", "latest"))
    found = (version, _held_build_id(entry.get("preferred_build"), version))
    if found == expected and found != new:
        new_version, new_id = new
        entry["preferred_version"] = new_version
        if new_id is None or new_version == "latest":
            entry.pop("preferred_build", None)
        else:
            entry["preferred_build"] = {"version": new_version, "version_id": new_id}
        _commit_apps(path, raw, apps)
    return found


@dataclass(frozen=True)
class _Setting:
    """One globally-editable setting: where it lives, and what its value means.

    `kind` and `empty` live here rather than as branches inside `set_settings`
    because both questions have to be answered for *every* setting, and an
    if-chain answers them only for the keys it names — a sixth setting added
    below would inherit whatever the last branch did by falling off the end.
    That is not hypothetical: the next candidate is
    `signing.cert_password_env`, which holds an env-var *name*, and the chain
    this replaced would have `~`-expanded it into a filesystem path without a
    word. Registering a setting now means choosing both answers.
    """

    #: Where the value lives in config.yaml. Nested for `signing.*`.
    path: tuple[str, ...]
    #: How the value is typed: a non-negative count validated by
    #: `_archive_keep`, a filesystem path (`~` expanded on write), or free text
    #: stored exactly as given.
    kind: Literal["count", "path", "text"]
    #: What an empty string means on write: remove the key, or refuse. Not
    #: consulted for `count`, which can never receive one.
    empty: Literal["unset", "reject"]


# Global settings the GUI can write. Declared as data rather than an if-chain
# so the CLI, the reader, the writer and the event's `changed` list cannot
# drift from each other — the same reason APP_OPTION_FIELDS exists.
SETTINGS: dict[str, _Setting] = {
    "default_device_udid": _Setting(("default_device_udid",), "text", "unset"),
    "archive_keep": _Setting(("archive_keep",), "count", "reject"),
    "signing_cert": _Setting(("signing", "cert"), "path", "reject"),
    "signing_profile": _Setting(("signing", "profile"), "path", "reject"),
    "signing_team_id": _Setting(("signing", "team_id"), "text", "reject"),
    # Apple TV (2.6): the default Apple TV, and the tvOS profile tvOS apps
    # sign with by default. Both optional, so empty unsets them.
    "default_tv_udid": _Setting(("default_tv_udid",), "text", "unset"),
    "signing_tvos_profile": _Setting(("signing", "tvos_profile"), "path", "unset"),
}


def _dig(raw: dict[str, Any], path: tuple[str, ...]) -> Any:
    """The value at `path`, or None if any level is absent or not a mapping."""
    node: Any = raw
    for key in path:
        if not isinstance(node, dict):
            return None
        node = node.get(key)
    return node


def read_settings(path: Path) -> dict[str, Any]:
    """The settings `set_settings` can write, read straight out of the YAML.

    Deliberately NOT via `load_config`. That validates the whole document and
    raises when `signing:` is missing a key — which is exactly the state the
    editor exists to repair, so routing the read through it made the pane inert
    on every config that needed it. Reading raw means a half-filled signing
    block reports the fields it has and `None` for the ones it doesn't, which
    is what a repair surface should show.

    Values are coerced to `str` (except the count) because YAML types what it
    finds: `default_device_udid: no` is a bool under YAML 1.1, and an all-digit
    legacy UDID is an int. Both used to reach the GUI as a non-string, fail to
    decode, and be dropped by a `try?` that turns the entire editor into
    "Couldn't read your settings." with nothing said about why.
    """
    raw = _load_raw(path)
    payload: dict[str, Any] = {}
    for key, setting in SETTINGS.items():
        value = _dig(raw, setting.path)
        if setting.kind == "count":
            payload[key] = _readable_count(value)
        else:
            payload[key] = None if value is None else str(value)
    return payload


def _readable_count(value: Any) -> int | None:
    """`archive_keep` as the pane should show it, or None when it is unreadable.

    Deliberately *not* a fallback to `DEFAULT_ARCHIVE_KEEP`. `_archive_keep`
    raises on the same document — on purpose, because the value drives a
    destructive prune — so quietly substituting the default here displayed a
    confident `2` for a config that every build refuses to run. Showing a value
    that is not on disk is the exact failure the `changed` reconciliation was
    built to prevent, so this reports "can't read it" and lets the pane say so.

    Sharing `_archive_keep` rather than re-deriving the rule is the other half:
    the lenient reader and the strict loader now disagree only about what to do
    with a bad value, never about which values are bad.
    """
    try:
        return _archive_keep(value)
    except ConfigError:
        return None


@_locked
def set_settings(path: Path, **values: Any) -> list[str]:
    """Patch global settings in config.yaml. Returns the keys actually written.

    A PATCH like `set_app_options`: only the names passed are touched, and a
    call with nothing to do rewrites no file. The return value is what lets the
    GUI reconcile — it asks for a set of fields and refuses to report success
    for any it requested that didn't come back, the same guard
    `ConfigStore.updateAppOptions` already applies to `app-updated`.

    Empty strings are meaningful and differ by field — `SETTINGS` says which is
    which. `default_device_udid=""` UNSETS it, because "no default, ask the CLI
    to pick" is a real choice a user makes from a picker with a blank row. The
    signing fields refuse it: a build cannot sign without them, and letting the
    GUI blank one from a text field that lost focus would turn a working config
    into a broken one.

    Paths are expanded (`~`) but deliberately NOT required to exist. A user
    pointing at a cert they are about to create, or one on a volume that is not
    mounted right now, is not an error to make at write time — `--check` is
    what reports it, and it already does.

    A `signing_*` field on a free-Apple-ID config (no `signing:` section) is
    refused, not written. Writing one would create a section with one key of
    four, which `load_config` rejects — every other verb would then fail on a
    config that worked a moment ago. And completing it with defaults would be
    worse: it switches the config to paid mode as a side effect of one text
    field, which turns every app without a `delivery:` key from livecontainer
    into sideload. Becoming paid is `graft --init`, or a whole `signing:`
    section added on purpose.
    """
    unknown = sorted(set(values) - set(SETTINGS))
    if unknown:
        raise ConfigError(
            f"unknown setting(s): {', '.join(unknown)}",
            hint=f"known settings: {', '.join(sorted(SETTINGS))}",
        )
    signing_keys = sorted(
        key for key, value in values.items()
        if value is not None and SETTINGS[key].path[0] == "signing"
    )
    # `_declares_signing`, not `_signing_section`: a `signing:` that is not a
    # mapping is a paid config being repaired, and the writer below replaces
    # it with one, as it always did.
    if signing_keys and not _declares_signing(_load_raw(path)):
        flags = ", ".join("--" + key.replace("_", "-") for key in signing_keys)
        raise paid_account_required(flags, path)

    cleaned: dict[str, Any] = {}
    for key, value in values.items():
        if value is None:
            continue
        setting = SETTINGS[key]
        if setting.kind == "count":
            try:
                count = int(value)
            except (TypeError, ValueError):
                raise ConfigError(f"{key} must be a whole number, got {value!r}") from None
            # Through `_archive_keep`, so the write is validated by the same
            # rule the loader applies on the way back in — including its hint
            # that 0 is a real choice. Refusing 0 meant a user already running
            # 0 could nudge the stepper once and never get back to it.
            cleaned[key] = _archive_keep(count)
            continue
        text = str(value).strip()
        if not text:
            if setting.empty == "unset":
                # Written as an explicit None so the writer below removes the
                # key rather than storing "", which `select_device` would then
                # treat as a udid.
                cleaned[key] = None
                continue
            raise ConfigError(
                f"{key} can't be empty",
                hint="a build can't sign without it; run --check to see what's missing",
            )
        if key == "signing_team_id" and not mobileprovision.is_team_id(text):
            # The same check as a team read off a profile: the team becomes
            # the Keychain account `--set-p12-password` writes through
            # `security -i`, so a crafted one is refused here, not quoted later.
            raise ConfigError(
                f"{text!r} isn't an Apple team ID" if len(text) <= 40
                else "that isn't an Apple team ID",
                hint="an Apple team ID is 10 capital letters and digits, as "
                "developer.apple.com shows under Membership",
            )
        cleaned[key] = str(_expand(text)) if setting.kind == "path" else text

    if not cleaned:
        return []

    raw = _load_raw(path)
    for key, value in cleaned.items():
        *parents, leaf = SETTINGS[key].path
        target = raw
        for parent in parents:
            existing = target.get(parent)
            target[parent] = existing if isinstance(existing, dict) else {}
            target = target[parent]
        if value is None:
            target.pop(leaf, None)
        else:
            target[leaf] = value
    _atomic_write_yaml(path, raw)
    return sorted(cleaned)
