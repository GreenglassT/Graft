"""Wrap the `cyan` (pyzule-rw) subprocess for tweak injection."""

from __future__ import annotations

import plistlib
import re
import shutil
import subprocess
import tempfile
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from . import app_icons, app_options, archive_links, ipa_inspect, macho, tools, tweak_sources
from .child_env import BUNDLED_OPENSSL_CONF, child_env
from .config import AppConfig, Config, CyanOptions
from .errors import CyanError, IPAInspectionError

# Pinned to the release Graft is tested with (cyan 1.4.4), by the commit its tag
# points at rather than by the tag: a tag can be moved, and a tag archive moves
# with it, while a commit's archive cannot change. Neither the moving main
# branch nor a retagged release can reach a fresh install this way.
CYAN_V1_4_4_COMMIT = "04a40f2aa65ec9cb36127f74d52ae4ef71377c50"
CYAN_INSTALL_COMMAND = (
    "pipx install --force "
    f"https://github.com/asdfzxcvbn/pyzule-rw/archive/{CYAN_V1_4_4_COMMIT}.zip"
)


#: Set in cyan's environment on top of `child_env`. cctools-port's
#: install_name_tool, which a cyan whose helpers were built from source runs,
#: re-signs each ARM file it changes with `system("codesign -s - -f <path>")`,
#: the path unquoted, so a tweak or app file name holding `;cmd` ran `cmd`.
#: Graft.app's copy is built with that hook compiled out
#: (bundle/patches/cctools-port-no-fake-sign.patch); NO_CODESIGN is the hook's
#: own off switch, kept as a second layer.
CYAN_ENV = {"NO_CODESIGN": "1"}


@dataclass
class CyanResult:
    output_ipa: Path
    stdout: str
    stderr: str


_MISSING_LIB_RE = re.compile(r'Library not loaded:\s+([^\s"\']+)')

_BAD_DEB_RE = re.compile(r"couldn'?t extract\s+([^\s]+)", re.IGNORECASE)

#: Terminal escape sequences: CSI (color, `ESC[96m`; erase, `ESC[K`), OSC
#: (`ESC]…BEL` or `ESC]…ESC\\`, window titles and links), character-set
#: designations (`ESC(B`), and the two-byte forms. cyan colors its counts for
#: a terminal whether or not it has one.
_ANSI_RE = re.compile(
    r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[ -/]+[0-~]|[@-Z\\-_])"
)


def strip_ansi(text: str) -> str:
    """`text` without terminal escape sequences.

    cyan's output is printed to a human, emitted as `log` events for the app's
    build log, and quoted in an error's hint. Its color codes rode through
    all three, so the app showed `changed [96m41[0m localized names`. Stripped
    once, where the output enters graft.
    """
    return _ANSI_RE.sub("", text)


#: What cyan's `-d` doesn't set and Files needs: with only `-d`, nothing showed
#: in Files › On My iPhone (phase 0, Sideload). Merged through `-l`.
DOCUMENTS_IN_PLACE = "LSSupportsOpeningDocumentsInPlace"


def plist_to_merge(opts: CyanOptions) -> dict[str, Any]:
    """What `-l` merges into Info.plist: the app's keys, and
    `DOCUMENTS_IN_PLACE` when Show its Documents in Files is on."""
    merged = dict(opts.info_plist)
    if opts.enable_documents:
        merged[DOCUMENTS_IN_PLACE] = True
    return merged


def _plist_bytes(data: dict[str, Any], *, what: str, app: str) -> bytes:
    """`data` as an XML plist, or a `CyanError` naming `what` when plistlib
    can't write it. The checks refuse such a value (`app_options.plist_value`);
    one that reached `CyanOptions` some other way stops the build in words."""
    try:
        return plistlib.dumps(data, fmt=plistlib.FMT_XML, sort_keys=True)
    except (ValueError, TypeError, OverflowError) as e:
        raise CyanError(
            f"the {what} for {app} can't be written as a plist: {e}",
            hint="fix them in Edit App › Modifications, or in the app's `cyan:` block in config.yaml",
        ) from None


def _plist_file(workdir: Path | None, name: str, data: dict[str, Any], *, what: str,
                app: str) -> str:
    """`data` as a plist file for cyan in `workdir`; with no `workdir` (a dry
    run) a placeholder naming it, and nothing written. Made either way, so a
    dry run refuses what a real run would."""
    body = _plist_bytes(data, what=what, app=app)
    if workdir is None:
        return f"<{name}>"
    path = workdir / name
    path.write_bytes(body)
    return str(path)


def dry_run_plists(opts: CyanOptions) -> str:
    """What a dry run prints after the command: each plist cyan would get."""
    out = ""
    for name, data in (("info-plist-keys.plist", plist_to_merge(opts)),
                       ("entitlements.plist", opts.export_entitlements)):
        if data:
            out += f"\n{name}:\n" + plistlib.dumps(data, fmt=plistlib.FMT_XML, sort_keys=True).decode()
    return out


def _icon_file(app: AppConfig) -> Path:
    """Graft's copy of the app's icon, or a `CyanError` before cyan runs when
    it's gone (spec §8: like a missing tweak)."""
    assert app.cyan.icon is not None
    path = app_icons.path_of(app.cyan.icon)
    if not path.is_file():
        raise CyanError(
            f"the icon file for {app.name} is missing: {path}",
            hint="choose it again in Edit App › General, or remove `icon:` from the app's "
            "`cyan:` block in config.yaml",
        )
    return path


def _refuse_extra_args_overlap(app: AppConfig) -> None:
    """Stop the build when a hand edit left `cyan.extra_args` passing a flag
    a set advanced field passes too: cyan takes the last value, `extra_args`'
    (spec §3). `--set-app-options` refuses the same before it writes."""
    for name in app_options.FIELDS:
        if not app_options.is_set(getattr(app.cyan, name)):
            continue
        entry = app_options.extra_args_overlap(name, app.cyan.extra_args)
        if entry is not None:
            raise CyanError(
                f"cyan.extra_args for {app.name} passes {entry}, which sets {name} too: cyan "
                "would take the extra_args value",
                hint=f"remove {entry!r} from the app's cyan.extra_args in config.yaml, or clear {name}",
            )


#: Why an Apple TV app takes no tweaks (2.6, Decision 6). A tweak built for
#: tvOS (its dylib's LC_BUILD_VERSION saying so) could be allowed later.
TWEAKS_NOT_ON_TVOS = "Tweaks are built for iPhone and iPad; they don't load in an Apple TV app."


def installed_bundle_id(app: AppConfig) -> str:
    """The bundle id a build of `app` installs under: its own, or with Keep
    bundle id off, `new_bundle_id` else `<bundle id>.plus` (cyan's `-b`).
    A `-b` in `extra_args` comes after this one and wins: `renamed_bundle_id`."""
    if app.cyan.keep_bundle_id:
        return app.bundle_id
    return app.cyan.new_bundle_id or f"{app.bundle_id}.plus"


def build_command(
    cfg: Config,
    app: AppConfig,
    input_ipa: Path,
    output_ipa: Path,
    *,
    workdir: Path | None = None,
) -> list[str]:
    """Build the cyan argv from app config.

    `app.cyan` is what this build uses: `_build_one` hands over
    `app_options.for_target`'s copy. `workdir` is where the `-l` and `-x`
    plists are written; None, a dry run, renders a placeholder for each and
    writes nothing."""
    if app.platform == "tvos" and app.tweaks:
        # Decision 6: no tweaks on tvOS in this version.
        raise CyanError(TWEAKS_NOT_ON_TVOS,
                        hint="detach them from the app in its Tweaks list, then build again")
    tweak_paths: list[str] = []
    missing: list[str] = []
    odd: list[str] = []
    for t in app.tweaks:
        p = cfg.tweak_path(t)
        if not p.exists():
            missing.append(str(p))
        elif not p.is_file():
            # A FIFO, a socket or a folder: cyan would wait on a FIFO forever.
            odd.append(str(p))
        tweak_paths.append(str(p))
    if missing:
        raise CyanError(
            "missing tweak files: " + ", ".join(missing),
            hint=f"download them and place under {cfg.tweaks_dir}",
        )
    if odd:
        raise CyanError(
            "attached tweaks that aren't files: " + ", ".join(odd),
            hint=f"put the .deb or .dylib itself under {cfg.tweaks_dir} in their place",
        )
    _refuse_extra_args_overlap(app)

    # The resolved binary (`tools.resolve`); a bare "cyan" only when there is
    # none, which a dry run still renders and `run_cyan` refuses.
    cyan = str(tools.resolve("cyan").path or "cyan")
    cmd: list[str] = [cyan, "-i", str(input_ipa), "-o", str(output_ipa)]
    if tweak_paths:
        cmd += ["-f", *tweak_paths]
    opts = app.cyan
    if opts.display_name:
        cmd.append(f"-n={opts.display_name}")  # one token: a name starting "-" is not an option
    if opts.app_version:
        cmd += ["-v", opts.app_version]
    if opts.minimum_ios:
        cmd += ["-m", opts.minimum_ios]
    if opts.icon:
        cmd += ["-k", str(_icon_file(app))]
    merged = plist_to_merge(opts)
    if merged:
        cmd += ["-l", _plist_file(workdir, "info-plist-keys.plist", merged,
                                  what="Info.plist keys", app=app.name)]
    if opts.export_entitlements:
        cmd += ["-x", _plist_file(workdir, "entitlements.plist", opts.export_entitlements,
                                  what="entitlements", app=app.name)]
    if opts.strip_supported_devices:
        cmd.append("-u")
    if opts.strip_extensions:
        cmd.append("-e")
    if not opts.keep_bundle_id:
        cmd += ["-b", installed_bundle_id(app)]
    # A Watch app names its companion's bundle id
    # (WKCompanionAppBundleIdentifier), which -b leaves alone, so iOS refuses
    # the renamed IPA with InvalidCompanionAppBundleIdentifier. A Watch app
    # cannot install under a renamed companion, so it goes; and it goes when
    # Remove the Apple Watch app is on. Once, whichever asked.
    # (-e removes PlugIns/Extensions only; the Watch app needs -w.)
    if removes_watch(opts) and not _watch_flag_given(opts):
        cmd.append("-w")
    if opts.enable_documents:
        cmd.append("-d")
    if opts.export_fakesign:
        cmd.append("-s")
    if opts.thin:
        cmd.append("-q")
    if opts.compression_level is not None:
        cmd += ["-c", str(opts.compression_level)]
    cmd.extend(opts.extra_args)
    return cmd


#: What cyan takes out of a .deb, by file name (`tbhutils.extract_deb`).
_CYAN_TAKES = (".dylib", ".framework", ".appex", ".bundle")
#: Of those, what does something in the app: injected (`.dylib`,
#: `.framework`) or an app extension (`.appex`). A `.bundle` is copied in
#: and nothing loads it.
_DOES_SOMETHING = (".dylib", ".framework", ".appex")


def _taken_from_deb(names: list[str]) -> set[str]:
    """The file names cyan takes from a .deb whose data is `names` (regular
    files only: `deb.data_names` leaves links out, and cyan skips them).

    cyan globs every `.dylib`, `.appex`, `.bundle` and `.framework` at any
    depth and skips one whose path has `.bundle` or `.framework` twice (a
    bundle inside another): each component of each file's path is asked the
    same.
    """
    taken: set[str] = set()
    for name in names:
        parts = name.split("/")
        for i, part in enumerate(parts):
            if not part.endswith(_CYAN_TAKES):
                continue
            prefix = "/".join(parts[: i + 1])
            if prefix.count(".bundle") > 1 or prefix.count(".framework") > 1:
                continue
            taken.add(part)
    return taken


def injection_warnings(cfg: Config, app: AppConfig) -> list[str]:
    """What cyan would do with `app`'s tweaks without a word, said.

    - A .deb that brings nothing that does something in the app (a theme,
      a package of only dependencies, a tweak whose dylib is a link): cyan
      injects nothing from it, and the build was green.
    - Two tweaks bringing the same file name: cyan keeps one by name, so the
      app gets only one of them.

    A .deb whose data can't be read (`deb.data_names` None) says nothing:
    that's "can't tell". Warnings, not refusals: a build with one of these
    still builds what it can.
    """
    from . import deb

    owners: dict[str, list[str]] = {}
    out: list[str] = []
    for entry in app.tweaks:
        path = cfg.tweak_path(entry)
        # Not a regular file (a FIFO, a folder, a missing one): skipped, and
        # left to `build_command`'s refusal. Opened, a FIFO blocks until
        # something writes to it.
        if not path.is_file():
            continue
        if path.suffix == ".deb":
            names = deb.data_names(path)
            if names is None:
                continue
            label = deb.control_fields(path).get("name") or path.name
            taken = _taken_from_deb(names)
            if not any(t.endswith(_DOES_SOMETHING) for t in taken):
                out.append(
                    f"{label} has nothing Graft can inject: it has no .dylib or .framework, so "
                    "it does nothing in the app (a theme or a package of only dependencies "
                    "doesn't)."
                )
        elif path.suffix in (".dylib", ".framework"):
            label, taken = path.name, {path.name}
        else:
            continue
        for name in sorted(taken):
            if label not in owners.setdefault(name, []):
                owners[name].append(label)
    for name, labels in owners.items():
        if len(labels) > 1:
            who = ", ".join(labels[:-1]) + f" and {labels[-1]}"
            each = "both" if len(labels) == 2 else "all"
            out.append(f"{who} {each} have {name}: the app gets only one of them.")
    return out


def renamed_bundle_id(app: AppConfig) -> str:
    """The bundle id cyan gives the app: the last `-b` in `extra_args`,
    which come after Graft's own options and so win (`cyan_flags`); else its
    own with Keep bundle ID on, else `new_bundle_id`, else `<bundle id>.plus`
    (`build_command`'s `-b`)."""
    from . import cyan_flags

    return cyan_flags.last_value(app.cyan.extra_args, "-b") or installed_bundle_id(app)


def bundle_ids_unknowable(app: AppConfig) -> bool:
    """Whether `extra_args` may set a bundle id Graft can't read: a .cyan
    file (`-z`, `--cyan`), a plist merged into Info.plist (`-l`), or a `-b`
    with no value."""
    from . import cyan_flags

    args = app.cyan.extra_args
    return cyan_flags.given(args, "-z", "-l") or any(
        not v for v in cyan_flags.values(args, "-b")
    )


def written_bundle_ids(app: AppConfig, ipa: Path | None) -> list[str]:
    """Every bundle id a build of `app` from `ipa` will have, which the
    signing profile must cover: the app's (`renamed_bundle_id`), then each
    app extension's (`Payload/X.app/*/*.appex`, where cyan's `-b` renames
    them, swapping the app's old id for the new one), unless they are
    stripped (`-e`). The extensions only when `ipa` can be read."""
    import plistlib
    import zipfile

    from . import cyan_flags

    main = renamed_bundle_id(app)
    out = [main]
    # `-e` in any spelling cyan takes (`--remove-extensions`, `-ue`), and
    # `-g`, which removes the encrypted ones: which those are can't be told
    # here, so none is counted rather than refuse over one cyan removes.
    stripped = app.cyan.strip_extensions or cyan_flags.given(app.cyan.extra_args, "-e", "-g")
    if ipa is None or stripped:
        return out
    try:
        with zipfile.ZipFile(ipa) as zf:
            infos = zf.infolist()
            own = next((i for i in infos if i.filename.startswith("Payload/")
                        and i.filename.endswith(".app/Info.plist") and i.filename.count("/") == 2),
                       None)
            original = plistlib.loads(zf.read(own)).get("CFBundleIdentifier") if own else None
            for info in infos:
                parts = info.filename.split("/")
                if (len(parts) == 5 and parts[0] == "Payload" and parts[1].endswith(".app")
                        and parts[3].endswith(".appex") and parts[4] == "Info.plist"
                        and info.file_size <= 1024 * 1024):
                    bundle_id = plistlib.loads(zf.read(info)).get("CFBundleIdentifier")
                    if not isinstance(bundle_id, str) or not bundle_id:
                        continue
                    if main != app.bundle_id and isinstance(original, str) and original:
                        bundle_id = bundle_id.replace(original, main)
                    if bundle_id not in out:
                        out.append(bundle_id)
    except Exception:
        return [main]
    return out


def removes_watch(opts: CyanOptions) -> bool:
    """Whether cyan is told to remove the Watch app (`-w`): for a renamed
    bundle id (`keep_bundle_id: false`), for Remove the Apple Watch app, or by
    the user in `extra_args`. Its extensions are then not on the device, and
    nothing should be said about what they ask for (`capabilities.missing_for`)."""
    return not opts.keep_bundle_id or opts.remove_watch_app or _watch_flag_given(opts)


def _watch_flag_given(opts: CyanOptions) -> bool:
    """Whether `extra_args` passes `-w` however cyan's argparse reads it: in a
    run of short flags (`-uw`) or a long prefix (`--no-wat`), not only as is."""
    from . import cyan_flags

    return cyan_flags.given(opts.extra_args, "-w")


def run_cyan(
    cfg: Config,
    app: AppConfig,
    input_ipa: Path,
    output_ipa: Path,
    *,
    dry_run: bool = False,
) -> CyanResult:
    """Run cyan and return its output. Translates known errors into hints.

    Refuses first, before cyan runs (not on a dry run, which runs nothing):
    an IPA with a link that could lead outside its app (`IPAValidationError`),
    or a .deb with one that could lead outside it (`TweakFileError`).
    """
    # First for its refusals (a missing tweak or icon) and a dry run's text;
    # the real run builds it again below, writing its plists into cyan's
    # scratch folder.
    cmd = build_command(cfg, app, input_ipa, output_ipa)
    if dry_run:
        return CyanResult(output_ipa=output_ipa, stdout=" ".join(cmd) + dry_run_plists(app.cyan),
                          stderr="")
    resolved = tools.resolve("cyan")
    if not resolved.found:
        raise CyanError("cyan not found in PATH", hint=CYAN_INSTALL_COMMAND)
    # Graft.app's cyan runs Graft.app's ldid, which links the bundled
    # libcrypto: no OpenSSL configuration file for it (review 2.0, bundle #7).
    # A cyan from PATH runs its own tools, with the user's environment.
    openssl = BUNDLED_OPENSSL_CONF if resolved.source == tools.SOURCE_BUNDLED else {}

    # cyan's unzip and tar restore the links in what they unpack, and cyan
    # then copies, moves and zips through them, so each is checked here,
    # right before cyan, whatever checked it on its way in: an IPA staged and
    # a tweak added before Graft looked at their links are covered too.
    archive_links.refuse_ipa(input_ipa)
    for t in app.tweaks:
        path = cfg.tweak_path(t)
        if archive_links.is_deb(path):
            tweak_sources.refuse_unsafe_deb(path, path.name)

    output_ipa.parent.mkdir(parents=True, exist_ok=True)
    # cyan unpacks the IPA into a `tempfile.TemporaryDirectory()`, which is
    # only removed when cyan exits normally; a Stop kills it and left the
    # unpacked app (hundreds of MB) in the system temp folder. Its TMPDIR is
    # a private folder beside the output, inside the build's work dir: removed
    # here once cyan is gone (subprocess.run waits for the child it kills),
    # and by the build's own cleanup if this process is killed outright.
    # The `-l` and `-x` plists go in the same folder, and go with it.
    scratch = Path(tempfile.mkdtemp(prefix=".cyan-tmp-", dir=output_ipa.parent))
    try:
        # And what cyan's unzip writes: each member exactly its declared size,
        # and all of them within the room on the volume of the folder it
        # unpacks into, this scratch folder (its TMPDIR), wherever the output
        # is. Stage 2.5's unpacked copy is gone by now (`_verb_build_apps`).
        archive_links.refuse_ipa_unpacking(input_ipa, scratch)
        cmd = build_command(cfg, app, input_ipa, output_ipa, workdir=scratch)
        try:
            proc = subprocess.run(
                cmd, capture_output=True, text=True,
                env=child_env({"TMPDIR": f"{scratch}/", **CYAN_ENV, **openssl}),
            )
        except FileNotFoundError as e:  # gone since it was resolved
            raise CyanError(
                "cyan not found in PATH",
                hint=CYAN_INSTALL_COMMAND,
            ) from e
    finally:
        shutil.rmtree(scratch, ignore_errors=True)

    stdout, stderr = strip_ansi(proc.stdout or ""), strip_ansi(proc.stderr or "")
    combined = stdout + "\n" + stderr
    if proc.returncode != 0 or not output_ipa.exists():
        _raise_translated(combined, proc.returncode)
    verify_applied(output_ipa, app.cyan, output=combined)

    return CyanResult(output_ipa=output_ipa, stdout=stdout, stderr=stderr)


#: What cyan 1.4.4 prints when an option did nothing, exiting 0 all the same
#: (spec §2), the field it was for, and what Graft says.
_SOFT_FAILURES: tuple[tuple[str, str, str], ...] = (
    ("pillow is not installed", "icon",
     "cyan didn't change the icon: the cyan in use has no Pillow (a cyan from PATH?)"),
    ("couldn't parse", "info_plist",
     "cyan didn't set the Info.plist keys: it couldn't read the file Graft gave it"),
    ("failed to merge new entitlements", "export_entitlements",
     "cyan didn't add the entitlements: ldid refused them"),
)
#: The hint, in the app's words (it runs Graft.app's own cyan) and Terminal's.
_VERIFY_HINT = (
    "Graft.app's own cyan has everything these options need; if this happens again, "
    "download Graft again"
)
_VERIFY_CLI_HINT = (
    "Graft.app's own cyan has everything these options need; a cyan from PATH may not. "
    "`graft --check` names the cyan this graft runs"
)


def _as_cyan_set_it(found: Any, asked: Any) -> bool:
    """Whether cyan counts `found` as `asked` already set. Its `Plist.change`
    (`-l` and `-d`) leaves a key whose value is `==` the one asked in Python's
    sense, which takes `1 == True == 1.0`, inside a dict or a list too, and
    says it changed nothing. So strictly the same value, or one cyan left for
    being equal, is applied; anything else is a value cyan didn't write."""
    return app_options.same_value(found, asked) or bool(found == asked)


def verify_applied(output_ipa: Path, opts: CyanOptions, *, output: str) -> None:
    """Fail the build, before it's signed or archived, when cyan exited 0
    without doing what Graft asked (spec §9.4): one of its three soft-failure
    lines for an option Graft passed, or an output whose Info.plist,
    icon files, Watch folder or main binary's entitlements say otherwise.
    `opts` is what this build passed (`app_options.for_target`'s copy). With
    nothing new asked, the output isn't opened."""
    merged = plist_to_merge(opts)
    asked = {"icon": bool(opts.icon), "info_plist": bool(merged),
             "export_entitlements": bool(opts.export_entitlements)}
    for line, name, message in _SOFT_FAILURES:
        if asked[name] and line in output:
            raise CyanError(message, hint=_VERIFY_HINT, cli_hint=_VERIFY_CLI_HINT)
    if not (opts.app_version or opts.minimum_ios or opts.icon or merged
            or opts.export_entitlements or opts.remove_watch_app):
        return
    try:
        info, app_dir, names = ipa_inspect.read_info_dict(output_ipa)
    except IPAInspectionError as e:
        raise CyanError(f"cyan's output couldn't be read: {e.message}", hint=_VERIFY_HINT,
                        cli_hint=_VERIFY_CLI_HINT) from e
    problems: list[str] = []
    if opts.app_version:
        for key in ("CFBundleShortVersionString", "CFBundleVersion"):
            if str(info.get(key)) != opts.app_version:
                problems.append(f"the version ({key} is {info.get(key)!r}, not {opts.app_version})")
    if opts.minimum_ios and str(info.get("MinimumOSVersion")) != opts.minimum_ios:
        problems.append(f"the minimum iOS (it is {info.get('MinimumOSVersion')!r})")
    if opts.icon and not _icons_in_place(info, app_dir, names):
        problems.append("the icon")
    if opts.enable_documents:
        for key in ("UIFileSharingEnabled", "UISupportsDocumentBrowser", DOCUMENTS_IN_PLACE):
            if not _as_cyan_set_it(info.get(key), True):
                problems.append(f"Show its Documents in Files ({key})")
    for key, value in opts.info_plist.items():
        if not _as_cyan_set_it(info.get(key), value):
            problems.append(key)
    if opts.remove_watch_app and any(n.startswith(f"{app_dir}Watch/") for n in names):
        problems.append("the Apple Watch app (Watch/ is still there)")
    if opts.export_entitlements:
        problems += _entitlement_problems(output_ipa, info, app_dir, opts.export_entitlements)
    if problems:
        raise CyanError("cyan didn't apply what Graft asked: " + "; ".join(problems),
                        hint=_VERIFY_HINT, cli_hint=_VERIFY_CLI_HINT)


#: The names cyan 1.4.4's `-k` gives its PNGs (`cyan_<7 hex>a`, then the size).
_CYAN_ICON = re.compile(r"cyan_[0-9a-f]{7}a(?:60x60|76x76)")


def _icons_in_place(info: dict[str, Any], app_dir: str, names: list[str]) -> bool:
    """cyan's `-k` points `CFBundleIcons` and `CFBundleIcons~ipad` at
    `cyan_<hex>a60x60` and `…76x76`, each a `<name>@2x….png` in the app.
    Icon keys naming anything else are the app's own: `-k` did nothing."""
    for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
        files = (((info.get(key) or {}).get("CFBundlePrimaryIcon") or {}).get("CFBundleIconFiles")
                 or [])
        if not files:
            return False
        for stem in files:
            if not (isinstance(stem, str) and _CYAN_ICON.fullmatch(stem)):
                return False
            if not any(n.startswith(f"{app_dir}{stem}") and n.endswith(".png") for n in names):
                return False
    return True


def _entitlement_problems(
    ipa: Path, info: dict[str, Any], app_dir: str, wanted: dict[str, Any],
) -> list[str]:
    executable = str(info.get("CFBundleExecutable") or "")
    try:
        with zipfile.ZipFile(ipa) as zf:
            member = zf.getinfo(f"{app_dir}{executable}")
            with zf.open(member) as f:
                got = macho.entitlements_from(f, executable, member.file_size)
    except (KeyError, OSError, zipfile.BadZipFile, macho.MachOError) as e:
        return [f"the entitlements (the app's binary couldn't be read: {e})"]
    missing = [k for k, v in wanted.items() if got.get(k) != v]
    return [f"the entitlements (the binary lacks {', '.join(missing)})"] if missing else []


def _raise_translated(output: str, returncode: int) -> None:
    """Parse cyan's output for known failure modes and raise a helpful CyanError."""
    m = _MISSING_LIB_RE.search(output)
    if m:
        lib = m.group(1)
        name = lib.rsplit("/", 1)[-1]
        raise CyanError(
            f"cyan failed: tweak references missing library {lib}",
            hint=(
                f"add a sandbox-compatible {name} (as a .dylib or .deb) to the tweaks list "
                "in config.yaml and re-run. Common culprits: shared settings "
                "libraries a tweak links but the app does not ship."
            ),
        )
    m = _BAD_DEB_RE.search(output)
    if m:
        bad = m.group(1)
        raise CyanError(
            f"cyan failed: couldn't extract {bad}",
            hint=(
                f"{bad} is probably an HTML error page rather than a real .deb. "
                "Re-download from canister.me / Havoc / the dev's GitHub release."
            ),
        )
    if "Unrecognized archive format" in output or "BadZipFile" in output:
        raise CyanError(
            "cyan failed: unrecognized archive format in one of the tweaks",
            hint="one of the .deb files is corrupted. Re-download from a trusted repo.",
        )
    raise CyanError(
        f"cyan exited with code {returncode}",
        hint=output.strip() or "re-run with --verbose to see the full output",
    )
