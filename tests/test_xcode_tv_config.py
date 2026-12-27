"""A free Apple ID's `xcode_tv:` section: the team Xcode signs an Apple TV app with.

Only a free account reads it: a paid one signs a TV itself, and a stray
section there is ignored with a notice. With it, a tvOS sideload is allowed
through (Xcode does the signing); the iPhone paths are refused as before.
"""

from __future__ import annotations

from pathlib import Path

import pytest
import yaml

from graft_ipa.config import XcodeTVConfig, load_config, set_xcode_tv_team
from graft_ipa.errors import ConfigError, FreeAccountRequiredError, PaidAccountRequiredError

TEAM = "ABCDE12345"


def _write(tmp_path: Path, *, paid: bool = False, xcode_tv=None) -> Path:
    path = tmp_path / "config.yaml"
    raw: dict = {"cache_dir": str(tmp_path / "ipas")}
    if paid:
        raw["signing"] = {
            "cert": str(tmp_path / "c.p12"),
            "cert_password_env": "EXAMPLE_PW",
            "profile": str(tmp_path / "p.mobileprovision"),
            "team_id": TEAM,
        }
    if xcode_tv is not None:
        raw["xcode_tv"] = xcode_tv
    path.write_text(yaml.safe_dump(raw))
    return path


def test_free_config_with_xcode_tv_reads_the_team(tmp_path):
    cfg = load_config(_write(tmp_path, xcode_tv={"team_id": TEAM}))
    assert cfg.xcode_tv == XcodeTVConfig(team_id=TEAM)
    assert cfg.tv_through_xcode


def test_free_config_without_xcode_tv_is_not_through_xcode(tmp_path):
    cfg = load_config(_write(tmp_path))
    assert cfg.xcode_tv is None
    assert not cfg.tv_through_xcode


def test_paid_config_keeps_xcode_tv_inert_and_silent(tmp_path):
    cfg = load_config(_write(tmp_path, paid=True, xcode_tv={"team_id": TEAM}))
    assert cfg.xcode_tv is None
    assert not cfg.tv_through_xcode
    assert not [n for n in cfg.notices if "xcode_tv" in n]
    assert cfg.notices == []


def test_a_bad_team_id_is_a_config_error(tmp_path):
    with pytest.raises(ConfigError, match=r"xcode_tv\.team_id"):
        load_config(_write(tmp_path, xcode_tv={"team_id": "x"}))


def test_require_delivery_lets_a_tvos_sideload_through_only_with_xcode_tv(tmp_path):
    through = load_config(_write(tmp_path, xcode_tv={"team_id": TEAM}))
    through.require_delivery("sideload", app="Example", platform="tvos")
    with pytest.raises(PaidAccountRequiredError):
        through.require_delivery("sideload", app="Example", platform="ios")
    with pytest.raises(PaidAccountRequiredError):
        through.require_delivery("sideload", app="Example")

    bare = load_config(_write(tmp_path))
    with pytest.raises(PaidAccountRequiredError):
        bare.require_delivery("sideload", app="Example", platform="tvos")


def test_set_xcode_tv_team_writes_only_that_section(tmp_path):
    path = _write(tmp_path)
    before = yaml.safe_load(path.read_text())
    set_xcode_tv_team(path, TEAM)
    after = yaml.safe_load(path.read_text())
    assert after.pop("xcode_tv") == {"team_id": TEAM}
    assert after == before
    assert load_config(path).tv_through_xcode


def test_set_xcode_tv_team_replaces_the_team_and_keeps_other_keys(tmp_path):
    path = _write(tmp_path, xcode_tv={"team_id": "ZZZZZ99999", "note": "kept"})
    set_xcode_tv_team(path, TEAM)
    assert yaml.safe_load(path.read_text())["xcode_tv"] == {"team_id": TEAM, "note": "kept"}


def test_set_xcode_tv_team_refuses_a_paid_config(tmp_path):
    path = _write(tmp_path, paid=True)
    text = path.read_text()
    with pytest.raises(FreeAccountRequiredError) as info:
        set_xcode_tv_team(path, TEAM)
    assert info.value.exit_code == 2 and not isinstance(info.value, PaidAccountRequiredError)
    assert str(info.value) == ("xcode_tv is for a free Apple ID. "
                               "This config signs with a paid Apple Developer account.")
    assert "--init" not in (info.value.hint or "")
    assert path.read_text() == text


def test_set_xcode_tv_team_refuses_a_bad_team(tmp_path):
    path = _write(tmp_path)
    with pytest.raises(ConfigError, match=r"xcode_tv\.team_id"):
        set_xcode_tv_team(path, "x")


# ---------- A free Apple ID builds Apple TV apps (spec §5.2's 2026-12-18 amendment) ----------

TV_SETUP = "Apple TV apps build through Xcode once the Apple TV setup is done"
STATUS = "`graft --xcode-tv-status` lists what's left"


def test_a_tvos_sideload_before_xcode_s_setup_says_it_builds_through_xcode(tmp_path):
    """Before Xcode's setup is saved (`xcode_tv`), an Apple TV app's build or
    Add is refused, but never as a paid account's: it builds through Xcode
    once the setup is done, which the terminal sees with `--xcode-tv-status`
    and the app in Settings › Apple TV. No switch to LiveContainer, which
    the CLI refuses for an Apple TV app."""
    bare = load_config(_write(tmp_path))
    with pytest.raises(PaidAccountRequiredError) as built:
        bare.require_delivery("sideload", app="Example", platform="tvos")
    assert built.value.message == "Apple TV app 'Example' builds through Xcode once the Apple TV setup is done"
    assert built.value.hint == (f"{STATUS}; in Graft.app, Settings \u203a Apple TV walks you through it")
    with pytest.raises(PaidAccountRequiredError) as added:
        bare.require_delivery("sideload", platform="tvos")
    assert added.value.message == "An Apple TV app builds through Xcode once the Apple TV setup is done"
    for refusal in (built.value, added.value):
        said = f"{refusal.message} {refusal.hint}"
        assert "paid" not in said and "livecontainer" not in said.lower() and "can't" not in said, said
    # An iPhone app's refusal is the paid-only one, as before.
    with pytest.raises(PaidAccountRequiredError) as phone:
        bare.require_delivery("sideload", app="Example", platform="ios")
    assert "needs a paid Apple Developer Program membership" in phone.value.message
    assert "delivery: livecontainer" in phone.value.hint


def test_the_cli_s_exit_codes_for_an_apple_tv_app_before_xcode_s_setup(tmp_path):
    """AGENTS.md's contract for an Apple TV app on a free config before
    `xcode_tv` is saved: its build fails (exit 1, as any app that fails in a
    build run) with the app named, and Add is refused (exit 2) with no name.
    Its `--check` row is `test_preflight_xcode_tv`'s, and a failing row exits
    3."""
    from typer.testing import CliRunner

    from graft_ipa import cli as cli_mod

    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump({
        "cache_dir": str(tmp_path / "ipas"), "state_dir": str(tmp_path / "state"),
        "apps": {"tvexample": {"bundle_id": "com.example.tv", "delivery": "sideload", "platform": "tvos",
                               "preferred_version": "latest", "tweaks": [],
                               "cyan": {"display_name": "Example TV"}}},
    }))
    built = CliRunner().invoke(cli_mod.app, ["--config", str(path), "tvexample"])
    assert built.exit_code == 1, built.output
    said = " ".join(built.output.split())
    assert "Apple TV app 'tvexample' builds through Xcode once the Apple TV setup is done" in said, said
    added = CliRunner().invoke(cli_mod.app, ["--config", str(path), "--add-app-manual", "--name", "Other TV",
                                             "--bundle-id", "com.example.other", "--platform", "tvos"])
    assert added.exit_code == 2, added.output
    said = " ".join(added.output.split())
    assert "An Apple TV app builds through Xcode once the Apple TV setup is done" in said, said
    assert "com.example.other" not in path.read_text(), "nothing added"
