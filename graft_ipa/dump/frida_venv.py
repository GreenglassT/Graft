"""Which frida-ios-dump Graft runs, with which Python, and how to set one up.

Two things run with that Python: frida-ios-dump's `dump.py`, and every
question Graft asks frida (`frida_client`, through `graft_ipa/frida_probe.py`).
Graft looks for frida-ios-dump in this order (`home`):

1. `$GRAFT_FRIDA_IOS_DUMP`, a copy the user set up elsewhere, with its own
   `.venv`. When it is set it is the one, set up or not, so a hint names the
   place the user chose.
2. The copy Graft.app carries (`Contents/Resources/frida-ios-dump`), when this
   CLI is the app's own. It runs with Graft's own Python, which has frida
   16.6.6, scp and tqdm in it: nothing to install on the Mac.
3. `frida-ios-dump` in Graft's data directory, with its own `.venv`: what the
   setup command (`setup_command`) makes, for a pipx install.
"""

from __future__ import annotations

import os
import shlex
import sys
from pathlib import Path

from .. import data_dirs, tools

#: A fixed frida-ios-dump location, for tests; None means `home()` works it out.
FIXED_HOME: Path | None = None

#: frida-ios-dump's own repository, and the last commit whose dump.py speaks
#: frida 16: its parent is the 2026-10-14 rewrite for Frida 17 (cdaec46), which
#: needs a 17.x frida-server and an `npm install`. This project pins frida 16,
#: so a plain clone of master would not run against the device.
FRIDA_IOS_DUMP_REPO = "https://github.com/AloneMonkey/frida-ios-dump"
FRIDA_IOS_DUMP_FRIDA16_COMMIT = "56e99b2138fc213fa759b3aeb9717a1fb4ec6a59"

#: The other way to set frida-ios-dump up, said beside the command, never in it.
ELSEWHERE = "or set GRAFT_FRIDA_IOS_DUMP to a copy you already have"

#: Where Graft.app carries frida-ios-dump, under its Contents (the stage's
#: `FRIDA_IOS_DUMP`, scripts/graft_bundle.py).
BUNDLED = Path("Resources") / "frida-ios-dump"

#: How Graft's own Python is started, as Graft.app's launcher starts it
#: (bundle/launcher.c): `-I`, so no PYTHON* variable or user site-packages
#: reaches the app's interpreter, and `-B`, so it writes no bytecode into the
#: signed app.
GRAFT_PYTHON_FLAGS = ("-I", "-B")

#: What to do when Graft.app's own copy, or its frida, fails: there is nothing
#: to set up again, only the app to put back.
BUNDLED_FIX = f"reinstall Graft.app, whose frida-ios-dump and frida these are, {ELSEWHERE}"


def bundled_home() -> Path | None:
    """Graft.app's own frida-ios-dump, when this CLI is the app's
    (`tools.bundled_tools_dir`, from the interpreter's own location) and the
    app carries one; else None."""
    helpers = tools.bundled_tools_dir()
    if helpers is None:
        return None
    where = helpers.parent.parent / BUNDLED
    return where if (where / "dump.py").is_file() else None


def _setup_home() -> Path:
    """Where a frida-ios-dump the user sets up goes: `$GRAFT_FRIDA_IOS_DUMP`,
    else `frida-ios-dump` in Graft's data directory. Asked at use rather than
    fixed at import: the data directory is only `…/graft` once the CLI has
    migrated it, which happens after this module is imported."""
    if FIXED_HOME is not None:
        return FIXED_HOME
    override = os.environ.get("GRAFT_FRIDA_IOS_DUMP")
    if override:
        return Path(override)
    return data_dirs.data_dir() / "frida-ios-dump"


def home() -> Path:
    """The frida-ios-dump Graft runs, in the module's order:
    `$GRAFT_FRIDA_IOS_DUMP`, then Graft.app's own, then the data directory's."""
    if FIXED_HOME is None and not os.environ.get("GRAFT_FRIDA_IOS_DUMP"):
        bundled = bundled_home()
        if bundled is not None:
            return bundled
    return _setup_home()


def uses_bundled() -> bool:
    """Whether the frida-ios-dump Graft runs is Graft.app's own."""
    bundled = bundled_home()
    return bundled is not None and home() == bundled


def python() -> Path | None:
    """The Python that runs `home()`'s dump.py and asks frida, or None when
    frida-ios-dump isn't set up.

    For Graft.app's own copy, Graft's own Python (`sys.executable`, the app's
    `python3.13`): its frida is in the app. For any other, that copy's
    `.venv/bin/python`, and only when its `dump.py` is there too: a clone
    without its dependencies installed would fail deep inside paramiko with a
    far worse message than "it isn't set up".
    """
    if uses_bundled():
        return Path(sys.executable)
    where = home()
    interpreter = where / ".venv" / "bin" / "python"
    return interpreter if (where / "dump.py").is_file() and interpreter.is_file() else None


def command(interpreter: Path, *, isolated: bool = False) -> list[str]:
    """How Graft starts `interpreter`, before the script and its arguments.

    Graft's own Python always as its launcher starts it (`GRAFT_PYTHON_FLAGS`).
    A virtualenv's with `-I` when `isolated` (frida_probe.py's questions),
    else bare, as the proven setup ran dump.py.
    """
    if uses_bundled() and interpreter == Path(sys.executable):
        return [str(interpreter), *GRAFT_PYTHON_FLAGS]
    return [str(interpreter), "-I"] if isolated else [str(interpreter)]


def pip() -> Path:
    """The virtualenv's pip: the frida Graft asks is that one. (Graft.app's
    own copy has none: its frida comes with the app, `BUNDLED_FIX`.)"""
    return home() / ".venv" / "bin" / "pip"


def setup_command() -> str:
    """The setup, as one shell command: clone, pin, venv, and what dump.py
    imports. Only the command, so a Copy button copies something that runs.
    Into `$GRAFT_FRIDA_IOS_DUMP` or the data directory, never into Graft.app.

    Not `pip install -r requirements.txt`: that file lists `enum34`, which
    replaces the standard library's `enum` on any Python 3 and breaks the
    venv. dump.py imports frida, paramiko, scp and tqdm, and nothing else
    outside the standard library.
    """
    where = _setup_home()
    venv = where / ".venv"
    q = shlex.quote
    return (
        f"git clone {FRIDA_IOS_DUMP_REPO} {q(str(where))} && "
        f"git -C {q(str(where))} checkout {FRIDA_IOS_DUMP_FRIDA16_COMMIT} && "
        f"python3 -m venv {q(str(venv))} && "
        f"{q(str(venv / 'bin' / 'pip'))} install 'frida==16.*' paramiko scp tqdm"
    )


def setup_hint() -> str:
    """What to do about a frida-ios-dump that doesn't work, for a person
    reading a hint: the setup command and the alternative; for Graft.app's
    own copy, which a setup here would never replace, `BUNDLED_FIX`."""
    if uses_bundled():
        return BUNDLED_FIX
    return f"{setup_command()} — {ELSEWHERE}"
