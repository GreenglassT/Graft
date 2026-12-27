"""A free Apple ID's Apple TV app, built and installed through the person's
own Xcode (spec §5.3 to §5.5, §11.1): `xcode_tv.build.sign_for_tv`, the build's
sign stage, the pre-flight's refusal, the `registered` answers, and
installd's free-app limit (D4).

Nothing here runs Xcode, codesign, security or a device: the checklist, the
stub, the signing and the install are stand-ins, and the one runner only
answers `codesign -d` from made-up entitlements."""

from __future__ import annotations

import ast
import json
import plistlib
import re
import subprocess
import sys
import zipfile
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import installer, preflight, setup_portal
from graft_ipa.appletv import flow, listing
from graft_ipa.appletv.facts import TVFacts
from graft_ipa.build_log import BuildLog
from graft_ipa.config import AppConfig, Config, CyanOptions, XcodeTVConfig
from graft_ipa.cyan_runner import CyanResult
from graft_ipa.errors import GraftError, InstallError, PreflightError, SigningError
from graft_ipa.installer import InstallResult
from graft_ipa.ipa_cache import CachedIPA
from graft_ipa.json_output import JsonEmitter
from graft_ipa.xcode_tv import build, checklist, registry, sign, stub
from graft_ipa.xcode_tv.checklist import Checklist, Row
from graft_ipa.xcode_tv.sign import NO_KEY, NoSigningKey, TVSigned
from graft_ipa.xcode_tv.stub import ProfileInfo, StubError
from graft_ipa.xcode_tv.xcode import XcodeCopy

TEAM = "ABCDE12345"
TV = "0000XXXX-XXXXXXXXXXXXXX0A"
OTHER_TV = "0000XXXX-XXXXXXXXXXXXXX0B"
APP_ID = "com.example.app"
NEW_APP = f"{APP_ID}.{TEAM}"
EXTS = ("topshelf", "widget")
NEW_EXTS = tuple(f"{APP_ID}.{TEAM}.{e}" for e in EXTS)
SHA = "0123456789ABCDEF0123456789ABCDEF0123ABCD"
MACHO = bytes.fromhex("cffaedfe") + b"\0" * 60
GROUPS = "com.apple.security.application-groups"
PACKAGE = Path(build.__file__).resolve().parent.parent


def _config(tmp_path: Path, team: str = TEAM) -> Config:
    """A free config set up for Xcode, with one tvOS app."""
    return Config(
        path=tmp_path / "config.yaml", signing=None,
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built",
        tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={"example": AppConfig(
            name="example", bundle_id=APP_ID, preferred_version="latest", tweaks=[],
            cyan=CyanOptions(display_name="Example"), delivery="sideload", platform="tvos",
        )},
        default_tv_udid=TV, xcode_tv=XcodeTVConfig(team_id=team),
    )


def _ipa(path: Path, *, extensions: tuple[str, ...] = EXTS) -> Path:
    """An unsigned tvOS app with a Top Shelf and a widget extension."""
    def bundle(prefix: str, bundle_id: str, exe: str) -> dict[str, bytes]:
        info = {"CFBundleIdentifier": bundle_id, "CFBundleExecutable": exe,
                "CFBundleShortVersionString": "2.0", "MinimumOSVersion": "17.0",
                "DTPlatformName": "appletvos"}
        return {f"{prefix}/Info.plist": plistlib.dumps(info), f"{prefix}/{exe}": MACHO}

    files = bundle("Payload/Example.app", APP_ID, "Example")
    for ext in extensions:
        files.update(bundle(f"Payload/Example.app/PlugIns/{ext.title()}.appex", f"{APP_ID}.{ext}", ext.title()))
    files["Payload/Example.app/Assets.car"] = b"not a Mach-O"
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as zf:
        for name, data in files.items():
            zf.writestr(name, data)
    return path


def _ready(tmp_path: Path) -> Checklist:
    copy = XcodeCopy(tmp_path / "Xcode.app", (26, 2), "17C52", (26, 2))
    rows = [Row(key, True, label, None, None) for key, label in checklist.LABELS.items()]
    return Checklist(rows, True, copy, TEAM, [TEAM])


def _not_ready(tmp_path: Path) -> Checklist:
    """Xcode is there but was never opened: the rows after it wait for it."""
    copy = XcodeCopy(tmp_path / "Xcode.app", (26, 2), "17C52", (26, 2))
    fixes = {"first-launch": (checklist.FIX_OPEN_XCODE, "open-xcode"),
             "apple-id": (checklist.FIX_ADD_ID, "open-xcode"),
             "tv-in-xcode": (checklist.FIX_PAIR_26, None),
             "tvos-supported": (checklist.FIX_TVOS_WAITS, None)}
    rows = []
    for key, label in checklist.LABELS.items():
        ok = key in ("xcode", "tv-in-graft")
        fix, action = (None, None) if ok else fixes[key]
        rows.append(Row(key, ok, label, fix, action, waiting=key in ("tv-in-xcode", "tvos-supported")))
    return Checklist(rows, False, copy, None, [])


class Runner:
    """Answers `codesign -d --entitlements` with `requested[<executable>]`
    (none: an unsigned binary, exit 1). Anything else fails the test."""

    def __init__(self, requested: dict[str, dict] | None = None) -> None:
        self.requested = requested or {}
        self.calls: list[list[str]] = []

    def run(self, cmd, *, env=None, cwd=None, timeout=600):
        cmd = [str(c) for c in cmd]
        self.calls.append(cmd)
        assert cmd[:2] == ["/usr/bin/codesign", "-d"], cmd
        ents = self.requested.get(Path(cmd[-1]).name)
        if ents is None:
            return subprocess.CompletedProcess(cmd, 1, "", "code object is not signed at all")
        return subprocess.CompletedProcess(cmd, 0, plistlib.dumps(ents).decode(), "")


class Xcode:
    """The checklist, the stub and the signing, made up. Each stub call is
    recorded, and its profile lists `devices`; `fail_for` makes the stub
    fail for that ID; the first `no_key` signings find no key; `dropped` is
    what signing reports it dropped."""

    def __init__(self, tmp_path: Path, monkeypatch, *, devices=(TV,), fail_for: str | None = None,
                 no_key: int = 0, dropped: tuple[str, ...] = (), ready: bool = True) -> None:
        self.devices, self.fail_for, self.no_key, self.dropped = devices, fail_for, no_key, dropped
        self.lists = _ready(tmp_path) if ready else _not_ready(tmp_path)
        self.checklists: list[dict] = []
        self.stubs: list[dict] = []
        self.signs: list[dict] = []
        monkeypatch.setattr(checklist, "run_checklist", self.run_checklist)
        monkeypatch.setattr(stub, "stub_profile", self.stub_profile)
        monkeypatch.setattr(sign, "sign_ipa_for_tv", self.sign_ipa_for_tv)

    def run_checklist(self, cfg, tv_udid, *, runner, workdir):
        self.checklists.append({"tv": tv_udid, "workdir": workdir, "there": workdir.is_dir()})
        return self.lists

    def stub_profile(self, copy, *, team_id, bundle_id, tv_udid, register, runner, workdir,
                     log=None):
        self.stubs.append({"bundle_id": bundle_id, "register": register,
                           "workdir": workdir, "log": log, "tv": tv_udid, "team": team_id})
        if bundle_id == self.fail_for:
            raise StubError("build-failed", f"Xcode couldn't make a profile for {bundle_id}: error: made up")
        path = workdir / "profiles" / f"{bundle_id}.mobileprovision"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(f"the profile for {bundle_id}".encode())
        return ProfileInfo(bundle_id=bundle_id, path=path, team_id=team_id, devices=tuple(self.devices),
                           expires=datetime.now(UTC) + timedelta(days=7), cert_sha1s=(SHA,),
                           entitlements={"application-identifier": f"{team_id}.{bundle_id}"})

    def sign_ipa_for_tv(self, ipa_in, ipa_out, *, team, profiles, runner, previous_team=None):
        with zipfile.ZipFile(ipa_in) as zf:
            names = zf.namelist()
        self.signs.append({"ipa_in": ipa_in, "names": names, "profiles": dict(profiles), "team": team})
        if self.no_key:
            self.no_key -= 1
            raise NoSigningKey(NO_KEY)
        ipa_out.parent.mkdir(parents=True, exist_ok=True)  # as `lc_instance.archive_payload` does
        ipa_out.write_bytes(b"PK signed through Xcode")
        return TVSigned(output_ipa=ipa_out, team_id=team, expires=min(p.expires for p in profiles.values()),
                        ids={}, dropped=self.dropped)


def _sign(cfg: Config, tmp_path: Path, *, keep_extensions: bool = True, runner: Runner | None = None,
          extensions: tuple[str, ...] = EXTS, emitter: JsonEmitter | None = None) -> TVSigned:
    ipa = _ipa(tmp_path / "in" / "tweaked.ipa", extensions=extensions)
    return build.sign_for_tv(cfg, cfg.apps["example"], ipa, tmp_path / "out" / "signed.ipa", tv_udid=TV,
                             emitter=emitter, keep_extensions=keep_extensions, runner=runner or Runner())


def _log(cfg: Config) -> BuildLog:
    return BuildLog(cfg.state_dir / "log.sqlite")


def _seen_this_week(cfg: Config, count: int) -> None:
    """`count` App IDs the team made this week for other apps."""
    log = _log(cfg)
    for n in range(count):
        registry.record_profile(log, ProfileInfo(
            bundle_id=f"com.example.other{n}.{TEAM}", path=Path("/nonexistent"), team_id=TEAM, devices=(TV,),
            expires=datetime.now(UTC) + timedelta(days=6), cert_sha1s=(SHA,), entitlements={},
        ), datetime.now(UTC) - timedelta(days=1))


# --- sign_for_tv -----------------------------------------------------------------


def test_one_profile_per_renamed_id_then_one_signing(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    xcode = Xcode(tmp_path, monkeypatch)
    signed = _sign(cfg, tmp_path, runner=Runner({"Example": {GROUPS: ["group.example.app"]}, "Topshelf": {GROUPS: ["group.example.app"]}}))
    assert [s["bundle_id"] for s in xcode.stubs] == [NEW_APP, *NEW_EXTS]
    assert all(s["team"] == TEAM and s["tv"] == TV for s in xcode.stubs)
    # The app and an extension ask for a group; no stub is asked for one (a free team gets none).
    assert all("app_groups" not in s for s in xcode.stubs)
    (signing,) = xcode.signs
    assert set(signing["profiles"]) == {NEW_APP, *NEW_EXTS} and signing["team"] == TEAM
    assert signed.output_ipa == tmp_path / "out" / "signed.ipa" and signed.team_id == TEAM


def test_the_workdir_is_one_per_run_under_the_cache_and_removed(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    xcode = Xcode(tmp_path, monkeypatch)
    _sign(cfg, tmp_path)
    (listed,) = xcode.checklists
    workdir = listed["workdir"]
    assert listed["there"] and workdir.parent == cfg.cache_dir / "xcode-tv"
    assert {s["workdir"] for s in xcode.stubs} == {workdir}
    assert all(isinstance(s["log"], BuildLog) and s["log"].db_path == cfg.state_dir / "log.sqlite"
               for s in xcode.stubs)
    assert not workdir.exists()
    assert (tmp_path / "out" / "signed.ipa").is_file(), "the signed IPA is outside the workdir"

    # And when a stub fails.
    failing = Xcode(tmp_path, monkeypatch, fail_for=NEW_EXTS[0])
    with pytest.raises(StubError):
        _sign(cfg, tmp_path)
    assert not failing.checklists[0]["workdir"].exists()
    assert list((cfg.cache_dir / "xcode-tv").iterdir()) == []


def test_a_checklist_that_isn_t_ready_stops_before_any_stub(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    xcode = Xcode(tmp_path, monkeypatch, ready=False)
    with pytest.raises(PreflightError) as caught:
        _sign(cfg, tmp_path)
    assert caught.value.message == checklist.FIX_OPEN_XCODE
    assert xcode.stubs == [] and xcode.signs == []


def test_only_the_configured_team_is_signed_with_or_registered_to(tmp_path, monkeypatch) -> None:
    """The checklist uses Xcode's one free team when the configured one is
    gone from Xcode; signing doesn't, so the TV is never registered to
    another Apple ID's team."""
    cfg = _config(tmp_path)
    xcode = Xcode(tmp_path, monkeypatch)
    xcode.lists = Checklist(xcode.lists.rows, True, xcode.lists.xcode, "KLMNO24680", ["KLMNO24680"])
    with pytest.raises(PreflightError) as caught:
        _sign(cfg, tmp_path)
    assert caught.value.message == (
        "Xcode doesn't have the free Apple ID for team ABCDE12345, which Graft is set to use.")
    assert caught.value.hint == checklist.FIX_ADD_ID
    assert xcode.stubs == [] and xcode.signs == []


def test_missing_identity_reruns_the_stub_once_then_stops(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    runner = Runner()
    xcode = Xcode(tmp_path, monkeypatch, no_key=2)
    with pytest.raises(NoSigningKey) as caught:
        _sign(cfg, tmp_path, runner=runner)
    assert caught.value.message == NO_KEY
    ids = [NEW_APP, *NEW_EXTS]
    # One extra stub round, each ID once more and registering nothing, then one more signing.
    assert [s["bundle_id"] for s in xcode.stubs] == ids + ids
    assert [s["register"] for s in xcode.stubs[len(ids):]] == [False] * len(ids)
    assert len(xcode.signs) == 2
    assert not any(c[0].endswith("security") and any(a.startswith("delete") for a in c) for c in runner.calls)


def test_a_missing_identity_that_the_second_stub_round_brings_back_signs(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    xcode = Xcode(tmp_path, monkeypatch, no_key=1)
    signed = _sign(cfg, tmp_path)
    assert len(xcode.stubs) == 6 and len(xcode.signs) == 2
    assert signed.team_id == TEAM


def test_nothing_in_the_xcode_route_deletes_a_certificate_identity_or_keychain() -> None:
    """Graft never revokes or removes a signing certificate (spec §5.7):
    no `security delete-…` anywhere in the code (not its prose)."""
    found = []
    for path in sorted((PACKAGE / "xcode_tv").glob("*.py")):
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
            if isinstance(node, ast.Constant) and isinstance(node.value, str) and \
                    re.fullmatch(r"delete-(certificate|identity|keychain)", node.value):
                found.append(path.name)
    assert found == []


def test_registration_only_on_the_first_stub_build(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    xcode = Xcode(tmp_path, monkeypatch)
    assert not registry.is_provisioned(_log(cfg), TEAM, TV)
    _sign(cfg, tmp_path)
    # The first stub has Xcode register the TV; its profile lists it, so the rest don't.
    assert [s["register"] for s in xcode.stubs] == [True, False, False]
    assert registry.is_provisioned(_log(cfg), TEAM, TV)

    again = Xcode(tmp_path, monkeypatch)
    _sign(cfg, tmp_path)
    assert [s["register"] for s in again.stubs] == [False, False, False]


def test_registration_follows_the_newest_profile_not_another_tv(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    log = _log(cfg)
    registry.record_profile(log, ProfileInfo(
        bundle_id=f"com.example.old.{TEAM}", path=Path("/nonexistent"), team_id=TEAM, devices=(OTHER_TV,),
        expires=datetime.now(UTC) + timedelta(days=6), cert_sha1s=(SHA,), entitlements={},
    ), datetime.now(UTC) - timedelta(days=1))
    xcode = Xcode(tmp_path, monkeypatch)
    _sign(cfg, tmp_path, extensions=())
    assert [s["register"] for s in xcode.stubs] == [True]


def test_only_sign_for_tv_builds_the_stub() -> None:
    """`register=True` comes from one place: nothing else calls `stub_profile`."""
    callers = set()
    for path in sorted(PACKAGE.rglob("*.py")):
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
            if isinstance(node, ast.Call):
                func = node.func
                name = func.attr if isinstance(func, ast.Attribute) else getattr(func, "id", None)
                if name == "stub_profile":
                    callers.add(path.relative_to(PACKAGE).as_posix())
    assert callers == {"xcode_tv/build.py"}


def test_each_profile_is_recorded_as_it_comes_back(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    xcode = Xcode(tmp_path, monkeypatch, fail_for=NEW_EXTS[0])
    with pytest.raises(StubError):
        _sign(cfg, tmp_path)
    assert [s["bundle_id"] for s in xcode.stubs] == [NEW_APP, NEW_EXTS[0]]
    # Xcode made the app's App ID, and only that one: the failed stub records nothing.
    assert registry.new_app_ids(_log(cfg), TEAM, [NEW_APP, *NEW_EXTS], datetime.now(UTC)) == list(NEW_EXTS)
    assert xcode.signs == []


def test_profiles_are_recorded_even_when_signing_fails(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    Xcode(tmp_path, monkeypatch, no_key=2)
    with pytest.raises(NoSigningKey):
        _sign(cfg, tmp_path)
    assert registry.new_app_ids(_log(cfg), TEAM, [NEW_APP, *NEW_EXTS], datetime.now(UTC)) == []


def test_a_profile_without_the_tv_is_recorded_then_refused_and_the_next_build_registers(
        tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    xcode = Xcode(tmp_path, monkeypatch, devices=(OTHER_TV,))
    with pytest.raises(SigningError) as caught:
        _sign(cfg, tmp_path)
    assert caught.value.message == "Xcode's profile doesn't include this Apple TV. Build again to let Xcode add it."
    assert [s["bundle_id"] for s in xcode.stubs] == [NEW_APP] and xcode.signs == []
    assert registry.new_app_ids(_log(cfg), TEAM, [NEW_APP], datetime.now(UTC)) == []
    assert not registry.is_provisioned(_log(cfg), TEAM, TV)

    again = Xcode(tmp_path, monkeypatch)
    _sign(cfg, tmp_path)
    assert again.stubs[0]["register"] is True


def test_the_tv_is_found_in_the_profile_whatever_its_case(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    xcode = Xcode(tmp_path, monkeypatch, devices=(TV.lower(),))
    _sign(cfg, tmp_path)
    assert len(xcode.signs) == 1


def test_extensions_over_the_weekly_room(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    _seen_this_week(cfg, registry.WEEKLY_LIMIT - 1)
    xcode = Xcode(tmp_path, monkeypatch)
    with pytest.raises(build.ExtensionsOverLimit) as caught:
        _sign(cfg, tmp_path)
    assert (caught.value.needed, caught.value.left) == (2, 1)
    assert caught.value.message == "Keeping its 2 extensions needs 2 more App IDs than this week has left."
    assert caught.value.next_step == build.WITHOUT_EXTENSIONS == "extensions-over-limit"
    assert xcode.stubs == [], "counted before any xcodebuild"

    # Without them: only the app's own ID, from a payload with no extension in it.
    _sign(cfg, tmp_path, keep_extensions=False)
    assert [s["bundle_id"] for s in xcode.stubs] == [NEW_APP]
    (signing,) = xcode.signs
    assert not any(".appex/" in name for name in signing["names"])
    assert "Payload/Example.app/Example" in signing["names"]
    assert set(signing["profiles"]) == {NEW_APP}


def test_extensions_over_the_room_in_terminal_name_the_flag(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    _seen_this_week(cfg, registry.WEEKLY_LIMIT - 1)
    Xcode(tmp_path, monkeypatch)
    with pytest.raises(build.ExtensionsOverLimit) as terminal:
        _sign(cfg, tmp_path)
    assert "--no-extensions" in (terminal.value.hint or "")
    with pytest.raises(build.ExtensionsOverLimit) as app:
        _sign(cfg, tmp_path, emitter=JsonEmitter())
    assert app.value.hint is None, "the app offers its own answer (next_step)"


def test_an_app_whose_own_id_doesn_t_fit_says_when_one_frees_up(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    _seen_this_week(cfg, registry.WEEKLY_LIMIT)
    xcode = Xcode(tmp_path, monkeypatch)
    with pytest.raises(StubError) as caught:
        _sign(cfg, tmp_path, keep_extensions=False)
    assert caught.value.kind == "app-id-limit"
    assert caught.value.message.startswith("Your free Apple ID can make 10 App IDs a week, and this week's are used.")
    assert xcode.stubs == []


def test_ids_already_made_this_week_cost_nothing(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    _seen_this_week(cfg, registry.WEEKLY_LIMIT - 3)
    first = Xcode(tmp_path, monkeypatch)
    _sign(cfg, tmp_path)
    assert len(first.stubs) == 3
    # The week is now full, but this app's three IDs are already among it.
    again = Xcode(tmp_path, monkeypatch)
    _sign(cfg, tmp_path)
    assert len(again.stubs) == 3


# --- what's said about dropped entitlements ---------------------------------------


def test_dropped_entitlements_are_said_in_words() -> None:
    assert sign.ENTITLEMENT_WORDS["aps-environment"] == "push notifications"
    assert sign.ENTITLEMENT_WORDS["com.apple.developer.icloud-services"] == "iCloud"
    said = build.dropped_warning
    assert said("Example", ("aps-environment", "com.apple.developer.icloud-services")) == (
        "Example won't have push notifications or iCloud: a free Apple ID can't use them.")
    assert said("Example", ("aps-environment", "com.apple.developer.icloud-container-identifiers",
                            "com.apple.developer.icloud-services", "com.example.one", "com.example.two")) == (
        "Example won't have push notifications, iCloud or 2 other features: a free Apple ID can't use them.")
    assert said("Example", ("com.example.one",)) == (
        "Example won't have 1 other feature: a free Apple ID can't use it.")
    assert said("Example", ()) is None


# --- the build ------------------------------------------------------------------------


def _facts() -> TVFacts:
    return TVFacts(udid=TV, name="Example TV", product_type="AppleTV14,1",
                   model="Apple TV 4K (3rd generation)", os_version="27.0",
                   build_version="24J000", device_class="AppleTV", developer_mode=True)


def _real_checklist(tmp_path: Path, monkeypatch) -> None:
    """The real checklist over a made-up Xcode 26.2 whose only free team is
    ABCDE12345, with the TV paired in it and in Graft."""
    from .test_xcode_tv_checklist import FakeRunner, _graft_tvs, _tv, _xcode

    copy = _xcode(tmp_path)
    monkeypatch.setattr(checklist, "find_xcodes", lambda runner: [copy])
    monkeypatch.setattr(checklist, "make_runner", FakeRunner)
    _graft_tvs(monkeypatch, [_tv()])


def _build(tmp_path: Path, capsys, monkeypatch, *, ready: bool | None = True, dropped: tuple[str, ...] = (),
           keep_extensions: bool = True, dry_run: bool = False, team: str = TEAM,
           skip_install: bool = False, device: str | None = None,
           failing_tvs: tuple[str | None, ...] = ()) -> SimpleNamespace:
    """A free TV build, every outside step a stand-in. `ready` None runs the
    real checklist (`_real_checklist`)."""
    cfg = _config(tmp_path, team)
    cached = _ipa(cfg.cache_dir / "com.example.app_2.0.ipa")
    tweaked = tmp_path / "tweaked.ipa"
    tweaked.write_bytes(b"PK tweaked")
    signed_with: list[dict] = []

    def sign_for_tv(cfg_, app, ipa_in, ipa_out, *, tv_udid, emitter, keep_extensions=True, runner=None):
        signed_with.append({"app": app.name, "ipa_in": ipa_in, "tv": tv_udid,
                            "keep_extensions": keep_extensions, "emitter": emitter})
        ipa_out.write_bytes(b"PK signed through Xcode")
        return TVSigned(output_ipa=ipa_out, team_id=TEAM, expires=datetime.now(UTC) + timedelta(days=7),
                        ids={APP_ID: NEW_APP}, dropped=dropped)

    monkeypatch.setattr(build, "sign_for_tv", sign_for_tv)
    if ready is None:
        _real_checklist(tmp_path, monkeypatch)
    else:
        monkeypatch.setattr(checklist, "run_checklist",
                            lambda cfg_, tv, *, runner, workdir: _ready(tmp_path) if ready and tv not in failing_tvs
                            else _not_ready(tmp_path))
    monkeypatch.setattr(preflight, "check_tools", lambda tools=None: [])
    installed: list[tuple[bytes, str]] = []
    free: list[bool] = []

    def install_on_tv(ipa, udid, *, app, device, state_dir, free_signed=False):
        installed.append((ipa.read_bytes(), udid))
        free.append(free_signed)
        return InstallResult(udid=udid, stdout="Install: Complete", stderr="")

    monkeypatch.setattr(installer, "_install_on_tv", install_on_tv)
    acquire = MagicMock(return_value=CachedIPA(cached, APP_ID, "2.0"))
    target = cli_mod.Target(TV, "Example TV", "network", platform="tvos")
    log = BuildLog(cfg.state_dir / "log.sqlite")
    error = None
    monkeypatch.setattr(installer, "resolve_tv", lambda cfg_, udid=None: cli_mod.Target(
        udid or TV, "Example TV", "network", platform="tvos"))
    with patch.object(cli_mod, "resolve_target", MagicMock(return_value=target)), \
         patch.object(cli_mod, "_probe_tv", MagicMock(return_value=preflight.TVProbe(facts=_facts()))), \
         patch.object(cli_mod, "acquire_ipa", acquire), \
         patch.object(cli_mod, "run_cyan", MagicMock(return_value=CyanResult(tweaked, "", ""))), \
         patch.object(cli_mod, "run_zsign", MagicMock(side_effect=AssertionError("zsign ran"))):
        try:
            cli_mod._build_one(
                cfg=cfg, log=log, app_name="example", dry_run=dry_run, skip_install=skip_install,
                skip_decrypt_check=True, verbose=False, device=device, emitter=JsonEmitter(),
                keep_extensions=keep_extensions,
            )
        except GraftError as e:
            error = e
    events = [json.loads(line) for line in capsys.readouterr().out.splitlines() if line.startswith("{")]
    return SimpleNamespace(events=events, error=error, signed_with=signed_with, installed=installed,
                           acquire=acquire, log=log, tweaked=tweaked, free_signed=free)


def _stages(events: list[dict]) -> list[tuple[str, str]]:
    return [(e["name"], e["status"]) for e in events if e["type"] == "stage"]


def test_free_tv_build_signs_through_xcode_not_zsign(tmp_path, capsys, monkeypatch) -> None:
    run = _build(tmp_path, capsys, monkeypatch)
    assert run.error is None, run.error
    stages = _stages(run.events)
    assert stages.index(("sign", "start")) < stages.index(("sign", "end")) < stages.index(("install", "start"))
    (signed,) = run.signed_with
    assert signed["ipa_in"] == run.tweaked and signed["tv"] == TV and signed["keep_extensions"] is True
    assert run.installed == [(b"PK signed through Xcode", TV)]
    assert run.free_signed == [True], "its install says the free-app limit as one"
    (row,) = run.log.recent("example", limit=1)
    assert row["signing_team"] == TEAM and row["success"] == 1
    (end,) = [e for e in run.events if e["type"] == "build-end"]
    assert end["ok"] is True


def test_no_extensions_reaches_the_signing(tmp_path, capsys, monkeypatch) -> None:
    run = _build(tmp_path, capsys, monkeypatch, keep_extensions=False)
    assert run.error is None, run.error
    assert run.signed_with[0]["keep_extensions"] is False


def test_a_dry_run_signs_nothing_and_registers_nothing(tmp_path, capsys, monkeypatch) -> None:
    run = _build(tmp_path, capsys, monkeypatch, dry_run=True)
    assert run.error is None, run.error
    assert run.signed_with == [] and run.installed == []
    assert ("sign", "start") in _stages(run.events)


def test_skip_install_checks_the_named_tv_it_signs_for(tmp_path, capsys, monkeypatch) -> None:
    # The default TV fails a row (and so does a pre-flight with no TV named, which
    # asks for the default); the named one, which signing goes to, is fine.
    named = "0000XXXX-XXXXXXXXXXXXXX0B"
    assert named != TV
    run = _build(tmp_path, capsys, monkeypatch, skip_install=True, device=named, failing_tvs=(None, TV))
    assert run.error is None
    assert [s["tv"] for s in run.signed_with] == [named]


def test_free_tv_build_with_a_failing_checklist_stops_before_acquire(tmp_path, capsys, monkeypatch) -> None:
    run = _build(tmp_path, capsys, monkeypatch, ready=False)
    assert isinstance(run.error, PreflightError)
    assert run.error.message == checklist.FIX_OPEN_XCODE
    assert _stages(run.events) == []
    run.acquire.assert_not_called()
    assert run.signed_with == []


def test_a_configured_team_xcode_doesn_t_have_stops_before_acquire(tmp_path, capsys, monkeypatch) -> None:
    """R22: the pre-flight catches what signing would refuse. Xcode's only
    free team isn't the configured one, so the Apple ID row fails."""
    run = _build(tmp_path, capsys, monkeypatch, ready=None, team="KLMNO12345")
    assert isinstance(run.error, PreflightError)
    assert run.error.message == checklist.FIX_CHOOSE_ID
    assert _stages(run.events) == [] and run.signed_with == []
    run.acquire.assert_not_called()

    # The configured team, which Xcode has: the same checklist is ready.
    ok = _build(tmp_path / "ok", capsys, monkeypatch, ready=None)
    assert ok.error is None, ok.error
    assert ok.signed_with[0]["tv"] == TV


def test_dropped_entitlements_are_said_once(tmp_path, capsys, monkeypatch) -> None:
    run = _build(tmp_path, capsys, monkeypatch,
                 dropped=("aps-environment", "com.apple.developer.icloud-services"))
    assert run.error is None, run.error
    warnings = [e["line"] for e in run.events if e["type"] == "log" and e.get("source") == "warning"]
    said = "Example won't have push notifications or iCloud: a free Apple ID can't use them."
    assert warnings.count(said) == 1
    assert sum("free Apple ID can't use" in w for w in warnings) == 1


def test_dropped_app_groups_are_named_once_in_the_build_warning(tmp_path, capsys, monkeypatch) -> None:
    run = _build(tmp_path, capsys, monkeypatch, dropped=(GROUPS,))
    assert run.error is None, run.error
    warnings = [e["line"] for e in run.events if e["type"] == "log" and e.get("source") == "warning"]
    assert warnings.count("Example won't have app groups: a free Apple ID can't use them.") == 1
    assert sum("app groups" in w for w in warnings) == 1


def test_paid_tv_build_is_unchanged(tmp_path, capsys, monkeypatch) -> None:
    """tests/test_cli_build_appletv.py passes unedited; and its build never
    imports the Xcode route: importing it fails here, and nothing tried."""
    from .test_cli_build_appletv import _build as paid_build

    monkeypatch.setitem(sys.modules, "graft_ipa.xcode_tv.build", None)
    assert not hasattr(cli_mod, "sign_for_tv")
    events, error, _checks, install, signed = paid_build(tmp_path, capsys)
    assert error is None, error
    assert signed["target"] == TV and install.call_args.kwargs["platform"] == "tvos"
    (end,) = [e for e in events if e["type"] == "build-end"]
    assert end["ok"] is True


# --- --no-extensions --------------------------------------------------------------------


def test_the_build_verb_takes_no_extensions(monkeypatch) -> None:
    seen: list[dict] = []
    monkeypatch.setattr(cli_mod, "_build_one", lambda **kwargs: seen.append(kwargs))
    cli_mod._verb_build_apps(cfg=MagicMock(), apps=["example"], dry_run=False, skip_install=False,
                             for_playcover=False, skip_decrypt_check=False, verbose=False, device=None,
                             json_mode=False, no_extensions=True)
    assert seen[0]["keep_extensions"] is False
    seen.clear()
    cli_mod._verb_build_apps(cfg=MagicMock(), apps=["example"], dry_run=False, skip_install=False,
                             for_playcover=False, skip_decrypt_check=False, verbose=False, device=None,
                             json_mode=False, no_extensions=False)
    assert seen[0]["keep_extensions"] is True


@pytest.mark.parametrize("verb", [["--check"], ["--reinstall-build", "1"], ["example", "--export-ipa", "x.ipa"]])
def test_a_verb_that_can_t_sign_through_xcode_refuses_no_extensions(tmp_path, verb) -> None:
    """A check signs nothing; a re-install re-ships its archive; an export
    stops before signing. None can run out of App IDs, so none takes it."""
    from typer.testing import CliRunner

    result = CliRunner().invoke(cli_mod.app, ["--config", str(tmp_path / "nowhere.yaml"), *verb,
                                              "--no-extensions"])
    assert result.exit_code == 2, result.output
    assert f"--no-extensions is not valid with {verb[0] if verb[0] != 'example' else '--export-ipa'}" in \
        " ".join(result.stderr.split())


def test_update_takes_no_extensions_to_the_builds_it_runs(tmp_path, monkeypatch) -> None:
    """R23: `--update` builds an Apple TV app whose newer IPA is staged, so
    its build can run out of App IDs (`ExtensionsOverLimit`) like a plain
    one: it takes `--no-extensions`, and each build it runs gets it."""
    from graft_ipa import update_run

    from .test_cli_modifier_gate import _opts

    assert not cli_mod._ModifierGate().selected(_opts(update_flag=True, apps=["example"], no_extensions=True))

    made: list[dict] = []
    real = cli_mod._update_pipeline
    monkeypatch.setattr(cli_mod, "_update_pipeline", lambda emitter, **kw: made.append(kw) or real(emitter, **kw))
    ran: list = []
    monkeypatch.setattr(update_run, "run", lambda cfg, targets, **kw: ran.append(kw["pipeline"]) or 0)
    cli_mod._verb_update(cfg=_config(tmp_path), apps=["example"], update_all=None, plan_only=None,
                         quick_plan=None, with_affected=None, trust_tweak=None, json_mode=False,
                         no_extensions=True)
    assert made == [{"keep_extensions": False}]

    built: list[dict] = []
    monkeypatch.setattr(cli_mod, "_build_one", lambda **kwargs: built.append(kwargs))
    ran[0].build(cfg=_config(tmp_path), app_name="example", device=TV, emitter=None)
    assert built[0]["keep_extensions"] is False and built[0]["app_name"] == "example"
    real(None).build(cfg=_config(tmp_path), app_name="example", device=TV, emitter=None)
    assert built[1]["keep_extensions"] is True, "without the flag, an update keeps them"


def test_only_the_build_and_update_take_no_extensions() -> None:
    """The verbs that can reach `sign_for_tv`; every other one refuses it."""
    import inspect

    takers = {v.flag for v in cli_mod._VERBS
              if isinstance(v, cli_mod._Verb) and "no_extensions" in inspect.signature(v.run).parameters}
    assert takers == {"--update"}
    assert "no_extensions" in inspect.signature(cli_mod._verb_build_apps).parameters


# --- registered ------------------------------------------------------------------------------


def test_registered_for_a_free_team_reads_the_profiles_seen(tmp_path, monkeypatch) -> None:
    cfg = _config(tmp_path)
    monkeypatch.setattr(setup_portal, "refresh_registered_tvs",
                        MagicMock(side_effect=AssertionError("App Store Connect was asked")))
    # No profile seen yet: not registered, and no history database is made to say so.
    assert listing.registered_in(cfg, TV) is False
    assert flow.registered_now(cfg, TV, emitter=None) is False
    assert not (cfg.state_dir / "log.sqlite").exists()

    registry.record_profile(_log(cfg), ProfileInfo(
        bundle_id=NEW_APP, path=Path("/nonexistent"), team_id=TEAM, devices=(TV.lower(),),
        expires=datetime.now(UTC) + timedelta(days=7), cert_sha1s=(SHA,), entitlements={},
    ), datetime.now(UTC))
    assert listing.registered_in(cfg, TV) is True
    assert flow.registered_now(cfg, TV, emitter=None) is True
    assert listing.registered_in(cfg, OTHER_TV) is False
    assert flow.registered_now(cfg, OTHER_TV, emitter=None) is False


def test_the_paid_registered_answers_are_unchanged(tmp_path) -> None:
    from graft_ipa.config import AppStoreConnectConfig

    asc = AppStoreConnectConfig(key_id="ABCDE12345", issuer_id="00000000-0000-0000-0000-000000000000",
                                key_file=tmp_path / "key.p8", device_udids=[],
                                profile_cache_dir=tmp_path / "profiles", tv_udids=[TV.lower()])
    paid = Config(path=tmp_path / "config.yaml", signing=MagicMock(), cache_dir=tmp_path / "cache",
                  built_dir=tmp_path / "built", tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
                  apps={}, app_store_connect=asc)
    assert listing.registered_in(paid, TV) is True
    assert listing.registered_in(paid, OTHER_TV) is False
    assert flow.registered_now(paid, TV, emitter=None) is True
    no_key = Config(path=tmp_path / "config.yaml", signing=MagicMock(), cache_dir=tmp_path / "cache",
                    built_dir=tmp_path / "built", tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
                    apps={})
    assert listing.registered_in(no_key, TV) is None and flow.registered_now(no_key, TV, emitter=None) is None
    assert not (tmp_path / "state" / "log.sqlite").exists()


def test_pairing_on_a_free_team_doesn_t_send_the_person_to_the_developer_portal(tmp_path, monkeypatch) -> None:
    from .test_cli_pair_apple_tv import World
    from .test_cli_pair_apple_tv import _run as pair

    cfg = _config(tmp_path)
    events, error = pair(cfg, World())
    assert error is None
    (paired,) = [e for e in events if e["type"] == "appletv-paired"]
    assert paired["registered"] is False, "Xcode registers it on the first build"
    logs = [e["line"] for e in events if e["type"] == "log"]
    assert not any(flow.NOT_IN_ACCOUNT_START in line for line in logs), logs


# --- a section left from the other account type is inert -----------------------------------------


def _leftover_asc(tmp_path, tv_udids=None):
    from graft_ipa.config import AppStoreConnectConfig

    return AppStoreConnectConfig(key_id="ABCDE12345", issuer_id="00000000-0000-0000-0000-000000000000",
                                 key_file=tmp_path / "key.p8", device_udids=[],
                                 profile_cache_dir=tmp_path / "profiles", tv_udids=tv_udids)


def _free_with_leftover_asc(tmp_path, tv_udids=None) -> Config:
    """A free config, no `xcode_tv`, that still holds a paid account's App Store Connect key."""
    cfg = _config(tmp_path)
    cfg.xcode_tv = None
    cfg.app_store_connect = _leftover_asc(tmp_path, tv_udids)
    return cfg


def test_a_free_config_s_leftover_app_store_connect_key_is_never_read(tmp_path, monkeypatch) -> None:
    from .test_cli_pair_apple_tv import World
    from .test_cli_pair_apple_tv import _run as pair

    monkeypatch.setattr(setup_portal, "refresh_registered_tvs",
                        MagicMock(side_effect=AssertionError("App Store Connect was asked")))
    for saved in (None, [TV.lower()]):
        cfg = _free_with_leftover_asc(tmp_path, saved)
        assert not cfg.tv_through_xcode
        assert listing.registered_in(cfg, TV) is None
        assert flow.registered_now(cfg, TV, emitter=None) is None
    events, error = pair(_free_with_leftover_asc(tmp_path), World())
    assert error is None
    (paired,) = [e for e in events if e["type"] == "appletv-paired"]
    assert paired["registered"] is None
    assert all(e.get("registered") is None for e in events if e["type"] == "device")
    assert any(e["type"] == "device" for e in events)
    logs = [e["line"] for e in events if e["type"] == "log"]
    assert not any(flow.NOT_IN_ACCOUNT_START in line for line in logs), logs


def test_a_free_config_s_leftover_key_says_nothing_of_app_store_connect_without_the_emitter(
        tmp_path, monkeypatch, capsys) -> None:
    monkeypatch.setattr(setup_portal, "refresh_registered_tvs",
                        MagicMock(side_effect=AssertionError("App Store Connect was asked")))
    cfg = _free_with_leftover_asc(tmp_path)
    assert flow.registered_now(cfg, TV, emitter=None) is None
    assert "App Store Connect" not in capsys.readouterr().out


def test_a_paid_config_s_pairing_still_sends_an_unregistered_tv_to_the_portal(tmp_path, monkeypatch) -> None:
    from .test_cli_pair_apple_tv import World
    from .test_cli_pair_apple_tv import _run as pair

    asked = MagicMock(return_value=[])
    monkeypatch.setattr(setup_portal, "refresh_registered_tvs", asked)
    paid = Config(path=tmp_path / "config.yaml", signing=MagicMock(), cache_dir=tmp_path / "cache",
                  built_dir=tmp_path / "built", tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
                  apps={}, app_store_connect=_leftover_asc(tmp_path, [OTHER_TV.lower()]))
    events, error = pair(paid, World())
    assert error is None
    asked.assert_called_once()
    (paired,) = [e for e in events if e["type"] == "appletv-paired"]
    assert paired["registered"] is False
    logs = [e["line"] for e in events if e["type"] == "log"]
    assert any(flow.NOT_IN_ACCOUNT_START in line for line in logs), logs


# --- installd's free-app limit (D4) -------------------------------------------------------------

#: One line per row of `installer.FREE_APP_LIMIT`, in its order: what
#: installd might say. Unverified on a TV (D4): iOS's words, made up around them.
FREE_APP_LIMIT_SAID = (
    "AppInstallError: ApplicationVerificationFailed: Failed to verify code signature of "
    "/var/installd/Library/Caches/com.apple.mobile.installd.staging/temp.Example/extracted/Payload/"
    "Example.app : 0xe8008021 (The maximum number of apps for free development profiles has been reached.)",
    "AppInstallError: ApplicationVerificationFailed: 0xe8008021",
)


def test_every_free_app_limit_phrasing_has_a_fixture_line() -> None:
    assert len(installer.FREE_APP_LIMIT) == len(FREE_APP_LIMIT_SAID)
    for pattern, line in zip(installer.FREE_APP_LIMIT, FREE_APP_LIMIT_SAID, strict=True):
        assert re.search(pattern, line, re.IGNORECASE), (pattern, line)
    # Row 2's line matches only row 2: each row is a phrasing of its own.
    assert not re.search(installer.FREE_APP_LIMIT[0], FREE_APP_LIMIT_SAID[1], re.IGNORECASE)


@pytest.mark.parametrize("said", FREE_APP_LIMIT_SAID)
def test_free_app_limit_refusal_is_plain(tmp_path, monkeypatch, said) -> None:
    from graft_ipa import device_install

    def install_ipa(ipa, **_):
        raise device_install.DeviceInstallError(said)

    monkeypatch.setattr(device_install, "install_ipa", install_ipa)
    with pytest.raises(InstallError) as caught:
        installer.install(tmp_path / "a.ipa", udid=TV, platform="tvos", state_dir=tmp_path,
                          device="Example TV", free_signed=True)
    assert caught.value.message == (
        "This Apple TV has as many apps from a free Apple ID as it allows. Remove one, then try again.")
    assert "/var/installd" not in str(caught.value)


@pytest.mark.parametrize("said", FREE_APP_LIMIT_SAID)
def test_a_paid_tv_install_never_says_the_free_app_limit(tmp_path, monkeypatch, said) -> None:
    """0xe8008021 is unverified on tvOS (D4): an app a paid account signed isn't
    told about a free Apple ID. Its refusal is said as any other is."""
    from graft_ipa import device_install

    def install_ipa(ipa, **_):
        raise device_install.DeviceInstallError(said)

    monkeypatch.setattr(device_install, "install_ipa", install_ipa)
    with pytest.raises(InstallError) as caught:
        installer.install(tmp_path / "a.ipa", udid=TV, platform="tvos", state_dir=tmp_path,
                          device="Example TV")
    assert caught.value.message == "installing on the device failed"
    assert "free Apple ID" not in str(caught.value) + (caught.value.hint or "")


def test_another_verification_failure_still_says_what_it_did(tmp_path, monkeypatch) -> None:
    from graft_ipa import device_install

    def install_ipa(ipa, **_):
        raise device_install.DeviceInstallError(
            "AppInstallError: ApplicationVerificationFailed: 0xe8008015 (A valid provisioning profile "
            "for this executable was not found.)")

    monkeypatch.setattr(device_install, "install_ipa", install_ipa)
    with pytest.raises(InstallError) as caught:
        installer.install(tmp_path / "a.ipa", udid=TV, platform="tvos", state_dir=tmp_path,
                          device="Example TV")
    assert caught.value.message == "installing on the device failed"
    assert "couldn't verify the signature" in (caught.value.hint or "")
