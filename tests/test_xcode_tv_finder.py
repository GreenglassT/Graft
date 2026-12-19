"""Finding Xcode (Apple TV through the person's own Xcode): fake `.app` trees
under tmp_path and a fake runner. Nothing here runs anything inside an Xcode."""

from __future__ import annotations

import plistlib
import subprocess
from pathlib import Path

import pytest

from graft_ipa.xcode_tv import run as run_module
from graft_ipa.xcode_tv import xcode
from graft_ipa.xcode_tv.run import Runner

from .test_child_env import _assert_clean, secrets_set  # noqa: F401  (a fixture)

SPOTLIGHT = ["/usr/bin/mdfind", 'kMDItemCFBundleIdentifier == "com.apple.dt.Xcode"']


class FakeRunner:
    def __init__(self, spotlight: list[Path] | None = None, spotlight_code: int = 0, code: int = 0,
                 codesign_fails: tuple[str, ...] = ()) -> None:
        self.codesign_fails = codesign_fails
        self.calls: list[list[str]] = []
        self.envs: list[dict[str, str] | None] = []
        self.spotlight = spotlight or []
        self.spotlight_code = spotlight_code
        self.code = code

    def run(self, cmd, *, env=None, cwd=None, timeout=600):
        self.calls.append(list(cmd))
        self.envs.append(env)
        if cmd[0] == "/usr/bin/mdfind":
            out = "".join(f"{p}\n" for p in self.spotlight)
            return subprocess.CompletedProcess(cmd, self.spotlight_code, out, "")
        if cmd[0] == "/usr/bin/codesign":
            bad = any(fail in cmd[-1] for fail in self.codesign_fails)
            return subprocess.CompletedProcess(cmd, 3 if bad else 0, "", "")
        return subprocess.CompletedProcess(cmd, self.code, "", "")


class TimingOutRunner(FakeRunner):
    """Raises TimeoutExpired for any command whose argv holds `slow`."""

    def __init__(self, slow: str, **kw) -> None:
        super().__init__(**kw)
        self.slow = slow

    def run(self, cmd, **kw):
        if self.slow in " ".join(cmd):
            raise subprocess.TimeoutExpired(cmd, 1)
        return super().run(cmd, **kw)


def make_xcode(where: Path, version: str = "26.2", build: str = "17C52", sdk: str | None = None,
               bundle_id: str = "com.apple.dt.Xcode", launcher: str | bytes | None = None) -> Path:
    contents = where / "Contents"
    contents.mkdir(parents=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": bundle_id}))
    (contents / "version.plist").write_bytes(plistlib.dumps(
        {"CFBundleShortVersionString": version, "ProductBuildVersion": build}))
    sdk_dir = contents / "Developer/Platforms/AppleTVOS.platform/Developer/SDKs/AppleTVOS.sdk"
    sdk_dir.mkdir(parents=True)
    (sdk_dir / "SDKSettings.plist").write_bytes(plistlib.dumps({"Version": sdk or version}))
    if launcher is not None:
        bin_dir = contents / "Developer/usr/bin"
        bin_dir.mkdir(parents=True)
        (bin_dir / "devicectl").write_bytes(launcher if isinstance(launcher, bytes) else launcher.encode())
    return where


def core_plist(path: Path, version: str) -> Path:
    path.write_bytes(plistlib.dumps({"CFBundleVersion": version}))
    return path


def test_finds_copies_by_spotlight_and_by_scan(tmp_path) -> None:
    apps = tmp_path / "Applications"
    home_apps = tmp_path / "home" / "Applications"
    ext_apps = tmp_path / "Elsewhere"
    for d in (apps, home_apps, ext_apps):
        d.mkdir(parents=True)
    spot = make_xcode(ext_apps / "Xcode.app", "26.2", "17C52")  # outside roots: only Spotlight sees it
    make_xcode(home_apps / "Xcode-beta.app", "27.0", "18A1")
    make_xcode(apps / "Xcode-fake.app", bundle_id="com.example.NotXcode")
    runner = FakeRunner(spotlight=[spot, spot])  # a duplicate, merged by resolved path
    found = xcode.find_xcodes(runner, roots=(apps, home_apps), places=(apps, home_apps, ext_apps))
    assert runner.calls[0] == SPOTLIGHT
    assert sorted(c.app.name for c in found) == ["Xcode-beta.app", "Xcode.app"]
    beta = next(c for c in found if c.app.name == "Xcode-beta.app")
    assert (beta.version, beta.build, beta.tvos_sdk) == ((27, 0), "18A1", (27, 0))
    assert xcode.find_xcodes(FakeRunner(), roots=(apps, home_apps), places=(apps, home_apps, ext_apps)
                             )[0].app.name == "Xcode-beta.app"


def test_spotlight_off_still_finds_the_scanned_copy(tmp_path) -> None:
    apps = tmp_path / "Applications"
    apps.mkdir()
    make_xcode(apps / "Xcode.app")
    found = xcode.find_xcodes(FakeRunner(spotlight_code=1), roots=(apps,), places=(apps,))
    assert [c.app.name for c in found] == ["Xcode.app"]


def test_a_path_with_spaces_works(tmp_path) -> None:
    app = make_xcode(tmp_path / "My Apps" / "Applications" / "Xcode 27.app", "27.1", "18B5")
    places = (tmp_path / "My Apps" / "Applications",)
    found = xcode.find_xcodes(FakeRunner(spotlight=[app]), roots=places, places=places)
    assert [c.app for c in found] == [app.resolve()]
    assert " " in str(found[0].xcodebuild)


def test_a_copy_outside_the_allowed_places_is_skipped_and_never_checked(tmp_path) -> None:
    apps = tmp_path / "Applications"
    apps.mkdir()
    downloads = make_xcode(tmp_path / "Downloads" / "Xcode.app", "99.0")
    trash = make_xcode(tmp_path / ".Trash" / "Xcode.app", "98.0")
    nested = make_xcode(apps / "Old" / "Deeper" / "Xcode.app", "26.1")  # any depth inside a place
    runner = FakeRunner(spotlight=[downloads, trash, nested])
    found = xcode.find_xcodes(runner, roots=(apps, tmp_path / "Downloads"), places=(apps,))
    assert [c.app for c in found] == [nested.resolve()]
    signed = [c[-1] for c in runner.calls if c[0] == "/usr/bin/codesign"]
    assert str(downloads) not in " ".join(signed) and str(trash) not in " ".join(signed)


def test_a_symlink_out_of_a_place_is_judged_by_its_resolved_path(tmp_path) -> None:
    apps = tmp_path / "Applications"
    apps.mkdir()
    real = make_xcode(tmp_path / "Downloads" / "Xcode.app", "99.0")
    (apps / "Xcode.app").symlink_to(real)
    assert xcode.find_xcodes(FakeRunner(), roots=(apps,), places=(apps,)) == []


def test_a_copy_is_returned_only_when_both_codesign_checks_pass(tmp_path) -> None:
    apps = tmp_path / "Applications"
    apps.mkdir()
    good = make_xcode(apps / "Xcode.app", "26.2")
    bad_app = make_xcode(apps / "Xcode-a.app", "27.0")
    bad_tool = make_xcode(apps / "Xcode-b.app", "27.1")
    runner = FakeRunner(codesign_fails=("Xcode-a.app", "Xcode-b.app/Contents/Developer/usr/bin/xcodebuild"))
    found = xcode.find_xcodes(runner, roots=(apps,), places=(apps,))
    assert [c.app for c in found] == [good.resolve()]
    assert xcode.choose_xcode(found, (26, 0)).app == good.resolve()
    copy_good = found[0]
    assert ["/usr/bin/codesign", "--verify", "--ignore-resources", "-R", "=" + XCODE_REQUIREMENT,
            str(good.resolve())] in runner.calls
    assert ["/usr/bin/codesign", "--verify", "-R", "=anchor apple", str(copy_good.xcodebuild)] in runner.calls
    assert bad_app.exists() and bad_tool.exists()
    assert not [c for c in runner.calls if Path(c[0]).name in ("xcode-select", "xcrun", "devicectl")]


#: Xcode's own designated requirement, as `codesign -d -r- /Applications/Xcode.app` prints it
#: (Xcode 27.1, from the Mac App Store), with its parts in this order.
XCODE_REQUIREMENT = ('anchor apple generic and identifier "com.apple.dt.Xcode" and '
                     "(certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate 1[field.1.2.840.113635.100.6.2.6] "
                     'and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "59GAB85EFG")')


def test_the_app_is_held_to_xcode_s_own_designated_requirement() -> None:
    assert xcode.XCODE_REQUIREMENT == XCODE_REQUIREMENT
    assert xcode.XCODEBUILD_REQUIREMENT == "anchor apple"


def test_every_requirement_the_finder_passes_starts_with_an_equals_sign(tmp_path) -> None:
    """codesign reads `-R` text without a leading `=` as the path of a
    requirement file: "invalid requirement specification", exit 1, for every
    real Xcode."""
    apps = tmp_path / "Applications"
    apps.mkdir()
    make_xcode(apps / "Xcode.app", "27.1")
    runner = FakeRunner()
    assert xcode.find_xcodes(runner, roots=(apps,), places=(apps,))
    given = [argv[argv.index("-R") + 1] for argv in runner.calls if "-R" in argv]
    assert len(given) == 2 and all(r.startswith("=") for r in given), given


def test_a_bundle_without_versions_is_skipped(tmp_path) -> None:
    apps = tmp_path / "Applications"
    (apps / "Xcode.app" / "Contents").mkdir(parents=True)
    assert xcode.find_xcodes(FakeRunner(), roots=(apps,), places=(apps,)) == []


def copy_of(version: tuple[int, ...], sdk: tuple[int, ...] | None, name: str = "Xcode.app") -> xcode.XcodeCopy:
    return xcode.XcodeCopy(Path("/nowhere") / name, version, "1A1", sdk)


def test_choose_takes_the_newest_whose_tvos_sdk_covers_the_tv() -> None:
    """A copy covers the TV when its tvOS SDK's major version is at least
    the TV's: Xcode 27.1, with the tvOS 27.0 SDK, lists and builds for an
    Apple TV on tvOS 27.2.1 (the 2026-12-08 spike). Minor and patch versions
    don't count."""
    old = copy_of((26, 2), (26, 2), "Xcode-26.app")
    new = copy_of((27, 1), (27, 0), "Xcode-27.app")
    assert xcode.choose_xcode([old, new], (27, 0)) is new
    assert xcode.choose_xcode([new, old], (26, 1)) is new
    assert xcode.choose_xcode([old, new], (26, 3)) is new
    assert xcode.choose_xcode([old, new], (27, 2)) is new
    assert xcode.choose_xcode([old, new], (27, 2, 1)) is new
    assert xcode.choose_xcode([old], (26, 9)) is old
    assert xcode.choose_xcode([old], (27, 0)) is None
    assert xcode.choose_xcode([old, new, copy_of((27, 2), (27, 1), "Xcode-27.2.app")], (28, 0)) is None
    assert xcode.choose_xcode([old, new], None) is new
    # The floor stands, whatever the SDK covers.
    assert xcode.choose_xcode([copy_of((25, 9), (27, 0))], (27, 2)) is None


def test_choose_never_takes_a_copy_below_the_minimum_or_without_a_tv_sdk() -> None:
    assert xcode.MIN_XCODE == (26,)
    assert xcode.choose_xcode([copy_of((16, 4), (18, 5))], (18, 0)) is None
    assert xcode.choose_xcode([copy_of((26, 0), None)], (18, 0)) is None
    assert xcode.choose_xcode([], (26, 0)) is None


def test_xcode_env_sets_developer_dir_and_never_reads_xcode_select(tmp_path) -> None:
    app = make_xcode(tmp_path / "Xcode.app")
    runner = FakeRunner(spotlight=[app])
    (copy,) = xcode.find_xcodes(runner, roots=(tmp_path,), places=(tmp_path,))
    env = xcode.xcode_env(copy)
    assert env["DEVELOPER_DIR"] == str(copy.developer_dir)
    assert copy.developer_dir == app.resolve() / "Contents/Developer"
    assert copy.xcodebuild == copy.developer_dir / "usr/bin/xcodebuild"
    assert copy.devicectl == copy.developer_dir / "usr/bin/devicectl"
    assert not [c for c in runner.calls if Path(c[0]).name in ("xcode-select", "xcrun")]


def test_first_launch_runs_check_first_launch_status(tmp_path) -> None:
    app = make_xcode(tmp_path / "Xcode.app", launcher='EXPECTED_VERSION="651.13.5"\n')
    (copy,) = xcode.find_xcodes(FakeRunner(), roots=(tmp_path,), places=(tmp_path,))
    core = core_plist(tmp_path / "CoreDevice.plist", "651.13.5")
    ok, bad = FakeRunner(code=0), FakeRunner(code=1)
    assert xcode.first_launch_ok(copy, ok, coredevice_plist=core) is True
    assert ok.calls == [[str(copy.xcodebuild), "-checkFirstLaunchStatus"]]
    assert ok.envs == [xcode.xcode_env(copy)]
    assert xcode.first_launch_ok(copy, bad, coredevice_plist=core) is False
    assert app.exists()


def test_a_coredevice_mismatch_fails_first_launch_and_runs_no_devicectl(tmp_path) -> None:
    make_xcode(tmp_path / "Xcode.app", launcher='#!/bin/sh\nEXPECTED_VERSION="651.13.5"\nexit 99\n')
    runner = FakeRunner()
    (copy,) = xcode.find_xcodes(runner, roots=(tmp_path,), places=(tmp_path,))
    old = core_plist(tmp_path / "old.plist", "651.9.1")
    same = core_plist(tmp_path / "same.plist", "651.13.5")
    assert xcode.coredevice_matches(copy, coredevice_plist=old) is False
    assert xcode.coredevice_matches(copy, coredevice_plist=same) is True
    assert xcode.coredevice_matches(copy, coredevice_plist=tmp_path / "missing.plist") is False
    assert xcode.first_launch_ok(copy, runner, coredevice_plist=old) is False
    assert not [c for c in runner.calls if Path(c[0]).name == "devicectl"]
    assert str(xcode.COREDEVICE_PLIST) == (
        "/Library/Developer/PrivateFrameworks/CoreDevice.framework/Versions/A/Resources/Info.plist")
    # The checklist half (it never calls copy.devicectl on a mismatch) is Task 5's.


def _launcher_copy(tmp_path, launcher):
    make_xcode(tmp_path / "Xcode.app", launcher=launcher)
    (copy,) = xcode.find_xcodes(FakeRunner(), roots=(tmp_path,), places=(tmp_path,))
    return copy


@pytest.mark.parametrize("launcher", [
    '#!/bin/sh\nEXPECTED_VERSION="$(cat /x)"\n',
    '#!/bin/sh\nEXPECTED_VERSION = "651.13.5"\n',
    '#!/bin/sh\nWANTED_VERSION="651.13.5"\n',
    "#!/bin/sh\nexit 0\n",
])
def test_a_script_launcher_whose_version_cannot_be_read_does_not_match(tmp_path, launcher) -> None:
    copy = _launcher_copy(tmp_path, launcher)
    core = core_plist(tmp_path / "c.plist", "651.13.5")
    assert xcode.coredevice_matches(copy, coredevice_plist=core) is False


def test_a_binary_devicectl_has_nothing_to_mismatch(tmp_path) -> None:
    copy = _launcher_copy(tmp_path, b"\xcf\xfa\xed\xfe" + b"\x00" * 64)
    assert xcode.coredevice_matches(copy, coredevice_plist=tmp_path / "missing.plist") is True


def test_a_missing_launcher_does_not_match(tmp_path) -> None:
    copy = _launcher_copy(tmp_path, None)
    core = core_plist(tmp_path / "c.plist", "651.13.5")
    assert xcode.coredevice_matches(copy, coredevice_plist=core) is False


def test_only_a_line_that_starts_with_the_variable_names_the_version(tmp_path) -> None:
    copy = _launcher_copy(tmp_path, '#!/bin/sh\nOLD_EXPECTED_VERSION="1.0"\n  export EXPECTED_VERSION="651.13.5"\n'
                                    'EXPECTED_VERSION="2.0"\n')
    assert xcode.coredevice_matches(copy, coredevice_plist=core_plist(tmp_path / "a.plist", "651.13.5")) is True
    assert xcode.coredevice_matches(copy, coredevice_plist=core_plist(tmp_path / "b.plist", "1.0")) is False


def test_a_codesign_that_times_out_skips_that_copy(tmp_path) -> None:
    apps = tmp_path / "Applications"
    apps.mkdir()
    good = make_xcode(apps / "Xcode.app", "26.2")
    make_xcode(apps / "Xcode-slow.app", "27.0")
    found = xcode.find_xcodes(TimingOutRunner("Xcode-slow.app"), roots=(apps,), places=(apps,))
    assert [c.app for c in found] == [good.resolve()]


def test_a_spotlight_that_hangs_falls_back_to_the_scan(tmp_path) -> None:
    apps = tmp_path / "Applications"
    apps.mkdir()
    make_xcode(apps / "Xcode.app")
    found = xcode.find_xcodes(TimingOutRunner("mdfind"), roots=(apps,), places=(apps,))
    assert [c.app.name for c in found] == ["Xcode.app"]


def test_the_default_places_are_the_two_applications_folders() -> None:
    assert xcode.default_places() == [Path("/Applications"), Path.home() / "Applications"]


def test_the_default_scan_reads_the_home_folder_when_it_runs(tmp_path, monkeypatch) -> None:
    """Not the one there was when the module was imported."""
    home = tmp_path / "home"
    copy = make_xcode(home / "Applications" / "Xcode-beta.app", "27.2")
    monkeypatch.setattr(Path, "home", classmethod(lambda cls: home))
    found = xcode.find_xcodes(FakeRunner(), places=(home / "Applications",))
    assert [c.app for c in found] == [copy.resolve()]


@pytest.mark.parametrize("launcher", [b"", b"just some text\n", b"\xca\xfe\xba"])
def test_a_devicectl_that_is_not_a_mach_o_does_not_match(tmp_path, launcher) -> None:
    copy = _launcher_copy(tmp_path, launcher)
    assert xcode.coredevice_matches(copy, coredevice_plist=tmp_path / "missing.plist") is False


def test_the_real_runner_is_refused_in_tests(no_real_devices) -> None:
    with pytest.raises(PermissionError, match="never reaches a device"):
        Runner().run(["/usr/bin/true"])
    assert no_real_devices.attempts
    no_real_devices.clear()


def _real_run():
    """`Runner.run` as written: the device guard wraps it, and keeps the
    original in `__wrapped__`. Only `subprocess.run` beneath it is replaced."""
    return getattr(Runner.run, "__wrapped__", Runner.run)


def test_the_runner_hands_a_child_no_secrets(monkeypatch, secrets_set) -> None:  # noqa: F811
    seen: dict = {}

    def fake_run(cmd, **kwargs):
        seen.update(kwargs)
        return subprocess.CompletedProcess(cmd, 0, "", "")

    monkeypatch.setattr(run_module.subprocess, "run", fake_run)
    _real_run()(Runner(), ["/usr/bin/true"], env={"DEVELOPER_DIR": "/x/Contents/Developer"})
    _assert_clean(seen["env"])
    assert seen["env"]["DEVELOPER_DIR"] == "/x/Contents/Developer"
    _real_run()(Runner(), ["/usr/bin/true"])
    _assert_clean(seen["env"])


def test_the_runner_gives_a_child_no_terminal_to_read(monkeypatch) -> None:
    """Run in Terminal, a tool that prompts would otherwise get the terminal and
    wait on it: its stdin is /dev/null, so it ends instead."""
    seen: dict = {}

    def fake_run(cmd, **kwargs):
        seen.update(kwargs)
        return subprocess.CompletedProcess(cmd, 0, "", "")

    monkeypatch.setattr(run_module.subprocess, "run", fake_run)
    _real_run()(Runner(), ["/usr/bin/true"])
    assert seen["stdin"] is subprocess.DEVNULL
    assert seen["capture_output"] is True


def test_xcode_env_is_only_the_developer_dir(secrets_set) -> None:  # noqa: F811
    copy = xcode.XcodeCopy(Path("/nowhere/Xcode.app"), (26, 2), "1A1", (26, 2))
    assert xcode.xcode_env(copy) == {"DEVELOPER_DIR": "/nowhere/Xcode.app/Contents/Developer"}
