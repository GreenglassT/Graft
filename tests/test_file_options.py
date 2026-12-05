"""The options that take a file the person chose: Graft checks the file, never
Click (the 2.6 hands-on's F2).

Typer's `Path` options have Click check that the file is readable. One that
isn't was refused as a usage error, exit 2 in Click's words, before Graft ran,
and the app reads exit 2 with no `error:` line of Graft's as a CLI too old to
know `--inspect-ipa`: an IPA without read permission dropped on From IPA fell
back to Manual, and Graft's own `not-allowed` line was never reached.
"""

from __future__ import annotations

import json
import plistlib
import zipfile
from collections.abc import Callable
from pathlib import Path

import pytest
import typer
from typer.testing import CliRunner

from graft_ipa import cli as cli_mod

#: What Click says when it checks a path itself.
CLICK_WORDS = ("Invalid value for", "is not readable", "does not exist")


def _ipa(path: Path) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    info = {
        "CFBundleIdentifier": "com.example.app", "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "1", "CFBundleDisplayName": "Example", "CFBundleExecutable": "App",
    }
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/App.app/Info.plist", plistlib.dumps(info))
        zf.writestr("Payload/App.app/App", b"\0")
    return path


@pytest.fixture
def unreadable(request: pytest.FixtureRequest) -> Callable[[Path], Path]:
    """`chmod 000` on a file in tmp_path, put back by a finalizer, so pytest
    can clean tmp_path up whatever the test did."""

    def make(path: Path) -> Path:
        path.chmod(0)
        request.addfinalizer(lambda: path.chmod(0o600))
        return path

    return make


def _run(args: list[str]):
    return CliRunner().invoke(cli_mod.app, args)


def _events(result) -> list[dict]:
    return [json.loads(line) for line in result.stdout.splitlines() if line.startswith("{")]


def _not_clicks(result) -> None:
    said = result.stdout + result.stderr
    assert not any(words in said for words in CLICK_WORDS), said


def _path_options() -> dict[str, object]:
    """Each `Path` option's declaration (`OptionInfo`), by flag: what the
    Typer this CLI runs (0.29, which carries its own Click, as the bundle
    does) checks a path by (`typer._param_types`)."""
    found = {}
    for param in typer.main.get_command(cli_mod.app).params:
        described = getattr(param, "type_descriptor", None)
        if described is not None and described.annotation is Path:
            found[param.opts[0]] = described.parameter_info
    return found


def test_no_path_option_lets_click_check_the_file() -> None:
    """Every `Path` option, today's and any added later: no readability,
    existence, folder or file check of Click's, and the path as given."""
    paths = _path_options()

    assert {"--config", "--provide-ipa", "--inspect-ipa"} <= set(paths)
    for flag, info in paths.items():
        checks = (info.exists, info.readable, info.writable, info.file_okay, info.dir_okay, info.resolve_path)
        assert checks == (False, False, False, True, True, False), flag


def test_an_unreadable_ipa_is_ipa_info_not_allowed_then_exit_14(
    temp_config_env: Path, tmp_path: Path, unreadable
) -> None:
    drop = unreadable(_ipa(tmp_path / "Downloads" / "Example.ipa"))

    result = _run(["--json", "--inspect-ipa", str(drop)])

    assert result.exit_code == 14, result.output
    (event,) = _events(result)
    assert (event["type"], event["ok"], event["reason"]) == ("ipa-info", False, "not-allowed")
    assert event["message"] == f"macOS didn't let Graft read {drop}"
    assert "error: macOS didn't let Graft read" in result.stderr
    _not_clicks(result)


def test_provide_ipa_says_an_unreadable_file_in_graft_words(
    temp_config_env: Path, tmp_path: Path, unreadable
) -> None:
    """Graft's check, not a PermissionError it has no words for (exit 1)."""
    drop = unreadable(_ipa(tmp_path / "Downloads" / "Example.ipa"))

    result = _run(["--json", "--provide-ipa", str(drop), "--app", "example"])

    assert result.exit_code == 14, result.output
    assert "error: macOS didn't let Graft read" in result.stderr
    assert "your user can't read" in " ".join(result.stderr.split()), "the permissions hint"
    assert "PermissionError" not in result.stderr
    _not_clicks(result)


def test_adding_an_app_from_an_unreadable_ipa_says_so_and_adds_nothing(
    temp_config_env: Path, tmp_path: Path, unreadable
) -> None:
    drop = unreadable(_ipa(tmp_path / "Downloads" / "Other.ipa"))
    before = temp_config_env.read_bytes()

    result = _run(["--json", "--add-app-manual", "--provide-ipa", str(drop)])

    assert result.exit_code == 14, result.output
    assert "error: macOS didn't let Graft read" in result.stderr
    assert temp_config_env.read_bytes() == before
    _not_clicks(result)


def test_an_unreadable_config_is_a_config_error_in_graft_words(
    temp_config_env: Path, unreadable
) -> None:
    config = unreadable(temp_config_env)

    result = _run(["--json", "--config", str(config), "--list"])

    assert result.exit_code == 2, result.output
    assert result.stderr.startswith("error: can't read"), result.stderr
    _not_clicks(result)


@pytest.mark.parametrize(("args", "code", "said"), [
    (["--inspect-ipa", "{ipa}"], 14, "error: no file at"),
    (["--provide-ipa", "{ipa}", "--app", "example"], 14, "error: file not found:"),
    (["--add-app-manual", "--provide-ipa", "{ipa}"], 14, "error: no file at"),
    (["--config", "{config}", "--list"], 2, "error: config file not found at"),
])
def test_a_missing_file_is_graft_s_to_say(
    temp_config_env: Path, tmp_path: Path, args: list[str], code: int, said: str
) -> None:
    gone = {"{ipa}": str(tmp_path / "Gone.ipa"), "{config}": str(tmp_path / "gone" / "config.yaml")}

    result = _run(["--json", *(gone.get(a, a) for a in args)])

    assert result.exit_code == code, result.output
    assert result.stderr.startswith(said), result.stderr
    _not_clicks(result)


# --- the signing .p12 `--set-settings --signing-cert` names -------------------------
#
# A `str` option Click never checked, and a path `set_settings` stores without
# reading, by design: `--check` is what reports a missing one. An unreadable
# one passed `--check` and then failed the build as a PermissionError, which
# Graft has no words for (exit 1).


def test_check_says_an_unreadable_signing_cert_isnt_usable(tmp_path: Path, unreadable) -> None:
    from graft_ipa import preflight

    from .test_signer import make_cfg

    cfg = make_cfg(tmp_path)
    unreadable(cfg.signing.cert)

    (row,) = [r for r in preflight.check_signing_files(cfg) if r.name == "signing.cert (.p12)"]

    assert row.ok is False
    assert row.detail == f"macOS didn't let Graft read the signing cert {cfg.signing.cert}"
    assert "your user can't read" in row.hint


def test_a_readable_signing_cert_still_passes_check(tmp_path: Path) -> None:
    from graft_ipa import preflight

    from .test_signer import make_cfg

    cfg = make_cfg(tmp_path)

    (row,) = [r for r in preflight.check_signing_files(cfg) if r.name == "signing.cert (.p12)"]

    assert (row.ok, row.detail) == (True, str(cfg.signing.cert))


def test_a_build_says_an_unreadable_signing_cert_before_it_signs(
    tmp_path: Path, unreadable, monkeypatch: pytest.MonkeyPatch
) -> None:
    from unittest.mock import patch

    from graft_ipa import signer
    from graft_ipa.errors import SigningError

    from .test_signer import make_cfg

    cfg = make_cfg(tmp_path)
    monkeypatch.setenv("TEST_P12_PASS", "supersecret")
    unreadable(cfg.signing.cert)

    with patch.object(signer.subprocess, "run", side_effect=AssertionError("zsign ran")), \
            pytest.raises(SigningError) as caught:
        signer.run_zsign(cfg, tmp_path / "in.ipa", tmp_path / "out.ipa")

    assert caught.value.message == f"macOS didn't let Graft read the signing cert {cfg.signing.cert}"
    assert caught.value.exit_code == 7
    assert "your user can't read" in (caught.value.hint or "")
