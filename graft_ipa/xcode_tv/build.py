"""Signing a free Apple ID's Apple TV app through the person's own Xcode:
what a build's sign stage runs (`cli._build_one`), and later the day-7
re-sign.

`sign_for_tv` runs the setup checklist, reads the app's bundle IDs, counts
the App IDs it would make against the team's week before any xcodebuild,
has Xcode make a profile per renamed ID (`stub.stub_profile`), and signs
with them (`sign.sign_ipa_for_tv`).

It's the one caller of the stub, so the one place that may let Xcode
register the TV to the team (spec §11.1): only after the checklist passes,
and only while the newest profile Graft saw for the team doesn't list the
TV (`registry.is_provisioned`). A paid account never comes here.
"""

from __future__ import annotations

import zipfile
from datetime import UTC, datetime
from pathlib import Path, PurePosixPath
from typing import TYPE_CHECKING

from .. import lc_instance
from ..build_log import BuildLog
from ..errors import PreflightError, SigningError
from ..terminal_text import terminal_safe
from . import checklist, registry, sign, stub
from .run import Runner
from .sign import TVSigned
from .stub import ProfileInfo, StubError

if TYPE_CHECKING:
    from ..config import AppConfig, Config
    from ..json_output import JsonEmitter

#: `build-end`'s `next_step` for `ExtensionsOverLimit`: the app offers to
#: install without them (`--no-extensions`).
WITHOUT_EXTENSIONS = "extensions-over-limit"
NOT_IN_PROFILE = "Xcode's profile doesn't include this Apple TV. Build again to let Xcode add it."
_NO_EXTENSIONS_HINT = "build again with --no-extensions to install it without them"
#: The words in `sign.ENTITLEMENT_WORDS` that a sentence calls "them".
_PLURAL_WORDS = frozenset({"push notifications", "app groups", "associated domains"})


class ExtensionsOverLimit(SigningError):
    """Keeping the app's extensions needs more App IDs than the team has
    left this week. The app's own fits: it can be installed without them.

    `needed`: the new App IDs the extensions need; `left`: how many the
    team has left this week."""

    next_step = WITHOUT_EXTENSIONS

    def __init__(self, needed: int, left: int, *, extensions: int, over: int, hint: str | None = None) -> None:
        super().__init__(f"Keeping its {_count(extensions, 'extension')} needs {_count(over, 'more App ID')} "
                         "than this week has left.", hint=hint)
        self.needed = needed
        self.left = left


def _count(n: int, noun: str) -> str:
    return f"{n} {noun}{'' if n == 1 else 's'}"


def dropped_warning(app_label: str, dropped: tuple[str, ...] | list[str]) -> str | None:
    """The one sentence for what signing dropped (`TVSigned.dropped`): each
    known key in words (`sign.ENTITLEMENT_WORDS`), once, the rest counted;
    App Store bookkeeping (`sign.NOT_FEATURES`) isn't a feature.
    None when nothing was dropped."""
    words: list[str] = []
    others = 0
    for key in dropped:
        if key in sign.NOT_FEATURES:
            continue
        word = sign.ENTITLEMENT_WORDS.get(key)
        if word is None:
            others += 1
        elif word not in words:
            words.append(word)
    if others:
        words.append(_count(others, "other feature"))
    if not words:
        return None
    listed = words[0] if len(words) == 1 else f"{', '.join(words[:-1])} or {words[-1]}"
    them = "them" if len(words) > 1 or others > 1 or words[0] in _PLURAL_WORDS else "it"
    return f"{app_label} won't have {listed}: a free Apple ID can't use {them}."


def sign_for_tv(cfg: Config, app: AppConfig, ipa_in: Path, ipa_out: Path, *, tv_udid: str,
                emitter: JsonEmitter | None, keep_extensions: bool = True,
                runner: Runner | None = None, previous_team: str | None = None) -> TVSigned:
    """Sign `ipa_in` (cyan's output) for the Apple TV `tv_udid` through the
    person's own Xcode, into `ipa_out`.

    `keep_extensions` False takes the app's extensions out of the payload
    first: they cost no App ID and aren't installed. `previous_team` is the
    team an archive being signed again was signed under, when the person has
    since switched to another: its suffix comes off the bundle IDs.
    The work happens in a folder of this run's own under the cache (`checklist.workdir`), removed
    afterward; `ipa_out` is outside it.

    Each profile Xcode makes is recorded (`registry.record_profile`) as soon
    as it comes back, even if signing then fails: Xcode made that App ID
    either way. A failed stub records nothing.

    Raises PreflightError with the first failing row's fix when the
    checklist isn't ready, and when the team it found in Xcode isn't the one
    config.yaml names; `ExtensionsOverLimit` when the extensions would
    pass the week's App IDs, and StubError `app-id-limit` when the app's own
    would, both before any xcodebuild; StubError for a stub that failed;
    SigningError when a profile doesn't list the TV (`NOT_IN_PROFILE`).
    With no signing key on this Mac (`sign.NoSigningKey`), the stub runs
    once more for each ID, which has Xcode make a certificate, and signing
    is tried once more; a second NoSigningKey is raised as it is.
    """
    runner = runner if runner is not None else checklist.make_runner()
    log = BuildLog(cfg.state_dir / "log.sqlite")
    with checklist.workdir(cfg) as work:
        ready = checklist.run_checklist(cfg, tv_udid, runner=runner, workdir=work)
        copy = ready.xcode
        if not ready.ready or copy is None or ready.team_id is None:
            raise _not_ready(ready)
        team = _configured_team(cfg, ready.team_id)

        if not keep_extensions:
            ipa_in = _without_extensions(ipa_in, work / "without-extensions.ipa")
        ids, extensions = _read(ipa_in, work / "read", team, runner, previous_team)
        _check_room(log, team, list(ids.values()), app_id=next(iter(ids.values())), extensions=extensions,
                    terminal=emitter is None)

        def profiles(*, register_new_tv: bool) -> dict[str, ProfileInfo]:
            made: dict[str, ProfileInfo] = {}
            for bundle_id in ids.values():
                register = register_new_tv and not registry.is_provisioned(log, team, tv_udid)
                _say(emitter, f"Xcode is making a profile for {bundle_id}"
                     + (", and adding the Apple TV to your Apple ID's devices" if register else ""))
                info = stub.stub_profile(copy, team_id=team, bundle_id=bundle_id, tv_udid=tv_udid,
                                         register=register, runner=runner,
                                         workdir=work, log=log)
                registry.record_profile(log, info, datetime.now(UTC))
                if tv_udid.casefold() not in {d.casefold() for d in info.devices}:
                    raise SigningError(NOT_IN_PROFILE)
                made[bundle_id] = info
            return made

        made = profiles(register_new_tv=True)
        try:
            return sign.sign_ipa_for_tv(ipa_in, ipa_out, team=team, profiles=made, runner=runner,
                                         previous_team=previous_team)
        except sign.NoSigningKey:
            # Xcode makes a certificate for this Mac when the stub is built
            # again (spec §5.7). Once: a second miss is said as it is.
            made = profiles(register_new_tv=False)
            return sign.sign_ipa_for_tv(ipa_in, ipa_out, team=team, profiles=made, runner=runner,
                                         previous_team=previous_team)


def _not_ready(result: checklist.Checklist) -> PreflightError:
    """The checklist's refusal: its first failing row's fix."""
    fix = next((r.fix for r in result.rows if not r.ok and r.fix), None)
    return PreflightError(fix or "Xcode isn't ready to sign for the Apple TV.")


def _configured_team(cfg: Config, listed: str) -> str:
    """The team config.yaml names, which must be the one the checklist
    found in Xcode: never another Apple ID's, which the TV would be
    registered to."""
    team = cfg.xcode_tv.team_id if cfg.xcode_tv is not None else None
    if team is None or team != listed:
        raise PreflightError(f"Xcode doesn't have the free Apple ID for team {team}, which Graft is set to use.",
                             hint=checklist.FIX_ADD_ID)
    return team


def _say(emitter: JsonEmitter | None, line: str) -> None:
    if emitter is not None:
        emitter.emit("log", source="graft", line=line)
    else:
        print(f"   {terminal_safe(line)}", flush=True)


def _without_extensions(ipa: Path, out: Path) -> Path:
    """`ipa` less every `Payload/<app>/PlugIns/<extension>.appex`, at `out`."""
    with zipfile.ZipFile(ipa) as src, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
        for member in src.infolist():
            parts = PurePosixPath(member.filename).parts
            if len(parts) >= 4 and parts[0] == "Payload" and parts[2] == "PlugIns" and parts[3].endswith(".appex"):
                continue
            with src.open(member) as data:
                dst.writestr(member, data.read())
    return out


def _read(ipa: Path, folder: Path, team: str, runner: Runner,
          previous: str | None = None) -> tuple[dict[str, str], int]:
    """The IPA's bundle IDs → their renamed ones (the app first), and how
    many extensions it has."""
    app = lc_instance.extract_app(ipa, folder)
    appexes = sorted(app.glob("PlugIns/*.appex"))
    asked = [sign.bundle_request(bundle, runner) for bundle in [app, *appexes]]
    ids = sign.renamed_ids(asked[0][0], [bundle_id for bundle_id, _ in asked[1:]], team, previous)
    return ids, len(appexes)


def _check_room(log: BuildLog, team: str, wanted: list[str], *, app_id: str, extensions: int,
                terminal: bool) -> None:
    """Refuse before any xcodebuild when the App IDs this would make pass
    what the team has left this week (`registry`)."""
    now = datetime.now(UTC)
    new = registry.new_app_ids(log, team, wanted, now)
    left, frees_up = registry.weekly_room(log, team, now)
    if len(new) <= left:
        return
    for_extensions = [i for i in new if i != app_id]
    if for_extensions and len(new) - len(for_extensions) <= left:
        raise ExtensionsOverLimit(len(for_extensions), left, extensions=extensions, over=len(new) - left,
                                  hint=_NO_EXTENSIONS_HINT if terminal else None)
    raise StubError("app-id-limit", stub.app_id_limit_message(frees_up or now + registry.WEEK))
