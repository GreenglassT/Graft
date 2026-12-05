"""Adding an app from an IPA in one command (`--add-app-manual --provide-ipa`),
and `--hold`, which holds an app at the IPA just staged for it. End to end
through the CLI, against the fake tools: the events, the exit status, the
hint, config.yaml and the cache."""

from __future__ import annotations

import errno
import json
import os
import plistlib
import stat
import zipfile
from pathlib import Path

import pytest
import yaml
from typer.testing import CliRunner

from graft_ipa import appstore, host, itunes, provide_ipa
from graft_ipa import cli as cli_mod
from graft_ipa.config import load_config
from graft_ipa.errors import IPAValidationError
from tests.appstore_fakes import FakeTools, itunes_offline, macho


@pytest.fixture(autouse=True)
def _no_price_lookup(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(itunes, "lookup_by_bundle_id", itunes_offline)


@pytest.fixture
def fakes(tmp_path: Path) -> FakeTools:
    return FakeTools(tmp_path / "tools")


@pytest.fixture
def config(temp_config_env: Path, fakes: FakeTools) -> Path:
    raw = yaml.safe_load(temp_config_env.read_text())
    raw["appstore"] = fakes.appstore_section()
    temp_config_env.write_text(yaml.safe_dump(raw, sort_keys=False))
    return temp_config_env


@pytest.fixture
def cache_dir(config: Path) -> Path:
    return load_config(config).cache_dir


def _run(args: list[str]):
    return CliRunner().invoke(cli_mod.app, args)


def _events(result) -> list[dict]:
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def _types(result) -> list[str]:
    return [e["type"] for e in _events(result)]


def _said(result) -> str:
    """stderr with every space and fold gone: Rich wraps long paths anywhere."""
    return "".join(result.stderr.split())


def _ipa(path: Path, *, bundle_id: str = "com.example.other", version: str = "21.16.2",
         name: str = "Other", encrypted: bool = False) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("Payload/App.app/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": bundle_id, "CFBundleShortVersionString": version,
            "CFBundleVersion": version, "CFBundleDisplayName": name, "CFBundleExecutable": "App",
        }))
        zf.writestr("Payload/App.app/App", macho(1 if encrypted else 0))
    return path


def _with_link(path: Path, target: str, name: str = "Payload/App.app/escape") -> Path:
    """`path` with a link entry (mode S_IFLNK) pointing at `target`."""
    with zipfile.ZipFile(path, "a") as zf:
        info = zipfile.ZipInfo(name)
        info.external_attr = (stat.S_IFLNK | 0o777) << 16
        zf.writestr(info, target)
    return path


# --- --provide-ipa --hold -----------------------------------------------------


def test_hold_holds_the_app_at_the_staged_version(config: Path, cache_dir: Path, tmp_path: Path) -> None:
    _ipa(cache_dir / "com.example.app_21.16.2.ipa", bundle_id="com.example.app")
    drop = _ipa(tmp_path / "Example.ipa", bundle_id="com.example.app", version="21.9.0", name="Example")

    result = _run(["--json", "--provide-ipa", str(drop), "--app", "example", "--hold"])

    assert result.exit_code == 0, result.output
    assert _types(result)[-2:] == ["ipa-provided", "appstore-hold"]
    hold = _events(result)[-1]
    assert (hold["version"], hold["version_id"], hold["previous"]) == ("21.9.0", None, None)
    assert load_config(config).get_app("example").preferred_version == "21.9.0"


def test_a_hold_is_never_written_for_an_ipa_that_wasnt_staged(config: Path, tmp_path: Path) -> None:
    drop = _ipa(tmp_path / "Other.ipa")  # another bundle id: --provide-ipa refuses it

    result = _run(["--json", "--provide-ipa", str(drop), "--app", "example", "--hold"])

    assert result.exit_code == 14
    assert "appstore-hold" not in _types(result)
    assert load_config(config).get_app("example").preferred_version == "latest"


def test_hold_beside_a_verb_that_ignores_it_is_refused(config: Path) -> None:
    result = _run(["--json", "--staged-ipas", "--hold"])

    assert result.exit_code == 2, result.output


# --- --add-app-manual --provide-ipa -------------------------------------------


def test_the_app_comes_from_the_ipa_and_the_ipa_is_staged_for_it(
    config: Path, cache_dir: Path, tmp_path: Path
) -> None:
    drop = _ipa(tmp_path / "Downloads" / "Other.ipa")

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 0, result.output
    assert _types(result) == ["app-added", "ipa-provided"]
    added, provided = _events(result)
    assert (added["name"], added["bundle_id"], added["display_name"]) == ("other", "com.example.other", "Other")
    assert provided["app"] == "other"
    assert (cache_dir / "com.example.other_21.16.2.ipa").is_file()
    assert load_config(config).get_app("other").bundle_id == "com.example.other"


def test_a_taken_name_gets_the_next_one_and_the_ipa_follows_it(config: Path, tmp_path: Path) -> None:
    drop = _ipa(tmp_path / "Example.ipa", name="Example")  # `example` is com.example.app's

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 0, result.output
    added, provided = (e for e in _events(result) if e["type"] in ("app-added", "ipa-provided"))
    assert added["name"] == provided["app"] == "example_2"


def test_an_encrypted_ipa_is_decrypted_then_staged_for_the_new_app(
    config: Path, cache_dir: Path, fakes: FakeTools, tmp_path: Path
) -> None:
    fakes.set(decrypted_ipa=str(_ipa(tmp_path / "fixtures" / "decrypted.ipa")))
    drop = _ipa(tmp_path / "Downloads" / "Other.ipa", encrypted=True)

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 0, result.output
    assert _types(result) == [
        "app-added", "appstore-stage", "appstore-decrypted", "appstore-stage", "ipa-provided",
    ]


@pytest.mark.parametrize(("extra", "code"), [
    (lambda d: ["--provide-ipa", str(d / "missing.ipa")], 14),
    (lambda d: ["--provide-ipa", str(_ipa(d / "Other.zip"))], 14),
    (lambda d: ["--provide-ipa", str(_ipa(d / "Other.ipa")), "--bundle-id", "com.example.third"], 14),
    (lambda d: ["--provide-ipa", str(_ipa(d / "Other.ipa")), "--app", "example"], 2),
    (lambda d: ["--allow-unverified", "--name", "x", "--bundle-id", "com.example.x"], 2),
    (lambda d: ["--hold", "--name", "x", "--bundle-id", "com.example.x"], 2),
    (lambda d: ["--provide-ipa", str(_ipa(d / "Other.ipa", bundle_id="com.example.other "))], 14),
    (lambda d: ["--provide-ipa", str(_with_link(_ipa(d / "Other.ipa"), "/etc"))], 14),
], ids=["missing", "not-an-ipa", "other-bundle-id", "stray-app", "unverified-alone", "hold-alone",
        "padded-bundle-id", "absolute-link"])
def test_everything_refusable_is_refused_before_config_yaml_changes(
    config: Path, tmp_path: Path, extra, code: int
) -> None:
    """The first case is the regression: this pair used to add the app, exit 0
    and never look at the file."""
    before = config.read_bytes()

    result = _run(["--json", "--add-app-manual", *extra(tmp_path)])

    assert result.exit_code == code, result.output
    assert "app-added" not in _types(result)
    assert config.read_bytes() == before


def test_an_encrypted_ipa_this_mac_cant_decrypt_is_refused_before_the_add(
    config: Path, fakes: FakeTools, tmp_path: Path
) -> None:
    (fakes.models / "enrollment.bin").unlink()
    before = config.read_bytes()

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(_ipa(tmp_path / "Other.ipa", encrypted=True))])

    assert result.exit_code == 20
    assert config.read_bytes() == before
    assert fakes.calls("unfairplay") == []


def test_on_an_intel_mac_it_says_a_decrypted_copy_is_needed(
    config: Path, fakes: FakeTools, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    (fakes.models / "enrollment.bin").unlink()
    monkeypatch.setattr(host, "_sysctl_arm64", lambda: 0)

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(_ipa(tmp_path / "Other.ipa", encrypted=True))])

    assert result.exit_code == 20
    assert "needsanApplesiliconMac" in _said(result)
    assert "decrypted" in _said(result)


def test_a_decrypt_that_fails_after_the_add_says_the_app_is_there(
    config: Path, fakes: FakeTools, tmp_path: Path
) -> None:
    fakes.set(decrypt_error="no key for this app")
    drop = _ipa(tmp_path / "Other.ipa", encrypted=True)

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 20, result.output
    assert load_config(config).get_app("other").bundle_id == "com.example.other"
    assert "otherwasadded,butitsIPAwasn'tstaged" in _said(result)
    assert f"--provide-ipa{drop}--appother" in _said(result)


def test_a_bundle_id_already_in_graft_adds_a_second_entry_with_a_warning(config: Path, tmp_path: Path) -> None:
    drop = _ipa(tmp_path / "Example.ipa", bundle_id="com.example.app", name="Example")

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 0, result.output
    assert "com.example.appisalreadyinGraftasexample" in _said(result)
    assert f"--provide-ipa{drop}--appexample" in _said(result)


def test_hold_holds_the_new_app_when_builds_would_pick_a_newer_copy(
    config: Path, cache_dir: Path, tmp_path: Path
) -> None:
    _ipa(cache_dir / "com.example.other_21.16.2.ipa")
    drop = _ipa(tmp_path / "Other.ipa", version="21.9.0")

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop), "--hold"])

    assert result.exit_code == 0, result.output
    assert _types(result)[-1] == "appstore-hold"
    assert load_config(config).get_app("other").preferred_version == "21.9.0"


def test_validate_ipa_runs_before_the_add(
    config: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Review B1(a): `--provide-ipa`'s own check (its exact bundle id rule,
    2.4.1's link guard) refuses before config.yaml is written, whatever
    `describe_ipa` let through."""
    def refuse(path: Path, expected: str) -> None:
        raise IPAValidationError("refused by validate_ipa")

    monkeypatch.setattr(provide_ipa, "validate_ipa", refuse)
    before = config.read_bytes()

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(_ipa(tmp_path / "Other.ipa"))])

    assert result.exit_code == 14, result.output
    assert "refusedbyvalidate_ipa" in _said(result)
    assert config.read_bytes() == before


def test_a_full_disk_after_the_add_still_says_the_app_is_there(
    config: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Review S1: `presented` swaps a full disk's message for OUT_OF_SPACE,
    and the sentence must survive that."""
    def full_disk(source: Path, final: Path, **_: object) -> list[str]:
        raise IPAValidationError(
            f"failed to copy IPA into {final.parent}: {OSError(errno.ENOSPC, os.strerror(errno.ENOSPC))}",
        )

    monkeypatch.setattr(provide_ipa, "stage", full_disk)

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(_ipa(tmp_path / "Other.ipa"))])

    assert result.exit_code == 14, result.output
    assert "otherwasadded,butitsIPAwasn'tstaged:YourMacisoutofdiskspace" in _said(result)
    assert load_config(config).get_app("other").bundle_id == "com.example.other"


def test_a_reader_that_hangs_up_mid_stage_ends_quietly_not_as_a_staging_failure(
    config: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """A closed stdout is the error boundary's (exit 141, nothing said), not
    "its IPA wasn't staged" written to the pipe that's gone."""
    def hung_up(source: Path, final: Path, **_: object) -> list[str]:
        raise BrokenPipeError(errno.EPIPE, os.strerror(errno.EPIPE))

    monkeypatch.setattr(provide_ipa, "stage", hung_up)
    monkeypatch.setattr(cli_mod, "_hung_up", lambda stream: True)

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(_ipa(tmp_path / "Other.ipa"))])

    assert result.exit_code == 141, result.output
    assert "wasn'tstaged" not in _said(result)


def test_a_broken_pipe_from_elsewhere_still_says_the_app_is_there(
    config: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def hung_up(source: Path, final: Path, **_: object) -> list[str]:
        raise BrokenPipeError(errno.EPIPE, os.strerror(errno.EPIPE))

    monkeypatch.setattr(provide_ipa, "stage", hung_up)

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(_ipa(tmp_path / "Other.ipa"))])

    assert result.exit_code == 1, result.output
    assert "otherwasadded,butitsIPAwasn'tstaged" in _said(result)


def test_an_error_graft_has_no_words_for_still_says_the_app_is_there(
    config: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def damaged(_ipa_path: Path) -> bool:
        raise zipfile.BadZipFile("Bad CRC-32 for file 'Payload/App.app/App'")

    monkeypatch.setattr(appstore, "main_binary_encrypted", damaged)

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(_ipa(tmp_path / "Other.ipa"))])

    assert result.exit_code == 1, result.output
    assert "otherwasadded,butitsIPAwasn'tstaged:BadZipFile:BadCRC-32" in _said(result)


def test_a_refusal_whose_hint_names_the_retry_isnt_given_a_second_one(
    config: Path, fakes: FakeTools, tmp_path: Path
) -> None:
    """`_decrypt`'s unverified refusal already says `graft --provide-ipa …
    --allow-unverified`; the hint isn't prefixed with a second command."""
    fakes.set(plaintext_verified=False, decrypted_ipa=str(_ipa(tmp_path / "fixtures" / "decrypted.ipa")))

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(_ipa(tmp_path / "Other.ipa", encrypted=True))])

    assert result.exit_code == 20, result.output
    assert "otherwasadded,butitsIPAwasn'tstaged" in _said(result)
    assert _said(result).count("--provide-ipa") == 1


def test_a_bundle_id_in_graft_in_other_case_isnt_offered_as_that_apps_ipa(config: Path, tmp_path: Path) -> None:
    """`--provide-ipa` stages by the exact bundle id: the warning mustn't
    suggest giving this file to an app whose id differs in case."""
    drop = _ipa(tmp_path / "Example.ipa", bundle_id="COM.Example.App", name="Example")

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 0, result.output
    said = _said(result)
    assert "otherlettercase" in said and "--provide-ipa" not in said


def test_the_retry_after_a_failed_staging_keeps_hold_and_allow_unverified(
    config: Path, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    def full_disk(source: Path, final: Path, **_: object) -> list[str]:
        raise IPAValidationError(
            f"failed to copy IPA into {final.parent}: {OSError(errno.ENOSPC, os.strerror(errno.ENOSPC))}",
        )

    monkeypatch.setattr(provide_ipa, "stage", full_disk)
    drop = _ipa(tmp_path / "Other.ipa")

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop), "--hold"])

    assert result.exit_code == 14, result.output
    assert f"--provide-ipa{drop}--appother--hold" in _said(result)


def test_the_add_says_the_ipas_own_words_without_their_escapes(config: Path, tmp_path: Path) -> None:
    """The name and version are whoever made the IPA's: printed in Terminal by
    the add, the staging and the hold, an escape in them would reset the
    terminal or hide what follows (the review of the CLI half). Each span
    goes through `cli.escape`."""
    drop = tmp_path / "Other.ipa"
    with zipfile.ZipFile(drop, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("Payload/App.app/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": "com.example.other", "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1", "CFBundleDisplayName": "Ot\x1bcher", "CFBundleExecutable": "App",
        }, fmt=plistlib.FMT_BINARY))
        zf.writestr("Payload/App.app/App", macho(0))

    result = _run(["--add-app-manual", "--provide-ipa", str(drop), "--hold"])

    assert result.exit_code == 0, result.output
    assert "\x1b" not in result.output, repr(result.output)


def test_a_version_with_a_control_character_is_refused_before_the_add(config: Path, tmp_path: Path) -> None:
    """It names the staged file (`<bundle id>_<version>.ipa`), and every line
    that prints the name would carry it."""
    drop = tmp_path / "Other.ipa"
    with zipfile.ZipFile(drop, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("Payload/App.app/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": "com.example.other", "CFBundleShortVersionString": "1.0\x1b[8m",
            "CFBundleVersion": "1", "CFBundleDisplayName": "Other", "CFBundleExecutable": "App",
        }, fmt=plistlib.FMT_BINARY))
        zf.writestr("Payload/App.app/App", macho(0))
    before = config.read_bytes()

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 14, result.output
    assert config.read_bytes() == before



def test_an_ipa_whose_staged_name_is_another_apps_is_refused_before_the_add(
    config: Path, cache_dir: Path, tmp_path: Path
) -> None:
    """com.example.app 21.16.2 is staged: COM.Example.App 21.16.2 would land
    on its file (this Mac compares names regardless of case), so nothing is
    added and the other app's IPA stays (the security pass on intake)."""
    theirs = _ipa(cache_dir / "com.example.app_21.16.2.ipa", bundle_id="com.example.app")
    before = theirs.read_bytes()
    config_before = config.read_text()
    drop = _ipa(tmp_path / "Example.ipa", bundle_id="COM.Example.App", name="Example")

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 14, result.output
    assert "app-added" not in _types(result)
    assert config.read_text() == config_before
    assert theirs.read_bytes() == before



MARKUP_VERSION = "2.0[link=x-apple.systempreferences:x]click[@x(]"


def test_provide_and_cached_ipa_print_the_ipas_text_as_it_is(
    config: Path, cache_dir: Path, tmp_path: Path
) -> None:
    """`--provide-ipa`'s and `--cached-ipa`'s lines name the staged file,
    whose name carries the IPA's version: printed as text, never as Rich
    markup (the security pass on intake)."""
    drop = _ipa(tmp_path / "Example.ipa", bundle_id="com.example.app", version=MARKUP_VERSION)
    staged = f"com.example.app_{MARKUP_VERSION}.ipa"

    provided = _run(["--provide-ipa", str(drop), "--app", "example"])
    cached = _run(["--cached-ipa", "example"])

    for result in (provided, cached):
        assert result.exit_code == 0, result.output
        said = "".join(result.stdout.split())
        assert said.count(staged) == 2, said  # the name, and the path's last part
        assert "\x1b]8" not in said



def test_an_ipa_with_a_huge_name_adds_an_app_with_a_short_key_and_name(
    config: Path, tmp_path: Path
) -> None:
    drop = _ipa(tmp_path / "Example.ipa", name="Example " * 100_000)

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 0, result.output
    added = _events(result)[0]
    from graft_ipa.config import MAX_APP_KEY
    from graft_ipa.ipa_inspect import MAX_NAME
    assert len(added["name"]) <= MAX_APP_KEY
    assert len(load_config(config).get_app(added["name"]).cyan.display_name) <= MAX_NAME
