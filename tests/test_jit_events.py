"""Open with JIT's events are registered (spec §4.1): the app decodes nine,
and two are Terminal's and agents' alone. The partition against Swift is
tests/test_cli_event_contract.py's."""

from __future__ import annotations

import re
from pathlib import Path

from graft_ipa.json_output import CLI_ONLY_EVENTS, EVENT_TYPES

JIT_EVENTS = {"jit-check", "jit-step", "jit-attached", "jit-waiting", "jit-request", "jit-region",
              "jit-stopping", "jit-end", "jit-prepared", "jit-ddi-removed", "jit-plan"}


def test_every_jit_event_is_registered() -> None:
    assert JIT_EVENTS <= EVENT_TYPES


def test_the_prepare_and_the_dry_run_are_cli_only_and_argued() -> None:
    assert {"jit-prepared", "jit-plan"} <= set(CLI_ONLY_EVENTS)
    assert all(CLI_ONLY_EVENTS[e].strip() for e in ("jit-prepared", "jit-plan"))
    assert not ({"jit-check", "jit-end"} & set(CLI_ONLY_EVENTS))


CONTRACT = Path(__file__).resolve().parent.parent / "Graft" / "Graft" / "Models" / "CLIContract.swift"


def test_the_words_the_app_branches_on_are_words_the_cli_says() -> None:
    """`CLIContract.JIT`, read from the Swift source, against the CLI's own
    source: each value is a string literal in `graft_ipa/jit/`, so a word
    renamed on either side fails here (no hand-written list in between)."""
    body = CONTRACT.read_text().split("enum JIT {", 1)[1].split("\n    }", 1)[0]
    words = set(re.findall(r'static let \w+ = "([^"]+)"', body))
    jit = Path(__file__).resolve().parent.parent / "graft_ipa" / "jit"
    source = "\n".join(p.read_text() for p in jit.glob("*.py"))
    assert words, "found no words in CLIContract.JIT"
    missing = sorted(w for w in words if f'"{w}"' not in source)
    assert not missing, f"the app branches on words the CLI never writes: {missing}"
