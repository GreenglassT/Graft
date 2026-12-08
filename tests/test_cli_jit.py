"""The four JIT verbs at the CLI seam (spec §4): argv reaches `jit.command`
with the right values, verb-only flags are held to their verbs, --dry-run
only where it previews, and a JitError exits 23 with Terminal's hint."""

from __future__ import annotations

import json
import plistlib
from pathlib import Path

import pytest
from typer.testing import CliRunner

from graft_ipa import cli as cli_mod
from graft_ipa import installer
from graft_ipa.appletv import records
from graft_ipa.jit import command, diagnose


def _invoke(args: list[str]):
    return CliRunner().invoke(cli_mod.app, args)


def _events(output: str) -> list[dict]:
    return [json.loads(line) for line in output.splitlines() if line.startswith("{")]


@pytest.fixture
def calls(monkeypatch) -> list[tuple[str, dict]]:
    seen: list[tuple[str, dict]] = []

    def check(cfg, *, out, **kw):
        seen.append(("check", kw))
        out.check("Ready", udid=kw["device"], reachable=True, ready=True)

    def open_with_jit(cfg, *, out, **kw):
        seen.append(("jit", kw))
        out.end("JIT is on.", ok=True, stopped=False)

    def prepare(cfg, *, out, **kw):
        seen.append(("prepare", kw))

    def remove_ddi(cfg, *, out, **kw):
        seen.append(("remove", kw))

    for name, fn in (("check", check), ("open_with_jit", open_with_jit), ("prepare", prepare),
                     ("remove_ddi", remove_ddi)):
        monkeypatch.setattr(command, name, fn)
    return seen


def test_jit_check_passes_its_app_and_device(temp_config_env: Path, calls) -> None:
    result = _invoke(["--json", "--jit-check", "--device", "U1", "--app", "example"])
    assert result.exit_code == 0, result.output
    assert calls == [("check", {"device": "U1", "app_name": "example", "bundle_id": None,
                                "livecontainer": False, "lc_bundle_id": None})]
    assert _events(result.output)[0]["type"] == "jit-check"


def test_jit_passes_every_option(temp_config_env: Path, calls) -> None:
    result = _invoke(["--json", "--jit", "--device", "U1", "--app", "example",
                      "--jit-protocol", "wait", "--jit-wait", "300"])
    assert result.exit_code == 0, result.output
    assert calls == [("jit", {"device": "U1", "app_name": "example", "bundle_id": None,
                              "livecontainer": False, "lc_bundle_id": None, "protocol": "wait",
                              "wait": 300.0, "dry_run": False})]


def test_a_livecontainer_guest_by_its_livecontainer(temp_config_env: Path, calls) -> None:
    result = _invoke(["--json", "--jit", "--livecontainer", "--lc-bundle-id",
                      "com.kdt.livecontainer.ABCDE12345"])
    assert result.exit_code == 0, result.output
    assert calls[0][1]["livecontainer"] is True
    assert calls[0][1]["lc_bundle_id"] == "com.kdt.livecontainer.ABCDE12345"
    assert calls[0][1]["protocol"] == "auto"


def test_prepare_and_removal_take_their_device(temp_config_env: Path, calls) -> None:
    assert _invoke(["--json", "--jit-prepare", "--device", "U1"]).exit_code == 0
    assert _invoke(["--json", "--jit-remove-ddi", "--device", "U1"]).exit_code == 0
    assert calls == [("prepare", {"device": "U1"}), ("remove", {"device": "U1"})]


def test_dry_run_previews_jit_and_nothing_else(temp_config_env: Path, calls) -> None:
    assert _invoke(["--json", "--jit", "--app", "example", "--dry-run"]).exit_code == 0
    assert calls[-1][1]["dry_run"] is True
    refused = _invoke(["--json", "--jit-check", "--dry-run"])
    assert refused.exit_code == 2 and len(calls) == 1


@pytest.mark.parametrize("args", [
    ["--jit-check", "--jit-wait", "5"],
    ["--jit-prepare", "--app", "example"],
    ["--jit-remove-ddi", "--livecontainer"],
])
def test_a_flag_another_verb_owns_is_refused(temp_config_env: Path, calls, args) -> None:
    assert _invoke(["--json", *args]).exit_code == 2 and calls == []


def test_an_app_name_beside_jit_is_refused(temp_config_env: Path, calls) -> None:
    assert _invoke(["--json", "example", "--jit", "--app", "example"]).exit_code == 2 and calls == []


def test_a_jit_error_exits_23_with_terminal_s_hint(temp_config_env: Path, monkeypatch) -> None:
    def failing(cfg, *, out, **kw):
        raise diagnose.error("app-not-installed", app="Example", device="Example iPhone",
                             name="example", udid="U1")

    monkeypatch.setattr(command, "open_with_jit", failing)
    result = _invoke(["--jit", "--app", "example"])
    assert result.exit_code == 23
    assert "graft example --device U1" in result.output


def test_under_json_a_jit_error_keeps_the_app_s_hint(temp_config_env: Path, monkeypatch) -> None:
    def failing(cfg, *, out, **kw):
        raise diagnose.error("app-not-installed", app="Example", device="Example iPhone",
                             name="example", udid="U1")

    monkeypatch.setattr(command, "open_with_jit", failing)
    result = _invoke(["--json", "--jit", "--app", "example"])
    assert result.exit_code == 23
    assert "Build & Install it first" in result.output and "graft example" not in result.output


TV = "0000XXXX-XXXXXXXXXXXXXX0A"
PHONE = "0000XXXX-XXXXXXXXXXXXXX01"


@pytest.mark.parametrize("udid", [TV, TV.lower()])
@pytest.mark.parametrize("verb", ["--jit-check", "--jit"])
def test_a_paired_apple_tv_is_refused_in_open_with_jit_s_words(
    temp_config_env: Path, monkeypatch, verb: str, udid: str
) -> None:
    """`--device` naming a paired Apple TV (2.6), whatever its case: a usage
    error (exit 2), as `--bundle-id com.apple.*` is, before anything reaches
    a device. Not the build's refusal of a TV ("… is an app for iPhone and
    iPad", exit 8), nor a TV read as an iPhone that isn't connected. `--jit`
    still ends with its one `jit-end`."""
    records.ensure_folder()
    records.record_path("P-1").write_bytes(plistlib.dumps({"peer_alt_irk": b"I" * 16}))
    records.remember(TV, "P-1", "Example TV")
    monkeypatch.setattr(installer, "list_connected_devices_with_transport",
                        lambda *a, **k: [(PHONE, "usb")])

    result = _invoke(["--json", verb, "--device", udid, "--app", "example"])

    assert result.exit_code == 2, result.output
    assert "error: Open with JIT is for an iPhone or iPad.\n" in result.output
    assert "Apple TV" not in result.output
    events = _events(result.output)
    if verb == "--jit":
        assert [(e["type"], e["ok"], e["error"], e["failure"]) for e in events] == [
            ("jit-end", False, "Open with JIT is for an iPhone or iPad.", None)]
    else:
        assert events == []


WIFI_NAME = "02:00:00:00:00:01@fe80::ff:fe00:1"


@pytest.mark.parametrize("verb", ["--jit", "--jit-prepare"])
def test_a_remembered_phone_locked_on_wifi_needs_a_usb_cable(
    temp_config_env: Path, monkeypatch, verb: str
) -> None:
    """A remembered phone that usbmux lists by its Wi-Fi service name (locked,
    so it can't be read) is that phone (2.6), and Open with JIT gives it what
    it gives any phone on Wi-Fi: exit 23 and the needs-USB line. Not
    "requested device … not connected" (exit 8)."""
    from graft_ipa import devices_seen
    from graft_ipa.config import load_config

    devices_seen.remember(load_config(temp_config_env).state_dir, PHONE,
                          name="Example iPhone", wifi_mac="02:00:00:00:00:01")
    monkeypatch.setattr(installer, "list_connected_devices_with_transport",
                        lambda *a, **k: [(WIFI_NAME, "network")])

    app = ["--app", "example"] if verb == "--jit" else []  # --jit-prepare takes no app
    result = _invoke([verb, "--device", PHONE, *app])

    assert result.exit_code == 23, result.output
    assert "Open with JIT needs Example iPhone connected with a USB cable" in result.output
    assert "not connected" not in result.output


def test_describe_lists_the_jit_flags(describe_proc) -> None:
    flags = set(json.loads(describe_proc.stdout)["flags"])
    assert {"--jit-check", "--jit-prepare", "--jit", "--jit-remove-ddi", "--livecontainer",
            "--jit-protocol", "--jit-wait"} <= flags


def test_there_is_no_pid(temp_config_env: Path, calls, describe_proc) -> None:
    """Graft attaches only to an app it launched for a bundle id the person
    named, or a LiveProcess it watched start (spec §4, §9): never to a
    process it's handed. No flag names a pid, and `--pid` is refused."""
    flags = set(json.loads(describe_proc.stdout)["flags"])
    # The one pid flag is --install-update's, for the Mac's own Graft process.
    assert {f for f in flags if "pid" in f.lower()} == {"--wait-pid"}
    refused = _invoke(["--json", "--jit", "--app", "example", "--pid", "123"])
    assert refused.exit_code == 2 and calls == []


def test_nothing_below_the_cli_takes_a_pid() -> None:
    """The real verb and the session's plan (no `calls` stand-in here)."""
    import dataclasses
    import inspect

    from graft_ipa.jit import session

    assert not [p for p in inspect.signature(command.open_with_jit).parameters if "pid" in p]
    assert not [f.name for f in dataclasses.fields(session.Plan) if "pid" in f.name]

