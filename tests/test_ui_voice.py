"""The app's strings keep 2.7's voice: none of the retired phrases comes back.

2.7 renamed labels and rewrote lines across the app (the design's §5: one
name for each thing, sentence case, no personified Graft). This reads every
Swift file under `Graft/Graft`, takes out its comments (the source's comments
quote the old strings on purpose), pulls out every string literal, multi-line
ones included, and fails on each retired phrase still in one.

A phrase is matched as written, case and all, at word edges: "Try Again" is
retired but "Try again" is its replacement, and "pane" isn't "panel". A few
prose phrases are matched in either case, where a capital at the start of a
sentence is the same phrase. Interpolations count as a gap, so a phrase never
spans one.

`ALLOWED` holds the real exceptions, each a `file: literal` pair with its
reason. An entry that no longer matches anything fails too, so the list never
keeps an exception the source has dropped.
"""

from __future__ import annotations

import bisect
import functools
import re
from collections.abc import Iterator
from pathlib import Path
from typing import NamedTuple

import pytest

REPO = Path(__file__).resolve().parents[1]
APP = REPO / "Graft" / "Graft"
#: The device page and its sheets, where "Clean up" was the LiveContainer
#: action's old name.
DEVICE_FILES = APP / "Views" / "Devices"

#: Where an interpolation was, in a literal's text: no word character, so a
#: phrase never matches across it.
GAP = "⁠{}⁠"


class Literal(NamedTuple):
    """A string literal: the line it starts on, and its text with escapes
    read, interpolations as `GAP` and every run of whitespace as one space."""

    line: int
    text: str


_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", "\\": "\\", '"': '"', "'": "'"}


class _Scanner:
    """Swift's comments and string literals, as far as a lint needs them:
    `//` and nested `/* */` comments; plain, raw (`#"..."#`) and multi-line
    (three quotes) literals, with escapes and interpolations taking the
    literal's `#`s; and extended regex literals (`#/.../#`), skipped."""

    def __init__(self, swift: str) -> None:
        self.s = swift
        self.n = len(swift)
        self.i = 0
        self.literals: list[Literal] = []
        self.breaks = [i for i, c in enumerate(swift) if c == "\n"]

    def at(self, text: str) -> bool:
        return self.s.startswith(text, self.i)

    def line(self) -> int:
        return bisect.bisect_left(self.breaks, self.i) + 1

    def code(self, interpolation: bool = False) -> None:
        """Code from here to the end, or for an `interpolation` to the `)`
        that closes it."""
        depth = 0
        while self.i < self.n:
            c = self.s[self.i]
            if self.at("//"):
                end = self.s.find("\n", self.i)
                self.i = self.n if end < 0 else end
            elif self.at("/*"):
                self.block_comment()
            elif c == '"':
                self.string(0)
            elif c == "#":
                k = 0
                while self.s.startswith("#", self.i + k):
                    k += 1
                after = self.s[self.i + k:self.i + k + 1]
                if after == '"':
                    self.string(k)
                elif after == "/":
                    self.regex(k)
                else:
                    self.i += k
            elif c == "(":
                depth += 1
                self.i += 1
            elif c == ")":
                self.i += 1
                if interpolation and depth == 0:
                    return
                depth -= 1
            else:
                self.i += 1

    def block_comment(self) -> None:
        depth = 0
        while self.i < self.n:
            if self.at("/*"):
                depth += 1
                self.i += 2
            elif self.at("*/"):
                depth -= 1
                self.i += 2
                if depth == 0:
                    return
            else:
                self.i += 1

    def string(self, k: int) -> None:
        line = self.line()
        self.i += k
        eol = self.s.find("\n", self.i)
        multi = self.at('"""') and self.s[self.i + 3:self.n if eol < 0 else eol].strip() == ""
        self.i += 3 if multi else 1
        close = ('"""' if multi else '"') + "#" * k
        escape = "\\" + "#" * k
        parts: list[str] = []
        while self.i < self.n:
            if self.at(close):
                self.i += len(close)
                break
            if self.at(escape):
                self.i += len(escape)
                nxt = self.s[self.i:self.i + 1]
                if nxt == "(":
                    self.i += 1
                    parts.append(GAP)
                    self.code(interpolation=True)
                elif nxt == "u" and self.s.startswith("{", self.i + 1):
                    end = self.s.find("}", self.i)
                    parts.append(chr(int(self.s[self.i + 2:end], 16)))
                    self.i = end + 1
                elif multi and nxt in " \t\n":
                    # A line continuation: the line ends here and goes on.
                    end = self.s.find("\n", self.i)
                    self.i = self.n if end < 0 else end + 1
                else:
                    parts.append(_ESCAPES.get(nxt, nxt))
                    self.i += 1
                continue
            if self.s[self.i] == "\n" and not multi:
                break
            parts.append(self.s[self.i])
            self.i += 1
        self.literals.append(Literal(line, " ".join("".join(parts).split())))

    def regex(self, k: int) -> None:
        self.i += k + 1
        close = "/" + "#" * k
        multi = self.at("\n")
        while self.i < self.n:
            if self.at(close):
                self.i += len(close)
                return
            if self.s[self.i] == "\n" and not multi:
                return
            self.i += 1


def literals(swift: str) -> list[Literal]:
    """Every string literal in Swift source `swift`, in the order each ends:
    those inside an interpolation come before the one that holds them."""
    scanner = _Scanner(swift)
    scanner.code()
    return scanner.literals


class Phrase(NamedTuple):
    """A retired phrase: as the design names it, and how it's matched."""

    phrase: str
    pattern: re.Pattern[str]
    #: Only files under this folder are read for it, when set.
    within: Path | None = None


def _phrase(phrase: str, *, either_case: bool = False, within: Path | None = None) -> Phrase:
    body = re.escape(phrase)
    # Word edges where the phrase starts or ends with a letter, so "pane"
    # isn't "panel" and "Orphan" is still "Orphans".
    start = r"(?<![A-Za-z])" if phrase[:1].isalpha() else ""
    end = r"(?![a-z])" if phrase[-1:].isalpha() and phrase not in _PREFIXES else ""
    return Phrase(phrase, re.compile(start + body + end, re.IGNORECASE if either_case else 0), within)


#: Phrases that are retired with whatever follows them: Orphans, Fetching.
_PREFIXES = {"Orphan", "Fetch"}

#: The design's retired phrases (§5.3's "Replaces" column, §5.1's rules and
#: §7's renames), each a case of `test_no_retired_phrase`.
PHRASES = [
    # Looking again: Refresh, Check again, Try again (§5.3).
    _phrase("Something didn't work", either_case=True),
    _phrase("Re-check", either_case=True),
    _phrase("Re-run", either_case=True),
    _phrase("Check Again"),
    _phrase("Try Again"),
    # Unused, Download (§5.3).
    _phrase("Orphan", either_case=True),
    _phrase("Fetch"),
    # page (§5.3).
    _phrase("pane"),
    # An internal name (§8.5).
    _phrase("cyan", either_case=True),
    # delivered, Build & Install (§5.3).
    _phrase("Not sent", either_case=True),
    _phrase("Sends to", either_case=True),
    # bundle ID (§5.3).
    _phrase("bundle id"),
    # Sentence case (§5.2): Set up…, Sign in again…, Forget this Apple TV…,
    # Choose tvOS profile….
    _phrase("Set Up "),
    _phrase("Sign In Again"),
    _phrase("Forget This"),
    _phrase("Choose tvOS Profile"),
    # Remove certificate and IPAs… (§5.3).
    _phrase("Clean up", either_case=True, within=DEVICE_FILES),
    # Installed apps; Apps from Graft (§6.2).
    _phrase("Everything on this", either_case=True),
    _phrase("Your apps on this", either_case=True),
    # Standard Mac verbs, no "get" as a noun (§5.1 rule 5).
    _phrase("Getting it", either_case=True),
    _phrase("Put certificate", either_case=True),
    # No first person (§5.1 rule 7).
    _phrase("I imported"),
    # No asides (§5.1 rule 6).
    _phrase("Worth knowing", either_case=True),
    # login keychain (§5.3).
    _phrase("login Keychain"),
    # No colloquialisms (§5.1 rule 6).
    _phrase("for good", either_case=True),
    _phrase("right now", either_case=True),
    # Graft isn't a person (§5.1 rule 4).
    _phrase("Graft says"),
    _phrase("Graft forgot"),
    _phrase("lets go", either_case=True),
    _phrase("let go", either_case=True),
    # One name for each thing (§5.3): Update… and Update all, Reinstall,
    # IPAs and the IPA section, Replace IPA…, Name, App Store version,
    # Default device, a paid Apple Developer account, Root password, Dump an
    # app.
    _phrase("Install Update", either_case=True),
    _phrase("Update & Install", either_case=True),
    _phrase("Re-install", either_case=True),
    _phrase("Staged IPAs", either_case=True),
    _phrase("IPA cache", either_case=True),
    _phrase("Source IPA", either_case=True),
    _phrase("Choose Another"),
    _phrase("Display name", either_case=True),
    _phrase("Preferred version", either_case=True),
    _phrase("Default target", either_case=True),
    _phrase("Developer Program membership", either_case=True),
    _phrase("Root SSH password", either_case=True),
    _phrase("Decrypt an app", either_case=True),
    # delivered (§5.3): a build reaches a device; nothing is "sent".
    _phrase("was sent", either_case=True),
]

#: The real exceptions: (file under Graft/Graft, the literal's text) → why.
ALLOWED: dict[tuple[str, str], str] = {
    ("Models/BuildEvent.swift", "cyan"):
        "the CLI's stage name, a key StageName maps to the shown \"Adding tweaks\"",
    ("Services/CLIRunner.swift", "cyan"):
        "a tool the CLI's messages start with, matched in lowercase so the app's "
        "sentence casing leaves it as written; never shown",
}


class Hit(NamedTuple):
    file: str
    line: int
    text: str


def swift_files() -> list[Path]:
    return sorted(p for p in APP.rglob("*.swift") if p.is_file())


@functools.cache
def _file_literals(path: Path) -> list[Literal]:
    return literals(path.read_text(encoding="utf-8", errors="replace"))


def hits(phrase: Phrase, files: list[Path] | None = None) -> Iterator[Hit]:
    """Every literal in the app's Swift that has `phrase`."""
    for path in files if files is not None else swift_files():
        if phrase.within is not None and phrase.within not in path.parents:
            continue
        for lit in _file_literals(path):
            if phrase.pattern.search(lit.text):
                yield Hit(str(path.relative_to(APP)), lit.line, lit.text)


def test_the_app_has_swift_to_read() -> None:
    files = swift_files()
    assert len(files) > 100
    assert sum(len(_file_literals(p)) for p in files) > 3000


@pytest.mark.parametrize("phrase", PHRASES, ids=[p.phrase.strip() for p in PHRASES])
def test_no_retired_phrase(phrase: Phrase) -> None:
    found = [h for h in hits(phrase) if (h.file, h.text) not in ALLOWED]
    assert not found, f"{phrase.phrase!r} is retired (design §5); in:\n" + "\n".join(
        f"  {h.file}:{h.line}: {h.text!r}" for h in found)


def test_every_allowed_literal_still_has_a_retired_phrase() -> None:
    """An exception the source no longer needs is dropped from the list."""
    live = {(h.file, h.text) for phrase in PHRASES for h in hits(phrase)}
    stale = [key for key in ALLOWED if key not in live]
    assert not stale, f"allowed but not found: {stale}"
    assert all(reason.strip() for reason in ALLOWED.values())


# The scanner and the phrases, on Swift written here.

def _texts(swift: str) -> list[str]:
    return [lit.text for lit in literals(swift)]


def test_comments_are_not_read() -> None:
    swift = '''
    // Text("Try Again")
    /// "Re-check" was the old label.
    /* "Orphans only" /* nested "Fetch" */ still a comment "pane" */
    let a = "Try again" // "Check Again"
    '''
    assert _texts(swift) == ["Try again"]


def test_a_comment_marker_inside_a_string_is_text() -> None:
    assert _texts('let a = "https://example.com/* not a comment"') == [
        "https://example.com/* not a comment"]


def test_multi_line_literals_are_read_whole_with_whitespace_folded() -> None:
    swift = 'let a = """\n    Something didn\'t\n    work, so \\\n    it stops.\n    """\n'
    assert _texts(swift) == ["Something didn't work, so it stops."]


def test_raw_literals_and_their_escapes() -> None:
    assert _texts('let a = #"Say "Try Again" \\#(n) here"#') == [f'Say "Try Again" {GAP} here']
    assert _texts('let q = #"""#') == ['"']


def test_interpolations_are_a_gap_and_their_strings_are_literals_too() -> None:
    texts = _texts('Text("Set \\(flag ? "Up" : "up") now")')
    assert texts == ["Up", "up", f"Set {GAP} now"]
    assert not _phrase("Set Up ").pattern.search(texts[-1])


def test_escapes_are_read_and_any_space_is_one_space() -> None:
    texts = _texts(r'let a = "Sign In\u{00A0}Again\n\"quoted\""')
    assert texts == ['Sign In Again "quoted"']
    assert _phrase("Sign In Again").pattern.search(texts[0])


def test_a_regex_literal_is_not_a_string() -> None:
    assert _texts('let r = #/"Try Again"/#\nlet a = "ok"') == ["ok"]


def test_word_edges() -> None:
    pane = _phrase("pane").pattern
    assert pane.search("in the Tweaks pane.")
    assert not pane.search("the panel") and not pane.search("Pane")
    assert _phrase("Orphan", either_case=True).pattern.search("Orphans only")
    assert _phrase("Fetch").pattern.search("Fetching…")
    assert not _phrase("bundle id").pattern.search("bundle identifier")
    assert not _phrase("bundle id").pattern.search("bundle ID")
    assert not _phrase("Try Again").pattern.search("Try again")
    assert not _phrase("let go", either_case=True).pattern.search("outlet goes")
    assert _phrase("let go", either_case=True).pattern.search("Let go of iPad mini")


@pytest.mark.parametrize("phrase", PHRASES, ids=[p.phrase.strip() for p in PHRASES])
def test_each_phrase_is_caught_in_a_literal_and_not_in_a_comment(phrase: Phrase, tmp_path: Path) -> None:
    folder = phrase.within or tmp_path
    planted = f'// "{phrase.phrase}" in a comment\nText("A line with {phrase.phrase} in it.")\n'
    found = [lit for lit in literals(planted) if phrase.pattern.search(lit.text)]
    assert [lit.line for lit in found] == [2]
    if phrase.within is not None:
        outside = tmp_path / "Elsewhere.swift"
        outside.write_text(planted)
        assert not list(hits(phrase, [outside]))
        assert folder in (DEVICE_FILES / "Example.swift").parents
