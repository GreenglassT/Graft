"""Text Graft didn't write, made inert before Terminal prints it.

Error messages and warnings carry other people's words: a subprocess's
stderr, a file path, a zip member's name, an IPA's own app name. An escape
sequence in any of them would be acted on by Terminal, which could retitle the
window, recolour what follows or clear the screen above. `terminal_safe` takes
those out and keeps the line breaks and tabs a message is laid out with. Rich
markup is a separate matter, escaped where each line is printed.

Only Terminal needs this: the JSON events escape control characters
themselves, and the app shows their text in SwiftUI.
"""

from __future__ import annotations

import re

#: An escape sequence: CSI (`ESC [ ... final`), OSC (`ESC ] ... BEL` or
#: `ESC \\`), DCS/SOS/PM/APC (`ESC P|X|^|_ ... ESC \\`), or a two-byte one.
#: A string sequence left unterminated ends at the line break, so it can't
#: swallow the lines after it (what Graft says after a hostile name).
ESCAPE_SEQUENCE = re.compile(
    r"\x1b(?:\[[0-?]*[ -/]*[@-~]?|\][^\x07\x1b\n]*(?:\x07|\x1b\\)?"
    r"|[PX^_][^\x1b\n]*(?:\x1b\\)?|[ -~]?)"
)

#: C0 and C1 controls and DEL, but for tab and line feed. A carriage return
#: goes too: it would let the rest of a line overwrite its start. So do the
#: bidirectional marks, overrides and isolates, which reorder what's shown
#: (`account_setup.printable` drops them too).
_CONTROL_BUT_LAYOUT = re.compile(
    r"[\x00-\x08\x0b-\x1f\x7f-\x9f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]"
)


def terminal_safe(text: str) -> str:
    """`text` without escape sequences or control characters, but for its
    line breaks and tabs."""
    return _CONTROL_BUT_LAYOUT.sub("", ESCAPE_SEQUENCE.sub("", text))
