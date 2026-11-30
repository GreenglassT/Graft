"""What every part of a dump shares: reading a backend's output as it arrives,
and saying what the dump did, on the terminal or as events."""

from __future__ import annotations

import io
import json
import os
import signal
import time
from pathlib import Path

import pytest
from rich.console import Console

from graft_ipa.dump.base import Narration, Stalled, run_streaming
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


def _alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def _goes_quiet(tmp_path: Path) -> tuple[list[str], Path]:
    """A backend that says one line and then nothing, its pid in `pid`: the
    shell `exec`s the sleep, so the pid is the process left waiting."""
    pid = tmp_path / "pid"
    return ["/bin/sh", "-c", f"echo $$ > '{pid}'; echo started; exec sleep 20"], pid


class TestStall:
    """A backend that prints nothing for too long is ended as stalled
    (`base.Stalled`), and its process with it, as a Stop would end it.

    dump.py, for one, waits for a message from the device that may never
    come, and before this the dump waited with it, holding the device's
    lock, until someone force-quit the app."""

    def test_a_backend_silent_too_long_is_ended(self, tmp_path: Path):
        cmd, pid = _goes_quiet(tmp_path)
        started = time.monotonic()

        with pytest.raises(Stalled) as e:
            run_streaming(cmd, stall_seconds=0.5)

        assert time.monotonic() - started < 10
        assert "started" in e.value.output, "what it said before it went quiet is kept"
        assert e.value.seconds == 0.5
        assert not _alive(int(pid.read_text())), "the stalled process must be ended, not left behind"

    def test_output_keeps_a_slow_run_going(self):
        """It's silence that ends a run, not its length."""
        seen: list[str] = []
        code, _ = run_streaming(
            ["/bin/sh", "-c", "for i in 1 2 3 4 5 6; do echo $i; sleep 0.25; done"],
            on_line=seen.append, stall_seconds=0.8,
        )
        assert code == 0 and seen == ["1", "2", "3", "4", "5", "6"]

    def test_the_limit_is_the_module_s_constant_unless_given(self, tmp_path: Path, monkeypatch):
        """`STALL_SECONDS`, read as each run starts, so it can be changed."""
        from graft_ipa.dump import base

        assert base.STALL_SECONDS == 10 * 60
        monkeypatch.setattr(base, "STALL_SECONDS", 0.5)
        cmd, _ = _goes_quiet(tmp_path)

        with pytest.raises(Stalled) as e:
            run_streaming(cmd)

        assert e.value.seconds == 0.5

    def test_a_failed_read_ends_the_run_with_its_error(self, tmp_path: Path, monkeypatch):
        """The output is read on a thread of its own, and what reading raises
        is raised to the caller, the process ended, as when it was read here."""
        import subprocess

        from graft_ipa.dump import base

        real = subprocess.Popen

        class BreaksAfterOneLine:
            def __init__(self, stream):
                self.stream = stream

            def __iter__(self):
                yield self.stream.readline()
                raise OSError("the pipe broke")

        def popen(*a, **k):
            proc = real(*a, **k)
            proc.stdout = BreaksAfterOneLine(proc.stdout)
            return proc

        monkeypatch.setattr(base.subprocess, "Popen", popen)
        cmd, pid = _goes_quiet(tmp_path)

        with pytest.raises(OSError, match="the pipe broke"):
            run_streaming(cmd, stall_seconds=30)

        assert not _alive(int(pid.read_text()))

    def test_a_stop_still_ends_a_run_that_is_waiting(self, tmp_path: Path):
        """A Stop is a signal whose handler raises (`Stopped`, on SIGTERM).
        The wait must still give way to it, at once, and the process still go."""

        class StopArrived(Exception):
            pass

        def stop(_signum, _frame):
            raise StopArrived

        cmd, pid = _goes_quiet(tmp_path)
        before = signal.signal(signal.SIGALRM, stop)
        started = time.monotonic()
        try:
            signal.setitimer(signal.ITIMER_REAL, 0.5)
            with pytest.raises(StopArrived):
                run_streaming(cmd, stall_seconds=30)
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)
            signal.signal(signal.SIGALRM, before)

        assert time.monotonic() - started < 10
        assert not _alive(int(pid.read_text()))


class TestQuietAfter:
    """`quiet_after`: the line after which a run may say nothing to its end.
    dump.py says `Generating "…"`, then zips the app on this Mac without a
    word, for minutes with a large app; that zip can't hang on the device."""

    def test_after_that_line_silence_past_the_limit_doesn_t_end_the_run(self):
        seen: list[str] = []
        code, _ = run_streaming(
            ["/bin/sh", "-c", "echo working; echo zipping; sleep 1.5; echo done"],
            on_line=seen.append, stall_seconds=0.3, quiet_after=lambda line: line == "zipping",
        )
        assert code == 0 and seen == ["working", "zipping", "done"]

    def test_before_that_line_a_stall_still_ends_the_run(self, tmp_path: Path):
        cmd, pid = _goes_quiet(tmp_path)

        with pytest.raises(Stalled):
            run_streaming(cmd, stall_seconds=0.5, quiet_after=lambda line: line == "zipping")

        assert not _alive(int(pid.read_text()))

    def test_a_stop_still_ends_a_run_quiet_after_that_line(self, tmp_path: Path):
        """The watch off, the wait must still give way to a Stop, past the
        limit that would have ended it, and the process still go."""

        class StopArrived(Exception):
            pass

        def stop(_signum, _frame):
            raise StopArrived

        pid = tmp_path / "pid"
        cmd = ["/bin/sh", "-c", f"echo $$ > '{pid}'; echo zipping; exec sleep 20"]
        before = signal.signal(signal.SIGALRM, stop)
        started = time.monotonic()
        try:
            signal.setitimer(signal.ITIMER_REAL, 1.5)
            with pytest.raises(StopArrived):
                run_streaming(cmd, stall_seconds=0.3, quiet_after=lambda line: line == "zipping")
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)
            signal.signal(signal.SIGALRM, before)

        assert time.monotonic() - started < 10
        assert not _alive(int(pid.read_text()))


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
