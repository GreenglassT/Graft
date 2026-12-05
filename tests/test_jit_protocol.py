"""The request loop's arithmetic (spec §5.5): which brk an app stopped on,
which 16 KiB pages a region covers, and the 4 GiB cap."""

from __future__ import annotations

import pytest

from graft_ipa.jit import protocol

GiB = 1024**3


@pytest.mark.parametrize("word, imm", [
    (0xD43E01A0, 0xF00D),  # brk #0xf00d: the universal protocol
    (0xD4200D20, 0x69),    # brk #0x69: the legacy protocol
    (0xD4200D00, 0x68),    # brk #0x68: the legacy script request
    (0xD4224680, 0x1234),
    (0xD503201F, None),    # nop
    (None, None),          # unreadable
])
def test_the_brk_immediate(word, imm) -> None:
    assert protocol.brk_immediate(word) == imm


def test_tonight_s_region_is_8192_pages() -> None:
    assert len(protocol.pages(0x12B400000, 0x8000000)) == 8192


@pytest.mark.parametrize("address, size, first, count", [
    (0x4001, 1, 0x4000, 1),        # an unaligned start rounds down
    (0x4000, 0x4001, 0x4000, 2),   # a size that isn't a page multiple rounds up
    (0x7FFF, 2, 0x4000, 2),        # two bytes across a page boundary
])
def test_pages_round_out_to_16_kib(address, size, first, count) -> None:
    span = protocol.pages(address, size)
    assert (span[0], len(span)) == (first, count)
    assert all(p % protocol.PAGE == 0 for p in span)


def test_a_size_of_zero_is_no_pages() -> None:
    assert len(protocol.pages(0x4001, 0)) == 0


@pytest.mark.parametrize("address, size, fits", [
    (0x1000, 4 * GiB, True),
    (0x1000, 4 * GiB + 1, False),
    (2**64 - 0x4000, 0x8000, False),  # wraps past 2^64
    (0, 0, True),
])
def test_the_4_gib_cap_and_wrap_around(address, size, fits) -> None:
    assert protocol.region_fits(address, size) is fits


def test_the_cap_is_262144_pages() -> None:
    assert protocol.MAX_REGION // protocol.PAGE == 262144


@pytest.mark.parametrize("size, text", [(0x8000000, "134 MB"), (0x100000, "1 MB"),
                                        (4 * GiB + 1, "4.3 GB"), (12_000, "12 KB")])
def test_sizes_read_plainly(size, text) -> None:
    assert protocol.size_text(size) == text
