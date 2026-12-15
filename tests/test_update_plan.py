"""The plan, per app, for each case in spec 3.1."""

from __future__ import annotations

import re
from pathlib import Path

import pytest

from graft_ipa import devices_seen, host, update_plan, update_refusals
from graft_ipa.config import add_app, set_app_options
from graft_ipa.errors import ConfigError, ITunesError
from graft_ipa.itunes import lookup_by_bundle_ids as real_store_lookup
from graft_ipa.update_plan import StoreAnswer
from graft_ipa.update_readiness import FullProbe
from graft_ipa.updates import canister_offers as real_canister_offers

from .update_fakes import DEVELOPMENT, OTHER_PHONE, PHONE, REPO_URL, FakePhone, confirm_keys, deb, plan_of

CONTRACT = Path(__file__).resolve().parent.parent / "Graft" / "Graft" / "Models" / "CLIContract.swift"


def _step(world, app: str, answer: StoreAnswer | None):
    cfg = world.cfg
    return update_plan.store_step(cfg, cfg.get_app(app), answer)


def test_a_newer_version_is_a_get(world) -> None:
    step = _step(world, "example", StoreAnswer("2.0"))

    assert (step.from_version, step.to_version, step.skipped_reason) == ("1.0", "2.0", None)
    assert step.planned


@pytest.mark.parametrize("store", ["1.0", "0.9"])
def test_the_same_or_an_older_version_is_nothing(world, store: str) -> None:
    step = _step(world, "example", StoreAnswer(store))

    assert (step.to_version, step.skipped_reason) == (None, None)
    assert not step.planned


def test_already_staged_is_nothing_the_step_is_done(world) -> None:
    world.stage("example", "2.0")

    step = _step(world, "example", StoreAnswer("2.0"))

    assert (step.from_version, step.to_version, step.skipped_reason) == ("2.0", None, None)


def test_a_held_app_is_not_got(world) -> None:
    set_app_options(world.cfg_path, "example", preferred_version="1.0")

    step = _step(world, "example", StoreAnswer("2.0"))

    assert step.skipped_reason == "held at 1.0" and not step.planned


def _hold_by_build(world, version: str, version_id: str) -> None:
    import yaml

    raw = yaml.safe_load(world.cfg_path.read_text())
    raw["apps"]["example"].update(preferred_version=version,
                                  preferred_build={"version": version, "version_id": version_id})
    world.cfg_path.write_text(yaml.safe_dump(raw, sort_keys=False))


def test_a_held_build_whose_file_is_gone_says_it_isnt_downloaded(world, monkeypatch) -> None:
    """T2-B8: "held at 1.2" alone, with nothing to build from, read as if
    the hold were the only thing in the way."""
    from graft_ipa import appstore

    _hold_by_build(world, "1.2", "800200")
    monkeypatch.setattr(appstore, "held_build",
                        lambda cfg, app: appstore.HeldBuild(number=1, count=2))

    step = _step(world, "example", StoreAnswer("1.2"))

    assert step.from_version is None, "premise: the held build's file isn't staged"
    assert step.skipped_reason == (
        "held at 1.2 (build 1 of 2), which isn't downloaded: "
        "get it again from Get an older version…"
    )
    assert not step.planned


def test_a_held_version_whose_file_is_gone_says_it_isnt_downloaded(world) -> None:
    set_app_options(world.cfg_path, "example", preferred_version="1.5")

    step = _step(world, "example", StoreAnswer("2.0"))

    assert step.skipped_reason == (
        "held at 1.5, which isn't downloaded: get it again from Get an older version…")


def test_without_apple_silicon_the_newer_version_shows_and_is_not_got(world, monkeypatch) -> None:
    monkeypatch.setattr(host, "apple_silicon_blocker", lambda: host.INTEL_MAC)

    step = _step(world, "example", StoreAnswer("2.0"))

    assert (step.to_version, step.skipped_reason) == ("2.0", update_plan.NEEDS_APPLE_SILICON)


def test_without_decryption_set_up_the_newer_version_shows_and_is_not_got(world) -> None:
    """B5: Update & Install before the App Store's setup failed at the get,
    with the enrollment's Terminal steps. The plan says it can't, and why."""
    (world.tools.models / "enrollment.bin").unlink()

    step = _step(world, "example", StoreAnswer("2.0"))

    assert (step.to_version, step.skipped_reason) == ("2.0", update_plan.DECRYPTION_NOT_SET_UP)
    assert not step.planned


def test_without_unfairplay_the_newer_version_is_not_got(world) -> None:
    world.tools.unfairplay.unlink()

    step = _step(world, "example", StoreAnswer("2.0"))

    assert step.skipped_reason == update_plan.DECRYPTION_NOT_SET_UP


def _bundled_ipatool(monkeypatch) -> None:
    """Graft.app's own ipatool, as status would find it."""
    from graft_ipa import ipatool, tools

    monkeypatch.setattr(ipatool, "source_of", lambda configured, *, explicit: tools.SOURCE_BUNDLED)


def test_graft_s_ipatool_never_signed_in_is_not_got(world, monkeypatch) -> None:
    """Read from Graft's own record of its sign-in, not the keychain: the
    plan reads no keychain, and with Graft's ipatool a get needs the
    sign-in that record vouches for."""
    _bundled_ipatool(monkeypatch)

    step = _step(world, "example", StoreAnswer("2.0"))

    assert (step.to_version, step.skipped_reason) == ("2.0", update_plan.NOT_SIGNED_IN)


def test_graft_s_ipatool_signed_in_is_got(world, monkeypatch) -> None:
    from graft_ipa import appstore_account

    _bundled_ipatool(monkeypatch)
    appstore_account._write_marker({
        "format": appstore_account.MARKER_FORMAT, "ipatool_source": "bundled",
        "bundled_items": {"account": "2026-11-26 10:00:00 +0000"},
    })

    assert _step(world, "example", StoreAnswer("2.0")).planned


def test_signed_out_with_graft_s_ipatool_is_not_got(world, monkeypatch) -> None:
    """A Sign Out takes `account` off the record and leaves the device item."""
    from graft_ipa import appstore_account

    _bundled_ipatool(monkeypatch)
    appstore_account._write_marker({
        "format": appstore_account.MARKER_FORMAT, "ipatool_source": "bundled",
        "bundled_items": {"anisette-v4": "2026-11-26 10:00:00 +0000"},
    })

    assert _step(world, "example", StoreAnswer("2.0")).skipped_reason == update_plan.NOT_SIGNED_IN


def test_another_ipatool_s_sign_in_is_its_own_business(world) -> None:
    """One set in config.yaml may be signed in in Terminal, which Graft has
    no record of: the get finds out, as before."""
    assert _step(world, "example", StoreAnswer("2.0")).planned


def test_a_failed_lookup_is_couldnt_check(world) -> None:
    step = _step(world, "example", StoreAnswer(None, "offline"))

    assert step.skipped_reason == update_plan.LOOKUP_FAILED and not step.planned


def test_a_lookup_that_got_no_answer_says_lookup_failed(world) -> None:
    """2.4 F1: the App Store couldn't be asked now. Its own flag, apart from
    the skipped reason, which a store that answered "not sold" shares."""
    step = _step(world, "example", StoreAnswer(None, "offline", unreachable=True))

    assert (step.skipped_reason, step.lookup_failed) == (update_plan.LOOKUP_FAILED, True)


def test_an_app_the_store_doesnt_sell_isnt_a_failed_lookup(world) -> None:
    """The revert's first finding (59501a79): "couldn't check the App Store"
    is also what an answer of "not sold" says, so an App Store mark kept on
    it would stand forever. The reason stays as it was, for older apps; the
    flag says the store answered."""
    step = _step(world, "example",
                 StoreAnswer(None, "no app found for bundle id com.example.app in the App Store"))

    assert (step.skipped_reason, step.lookup_failed) == (update_plan.LOOKUP_FAILED, False)


@pytest.mark.parametrize("why", ["held", "held-missing", "intel", "not-set-up", "signed-out", "refused"])
@pytest.mark.parametrize("unreachable", [True, False], ids=["store-down", "not-sold"])
def test_a_local_reason_is_said_whether_or_not_the_store_answered(world, monkeypatch, why, unreachable) -> None:
    """2.4 F1: without an answer, the step said only "couldn't check the App
    Store", so the app, keeping an old answer's `to` over it, kept the old
    answer's reason too, though a hold or a sign-in is this Mac's and may
    have changed since. The local reasons come first, answer or not."""
    if why == "held":
        set_app_options(world.cfg_path, "example", preferred_version="1.0")
        reason = "held at 1.0"
    elif why == "held-missing":
        set_app_options(world.cfg_path, "example", preferred_version="1.5")
        reason = "held at 1.5, which isn't downloaded: get it again from Get an older version…"
    elif why == "intel":
        monkeypatch.setattr(host, "apple_silicon_blocker", lambda: host.INTEL_MAC)
        reason = update_plan.NEEDS_APPLE_SILICON
    elif why == "not-set-up":
        (world.tools.models / "enrollment.bin").unlink()
        reason = update_plan.DECRYPTION_NOT_SET_UP
    elif why == "signed-out":
        _bundled_ipatool(monkeypatch)
        reason = update_plan.NOT_SIGNED_IN
    else:
        update_refusals.remember(world.cfg.state_dir, world.cfg.get_app("example"), "2.0")
        reason = "Your Apple ID doesn't have 2.0; get it in the App Store"

    step = _step(world, "example", StoreAnswer(None, "offline", unreachable=unreachable))

    assert (step.to_version, step.skipped_reason, step.lookup_failed) == (None, reason, unreachable)


def test_a_refusal_isnt_forgotten_without_an_answer(world) -> None:
    """Only a newer version than the refused one forgets it: no answer says
    nothing newer."""
    cfg = world.cfg
    update_refusals.remember(cfg.state_dir, cfg.get_app("example"), "2.0")

    _step(world, "example", StoreAnswer(None, "offline", unreachable=True))

    assert update_refusals.refused_version(cfg.state_dir, cfg.get_app("example")) == "2.0"


def test_a_held_app_with_the_store_down_says_it_s_held_in_the_plan(world) -> None:
    set_app_options(world.cfg_path, "example", preferred_version="1.0")
    world.lookup_error = "iTunes lookup request failed: offline"

    store = plan_of(world, ["example"])["example"]["store"]

    assert store == {"from": "1.0", "to": None, "skipped_reason": "held at 1.0", "lookup_failed": True}


@pytest.mark.parametrize("answer", [StoreAnswer("2.0"), StoreAnswer("1.0"), None],
                         ids=["newer", "same", "apples-own"])
def test_a_store_that_answered_or_wasnt_asked_hasnt_failed(world, answer) -> None:
    assert _step(world, "example", answer).lookup_failed is False


def test_a_refused_version_is_said_instead_of_offered(world) -> None:
    cfg = world.cfg
    update_refusals.remember(cfg.state_dir, cfg.get_app("example"), "2.0")

    step = _step(world, "example", StoreAnswer("2.0"))

    assert step.skipped_reason == "Your Apple ID doesn't have 2.0; get it in the App Store"
    assert step.to_version == "2.0"


def test_a_newer_version_than_the_refused_one_clears_the_memory(world) -> None:
    cfg = world.cfg
    update_refusals.remember(cfg.state_dir, cfg.get_app("example"), "2.0")

    step = _step(world, "example", StoreAnswer("2.1"))

    assert step.planned
    assert update_refusals.refused_version(cfg.state_dir, cfg.get_app("example")) is None


def test_apples_own_app_is_never_asked_about(world) -> None:
    step = _step(world, "example", None)

    assert (step.to_version, step.skipped_reason) == (None, None)


# --- the whole plan (spec 3.1) -------------------------------------------------


def test_a_newer_app_store_version_plans_a_get_and_an_install(world) -> None:
    world.store["com.example.app"] = "2.0"

    plan = plan_of(world, ["example"])["example"]

    assert plan["store"] == {"from": "1.0", "to": "2.0", "skipped_reason": None, "lookup_failed": False}
    assert plan["install"] is True and plan["nothing_to_do"] is False
    assert plan["actionable"] is True
    assert plan["readiness"] == "checked"
    assert "target" not in plan
    assert plan["targets"] == [{
        "udid": PHONE, "device_name": "Example iPhone", "delivery": "livecontainer",
        "lc_bundle_id": "com.kdt.livecontainer", "install": True, "install_skipped_reason": None,
        "manual_install": False, "kind": "current", "connected": True, "waiting": None,
        "blocked_reason": None, "readiness": "checked", "readiness_note": None,
    }]
    assert (plan["manual_install"], plan["readiness_note"]) == (False, None)


def test_a_newer_tweak_is_listed_with_its_versions(world) -> None:
    world.published["com.example.btweak"] = "2.1"

    plan = plan_of(world, ["bravo"])["bravo"]

    assert plan["tweaks"] == [{"filename": "b-tweak.deb", "name": "B Tweak", "from": "2.0", "to": "2.1",
                               "unchecked": False, "lookup_failed": False, "stale_index": False, "lookup_error": None,
                               "also_affects": [],
                               "source": REPO_URL,
                               "verified": True, "unverified_reason": None, "confirmed": True,
                               "checksum": True,
                               "confirm_key": confirm_keys(world, ["bravo"])["b-tweak.deb"],
                               "trust_changed": False}]
    assert plan["install"] is True
    assert plan["needs_confirmation"] is False


def test_a_tweak_that_couldnt_be_checked_is_listed_and_left_alone(world) -> None:
    world.unreachable.add("com.example.btweak")

    plan = plan_of(world, ["bravo"])["bravo"]

    assert plan["tweaks"] == [{"filename": "b-tweak.deb", "name": "B Tweak", "from": "2.0", "to": None,
                               "unchecked": True, "lookup_failed": True, "stale_index": False, "lookup_error": None,
                               "also_affects": [],
                               "source": None,
                               "verified": False, "unverified_reason": None, "confirmed": False,
                               "checksum": None, "confirm_key": None, "trust_changed": False}]
    assert plan["install"] is False and plan["nothing_to_do"] is True


BRAVO_ATTACHED = [{"filename": "a-tweak.deb", "package_id": "com.example.atweak", "version": "1.0"},
                  {"filename": "b-tweak.deb", "package_id": "com.example.btweak", "version": "2.0"}]


@pytest.mark.parametrize("network", ["online", "offline"])
def test_each_app_lists_the_tweaks_attached_to_it_on_this_mac(world, network: str) -> None:
    """2.4 F1: `tweaks` names only the tweaks with something to say, so a tweak
    whose answer turned into nothing to say (an update withdrawn, an index
    refreshed, a lookup error cleared) read as detached, and the app threw
    away every answer it kept. `attached_tweaks` is the config's list and the
    library's own versions, whatever the network said."""
    if network == "offline":
        _offline(world)

    plan = plan_of(world, ["bravo"])["bravo"]

    assert plan["attached_tweaks"] == BRAVO_ATTACHED
    if network == "online":
        assert plan["tweaks"] == [], "premise: nothing to say of either"
    else:
        assert {t["filename"]: t["from"] for t in plan["tweaks"]} == {
            a["filename"]: a["version"] for a in BRAVO_ATTACHED}, "the same versions as `from`"


def test_a_detached_tweak_leaves_the_list_and_a_missing_file_stays_in_it(world) -> None:
    from graft_ipa.config import set_app_tweaks

    set_app_tweaks(world.cfg_path, "bravo", ["b-tweak.deb", "gone.deb"])

    assert plan_of(world, ["bravo"])["bravo"]["attached_tweaks"] == [
        BRAVO_ATTACHED[1], {"filename": "gone.deb", "package_id": None, "version": None}]


def test_a_library_file_no_app_uses_is_not_part_of_update(world) -> None:
    deb(world.cfg.tweaks_dir / "orphan.deb", "com.example.orphan", "1.0")
    world.published["com.example.orphan"] = "9.0"

    plans = plan_of(world, ["example", "bravo"])

    assert all(t["filename"] != "orphan.deb" for p in plans.values() for t in p["tweaks"])
    assert "com.example.orphan" not in world.latest_asked, "nor looked up online"


def test_nothing_newer_and_current_is_nothing_to_do(world) -> None:
    plan = plan_of(world, ["example"])["example"]

    assert plan["nothing_to_do"] is True
    assert plan["install"] is False
    assert world.sessions == [], "no phone is asked about an app with nothing to do"


def test_a_change_staged_since_the_last_install_is_an_install(world) -> None:
    world.stage("example", "1.1")  # staged, never installed
    world.store["com.example.app"] = "1.1"

    plan = plan_of(world, ["example"])["example"]

    assert plan["store"]["to"] is None
    assert plan["tweaks"] == []
    assert plan["install"] is True and plan["nothing_to_do"] is False


def test_an_app_never_delivered_is_left_to_build_and_install(world) -> None:
    add_app(world.cfg_path, "delta", {"bundle_id": "com.delta.app", "delivery": "livecontainer", "tweaks": []})
    world.store["com.delta.app"] = "3.0"

    plan = plan_of(world, ["delta"])["delta"]

    assert plan["install"] is False
    assert plan["install_skipped_reason"] == update_plan.NOT_INSTALLED_YET
    assert plan["nothing_to_do"] is False


# --- what the offered Build & Install covers (spec §11.1) -----------------------


def test_a_reinstalled_older_build_is_offered_not_installed(world) -> None:
    """A deliberate Reinstall of an archived build: nothing to compare, and
    the person chose it, so it waits for them to click the offered Build &
    Install."""
    world.deliver("example", origin="reinstall")

    plan = plan_of(world, ["example"])["example"]

    assert plan["install"] is False
    assert plan["install_skipped_reason"] == update_plan.REINSTALLED
    assert plan["manual_install"] is True
    assert plan["nothing_to_do"] is False
    assert world.sessions == [], "no badge: not an update to check readiness for"


def test_a_last_install_the_device_no_longer_has_is_offered_not_installed(world) -> None:
    """`--reconcile` didn't find LiveContainer's copy, which an import and a
    clean-up remove too: not evidence of a change to bring over."""
    world.reconciled_missing(world.deliver("example"))

    plan = plan_of(world, ["example"])["example"]

    assert plan["install"] is False
    assert plan["install_skipped_reason"] == update_plan.NOT_ON_DEVICE
    assert plan["manual_install"] is True


def test_a_real_change_installs_a_reinstalled_app_too(world) -> None:
    world.deliver("example", origin="reinstall")
    world.published["com.example.atweak"] = "1.1"

    plan = plan_of(world, ["example"])["example"]

    assert plan["install"] is True
    assert (plan["install_skipped_reason"], plan["manual_install"]) == (None, False)


def test_the_delivery_facts_carry_the_reasons_origin_and_device(world) -> None:
    from graft_ipa import cli as cli_mod

    world.deliver("example", origin="reinstall")

    (facts,) = cli_mod._delivery_targets(world.cfg)("example").targets

    assert (facts.kind, facts.origin, facts.reconcile_missing, facts.udid) == (
        "stale", "reinstall", False, PHONE)
    assert facts.reasons


# --- the rest of the plan --------------------------------------------------------


def test_a_failed_lookup_never_blocks_the_tweak_and_install_steps(world) -> None:
    world.lookup_error = "iTunes lookup request failed: offline"
    world.published["com.example.atweak"] = "1.1"

    plan = plan_of(world, ["example"])["example"]

    assert plan["store"]["skipped_reason"] == update_plan.LOOKUP_FAILED
    assert [t["to"] for t in plan["tweaks"]] == ["1.1"]
    assert plan["install"] is True


def _payload(world, names: list[str]) -> dict:
    from graft_ipa import cli as cli_mod

    cfg = world.cfg
    plans = update_plan.plan(cfg, names, quick=True, with_affected=False,
                             probe=FullProbe(cfg.state_dir),
                             tweak_records=cli_mod._collect_tweak_records,
                             delivery=cli_mod._delivery_targets(cfg))
    return update_plan.payload(plans, quick=True)


def _offline(world) -> None:
    world.lookup_error = "iTunes lookup request failed: offline"
    world.unreachable |= {"com.example.atweak", "com.example.btweak"}


def test_a_plan_whose_every_lookup_failed_says_the_checks_failed(world) -> None:
    """T2-A1: offline, the plan still says every app has nothing to do; the
    app mustn't take that for an answer."""
    _offline(world)

    payload = _payload(world, ["example", "bravo"])

    assert payload["checks_failed"] is True
    assert all(a["nothing_to_do"] for a in payload["apps"]), "premise: it looks like up to date"


def test_a_plan_that_got_its_answers_hasnt_failed(world) -> None:
    assert _payload(world, ["example", "bravo"])["checks_failed"] is False


@pytest.mark.parametrize("answered", ["store", "canister"])
def test_one_service_answering_is_an_answer(world, answered: str) -> None:
    _offline(world)
    if answered == "store":
        world.lookup_error = None
    else:
        world.unreachable.clear()

    assert _payload(world, ["example", "bravo"])["checks_failed"] is False


def test_not_on_the_store_is_an_answer_too(world) -> None:
    """A store that answered "no such app" was reached."""
    _offline(world)
    world.lookup_error = None
    world.store.clear()

    assert _payload(world, ["example"])["checks_failed"] is False


@pytest.mark.parametrize("why", ["unreachable", "not-sold"])
def test_the_plan_says_whether_the_app_store_could_be_asked(world, why: str) -> None:
    """2.4 F1: `store.lookup_failed`, the App Store's signal of its own. Both
    say "couldn't check the App Store", as before; only a lookup that got no
    answer is a failed one, which the app may keep the last answer over."""
    if why == "unreachable":
        world.lookup_error = "iTunes lookup request failed: offline"
    else:
        world.store.clear()

    store = plan_of(world, ["example"])["example"]["store"]

    assert store == {"from": "1.0", "to": None, "skipped_reason": update_plan.LOOKUP_FAILED,
                     "lookup_failed": why == "unreachable"}


def _store_error(status: int | None = None, reason: str = "http"):
    from graft_ipa import itunes

    return itunes.ITunesRequestError(f"iTunes lookup returned HTTP {status}", reason=reason, status=status)


@pytest.mark.parametrize("error, unreachable", [
    (_store_error(reason="offline"), True),
    (_store_error(500), True), (_store_error(503), True),
    (_store_error(429), True), (_store_error(403), True),
    (_store_error(400), False), (_store_error(404), False),
    (_store_error(410), False), (_store_error(414), False),
    (_store_error(reason="malformed"), False),
    (ITunesError("iTunes result for bundle ids com.example.app is missing results"), False),
], ids=["offline", "500", "503", "429", "403", "400", "404", "410", "414", "malformed", "shape"])
def test_only_no_answer_or_try_later_is_a_store_that_couldnt_be_asked(world, error, unreachable) -> None:
    """2.4 F1: any ITunesError read as unreachable, so a mark kept over a
    request Apple will refuse the same way every time (a URL too long, a bad
    query, a body that isn't the lookup's) would stand for good. Only no
    answer, Apple's rate limit (`itunes.RATE_LIMIT_STATUSES`) and a 5xx
    couldn't be asked now; the rest is an answer, with the same reason."""
    def ask(_bundle_ids, _country):
        raise error

    (answer,) = update_plan.store_versions([world.cfg.get_app("example")], ask=ask).values()

    assert (answer.version, answer.unreachable) == (None, unreachable)
    assert _step(world, "example", answer).skipped_reason == update_plan.LOOKUP_FAILED


@pytest.mark.parametrize("source", ["canister", "app-store"])
def test_a_captive_portal_s_tls_intercept_is_a_source_that_couldnt_be_asked(world, monkeypatch, source) -> None:
    """Why a 200 whose body isn't JSON can be a definite answer: a captive
    portal can't serve its page over HTTPS without a TLS error, which requests
    raises as SSLError. So that must read as "couldn't be asked", never as an
    answer, on both sources. Through each one's real client (`canister._get`,
    `itunes._get_json`) in place of the update tests' stand-in, with
    `requests.get` the portal."""
    import requests

    from graft_ipa import itunes, updates

    if source == "canister":
        monkeypatch.setattr(updates, "canister_offers", real_canister_offers)
    else:
        monkeypatch.setattr(itunes, "lookup_by_bundle_ids", real_store_lookup)
    asked: list[str] = []

    def intercepted(url, *_args, **_kwargs):
        asked.append(url)
        raise requests.exceptions.SSLError(
            "[SSL: CERTIFICATE_VERIFY_FAILED] certificate verify failed: Hostname mismatch")

    monkeypatch.setattr(requests, "get", intercepted)

    plan = plan_of(world, ["example"])["example"]

    host_asked = "api.canister.me" if source == "canister" else "itunes.apple.com"
    assert asked and all(host_asked in url for url in asked), "premise: the real client asked"
    if source == "canister":
        (tweak,) = plan["tweaks"]
        assert (tweak["unchecked"], tweak["lookup_failed"], tweak["lookup_error"]) == (True, True, None)
    else:
        assert plan["store"] == {"from": "1.0", "to": None, "skipped_reason": update_plan.LOOKUP_FAILED,
                                 "lookup_failed": True}


def test_a_store_that_refused_the_request_is_an_answer_in_the_plan(world, monkeypatch) -> None:
    from graft_ipa import itunes

    def refused(_bundle_ids, *, country=None):
        raise _store_error(400)

    monkeypatch.setattr(itunes, "lookup_by_bundle_ids", refused)
    world.unreachable |= {"com.example.atweak"}

    payload = _payload(world, ["example"])

    assert payload["apps"][0]["store"]["lookup_failed"] is False
    assert payload["checks_failed"] is False, "Apple answered"


REPO = "https://repo.example.com"


def _from_the_repo(world, monkeypatch, *, fresh: bool) -> None:
    """Both library tweaks recorded as fetched from `REPO`, whose cached index
    (`updates.repo_offers`) carries them, `fresh` or past `CACHE_MAX_AGE`.
    `updates.statuses` then reads that index alone, and asks canister nothing."""
    from graft_ipa import tweak_sources, updates
    from graft_ipa.tweak_sources import REPO as KIND
    from graft_ipa.tweak_sources import Source, file_sha256
    from graft_ipa.updates import Download, Offer

    cfg = world.cfg
    source = Source(KIND, REPO, REPO)
    offers: dict[str, list[Offer]] = {}
    for filename, package_id, version in (("a-tweak.deb", "com.example.atweak", "1.0"),
                                          ("b-tweak.deb", "com.example.btweak", "2.0")):
        sha = file_sha256(cfg.tweaks_dir / filename)
        tweak_sources.record(cfg.state_dir, cfg.tweaks_dir, filename, source, sha)
        build = Download(f"{REPO}/debs/{filename}", "0" * 64)
        offers[package_id] = [Offer(source, version, (build,), frozenset({sha}), fresh=fresh)]
    monkeypatch.setattr(updates, "repo_offers", lambda _cfg, max_age=updates.CACHE_MAX_AGE: offers)


def test_a_cached_repo_index_is_no_sign_of_being_online(world, monkeypatch) -> None:
    """A tweak its own repo's recently fetched index answered was never asked
    online, so it says nothing about the network."""
    world.lookup_error = "iTunes lookup request failed: offline"
    _from_the_repo(world, monkeypatch, fresh=True)

    payload = _payload(world, ["example", "bravo"])

    assert world.latest_asked == [], "premise: canister wasn't asked"
    assert payload["checks_failed"] is True


def test_a_stale_repo_index_is_no_sign_of_being_offline(world, monkeypatch) -> None:
    """Past `CACHE_MAX_AGE` a repo-sourced tweak is unchecked, and that's the
    index's age, not the network: nothing was asked online. Here nothing else
    is asked either (an app of Apple's own isn't looked up), so nothing
    failed."""
    _from_the_repo(world, monkeypatch, fresh=False)
    add_app(world.cfg_path, "apple", {"bundle_id": "com.apple.example", "delivery": "livecontainer",
                                      "tweaks": ["a-tweak.deb"]})

    payload = _payload(world, ["apple"])

    assert payload["apps"][0]["tweaks"][0]["unchecked"] is True, "premise: the stale index"
    assert world.latest_asked == [] and world.lookups == [], "premise: nothing was asked online"
    assert payload["checks_failed"] is False


def test_a_stale_repo_index_under_a_tweak_canister_answered_for_is_no_failure(world, monkeypatch) -> None:
    """2.3.2 F1: a tweak with no record, whose file only a stale repo index
    lists, is unchecked though canister answered. Counted as canister
    failing, an app of Apple's own using only it read as offline
    (`checks_failed`) on every check, and the app never took its plan."""
    from graft_ipa import tweak_sources, updates
    from graft_ipa.tweak_sources import REPO as KIND
    from graft_ipa.tweak_sources import Source, file_sha256
    from graft_ipa.updates import Download, Offer

    cfg = world.cfg
    (cfg.state_dir / tweak_sources.FILENAME).unlink()  # no record, so canister is asked
    sha = file_sha256(cfg.tweaks_dir / "a-tweak.deb")
    stale = Offer(Source(KIND, REPO, REPO), "1.0", (Download(f"{REPO}/debs/a.deb", "0" * 64),),
                  frozenset({sha}), fresh=False)
    monkeypatch.setattr(updates, "repo_offers",
                        lambda _cfg, max_age=updates.CACHE_MAX_AGE: {"com.example.atweak": [stale]})
    world.published.pop("com.example.atweak")  # canister answers: nothing it lists
    add_app(world.cfg_path, "apple", {"bundle_id": "com.apple.example", "delivery": "livecontainer",
                                      "tweaks": ["a-tweak.deb"]})

    payload = _payload(world, ["apple"])

    (tweak,) = payload["apps"][0]["tweaks"]
    assert world.latest_asked == ["com.example.atweak"], "premise: canister was asked, and answered"
    assert (tweak["unchecked"], tweak["lookup_failed"]) == (True, False), "premise: the stale index"
    assert tweak["stale_index"] is True
    assert payload["checks_failed"] is False


def test_a_tweak_unchecked_by_a_stale_index_says_so(world, monkeypatch) -> None:
    """2.4 F1, the revert's second finding (59501a79): offline, comparing a
    tweak whose repo index had passed 24 h dropped every mark. The plan says
    which tweaks those are (`stale_index`), so the app leaves them out
    rather than tell them by what's missing."""
    _from_the_repo(world, monkeypatch, fresh=False)

    tweaks = plan_of(world, ["bravo"])["bravo"]["tweaks"]

    assert [(t["filename"], t["unchecked"], t["lookup_failed"], t["stale_index"]) for t in tweaks] == [
        ("a-tweak.deb", True, False, True), ("b-tweak.deb", True, False, True)]


def test_each_tweak_says_whether_canister_could_be_asked(world) -> None:
    """2.3.2 F1, half online: the App Store answered and canister didn't.
    `checks_failed` is false, so the app reads which source failed per
    tweak (`lookup_failed`), as per app from the store's skipped reason."""
    world.unreachable.add("com.example.btweak")

    payload = _payload(world, ["bravo"])

    assert payload["checks_failed"] is False
    (tweak,) = payload["apps"][0]["tweaks"]
    assert (tweak["filename"], tweak["unchecked"], tweak["lookup_failed"]) == ("b-tweak.deb", True, True)
    assert payload["apps"][0]["store"]["skipped_reason"] is None


GONE = "canister.me no longer has the repository oldrepo"


def test_a_tweak_canister_answered_unusably_for_says_why_and_hasnt_failed(world) -> None:
    """2.4 F1: a per-package canister.me error (a delisted repository's 404,
    a parse error) read as "couldn't be asked", so its `lookup_failed` stood
    on every check and would have held a mark forever. canister.me answered:
    it's the tweak's own reason (`lookup_error`), and counts as an answer,
    here with the App Store down too."""
    world.lookup_error = "iTunes lookup request failed: offline"
    world.unusable = {"com.example.atweak": GONE, "com.example.btweak": "canister.me answered HTTP 410"}

    payload = _payload(world, ["bravo"])

    tweaks = {t["filename"]: t for t in payload["apps"][0]["tweaks"]}
    assert [(t["unchecked"], t["lookup_failed"], t["stale_index"], t["lookup_error"])
            for t in (tweaks["a-tweak.deb"], tweaks["b-tweak.deb"])] == [
        (True, False, False, GONE), (True, False, False, "canister.me answered HTTP 410")]
    assert payload["apps"][0]["store"]["lookup_failed"] is True, "premise: the App Store didn't answer"
    assert payload["checks_failed"] is False, "canister.me answered"


@pytest.mark.parametrize("why", ["lookup_failed", "stale_index", "lookup_error"])
def test_every_unchecked_tweak_says_exactly_one_why(world, monkeypatch, why: str) -> None:
    """What the app reads to tell a source that couldn't be asked now from
    one that answered: one reason each, never two, never none."""
    if why == "lookup_failed":
        world.unreachable.add("com.example.btweak")
    elif why == "stale_index":
        _from_the_repo(world, monkeypatch, fresh=False)
    else:
        world.unusable["com.example.btweak"] = GONE

    (tweak,) = [t for t in plan_of(world, ["bravo"])["bravo"]["tweaks"] if t["filename"] == "b-tweak.deb"]

    said = {"lookup_failed": tweak["lookup_failed"], "stale_index": tweak["stale_index"],
            "lookup_error": tweak["lookup_error"] is not None}
    assert tweak["unchecked"] and [k for k, v in said.items() if v] == [why]


def test_a_plan_that_asks_nothing_online_hasnt_failed(world) -> None:
    """Apple's own apps aren't looked up, and a tweak with no package id
    isn't either: nothing asked is nothing failed."""
    _offline(world)
    add_app(world.cfg_path, "apple", {"bundle_id": "com.apple.example", "delivery": "livecontainer",
                                      "tweaks": []})

    assert _payload(world, ["apple"])["checks_failed"] is False


def test_a_held_app_still_gets_its_tweaks_and_install(world) -> None:
    set_app_options(world.cfg_path, "example", preferred_version="1.0")
    world.store["com.example.app"] = "2.0"
    world.published["com.example.atweak"] = "1.1"

    plan = plan_of(world, ["example"])["example"]

    assert plan["store"]["skipped_reason"] == "held at 1.0"
    assert plan["install"] is True


def test_a_shared_tweak_names_the_other_app_it_affects(world) -> None:
    world.published["com.example.atweak"] = "1.1"

    plan = plan_of(world, ["example"])["example"]

    assert plan["tweaks"][0]["also_affects"] == ["bravo"]


def test_with_affected_adds_the_other_app_to_the_plan(world) -> None:
    world.published["com.example.atweak"] = "1.1"

    plans = plan_of(world, ["example"], with_affected=True)

    assert list(plans) == ["example", "bravo"]
    assert plans["example"]["tweaks"][0]["also_affects"] == []
    assert plans["bravo"]["install"] is True


def test_a_blocked_app_says_why_and_still_shows_its_update(world) -> None:
    world.store["com.example.app"] = "2.0"
    devices_seen.remember(world.cfg.state_dir, PHONE, name="Example iPhone")  # a listing, once
    world.phones.clear()

    plan = plan_of(world, ["example"])["example"]

    assert plan["blocked_reason"] == "Example iPhone isn't connected. Connect it to install this update."
    assert plan["store"]["to"] == "2.0"
    assert (plan["install"], plan["actionable"], plan["nothing_to_do"]) == (False, False, False)


def test_every_app_is_looked_up_in_one_request_per_store(world, monkeypatch) -> None:
    monkeypatch.setattr(host, "mac_region", lambda: None)

    plan_of(world, ["example", "bravo"])

    assert world.lookups == [(["com.example.app", "com.bravo.app"], "US")]


def test_the_quick_plan_is_likely_and_names_the_phone_from_memory(world) -> None:
    world.store["com.example.app"] = "2.0"
    devices_seen.remember(world.cfg.state_dir, PHONE, name="Example iPhone",
                          livecontainer_bundle_id="com.kdt.livecontainer")

    plan = plan_of(world, ["example"], quick=True)["example"]

    assert plan["readiness"] == "likely"
    assert plan["targets"][0]["device_name"] == "Example iPhone"
    assert plan["targets"][0]["readiness"] == "likely"
    assert world.sessions == [], "no session to the phone"


def test_the_quick_plan_shows_a_remembered_developer_mode_off(world) -> None:
    set_app_options(world.cfg_path, "example", delivery="sideload")
    world.profile(DEVELOPMENT)
    world.store["com.example.app"] = "2.0"
    devices_seen.remember(world.cfg.state_dir, PHONE, name="Example iPhone", developer_mode=False)

    plan = plan_of(world, ["example"], quick=True)["example"]

    assert plan["blocked_reason"] is None
    assert plan["readiness_note"] == "Developer Mode was off on Example iPhone when Graft last checked"


def test_an_unknown_app_is_refused_before_anything_is_asked(world) -> None:
    with pytest.raises(ConfigError):
        plan_of(world, ["nope"])
    assert world.lookups == []


# --- in Terminal -------------------------------------------------------------------


def _plans(world, names):
    from graft_ipa import cli as cli_mod

    cfg = world.cfg
    return update_plan.plan(cfg, names, quick=False, with_affected=False,
                            probe=FullProbe(cfg.state_dir), tweak_records=cli_mod._collect_tweak_records,
                            delivery=cli_mod._delivery_targets(cfg))


def test_the_human_line_says_what_would_change(world) -> None:
    world.store["com.example.app"] = "2.0"
    world.published["com.example.atweak"] = "1.1"

    assert update_plan.describe(_plans(world, ["example"])[0]) == (
        "Example+: App Store 2.0 · A Tweak 1.0 → 1.1 · also used by bravo: it will need an install "
        "afterward · rebuild & install on Example iPhone"
    )


@pytest.mark.parametrize("why", ["held", "intel", "refused"])
def test_a_newer_version_that_wont_be_got_says_why_not_up_to_date(world, monkeypatch, why) -> None:
    world.store["com.example.app"] = "2.0"
    if why == "held":
        set_app_options(world.cfg_path, "example", preferred_version="1.0")
        reason = "held at 1.0"
    elif why == "intel":
        monkeypatch.setattr(host, "apple_silicon_blocker", lambda: host.INTEL_MAC)
        reason = update_plan.NEEDS_APPLE_SILICON
    else:
        update_refusals.remember(world.cfg.state_dir, world.cfg.get_app("example"), "2.0")
        reason = "Your Apple ID doesn't have 2.0; get it in the App Store"

    assert update_plan.describe(_plans(world, ["example"])[0]) == (
        f"Example+: App Store has 2.0 ({reason})")


def test_a_tweak_s_lookup_error_is_said_in_terminal(world) -> None:
    world.unusable["com.example.btweak"] = GONE

    assert update_plan.describe(_plans(world, ["bravo"])[0]) == (
        f"bravo: B Tweak couldn't be checked: {GONE}")


def test_a_tweak_that_couldnt_be_asked_is_said_as_before(world) -> None:
    world.unreachable.add("com.example.btweak")

    assert update_plan.describe(_plans(world, ["bravo"])[0]) == "bravo: B Tweak couldn't be checked"


def test_up_to_date_is_said_only_when_it_is(world) -> None:
    assert update_plan.describe(_plans(world, ["example"])[0]) == "Example+: up to date"


def test_the_apps_vocabulary_matches_the_cli() -> None:
    """`CLIContract.Update`'s literals are the CLI's own words."""
    from graft_ipa import update_readiness, update_run

    text = CONTRACT.read_text()
    pairs = {
        "stepTweaks": update_plan.STEP_TWEAKS, "stepGet": update_plan.STEP_GET,
        "stepBuild": update_plan.STEP_BUILD, "statusStart": update_run.START,
        "statusEnd": update_run.END, "statusSkipped": update_run.SKIPPED,
        "readinessChecked": update_readiness.CHECKED, "readinessLikely": update_readiness.LIKELY,
        "needsAppleSilicon": update_plan.NEEDS_APPLE_SILICON,
        "decryptionNotSetUp": update_plan.DECRYPTION_NOT_SET_UP,
        "notSignedIn": update_plan.NOT_SIGNED_IN,
        "lookupFailed": update_plan.LOOKUP_FAILED,
        "notInstalledYet": update_plan.NOT_INSTALLED_YET,
        "notStarted": update_run.NOT_STARTED,
        "refusedPrefix": update_plan.REFUSED.split("{", 1)[0],
    }
    for name, value in pairs.items():
        assert re.search(rf'static let {name} = "{re.escape(value)}"', text), name


# --- every device the app is on (spec §11.3, option B) ------------------------------


def _on_both(world, *, connected: bool = True) -> None:
    """`example` delivered to the iPad too, with the same build."""
    world.deliver("example", udid=OTHER_PHONE)
    devices_seen.remember(world.cfg.state_dir, OTHER_PHONE, name="Example iPad")
    if connected:
        world.phones[OTHER_PHONE] = FakePhone(name="Example iPad")


def _targets(plan: dict) -> dict[str, dict]:
    return {t["udid"]: t for t in plan["targets"]}


def test_every_device_is_a_target_default_first_then_by_name(world) -> None:
    from graft_ipa.config import set_settings

    _on_both(world)
    world.store["com.example.app"] = "2.0"

    assert [t["udid"] for t in plan_of(world, ["example"])["example"]["targets"]] == [PHONE, OTHER_PHONE]
    set_settings(world.cfg_path, default_device_udid=OTHER_PHONE)
    assert [t["udid"] for t in plan_of(world, ["example"])["example"]["targets"]] == [OTHER_PHONE, PHONE]
    set_settings(world.cfg_path, default_device_udid="")
    assert [t["device_name"] for t in plan_of(world, ["example"])["example"]["targets"]] == [
        "Example iPad", "Example iPhone"], "by name"



def test_the_default_is_first_whatever_case_it_is_typed_in(world) -> None:
    """By name the iPad comes first; the default, typed in lowercase, is still
    the default."""
    from graft_ipa.config import set_settings

    _on_both(world)
    world.store["com.example.app"] = "2.0"
    set_settings(world.cfg_path, default_device_udid=PHONE.lower())

    assert [t["udid"] for t in plan_of(world, ["example"])["example"]["targets"]] == [PHONE, OTHER_PHONE]

def test_a_store_step_installs_on_every_target(world) -> None:
    _on_both(world)
    world.store["com.example.app"] = "2.0"

    targets = _targets(plan_of(world, ["example"])["example"])

    assert targets[PHONE]["install"] is True and targets[OTHER_PHONE]["install"] is True


def test_only_the_device_that_isnt_current_installs(world) -> None:
    """The iPhone has the newest build; the iPad doesn't."""
    _on_both(world)
    world.stage("example", "1.1")
    world.store["com.example.app"] = "1.1"
    world.deliver("example")

    plan = plan_of(world, ["example"])["example"]

    targets = _targets(plan)
    assert (targets[PHONE]["install"], targets[OTHER_PHONE]["install"]) == (False, True)
    assert (plan["install"], plan["actionable"], plan["nothing_to_do"]) == (True, True, False)
    assert targets[PHONE]["waiting"] is None and targets[PHONE]["blocked_reason"] is None


def test_a_target_that_isnt_connected_waits_and_the_other_installs(world) -> None:
    _on_both(world, connected=False)
    world.store["com.example.app"] = "2.0"

    plan = plan_of(world, ["example"])["example"]

    targets = _targets(plan)
    assert targets[PHONE]["install"] is True
    assert targets[OTHER_PHONE]["install"] is False
    assert targets[OTHER_PHONE]["waiting"] == "Example iPad isn't connected. Connect it to install this update."
    assert targets[OTHER_PHONE]["blocked_reason"] is None
    assert (plan["blocked_reason"], plan["actionable"], plan["install"]) == (None, True, True)


def test_waiting_only_work_is_not_actionable(world) -> None:
    """The iPhone is current; only the unplugged iPad has anything to do."""
    _on_both(world, connected=False)
    world.stage("example", "1.1")
    world.store["com.example.app"] = "1.1"
    world.deliver("example")

    plan = plan_of(world, ["example"])["example"]

    assert plan["actionable"] is False
    assert plan["install"] is False
    assert plan["nothing_to_do"] is False, "waiting work is still work"
    assert plan["blocked_reason"] == "Example iPad isn't connected. Connect it to install this update."


def test_a_current_target_that_isnt_connected_isnt_waiting(world) -> None:
    _on_both(world, connected=False)
    world.stage("example", "1.1")
    world.store["com.example.app"] = "1.1"
    world.deliver("example", udid=OTHER_PHONE)

    targets = _targets(plan_of(world, ["example"])["example"])

    assert targets[OTHER_PHONE]["waiting"] is None, "nothing to wait for"
    assert targets[PHONE]["install"] is True


def test_a_blocked_target_doesnt_install_and_the_other_runs(world) -> None:
    _on_both(world)
    world.phones[OTHER_PHONE].installed = ["com.apple.mobilesafari"]
    world.store["com.example.app"] = "2.0"

    plan = plan_of(world, ["example"])["example"]

    targets = _targets(plan)
    assert "LiveContainer" in targets[OTHER_PHONE]["blocked_reason"]
    assert targets[OTHER_PHONE]["install"] is False
    assert targets[PHONE]["install"] is True
    assert (plan["blocked_reason"], plan["actionable"]) == (None, True)


def test_an_app_with_no_target_that_can_run_is_blocked_naming_each(world) -> None:
    _on_both(world)
    world.phones[OTHER_PHONE].installed = ["com.apple.mobilesafari"]
    del world.phones[PHONE]
    world.store["com.example.app"] = "2.0"

    plan = plan_of(world, ["example"])["example"]

    targets = _targets(plan)
    reasons = [targets[PHONE]["waiting"], targets[OTHER_PHONE]["blocked_reason"]]
    assert plan["blocked_reason"] == " ".join(r if r.endswith(".") else r + "." for r in reasons)
    assert ".;" not in plan["blocked_reason"], "the waiting sentence's period, then \"; \""
    assert (plan["install"], plan["actionable"], plan["nothing_to_do"]) == (False, False, False)


def test_a_reinstall_on_one_device_is_offered_there_alone(world) -> None:
    _on_both(world)
    world.deliver("example", udid=OTHER_PHONE, origin="reinstall")

    plan = plan_of(world, ["example"])["example"]

    targets = _targets(plan)
    assert (targets[OTHER_PHONE]["manual_install"], targets[OTHER_PHONE]["install_skipped_reason"]) == (
        True, update_plan.REINSTALLED)
    assert (targets[PHONE]["manual_install"], targets[PHONE]["install"]) == (False, False)
    assert (plan["manual_install"], plan["install_skipped_reason"]) == (True, update_plan.REINSTALLED)
    assert plan["actionable"] is False, "spec §11.1: no badge"
    assert world.sessions == [], "not an update to check readiness for"


def test_a_reinstall_on_one_device_and_a_change_on_the_other(world) -> None:
    _on_both(world)
    world.deliver("example", udid=OTHER_PHONE, origin="reinstall")
    world.stage("example", "1.1")
    world.store["com.example.app"] = "1.1"

    plan = plan_of(world, ["example"])["example"]

    targets = _targets(plan)
    assert targets[PHONE]["install"] is True and targets[OTHER_PHONE]["install"] is False
    assert targets[OTHER_PHONE]["manual_install"] is True
    assert (plan["install"], plan["manual_install"], plan["install_skipped_reason"]) == (True, True, None)
    assert plan["actionable"] is True


def test_a_dropped_device_is_not_a_target(world) -> None:
    from graft_ipa import cli as cli_mod

    _on_both(world)
    cli_mod._drop_update_target(world.cfg, "example", OTHER_PHONE)
    world.store["com.example.app"] = "2.0"

    assert [t["udid"] for t in plan_of(world, ["example"])["example"]["targets"]] == [PHONE]


def test_an_app_dropped_from_every_device_is_out_of_update(world) -> None:
    from graft_ipa import cli as cli_mod

    cli_mod._drop_update_target(world.cfg, "example", PHONE)
    world.store["com.example.app"] = "2.0"

    plan = plan_of(world, ["example"])["example"]

    assert plan["targets"] == []
    assert plan["install_skipped_reason"] == update_plan.DROPPED_EVERYWHERE
    assert (plan["install"], plan["actionable"]) == (False, False)


def test_an_app_delivered_only_without_a_device_says_build_once(world) -> None:
    from graft_ipa.config import set_settings

    add_app(world.cfg_path, "delta", {"bundle_id": "com.delta.app", "delivery": "livecontainer", "tweaks": []})
    world.stage("delta", "1.0")
    world.deliver("delta", udid=None)
    set_settings(world.cfg_path, default_device_udid="")
    world.store["com.delta.app"] = "2.0"

    plan = plan_of(world, ["delta"])["delta"]

    assert plan["install_skipped_reason"] == (
        "Build & Install delta once, so Graft knows which device it's on")
    assert plan["targets"] == [] and plan["actionable"] is False


# --- nothing staged: the devices' own versions (2.4.1 A1) ---------------------------


def _unstage(world, app: str = "example") -> None:
    """Every staged IPA of `app` deleted, as the Cache pane or a clean-up
    deletes one: the delivery log still says what each device has."""
    cfg = world.cfg
    for staged in cfg.cache_dir.glob(f"{cfg.get_app(app).bundle_id}_*.ipa"):
        staged.unlink()


def _delivered_in_the_older_shape(world, app: str, version: str) -> None:
    """A delivery row with only the columns the table began with: no device,
    no origin, no build inputs. Such a row counts as the default device's
    when Graft has seen it (`cli._update_target_ids`)."""
    import contextlib
    import sqlite3

    cfg = world.cfg
    with contextlib.closing(sqlite3.connect(cfg.state_dir / "log.sqlite")) as conn, conn:
        conn.execute(
            "INSERT INTO deliveries (timestamp, app, bundle_id, tweaks, source_version, delivery)"
            " VALUES ('2026-08-04T00:00:00+00:00', ?, ?, '[]', ?, 'livecontainer')",
            (app, cfg.get_app(app).bundle_id, version),
        )


def _delta_on_the_phone(world, shape: str) -> None:
    """`delta`, 1.0 on the phone, its delivery recorded in `shape`."""
    add_app(world.cfg_path, "delta", {"bundle_id": "com.delta.app", "delivery": "livecontainer", "tweaks": []})
    devices_seen.remember(world.cfg.state_dir, PHONE, name="Example iPhone")
    world.stage("delta", "1.0")
    if shape == "recorded":
        world.deliver("delta")
    else:
        _delivered_in_the_older_shape(world, "delta", "1.0")


@pytest.mark.parametrize("shape", ["recorded", "older"])
def test_with_nothing_staged_the_version_the_device_has_is_no_get_and_no_install(world, shape) -> None:
    """The staged IPA was deleted, and the App Store still has the version
    the phone was given: getting it again would download it only to
    reinstall what is there."""
    _delta_on_the_phone(world, shape)
    _unstage(world, "delta")
    world.store["com.delta.app"] = "1.0"

    plan = plan_of(world, ["delta"])["delta"]

    assert [t["udid"] for t in plan["targets"]] == [PHONE]
    assert plan["store"] == {"from": None, "to": None, "skipped_reason": None, "lookup_failed": False}
    assert (plan["install"], plan["actionable"], plan["nothing_to_do"]) == (False, False, True)


@pytest.mark.parametrize("shape", ["recorded", "older"])
def test_with_nothing_staged_a_newer_version_is_still_got_and_installed(world, shape) -> None:
    _delta_on_the_phone(world, shape)
    _unstage(world, "delta")
    world.store["com.delta.app"] = "2.0"

    plan = plan_of(world, ["delta"])["delta"]

    assert plan["store"]["to"] == "2.0" and plan["store"]["skipped_reason"] is None
    assert (plan["install"], plan["actionable"]) == (True, True)


def test_with_nothing_staged_only_the_device_without_that_version_installs(world) -> None:
    """The iPhone was given 2.0, the iPad 1.0, and both IPAs are gone: 2.0
    is got for the iPad alone."""
    _on_both(world)
    world.stage("example", "2.0")
    world.deliver("example")
    _unstage(world)
    world.store["com.example.app"] = "2.0"

    plan = plan_of(world, ["example"])["example"]

    assert plan["store"]["to"] == "2.0" and plan["store"]["skipped_reason"] is None
    targets = _targets(plan)
    assert (targets[PHONE]["install"], targets[OTHER_PHONE]["install"]) == (False, True)


def test_with_nothing_staged_a_tweak_update_still_gets_an_ipa_to_build_from(world) -> None:
    """The phone has the App Store's version, but the tweak update needs a
    build, and a build needs an IPA."""
    _unstage(world)
    world.published["com.example.atweak"] = "1.1"

    plan = plan_of(world, ["example"])["example"]

    assert plan["store"]["to"] == "1.0" and plan["store"]["skipped_reason"] is None
    assert (plan["install"], plan["actionable"]) == (True, True)


def test_with_nothing_staged_a_device_stale_on_its_own_still_gets_an_ipa_to_build_from(world) -> None:
    """The phone has the App Store's version, but its own delivery state
    calls for an install, which is a build, and a build needs an IPA: with
    the get dropped, the build found none (2.4.1 review). Today's delivery
    state says `unknown`, not `stale`, with nothing staged, so the fact is
    stood in for: the plan mustn't rest on that."""
    import dataclasses

    from graft_ipa import cli as cli_mod

    _unstage(world)
    real = cli_mod._delivery_targets(world.cfg)

    def stale(name: str) -> update_plan.AppDeliveries:
        found = real(name)
        return dataclasses.replace(found, targets=[
            dataclasses.replace(f, kind=update_plan.STALE, reasons=["tweaks differ"]) for f in found.targets])

    plan = plan_of(world, ["example"], delivery=stale)["example"]

    (target,) = plan["targets"]
    assert target["kind"] == update_plan.STALE and target["install"] is True, "premise: a build for it"
    assert plan["store"]["to"] == "1.0" and plan["store"]["skipped_reason"] is None


@pytest.mark.parametrize("offered", ["reconcile_missing", "reinstall"])
def test_with_nothing_staged_an_install_only_offered_plans_no_get_and_no_build(world, offered) -> None:
    """A last install the device no longer has, or a Re-install of an older
    build, with the version the App Store has: offered for the person to
    press (spec §11.1), so nothing in the update builds for it, and a get
    would download for nothing."""
    if offered == "reinstall":
        world.deliver("example", origin="reinstall")
    else:
        world.reconciled_missing(world.deliver("example"))
    _unstage(world)

    plan = plan_of(world, ["example"])["example"]

    (target,) = plan["targets"]
    assert (target["kind"], target["install"], target["manual_install"]) == (update_plan.STALE, False, True)
    assert plan["store"]["to"] is None
    assert (plan["install"], plan["actionable"]) == (False, False)


def test_a_quick_plan_waits_per_device_from_memory(world) -> None:
    _on_both(world, connected=False)
    world.store["com.example.app"] = "2.0"

    plan = plan_of(world, ["example"], quick=True)["example"]

    targets = _targets(plan)
    assert targets[OTHER_PHONE]["waiting"] == "Example iPad isn't connected. Connect it to install this update."
    assert targets[PHONE]["readiness"] == "likely"
    assert world.sessions == []


def test_the_human_line_names_each_device(world) -> None:
    _on_both(world, connected=False)
    world.store["com.example.app"] = "2.0"

    assert update_plan.describe(_plans(world, ["example"])[0]) == (
        "Example+: App Store 2.0 · rebuild & install on Example iPhone · "
        "Example iPad isn't connected. Connect it to install this update."
    )


def test_the_human_line_names_a_blocked_device(world) -> None:
    _on_both(world)
    world.phones[OTHER_PHONE].installed = []
    world.store["com.example.app"] = "2.0"

    assert update_plan.describe(_plans(world, ["example"])[0]) == (
        "Example+: App Store 2.0 · rebuild & install on Example iPhone · blocked on Example iPad: "
        "Example iPad listed no apps: unlock it and keep it on the home screen"
    )


# --- 2.3.1 A1: a tweak update whose source isn't verified ------------------------

INSECURE = REPO_URL.replace("https://", "http://")


def test_an_unverified_tweak_is_shown_and_waits_for_the_person(world) -> None:
    """Shown, with where it comes from and why it isn't verified, and not
    counted: alone it's nothing to do, so Update All and `--all` leave it."""
    world.published["com.example.btweak"] = "2.1"
    world.serve_insecure("com.example.btweak")

    plan = plan_of(world, ["bravo"])["bravo"]

    (tweak,) = plan["tweaks"]
    assert (tweak["to"], tweak["source"], tweak["verified"], tweak["confirmed"]) == \
        ("2.1", INSECURE, False, False)
    assert tweak["unverified_reason"] == f"{INSECURE} doesn't use HTTPS"
    assert plan["needs_confirmation"] is True
    assert (plan["nothing_to_do"], plan["actionable"], plan["install"]) == (True, False, False)
    assert [t["install"] for t in plan["targets"]] == [False]


def test_the_person_s_ok_plans_it(world) -> None:
    world.published["com.example.btweak"] = "2.1"
    world.serve_insecure("com.example.btweak")

    keys = confirm_keys(world, ["bravo"])

    plan = plan_of(world, ["bravo"], trusted=keys)["bravo"]

    (tweak,) = plan["tweaks"]
    assert (tweak["verified"], tweak["confirmed"], tweak["trust_changed"]) == (False, True, False)
    assert tweak["confirm_key"] == keys["b-tweak.deb"]
    assert tweak["confirm_key"].startswith("b-tweak.deb@") and len(tweak["confirm_key"]) == len("b-tweak.deb@") + 64
    assert (plan["needs_confirmation"], plan["actionable"], plan["install"]) == (False, True, True)


def test_an_ok_counts_only_for_what_was_confirmed(world) -> None:
    """Re-verify #2: the person said yes to 2.1 from this source. A plan made
    after it moved on (another version, another build, another source) isn't
    confirmed by that yes, and says so (`trust_changed`)."""
    world.published["com.example.btweak"] = "2.1"
    world.serve_insecure("com.example.btweak")
    keys = confirm_keys(world, ["bravo"])
    world.published["com.example.btweak"] = "9.9"

    plan = plan_of(world, ["bravo"], trusted=keys)["bravo"]

    (tweak,) = plan["tweaks"]
    assert (tweak["to"], tweak["confirmed"], tweak["trust_changed"]) == ("9.9", False, True)
    assert tweak["confirm_key"] != keys["b-tweak.deb"]
    assert (plan["needs_confirmation"], plan["actionable"]) == (True, False)


def test_another_tweak_s_ok_doesn_t_count(world) -> None:
    world.published["com.example.btweak"] = "2.1"
    world.serve_insecure("com.example.btweak")

    plan = plan_of(world, ["bravo"], trusted={"a-tweak.deb": "a-tweak.deb@" + "0" * 64})["bravo"]

    assert plan["needs_confirmation"] is True and plan["actionable"] is False


def test_with_affected_doesn_t_reach_through_an_unconfirmed_tweak(world) -> None:
    world.published["com.example.atweak"] = "1.1"
    world.serve_insecure("com.example.atweak")

    plans = plan_of(world, ["example"], with_affected=True)

    assert list(plans) == ["example"]


def test_the_terminal_line_says_what_needs_the_person_s_ok(world) -> None:
    from graft_ipa import cli as cli_mod

    world.published["com.example.btweak"] = "2.1"
    world.serve_insecure("com.example.btweak")
    cfg = world.cfg
    (plan,) = update_plan.plan(cfg, ["bravo"], quick=False, with_affected=False,
                               probe=FullProbe(cfg.state_dir),
                               tweak_records=cli_mod._collect_tweak_records,
                               delivery=cli_mod._delivery_targets(cfg))

    (change,) = plan.tweaks
    assert update_plan.describe(plan) == (
        f"bravo: B Tweak 2.0 → 2.1 needs your OK ({INSECURE} doesn't use HTTPS): "
        f"--trust-tweak {change.confirm_key}"
    )


# --- every target's local facts, for the app's offline merge ----------------------


def test_every_target_says_its_delivery_state_and_whether_its_device_is_connected(world) -> None:
    """Readiness (`install`, `waiting`) is worked out only for a target with
    work, and an App Store update gives every target work, so those two say
    as much about the network as about the device. `kind` and `connected`
    are the device's alone, for every target: what the app compares to tell
    an offline plan's local change (`AppUpdatesStore.merged`)."""
    devices_seen.remember(world.cfg.state_dir, OTHER_PHONE, name="Example iPad")
    world.deliver("example", udid=OTHER_PHONE)  # the iPad isn't plugged in

    targets = {t["udid"]: t for t in plan_of(world, ["example"])["example"]["targets"]}

    assert (targets[PHONE]["kind"], targets[PHONE]["connected"]) == ("current", True)
    assert (targets[OTHER_PHONE]["kind"], targets[OTHER_PHONE]["connected"]) == ("current", False)
    assert targets[OTHER_PHONE]["waiting"] is None, "premise: no work, so no readiness was asked"


def test_a_target_whose_build_changed_since_says_stale(world) -> None:
    world.stage("example", "2.0")

    (target,) = plan_of(world, ["example"])["example"]["targets"]

    assert (target["kind"], target["connected"]) == ("stale", True)


# --- a source that lists no checksum (2.3.2 S2) --------------------------------------


def _change(*sha256s: str | None, to: str | None = "1.1") -> update_plan.TweakChange:
    from graft_ipa import tweak_sources, updates

    source = tweak_sources.Source(tweak_sources.REPO, REPO_URL, REPO_URL)
    builds = tuple(updates.Download(f"{REPO_URL}/debs/a-{i}.deb", sha) for i, sha in enumerate(sha256s))
    available = updates.Availability("1.1", source, builds)
    status = updates.TweakStatus("a-tweak.deb", "com.example.atweak", "1.0", available)
    return update_plan.TweakChange("a-tweak.deb", "A Tweak", "1.0", to, False, status)


def test_an_update_whose_source_lists_no_checksum_says_so() -> None:
    """Confirmed or not, its yes binds only the URL: the plan says there's no
    checksum, for the app's confirmation to show."""
    assert _change(None).checksum is False
    assert _change("a" * 64).checksum is True
    assert _change(None, "a" * 64).checksum is True, "one build it can check is a checksum"
    assert _change(None, to=None).checksum is None, "nothing to download"
