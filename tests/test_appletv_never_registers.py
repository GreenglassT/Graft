"""Graft never registers a device, an Apple TV included (Decision 4 reversed,
2026-12-01). A registration takes one of the developer account's
yearly device slots, and removing the device doesn't give it back.

So there is no `--register-device` verb, no `device-registered` event, and no
way to the App Store Connect call that creates a device. What stays: Graft
reads the registered devices (a GET), re-reads them when a TV is new to it,
and makes automatic tvOS profiles for a TV the account already has."""

from __future__ import annotations

import ast
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest
import yaml
from typer.testing import CliRunner

from graft_ipa import apple_portal, json_output, setup_portal, signer
from graft_ipa.apple_portal import ASCClient, BundleId, Certificate, Device, Profile
from graft_ipa.config import load_config

GRAFT_IPA = Path(apple_portal.__file__).parent
TV = "0000XXXX-XXXXXXXXXXXXXX0A"
PHONE = "0000XXXX-XXXXXXXXXXXXXX01"


def _posted() -> set[str]:
    """Every path any module POSTs to App Store Connect, read from the code
    (not its comments)."""
    posted: set[str] = set()
    for path in GRAFT_IPA.rglob("*.py"):
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
            if (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
                    and node.func.attr == "_request" and len(node.args) >= 2
                    and isinstance(node.args[0], ast.Constant) and node.args[0].value == "POST"):
                target = node.args[1]
                posted.add(target.value if isinstance(target, ast.Constant) else ast.unparse(target))
    return posted


def test_the_app_store_connect_client_has_no_way_to_create_a_device() -> None:
    assert not hasattr(ASCClient, "register_device")
    # A bundle id and a profile, never a device.
    assert _posted() == {"/bundleIds", "/profiles"}


def test_there_is_no_register_verb_and_no_registered_event(temp_config_env: Path) -> None:
    from graft_ipa import cli as cli_mod

    assert not any(getattr(v, "flag", None) == "--register-device" for v in cli_mod._VERBS)
    assert "device-registered" not in json_output.EVENT_TYPES
    for argv in (["--register-device", TV], ["--register-device", TV, "--yes"]):
        result = CliRunner().invoke(cli_mod.app, ["--config", str(temp_config_env), *argv])
        assert result.exit_code == 2, result.output  # a usage error: no such option


# --- every Apple TV path that talks to App Store Connect ----------------------

def _with_key(config: Path, *, tv_udids: list[str] | None = None) -> None:
    raw = yaml.safe_load(config.read_text())
    raw["app_store_connect"] = {
        "key_id": "ABCDE12345", "issuer_id": "00000000-0000-0000-0000-000000000000",
        "key_file": str(config.parent / "AuthKey_ABCDE12345.p8"), "device_udids": [PHONE],
    }
    if tv_udids is not None:
        raw["app_store_connect"]["tv_udids"] = tv_udids
    config.write_text(yaml.safe_dump(raw, sort_keys=False))


class _Recording(ASCClient):
    """The real client, its HTTP replaced: every request recorded, a device
    listing answered, and a POST to /devices failing the test."""

    def __init__(self, *_a, **_k) -> None:
        self.requests: list[tuple[str, str]] = []

    def _request(self, method, path, *, params=None, json_body=None):
        self.requests.append((method, path))
        if method == "POST" and path.rstrip("/").endswith("/devices"):
            pytest.fail("an Apple TV path asked App Store Connect to create a device")
        assert (method, path) == ("GET", "/devices"), (method, path)
        return {"data": [
            {"id": "d1", "attributes": {"udid": TV, "name": "Example TV", "platform": "IOS",
                                        "status": "ENABLED", "deviceClass": "APPLE_TV"}},
            {"id": "d2", "attributes": {"udid": PHONE, "name": "Example iPhone", "platform": "IOS",
                                        "status": "ENABLED", "deviceClass": "IPHONE"}},
        ]}


@pytest.fixture
def recording(monkeypatch) -> _Recording:
    client = _Recording()
    monkeypatch.setattr(apple_portal, "ASCClient", lambda creds, session=None: client)
    return client


def test_a_build_for_a_tv_new_to_the_saved_list_only_reads_the_devices(temp_config_env, recording) -> None:
    _with_key(temp_config_env, tv_udids=[])
    assert signer.target_profile_udids(load_config(temp_config_env), TV, platform="tvos") == [TV]
    assert recording.requests == [("GET", "/devices")]


def test_pairing_a_tv_new_to_the_saved_list_only_reads_the_devices(temp_config_env, recording) -> None:
    from graft_ipa.appletv import flow

    _with_key(temp_config_env)
    assert flow.registered_now(load_config(temp_config_env), TV, emitter=None) is True
    assert recording.requests == [("GET", "/devices")]


def test_an_automatic_tvos_profile_creates_a_profile_and_never_a_device(tmp_path: Path) -> None:
    client = MagicMock(spec=ASCClient)
    client.list_bundle_ids.return_value = [BundleId(id="b", identifier="com.example.*", name="x",
                                                    platform="IOS")]
    client.list_certificates.return_value = [Certificate(
        id="c", certificate_type="DEVELOPMENT", display_name="Apple Development: Example",
        serial_number="DEADBEEF", expiration=None)]
    client.list_devices.return_value = [Device(id="d1", udid=TV, name="Example TV", platform="IOS",
                                               status="ENABLED", device_class="APPLE_TV")]
    client.list_profiles.return_value = []
    client.create_profile.return_value = Profile(id="p", name="x", profile_type="TVOS_APP_DEVELOPMENT",
                                                 uuid="u", expiration=None, profile_content_b64="UFJPRklMRQ==")
    with patch.object(apple_portal.mobileprovision, "cache_problem", return_value=None):
        apple_portal.ensure_profile_for_bundle(client, bundle_id="com.example.tv", cert_serial="DEADBEEF",
                                               device_udids=[TV], cache_dir=tmp_path, platform="tvos")
    called = {name for name, _args, _kwargs in client.mock_calls}
    assert called <= {"list_bundle_ids", "create_bundle_id", "list_certificates", "list_devices",
                      "list_profiles", "delete_profile", "create_profile"}, called
    assert "create_profile" in called


def test_setup_portal_s_listing_saves_the_registered_apple_tvs(temp_config_env, recording) -> None:
    _with_key(temp_config_env)
    assert setup_portal.refresh_registered_tvs(temp_config_env) == [TV]
    raw = yaml.safe_load(temp_config_env.read_text())["app_store_connect"]
    assert raw["tv_udids"] == [TV] and raw["device_udids"] == [PHONE]
    assert recording.requests == [("GET", "/devices")]


# --- a free Apple ID's Apple TV, through the person's own Xcode (2.8) -------------

#: The one xcodebuild flag that lets Xcode register a device to a team.
REGISTRATION_FLAG = "-allowProvisioningDeviceRegistration"


def _modules_with_text(text: str) -> set[str]:
    """Each module (under graft_ipa) whose code holds `text` in a string:
    docstrings and comments, which only talk about it, don't count."""
    found: set[str] = set()
    for path in GRAFT_IPA.rglob("*.py"):
        tree = ast.parse(path.read_text(encoding="utf-8"))
        docstrings = {id(node.body[0].value) for node in ast.walk(tree)
                      if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef))
                      and node.body and isinstance(node.body[0], ast.Expr)
                      and isinstance(node.body[0].value, ast.Constant)}
        if any(isinstance(node, ast.Constant) and isinstance(node.value, str) and text in node.value
               and id(node) not in docstrings for node in ast.walk(tree)):
            found.add(path.relative_to(GRAFT_IPA).as_posix())
    return found


def test_never_registers_still_holds(tmp_path: Path) -> None:
    import subprocess

    from graft_ipa.xcode_tv.stub import StubError, stub_profile
    from graft_ipa.xcode_tv.xcode import XcodeCopy

    # Still no App Store Connect device POST, the stub included.
    assert _posted() == {"/bundleIds", "/profiles"}
    # Xcode's registration flag lives in one module, the stub's.
    assert _modules_with_text(REGISTRATION_FLAG) == {"xcode_tv/stub.py"}

    # And the stub refuses a paid team before any xcodebuild: Xcode lists
    # FGHIJ67890 as paid (a paid config's team), so whether or not it would
    # register, nothing is built for it.
    prefs = (Path(__file__).parent / "fixtures" / "xcode_tv" / "xcode_prefs.plist").read_text()
    calls: list[list[str]] = []

    class Runner:
        def run(self, cmd, *, env=None, cwd=None, timeout=600):
            calls.append([str(c) for c in cmd])
            return subprocess.CompletedProcess(cmd, 0, prefs if cmd[0] == "/usr/bin/defaults" else "", "")

    copy = XcodeCopy(app=tmp_path / "Xcode.app", version=(26, 2), build="17C52", tvos_sdk=(26, 2))
    for register in (True, False):
        with pytest.raises(StubError) as caught:
            stub_profile(copy, team_id="FGHIJ67890", bundle_id="com.example.app", tv_udid=TV, register=register,
                         runner=Runner(), workdir=tmp_path / "work")
        assert caught.value.kind == "no-account"
    assert calls and all(c[0] == "/usr/bin/defaults" for c in calls)
    assert not any(REGISTRATION_FLAG in c for c in calls)


def test_the_flag_scan_reads_code_not_prose(tmp_path: Path, monkeypatch) -> None:
    """The scan above would miss nothing a module passes and count nothing it only mentions."""
    import sys

    here = sys.modules[__name__]
    (tmp_path / "said.py").write_text(f'"""Mentions {REGISTRATION_FLAG}."""\n# and {REGISTRATION_FLAG}\n'
                                      f'def f():\n    """Also {REGISTRATION_FLAG}."""\n')
    (tmp_path / "passes.py").write_text(f'ARGS = ["build", "{REGISTRATION_FLAG}"]\n')
    monkeypatch.setattr(here, "GRAFT_IPA", tmp_path)
    assert _modules_with_text(REGISTRATION_FLAG) == {"passes.py"}
