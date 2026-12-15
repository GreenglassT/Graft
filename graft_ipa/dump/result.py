"""What a backend produced: checked, trimmed, and staged for a build.

Three steps, and the middle one is the point: take the backend's IPA, *verify
every binary is actually cryptid 0*, then stage it under the canonical
`<bundle_id>_<version>.ipa` name in the cache. That is exactly where
`provide_ipa` stages a hand-supplied IPA, where a build's `find_in_cache` looks
first, and what the app's "Add as app" offers to add, so a dump feeds the
existing build, inject and install pipeline with nothing downstream changing.

A dump that silently isn't decrypted would sail through here and be flagged
only by a warning at stage 2.5 of the next build, long after the cause, so the
check the build does is done here too, at the moment there is someone to tell.
"""

from __future__ import annotations

import os
import shutil
import tempfile
from collections.abc import Callable
from pathlib import Path

from rich.markup import escape

from .. import ipa_inspect, provide_ipa
from ..ipa_inspect import (
    STRIPPED_SUFFIX,
    appex_of,
    clear_stripped,
    extension_importance,
    extension_point,
    extract_ipa,
    lost_capabilities,
    mark_stripped,
    normalize_exec_bits,
    read_info_plist,
    repack_ipa,
    verify_decrypted,
)
from . import backends, compat, diagnose
from .base import (
    FRIDA,
    RETRY_STRIP_EXTENSIONS,
    DecryptError,
    DecryptResult,
    Narration,
    StillEncryptedError,
)

#: The Decrypt card's button for `RETRY_STRIP_EXTENSIONS`, as the app's hints
#: name it (`CLIContract.DecryptLabel.dropAndRetry`); Terminal's name the flag.
DROP_AND_RETRY = "Retry without the extensions"


def refuse_unsafe_name(what: str, value: str, *, argument: bool = False) -> None:
    """Refuse a name that can't be part of a filename (the rule `--provide-ipa`
    applies too, `ipa_inspect.unsafe_in_filename`) or, as an `argument` the
    tools are given, could pass for an option with a leading `-`."""
    if ipa_inspect.unsafe_in_filename(value) or (argument and value.startswith("-")):
        raise diagnose.error("unsafe-name", what=what, value=value)


#: Where iOS keeps an installed app's Watch companion: a `WatchApp.app` of
#: plists and assets whose Info.plist names an executable that was never
#: copied. Never in an App Store IPA; in a device dump of any app with a Watch
#: app (14 of one test iPhone's apps had one, 2026-11-28).
WATCH_PLACEHOLDER = "com.apple.WatchPlaceholder"


def drop_watch_placeholders(extract_dir: Path) -> list[str]:
    """Remove iOS's Watch placeholders from an extracted dump; what went.

    Not an app that came back incomplete: there is nothing in one to decrypt,
    and a sideloaded build can't carry its Watch app anyway (cyan removes
    Watch apps at build time). Left in, it ends the dump at the first check
    that reads a bundle's executable, and it would fail an install the same way.
    """
    gone: list[str] = []
    for app in sorted((extract_dir / "Payload").glob("*.app")):
        placeholder = app / WATCH_PLACEHOLDER
        if placeholder.is_symlink():
            placeholder.unlink()
        elif placeholder.is_dir():
            shutil.rmtree(placeholder)
        else:
            continue
        gone.append(placeholder.relative_to(extract_dir).as_posix())
    return gone


def complete_copy_staged(final: Path, bundle_id: str, version: str) -> bool:
    """Whether `final` already holds a complete IPA of `bundle_id` at `version`.

    A dump that had to strip extensions lands under the same name a complete
    IPA does (an App Store get, a provided IPA, or an earlier complete dump),
    and `stage` replaces whatever is there: so a dump of an app already staged
    complete silently swapped it for one missing its extensions. A stripped
    dump is staged over a file only when this says no.

    Complete means no stripped note beside it, of any kind (one that can't be
    read still marks a file that was stripped once), and its own Info.plist says
    this app and this version: a file that can't be read is no copy to keep.
    """
    if os.path.lexists(final.with_name(final.name + STRIPPED_SUFFIX)):
        return False
    try:
        staged = read_info_plist(final)
    except Exception:
        # Every way `read_info_plist` refuses a file, as `IPAInfoMemo.info_for`
        # takes them: none there, not a zip, no Info.plist, a plist that
        # won't parse.
        return False
    return (staged.bundle_id, staged.version) == (bundle_id, version)


def extensions_to_strip(still_encrypted: list, extract_dir: Path) -> set[Path]:
    """Which `.appex` bundles to remove, or an empty set meaning "do not strip".

    Empty in two cases, and the second is the one that matters:

      - nothing left encrypted is in an extension at all; there is nothing to
        strip and the dump simply failed.
      - *something* left encrypted is outside one. Then the app's own binary or
        one of its frameworks is still encrypted, which is a failed dump rather
        than the structural extension limit, and deleting extensions to make
        the check pass would hand back an IPA that signs, installs, and does not
        run. Refusing here is what keeps `--strip-encrypted-extensions` from
        being a flag that turns a loud failure into a quiet one.

    Whole bundles, not individual binaries: an extension missing its executable
    is one iOS still tries to load. If any binary inside an `.appex` could not
    be decrypted, that whole extension goes.
    """
    doomed: set[Path] = set()
    for c in still_encrypted:
        appex = appex_of(c.binary, extract_dir)
        if appex is None:
            return set()
        doomed.add(appex)
    return doomed


def _is_main_binary(path: str) -> bool:
    """`Payload/<App>.app/<binary>`: the app's own executable, not a framework's
    or an extension's."""
    parts = path.split("/")
    return len(parts) == 3 and parts[0] == "Payload" and parts[1].endswith(".app")


def still_encrypted_hint(
    paths: list[str], backend: str, *, stripped_attempted: bool = False, cli: bool = False,
) -> str:
    """What to actually do when a dump comes back with encrypted binaries.

    The two backends fail this check for opposite reasons (`base`), and the
    advice for one is harmful for the other. frida-ios-dump's extensions are a
    structural limit: retrying reproduces them exactly, and force-quitting is
    worse still, since with no live pid it spawns the app instead of attaching
    and loses the main binary too. bagbak's are a race with iOS reaping the
    extension, where retrying is right.

    In the app's words, naming its button, or with `cli` in Terminal's, naming
    the flag (`DecryptError.cli_hint`).
    """
    extensions_only = paths and all(".appex/" in p for p in paths)
    if stripped_attempted:
        # Extensions were removed and something is *still* encrypted, so the
        # leftovers are the app's own binaries: a failed dump, not the
        # structural extension limit, and no amount of stripping fixes it.
        return (
            "these are outside any app extension, so stripping cannot help: the dump "
            "itself came back incomplete. Keep the device unlocked and the app "
            "foreground-active and retry."
        )
    if extensions_only:
        # Only reachable when the user asked to keep them: a dump drops
        # undumpable extensions and stages the rest by default, so reaching here
        # with every leftover inside an `.appex` means that trade was refused.
        bagbak_s = (
            "bagbak can dump extensions, but not ones whose MinimumOSVersion is "
            "newer than the device's iOS — those can't launch, so they can't be read."
        )
        if cli:
            return (
                "these are all app extensions, and you asked to keep them. Without "
                "`--keep-encrypted-extensions` they are dropped and the rest is staged, "
                "which is usually what you want for a tweaked build — the app keeps "
                "working, minus its widgets and share sheet. "
                + ("frida-ios-dump cannot decrypt extensions at all (they run in their own "
                   "processes), so retrying will not change this." if backend == FRIDA else bagbak_s)
            )
        # Short enough that the card's banner shows it whole, with the error
        # before it (`ErrorBanner.messageLimit`): shortened from the middle,
        # it lost half a sentence.
        return (
            f"these are all app extensions, and you asked to keep them. Click {DROP_AND_RETRY} "
            "to dump the app again without them and stage the rest: the app keeps working, "
            "minus its widgets and share sheet. "
            + ("frida-ios-dump can't decrypt extensions (they run in their own processes), "
               "so a dump that keeps them stops here every time." if backend == FRIDA else bagbak_s)
        )
    if backend != FRIDA and any(_is_main_binary(p) for p in paths):
        # On a real iPhone (iOS 16.3.1, frida-server 17.28.1, bagbak 5.1.2,
        # 2026-11-28) bagbak's "decrypted" main binary was the installed file
        # unchanged, its encrypted page byte for byte: its decryption didn't
        # take, and retrying returns the same file.
        return (
            "bagbak handed back the app's own binary still encrypted, so its "
            "decryption didn't take on this device (seen with bagbak 5.x and "
            "frida-server 17, where the file it returned was the installed one, "
            "unchanged); retrying won't change it. What has dumped on a real device "
            f"is {compat.PROVEN_SETUP}."
        )
    if backend == FRIDA:
        # The card has no backend picker (spec 2.4 §3.2), and the dump has
        # already fallen back to bagbak where bagbak could run.
        return (
            "frida-ios-dump decrypts only the modules loaded into the app's process. "
            "Make sure the app is foreground-active and exercised enough to have "
            + ("loaded these, or use `--decrypt-backend bagbak`." if cli
               else "loaded these, then dump it again.")
        )
    return (
        "the app was running while dumped, or bagbak couldn't decrypt an extension "
        "— force-quit it on the device and retry; iOS reaps short-lived extension "
        "processes mid-dump and some apps' extensions resist bagbak entirely"
    )


def dump_and_stage(
    cache_dir: Path, bundle_id: str, *, udid: str | None, backend: str,
    strip: bool = False, strip_forced: bool = False, talk: Narration | None = None,
    on_staged: Callable[[str, str], None] | None = None,
) -> None:
    """Dump `bundle_id` with `backend`, check it, and stage it in `cache_dir`.

    `strip` drops app extensions left encrypted, when every leftover is inside
    one; `strip_forced` (the user typed `--strip-encrypted-extensions`) lets it
    drop even an extension the app can't work without. Raises a DecryptError for
    a dump that failed or a result that isn't decrypted.

    `on_staged(bundle_id, version)` runs once the IPA is in the cache, before
    anything is said about it: what the config makes of a new file (a hold by
    build letting go, `cli._dispatch_decrypt`) is the caller's, since this
    module never sees the config.
    """
    talk = talk or Narration()
    # Before any backend runs: they put it in paths of their own, too.
    refuse_unsafe_name("the bundle id", bundle_id, argument=True)
    if talk.emitter:
        talk.emitter.emit("decrypt-start", bundle_id=bundle_id)

    # No mode to take: the whole app is the only dump that can be staged, so
    # `--decrypt-mode` refuses anything else before this runs
    # (`cli._require_whole_app_mode`) and the bagbak backend fixes `all` itself.
    with tempfile.TemporaryDirectory(prefix="graft-decrypt-") as tmp:
        dump_dir = Path(tmp) / "dump"
        talk.say(f"→ dumping [cyan]{escape(bundle_id)}[/cyan] with {escape(backend)}…")
        result = backends.get(backend).run(
            bundle_id, dump_dir, udid=udid, on_line=lambda line: talk.tool_line(backend, line),
        )

        # Its own Info.plist, so the staged name matches the version dumped and
        # not whatever the caller believed was installed.
        info = read_info_plist(result.ipa_path)
        # Both become the staged filename, and both are the app's to write.
        refuse_unsafe_name("the app's bundle id", info.bundle_id, argument=True)
        refuse_unsafe_name("the app's version", info.version)
        if info.bundle_id != bundle_id:
            raise DecryptError(
                f"dumped {info.bundle_id}, expected {bundle_id}",
                hint="the app id on the device does not match what was requested",
            )

        extract_dir = Path(tmp) / "verify"
        extract_ipa(result.ipa_path, extract_dir)
        # Before anything reads a bundle: the placeholder names executables it
        # never had, which the checks below would take for a broken dump.
        placeholders = drop_watch_placeholders(extract_dir)
        if placeholders:
            talk.decided(
                "removed the Apple Watch placeholder iOS keeps beside the installed app: "
                "it has no binary, and a sideloaded app can't carry its Watch app"
            )
        # Before anything repacks: whatever the backend produced is now on disk,
        # and this is the one moment both the extracted tree and the archive it
        # came from are in hand.
        unexecutable = normalize_exec_bits(extract_dir)
        cryptid = verify_decrypted(extract_dir)
        # `not is_decrypted`, exactly as stage 2.5 does: a binary with no
        # LC_ENCRYPTION_INFO (a framework) has an empty cryptid list and is
        # fine, so testing `!= 0` per value would be wrong where the build's own
        # check is right.
        still_encrypted = [c for c in cryptid if not c.is_decrypted]
        stripped: list[str] = []
        # Kept beside `stripped` rather than inside the branch below, so the
        # write at the end of the `with` block can read them unconditionally.
        lost: list[str] = []
        importance: dict[str, str] = {}
        if still_encrypted and strip:
            # Remove whole `.appex` bundles, not just the offending binary: an
            # extension missing its executable is a bundle iOS will still try
            # to load and fail on, which is worse than not shipping it.
            #
            # Only when *every* leftover is inside one. A main binary or a
            # framework left encrypted is a different problem (the dump went
            # wrong rather than hitting a structural limit), and deleting an
            # app's own framework to make a check pass would produce a signed,
            # installable, broken app.
            doomed = extensions_to_strip(still_encrypted, extract_dir)
            lost = lost_capabilities(doomed)
            # Read here, before anything is deleted, rather than in the delete
            # loop below. Both `lost_capabilities` and `extension_importance`
            # open each appex's own Info.plist; once `shutil.rmtree` has run,
            # that open *raises*, but `extension_point` swallows it and
            # `extension_importance` maps the resulting `None` to "essential",
            # the loudest tier. So reading a line too late costs a silently
            # wrong answer rather than a crash, and this placement rules it out.
            importance = {
                str(a.relative_to(extract_dir)): extension_importance(a)
                for a in sorted(doomed)
            }
            essential = sorted(
                a for a in doomed
                if importance[str(a.relative_to(extract_dir))] == "essential"
            )
            if essential and not strip_forced:
                # Refusing beats succeeding here. Removing one of these does not
                # trim the app, it empties it: the sweep that found this left a
                # 0.1 MB content blocker and a 0.7 MB VPN app, each reported as
                # decrypted, each destined to install and do nothing, and to be
                # blamed on whatever tweak was injected. Neither backend can
                # decrypt them, so this is the end of the line.
                names = [a.name for a in essential]
                why = (
                    "these are not widgets — the app is a shell without them "
                    f"({', '.join(sorted({extension_point(a) or 'unknown' for a in essential}))}). "
                    "No backend can decrypt an extension that cannot be launched on "
                    "demand, so "
                )
                raise StillEncryptedError(
                    f"{bundle_id} cannot be decrypted without losing what it is for: "
                    f"{', '.join(names)}",
                    hint=why + "dumping it again as it is will not help. If a partial "
                    f"app is still useful, click {DROP_AND_RETRY} to dump the app without them.",
                    cli_hint=why + "retrying will not help. `--strip-encrypted-extensions` "
                    "removes them anyway if a partial app is still useful to you.",
                    paths=[str(a.relative_to(extract_dir)) for a in essential],
                    extensions_only=True,
                    # Forced: the same request would only refuse again.
                    retry=RETRY_STRIP_EXTENSIONS,
                )
            if doomed:
                for appex in sorted(doomed):
                    stripped.append(str(appex.relative_to(extract_dir)))
                    shutil.rmtree(appex)
                # Re-verified rather than assumed: the point of removing them is
                # that what remains is clean, and the only honest way to say so
                # is to look again.
                cryptid = verify_decrypted(extract_dir)
                still_encrypted = [c for c in cryptid if not c.is_decrypted]
                result = DecryptResult(
                    ipa_path=repack_ipa(extract_dir, Path(tmp) / "stripped.ipa"),
                    bundle_id=result.bundle_id,
                    stdout=result.stdout,
                )

        if still_encrypted:
            rel = [str(c.binary.relative_to(extract_dir)) for c in still_encrypted]
            # When every leftover is an extension the paths add nothing: the
            # answer is "strip them", not "which ones". Naming them anyway cost
            # the *hint* its place, since the GUI's banner shortens from the
            # middle at 150 characters.
            extensions_only = rel and all(".appex/" in p for p in rel)
            if extensions_only:
                summary = (
                    f"{len(still_encrypted)} of {len(cryptid)} binaries are still "
                    f"encrypted — all of them app extensions"
                )
            else:
                shown = ", ".join(rel[:3])
                if len(rel) > 3:
                    shown += f", … (+{len(rel) - 3} more)"
                summary = (
                    f"{len(still_encrypted)} of {len(cryptid)} binaries are still "
                    f"encrypted after the dump: {shown}"
                )
            raise StillEncryptedError(
                summary,
                hint=still_encrypted_hint(rel, backend, stripped_attempted=bool(stripped)),
                cli_hint=still_encrypted_hint(rel, backend, stripped_attempted=bool(stripped),
                                              cli=True),
                paths=rel,
                extensions_only=bool(extensions_only),
                # Every leftover an extension, which this dump kept: the one
                # failure dropping them fixes. Not after a strip, whose
                # leftovers are the app's own.
                retry=RETRY_STRIP_EXTENSIONS if extensions_only and not stripped else None,
            )

        if (unexecutable or placeholders) and not stripped:
            # The strip path already repacks from this tree, so this is only for
            # a dump that was otherwise fine, and paid only when something
            # actually needed fixing.
            result = DecryptResult(
                ipa_path=repack_ipa(extract_dir, Path(tmp) / "normalized.ipa"),
                bundle_id=result.bundle_id,
                stdout=result.stdout,
            )

        final = cache_dir / f"{info.bundle_id}_{info.version}.ipa"
        # Checked again on the resolved path, should the name rule above ever
        # be loosened: the IPA goes directly into the cache, or nowhere. An
        # `if`, not an `assert`, so `python -O` can't take it away.
        if final.resolve().parent != cache_dir.resolve():
            raise diagnose.error("unsafe-name", what="the staged name", value=final.name)
        cache_dir.mkdir(parents=True, exist_ok=True)
        # A stripped dump never replaces a complete copy of the same version:
        # the complete one stays, and this dump goes with the temp folder.
        # A complete dump replaces whatever is there, as before.
        kept = bool(stripped) and complete_copy_staged(final, info.bundle_id, info.version)
        if kept:
            plural = len(stripped) > 1
            talk.decided(
                f"A complete copy of {info.bundle_id} {info.version} is already staged, "
                f"so Graft kept it. This dump came back without {len(stripped)} app "
                f"{'extensions' if plural else 'extension'}, and Graft discarded it."
            )
        else:
            # Staged like a drop or a get, not moved: a dump copies the bundle off
            # the device with its `SC_Info/` licenses in it, and `stage` is what
            # leaves those (and any iTunesMetadata.plist) behind, owner-only.
            provide_ipa.stage(result.ipa_path, final)
            # A stripped dump lands under the same canonical name a complete one
            # does, and nothing inside it reads differently, so the fact is recorded
            # beside it, or every later build silently reuses an app missing its
            # extensions while reporting an ordinary cache hit.
            #
            # Cleared as deliberately as it is written: `stage` replaces the IPA but
            # not the note beside it, so a *complete* re-dump of the same version
            # would otherwise inherit the previous run's note.
            if stripped:
                mark_stripped(final, stripped, lost=lost, importance=importance)
            else:
                clear_stripped(final)

    if kept:
        # Nothing new is in the cache, and what is staged is complete: no
        # warning about extensions it has, and nothing for the config to make
        # of a new file (`on_staged`).
        stripped = []
    elif on_staged is not None:
        on_staged(info.bundle_id, info.version)

    if stripped:
        # Said plainly and every time: this IPA is missing functionality the
        # installed app has, and a user who forgets that will file the missing
        # widget as a bug against the tweak. Through the CLI's own warning, so
        # a --json run gets it as a `log` event as well as on stderr.
        plural = len(stripped) > 1
        talk.warn(
            f"removed {len(stripped)} app {'extensions' if plural else 'extension'} "
            f"that could not be decrypted — the built app will not have "
            f"{'them' if plural else 'it'}: " + ", ".join(stripped)
            # The filenames say which bundles went; this says what the user
            # will notice. Autofill silently stops being offered, where a
            # missing widget is visibly missing.
            + (f". {' and '.join(lost)} will not work" if lost else "")
            # An extension runs in its own process. frida-ios-dump decrypts the
            # modules loaded into the app's, so it never reads one; bagbak 5.x
            # is run for the main app alone, because every extension it started
            # died on a real iPhone (iOS 16.3.1, frida-server 17, 2026-08-12 and
            # 2026-11-28). The "pairing to restore" this used to recommend was
            # that one, so the advice is now only the route that works.
            + ". Extensions run in their own processes, and neither dump "
            "reads them: frida-ios-dump never can, and bagbak 5.x is run "
            "without them because they die as it starts them on some "
            "devices. "
            # The app's run (--json) shows it in Dump an app, and the app's
            # IPA section takes a drop; Terminal's names the flag.
            + ("If you need them, add a decrypted IPA from elsewhere yourself, in the "
               "app's IPA section" if talk.emitter is not None else
               "A decrypted IPA from elsewhere, via `--provide-ipa`, is the route if you "
               "need them")
        )

    if talk.emitter:
        talk.emitter.emit(
            "decrypt-end", bundle_id=bundle_id, version=info.version,
            path=str(final), binaries=len(cryptid), stripped=stripped,
        )
        return
    size_mb = final.stat().st_size / 1_000_000  # see cli._human_bytes on why 1000
    talk.say(
        f"[green]✓[/green] {escape(info.bundle_id)} v{escape(info.version)} "
        f"decrypted ({len(cryptid)} binaries, cryptid 0) — {size_mb:.1f} MB"
    )
    talk.say(f"[dim]  staged at {escape(str(final))} — build the app to use it[/dim]")
