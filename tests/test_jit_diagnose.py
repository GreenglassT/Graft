"""Open with JIT's failure table (spec §8, as the 2026-11-29 phone tests
changed it): data, matched by source, E96 read as a held app, and words that
name no app but LiveContainer."""

from __future__ import annotations

import re
from pathlib import Path

import pytest

from graft_ipa import errors
from graft_ipa.jit import diagnose

FACTS = {"app": "Example", "device": "Example iPhone", "udid": "0000XXXX-XXXXXXXXXXXXJIT1",
         "name": "example", "version": "17.2", "reason": "why", "size": "128 MB",
         "wait": "5 minutes", "command": "7", "hint": "unlock it"}


def test_exit_23_is_jit_s_and_a_device_s_code() -> None:
    assert errors.EXIT_JIT == 23
    assert errors.EXIT_CODES[23].startswith("JitError")
    assert 23 in errors._DEVICE_EXIT_CODES
    assert diagnose.JitError("x").exit_code == 23


def test_e96_is_the_held_app() -> None:
    said = "E96: tried to attach to process already being debugged"
    found = diagnose.match(diagnose.ATTACH, said)
    assert found is not None and found.key == "already-debugged"
    message, hint = diagnose.describe(found, **FACTS)
    assert message == "Example is still held by an earlier debugging session"
    assert hint.startswith("Close Example in the App Switcher and open it again, then try again.")


def test_a_livecontainer_session_takes_the_livecontainer_variant() -> None:
    assert diagnose.for_route("already-debugged", livecontainer=True) == "lc-already-debugged"
    assert diagnose.for_route("no-get-task-allow", livecontainer=True) == "lc-no-get-task-allow"
    assert diagnose.for_route("attach-failed", livecontainer=True) == "attach-failed"
    assert diagnose.for_route("already-debugged", livecontainer=False) == "already-debugged"
    _, hint = diagnose.describe(diagnose.rule("lc-already-debugged"), **FACTS)
    assert "Close LiveContainer in the App Switcher" in hint


@pytest.mark.parametrize("source, said, key", [
    (diagnose.TUNNEL, "PasswordRequiredError: the device is locked", "not-paired"),
    (diagnose.TUNNEL, "UserspaceTunnelUnavailableError: no tunnel", "tunnel-failed"),
    (diagnose.DDI, "TSSError: Apple's signing server (TSS) refused the request: 94", "ddi-tss-refused"),
    (diagnose.DDI, "NoSuchBuildIdentityError: no identity for board 0x0c", "ddi-no-identity"),
    (diagnose.LAUNCH, "LaunchingApplicationError: Unable to launch com.example.app because the "
                      "device was not, or could not be, unlocked", "launch-locked"),
])
def test_each_source_s_patterns(source: str, said: str, key: str) -> None:
    found = diagnose.match(source, said)
    assert found is not None and found.key == key


def test_a_pattern_is_read_only_for_its_own_source() -> None:
    assert diagnose.match(diagnose.LAUNCH, "E96: already being debugged") is None


def test_an_unknown_attach_refusal_is_the_catch_all_with_its_reason() -> None:
    assert diagnose.match(diagnose.ATTACH, "E01: something new") is None
    e = diagnose.error("attach-failed", **{**FACTS, "reason": "E01: something new"})
    assert (e.message, e.failure) == ("Graft couldn't attach to Example: E01: something new",
                                      "attach-failed")


def test_an_error_carries_its_key_and_terminal_s_hint() -> None:
    e = diagnose.error("app-not-installed", **FACTS)
    assert e.failure == "app-not-installed"
    assert e.hint == "Build & Install it first, then try again."
    assert e.cli_hint == ("Build and install it first (`graft example --device "
                          "0000XXXX-XXXXXXXXXXXXJIT1`), then try again.")


def test_livecontainer_s_debugging_refusal_names_the_button_by_where_it_is() -> None:
    # The device page's LiveContainer button reads Set up LiveContainer… or
    # Update LiveContainer… there, by account and release: the hint names
    # its place, not a label; Terminal's keeps the command.
    e = diagnose.error("lc-no-get-task-allow", **FACTS)
    assert e.hint == ("Install LiveContainer again with the LiveContainer button on Example iPhone's page, "
                      "then try again.")
    assert e.cli_hint == ("Install LiveContainer again with `graft --lc-install --device "
                          "0000XXXX-XXXXXXXXXXXXJIT1`, then try again.")
    _, hint = diagnose.describe(diagnose.rule("lc-no-get-task-allow"))
    assert hint == ("Install LiveContainer again with the LiveContainer button on the iPhone or iPad's page, "
                    "then try again.")


def test_a_missing_app_or_device_fact_reads_plainly() -> None:
    message, _ = diagnose.describe(diagnose.rule("needs-usb"))
    assert message == "Open with JIT needs the iPhone or iPad connected with a USB cable"


def test_a_warning_is_one_line() -> None:
    assert diagnose.warning("app-script", **FACTS) == (
        "Example asked Graft to run a script of its own; Graft doesn't run app scripts. "
        "JIT may not work for it from Graft.")


def test_a_repeated_warning_s_count_reads_in_its_sentence() -> None:
    assert diagnose.warning("app-script", **FACTS, times=" 4 times in all") == (
        "Example asked Graft to run a script of its own 4 times in all; Graft doesn't run app "
        "scripts. JIT may not work for it from Graft.")
    assert diagnose.warning("unknown-command", **FACTS, times=" 3 times in all") == (
        "Example asked for something Graft doesn't know 3 times in all (command 7). "
        "Graft let it carry on. JIT may not work for it from Graft.")


@pytest.mark.parametrize("key, message", [
    ("needs-usb", "Open with JIT needs {device} connected with a USB cable"),
    ("link-dropped", "The connection to {device} dropped while Graft was opening {app} with JIT"),
    ("ddi-tss-unreachable", "Graft couldn't reach Apple to approve the developer disk image for {device}"),
    ("lc-no-process", "{app} didn't start in LiveContainer within 2 minutes"),
    ("wait-cap", "{app} didn't ask for JIT within {wait}"),
    ("wait-cap-answered", "Graft answered {app}'s request for JIT, then stopped waiting after {wait}"),
])
def test_the_wording_is_pinned(key: str, message: str) -> None:
    assert diagnose.rule(key).message == message


#: The proper nouns a rule may use. Anything else capitalized mid-sentence
#: would be a product's name, which the table must take from its facts.
ALLOWED = {
    "Graft", "LiveContainer", "Apple", "GitHub", "Mac", "USB", "JIT", "iOS", "MB",
    "Settings", "General", "Software", "Update", "VPN", "Device", "Management",
    "Home", "Screen", "App", "Switcher", "Build", "Install", "Edit", "Set", "Up",
    "Multitask", "Yes", "Stop", "Ctrl-C", "Sideload",
}


def _proper_nouns(text: str) -> set[str]:
    """Capitalized words that don't start a sentence or a bracket."""
    found: set[str] = set()
    for sentence in re.split(r"(?<=[.?!;:])\s+|[()]", text):
        for word in sentence.split()[1:]:
            word = re.sub(r"'s$", "", word.strip(",.;:`'\"…"))
            if word[:1].isupper():
                found.add(word)
    return found


def test_no_rule_names_an_app_but_livecontainer() -> None:
    for r in diagnose.RULES:
        for text in (r.message, r.hint, r.cli_hint or ""):
            unknown = _proper_nouns(text) - ALLOWED
            assert not unknown, f"{r.key}: {unknown}"


def test_every_key_is_matched_or_raised_somewhere() -> None:
    """A rule nothing raises is wording nobody sees (spec §8)."""
    jit = Path(diagnose.__file__).parent
    source = "\n".join(p.read_text() for p in jit.glob("*.py") if p.name != "diagnose.py")
    keys = {r.key for r in diagnose.RULES}
    for r in diagnose.RULES:
        reached = r.pattern is not None or f'"{r.key}"' in source
        # `for_route` reaches an `lc-` rule through its base key.
        reached = reached or (r.key.startswith("lc-") and r.key[3:] in keys and "for_route" in source)
        assert reached, f"nothing raises or matches {r.key!r}"


def test_the_two_untested_hints_are_the_ones_the_app_strips() -> None:
    """The app drops a warning ending in these two hints from a run's ending
    line (`JITStore`), so the CLI's words and the contract's are one."""
    from tests.test_appstore_contract_pins import _swift_enum

    jit = _swift_enum("JIT")
    by_key = {r.key: r for r in diagnose.RULES}
    assert by_key["universal-untested"].hint == jit["universalUntestedHint"]
    assert by_key["ios-untested"].hint == jit["iosUntestedHint"]
    assert jit["universalUntestedHint"] == "Graft attempts it anyway and reports the result."
