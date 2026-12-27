"""Signing an Apple TV app with the person's own Xcode identity: renamed IDs,
the profile's entitlements, and the inside-out codesign.

Nothing here runs codesign or security: a fake runner answers both, from
made-up output. The certificate hashes and profiles are made up too.
"""

from __future__ import annotations

import plistlib
import re
import struct
import subprocess
import zipfile
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

from graft_ipa import lc_instance, lc_sign
from graft_ipa.errors import SigningError
from graft_ipa.xcode_tv.sign import (
    KeychainRefused,
    NoSigningKey,
    TVSigned,
    pick_identity,
    renamed_ids,
    sign_ipa_for_tv,
    tv_entitlements,
)
from graft_ipa.xcode_tv.stub import ProfileInfo

TEAM = "ABCDE12345"
TV = "0000XXXX-XXXXXXXXXXXXXX0A"
APP_ID = "com.example.app"
EXT_ID = "com.example.app.topshelf"
NEW_APP = f"{APP_ID}.{TEAM}"
NEW_EXT = f"{APP_ID}.{TEAM}.topshelf"
GROUPS = "com.apple.security.application-groups"
MACHO = struct.pack("<I", 0xFEEDFACF) + b"\0" * 60
SHA_A = "0123456789ABCDEF0123456789ABCDEF0123ABCD"
SHA_B = "FEDCBA9876543210FEDCBA9876543210FEDC4321"
FIND_IDENTITY = ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"]
NO_KEY = ("This Mac doesn't have your Xcode signing key. In Xcode, open Settings › Apple Accounts, "  # noqa: RUF001
          "choose Manage Certificates, and add an Apple Development certificate.")


def _identities(*sha1s: str) -> str:
    """What `security find-identity -v -p codesigning` prints, made up."""
    lines = [f'  {n}) {sha} "Apple Development: Example Name (ABCDE12345)"' for n, sha in enumerate(sha1s, 1)]
    return "\n".join([*lines, f"     {len(sha1s)} valid identities found", ""])


class FakeRunner:
    """`security find-identity` lists `identities`. `codesign -d` answers
    with `requested[<binary name>]`'s entitlements (none: exit 1, as for an
    unsigned binary). A signing call on a path named `fail_on` exits 1 with
    `stderr`; every other call succeeds. `entitlements` keeps what each
    signing call's `--entitlements` file held, by the signed path's name."""

    def __init__(self, *, identities: tuple[str, ...] = (SHA_A,), requested: dict | None = None,
                 fail_on: str | None = None, stderr: str = "") -> None:
        self.identities = identities
        self.requested = requested or {}
        self.fail_on, self.stderr = fail_on, stderr
        self.calls: list[list[str]] = []
        self.entitlements: dict[str, dict] = {}

    def run(self, cmd, *, env=None, cwd=None, timeout=600):
        cmd = [str(c) for c in cmd]
        self.calls.append(cmd)
        if cmd[0] == "/usr/bin/security":
            return subprocess.CompletedProcess(cmd, 0, _identities(*self.identities), "")
        assert cmd[0] == "/usr/bin/codesign", cmd
        if cmd[1] == "-d":
            ents = self.requested.get(Path(cmd[-1]).name)
            if ents is None:
                return subprocess.CompletedProcess(cmd, 1, "", "code object is not signed at all")
            return subprocess.CompletedProcess(cmd, 0, plistlib.dumps(ents).decode(), "")
        if cmd[1] == "-f" and "--entitlements" in cmd:
            ents_file = Path(cmd[cmd.index("--entitlements") + 1])
            self.entitlements[Path(cmd[-1]).name] = plistlib.loads(ents_file.read_bytes())
        if cmd[1] == "-f" and Path(cmd[-1]).name == self.fail_on:
            return subprocess.CompletedProcess(cmd, 1, "", self.stderr)
        return subprocess.CompletedProcess(cmd, 0, "", "")

    def signed(self) -> list[str]:
        """Each path given to `codesign -f`, from Payload/ on, in order."""
        return [c[-1].split("/Payload/", 1)[1] for c in self.calls if c[:2] == ["/usr/bin/codesign", "-f"]]


def _bundle(path: Path, bundle_id: str, exe: str, extra: dict | None = None) -> Path:
    path.mkdir(parents=True)
    info = {"CFBundleIdentifier": bundle_id, "CFBundleExecutable": exe, **(extra or {})}
    (path / "Info.plist").write_bytes(plistlib.dumps(info))
    (path / exe).write_bytes(MACHO)
    return path


def _ipa(tmp_path: Path, *, app_id: str = APP_ID, ext_id: str = EXT_ID, app_extra: dict | None = None,
         ext_extra: dict | None = None) -> Path:
    """An unsigned tvOS app as a Debug build lays one out: a framework with a
    loose dylib in it, a dylib in Frameworks, the `.debug.dylib` and
    `__preview.dylib` beside the executable, and a Top Shelf extension with
    a framework and a loose dylib of its own."""
    root = tmp_path / "src"
    app = _bundle(root / "Payload" / "Example.app", app_id, "Example", app_extra)
    (app / "Example.debug.dylib").write_bytes(MACHO)
    (app / "__preview.dylib").write_bytes(MACHO)
    (app / "Assets.car").write_bytes(b"not a Mach-O")
    kit = _bundle(app / "Frameworks" / "Kit.framework", "com.example.kit", "Kit")
    (kit / "libKitExtra.dylib").write_bytes(MACHO)
    (app / "Frameworks" / "libswiftExample.dylib").write_bytes(MACHO)
    ext = _bundle(app / "PlugIns" / "TopShelf.appex", ext_id, "TopShelf", ext_extra)
    (ext / "libTopShelfExtra.dylib").write_bytes(MACHO)
    _bundle(ext / "Frameworks" / "Inner.framework", "com.example.inner", "Inner")
    ipa = tmp_path / "in.ipa"
    with zipfile.ZipFile(ipa, "w") as z:
        for f in sorted(root.rglob("*")):
            if f.is_file():
                z.write(f, f.relative_to(root).as_posix())
    return ipa


def _profile(tmp_path: Path, bundle_id: str, *, sha1s: tuple[str, ...] = (SHA_A,), days: int = 7,
             groups: tuple[str, ...] = ()) -> ProfileInfo:
    path = tmp_path / "profiles" / f"{bundle_id}.mobileprovision"
    path.parent.mkdir(exist_ok=True)
    path.write_bytes(f"the profile for {bundle_id}".encode())
    ents: dict = {"application-identifier": f"{TEAM}.{bundle_id}", "com.apple.developer.team-identifier": TEAM,
                  "get-task-allow": True, "keychain-access-groups": [f"{TEAM}.*"]}
    if groups:
        ents[GROUPS] = list(groups)
    return ProfileInfo(bundle_id=bundle_id, path=path, team_id=TEAM, devices=(TV,),
                       expires=datetime.now(UTC) + timedelta(days=days), cert_sha1s=sha1s, entitlements=ents)


def _profiles(tmp_path: Path, *, app_sha1s=(SHA_A,), ext_sha1s=(SHA_A,)) -> dict[str, ProfileInfo]:
    return {NEW_APP: _profile(tmp_path, NEW_APP, sha1s=app_sha1s),
            NEW_EXT: _profile(tmp_path, NEW_EXT, sha1s=ext_sha1s, days=6)}


def _sign(tmp_path: Path, runner: FakeRunner, ipa: Path | None = None, **profile_kw) -> TVSigned:
    return sign_ipa_for_tv(ipa or _ipa(tmp_path), tmp_path / "out.ipa", team=TEAM,
                           profiles=_profiles(tmp_path, **profile_kw), runner=runner)


def _read(ipa: Path, name: str) -> bytes:
    with zipfile.ZipFile(ipa) as z:
        return z.read(f"Payload/Example.app/{name}")


def _codesigns(runner: FakeRunner) -> list[list[str]]:
    return [c for c in runner.calls if c[0] == "/usr/bin/codesign"]


# ---- bundle IDs ----


def test_app_and_extension_ids_are_renamed_under_the_app() -> None:
    assert renamed_ids("com.example.app", ["com.example.app.topshelf"], "ABCDE12345") == {
        "com.example.app": "com.example.app.ABCDE12345",
        "com.example.app.topshelf": "com.example.app.ABCDE12345.topshelf"}


def test_extension_outside_the_app_id_is_refused(tmp_path: Path) -> None:
    with pytest.raises(SigningError, match=re.escape("com.other.ext")):
        renamed_ids(APP_ID, ["com.other.ext"], TEAM)

    runner = FakeRunner()
    with pytest.raises(SigningError, match=re.escape("com.other.ext")):
        _sign(tmp_path, runner, _ipa(tmp_path, ext_id="com.other.ext"))
    assert runner.calls == []
    assert not (tmp_path / "out.ipa").exists()


def test_already_suffixed_ids_are_not_suffixed_again() -> None:
    assert renamed_ids(NEW_APP, [NEW_EXT], TEAM) == {NEW_APP: NEW_APP, NEW_EXT: NEW_EXT}


def test_a_resign_under_another_team_strips_the_earlier_teams_suffix() -> None:
    assert renamed_ids("com.example.app.AAAAA11111", ["com.example.app.AAAAA11111.TopShelf"],
                       "BBBBB22222", previous="AAAAA11111") == {
        "com.example.app.AAAAA11111": "com.example.app.BBBBB22222",
        "com.example.app.AAAAA11111.TopShelf": "com.example.app.BBBBB22222.TopShelf"}


def test_a_resign_under_the_same_team_keeps_the_ids() -> None:
    assert renamed_ids(NEW_APP, [NEW_EXT], TEAM, previous=TEAM) == {NEW_APP: NEW_APP, NEW_EXT: NEW_EXT}


def test_a_fresh_ipa_gains_one_suffix_even_when_a_previous_team_is_named() -> None:
    assert renamed_ids("com.example.app", ["com.example.app.TopShelf"], "BBBBB22222",
                       previous="AAAAA11111") == {
        "com.example.app": "com.example.app.BBBBB22222",
        "com.example.app.TopShelf": "com.example.app.BBBBB22222.TopShelf"}


@pytest.mark.parametrize("no_key_first", [False, True], ids=["first-try", "after-the-retry"])
def test_sign_for_tv_signs_one_suffix_for_an_archive_another_team_signed(
        tmp_path: Path, monkeypatch, no_key_first: bool) -> None:
    """The whole chain a re-sign takes (`sign_for_tv` → `_read` and
    `sign_ipa_for_tv` → `renamed_ids`), with only Xcode, the stub and codesign
    made up: an archive signed as AAAAA11111, signed again under
    BBBBB22222, gets one suffix, in the profiles asked for and in the IDs
    signed into the IPA."""
    from graft_ipa.config import AppConfig, Config, CyanOptions, XcodeTVConfig
    from graft_ipa.xcode_tv import build, checklist, stub
    from graft_ipa.xcode_tv.checklist import Checklist, Row
    from graft_ipa.xcode_tv.xcode import XcodeCopy

    old, new = "AAAAA11111", "BBBBB22222"
    cfg = Config(
        path=tmp_path / "config.yaml", signing=None, cache_dir=tmp_path / "cache",
        built_dir=tmp_path / "built", tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={"example": AppConfig(
            name="example", bundle_id=APP_ID, preferred_version="latest", tweaks=[],
            cyan=CyanOptions(display_name="Example"), delivery="sideload", platform="tvos")},
        default_tv_udid=TV, xcode_tv=XcodeTVConfig(team_id=new))
    copy = XcodeCopy(tmp_path / "Xcode.app", (26, 2), "17C52", (26, 2))
    ready = Checklist([Row(k, True, label, None, None) for k, label in checklist.LABELS.items()],
                      True, copy, new, [new])
    asked: list[str] = []
    # With no key on the Mac the first signing finds none; the stub's second
    # round (as Xcode makes a certificate) brings it back, and signing is tried again.
    runner = runner_ = FakeRunner(identities=() if no_key_first else (SHA_A,))

    def stub_profile(copy_, *, team_id, bundle_id, tv_udid, register, runner, workdir, log=None):
        if bundle_id in asked:
            runner_.identities = (SHA_A,)
        asked.append(bundle_id)
        return _profile(tmp_path, bundle_id)

    monkeypatch.setattr(checklist, "run_checklist", lambda cfg_, tv, *, runner, workdir: ready)
    monkeypatch.setattr(stub, "stub_profile", stub_profile)
    ipa = _ipa(tmp_path, app_id=f"{APP_ID}.{old}", ext_id=f"{APP_ID}.{old}.topshelf")
    out = tmp_path / "re-signed.ipa"
    signed = build.sign_for_tv(cfg, cfg.apps["example"], ipa, out, tv_udid=TV, emitter=None,
                               runner=runner, previous_team=old)

    want = {f"{APP_ID}.{new}", f"{APP_ID}.{new}.topshelf"}
    assert set(asked) == want
    assert (len(asked) == 4) == no_key_first, "the retry round happened exactly when the key was missing"
    assert set(signed.ids.values()) == want
    with zipfile.ZipFile(out) as z:
        plists = {n: plistlib.loads(z.read(n)) for n in z.namelist() if n.endswith("Info.plist")}
    assert {plists["Payload/Example.app/Info.plist"]["CFBundleIdentifier"],
            plists["Payload/Example.app/PlugIns/TopShelf.appex/Info.plist"]["CFBundleIdentifier"]} == want


def test_info_plist_values_equal_to_an_old_id_are_renamed(tmp_path: Path) -> None:
    ipa = _ipa(tmp_path, app_extra={
        "ExampleExtensionID": EXT_ID,
        "CFBundleURLTypes": [{"CFBundleURLSchemes": [APP_ID, "example"]}],
        "ExampleURL": f"https://{APP_ID}/x",
        "ExampleOther": f"{APP_ID}.other",
    }, ext_extra={"NSExtension": {"NSExtensionAttributes": {"ExampleHostApp": APP_ID}}})

    _sign(tmp_path, FakeRunner(), ipa)

    app = plistlib.loads(_read(tmp_path / "out.ipa", "Info.plist"))
    assert app["CFBundleIdentifier"] == NEW_APP
    assert app["ExampleExtensionID"] == NEW_EXT
    assert app["CFBundleURLTypes"] == [{"CFBundleURLSchemes": [NEW_APP, "example"]}]
    assert app["ExampleURL"] == f"https://{APP_ID}/x", "only an exact match is an ID"
    assert app["ExampleOther"] == f"{APP_ID}.other"
    ext = plistlib.loads(_read(tmp_path / "out.ipa", "PlugIns/TopShelf.appex/Info.plist"))
    assert ext["CFBundleIdentifier"] == NEW_EXT
    assert ext["NSExtension"] == {"NSExtensionAttributes": {"ExampleHostApp": NEW_APP}}
    kit = plistlib.loads(_read(tmp_path / "out.ipa", "Frameworks/Kit.framework/Info.plist"))
    assert kit["CFBundleIdentifier"] == "com.example.kit"


# ---- entitlements ----


def test_entitlements_are_the_profiles_and_the_rest_is_dropped() -> None:
    requested = {"aps-environment": "production", "com.apple.developer.icloud-services": ["CloudKit"],
                 GROUPS: ["group.com.example.shared"]}
    profile = {"application-identifier": f"{TEAM}.{NEW_APP}", "com.apple.developer.team-identifier": TEAM,
               "get-task-allow": True, "keychain-access-groups": [f"{TEAM}.*"],
               GROUPS: ["group.com.example.shared", f"group.com.example.other.{TEAM}"]}

    ents, dropped = tv_entitlements(requested, profile)

    assert ents == profile
    assert dropped == ["aps-environment", "com.apple.developer.icloud-services"]


# App groups are checked group by group (`tv_entitlements`), and only they are.

_PROFILE = {"application-identifier": f"{TEAM}.{NEW_APP}", "com.apple.developer.team-identifier": TEAM,
            "get-task-allow": True}


def test_a_requested_group_the_profiles_list_lacks_is_dropped() -> None:
    profile = {**_PROFILE, GROUPS: ["group.com.example.shared"]}
    ents, dropped = tv_entitlements({GROUPS: ["group.com.example.shared", "group.com.example.other"]}, profile)
    assert dropped == [GROUPS] and ents == profile


def test_an_empty_profile_list_drops_every_requested_group() -> None:
    """A free team's profile has the key with no groups (probe, 2026-12-14): the person is
    told the app won't have them."""
    ents, dropped = tv_entitlements({GROUPS: ["group.com.example.shared"]}, {**_PROFILE, GROUPS: []})
    assert dropped == [GROUPS] and ents[GROUPS] == []


def test_a_request_with_no_groups_asks_for_nothing() -> None:
    for profile in (_PROFILE, {**_PROFILE, GROUPS: []}):
        assert tv_entitlements({GROUPS: [], "get-task-allow": True}, profile)[1] == []


def test_keychain_access_groups_are_kept_whatever_prefix_they_ask_with() -> None:
    """The app asks with its developer's team prefix, and the profile grants `<TEAMID>.*`:
    no item check here, or every app would lose "1 other feature" it has."""
    profile = {**_PROFILE, "keychain-access-groups": [f"{TEAM}.*"]}
    requested = {"keychain-access-groups": ["DEVTEAM123.com.example.app", "DEVTEAM123.com.example.shared"]}
    assert tv_entitlements(requested, profile) == (profile, [])



def test_app_groups_are_dropped_like_any_key_the_profile_lacks() -> None:
    """A free team's profile has no app groups (probe, 2026-12-14), so a request for them is
    dropped, whatever the profile says: no error, and the key isn't signed."""
    requested = {GROUPS: ["group.com.example.app"], "get-task-allow": True}
    profile = {"application-identifier": f"{TEAM}.{NEW_APP}", "com.apple.developer.team-identifier": TEAM,
               "get-task-allow": True}
    ents, dropped = tv_entitlements(requested, profile)
    assert dropped == [GROUPS] and GROUPS not in ents and ents == profile


def test_an_app_and_its_extension_both_asking_for_a_group_drop_it_and_name_it_once(tmp_path: Path) -> None:
    ask = {GROUPS: ["group.example.app"]}
    runner = FakeRunner(requested={"Example": ask, "TopShelf": ask})
    signed = _sign(tmp_path, runner)
    assert signed.dropped == (GROUPS,)
    assert all(GROUPS not in ents for ents in runner.entitlements.values())
    from graft_ipa.xcode_tv.build import dropped_warning
    assert dropped_warning("Example Player", signed.dropped) == (
        "Example Player won't have app groups: a free Apple ID can't use them.")


# ---- signing ----


def test_inside_out_order(tmp_path: Path) -> None:
    runner = FakeRunner()
    _sign(tmp_path, runner)

    assert runner.signed() == [
        "Example.app/Frameworks/Kit.framework/libKitExtra.dylib",
        "Example.app/Frameworks/Kit.framework",
        "Example.app/PlugIns/TopShelf.appex/Frameworks/Inner.framework",
        "Example.app/Frameworks/libswiftExample.dylib",
        "Example.app/Example.debug.dylib",
        "Example.app/__preview.dylib",
        "Example.app/PlugIns/TopShelf.appex/libTopShelfExtra.dylib",
        "Example.app/PlugIns/TopShelf.appex",
        "Example.app",
    ]
    final = runner.calls[-1]
    assert final[:4] == ["/usr/bin/codesign", "--verify", "--deep", "--strict"]
    assert final[-1].endswith("/Payload/Example.app")
    for cmd in runner.calls:
        assert "--keychain" not in cmd
    for cmd in (c for c in runner.calls if c[:2] == ["/usr/bin/codesign", "-f"]):
        assert "--deep" not in cmd
        assert cmd[2:4] == ["-s", SHA_A]


def test_each_bundle_gets_its_own_profile_and_entitlements(tmp_path: Path) -> None:
    runner = FakeRunner(requested={"Example": {"aps-environment": "production"},
                                   "TopShelf": {"com.apple.developer.icloud-services": ["CloudKit"]}})
    profiles = _profiles(tmp_path)

    signed = sign_ipa_for_tv(_ipa(tmp_path), tmp_path / "out.ipa", team=TEAM, profiles=profiles, runner=runner)

    out = tmp_path / "out.ipa"
    assert _read(out, "embedded.mobileprovision") == profiles[NEW_APP].path.read_bytes()
    assert _read(out, "PlugIns/TopShelf.appex/embedded.mobileprovision") == profiles[NEW_EXT].path.read_bytes()
    assert runner.entitlements == {"Example.app": profiles[NEW_APP].entitlements,
                                   "TopShelf.appex": profiles[NEW_EXT].entitlements}
    assert signed == TVSigned(output_ipa=out, team_id=TEAM, expires=profiles[NEW_EXT].expires,
                              ids={APP_ID: NEW_APP, EXT_ID: NEW_EXT},
                              dropped=("aps-environment", "com.apple.developer.icloud-services"))


def test_pick_identity_reads_find_identity() -> None:
    runner = FakeRunner(identities=(SHA_B, SHA_A))
    assert pick_identity([SHA_A], runner) == SHA_A
    assert runner.calls == [FIND_IDENTITY]


def test_pick_identity_takes_the_first_profile_sha1_this_mac_has() -> None:
    runner = FakeRunner(identities=(SHA_B,))
    assert pick_identity([SHA_A, SHA_B], runner) == SHA_B
    assert runner.calls == [FIND_IDENTITY]


def test_pick_identity_is_none_when_this_mac_has_none() -> None:
    assert pick_identity([SHA_A, SHA_B], FakeRunner(identities=())) is None
    assert pick_identity([SHA_A], FakeRunner(identities=(SHA_B,))) is None


def test_pick_identity_ignores_case() -> None:
    assert pick_identity([SHA_A], FakeRunner(identities=(SHA_A.lower(),))) == SHA_A
    assert pick_identity([SHA_A.lower()], FakeRunner(identities=(SHA_A,))) == SHA_A.lower()


def test_pick_identity_says_when_it_cant_list_the_keys() -> None:
    """A failed `security` isn't "none listed": Graft doesn't know."""
    class Failing:
        def run(self, cmd, *, env=None, cwd=None, timeout=600):
            return subprocess.CompletedProcess(cmd, 1, "", "security: the keychain search failed")

    with pytest.raises(SigningError) as raised:
        pick_identity([SHA_A], Failing())
    assert raised.value.message == "Graft couldn't list this Mac's signing keys."
    assert raised.value.hint == "security: the keychain search failed"


def test_the_identity_is_one_every_profile_names(tmp_path: Path) -> None:
    runner = FakeRunner(identities=(SHA_A, SHA_B))
    _sign(tmp_path, runner, app_sha1s=(SHA_A, SHA_B), ext_sha1s=(SHA_B,))

    assert runner.calls.count(FIND_IDENTITY) == 1
    assert {tuple(c[2:4]) for c in runner.calls if c[:2] == ["/usr/bin/codesign", "-f"]} == {("-s", SHA_B)}


def test_no_key_for_every_profile_stops_before_any_codesign(tmp_path: Path) -> None:
    runner = FakeRunner(identities=(SHA_A,))
    with pytest.raises(NoSigningKey) as raised:
        _sign(tmp_path, runner, app_sha1s=(SHA_A, SHA_B), ext_sha1s=(SHA_B,))

    assert isinstance(raised.value, SigningError)
    assert raised.value.message == NO_KEY
    assert _codesigns(runner) == []
    assert runner.calls == [FIND_IDENTITY]
    assert not (tmp_path / "out.ipa").exists()


def test_a_bundle_without_a_profile_is_refused_before_anything_runs(tmp_path: Path) -> None:
    runner = FakeRunner()
    with pytest.raises(SigningError, match=re.escape(NEW_EXT)):
        sign_ipa_for_tv(_ipa(tmp_path), tmp_path / "out.ipa", team=TEAM,
                        profiles={NEW_APP: _profile(tmp_path, NEW_APP)}, runner=runner)
    assert runner.calls == []


def test_a_symlink_is_refused_before_the_first_signature(tmp_path: Path, monkeypatch) -> None:
    """zipfile never makes a symlink, so the link is added after extraction:
    whatever unpacks the IPA, a link in the tree stops the run."""
    outside = tmp_path / "outside.dylib"
    outside.write_bytes(MACHO)
    extract = lc_instance.extract_app

    def extract_with_a_link(ipa: Path, dest: Path) -> Path:
        app = extract(ipa, dest)
        (app / "Frameworks" / "Sneaky.dylib").symlink_to(outside)
        return app

    monkeypatch.setattr(lc_instance, "extract_app", extract_with_a_link)
    runner = FakeRunner()
    with pytest.raises(SigningError, match="symlink"):
        _sign(tmp_path, runner)
    assert _codesigns(runner) == []
    assert outside.read_bytes() == MACHO


@pytest.mark.parametrize("stderr", [
    "Example.app: errSecInternalComponent",
    "Example.app: User interaction is not allowed.",
])
def test_keychain_refusal_is_said_plainly(tmp_path: Path, stderr: str) -> None:
    with pytest.raises(KeychainRefused) as raised:
        _sign(tmp_path, FakeRunner(fail_on="Example.app", stderr=stderr))
    assert isinstance(raised.value, SigningError)
    assert raised.value.message == "macOS didn't let Graft use your Xcode signing key."
    assert not (tmp_path / "out.ipa").exists()


def test_another_codesign_failure_is_a_signing_error_with_what_codesign_said(tmp_path: Path) -> None:
    with pytest.raises(SigningError) as raised:
        _sign(tmp_path, FakeRunner(fail_on="Kit.framework", stderr="Kit.framework: bundle format unrecognized"))
    assert not isinstance(raised.value, KeychainRefused)
    assert "Kit.framework" in raised.value.message
    assert raised.value.hint == "Kit.framework: bundle format unrecognized"


def test_lc_sign_argv_unchanged(tmp_path: Path) -> None:
    """With a keychain, `_codesign` is byte for byte what LiveContainer's
    signing ran before; without one, only `--keychain` goes."""
    calls: list[list[str]] = []

    class Recorder(lc_sign.Runner):
        def run(self, cmd, *, cwd=None, check=True):
            calls.append(list(cmd))
            return subprocess.CompletedProcess(cmd, 0, "", "")

    ents = tmp_path / "e.plist"
    lc_sign._codesign(Recorder(), tmp_path / "X.app", "ABCDEF", tmp_path / "k.db", ents)
    lc_sign._codesign(Recorder(), tmp_path / "X.app", "ABCDEF", None, ents)

    assert calls == [
        ["codesign", "-f", "-s", "ABCDEF", "--keychain", str(tmp_path / "k.db"), "--timestamp=none",
         "--generate-entitlement-der", "--entitlements", str(ents), str(tmp_path / "X.app")],
        ["codesign", "-f", "-s", "ABCDEF", "--timestamp=none", "--generate-entitlement-der",
         "--entitlements", str(ents), str(tmp_path / "X.app")],
    ]


def test_app_store_bookkeeping_is_not_a_lost_feature() -> None:
    from graft_ipa.xcode_tv.build import dropped_warning
    assert dropped_warning("Example", ("beta-reports-active",)) is None
    assert dropped_warning("Example", ("beta-reports-active", "aps-environment")) == (
        "Example won't have push notifications: a free Apple ID can't use them.")
