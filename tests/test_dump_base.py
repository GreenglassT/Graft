"""What every part of a dump shares: reading a backend's output as it arrives,
and saying what the dump did, on the terminal or as events."""

from __future__ import annotations

import io
import json
from pathlib import Path

from rich.console import Console

from graft_ipa.dump.base import Narration, run_streaming
from graft_ipa.json_output import JsonEmitter


class TestStreaming:
    """The backend's own output, as it arrives.

    Streamed rather than captured because a dump takes a minute or more and the
    only question while it runs is "progressing or stuck", which
    `capture_output=True` can answer only after it has finished.
    """

    def test_lines_reach_the_caller_as_they_arrive(self, tmp_path: Path):
        """Against a real subprocess, not a stub: the point of this function is
        the plumbing to a live process, which a stub would not exercise."""
        seen: list[str] = []
        code, combined = run_streaming(
            ["/bin/sh", "-c", "echo one; echo two; echo three"], on_line=seen.append,
        )
        assert code == 0
        assert seen == ["one", "two", "three"]
        assert "two" in combined

    def test_stderr_is_interleaved_not_lost(self, tmp_path: Path):
        """Both tools narrate on stderr and report on stdout. Kept separate,
        the transcript reads out of order; dropped, the narration disappears."""
        seen: list[str] = []
        run_streaming(["/bin/sh", "-c", "echo to-stdout; echo to-stderr 1>&2"], on_line=seen.append)
        assert "to-stdout" in seen and "to-stderr" in seen

    def test_the_exit_code_is_reported(self, tmp_path: Path):
        code, _ = run_streaming(["/bin/sh", "-c", "exit 3"])
        assert code == 3

    def test_no_sink_is_fine(self, tmp_path: Path):
        """Quiet runs pass no `on_line`; the output is still collected for the
        failure diagnosis, which reads the tail of it."""
        code, combined = run_streaming(["/bin/sh", "-c", "echo hi"])
        assert code == 0 and "hi" in combined


def _events(out: io.StringIO) -> list[dict]:
    return [json.loads(line) for line in out.getvalue().splitlines()]


class TestNarration:
    def test_a_decision_is_always_said_as_graft_s_own_log_line(self):
        """`source: graft` is how the app tells the CLI's own few lines from the
        tools' hundreds (`CLIContract.selfLogSource`)."""
        out = io.StringIO()
        Narration(emitter=JsonEmitter(stream=out)).decided("switching")
        assert _events(out) == [{"type": "log", "source": "graft", "line": "switching"}]

    def test_a_tool_s_lines_only_under_verbose(self):
        out = io.StringIO()
        Narration(emitter=JsonEmitter(stream=out)).tool_line("bagbak", "quiet")
        Narration(emitter=JsonEmitter(stream=out), verbose=True).tool_line("bagbak", "loud")
        assert _events(out) == [{"type": "log", "source": "bagbak", "line": "loud"}]

    def test_the_terminal_gets_the_same_without_markup_surprises(self):
        """A tool's line can hold `[...]`, which Rich would read as markup."""
        buf = io.StringIO()
        talk = Narration(console=Console(file=buf, width=200), verbose=True)
        talk.tool_line("bagbak", "[Error: Timeout was reached]")
        talk.decided("trying [bagbak]")
        talk.say("plain")
        text = buf.getvalue()
        assert "[Error: Timeout was reached]" in text and "trying [bagbak]" in text
        assert "plain" in text

    def test_say_is_for_the_terminal_only(self):
        out = io.StringIO()
        Narration(emitter=JsonEmitter(stream=out), console=Console(file=io.StringIO())).say("hi")
        assert out.getvalue() == ""

    def test_warnings_go_where_the_caller_says(self):
        said: list[str] = []
        Narration(warn=said.append).warn("careful")
        assert said == ["careful"]
