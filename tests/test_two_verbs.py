"""Two verbs in one command are refused, naming each, unless the pair is one
Graft runs together (`cli._VERB_PAIRS`).

`main` runs the first verb selected in `_VERBS`, and every later one used to
be dropped without a word: `--add-app-manual … --provide-ipa <path>` added
the app, exited 0 and never looked at the file."""

from __future__ import annotations

import inspect
import re
from pathlib import Path

import pytest
from typer.testing import CliRunner

from graft_ipa import cli as cli_mod
from graft_ipa.cli import _VERBS, _Needs, _TwoVerbsGate, _Verb
from tests.conftest import REPO_ROOT

VERB_FLAGS = {v.flag for v in _VERBS if isinstance(v, _Verb)}


def _invoke(args: list[str]):
    return CliRunner().invoke(cli_mod.app, args)


def _words(result) -> str:
    return " ".join(result.output.split())


def _opts_selecting(*verbs: _Verb) -> dict:
    opts = dict.fromkeys(inspect.signature(cli_mod.main).parameters)
    for verb in verbs:
        opts[verb.param] = True
    return opts


@pytest.mark.parametrize("argv", [
    ["--json", "--version", "--list"],
    ["--json", "--add-app", "https://apps.apple.com/app/id100000001", "--provide-ipa", "Example.ipa"],
    ["--json", "--appstore-get", "--app", "example", "--attach-tweak", "example.deb"],
    ["--json", "--cached-ipa", "example", "--prune-builds", "--keep", "3"],
    ["--json", "--settings", "--clear-portal"],
    ["--json", "--list", "--tweaks", "--repos"],
], ids=lambda argv: "+".join(a for a in argv if a in VERB_FLAGS))
def test_two_verbs_are_refused_naming_each_and_nothing_runs(
    temp_config_env: Path, argv: list[str]
) -> None:
    before = temp_config_env.read_bytes()

    result = _invoke(argv)

    assert result.exit_code == 2, result.output
    words = _words(result)
    assert "can't run in one command" in words
    for flag in (a for a in argv if a in VERB_FLAGS):
        assert flag in words, flag
    assert '"type"' not in result.stdout, "a verb ran"
    assert temp_config_env.read_bytes() == before


def test_the_refusal_comes_before_the_config_is_read(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path / "cfg"))
    broken = tmp_path / "cfg" / "graft" / "config.yaml"
    broken.parent.mkdir(parents=True)
    broken.write_text("this: is: not: valid: yaml:\n")

    result = _invoke(["--list", "--tweaks"])

    assert result.exit_code == 2, result.output
    assert "failed to parse" not in result.output
    assert "--list and --tweaks can't run in one command" in _words(result)


def test_the_gate_is_first_and_needs_nothing() -> None:
    gate = _VERBS[0]
    assert isinstance(gate, _TwoVerbsGate)
    assert gate.needs is _Needs.NOTHING
    assert gate.migrates is False


def test_one_verb_is_never_refused_by_it() -> None:
    gate = _TwoVerbsGate()
    for verb in (v for v in _VERBS if isinstance(v, _Verb)):
        assert not gate.selected(_opts_selecting(verb)), verb.flag


def test_a_pair_in_the_table_is_let_through(
    temp_config_env: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(cli_mod, "_VERB_PAIRS", frozenset({("--version", "--list")}))

    result = _invoke(["--version", "--list"])

    assert result.exit_code == 0, result.output
    assert result.stdout.startswith("graft ")


def test_each_pair_is_named_in_the_order_the_dispatch_reads_them() -> None:
    order = [v.flag for v in _VERBS if isinstance(v, _Verb)]
    for first, second in cli_mod._VERB_PAIRS:
        assert order.index(first) < order.index(second), (first, second)


#: Where a person or an agent copies a command from. A `# comment` after a
#: command is prose, and is left out.
DOCS = [
    REPO_ROOT / "README.md",
    REPO_ROOT / "AGENTS.md",
    *sorted((REPO_ROOT / "docs").glob("*.md")),
    *sorted((REPO_ROOT / "docs" / "wiki").glob("*.md")),
]


def test_no_documented_command_passes_two_verbs() -> None:
    offenders = []
    for doc in DOCS:
        for n, line in enumerate(doc.read_text().splitlines(), 1):
            for command in re.findall(r"\bgraft\b[^`|;&#\n]*", line):
                verbs = [f for f in re.findall(r"(?<![\w-])--[a-z0-9-]+", command) if f in VERB_FLAGS]
                if len(set(verbs)) > 1 and tuple(verbs) not in cli_mod._VERB_PAIRS:
                    offenders.append(f"{doc.relative_to(REPO_ROOT)}:{n}: {command.strip()}")
    assert offenders == []


def test_add_app_manual_with_provide_ipa_is_the_one_pair() -> None:
    assert cli_mod._VERB_PAIRS == {("--add-app-manual", "--provide-ipa")}
