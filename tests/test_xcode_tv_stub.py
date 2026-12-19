"""The Apple TV stub: the committed project, the xcodebuild it gets, the
profile read out of the built app, and Xcode's errors in plain words.

Nothing here runs xcodebuild or `defaults`: a fake runner answers both. Its
"build" writes a made-up profile where Xcode would put the real one. The
certificate bytes in it are made up too.
"""

from __future__ import annotations

import hashlib
import plistlib
import re
import subprocess
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest

from graft_ipa import mobileprovision
from graft_ipa.build_log import BuildLog
from graft_ipa.xcode_tv import registry, stub
from graft_ipa.xcode_tv.stub import ProfileInfo, StubError, stub_profile
from graft_ipa.xcode_tv.xcode import XcodeCopy, xcode_env

FIXTURES = Path(__file__).parent / "fixtures" / "xcode_tv"
TEMPLATE = Path(stub.__file__).resolve().parent.parent / "stubs" / "xcode-tv-stub"
PBXPROJ = TEMPLATE / "Stub.xcodeproj" / "project.pbxproj"

FREE = "ABCDE12345"
PAID = "FGHIJ67890"
TV = "0000XXXX-XXXXXXXXXXXXXX0A"
BUNDLE = "com.example.app"
CERT = b"made-up certificate bytes, not a real certificate"
BUILT = Path("Build/Products/Debug-appletvos/Stub.app/embedded.mobileprovision")


def _copy(tmp_path: Path) -> XcodeCopy:
    return XcodeCopy(app=tmp_path / "Xcode.app", version=(26, 2), build="17C52", tvos_sdk=(26, 2))


def _profile(*, team: str = FREE, platforms=("tvOS",), devices=(TV,), bundle: str = BUNDLE,
             expires: datetime | None = None, certs=(CERT,)) -> bytes:
    """A profile as Xcode writes one into the app, without the CMS envelope
    (`mobileprovision.decode` cuts the plist out of either)."""
    plist = {
        "Name": f"iOS Team Provisioning Profile: {bundle}",
        "TeamIdentifier": [team],
        "ApplicationIdentifierPrefix": [team],
        "Platform": list(platforms),
        "ProvisionedDevices": list(devices),
        "ExpirationDate": expires or (datetime.now(UTC) + timedelta(days=7)).replace(microsecond=0),
        "DeveloperCertificates": list(certs),
        "Entitlements": {"application-identifier": f"{team}.{bundle}",
                         "com.apple.developer.team-identifier": team,
                         "get-task-allow": True, "keychain-access-groups": [f"{team}.*"]},
    }
    return plistlib.dumps(plist, fmt=plistlib.FMT_XML)


class FakeRunner:
    """`defaults export` answers with the fixture's teams (ABCDE12345 free,
    FGHIJ67890 paid). xcodebuild is recorded, with what its build folder
    held then, and either "builds", writing `profile` where Xcode puts the
    built app's, or fails with `stderr`, or raises `raises`."""

    def __init__(self, *, profile: bytes | None = None, code: int = 0, stderr: str = "",
                 stdout: str = "", raises: BaseException | None = None) -> None:
        self.profile = _profile() if profile is None and code == 0 else profile
        self.code, self.stderr, self.stdout, self.raises = code, stderr, stdout, raises
        self.calls: list[list[str]] = []
        self.envs: list[dict | None] = []
        self.held: list[str] = []
        self.entitlements: dict | None = None

    def run(self, cmd, *, env=None, cwd=None, timeout=600):
        cmd = [str(c) for c in cmd]
        self.calls.append(cmd)
        self.envs.append(env)
        if cmd[0] == "/usr/bin/defaults":
            return subprocess.CompletedProcess(cmd, 0, (FIXTURES / "xcode_prefs.plist").read_text(), "")
        assert cmd[0].endswith("/xcodebuild"), cmd
        folder = Path(cmd[cmd.index("-project") + 1]).parent
        self.held = sorted(str(p.relative_to(folder)) for p in folder.rglob("*") if p.is_file())
        entitlements = next(a for a in cmd if a.startswith("CODE_SIGN_ENTITLEMENTS="))
        self.entitlements = plistlib.loads(Path(entitlements.partition("=")[2]).read_bytes())
        if self.raises is not None:
            raise self.raises
        if self.code == 0 and self.profile is not None:
            built = Path(cmd[cmd.index("-derivedDataPath") + 1]) / BUILT
            built.parent.mkdir(parents=True)
            built.write_bytes(self.profile)
        return subprocess.CompletedProcess(cmd, self.code, self.stdout, self.stderr)

    def xcodebuilds(self) -> list[list[str]]:
        return [c for c in self.calls if c[0].endswith("/xcodebuild")]


def _run(tmp_path: Path, runner: FakeRunner, *, register: bool = True, team: str = FREE,
         log: BuildLog | None = None) -> ProfileInfo:
    workdir = tmp_path / "work"
    workdir.mkdir(exist_ok=True)
    return stub_profile(_copy(tmp_path), team_id=team, bundle_id=BUNDLE, tv_udid=TV, register=register,
                        runner=runner, workdir=workdir, log=log)


# --- the committed template ---------------------------------------------------

def test_template_has_no_team_or_bundle_id() -> None:
    text = PBXPROJ.read_text(encoding="utf-8")
    settings = re.findall(r"^\s*([A-Z_]+) = (.*?);$", text, re.M)
    values = lambda key: {v.strip('"') for k, v in settings if k == key}  # noqa: E731
    assert values("CODE_SIGN_STYLE") == {"Automatic"}
    assert values("SDKROOT") == {"appletvos"}
    assert values("TVOS_DEPLOYMENT_TARGET") == {"17.0"}
    assert values("DEVELOPMENT_TEAM") <= {""}
    assert "DevelopmentTeam" not in text
    assert values("PRODUCT_BUNDLE_IDENTIFIER") == {"com.example.stub"}
    # No other bundle ID hides anywhere else in the project (Apple's own type
    # identifiers, com.apple.product-type.*, aren't bundle IDs).
    dotted = set(re.findall(r"\b(?:com|org|net|io)\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", text))
    assert {d for d in dotted if not d.startswith("com.apple.product-type.")} == {"com.example.stub"}
    # The project's one scheme, and its one source, are committed beside it.
    assert (TEMPLATE / "Stub.xcodeproj" / "xcshareddata" / "xcschemes" / "Stub.xcscheme").is_file()
    assert (TEMPLATE / "Stub" / "StubApp.swift").is_file()
    assert (TEMPLATE / "project.yml").is_file() and (TEMPLATE / "README.md").is_file()


# --- the xcodebuild it gets ---------------------------------------------------

def test_stub_argv(tmp_path: Path) -> None:
    runner = FakeRunner()
    _run(tmp_path, runner)
    copy, workdir = _copy(tmp_path), tmp_path / "work"
    [argv] = runner.xcodebuilds()
    folder = Path(argv[argv.index("-project") + 1]).parent
    assert folder.parent == workdir
    assert argv == [str(copy.xcodebuild), "build", "-project", str(folder / "Stub.xcodeproj"), "-scheme", "Stub",
                    "-configuration", "Debug", "-destination", f"id={TV}", "-derivedDataPath", str(folder / "dd"),
                    "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
                    f"DEVELOPMENT_TEAM={FREE}", f"PRODUCT_BUNDLE_IDENTIFIER={BUNDLE}",
                    f"CODE_SIGN_ENTITLEMENTS={folder / 'Stub.entitlements'}"]
    assert runner.envs[runner.calls.index(argv)] == xcode_env(copy)
    # The template was copied in whole before xcodebuild ran.
    assert {"Stub.xcodeproj/project.pbxproj", "Stub/StubApp.swift", "Stub.entitlements"} <= set(runner.held)


def test_without_registration_the_flag_goes_and_the_destination_is_any_apple_tv(tmp_path: Path) -> None:
    """Once the TV is the team's, Xcode's profile for a generic destination
    still lists it (D2, and D6's three runs): the build needn't see the TV."""
    assert stub.GENERIC_AFTER_REGISTRATION is True
    runner = FakeRunner()
    _run(tmp_path, runner, register=False)
    [argv] = runner.xcodebuilds()
    assert "-allowProvisioningDeviceRegistration" not in argv
    assert "-allowProvisioningUpdates" in argv
    assert argv[argv.index("-destination") + 1] == "generic/platform=tvOS"


def test_the_build_that_registers_still_names_the_tv(tmp_path: Path) -> None:
    runner = FakeRunner()
    _run(tmp_path, runner, register=True)
    [argv] = runner.xcodebuilds()
    assert "-allowProvisioningDeviceRegistration" in argv
    assert argv[argv.index("-destination") + 1] == f"id={TV}"


@pytest.mark.parametrize(("generic", "register", "destination"), [
    (False, True, f"id={TV}"),
    (False, False, f"id={TV}"),
    (True, True, f"id={TV}"),
    (True, False, "generic/platform=tvOS"),
])
def test_the_destination_is_generic_only_after_registration_and_only_when_switched_on(
        tmp_path, monkeypatch, generic, register, destination) -> None:
    monkeypatch.setattr(stub, "GENERIC_AFTER_REGISTRATION", generic)
    runner = FakeRunner()
    _run(tmp_path, runner, register=register)
    [argv] = runner.xcodebuilds()
    assert argv[argv.index("-destination") + 1] == destination
    assert ("-allowProvisioningDeviceRegistration" in argv) is register


def test_the_stub_asks_for_no_app_groups_and_passes_an_empty_entitlements_file(tmp_path: Path) -> None:
    """A free team never gets app groups (probe, 2026-12-14): asking fails the build."""
    runner = FakeRunner()
    _run(tmp_path, runner)
    assert runner.entitlements == {}
    assert any(a.startswith("CODE_SIGN_ENTITLEMENTS=") for a in runner.xcodebuilds()[0])
    with pytest.raises(TypeError):
        stub_profile(_copy(tmp_path), team_id=FREE, bundle_id=BUNDLE, tv_udid=TV, register=True,
                     app_groups=["group.example.app"], runner=runner, workdir=tmp_path / "w")  # type: ignore[call-arg]


def test_a_bundle_id_or_udid_that_could_leave_the_folder_or_the_destination_is_refused(tmp_path: Path) -> None:
    for kwargs in ({"bundle_id": "../com.example.app"}, {"bundle_id": "com.example/app"},
                   {"bundle_id": ".com.example.app"}, {"tv_udid": "0000XXXX,platform=tvOS"}):
        args = {"team_id": FREE, "bundle_id": BUNDLE, "tv_udid": TV} | kwargs
        runner = FakeRunner()
        with pytest.raises(StubError) as caught:
            stub_profile(_copy(tmp_path), register=True, runner=runner, workdir=tmp_path, **args)
        assert caught.value.kind == "build-failed"
        assert runner.xcodebuilds() == []
    assert list(tmp_path.iterdir()) == []


# --- the profile read out of the built app -----------------------------------

def test_profile_is_read_from_the_built_app(tmp_path: Path) -> None:
    expires = (datetime.now(UTC) + timedelta(days=7)).replace(microsecond=0)
    data = _profile(expires=expires, devices=(TV, "0000XXXX-XXXXXXXXXXXXXX0B"))
    info = _run(tmp_path, FakeRunner(profile=data))
    workdir = tmp_path / "work"
    assert info == ProfileInfo(
        bundle_id=BUNDLE, path=workdir / "profiles" / f"{BUNDLE}.mobileprovision", team_id=FREE,
        devices=(TV, "0000XXXX-XXXXXXXXXXXXXX0B"), expires=expires,
        cert_sha1s=(hashlib.sha1(CERT).hexdigest().upper(),),
        entitlements={"application-identifier": f"{FREE}.{BUNDLE}",
                      "com.apple.developer.team-identifier": FREE,
                      "get-task-allow": True, "keychain-access-groups": [f"{FREE}.*"]})
    # The copy Task 7 embeds is the very file Xcode built, and outlives the build folder.
    assert info.path.read_bytes() == data
    assert info.expires.tzinfo is not None


def test_every_certificate_in_the_profile_is_named_in_order(tmp_path: Path) -> None:
    """A team profile lists each of the team's development certificates (one
    per Mac, say); signing picks the one this Mac has a key for (Task 7)."""
    other = b"other made-up certificate bytes, not a real certificate"
    info = _run(tmp_path, FakeRunner(profile=_profile(certs=(other, CERT))))
    assert info.cert_sha1s == (hashlib.sha1(other).hexdigest().upper(), hashlib.sha1(CERT).hexdigest().upper())


@pytest.mark.parametrize("certs", [(CERT, "not bytes"), ("not bytes", CERT), (CERT, 7)])
def test_a_certificate_entry_that_isnt_bytes_is_refused(tmp_path, certs) -> None:
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(profile=_profile(certs=certs)))
    assert caught.value.kind == "build-failed"
    assert not (tmp_path / "work" / "profiles" / f"{BUNDLE}.mobileprovision").exists()


@pytest.mark.parametrize(("profile", "words"), [
    (_profile(team=PAID), f"team {PAID}, not {FREE}"),
    (_profile(platforms=("iOS",)), "iOS, not tvOS"),
    (_profile(platforms=()), "for no platform, not tvOS"),
    (_profile(bundle="com.example.other"), f"{FREE}.com.example.other, not {FREE}.{BUNDLE}"),
    (_profile(certs=()), "no signing certificate"),
])
def test_profile_for_the_wrong_team_or_platform_is_refused(tmp_path, monkeypatch, profile, words) -> None:
    asked: list[tuple[dict, str]] = []
    real = mobileprovision.platform_matches
    monkeypatch.setattr(mobileprovision, "platform_matches", lambda plist, platform: asked.append(
        (plist, platform)) or real(plist, platform))
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(profile=profile))
    assert caught.value.kind == "build-failed"
    assert words in caught.value.message
    assert not (tmp_path / "work" / "profiles" / f"{BUNDLE}.mobileprovision").exists()
    # The platform is judged by mobileprovision's own rule.
    if "tvOS" in words:
        assert [p for _plist, p in asked] == ["tvos"]


def test_a_build_that_leaves_no_profile_is_build_failed(tmp_path: Path) -> None:
    runner = FakeRunner()
    runner.profile = None
    with pytest.raises(StubError) as caught:
        _run(tmp_path, runner)
    assert caught.value.kind == "build-failed"


# --- Xcode's errors, in plain words ------------------------------------------

#: What xcodebuild says, one fixture per kind (stub.XCODE_ERRORS matches them).
APP_ID_LIMIT = ("error: Communication with Apple failed. Your maximum App ID limit has been reached. You may "
                "create up to 10 App IDs every 7 days. (in target 'Stub' from project 'Stub')\n")
CERT_LIMIT = ("error: Communication with Apple failed. You already have a current iOS Development certificate "
              "or a pending certificate request. (in target 'Stub' from project 'Stub')\n")
TV_NOT_VISIBLE = ("xcodebuild: error: Unable to find a destination matching the provided destination "
                  f"specifier:\n\t\t{{ id:{TV} }}\n\n\tIneligible destinations for the \"Stub\" scheme:\n")
NO_ACCOUNT = (f'error: No Account for Team "{FREE}". Add a new account in Accounts settings or verify that your '
              "accounts have valid credentials. (in target 'Stub' from project 'Stub')\n")


def _plain_date(when: datetime) -> str:
    local = when.astimezone()
    return f"{local.strftime('%B')} {local.day}"


def test_xcodes_app_id_limit_error_reads_as_the_weekly_limit(tmp_path: Path) -> None:
    log = BuildLog(tmp_path / "log.sqlite")
    first = datetime.now(UTC) - timedelta(days=2)
    registry.record_profile(log, ProfileInfo("com.example.older", tmp_path / "p", FREE, (TV,),
                                             first + timedelta(days=7), ("AB",), {}), first)
    registry.record_profile(log, ProfileInfo("com.example.newer", tmp_path / "p", FREE, (TV,),
                                             first + timedelta(days=8), ("AB",), {}), first + timedelta(days=1))
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(code=65, stderr=APP_ID_LIMIT), log=log)
    assert caught.value.kind == "app-id-limit"
    # The date the oldest App ID Graft has seen frees up: registry.weekly_room's.
    assert registry.weekly_room(log, FREE, datetime.now(UTC))[1] == first + timedelta(days=7)
    assert caught.value.message == ("Your free Apple ID can make 10 App IDs a week, and this week's are used. "
                                    f"One frees up on {_plain_date(first + timedelta(days=7))}.")


def test_an_app_id_limit_graft_never_saw_frees_up_within_the_week(tmp_path: Path) -> None:
    before = datetime.now(UTC) + timedelta(days=7)
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(code=65, stdout=APP_ID_LIMIT), log=BuildLog(tmp_path / "log.sqlite"))
    after = datetime.now(UTC) + timedelta(days=7)
    assert caught.value.kind == "app-id-limit"
    assert caught.value.message.endswith(
        tuple(f"One frees up on {_plain_date(t)}." for t in (before, after)))
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(code=65, stderr=APP_ID_LIMIT))
    assert caught.value.message.endswith(tuple(f"One frees up on {_plain_date(t)}." for t in (before, after)))


def test_a_log_that_cant_be_read_still_gives_the_app_id_limit(tmp_path: Path, monkeypatch) -> None:
    import sqlite3

    def locked(*_a):
        raise sqlite3.OperationalError("database is locked")

    monkeypatch.setattr(registry, "weekly_room", locked)
    before = datetime.now(UTC) + timedelta(days=7)
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(code=65, stderr=APP_ID_LIMIT), log=BuildLog(tmp_path / "log.sqlite"))
    after = datetime.now(UTC) + timedelta(days=7)
    assert caught.value.kind == "app-id-limit"
    assert caught.value.message.endswith(tuple(f"One frees up on {_plain_date(t)}." for t in (before, after)))


@pytest.mark.parametrize(("stderr", "kind", "message"), [
    (CERT_LIMIT, "cert-limit",
     "Xcode can't make another signing certificate for this Apple ID. Free Apple IDs get only a few. Graft never "
     "revokes certificates; you can remove an unused one in Xcode's Apple Accounts settings."),
    (TV_NOT_VISIBLE, "tv-not-visible",
     "Xcode can't see the Apple TV. Wake it, and keep it on the same network as this Mac."),
    (NO_ACCOUNT, "no-account", "In Xcode, open Settings › Apple Accounts and add your Apple ID."),  # noqa: RUF001
])
def test_xcodes_cert_limit_tv_not_visible_and_no_account_errors_read_plainly(tmp_path, stderr, kind,
                                                                            message) -> None:
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(code=65, stderr=stderr))
    assert caught.value.kind == kind
    assert caught.value.message == message


#: One xcodebuild line per row of stub.XCODE_ERRORS, beyond the four above.
MORE_PHRASINGS = [
    ("error: There are no accounts registered with Xcode. Add your developer account to Xcode", "no-account"),
    ("error: Your account has reached the maximum number of Apple Development certificates.", "cert-limit"),
    ("xcodebuild: error: Unable to find a device matching the provided destination specifier:", "tv-not-visible"),
    ("xcodebuild: error: Timed out waiting for all destinations matching the provided destination specifier to "
     "become available", "tv-not-visible"),
    ("error: You may create up to 10 App IDs every 7 days.", "app-id-limit"),
]


def test_every_row_of_the_error_table_reads_one_fixture_line() -> None:
    lines = [(APP_ID_LIMIT, "app-id-limit"), (CERT_LIMIT, "cert-limit"), (TV_NOT_VISIBLE, "tv-not-visible"),
             (NO_ACCOUNT, "no-account"), *MORE_PHRASINGS]
    for kind, pattern in stub.XCODE_ERRORS:
        assert any(re.search(pattern, line, re.I) and want == kind for line, want in lines), (kind, pattern)


@pytest.mark.parametrize(("line", "kind"), MORE_PHRASINGS)
def test_each_further_phrasing_reads_as_its_kind(tmp_path, line, kind) -> None:
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(code=65, stderr=line + "\n"))
    assert caught.value.kind == kind
    assert caught.value.detail == line


def test_the_no_account_message_is_the_checklists_apple_id_fix() -> None:
    from graft_ipa.xcode_tv import checklist

    assert stub.MESSAGES["no-account"] == checklist.FIX_ADD_ID


def test_an_unmatched_error_is_build_failed_with_the_first_error_line(tmp_path: Path) -> None:
    out = ("Command line invocation:\n    xcodebuild build\n"
           "/x/Stub/StubApp.swift:4:8: error: no such module 'SwiftUI'\n"
           "error: a second error\n** BUILD FAILED **\n")
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(code=65, stdout=out, stderr="note: Using new build system\n"))
    assert caught.value.kind == "build-failed"
    assert caught.value.detail == "/x/Stub/StubApp.swift:4:8: error: no such module 'SwiftUI'"
    assert caught.value.detail in caught.value.message


@pytest.mark.parametrize("raised", [OSError("xcodebuild is missing"),
                                    subprocess.TimeoutExpired(["xcodebuild"], 600)])
def test_an_xcodebuild_that_cannot_run_or_finish_is_build_failed(tmp_path, raised) -> None:
    with pytest.raises(StubError) as caught:
        _run(tmp_path, FakeRunner(raises=raised))
    assert caught.value.kind == "build-failed"


def test_a_team_xcode_doesnt_list_as_free_is_no_account_before_any_xcodebuild(tmp_path: Path) -> None:
    for team in (PAID, "ZZZZZ99999", "abc\nDEF"):
        runner = FakeRunner()
        with pytest.raises(StubError) as caught:
            _run(tmp_path, runner, team=team, register=False)
        assert caught.value.kind == "no-account"
        assert runner.xcodebuilds() == []
        assert list((tmp_path / "work").iterdir()) == []


# --- the build folder ----------------------------------------------------------

@pytest.mark.parametrize("runner", [
    FakeRunner(code=65, stderr=APP_ID_LIMIT),
    FakeRunner(raises=OSError("gone")),
    FakeRunner(profile=_profile(team=PAID)),
    FakeRunner(),
])
def test_workdir_is_removed_even_on_failure(tmp_path, runner) -> None:
    try:
        info = _run(tmp_path, runner)
    except StubError:
        info = None
    [argv] = runner.xcodebuilds()
    folder = Path(argv[argv.index("-project") + 1]).parent
    assert not folder.exists()
    # Only the profile copy stays, and only when there is one; the caller removes workdir.
    left = sorted(str(p.relative_to(tmp_path / "work")) for p in (tmp_path / "work").rglob("*"))
    assert left == ([] if info is None else ["profiles", f"profiles/{BUNDLE}.mobileprovision"])
