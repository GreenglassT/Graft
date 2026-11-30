"""Reading cyan's options out of `cyan.extra_args` as cyan's argparse does (`cyan_flags`)."""

from __future__ import annotations

import pytest

from graft_ipa import cyan_flags


@pytest.mark.parametrize(("args", "expected"), [
    (["-m", "15.0"], "15.0"),
    (["-m=15.0"], "15.0"),
    (["-m15.0"], "15.0"),
    (["-m", "14.0", "-u", "-m=15.0"], "15.0"),
    (["-um15.0"], "15.0"),
    (["-u", "-m"], None),
    ([], None),
    (["-n", "-m"], None),
])
def test_the_last_value_of_an_option(args, expected) -> None:
    assert cyan_flags.last_value(args, "-m") == expected


def test_every_value_is_listed_and_a_missing_one_is_none() -> None:
    assert cyan_flags.values(["-m", "15.0", "-m"], "-m") == ["15.0", None]


@pytest.mark.parametrize("args", [
    ["-e"], ["--remove-extensions"], ["--remove-ext"], ["-ue"], ["-qes"], ["-um15.0", "-e"],
])
def test_a_flag_however_it_is_spelled(args) -> None:
    assert cyan_flags.given(args, "-e")


@pytest.mark.parametrize("args", [["--remove"], ["-u"], ["-n", "-e"], ["-ne"]])
def test_not_that_flag(args) -> None:
    """`--remove` is ambiguous, which argparse refuses. In `-n -e` the
    option-looking word is the next option, so `-e` is the flag (and `-n`
    has no value); `-ne` is `-n` with the value `e`."""
    expected = args == ["-n", "-e"]
    assert cyan_flags.given(args, "-e") is expected


def test_long_options_with_values() -> None:
    assert cyan_flags.last_value(["--cyan", "a.cyan", "b.cyan", "-m", "15"], "-m") == "15"
    assert cyan_flags.given(["--cy=a.cyan"], "-z")
    assert cyan_flags.last_value(["-b=com.example.other"], "-b") == "com.example.other"


def test_something_cyan_would_not_read_is_unknown() -> None:
    assert [g.option for g in cyan_flags.parse(["-Y", "word", "--nope"])] == ["?", "?", "?"]
