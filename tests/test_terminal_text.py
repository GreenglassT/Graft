"""Text Graft didn't write, on its way to Terminal (`terminal_text`): escape
sequences and control characters removed, the line breaks and tabs a message
is laid out with kept. `_fatal`, `_warn` and `_say_plain` print through it;
the JSON events keep the text as it was, escaped by JSON."""

from __future__ import annotations

import json

import pytest

from graft_ipa import appstore_search
from graft_ipa.cli import _fatal, _say_plain, _warn, escape
from graft_ipa.errors import IPAValidationError
from graft_ipa.json_output import JsonEmitter
from graft_ipa.terminal_text import terminal_safe

#: What a zip member's name, a subprocess's stderr or an IPA's name could
#: carry: a window title (OSC, ended by BEL and by ST), a screen clear (CSI,
#: and the one-byte C1 CSI), a DCS string, a carriage return that would
#: overwrite the line, and DEL.
HOSTILE = "a\x1b]0;title\x07b\x1b]0;t2\x1b\\c\x1b[2Jd\x9b2Je\x1bPdcs\x1b\\f\rg\x7fh"
INERT = "ab" + "c" + "d" + "2Je" + "f" + "g" + "h"
CONTROLS = "\x1b\x07\x9b\r\x7f"


def test_escape_sequences_and_controls_go_and_layout_stays() -> None:
    assert terminal_safe(HOSTILE) == INERT
    assert terminal_safe("line one\n\tline two") == "line one\n\tline two"
    assert terminal_safe("Settings › App Store … ✓") == "Settings › App Store … ✓"  # noqa: RUF001


def test_search_s_printable_still_drops_line_breaks_too() -> None:
    """One escape-sequence rule for both: a table cell has no line to break."""
    assert appstore_search.printable("a\nb\x1b[2Jc") == "abc"


def test_a_fatal_error_prints_neither_its_message_s_nor_its_hint_s_controls(
    capsys: pytest.CaptureFixture[str],
) -> None:
    _fatal(IPAValidationError(f"first {HOSTILE}\nsecond line", hint=f"hint {HOSTILE}"))

    err = capsys.readouterr().err
    assert not any(c in err for c in CONTROLS), repr(err)
    assert f"first {INERT}\nsecond line" in err, "the message keeps its line break"
    assert f"hint {INERT}" in err


def test_a_warning_is_inert_on_stderr_and_exact_in_its_event(
    capsys: pytest.CaptureFixture[str],
) -> None:
    _warn(JsonEmitter(), f"staged {HOSTILE}")

    captured = capsys.readouterr()
    assert not any(c in captured.err for c in CONTROLS), repr(captured.err)
    assert f"staged {INERT}" in captured.err
    (event,) = [json.loads(line) for line in captured.out.splitlines() if line.strip()]
    assert event["line"] == f"staged {HOSTILE}", "JSON escapes it; the app shows it in SwiftUI"


def test_a_plain_line_is_inert(capsys: pytest.CaptureFixture[str]) -> None:
    _say_plain(f"Example {HOSTILE}")

    out = capsys.readouterr().out
    assert not any(c in out for c in CONTROLS), repr(out)
    assert f"Example {INERT}" in out


def test_an_unterminated_sequence_stops_at_the_line_break() -> None:
    """A member name ending in an introducer must not hide the words Graft
    writes after it (the review of c6165935)."""
    said = terminal_safe("couldn't unzip \x1bPevil.dylib: bad CRC\nGraft changed nothing")
    assert said.endswith("\nGraft changed nothing") and "\x1b" not in said
    said = terminal_safe("bad \x1b]0;title\nnext line")
    assert said.endswith("\nnext line") and "\x1b" not in said


def test_bidi_controls_go_too() -> None:
    """Right-to-left overrides and isolates would reorder what Terminal shows
    (`account_setup.printable` drops them too)."""
    assert terminal_safe("file\u202egpj.exe \u2066x\u2069 \u200fy") == "filegpj.exe x y"


def test_every_span_the_cli_interpolates_is_inert_and_markup_escaped() -> None:
    """`cli.escape` is how each untrusted span reaches a printed line: a
    repo's Release name, an IPA's app name, an OS error's path."""
    assert escape(f"[bold]{HOSTILE}[/bold]") == f"\\[bold]{INERT}\\[/bold]"
