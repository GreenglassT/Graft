"""A tvOS app's build, end to end through `_build_one` (spec §2.4): the TV
is asked once before the pre-flight (`_probe_tv`), the pre-flight gets its
answers, the iPhone-only steps are skipped (usbmux's Developer Mode read,
the installed-copy question), the minimum tvOS is checked against the TV's,
the build signs for the TV and installs over its tunnel. Stubbed: the probe,
cyan, zsign and the install itself."""

from __future__ import annotations

import json
import plistlib
import zipfile
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import preflight
from graft_ipa.appletv.facts import TVFacts
from graft_ipa.build_log import BuildLog
from graft_ipa.config import AppConfig, Config, CyanOptions, SigningConfig
from graft_ipa.cyan_runner import CyanResult
from graft_ipa.errors import DeviceIOSTooOldError, GraftError
from graft_ipa.ipa_cache import CachedIPA
from graft_ipa.json_output import JsonEmitter
from graft_ipa.signer import SignResult

TV = "0000XXXX-XXXXXXXXXXXXXX0A"


def _ipa(path: Path, minimum: str = "17.0") -> Path:
    info = {"CFBundleIdentifier": "com.example.tv", "CFBundleShortVersionString": "2.0",
            "CFBundleExecutable": "App", "MinimumOSVersion": minimum,
            "DTPlatformName": "appletvos"}
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/App.app/Info.plist", plistlib.dumps(info))
        zf.writestr("Payload/App.app/App", b"\x00")
    return path


def _config(tmp_path: Path) -> Config:
    profile = tmp_path / "tv.mobileprovision"
    profile.write_bytes(plistlib.dumps({"Name": "Example", "TeamIdentifier": ["ABCDE12345"],
                                        "Entitlements": {"get-task-allow": True}}))
    return Config(
        path=tmp_path / "config.yaml",
        signing=SigningConfig(cert=tmp_path / "cert.p12", cert_password_env="X",
                              profile=tmp_path / "ios.mobileprovision", team_id="ABCDE12345",
                              tvos_profile=profile),
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built",
        tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={"tvexample": AppConfig(
            name="tvexample", bundle_id="com.example.tv", preferred_version="latest",
            tweaks=[], cyan=CyanOptions(display_name="TV Example"), delivery="sideload",
            platform="tvos",
        )},
    )


def _facts(os_version: str = "27.0") -> TVFacts:
    return TVFacts(udid=TV, name="Example TV", product_type="AppleTV14,1",
                   model="Apple TV 4K (3rd generation)", os_version=os_version,
                   build_version="24J000", device_class="AppleTV", developer_mode=True)


def _build(tmp_path: Path, capsys, *, minimum: str = "17.0", tv_os: str = "27.0",
           dry_run: bool = False):
    cfg = _config(tmp_path)
    ipa = _ipa(cfg.cache_dir / "com.example.tv_2.0.ipa", minimum)
    tweaked = tmp_path / "tweaked.ipa"
    tweaked.write_bytes(b"PK")
    signed_out: dict = {}

    def zsign(cfg, input_ipa, output_ipa, **kwargs):
        signed_out.update(kwargs)
        output_ipa.write_bytes(b"PK signed")
        return SignResult(output_ipa=output_ipa, team_id="ABCDE12345", cert_subject="x",
                          expiry="x", stdout="", stderr="")

    checks = MagicMock(return_value=[])
    from graft_ipa.installer import InstallResult
    install = MagicMock(return_value=InstallResult(udid=TV, stdout="", stderr=""))
    target = cli_mod.Target(TV, "Example TV", "network", platform="tvos")
    error = None
    with patch.object(cli_mod, "run_all_checks", checks), \
         patch.object(cli_mod, "resolve_target", MagicMock(return_value=target)), \
         patch.object(cli_mod, "_probe_tv",
                      MagicMock(return_value=preflight.TVProbe(facts=_facts(tv_os)))), \
         patch.object(cli_mod, "_require_developer_mode",
                      MagicMock(side_effect=AssertionError("usbmux Developer Mode read"))), \
         patch.object(cli_mod, "target_profile_udids",
                      MagicMock(side_effect=AssertionError("an automatic profile was asked"))), \
         patch.object(cli_mod, "_name_the_installed_copy",
                      MagicMock(side_effect=AssertionError("asked usbmux for installed apps"))), \
         patch.object(cli_mod, "acquire_ipa",
                      MagicMock(return_value=CachedIPA(ipa, "com.example.tv", "2.0"))), \
         patch.object(cli_mod, "run_cyan",
                      MagicMock(return_value=CyanResult(tweaked, "", ""))), \
         patch.object(cli_mod, "run_zsign", zsign), \
         patch.object(cli_mod, "install", install):
        try:
            cli_mod._build_one(
                cfg=cfg, log=BuildLog(tmp_path / "log.sqlite"), app_name="tvexample",
                dry_run=dry_run, skip_install=False, skip_decrypt_check=True,
                verbose=False, device=None, emitter=JsonEmitter(),
            )
        except GraftError as e:
            error = e
    events = [json.loads(line) for line in capsys.readouterr().out.splitlines()
              if line.startswith("{")]
    return events, error, checks, install, signed_out


def test_a_tvos_build_asks_the_tv_once_signs_for_it_and_installs_over_its_tunnel(tmp_path, capsys) -> None:
    events, error, checks, install, signed = _build(tmp_path, capsys)
    assert error is None, error
    kwargs = checks.call_args.kwargs
    assert kwargs["target"] == TV and kwargs["tv"].facts.udid == TV
    assert signed["target"] == TV
    (call,) = install.call_args_list
    assert call.kwargs["udid"] == TV and call.kwargs["platform"] == "tvos"
    assert call.kwargs["state_dir"] == tmp_path / "state"
    assert "free_signed" not in call.kwargs, "a paid account's install is the call it always was"
    (end,) = [e for e in events if e["type"] == "build-end"]
    assert end["ok"] is True


def test_a_tv_older_than_the_app_stops_before_cyan_in_tvos_words(tmp_path, capsys) -> None:
    events, error, _, install, _ = _build(tmp_path, capsys, minimum="28.0", tv_os="27.0")
    assert isinstance(error, DeviceIOSTooOldError)
    assert error.message == "TV Example needs tvOS 28.0; Example TV has tvOS 27.0."
    install.assert_not_called()


def test_a_dry_run_asks_the_tv_and_installs_nothing_for_real(tmp_path, capsys) -> None:
    _, error, checks, install, _ = _build(tmp_path, capsys, dry_run=True)
    assert error is None
    assert install.call_args.kwargs["dry_run"] is True


# --- installer.install for an Apple TV ---------------------------------------

def test_installer_sends_a_tv_install_over_its_session(tmp_path, monkeypatch) -> None:
    from graft_ipa import device_install, installer

    seen: dict = {}

    def install_ipa(ipa, *, udid, provider=None, on_trust_prompt=None, **_):
        seen.update(udid=udid, provider=provider, trust=on_trust_prompt)

    monkeypatch.setattr(device_install, "install_ipa", install_ipa)
    installer.install(tmp_path / "a.ipa", udid=TV, platform="tvos", state_dir=tmp_path,
                      device="Example TV")
    assert seen["udid"] == TV and seen["provider"] is not None and seen["trust"] is None


@pytest.mark.parametrize(("problem", "kind"), [
    ("TVUnreachable", "appletv-unreachable"),
    ("TVNoLongerTrusts", "appletv-no-longer-trusted"),
])
def test_a_tv_that_can_t_be_reached_for_the_install_says_so_in_words(tmp_path, monkeypatch, problem, kind) -> None:
    from graft_ipa import device_install, installer
    from graft_ipa.appletv import locate
    from graft_ipa.errors import AppleTVError

    def install_ipa(ipa, **_):
        cause = getattr(locate, problem)("Example TV")
        raise device_install.DeviceInstallError(f"{type(cause).__name__}: {cause}") from cause

    monkeypatch.setattr(device_install, "install_ipa", install_ipa)
    with pytest.raises(AppleTVError) as e:
        installer.install(tmp_path / "a.ipa", udid=TV, platform="tvos", state_dir=tmp_path,
                          device="Example TV")
    assert e.value.kind == kind and "Example TV" in e.value.message


def test_a_tv_gone_silent_mid_install_is_named(tmp_path, monkeypatch) -> None:
    from graft_ipa import device_install, installer
    from graft_ipa.errors import InstallError

    def install_ipa(ipa, **_):
        raise device_install.DeviceInstallError(
            "PhoneWentSilentError: the device stopped answering: nothing for 60 s")

    monkeypatch.setattr(device_install, "install_ipa", install_ipa)
    with pytest.raises(InstallError) as e:
        installer.install(tmp_path / "a.ipa", udid=TV, platform="tvos", state_dir=tmp_path,
                          device="Example TV")
    assert "Example TV stopped answering during the install." in (e.value.hint or "")


# --- a TV's connection errors are said in words, never raw (review P7) --------

@pytest.mark.parametrize("error", ["ConnectionTerminatedError", "IncompleteReadError", "ConnectionError"])
def test_a_probe_that_breaks_says_the_tv_can_t_be_reached(tmp_path, monkeypatch, error) -> None:
    import asyncio as _asyncio

    from pymobiledevice3.exceptions import ConnectionTerminatedError

    from graft_ipa.appletv import locate

    raised = {"ConnectionTerminatedError": ConnectionTerminatedError(),
              "IncompleteReadError": _asyncio.IncompleteReadError(b"", 4),
              "ConnectionError": ConnectionError("the dial plane is closed")}[error]

    async def probe(udid, *, state_dir):
        raise raised

    monkeypatch.setattr(locate, "probe", probe)
    got = cli_mod._probe_tv(_config(tmp_path), cli_mod.Target(TV, "Example TV", "network",
                                                               platform="tvos"), None)
    assert got.facts is None and got.problem.startswith("Couldn't reach Example TV.")


def test_a_first_tunnel_that_breaks_after_pairing_is_unreachable(monkeypatch, tmp_path) -> None:
    import asyncio as _asyncio

    from graft_ipa import rsd_tunnel
    from graft_ipa.appletv import flow, pairing

    class Broken:
        def __init__(self, *a, **k):
            pass

        async def __aenter__(self):
            raise _asyncio.IncompleteReadError(b"", 4)

        async def __aexit__(self, *exc):
            pass

    monkeypatch.setattr(rsd_tunnel, "Tunnel", Broken)
    with pytest.raises(pairing.TVUnreachable):
        _asyncio.run(flow.read_facts_after_pairing("P-1", name="Example TV", state_dir=tmp_path))


@pytest.mark.parametrize("words", ["IncompleteReadError: 0 bytes read",
                                   "ConnectionError: the dial plane is closed"])
def test_an_install_cut_off_mid_way_names_the_tv(tmp_path, monkeypatch, words) -> None:
    from graft_ipa import device_install, installer
    from graft_ipa.errors import InstallError

    def install_ipa(ipa, **_):
        raise device_install.DeviceInstallError(words)

    monkeypatch.setattr(device_install, "install_ipa", install_ipa)
    with pytest.raises(InstallError) as e:
        installer.install(tmp_path / "a.ipa", udid=TV, platform="tvos", state_dir=tmp_path,
                          device="Example TV")
    assert "Example TV stopped answering during the install." in (e.value.hint or "")
