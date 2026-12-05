"""A failed dump's `decrypt-failed` event, and the retry the app keys on.

The Decrypt card offers one retry, Drop them anyway and retry, for the one
failure a second run of the same dump can fix: app extensions left encrypted,
which this dump was told to keep, or which the app can't work without. The app
used to find it by looking for `--keep-encrypted-extensions` or
`--strip-encrypted-extensions` in the error text, so a hint couldn't name the
button without losing it. Now the CLI says it as a stable word, `retry`, in its
own event, and the hint can say the button in plain words; Terminal's run,
without --json, still names the flag (`DecryptError.cli_hint`).

`retry`'s values are pinned from both sides, as the SSH reasons are: here
against `CLIContract.DecryptRetry`, and `DecryptRetryContractTests` reads them
from this side.
"""

from __future__ import annotations

import io
import json
import plistlib
from pathlib import Path
from types import SimpleNamespace

import pytest

from graft_ipa import cli, ipa_inspect
from graft_ipa.dump import base, diagnose, result
from graft_ipa.dump import flow as dump_flow
from graft_ipa.dump.backends import frida_ios_dump
from graft_ipa.dump.base import (
    BAGBAK,
    FRIDA,
    DecryptError,
    DecryptResult,
    Narration,
    StillEncryptedError,
)
from graft_ipa.json_output import EVENT_TYPES, JsonEmitter
from tests.test_appstore_contract_pins import _swift_enum
from tests.test_decrypt_check_keys import _flags_in
from tests.test_dump_diagnose import FACTS

APP = "com.example.app"
UDID = "PLACEHOLDER-DEVICE"

STRIP = "--strip-encrypted-extensions"
KEEP = "--keep-encrypted-extensions"
DROP_AND_RETRY = _swift_enum("DecryptLabel")["dropAndRetry"]


# --- the words, pinned from this side ------------------------------------------


def test_the_retry_reasons_are_the_words_the_app_reads() -> None:
    assert base.RETRY_STRIP_EXTENSIONS == _swift_enum("DecryptRetry")["stripExtensions"]


def test_the_app_has_exactly_these_retries() -> None:
    """From the Swift side too: a word the CLI can no longer send is a case
    the app keeps for nothing, and one it sends that the app lacks offers
    nothing."""
    assert set(_swift_enum("DecryptRetry").values()) == base.RETRIES


def test_the_hint_names_the_button_as_the_card_spells_it() -> None:
    assert result.DROP_AND_RETRY == DROP_AND_RETRY


def test_the_event_is_registered() -> None:
    assert "decrypt-failed" in EVENT_TYPES


# --- what a failed dump says -----------------------------------------------------


def _app_with_one_extension(out_dir: Path, point: str, name: str) -> DecryptResult:
    root = Path(out_dir) / "extracted"
    app = root / "Payload/X.app"
    (app / f"PlugIns/{name}.appex").mkdir(parents=True)
    (app / "X").write_bytes(b"\xcf\xfa\xed\xfe" + b"\x00" * 64)
    (app / f"PlugIns/{name}.appex/{name}").write_bytes(b"\xcf\xfa\xed\xfe" + b"\x00" * 64)
    with (app / "Info.plist").open("wb") as fh:
        plistlib.dump({"CFBundleIdentifier": APP, "CFBundleExecutable": "X",
                       "CFBundleShortVersionString": "1.0"}, fh)
    with (app / f"PlugIns/{name}.appex/Info.plist").open("wb") as fh:
        plistlib.dump({"NSExtension": {"NSExtensionPointIdentifier": point}}, fh)
    ipa = Path(out_dir) / "made.ipa"
    ipa_inspect.repack_ipa(root, ipa)
    return DecryptResult(ipa_path=ipa, bundle_id=APP, stdout="")


def _encrypted(monkeypatch: pytest.MonkeyPatch, *, which: str) -> None:
    """The dump's binaries as the cryptid check reads them: the extension's
    left encrypted (`appex`), or the app's own (`main`)."""
    def verify(extract_dir):
        return [
            SimpleNamespace(binary=b, is_decrypted=(".appex/" in str(b)) == (which == "main"))
            for b in ipa_inspect.list_macho_in_extract(extract_dir)
        ]

    monkeypatch.setattr(result, "verify_decrypted", verify)


@pytest.fixture
def dumped(monkeypatch: pytest.MonkeyPatch):
    """frida-ios-dump hands back an app with one extension, of the point the
    test names (`dumped.point`)."""
    state = SimpleNamespace(point="com.apple.widgetkit-extension")
    monkeypatch.setattr(frida_ios_dump, "run", lambda _b, out_dir, **_k: _app_with_one_extension(
        out_dir, state.point, "Ext"))
    return state


def _refusal(tmp_path: Path, *, strip: bool, forced: bool = False,
             backend: str = FRIDA) -> StillEncryptedError:
    with pytest.raises(StillEncryptedError) as e:
        result.dump_and_stage(tmp_path / "cache", APP, udid=UDID, backend=backend,
                              strip=strip, strip_forced=forced)
    return e.value


def test_extensions_kept_on_request_are_a_retry_with_them_dropped(dumped, monkeypatch, tmp_path):
    """Keep every extension, and every leftover is one: the retry drops them."""
    _encrypted(monkeypatch, which="appex")
    e = _refusal(tmp_path, strip=False)
    assert e.retry == base.RETRY_STRIP_EXTENSIONS
    assert DROP_AND_RETRY in (e.hint or "") and _flags_in([e.message, e.hint or ""]) == []
    assert KEEP in (e.cli_hint or ""), "Terminal names the flag"


def test_an_extension_the_app_is_for_is_a_retry_that_forces(dumped, monkeypatch, tmp_path):
    """The app is a shell without it, so a dump refuses on its own: the retry
    forces the strip (`--strip-encrypted-extensions`)."""
    dumped.point = "com.apple.networkextension.packet-tunnel"
    _encrypted(monkeypatch, which="appex")
    e = _refusal(tmp_path, strip=True)
    assert "losing what it is for" in e.message, "premise: the essential refusal"
    assert e.retry == base.RETRY_STRIP_EXTENSIONS
    assert DROP_AND_RETRY in (e.hint or "") and _flags_in([e.message, e.hint or ""]) == []
    assert STRIP in (e.cli_hint or "")


@pytest.mark.parametrize("backend", [FRIDA, BAGBAK])
def test_an_encrypted_main_binary_is_no_retry(dumped, monkeypatch, tmp_path, backend):
    """Dropping extensions can't fix the app's own binary."""
    _encrypted(monkeypatch, which="main")
    if backend == BAGBAK:
        from graft_ipa.dump.backends import bagbak

        monkeypatch.setattr(bagbak, "run", frida_ios_dump.run)
    e = _refusal(tmp_path, strip=True, backend=backend)
    assert e.retry is None
    assert _flags_in([e.message, e.hint or ""]) == []


def test_frida_ios_dump_s_own_leftovers_name_bagbak_only_in_terminal() -> None:
    """The card has no backend picker (spec 2.4 §3.2): the app's hint says to
    dump again; Terminal's may still say `--decrypt-backend bagbak`."""
    paths = ["Payload/X.app/Frameworks/Core.framework/Core"]
    app = result.still_encrypted_hint(paths, FRIDA)
    terminal = result.still_encrypted_hint(paths, FRIDA, cli=True)
    assert _flags_in([app]) == [] and "dump it again" in app
    assert "--decrypt-backend bagbak" in terminal


@pytest.mark.parametrize("key", [r.key for r in diagnose.RULES])
def test_no_rule_is_a_retry(key) -> None:
    """Each a backend's or the device's limit: dropping extensions changes
    none of them, so none offers the button."""
    assert diagnose.error(key, **FACTS).retry is None


def test_the_extensions_a_dump_dropped_are_said_with_the_app_s_source_ipa(dumped, monkeypatch, tmp_path):
    """The warning after a dump that dropped some: the app's run says where to
    add a complete IPA, Terminal's names `--provide-ipa`."""
    dumped.point = "com.apple.intents-service"
    _encrypted(monkeypatch, which="appex")
    said: dict[str, list[str]] = {"app": [], "terminal": []}
    app_talk = Narration(emitter=JsonEmitter(stream=io.StringIO()), warn=said["app"].append)
    result.dump_and_stage(tmp_path / "a", APP, udid=UDID, backend=FRIDA, strip=True, talk=app_talk)
    result.dump_and_stage(tmp_path / "t", APP, udid=UDID, backend=FRIDA, strip=True,
                          talk=Narration(warn=said["terminal"].append))
    (app_says,), (terminal_says,) = said["app"], said["terminal"]
    assert "Source IPA" in app_says and _flags_in([app_says]) == [], app_says
    assert "--provide-ipa" in terminal_says, terminal_says


# --- the event ---------------------------------------------------------------------


def _dispatch(monkeypatch: pytest.MonkeyPatch, error: DecryptError, *, json_mode: bool) -> DecryptError:
    def fails(*_a, **_k):
        raise error

    monkeypatch.setattr(dump_flow, "dump", fails)
    cfg = SimpleNamespace(apps={}, cache_dir=None, default_device_udid=UDID)
    with pytest.raises(DecryptError) as e:
        cli._dispatch_decrypt(cfg, APP, device=UDID, decrypt_backend=None,
                              strip_encrypted_extensions=None, verbose=False, json_mode=json_mode)
    return e.value


def _events(out: str) -> list[dict]:
    return [json.loads(line) for line in out.splitlines() if line.strip()]


def test_a_failed_dump_says_its_retry_in_its_event(monkeypatch, capsys) -> None:
    error = StillEncryptedError(
        "3 of 9 binaries are still encrypted — all of them app extensions",
        hint=f"… {DROP_AND_RETRY} …", cli_hint=f"… {KEEP} …", paths=["Payload/X.app/PlugIns/W.appex/W"],
        extensions_only=True, retry=base.RETRY_STRIP_EXTENSIONS,
    )
    _dispatch(monkeypatch, error, json_mode=True)
    events = [e for e in _events(capsys.readouterr().out) if e["type"] == "decrypt-failed"]
    assert events == [{
        "type": "decrypt-failed", "bundle_id": APP, "error": error.message,
        "hint": f"… {DROP_AND_RETRY} …", "failure": None, "retry": "strip-extensions",
    }]


def test_a_failed_dump_with_nothing_to_retry_says_so(monkeypatch, capsys) -> None:
    """`retry` null, not absent: an app reading the event knows the CLI
    decided, and doesn't fall back to reading the hint."""
    _dispatch(monkeypatch, diagnose.error("launch-restricted", **FACTS), json_mode=True)
    (event,) = [e for e in _events(capsys.readouterr().out) if e["type"] == "decrypt-failed"]
    assert event["failure"] == "launch-restricted"
    assert "retry" in event and event["retry"] is None


def test_terminal_gets_no_event_and_the_command(monkeypatch, capsys) -> None:
    error = StillEncryptedError("x", hint=f"… {DROP_AND_RETRY} …", cli_hint=f"… {KEEP} …",
                                retry=base.RETRY_STRIP_EXTENSIONS)
    e = _dispatch(monkeypatch, error, json_mode=False)
    assert KEEP in (e.hint or "")
    assert "decrypt-failed" not in capsys.readouterr().out


# --- whole on the card ---------------------------------------------------------


def _banner_limit() -> int:
    """`ErrorBanner.messageLimit`: past it, the card's banner cuts the message
    from the middle."""
    import re

    from tests.conftest import REPO_ROOT

    source = (REPO_ROOT / "Graft/Graft/DesignSystem/Components.swift").read_text()
    found = re.search(r"static let messageLimit = (\d+)", source)
    assert found, "ErrorBanner.messageLimit is gone from Components.swift"
    return int(found.group(1))


@pytest.mark.parametrize("backend", [FRIDA, BAGBAK])
def test_kept_extensions_fit_the_card_s_banner_whole(dumped, monkeypatch, tmp_path, backend):
    """Error and hint as the app shows them (`error — hint: hint`): cut from
    the middle, the sentence naming the button lost its other half."""
    if backend == BAGBAK:
        from graft_ipa.dump.backends import bagbak

        monkeypatch.setattr(bagbak, "run", frida_ios_dump.run)
    _encrypted(monkeypatch, which="appex")
    e = _refusal(tmp_path, strip=False, backend=backend)
    shown = f"{e.message} — hint: {e.hint}"
    assert len(shown) <= _banner_limit(), (len(shown), shown)


def test_an_essential_refusal_fits_the_card_s_banner_whole(dumped, monkeypatch, tmp_path):
    dumped.point = "com.apple.networkextension.packet-tunnel"
    _encrypted(monkeypatch, which="appex")
    e = _refusal(tmp_path, strip=True)
    shown = f"{e.message} — hint: {e.hint}"
    assert len(shown) <= _banner_limit(), (len(shown), shown)
