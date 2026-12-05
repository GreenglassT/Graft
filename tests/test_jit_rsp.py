"""The GDB remote protocol's framing and decoding (spec §5.4): checksums,
`}` escapes, run-length encoding, debugserver's error strings, and stop
replies. Pure functions; the client is Task 3's."""

from __future__ import annotations

import pytest

from graft_ipa.jit import rsp

HELD = "tried to attach to process already being debugged"


def test_a_packet_is_framed_with_its_checksum() -> None:
    assert rsp.frame("OK") == b"$OK#9a"
    assert rsp.frame("QStartNoAckMode") == b"$QStartNoAckMode#b0"
    assert rsp.frame("vAttach;1092") == b"$vAttach;1092#d2"


def test_the_four_special_bytes_are_escaped_when_framed() -> None:
    assert rsp.frame("a#b") == b"$a}\x03b#43"


def test_escapes_and_run_lengths_are_undone() -> None:
    assert rsp.decode(b"}\x03") == b"#"
    assert rsp.decode(b"a}]b") == b"a}b"
    assert rsp.decode(b"0*,") == b"0" * 16  # ',' is 44: 44 - 29 = 15 more
    assert rsp.decode(b"T05thread:1;00:0*,;") == b"T05thread:1;00:" + b"0" * 16 + b";"


def test_a_body_can_hold_any_byte() -> None:
    assert rsp.decode(bytes([0x7D, 0x20])) == b"\x00"
    assert rsp.decode(bytes([0x7D, 0xDF])) == b"\xff"


def test_an_error_reply_s_text_is_read() -> None:
    assert rsp.parse_error(f"E96;{HELD.encode().hex()}") == ("96", HELD)
    assert rsp.parse_error("E08") == ("08", "")
    assert rsp.parse_error("OK") is None
    assert rsp.parse_error("E96;abc") == ("96", "")  # odd-length hex: no text
    assert rsp.parse_error("E96;zz") is None


def test_a_refusal_says_what_debugserver_said() -> None:
    refused = rsp.Refused("vAttach;1092", f"E96;{HELD.encode().hex()}")
    assert (refused.code, refused.text) == ("96", HELD)
    assert refused.said == f"E96: {HELD}"
    assert rsp.Refused("p10", "").said == "an empty reply"


def test_registers_are_little_endian() -> None:
    assert rsp.le_hex(0x100004000) == "0040000001000000"
    assert rsp.le_int("0040000001000000") == 0x100004000
    assert rsp.le_hex(-1) == "ffffffffffffffff"


def test_a_stop_reply_is_parsed() -> None:
    stop = rsp.parse_stop("T11thread:464cf1;00:0540001000000000;01:0608000705000000;20:0040000001000000;")
    assert stop is not None
    assert (stop.kind, stop.number, stop.thread) == ("T", 0x11, "464cf1")
    assert stop.registers == {0: "0540001000000000", 1: "0608000705000000", 32: "0040000001000000"}


@pytest.mark.parametrize("reply, kind, number", [
    ("W00", "W", 0),
    ("X09;description:5465726d696e61746564;", "X", 9),
    ("S05", "T", 5),
])
def test_an_ending_or_a_bare_signal_is_parsed(reply: str, kind: str, number: int) -> None:
    stop = rsp.parse_stop(reply)
    assert stop is not None and (stop.kind, stop.number) == (kind, number)


@pytest.mark.parametrize("reply", ["OK", "", "E96", "Tzz"])
def test_anything_else_is_no_stop(reply: str) -> None:
    assert rsp.parse_stop(reply) is None
