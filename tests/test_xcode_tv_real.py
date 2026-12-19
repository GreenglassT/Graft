"""The real Xcode, free Apple ID and Apple TV, opt-in only (spec §7), with the
owner watching: the probe IPA signed through the real `sign_for_tv`,
installed on the TV, then removed.

Skipped unless GRAFT_REAL_XCODE_TV=1. Needs, from the person running it:

- GRAFT_REAL_XCODE_TV_TEAM: the free team it may use, and the only one;
- GRAFT_REAL_APPLETV_HOME: the HOME whose Graft data folder holds the TV's
  pairing and the builds log the weekly App ID count is read from (the
  suite runs every test under a temporary HOME);
- GRAFT_REAL_APPLETV_UDID: the paired TV's UDID;
- GRAFT_REAL_XCODE_TV_IPA: the unsigned probe IPA;
- GRAFT_REAL_XCODE_TV_PAUSE (optional): seconds to wait after the install,
  for the owner to open the app on the TV, before it's removed.

Refused before anything runs: a team that isn't GRAFT_REAL_XCODE_TV_TEAM, a
run that would take the team past 4 App IDs this week by the builds log,
and any bundle ID containing `graftspike.otherapp`, which this never builds,
signs or removes. Every xcodebuild takes the Mac-wide lock
/private/tmp/axonwatch-locks/xcodebuild (mkdir, an owner file, removed
after), waiting while another holds it.

The work runs in a child Python started with -I, so the suite's guards
(which refuse a real `Runner.run` and every connection to a device in this
process and its ordinary children) don't stand in its way: this file is the
one place a test runs Xcode, and only when asked to.
"""

from __future__ import annotations

import ast
import inspect
import json
import os
import plistlib
import re
import subprocess
import sys
import zipfile
from pathlib import Path

import pytest

_REAL = pytest.mark.skipif(
    os.environ.get("GRAFT_REAL_XCODE_TV") != "1"
    or not all(os.environ.get(k) for k in ("GRAFT_REAL_APPLETV_HOME", "GRAFT_REAL_APPLETV_UDID",
                                           "GRAFT_REAL_XCODE_TV_IPA")),
    reason="real Xcode and Apple TV test: opt-in with GRAFT_REAL_XCODE_TV=1, with the owner watching",
)

REPO = Path(__file__).resolve().parent.parent
#: The test App IDs a run may leave the team at, this week, at most.
MOST_APP_IDS = 4
#: Never built, signed or removed here.
OFF_LIMITS = "graftspike.otherapp"

_RUN = r"""
import json, os, shutil, sys, tempfile, time
from datetime import UTC, datetime
from pathlib import Path

from graft_ipa import data_dirs, device_session, installer, lc_instance
from graft_ipa.appletv import locate
from graft_ipa.build_log import BuildLog
from graft_ipa.config import AppConfig, Config, CyanOptions, XcodeTVConfig
from graft_ipa.xcode_tv import build, registry, sign
from graft_ipa.xcode_tv.run import Runner

team, udid, ipa = sys.argv[1], sys.argv[2], Path(sys.argv[3])
most, off_limits, pause = int(sys.argv[4]), sys.argv[5], float(sys.argv[6])
LOCKS = Path("/private/tmp/axonwatch-locks")
LOCK = LOCKS / "xcodebuild"


def refuse(why):
    print(json.dumps({"refused": why}))
    sys.exit(0)


class Locked(Runner):
    # Every xcodebuild under the Mac-wide lock; anything else as it is.
    def run(self, cmd, **kwargs):
        if not str(cmd[0]).endswith("/xcodebuild"):
            return super().run(cmd, **kwargs)
        LOCKS.mkdir(parents=True, exist_ok=True)
        waited = 0
        while True:
            try:
                LOCK.mkdir()
                break
            except FileExistsError:
                if waited >= 3600:
                    raise RuntimeError(f"{LOCK} was held for an hour")
                time.sleep(5)
                waited += 5
        try:
            (LOCK / "owner").write_text(f"graft test_xcode_tv_real; pid {os.getpid()}; "
                                        f"started {datetime.now(UTC).isoformat()}\n")
            return super().run(cmd, **kwargs)
        finally:
            (LOCK / "owner").unlink(missing_ok=True)
            LOCK.rmdir()


state = data_dirs.state_dir()
scratch = Path(tempfile.mkdtemp(prefix="graft-real-xcode-tv-"))
try:
    with tempfile.TemporaryDirectory() as td:
        app = lc_instance.extract_app(ipa, Path(td))
        bundles = [app, *sorted(app.glob("PlugIns/*.appex"))]
        names = [sign._bundle_id(b) for b in bundles]
    ids = sign.renamed_ids(names[0], names[1:], team)
    if any(off_limits in i.casefold() for i in [*names, *ids.values()]):
        refuse(f"the IPA names {off_limits}, which this test never builds, signs or removes")
    log = BuildLog(state / "log.sqlite")
    now = datetime.now(UTC)
    left, _ = registry.weekly_room(log, team, now)
    used = registry.WEEKLY_LIMIT - left
    new = registry.new_app_ids(log, team, list(ids.values()), now)
    if used + len(new) > most:
        refuse(f"the team has {used} App IDs this week and this run would add {len(new)}: more than {most}")

    cfg = Config(path=scratch / "config.yaml", signing=None, cache_dir=scratch / "cache",
                 built_dir=scratch / "built", tweaks_dir=scratch / "tweaks", state_dir=state,
                 apps={"probe": AppConfig(name="probe", bundle_id=names[0], preferred_version="latest",
                                          tweaks=[], cyan=CyanOptions(), delivery="sideload",
                                          platform="tvos")},
                 default_tv_udid=udid, xcode_tv=XcodeTVConfig(team_id=team))
    signed = build.sign_for_tv(cfg, cfg.apps["probe"], ipa, scratch / "signed.ipa", tv_udid=udid,
                               emitter=None, runner=Locked())
    installed_as = signed.ids[names[0]]
    if off_limits in installed_as.casefold():
        refuse(f"{installed_as} is off limits")

    async def proxy_call(call):
        from pymobiledevice3.services.installation_proxy import InstallationProxyService
        async with locate.session(udid, state_dir=state) as rsd:
            proxy = InstallationProxyService(lockdown=rsd)
            try:
                return await call(proxy)
            finally:
                await proxy.close()

    def wait():
        if pause:
            print(f"Installed {installed_as}. Open it on the TV; removing it in {pause:.0f} s.",
                  file=sys.stderr, flush=True)
            time.sleep(pause)

    # From here on the app may be on the TV: `install_then_remove` takes it
    # off whatever happens, the install's own failure and a Ctrl-C included.
    outcome = install_then_remove(
        installed_as,
        install=lambda: installer.install(signed.output_ipa, udid=udid, platform="tvos", state_dir=state,
                                          device="the Apple TV"),
        wait=wait,
        installed=lambda: set(device_session.run(proxy_call(
            lambda proxy: proxy.get_apps(application_type="User")))),
        uninstall=lambda bundle_id: device_session.run(proxy_call(lambda proxy: proxy.uninstall(bundle_id))),
        say=lambda line: print(line, file=sys.stderr, flush=True),
    )
    print(json.dumps({"team": signed.team_id, "ids": signed.ids, **outcome, "dropped": list(signed.dropped)}))
finally:
    shutil.rmtree(scratch, ignore_errors=True)
"""


def install_then_remove(bundle_id, *, install, wait, installed, uninstall, say) -> dict:
    """Install the test app, wait for the owner, check it's there, and take
    it off the TV whatever happens: the removal is in a `finally`, so an
    install that failed after the app landed, a Ctrl-C during the wait and a
    listing that broke all reach it. A removal that fails (the app was never
    there, say) is said, never raised: the run's own error is what's raised.

    Run by the child (`_child_code`, which carries this very source), and
    here with stand-ins. Returns {installed, removed}: None for what
    couldn't be told."""
    outcome = {"installed": None, "removed": None}
    try:
        install()
        wait()
        outcome["installed"] = bundle_id in installed()
    finally:
        try:
            uninstall(bundle_id)
        except Exception as e:
            say(f"removing {bundle_id} didn't work: {type(e).__name__}: {e}")
        try:
            outcome["removed"] = bundle_id not in installed()
        except Exception as e:
            say(f"couldn't check that {bundle_id} is gone: {type(e).__name__}: {e}")
    return outcome


def _child_code() -> str:
    """What the child Python runs: `install_then_remove`, then `_RUN`."""
    return (f"from __future__ import annotations\nimport sys\nsys.path.insert(0, {str(REPO)!r})\n\n"
            + inspect.getsource(install_then_remove) + "\n" + _RUN)


def _team() -> str:
    team = os.environ.get("GRAFT_REAL_XCODE_TV_TEAM", "").strip()
    if not re.fullmatch(r"[A-Z0-9]{10}", team):
        pytest.fail("GRAFT_REAL_XCODE_TV_TEAM must name the free team this test may use")
    return team


def _bundle_ids(ipa: Path) -> list[str]:
    """Every CFBundleIdentifier in the IPA's app and extensions, read here
    before the child runs anything."""
    found = []
    with zipfile.ZipFile(ipa) as zf:
        for name in zf.namelist():
            if re.fullmatch(r"Payload/[^/]+\.app/(PlugIns/[^/]+\.appex/)?Info\.plist", name):
                value = plistlib.loads(zf.read(name)).get("CFBundleIdentifier")
                if isinstance(value, str):
                    found.append(value)
    return found


@_REAL
def test_the_probe_ipa_is_signed_through_xcode_installed_and_removed() -> None:
    team = _team()
    ipa = Path(os.environ["GRAFT_REAL_XCODE_TV_IPA"])
    ids = _bundle_ids(ipa)
    assert ids, f"{ipa} names no bundle ID"
    if any(OFF_LIMITS in i.casefold() for i in ids):
        pytest.fail(f"{ipa} names {OFF_LIMITS}: this test never builds, signs or removes it")
    env = {
        "HOME": os.environ["GRAFT_REAL_APPLETV_HOME"],
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    }
    done = subprocess.run(
        [sys.executable, "-I", "-c", _child_code(),
         team, os.environ["GRAFT_REAL_APPLETV_UDID"], str(ipa), str(MOST_APP_IDS), OFF_LIMITS,
         os.environ.get("GRAFT_REAL_XCODE_TV_PAUSE", "0")],
        capture_output=True, text=True, env=env, timeout=3 * 3600)
    assert done.returncode == 0, done.stderr
    result = json.loads(done.stdout.strip().splitlines()[-1])
    if "refused" in result:
        pytest.fail(f"refused before anything ran: {result['refused']}")
    assert result["team"] == team
    assert result["installed"] is True and result["removed"] is True, result


# --- the removal, with no device: `install_then_remove` and where the child calls it -----------


class _TV:
    """A made-up TV for `install_then_remove`: what each step does is set
    per test, and every call is recorded in order."""

    def __init__(self, *, install=None, wait=None, listing=None, uninstall=None) -> None:
        self.apps: set[str] = set()
        self.calls: list[str] = []
        self.said: list[str] = []
        self._install, self._wait, self._listing, self._uninstall = install, wait, listing, uninstall

    def install(self) -> None:
        self.calls.append("install")
        self.apps.add("com.example.app.ABCDE12345")
        if self._install:
            raise self._install

    def wait(self) -> None:
        self.calls.append("wait")
        if self._wait:
            raise self._wait

    def installed(self) -> set[str]:
        self.calls.append("installed")
        if self._listing and self.calls.count("installed") == 1:
            raise self._listing
        return set(self.apps)

    def uninstall(self, bundle_id: str) -> None:
        self.calls.append("uninstall")
        if self._uninstall:
            raise self._uninstall
        self.apps.discard(bundle_id)

    def run(self) -> dict:
        return install_then_remove("com.example.app.ABCDE12345", install=self.install, wait=self.wait,
                                   installed=self.installed, uninstall=self.uninstall, say=self.said.append)


def test_a_run_that_works_installs_then_removes_and_says_both() -> None:
    tv = _TV()
    assert tv.run() == {"installed": True, "removed": True}
    assert tv.calls == ["install", "wait", "installed", "uninstall", "installed"]
    assert tv.said == []


@pytest.mark.parametrize("stop", ["install", "wait", "listing"])
def test_the_app_comes_off_the_tv_whatever_stops_the_run(stop) -> None:
    """An install that failed after the app landed, a Ctrl-C during the
    pause, a listing that broke: the removal runs, and the run stops with
    its own error."""
    error = KeyboardInterrupt() if stop == "wait" else RuntimeError(f"the {stop} broke")
    tv = _TV(**{stop: error})
    with pytest.raises(type(error)) as caught:
        tv.run()
    assert caught.value is error
    assert "uninstall" in tv.calls and tv.apps == set()


def test_a_removal_that_fails_never_hides_the_run_s_own_error() -> None:
    tv = _TV(install=RuntimeError("the install broke"), uninstall=RuntimeError("not installed"))
    with pytest.raises(RuntimeError, match="the install broke"):
        tv.run()
    assert any("not installed" in line for line in tv.said), tv.said


def test_removing_an_app_that_isn_t_there_doesn_t_raise_and_is_said() -> None:
    tv = _TV(uninstall=RuntimeError("ApplicationNotFound"))
    tv.install = lambda: tv.calls.append("install")  # it never landed
    assert tv.run() == {"installed": False, "removed": True}
    assert any("ApplicationNotFound" in line for line in tv.said), tv.said


def test_the_child_installs_only_inside_install_then_remove() -> None:
    """The child script's one install is the `install` it hands
    `install_then_remove`, whose `finally` removes the app; and the child
    runs that very function's source."""
    tree = ast.parse(_RUN)
    wrapped: set[int] = set()
    calls = 0
    for node in ast.walk(tree):
        if isinstance(node, ast.Call) and getattr(node.func, "id", None) == "install_then_remove":
            calls += 1
            (given,) = [k.value for k in node.keywords if k.arg == "install"]
            wrapped |= {id(n) for n in ast.walk(given)}
    installs = [n for n in ast.walk(tree) if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute)
                and n.func.attr == "install" and getattr(n.func.value, "id", None) == "installer"]
    assert calls == 1 and installs and all(id(n) in wrapped for n in installs)

    (fn,) = [n for n in ast.parse(inspect.getsource(install_then_remove)).body if isinstance(n, ast.FunctionDef)]
    (tried,) = [n for n in fn.body if isinstance(n, ast.Try)]
    assert not tried.handlers, "a finally, not an except: a Ctrl-C reaches the removal too"
    assert "uninstall(" in ast.unparse(tried.finalbody)
    assert "install()" in ast.unparse(tried.body)
    assert inspect.getsource(install_then_remove) in _child_code()
    compile(_child_code(), "<the child>", "exec")  # it only ever runs on the real TV: no slip found there
