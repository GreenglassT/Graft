"""`graft APP --save-ipa PATH`: the IPA builds would use, saved as it is.

Staging takes the account data out (`provide_ipa.stage`), so saving a staged
IPA is a copy: no tweaks, no Edit App options, nothing signed, nothing
decrypted here. One staged by Graft 1.0 still holds that data, and a save
heals it first, as a build does. The rules:

- the file saved is the one `--cached-ipa` names, a hold honored, byte for byte
  unless it needed healing;
- it's written to a temp name in the destination folder and renamed, so a stop
  or a failure leaves nothing there;
- the destination is checked as Export's is (`_check_export_destination`):
  Graft's own folders refused, a file already there refused without
  `--overwrite`, and the same write errors and exit codes;
- a staged IPA whose main binary is still encrypted is refused, in plain words,
  and one the bounded cryptid read can't judge is saved, with a warning;
- apart from that heal, it changes nothing in Graft: no config, no staged
  file, no build history.
"""

from __future__ import annotations

import errno
import hashlib
import json
import os
import plistlib
import shutil
import zipfile
from pathlib import Path

import pytest
import typer.main
import yaml
from typer.testing import CliRunner

from graft_ipa import cli as cli_mod
from graft_ipa import ipa_inspect
from graft_ipa.config import load_config
from graft_ipa.errors import Stopped
from tests.appstore_fakes import macho

#: The spec's words for an encrypted staged IPA, exactly.
ENCRYPTED = (
    "This IPA is still encrypted, so it would only run signed by Apple. "
    "Get it from the App Store on this Mac, or dump it from a jailbroken device."
)


def _stage(cache: Path, version: str, *, name: str | None = None, executable: bytes | None = None,
           filler: bytes = b"") -> Path:
    """A staged IPA of `com.example.app` at `version`, under its staged name
    unless `name` says otherwise. `filler` makes two files of one version
    differ, so a byte-for-byte comparison can tell which was saved."""
    cache.mkdir(parents=True, exist_ok=True)
    path = cache / (name or f"com.example.app_{version}.ipa")
    info = plistlib.dumps({
        "CFBundleIdentifier": "com.example.app",
        "CFBundleShortVersionString": version,
        "CFBundleExecutable": "Example",
    })
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", info)
        zf.writestr("Payload/Example.app/Example", macho(0) if executable is None else executable)
        zf.writestr("Payload/Example.app/filler.bin", filler or version.encode() * 64)
    return path


@pytest.fixture
def cfg(temp_config_env: Path):
    return load_config(temp_config_env)


@pytest.fixture
def out_dir(tmp_path: Path) -> Path:
    d = tmp_path / "Saved"
    d.mkdir()
    return d


def _run(args: list[str]):
    return CliRunner().invoke(cli_mod.app, args)


def _events(stdout: str, kind: str | None = None) -> list[dict]:
    events = [json.loads(line) for line in stdout.splitlines() if line.strip().startswith("{")]
    return [e for e in events if kind is None or e["type"] == kind]


def _said(result) -> str:
    return " ".join(result.stderr.split())


def _cached_path() -> Path:
    result = _run(["--json", "--cached-ipa", "example"])
    assert result.exit_code == 0, result.output
    (event,) = _events(result.stdout, "cached-ipa")
    assert event["exists"] is True, event
    return Path(event["path"])


def _hold(config: Path, version: str, version_id: str | None = None) -> None:
    raw = yaml.safe_load(config.read_text())
    raw["apps"]["example"]["preferred_version"] = version
    if version_id is not None:
        raw["apps"]["example"]["preferred_build"] = {"version": version, "version_id": version_id}
    config.write_text(yaml.safe_dump(raw, sort_keys=False))


# --- the file it saves -----------------------------------------------------------------


def test_it_saves_the_file_cached_ipa_names_byte_for_byte(cfg, out_dir: Path) -> None:
    _stage(cfg.cache_dir, "1.0")
    newest = _stage(cfg.cache_dir, "2.0")
    dest = out_dir / "Example 2.0.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    assert _cached_path() == newest, "premise: builds use the newest"
    assert dest.read_bytes() == newest.read_bytes()
    assert sorted(p.name for p in out_dir.iterdir()) == ["Example 2.0.ipa"], "no temp file left"


def test_a_version_held_by_hand_is_the_one_saved(cfg, temp_config_env: Path, out_dir: Path) -> None:
    held = _stage(cfg.cache_dir, "1.0")
    _stage(cfg.cache_dir, "2.0")
    _hold(temp_config_env, "1.0")
    dest = out_dir / "Example.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    assert _cached_path() == held
    assert dest.read_bytes() == held.read_bytes()
    (saved,) = _events(result.stdout, "ipa-saved")
    assert saved["version"] == "1.0"


def test_a_build_held_by_id_is_saved_byte_for_byte(cfg, temp_config_env: Path, out_dir: Path) -> None:
    """A hold by build uses only that build's own file: not the plain file of
    the same version, which may be the other build, and not a newer one."""
    held = _stage(cfg.cache_dir, "1.2.0", name="com.example.app_1.2.0_800200.ipa", filler=b"held build")
    plain = _stage(cfg.cache_dir, "1.2.0", filler=b"the other build")
    _stage(cfg.cache_dir, "2.0")
    _hold(temp_config_env, "1.2.0", "800200")
    dest = out_dir / "Example 1.2.0.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    assert _cached_path() == held
    assert held.read_bytes() != plain.read_bytes(), "premise: the two builds differ"
    assert dest.read_bytes() == held.read_bytes()


def test_the_event_names_the_file_and_its_checksum(cfg, out_dir: Path) -> None:
    staged = _stage(cfg.cache_dir, "1.0")
    dest = out_dir / "Example 1.0.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    (saved,) = _events(result.stdout, "ipa-saved")
    assert saved["app"] == "example"
    assert saved["path"] == str(dest)
    assert saved["version"] == "1.0"
    assert saved["bundle_id"] == "com.example.app"
    assert saved["size"] == dest.stat().st_size == staged.stat().st_size
    assert saved["sha256"] == hashlib.sha256(dest.read_bytes()).hexdigest()
    assert saved["source"] == str(staged)
    assert saved["replaced"] is False and saved["dry_run"] is False


def test_terminal_says_where_it_went(cfg, out_dir: Path) -> None:
    _stage(cfg.cache_dir, "1.0")
    dest = out_dir / "Example 1.0.ipa"

    result = _run(["example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    said = " ".join(result.stdout.split())
    assert "saved" in said and "Example 1.0.ipa" in said
    assert hashlib.sha256(dest.read_bytes()).hexdigest() in said


def test_its_words_name_no_source(cfg, out_dir: Path) -> None:
    """A staged IPA came from the App Store, a drop or a dump, and nothing
    records which: the help and the success line say what the file is, never
    where it came from."""
    _stage(cfg.cache_dir, "1.0")

    result = _run(["example", "--save-ipa", str(out_dir / "Example 1.0.ipa")])

    assert result.exit_code == 0, result.output
    (option,) = [p for p in typer.main.get_command(cli_mod.app).params if "--save-ipa" in p.opts]
    for text in (" ".join(result.stdout.split()), option.help or ""):
        assert "as it was staged" in text or "byte for byte" in text, text
        for claim in ("App Store", "downloaded", "as it came"):
            assert claim.lower() not in text.lower(), (claim, text)


def test_a_relative_path_is_saved_where_it_names(
    cfg, out_dir: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _stage(cfg.cache_dir, "1.0")
    monkeypatch.chdir(out_dir)

    result = _run(["--json", "example", "--save-ipa", "Example.ipa"])

    assert result.exit_code == 0, result.output
    assert (out_dir / "Example.ipa").is_file()
    assert _events(result.stdout, "ipa-saved")[0]["path"] == str(out_dir / "Example.ipa")


def test_cached_ipa_says_this_cli_can_save_the_file(cfg) -> None:
    """The app shows Save IPA… only for a CLI that says so: an older one,
    without `--save-ipa`, leaves `save_ipa` out and the button hidden."""
    _stage(cfg.cache_dir, "1.0")

    result = _run(["--json", "--cached-ipa", "example"])

    (event,) = _events(result.stdout, "cached-ipa")
    assert event["save_ipa"] is True


def test_cached_ipa_offers_nothing_to_save_with_nothing_staged(cfg) -> None:
    result = _run(["--json", "--cached-ipa", "example"])

    (event,) = _events(result.stdout, "cached-ipa")
    assert event["exists"] is False
    assert "save_ipa" not in event


# --- what it refuses -------------------------------------------------------------------


def test_an_encrypted_staged_ipa_is_refused_in_plain_words(cfg, out_dir: Path) -> None:
    _stage(cfg.cache_dir, "1.0", executable=macho(1))
    dest = out_dir / "Example.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 5, result.output
    assert ENCRYPTED in _said(result)
    assert _events(result.stdout, "ipa-saved") == []
    assert list(out_dir.iterdir()) == []


def test_a_dry_run_refuses_an_encrypted_one_too(cfg, out_dir: Path) -> None:
    _stage(cfg.cache_dir, "1.0", executable=macho(1))

    result = _run(["--json", "--dry-run", "example", "--save-ipa", str(out_dir / "Example.ipa")])

    assert result.exit_code == 5, result.output
    assert ENCRYPTED in _said(result)


@pytest.mark.parametrize("executable", [b"#!/bin/sh\necho not a Mach-O\n", b""],
                         ids=["not-a-macho", "empty"])
def test_one_the_cryptid_read_cant_judge_is_saved(cfg, out_dir: Path, executable: bytes) -> None:
    staged = _stage(cfg.cache_dir, "1.0", executable=executable)
    dest = out_dir / "Example.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    assert dest.read_bytes() == staged.read_bytes()


@pytest.mark.parametrize("failure", [
    OSError(errno.EIO, "Input/output error"), zipfile.BadZipFile("bad"),
], ids=["os", "zip"])
def test_a_cryptid_read_that_fails_cant_tell_and_saves(
    cfg, out_dir: Path, monkeypatch: pytest.MonkeyPatch, failure: Exception
) -> None:
    """`describe_ipa` turns a read that fails into `IPAUnusableError`, which
    the save reads as can't tell."""
    staged = _stage(cfg.cache_dir, "1.0")

    def fails(_zf, _app_dir, _executable):
        raise failure

    monkeypatch.setattr(ipa_inspect, "_encrypted_in_place", fails)
    dest = out_dir / "Example.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    assert dest.read_bytes() == staged.read_bytes()
    warnings = [e["line"] for e in _events(result.stdout, "log") if e.get("source") == "warning"]
    assert any("couldn't check whether" in w for w in warnings), warnings


def test_one_with_no_executable_is_saved(cfg, out_dir: Path) -> None:
    """No member at the name Info.plist gives: the read can't say, so it saves."""
    staged = cfg.cache_dir / "com.example.app_1.0.ipa"
    cfg.cache_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(staged, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": "com.example.app", "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "Example",
        }))
    dest = out_dir / "Example.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    assert dest.read_bytes() == staged.read_bytes()


@pytest.mark.parametrize("folder", ["cache_dir", "built_dir"])
def test_grafts_own_folders_are_refused(cfg, folder: str) -> None:
    own: Path = getattr(cfg, folder)
    own.mkdir(parents=True, exist_ok=True)
    _stage(cfg.cache_dir, "1.0")
    before = sorted(p.name for p in own.glob("*.ipa"))

    result = _run(["--json", "example", "--save-ipa", str(own / "Example.ipa")])

    assert result.exit_code == 2, result.output
    assert "Graft's own folder" in _said(result)
    # The cache's read memo (`.ipa-info.json`) is `--cached-ipa`'s too: not a save.
    assert sorted(p.name for p in own.glob("*.ipa")) == before
    assert list(own.glob("*.partial")) == []


def test_its_own_folder_under_another_spelling_is_refused(cfg) -> None:
    """By what the file system says the folder is, as Export judges it (EX2)."""
    _stage(cfg.cache_dir, "1.0")
    upper = cfg.cache_dir.parent / cfg.cache_dir.name.upper()
    if not upper.is_dir():
        pytest.skip("this volume tells letter case apart")

    result = _run(["--json", "example", "--save-ipa", str(upper / "Example.ipa")])

    assert result.exit_code == 2, result.output
    assert "Graft's own folder" in _said(result)


def test_a_missing_staged_ipa_is_refused(cfg, out_dir: Path) -> None:
    result = _run(["--json", "example", "--save-ipa", str(out_dir / "Example.ipa")])

    assert result.exit_code == 4, result.output
    assert "no IPA found for example" in _said(result)
    assert list(out_dir.iterdir()) == []


def test_a_held_build_thats_gone_is_refused_not_swapped_for_another(
    cfg, temp_config_env: Path, out_dir: Path
) -> None:
    _stage(cfg.cache_dir, "1.2.0")
    _hold(temp_config_env, "1.2.0", "800200")

    result = _run(["--json", "example", "--save-ipa", str(out_dir / "Example.ipa")])

    assert result.exit_code == 4, result.output
    assert "800200" in _said(result)
    assert list(out_dir.iterdir()) == []


def test_an_unknown_app_is_a_config_error(cfg, out_dir: Path) -> None:
    result = _run(["--json", "nothing", "--save-ipa", str(out_dir / "Example.ipa")])

    assert result.exit_code == 2, result.output
    assert list(out_dir.iterdir()) == []


def test_an_existing_file_is_refused_without_overwrite(cfg, out_dir: Path) -> None:
    """As Export does: `--overwrite`, not `--force`."""
    _stage(cfg.cache_dir, "1.0")
    dest = out_dir / "Example.ipa"
    dest.write_bytes(b"theirs")

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 2, result.output
    said = _said(result)
    assert "already exists" in said and "--overwrite" in said
    assert dest.read_bytes() == b"theirs"
    assert sorted(p.name for p in out_dir.iterdir()) == ["Example.ipa"]


def test_overwrite_replaces_it(cfg, out_dir: Path) -> None:
    staged = _stage(cfg.cache_dir, "1.0")
    dest = out_dir / "Example.ipa"
    dest.write_bytes(b"theirs")

    result = _run(["--json", "example", "--save-ipa", str(dest), "--overwrite"])

    assert result.exit_code == 0, result.output
    assert dest.read_bytes() == staged.read_bytes()
    assert _events(result.stdout, "ipa-saved")[0]["replaced"] is True


def test_a_file_that_appears_during_the_copy_is_not_replaced(
    cfg, out_dir: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _stage(cfg.cache_dir, "1.0")
    dest = out_dir / "Example.ipa"
    copy = shutil.copyfileobj

    def and_someone_saves_there(src, dst, length=0):
        copy(src, dst, length)
        dest.write_bytes(b"theirs")

    _during_the_write(monkeypatch, shutil, "copyfileobj", and_someone_saves_there)

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 2, result.output
    assert "appeared while the IPA was being saved" in _said(result)
    assert dest.read_bytes() == b"theirs"
    assert sorted(p.name for p in out_dir.iterdir()) == ["Example.ipa"]


def test_a_folder_is_refused(cfg, out_dir: Path) -> None:
    _stage(cfg.cache_dir, "1.0")

    result = _run(["--json", "example", "--save-ipa", str(out_dir)])

    assert result.exit_code == 2, result.output
    assert "is a folder: --save-ipa takes the file to write" in _said(result)
    assert list(out_dir.iterdir()) == []


def test_a_missing_folder_is_refused(cfg, out_dir: Path) -> None:
    _stage(cfg.cache_dir, "1.0")
    dest = out_dir / "not-there" / "Example.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 2, result.output
    assert "no folder" in _said(result)
    assert not dest.parent.exists()


def _not_root() -> None:
    if os.geteuid() == 0:
        pytest.skip("root writes anywhere")


def test_a_read_only_folder_is_said_as_exports_is(cfg, out_dir: Path) -> None:
    _not_root()
    _stage(cfg.cache_dir, "1.0")
    out_dir.chmod(0o555)
    try:
        result = _run(["--json", "example", "--save-ipa", str(out_dir / "Example.ipa")])
    finally:
        out_dir.chmod(0o755)

    assert result.exit_code == 1, result.output
    said = _said(result)
    assert "couldn't write" in said and "choose another folder" in said
    assert list(out_dir.iterdir()) == []


# --- a stop or a failure leaves nothing ------------------------------------------------


def _during_the_write(monkeypatch: pytest.MonkeyPatch, module, name: str, stand_in) -> None:
    """Replace `module.name` only while the save's own write runs."""
    write = cli_mod._write_export

    def scoped(*a, **k):
        with monkeypatch.context() as m:
            m.setattr(module, name, stand_in)
            return write(*a, **k)

    monkeypatch.setattr(cli_mod, "_write_export", scoped)


def test_a_stop_mid_write_leaves_nothing_at_the_destination(
    cfg, out_dir: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _stage(cfg.cache_dir, "1.0")

    def stopped(src, dst, length=0):
        dst.write(src.read(16))
        raise Stopped(15)

    _during_the_write(monkeypatch, shutil, "copyfileobj", stopped)

    result = _run(["--json", "example", "--save-ipa", str(out_dir / "Example.ipa")])

    assert result.exit_code == 143, result.output
    assert list(out_dir.iterdir()) == [], "no file, and no temp file beside it"
    assert _events(result.stdout, "ipa-saved") == []


def test_a_write_that_fails_leaves_nothing_behind(
    cfg, out_dir: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _stage(cfg.cache_dir, "1.0")

    def disk_full(src, dst, length=0):
        dst.write(b"half an IPA")
        raise OSError(errno.ENOSPC, "No space left on device")

    _during_the_write(monkeypatch, shutil, "copyfileobj", disk_full)

    result = _run(["--json", "example", "--save-ipa", str(out_dir / "Example.ipa")])

    assert result.exit_code == 1, result.output
    assert "free some space" in _said(result)
    assert list(out_dir.iterdir()) == []


#: The real CLI, whose copy writes its first MiB and then waits until the test
#: stops the process. `shutil.copyfileobj` is the save's one copy; anything
#: else that called it first would fail the test, not pass it.
_STOP_DRIVER = '''
import os, shutil, sys, time
from pathlib import Path

repo, ready = sys.argv[1:3]
sys.path.insert(0, repo)
from graft_ipa import cli


def copy_then_wait(src, dst, length=0):
    dst.write(src.read(1 << 20))
    dst.flush()
    Path(ready + ".part").write_text("copying")
    os.replace(ready + ".part", ready)
    time.sleep(60)


shutil.copyfileobj = copy_then_wait
sys.exit(cli.app(args=sys.argv[3:], prog_name="graft"))
'''


def test_a_real_stop_mid_write_leaves_nothing_at_the_destination(
    cfg, out_dir: Path, tmp_path: Path
) -> None:
    """End to end, as the app's Stop does it: SIGTERM to a real CLI process
    with its copy under way. The stop must unwind through the write's
    `finally`; Python's default for SIGTERM kills the process where it stands
    and leaves the temp file, hidden, beside the user's."""
    import signal
    import subprocess
    import sys
    import time

    from tests.conftest import REPO_ROOT

    # More than the MiB the stand-in copies, in data that doesn't compress.
    _stage(cfg.cache_dir, "1.0", filler=os.urandom(3 << 20))
    driver = tmp_path / "driver" / "stop_mid_save.py"
    driver.parent.mkdir()
    driver.write_text(_STOP_DRIVER)
    ready = tmp_path / "copying"
    dest = out_dir / "Example.ipa"
    proc = subprocess.Popen(
        [sys.executable, str(driver), str(REPO_ROOT), str(ready),
         "--json", "example", "--save-ipa", str(dest)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, cwd=REPO_ROOT,
        env=dict(os.environ),
    )
    try:
        deadline = time.monotonic() + 20
        while not ready.exists():
            if proc.poll() is not None:
                pytest.fail(f"the CLI exited {proc.returncode} before copying: {proc.stderr.read()}")
            if time.monotonic() > deadline:
                pytest.fail("the copy never started")
            time.sleep(0.02)
        partial = [p for p in out_dir.iterdir() if p.name.endswith(".partial")]
        assert partial and partial[0].stat().st_size > 0, "premise: the temp file is part written"

        proc.send_signal(signal.SIGTERM)
        stdout, stderr = proc.communicate(timeout=15)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.communicate()

    assert proc.returncode == 143, stderr
    assert list(out_dir.iterdir()) == [], "no file, and no temp file beside it"
    assert "ipa-saved" not in stdout


# --- a dry run -------------------------------------------------------------------------


def test_a_dry_run_says_which_file_and_where_and_writes_nothing(cfg, out_dir: Path) -> None:
    staged = _stage(cfg.cache_dir, "1.0")
    dest = out_dir / "Example.ipa"

    result = _run(["--dry-run", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    said = " ".join(result.stdout.split())
    assert "would save" in said and str(staged) in said and str(dest) in said
    assert list(out_dir.iterdir()) == []


def test_a_dry_run_under_json(cfg, out_dir: Path) -> None:
    staged = _stage(cfg.cache_dir, "1.0")
    dest = out_dir / "Example.ipa"

    result = _run(["--json", "--dry-run", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    (saved,) = _events(result.stdout, "ipa-saved")
    assert saved["dry_run"] is True
    assert saved["source"] == str(staged) and saved["path"] == str(dest)
    assert saved["size"] == staged.stat().st_size
    assert saved["sha256"] is None, "a dry run reads no more than it needs"
    assert list(out_dir.iterdir()) == []


def test_a_dry_run_still_refuses_an_existing_file(cfg, out_dir: Path) -> None:
    _stage(cfg.cache_dir, "1.0")
    dest = out_dir / "Example.ipa"
    dest.write_bytes(b"theirs")

    result = _run(["--json", "--dry-run", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 2, result.output
    assert dest.read_bytes() == b"theirs"


# --- it changes nothing in Graft -------------------------------------------------------


def test_it_changes_nothing_in_graft(cfg, temp_config_env: Path, out_dir: Path) -> None:
    _stage(cfg.cache_dir, "1.0")
    _stage(cfg.cache_dir, "2.0")
    config_before = temp_config_env.read_bytes()
    staged_before = {p.name: p.read_bytes() for p in cfg.cache_dir.glob("*.ipa")}

    result = _run(["--json", "example", "--save-ipa", str(out_dir / "Example.ipa")])

    assert result.exit_code == 0, result.output
    assert temp_config_env.read_bytes() == config_before
    assert {p.name: p.read_bytes() for p in cfg.cache_dir.glob("*.ipa")} == staged_before
    assert not (cfg.state_dir / "log.sqlite").exists(), "no build history"
    assert not cfg.built_dir.exists() or list(cfg.built_dir.iterdir()) == []


# --- the verb --------------------------------------------------------------------------


@pytest.mark.parametrize("apps", [[], ["example", "other"]])
def test_the_verb_needs_exactly_one_app(cfg, out_dir: Path, apps: list[str]) -> None:
    result = _run(["--json", "--save-ipa", str(out_dir / "Example.ipa"), *apps])

    assert result.exit_code == 64, result.output
    said = _said(result)
    assert "usage: graft APP --save-ipa PATH" in said and "one app" in said
    assert result.stdout == ""


@pytest.mark.parametrize(
    ("extra", "named"),
    [
        (["--device", "UDID1"], "--device"),
        (["--skip-install"], "--skip-install"),
        (["--skip-decrypt-check"], "--skip-decrypt-check"),
    ],
)
def test_the_verb_refuses_what_a_save_would_ignore(
    cfg, out_dir: Path, extra: list[str], named: str
) -> None:
    _stage(cfg.cache_dir, "1.0")

    result = _run(["--json", "example", "--save-ipa", str(out_dir / "Example.ipa"), *extra])

    assert result.exit_code == 2, result.output
    said = _said(result)
    assert named in said and "not valid with --save-ipa" in said
    assert list(out_dir.iterdir()) == []


def test_two_verbs_are_refused(cfg, out_dir: Path) -> None:
    _stage(cfg.cache_dir, "1.0")

    result = _run(["--json", "example", "--save-ipa", str(out_dir / "a.ipa"),
                   "--export-ipa", str(out_dir / "b.ipa")])

    assert result.exit_code == 2, result.output
    assert "can't run in one command" in _said(result)
    assert list(out_dir.iterdir()) == []


def test_describe_publishes_the_flag_and_the_event(describe_proc) -> None:
    contract = json.loads(describe_proc.stdout)
    assert "--save-ipa" in contract["flags"]
    assert "ipa-saved" in contract["events"]


# --- review of 2.5.1 ---------------------------------------------------------------------


def test_an_ipa_staged_before_staging_took_the_account_data_out_is_saved_without_it(
    cfg, out_dir: Path
) -> None:
    """Graft 1.0 staged IPAs with the buyer's iTunesMetadata.plist and SC_Info
    still in them. A build heals one first (`_without_account_data`); a save
    does too, so the file it writes identifies nobody, as the page says."""
    from tests.test_account_data_stripping import account_ipa, assert_identifies_nobody

    staged = account_ipa(cfg.cache_dir / "com.example.app_1.0.ipa", version="1.0", cryptid=0)
    dest = out_dir / "Example 1.0.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    assert_identifies_nobody(dest)
    assert_identifies_nobody(staged)
    warnings = [e["line"] for e in _events(result.stdout, "log") if e.get("source") == "warning"]
    assert any("Apple ID" in w for w in warnings), warnings
    (saved,) = _events(result.stdout, "ipa-saved")
    assert saved["sha256"] == hashlib.sha256(dest.read_bytes()).hexdigest()
    assert saved["size"] == dest.stat().st_size


def test_a_dry_run_leaves_an_ipa_with_account_data_alone(cfg, out_dir: Path) -> None:
    from tests.test_account_data_stripping import account_ipa

    staged = account_ipa(cfg.cache_dir / "com.example.app_1.0.ipa", version="1.0", cryptid=0)
    before = staged.read_bytes()

    result = _run(["--json", "example", "--save-ipa", str(out_dir / "x.ipa"), "--dry-run"])

    assert result.exit_code == 0, result.output
    assert staged.read_bytes() == before
    assert list(out_dir.iterdir()) == []


def test_an_ipa_whose_encryption_cant_be_read_is_saved_with_a_warning(cfg, out_dir: Path) -> None:
    """The bounded read can't judge a main binary that isn't a Mach-O. Save
    has no later check, as a build does, so it says it couldn't tell."""
    _stage(cfg.cache_dir, "1.0", executable=b"not a mach-o")
    dest = out_dir / "Example 1.0.ipa"

    result = _run(["--json", "example", "--save-ipa", str(dest)])

    assert result.exit_code == 0, result.output
    assert dest.exists()
    warnings = [e["line"] for e in _events(result.stdout, "log") if e.get("source") == "warning"]
    assert any("couldn't check whether" in w and "encrypted" in w for w in warnings), warnings


def test_a_missing_folder_is_said_in_saves_words(cfg, tmp_path: Path) -> None:
    _stage(cfg.cache_dir, "1.0")

    result = _run(["example", "--save-ipa", str(tmp_path / "nowhere" / "x.ipa")])

    assert result.exit_code == 2, result.output
    assert "to save into" in _said(result)
    assert "export" not in _said(result)
