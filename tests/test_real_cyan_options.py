"""The advanced options through a real cyan (spec §11), opt-in: GRAFT_REAL_CYAN_TESTS=1.

The cyan is Graft.app's own (`/Applications/Graft.app/Contents/Helpers/bin/cyan`),
or the one GRAFT_REAL_CYAN names. Nothing else is real: the app is a tiny
synthetic `.app` built here with clang and signed ad hoc, and nothing touches
a device or a config. Each build goes through `run_cyan` with
`app_options.for_target`'s copy of the options, as `_build_one` hands it over,
so `build_command` makes the flags and the plists, and `verify_applied`,
Graft's own check after every build, judges the output.
"""

from __future__ import annotations

import os
import plistlib
import subprocess
import zipfile
from pathlib import Path

import pytest

from graft_ipa import app_icons, app_options, macho, tools
from graft_ipa.config import AppConfig, Config, CyanOptions, SigningConfig
from graft_ipa.cyan_runner import run_cyan

from .toolchain import needs_toolchain

CYAN = Path(os.environ.get("GRAFT_REAL_CYAN", "/Applications/Graft.app/Contents/Helpers/bin/cyan"))
pytestmark = [
    pytest.mark.skipif(os.environ.get("GRAFT_REAL_CYAN_TESTS") != "1", reason="opt-in: GRAFT_REAL_CYAN_TESTS=1"),
    pytest.mark.skipif(not CYAN.is_file(), reason=f"no cyan at {CYAN}"),
    needs_toolchain,
]
Image = pytest.importorskip("PIL.Image")

ICON = "example-1a2b3c4d.png"
#: Every advanced option set: each target's copy keeps what it uses.
FULL = CyanOptions(
    app_version="99.0", minimum_ios="15.0", icon=ICON, enable_documents=True,
    info_plist={"UIRequiresFullScreen": True}, remove_watch_app=True, thin=True,
    export_fakesign=True, export_entitlements={"get-task-allow": True},
)


@pytest.fixture(autouse=True)
def _the_real_cyan(monkeypatch: pytest.MonkeyPatch) -> None:
    """`tools.resolve("cyan")` finds CYAN: as Graft.app's own when it's inside
    an app's Helpers/bin (so it runs with the bundled OpenSSL settings, as
    in Graft.app), else as a cyan from PATH."""
    if CYAN.parent.name == "bin" and CYAN.parent.parent.name == "Helpers":
        monkeypatch.setattr(tools, "bundled_tools_dir", lambda: CYAN.parent)
    else:
        monkeypatch.setattr(tools, "which", lambda name: str(CYAN) if name == "cyan" else None)


@pytest.fixture
def icon() -> Path:
    app_icons.icons_dir().mkdir(parents=True, exist_ok=True)
    path = app_icons.icons_dir() / ICON
    Image.new("RGB", (512, 512), (10, 20, 30)).save(path)
    return path


@pytest.fixture
def app_ipa(tmp_path: Path) -> Path:
    (tmp_path / "main.c").write_text("int main(void) { return 0; }\n")
    exe = tmp_path / "Example"
    subprocess.run(["clang", "-arch", "arm64", "-Wl,-headerpad_max_install_names", "-o", exe,
                    tmp_path / "main.c"], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", exe], check=True)
    ipa = tmp_path / "example.ipa"
    with zipfile.ZipFile(ipa, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", plistlib.dumps({
            "CFBundleExecutable": "Example", "CFBundleIdentifier": "com.example.app",
            "CFBundleName": "Example", "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "MinimumOSVersion": "17.0"}))
        info = zipfile.ZipInfo("Payload/Example.app/Example")
        info.external_attr = 0o100755 << 16
        zf.writestr(info, exe.read_bytes())
        zf.writestr("Payload/Example.app/Watch/Example Watch.app/Info.plist", b"<plist/>")
    return ipa


def _cfg(tmp_path: Path) -> Config:
    return Config(
        path=tmp_path / "config.yaml",
        signing=SigningConfig(cert=tmp_path / "cert.p12", cert_password_env="X",
                              profile=tmp_path / "profile", team_id="ABCDE12345"),
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built",
        tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state", apps={},
    )


def _build(tmp_path: Path, app_ipa: Path, target: str) -> Path:
    """`run_cyan` as `_build_one` calls it for `target`: it raises when
    `verify_applied` finds anything asked that cyan didn't do."""
    app = AppConfig(name="example", bundle_id="com.example.app", preferred_version="latest",
                    tweaks=[], cyan=app_options.for_target(FULL, target))
    out = tmp_path / "work" / f"{target}.ipa"
    run_cyan(_cfg(tmp_path), app, app_ipa, out)
    return out


def test_the_sideload_options_apply(app_ipa: Path, icon: Path, tmp_path: Path) -> None:
    out = _build(tmp_path, app_ipa, "sideload")
    with zipfile.ZipFile(out) as zf:
        info = plistlib.loads(zf.read("Payload/Example.app/Info.plist"))
    assert info["MinimumOSVersion"] == "15.0"
    assert info["LSSupportsOpeningDocumentsInPlace"] is True


def test_the_export_options_apply(app_ipa: Path, icon: Path, tmp_path: Path) -> None:
    out = _build(tmp_path, app_ipa, "export")
    with zipfile.ZipFile(out) as zf:
        member = zf.getinfo("Payload/Example.app/Example")
        with zf.open(member) as f:
            assert macho.entitlements_from(f, "Example", member.file_size).get("get-task-allow") is True

