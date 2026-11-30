"""Reading cyan's options out of an app's `cyan.extra_args`, as cyan reads them.

`extra_args` go on cyan's command line after Graft's own options
(`cyan_runner.build_command`), so what they say about an option is what
cyan does, and the last of an option wins. cyan 1.4.4 parses its argv with
argparse (`cyan/__main__.py`), which takes more spellings than a plain
`arg == "-m"` sees:

- a short option's value after it (`-m 15.0`), joined (`-m15.0`) or after
  `=` (`-m=15.0`);
- short options without a value run together (`-ue`), the last of a run
  possibly one with a value (`-um15.0`);
- a long option by any unique prefix (`--remove-ext`), its value after it or
  after `=`.

`parse` reads them all; `last_value` and `given` answer the two questions
callers ask. One reader, so the minimum-iOS check (`min_ios`), the bundle-id
coverage row (`cyan_runner.written_bundle_ids`) and 2.5's Edit App read
`extra_args` the same way.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass

#: cyan's options that take a value: the short name, and the long one or None.
VALUE_OPTIONS: dict[str, str | None] = {
    "-i": "--input", "-o": "--output", "-z": "--cyan", "-f": None, "-n": None,
    "-v": None, "-b": None, "-m": None, "-k": None, "-l": None, "-x": None,
    "-c": "--compress",
}
#: Of those, the ones that take one value or more (`nargs="+"`).
MANY_VALUES = frozenset({"-z", "-f"})
#: cyan's options that take no value: the short name (or the long one, for
#: the two with no short name), and the long one.
FLAG_OPTIONS: dict[str, str | None] = {
    "-u": "--remove-supported-devices", "-w": "--no-watch", "-d": "--enable-documents",
    "-s": "--fakesign", "-q": "--thin", "-e": "--remove-extensions",
    "-g": "--remove-encrypted", "--ignore-encrypted": "--ignore-encrypted",
    "--overwrite": "--overwrite",
}
#: Not an option cyan knows, or one spelled so that argparse would refuse it.
UNKNOWN = "?"


@dataclass(frozen=True)
class Given:
    """One option on the command line: its short name where it has one (the
    long one otherwise, `UNKNOWN` for one cyan wouldn't read), and its value,
    or None for an option that takes none or was given none."""

    option: str
    value: str | None = None


def _long_names() -> dict[str, str]:
    names: dict[str, str] = {}
    for short, long in {**VALUE_OPTIONS, **FLAG_OPTIONS}.items():
        if long is not None:
            names[long] = short
    return names


_LONG = _long_names()


def _canonical_long(name: str) -> str | None:
    """The option a long name means: exact, else its one unique prefix
    (argparse's `allow_abbrev`); None when it means none, or several."""
    if name in _LONG:
        return _LONG[name]
    matches = {short for long, short in _LONG.items() if long.startswith(name)}
    return matches.pop() if len(matches) == 1 else None


def _is_option(arg: str) -> bool:
    return arg.startswith("-") and arg != "-"


def parse(extra_args: Sequence[str]) -> list[Given]:
    """Every option in `extra_args`, in order, as cyan's argparse reads it."""
    out: list[Given] = []
    args = list(extra_args)
    i = 0

    def value_after() -> str | None:
        nonlocal i
        if i < len(args) and not _is_option(args[i]):
            i += 1
            return args[i - 1]
        return None

    def rest_of_many() -> None:
        nonlocal i
        while i < len(args) and not _is_option(args[i]):
            i += 1

    while i < len(args):
        arg = args[i]
        i += 1
        if arg.startswith("--"):
            name, eq, explicit = arg.partition("=")
            option = _canonical_long(name) if len(name) > 2 else None
            if option is None:
                out.append(Given(UNKNOWN, arg))
            elif option in VALUE_OPTIONS:
                value = explicit if eq else value_after()
                if option in MANY_VALUES:
                    rest_of_many()
                out.append(Given(option, value))
            elif eq:
                out.append(Given(UNKNOWN, arg))  # a flag given a value: refused
            else:
                out.append(Given(option))
        elif _is_option(arg):
            j = 1
            while j < len(arg):
                option = "-" + arg[j]
                if option in VALUE_OPTIONS:
                    rest = arg[j + 1:]
                    if rest.startswith("="):
                        rest = rest[1:]
                    value = rest if rest else value_after()
                    if option in MANY_VALUES:
                        rest_of_many()
                    out.append(Given(option, value))
                    break
                if option in FLAG_OPTIONS:
                    out.append(Given(option))
                    j += 1
                    continue
                out.append(Given(UNKNOWN, arg))
                break
        else:
            out.append(Given(UNKNOWN, arg))
    return out


def values(extra_args: Sequence[str], option: str) -> list[str | None]:
    """Every value given for `option` (its short name), in order; None for
    one given without a value."""
    return [g.value for g in parse(extra_args) if g.option == option]


def last_value(extra_args: Sequence[str], option: str) -> str | None:
    """The value cyan takes for `option` (its short name, `-m`): the last
    one given, `-m V`, `-m=V` or `-mV`; None when it isn't given, or its
    last mention has no value."""
    found = values(extra_args, option)
    return found[-1] if found else None


def given(extra_args: Sequence[str], *options: str) -> bool:
    """Whether any of `options` (short names, or the long name of one that
    has none) is in `extra_args`, however it is spelled."""
    wanted = set(options)
    return any(g.option in wanted for g in parse(extra_args))
