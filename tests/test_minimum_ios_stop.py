"""A Sideload build for a device on an older iOS than the app needs stops
before building (the owner's decision 5, spec §9.6; installd enforces it,
phase 0). An unknown iOS never stops a build."""

from __future__ import annotations

import json
import plistlib
import zipfile
from io import StringIO
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest

from graft_ipa import cli as cli_mod
from graft_ipa import developer_mode, devices_seen, min_ios
from graft_ipa.build_log import BuildLog
from graft_ipa.config import AppConfig, Config, CyanOptions, SigningConfig
from graft_ipa.errors import CyanError, DeviceIOSTooOldError
from graft_ipa.json_output import JsonEmitter

UDID = "0000XXXX-XXXXXXXXXXXXXX05"
TARGET = cli_mod.Target(UDID, "Example iPad", "usb")


def _ipa(path: Path, minimum: str | None) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    info = {"CFBundleIdentifier": "com.example.app", "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "Example"}
    if minimum is not None:
        info["MinimumOSVersion"] = minimum
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", plistlib.dumps(info))
    return path


def _cfg(tmp_path: Path, *, override: str | None, delivery: str = "sideload",
         extra_args: list[str] | None = None) -> Config:
    return Config(
        path=tmp_path / "config.yaml",
        signing=SigningConfig(cert=tmp_path / "cert.p12", cert_password_env="X",
                              profile=tmp_path / "profile", team_id="ABCDE12345"),
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built",
        tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={"example": AppConfig(
            name="example", bundle_id="com.example.app", preferred_version="latest", tweaks=[],
            cyan=CyanOptions(display_name="Example", minimum_ios=override,
                             extra_args=list(extra_args or [])),
            delivery=delivery,
        )},
    )


@pytest.mark.parametrize("own, override, device, stops", [
    ("17.0", None, "16.7", True),
    ("17.0", None, "17.0", False),
    ("17.0", None, "18.1", False),
    ("17.0", "15.0", "16.7", False),  # the override lowers it
    (None, "17.0", "16.7", True),     # the override raises it
    ("17.0", None, None, False),      # the device didn't say
])
def test_the_stop(tmp_path: Path, monkeypatch, own, override, device, stops) -> None:
    cfg = _cfg(tmp_path, override=override)
    monkeypatch.setattr(min_ios, "read_ios_version", lambda udid: device)
    ipa = _ipa(tmp_path / "in.ipa", own)
    if stops:
        with pytest.raises(DeviceIOSTooOldError) as exc:
            min_ios.refuse_if_below(cfg, cfg.apps["example"], device="Example iPad", udid=UDID, ipa=ipa)
        assert exc.value.message == f"Example needs iOS {override or own}; Example iPad has iOS {device}."
        # Every way out, whatever set the minimum (spec §9.6).
        assert "Edit App › Advanced" in exc.value.hint
        assert f"update the device to iOS {override or own} or later" in exc.value.hint
    else:
        min_ios.refuse_if_below(cfg, cfg.apps["example"], device="Example iPad", udid=UDID, ipa=ipa)


@pytest.mark.parametrize("extra, device, needs", [
    (["-m", "15.0"], "16.7", None),       # a minimum cyan.extra_args already ships
    (["-m18.0"], "17.5", "18.0"),         # and one it raises
    (["-q", "-m", "18.0"], "17.5", "18.0"),
])
def test_extra_args_minimum_is_the_one_the_build_ships(tmp_path: Path, monkeypatch, extra, device,
                                                        needs) -> None:
    cfg = _cfg(tmp_path, override=None, extra_args=extra)
    monkeypatch.setattr(min_ios, "read_ios_version", lambda udid: device)
    ipa = _ipa(tmp_path / "in.ipa", "17.0")
    if needs:
        with pytest.raises(DeviceIOSTooOldError) as exc:
            min_ios.refuse_if_below(cfg, cfg.apps["example"], device="Example iPad", udid=UDID, ipa=ipa)
        assert exc.value.message == f"Example needs iOS {needs}; Example iPad has iOS {device}."
    else:
        min_ios.refuse_if_below(cfg, cfg.apps["example"], device="Example iPad", udid=UDID, ipa=ipa)


@pytest.mark.parametrize("extra", [["-l", "/x.plist"], ["-z", "x.cyan"], ["--cyan", "x.cyan"]])
def test_extra_args_that_can_set_any_key_stop_nothing(tmp_path: Path, monkeypatch, extra) -> None:
    """A plist or a .cyan file of the person's own may set MinimumOSVersion:
    what the build ships isn't Graft's to say, so it doesn't stop it."""
    cfg = _cfg(tmp_path, override=None, extra_args=extra)
    monkeypatch.setattr(min_ios, "read_ios_version", lambda udid: pytest.fail("the device was read"))
    min_ios.refuse_if_below(cfg, cfg.apps["example"], device="Example iPad", udid=UDID, ipa=_ipa(tmp_path / "in.ipa", "17.0"))


def test_no_minimum_reads_no_device(tmp_path: Path, monkeypatch) -> None:
    cfg = _cfg(tmp_path, override=None)
    monkeypatch.setattr(min_ios, "read_ios_version", lambda udid: pytest.fail("the device was read"))
    min_ios.refuse_if_below(cfg, cfg.apps["example"], device="Example iPad", udid=UDID, ipa=_ipa(tmp_path / "in.ipa", None))


def test_what_the_device_said_is_remembered(tmp_path: Path, monkeypatch) -> None:
    cfg = _cfg(tmp_path, override=None)
    monkeypatch.setattr(min_ios, "read_ios_version", lambda udid: "18.1")
    min_ios.refuse_if_below(cfg, cfg.apps["example"], device="Example iPad", udid=UDID, ipa=_ipa(tmp_path / "in.ipa", "17.0"))
    assert devices_seen.seen(cfg.state_dir, UDID)["ios_version"] == "18.1"


def _build(cfg: Config, tmp_path: Path, *, read) -> tuple[list[dict], BaseException | None]:
    cached = MagicMock(path=_ipa(tmp_path / "cache" / "com.example.app_1.0.ipa", "17.0"), version="1.0")
    out = StringIO()
    raised = None
    with patch.object(cli_mod, "run_all_checks", return_value=[]), \
         patch.object(cli_mod, "resolve_target", return_value=TARGET), \
         patch.object(cli_mod, "acquire_ipa", return_value=cached), \
         patch.object(developer_mode, "needed", return_value=False), \
         patch.object(min_ios, "read_ios_version", read), \
         patch.object(cli_mod, "run_cyan", side_effect=CyanError("cyan ran")):
        try:
            cli_mod._build_one(
                cfg=cfg, log=BuildLog(tmp_path / "log.sqlite"), app_name="example", dry_run=True,
                skip_install=False, skip_decrypt_check=True, verbose=False, device=None,
                emitter=JsonEmitter(stream=out),
            )
        except BaseException as e:  # the build raises its failure after build-end
            raised = e
    return [json.loads(line) for line in out.getvalue().splitlines() if line.strip()], raised


def test_a_sideload_build_stops_before_cyan(tmp_path: Path) -> None:
    events, raised = _build(_cfg(tmp_path, override=None), tmp_path, read=lambda udid: "16.7")
    assert isinstance(raised, DeviceIOSTooOldError)
    end = events[-1]
    assert end["type"] == "build-end" and end["ok"] is False
    assert "Example needs iOS 17.0; Example iPad has iOS 16.7." in end["error"]


def test_a_livecontainer_build_never_asks(tmp_path: Path) -> None:
    cfg = _cfg(tmp_path, override=None, delivery="livecontainer")
    with patch.object(cli_mod, "_check_lc_target_early"):
        _, raised = _build(cfg, tmp_path, read=lambda udid: pytest.fail("the device was read"))
    assert isinstance(raised, CyanError) and raised.message == "cyan ran", "got as far as cyan"


# ---- Re-install, and `--update`'s later devices (`_reship`) ----

def _reship(tmp_path: Path, *, read, delivery: str = "sideload") -> list:
    """`_reship` of an archive whose MinimumOSVersion is 17.0. Returns what
    was installed or pushed."""
    cfg = _cfg(tmp_path, override=None, delivery=delivery)
    devices_seen.remember(cfg.state_dir, UDID, name="Example iPad")
    ipa = _ipa(tmp_path / "built" / "example.ipa", "17.0")
    sent: list = []
    pushed = MagicMock(bundle_id="com.example.livecontainer", size_bytes=1,
                       documents_path="/Documents/example.ipa", others=[])
    with patch.object(min_ios, "read_ios_version", read), \
         patch.object(cli_mod, "install",
                      side_effect=lambda *a, **k: sent.append("install") or MagicMock(stdout="", stderr="")), \
         patch.object(cli_mod.lc_runner, "push_ipa_to_livecontainer",
                      side_effect=lambda *a, **k: sent.append("push") or pushed), \
         patch.object(cli_mod, "_lc_target", return_value={}), \
         patch.object(cli_mod, "_record_reinstall_delivery"):
        cli_mod._reship(cfg, row={"version": "1.0", "bundle_id": "com.example.app"},
                        app_cfg=cfg.apps["example"], ipa=ipa, udid=UDID, transport="usb",
                        log_path=tmp_path / "log.sqlite", emitter=None)
    return sent


def test_a_reinstall_below_the_archives_minimum_stops_before_installd(tmp_path: Path) -> None:
    with pytest.raises(DeviceIOSTooOldError) as exc:
        _reship(tmp_path, read=lambda udid: "16.7")
    assert exc.value.message == "Example needs iOS 17.0; Example iPad has iOS 16.7."
    assert "update the device" in exc.value.hint


@pytest.mark.parametrize("device", ["17.0", None])
def test_a_reinstall_at_the_minimum_or_unknown_installs(tmp_path: Path, device) -> None:
    assert _reship(tmp_path, read=lambda udid: device) == ["install"]


def test_a_livecontainer_reship_never_asks(tmp_path: Path) -> None:
    assert _reship(tmp_path, delivery="livecontainer",
                   read=lambda udid: pytest.fail("the device was read")) == ["push"]
