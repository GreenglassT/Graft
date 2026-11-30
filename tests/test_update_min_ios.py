"""`--update` skips a device whose iOS is older than the version it would
install needs (`min_ios`), in the build's own sentence.

Sideload only: installd refuses such an install, and LiveContainer never
reads the minimum. The minimum is the App Store's for a version the update
would get (`itunes.ITunesApp.minimum_os`), else the staged file's. The
device's iOS is what the plan's listing just saw (`devices-seen.json`): a
full plan blocks on it, a quick one only shows it, as for Developer Mode.
"""

from __future__ import annotations

from graft_ipa import devices_seen, itunes
from graft_ipa.config import set_app_options

from .update_fakes import AD_HOC, PHONE, plan_of

TOO_OLD = "Example+ needs iOS 19.0; Example iPhone has iOS 18.1."


def _sideload(world) -> None:
    set_app_options(world.cfg_path, "example", delivery="sideload")
    world.profile(AD_HOC)


def test_a_version_needing_a_newer_ios_is_skipped_on_that_device(world) -> None:
    _sideload(world)
    world.store["com.example.app"] = "2.0"
    world.store_minimum["com.example.app"] = "19.0"

    plan = plan_of(world, ["example"])["example"]

    (target,) = plan["targets"]
    assert target["blocked_reason"] == TOO_OLD
    assert target["install"] is False
    assert plan["blocked_reason"] == TOO_OLD
    assert plan["actionable"] is False


def test_a_device_on_the_minimum_installs(world) -> None:
    _sideload(world)
    world.phones[PHONE].ios_version = "19.0"
    world.store["com.example.app"] = "2.0"
    world.store_minimum["com.example.app"] = "19.0"

    plan = plan_of(world, ["example"])["example"]

    assert plan["targets"][0]["blocked_reason"] is None
    assert plan["actionable"] is True


def test_no_minimum_listed_never_blocks(world) -> None:
    _sideload(world)
    world.store["com.example.app"] = "2.0"

    assert plan_of(world, ["example"])["example"]["actionable"] is True


def test_a_livecontainer_app_isnt_checked(world) -> None:
    world.store["com.example.app"] = "2.0"
    world.store_minimum["com.example.app"] = "19.0"

    plan = plan_of(world, ["example"])["example"]

    assert plan["targets"][0]["blocked_reason"] is None
    assert plan["actionable"] is True


def test_a_staged_version_is_judged_by_its_own_minimum(world) -> None:
    """Nothing to get: a newer file is already staged, and what it needs is
    in its Info.plist."""
    _sideload(world)
    world.stage("example", "2.0", minimum_os="19.0")
    world.store["com.example.app"] = "2.0"

    plan = plan_of(world, ["example"])["example"]

    assert plan["store"]["to"] is None, "premise: no get"
    assert plan["targets"][0]["blocked_reason"] == TOO_OLD


def test_the_quick_plan_shows_it_and_doesnt_block(world) -> None:
    _sideload(world)
    world.store["com.example.app"] = "2.0"
    world.store_minimum["com.example.app"] = "19.0"
    devices_seen.remember(world.cfg.state_dir, PHONE, name="Example iPhone", ios_version="18.1")

    plan = plan_of(world, ["example"], quick=True)["example"]

    assert plan["blocked_reason"] is None
    assert plan["readiness_note"] == TOO_OLD
    assert world.sessions == []


def test_the_app_stores_minimum_is_read() -> None:
    item = {"trackId": 1, "bundleId": "com.example.app", "trackName": "Example", "version": "2.0"}

    assert itunes._app_from_result({**item, "minimumOsVersion": "19.0"}, described="x").minimum_os == "19.0"
    assert itunes._app_from_result(item, described="x").minimum_os is None
    assert itunes._app_from_result({**item, "minimumOsVersion": 19}, described="x").minimum_os is None


def _extra_args(world, args: list[str]) -> None:
    import yaml

    raw = yaml.safe_load(world.cfg_path.read_text())
    raw["apps"]["example"].setdefault("cyan", {})["extra_args"] = args
    world.cfg_path.write_text(yaml.safe_dump(raw, sort_keys=False))


def test_cyans_own_minimum_in_any_spelling_is_what_the_plan_checks(world) -> None:
    _sideload(world)
    _extra_args(world, ["-m=18.0"])
    world.store["com.example.app"] = "2.0"
    world.store_minimum["com.example.app"] = "19.0"

    assert plan_of(world, ["example"])["example"]["targets"][0]["blocked_reason"] is None


def test_a_minimum_extra_args_make_unknowable_never_blocks(world) -> None:
    """A merged plist or a .cyan file may set it: unknown, never the App
    Store's value."""
    _sideload(world)
    _extra_args(world, ["-l", "extra.plist"])
    world.store["com.example.app"] = "2.0"
    world.store_minimum["com.example.app"] = "19.0"

    assert plan_of(world, ["example"])["example"]["targets"][0]["blocked_reason"] is None
