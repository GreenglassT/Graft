"""Re-install of an Apple TV build (spec §2.5): it goes back to the build's
own Apple TV over its tunnel, never through usbmux."""

from __future__ import annotations

import plistlib
import zipfile
from pathlib import Path

import pytest
import yaml

from graft_ipa import cli as cli_mod
from graft_ipa.appletv import records
from graft_ipa.build_log import BuildLog
from graft_ipa.config import load_config

TV = "0000XXXX-XXXXXXXXXXXXXX0A"


def _paid_tv_cfg(temp_config_env: Path) -> Path:
    raw = yaml.safe_load(temp_config_env.read_text())
    raw["apps"]["tvexample"] = {"bundle_id": "com.example.tv", "platform": "tvos"}
    temp_config_env.write_text(yaml.safe_dump(raw))
    return temp_config_env


def _archive(cfg) -> Path:
    ipa = cfg.built_dir / "tvexample_1.0.ipa"
    ipa.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(ipa, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", plistlib.dumps({"MinimumOSVersion": "17.0"}))
        zf.writestr("Payload/Example.app/embedded.mobileprovision", b"profile")
    return ipa


def test_a_tvos_build_is_reinstalled_on_its_tv_over_the_tunnel(temp_config_env: Path, monkeypatch) -> None:
    cfg = load_config(_paid_tv_cfg(temp_config_env))
    records.ensure_folder()
    records.record_path("P-1").write_bytes(plistlib.dumps({"peer_alt_irk": b"I" * 16}))
    records.remember(TV, "P-1", "Example TV")
    build_id = BuildLog(cfg.state_dir / "log.sqlite").record(
        app="tvexample", bundle_id="com.example.tv", version="1.0", tweaks=[],
        ipa_path=_archive(cfg), signing_team="ABCDE12345", udid=TV, success=True,
        delivery="sideload")
    monkeypatch.setattr(cli_mod, "select_device",
                        lambda u: pytest.fail("usbmux was asked for an Apple TV"))
    seen: dict = {}

    class Installed:
        stdout = stderr = ""

    def install(p, **kw):
        seen.update(kw)
        return Installed()

    monkeypatch.setattr(cli_mod, "install", install)
    cli_mod._do_reinstall_build(cfg, build_id)
    assert seen["udid"] == TV and seen["platform"] == "tvos"
    assert seen["state_dir"] == cfg.state_dir
    assert "free_signed" not in seen, "a paid account's install is the call it always was"
