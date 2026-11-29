"""Stand-in tools for a whole dump, run for real, with no phone.

Each is a real executable the dump starts exactly as it starts the real one,
scripted to print what the real tool prints when it fails a known way (or to
write an IPA when it succeeds):

    bin/bagbak                 answers --version, prints its script, writes
                               the IPA into `-o` on success, or, asked for
                               `main` (5.x), the zip of decrypted binaries
    pull.locate / pull.copy    5.x's look for the app on the device, and its
                               copy: the app's tree, laid where Graft would
                               put it, appending `copy` to `ran.log`
    usbmuxd                    lists the device (`UDID`) on USB, port 22
                               open (`tests/usbmux_standins.py`)
    frida-ios-dump/dump.py     prints its script, writes the IPA to `-o`
    frida-ios-dump/.venv/bin/python
                               runs dump.py through the launcher (`-c`), and
                               answers Graft's frida questions (`-I probe …`)

Each tool that dumps appends its name to `ran.log`, so a test can say which
ran and in what order. Nothing here reaches a device, the network, or a real
tool: they live in the test's own folder, first on its PATH.
"""

from __future__ import annotations

import json
import plistlib
import shutil
import sys
import zipfile
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path

import pytest

from graft_ipa import ipa_inspect
from graft_ipa.dump import frida_venv, pull
from graft_ipa.dump.backends import bagbak
from tests import usbmux_standins
from tests.appstore_fakes import macho

APP = "com.example.app"
UDID = "00008110-000000000000EXAM"

_BAGBAK = """#!/bin/sh
here="$(dirname "$0")"
if [ "$1" = "--version" ]; then cat "$here/bagbak.version"; exit 0; fi
out=""; last=""
while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; last="$1"; shift; done
echo bagbak >> "$here/../ran.log"
cat "$here/bagbak.out"
code="$(cat "$here/bagbak.code")"
if [ "$code" = 0 ] && [ "$last" = main ]; then cp "$here/../app-main.zip" "$out/{app}-1.0-main.zip"
elif [ "$code" = 0 ]; then cp "$here/../app.ipa" "$out/{app}.ipa"; fi
exit "$code"
"""

_DUMP_PY = """import pathlib, shutil, sys
here = pathlib.Path(__file__).parent
out = sys.argv[sys.argv.index("-o") + 1]
with open(here.parent / "ran.log", "a") as log:
    log.write("frida-ios-dump\\n")
sys.stdout.write((here / "dump.out").read_text())
code = int((here / "dump.code").read_text())
if code == 0:
    shutil.copy(here.parent / "app.ipa", out)
sys.exit(code)
"""

_VENV_PYTHON = """import json, pathlib, sys
here = pathlib.Path(__file__).parent
args = sys.argv[1:]
if args[:1] == ["-c"]:
    # `python -c LAUNCHER dump.py …`, as frida-ios-dump's launcher is run.
    code, sys.argv = args[1], ["-c", *args[2:]]
    exec(compile(code, "<launcher>", "exec"), {"__name__": "__main__"})
    sys.exit(0)
# `python -I frida_probe.py QUESTION …`: one of Graft's frida questions.
answers = json.loads((here / "answers.json").read_text())
reply = answers.get(args[2], {"ok": False, "error": "no answer", "frida": "16.7.19"})
print(json.dumps(reply))
sys.exit(0 if reply.get("ok") else 1)
"""


def _wrapper(target: Path) -> str:
    return f'#!/bin/sh\nexec "{sys.executable}" "{target}" "$@"\n'


def _executable(path: Path, text: str) -> None:
    path.write_text(text)
    path.chmod(0o755)


@dataclass
class StandIns:
    root: Path

    @property
    def bin(self) -> Path:
        return self.root / "bin"

    @property
    def clone(self) -> Path:
        return self.root / "frida-ios-dump"

    def bagbak(self, output: str = "", code: int = 0, *, version: str = "4.0.3") -> None:
        """What bagbak prints, and its exit status (0 writes the IPA)."""
        (self.bin / "bagbak.out").write_text(output)
        (self.bin / "bagbak.code").write_text(str(code))
        (self.bin / "bagbak.version").write_text(version + "\n")

    def frida_ios_dump(
        self, output: str = "", code: int = 0, *, on_screen: bool = True,
        launches: bool = True,
    ) -> None:
        """What dump.py prints, and its exit status (0 writes the IPA).

        `on_screen`: the app is already frontmost. `launches`: when it isn't,
        whether the phone lets frida launch it (a locked phone doesn't).
        """
        (self.clone / "dump.out").write_text(output)
        (self.clone / "dump.code").write_text(str(code))
        frida = "16.7.19"
        app = {"identifier": APP, "name": "Example", "pid": 42}
        answers = {
            "devices": {"ok": True, "frida": frida, "result": [
                {"id": UDID, "name": "iPhone", "type": "usb"}]},
            "frontmost": {"ok": True, "frida": frida, "result": app if on_screen else None},
            "processes": {"ok": True, "frida": frida, "result": [{"pid": 42, "name": "Example"}]},
            "applications": {"ok": True, "frida": frida, "result": [app]},
            "launch": (
                {"ok": True, "frida": frida, "result": {"pid": 42}} if launches else
                {"ok": False, "frida": frida, "error": f"Unable to launch {APP} because "
                 "the device was not, or could not be, unlocked."}
            ),
        }
        (self.clone / ".venv" / "bin" / "answers.json").write_text(json.dumps(answers))

    def ran(self) -> list[str]:
        log = self.root / "ran.log"
        return log.read_text().split() if log.exists() else []


def _app_ipa(path: Path) -> None:
    """A real IPA of `APP`, version 1.0: enough for the result check to read
    and stage. Its binary isn't FairPlay; the tests stand in for `otool`."""
    tree = path.parent / "app-tree"
    app = tree / "Payload" / "Example.app"
    app.mkdir(parents=True)
    (app / "Example").write_bytes(b"\xcf\xfa\xed\xfe" + b"\x00" * 64)
    with (app / "Info.plist").open("wb") as fh:
        plistlib.dump({
            "CFBundleIdentifier": APP, "CFBundleExecutable": "Example",
            "CFBundleShortVersionString": "1.0",
        }, fh)
    ipa_inspect.repack_ipa(tree, path)
    # bagbak 5.x's `main` output: the main app's binaries, decrypted, with
    # their Info.plists, under `binaries/` and then named from the app's root
    # (its agent's `zipFiles`). Its binary differs from
    # the copied app's, so a test can see which one was staged.
    with zipfile.ZipFile(path.parent / "app-main.zip", "w") as z:
        z.writestr("binaries/Example", DECRYPTED_BY_BAGBAK)
        z.write(app / "Info.plist", "binaries/Info.plist")


#: The main binary as bagbak 5.x's `main` mode hands it back: a real Mach-O at
#: cryptid 0, since bagbak's zip is read before the app is copied.
DECRYPTED_BY_BAGBAK = macho(0)


@pytest.fixture(name="standins")
def standins_fixture(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Iterator[StandIns]:
    """Both backends as stand-ins, first on PATH, both succeeding until a
    test scripts a failure, and usbmuxd with the device on USB."""
    root = tmp_path / "standins"
    found = StandIns(root)
    found.bin.mkdir(parents=True)
    _executable(found.bin / "bagbak", _BAGBAK.replace("{app}", APP))
    usbmux = usbmux_standins.install(monkeypatch)
    usbmux.plug(UDID)

    venv_bin = found.clone / ".venv" / "bin"
    venv_bin.mkdir(parents=True)
    (found.clone / "dump.py").write_text(_DUMP_PY)
    (venv_bin / "python.py").write_text(_VENV_PYTHON)
    _executable(venv_bin / "python", _wrapper(venv_bin / "python.py"))

    _app_ipa(root / "app.ipa")
    found.bagbak()
    found.frida_ios_dump()

    monkeypatch.setenv("PATH", f"{found.bin}:/usr/bin:/bin:/usr/sbin:/sbin")
    monkeypatch.setattr(frida_venv, "FIXED_HOME", found.clone)
    # bagbak's major is read from the stand-in each test, not remembered.
    monkeypatch.setattr(bagbak.major, "__defaults__", ({},))
    # The stored password is the fake keychain's; this keeps it out of the way.
    monkeypatch.setenv("GRAFT_SSH_PASS", "not-a-real-password")
    monkeypatch.delenv("GRAFT_SSH_KEY", raising=False)

    def copy_app(_udid, _located, _bundle_id, dest: Path) -> Path:
        copied = dest / "Example.app"
        shutil.copytree(root / "app-tree" / "Payload" / "Example.app", copied)
        (root / "ran.log").open("a").write("copy\n")
        return copied

    monkeypatch.setattr(pull, "locate", lambda _u, _b, _dest: pull.Located(
        "/var/containers/Bundle/Application/X/Example.app", 1000))
    monkeypatch.setattr(pull, "copy", copy_app)
    yield found
    usbmux.close()
