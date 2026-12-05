"""An app's minimum iOS against the device's (`min_ios`).

installd refuses a Sideload install whose `MinimumOSVersion` is above the
device's iOS, and Graft found that out only at stage 5, in installd's words.
These are the helper's rules; `test_cli_build_min_ios.py` and
`test_update_min_ios.py` are the build's and the plan's use of them.

No device is contacted: the session is a stand-in at pymobiledevice3's
boundary.
"""

from __future__ import annotations

import asyncio
import plistlib
import threading
import zipfile
from pathlib import Path
from typing import Any

import pymobiledevice3.lockdown as pmd_lockdown
import pytest

from graft_ipa import devices_seen, min_ios
from graft_ipa.config import AppConfig, Config, CyanOptions, SigningConfig
from graft_ipa.errors import DeviceIOSTooOldError, PreflightError

UDID = "PLACEHOLDER-PHONE-ONE"


def _ipa(path: Path, minimum: object = "17.0", *, plist_bytes: bytes | None = None) -> Path:
    info: dict[str, Any] = {"CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "App"}
    if minimum is not None:
        info["MinimumOSVersion"] = minimum
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/App.app/Info.plist", plist_bytes or plistlib.dumps(info))
        zf.writestr("Payload/App.app/App", b"\x00")
    return path


def _app(delivery: str = "sideload", extra_args: list[str] | None = None,
         minimum_ios: str | None = None) -> AppConfig:
    return AppConfig(
        name="example", bundle_id="com.example.app", preferred_version="latest", tweaks=[],
        cyan=CyanOptions(display_name="Example", extra_args=extra_args or [], minimum_ios=minimum_ios),
        delivery=delivery,
    )


def _cfg(tmp_path: Path, app: AppConfig) -> Config:
    return Config(
        path=tmp_path / "config.yaml",
        signing=SigningConfig(cert=tmp_path / "c.p12", cert_password_env="X",
                              profile=tmp_path / "p", team_id="ABCDE12345"),
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built",
        tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={app.name: app},
    )


class _Session:
    def __init__(self, version: object = "16.7", *, close_hangs: bool = False) -> None:
        self.all_values = {"ProductVersion": version}
        self.close_hangs = close_hangs

    async def close(self) -> None:
        if self.close_hangs:
            await asyncio.Event().wait()


class _Device:
    """The stand-in device: what it answers (`answer`: a session, an
    exception, or "hang"), and every session opened, by its keywords."""

    def __init__(self) -> None:
        self.answer: object = _Session()
        self.calls: list[dict] = []

    def __eq__(self, other: object) -> bool:
        return self.calls == other


@pytest.fixture
def opened(monkeypatch: pytest.MonkeyPatch) -> _Device:
    device = _Device()

    async def create_using_usbmux(serial=None, **kwargs):
        device.calls.append({"serial": serial, **kwargs})
        if isinstance(device.answer, BaseException):
            raise device.answer
        if device.answer == "hang":
            await asyncio.Event().wait()
        return device.answer

    monkeypatch.setattr(pmd_lockdown, "create_using_usbmux", create_using_usbmux)
    monkeypatch.setattr(min_ios, "IOS_SECONDS", 0.2)
    return device


# ---------- versions ----------

@pytest.mark.parametrize(("ios", "minimum", "expected"), [
    ("16.7", "17.0", True),
    ("17.0", "17.0", False),
    ("17", "17.0", False),
    ("17.0.1", "17", False),
    ("26.1", "27.0", True),
    ("18.3.1", "18.4", True),
    ("27.0", "15.0", False),
    (None, "17.0", None),
    ("16.7", None, None),
    ("abc", "17.0", None),
    ("\u0661\u0667", "17.0", None),  # Arabic-Indic digits: not ASCII
    ("17.0", "17.0-beta", None),
])
def test_below(ios, minimum, expected) -> None:
    assert min_ios.below(ios, minimum) is expected


# ---------- the app's minimum ----------

def test_the_minimum_is_read_from_the_ipa(tmp_path: Path) -> None:
    assert min_ios.minimum_in_ipa(_ipa(tmp_path / "a.ipa", "17.0")) == "17.0"


@pytest.mark.parametrize("minimum", [None, 17, ["17.0"], "", "seventeen"])
def test_a_minimum_that_isnt_a_version_is_none(tmp_path: Path, minimum) -> None:
    assert min_ios.minimum_in_ipa(_ipa(tmp_path / "a.ipa", minimum)) is None


def test_an_info_plist_past_the_cap_is_not_read(tmp_path: Path, monkeypatch) -> None:
    """One byte past it: a whole, well-formed plist, still refused."""
    ipa = _ipa(tmp_path / "a.ipa", "17.0")
    with zipfile.ZipFile(ipa) as zf:
        size = zf.getinfo("Payload/App.app/Info.plist").file_size
    monkeypatch.setattr(min_ios, "PLIST_CAP", size - 1)
    assert min_ios.minimum_in_ipa(ipa) is None
    monkeypatch.setattr(min_ios, "PLIST_CAP", size)
    assert min_ios.minimum_in_ipa(ipa) == "17.0"


def test_a_file_that_isnt_an_ipa_has_no_minimum(tmp_path: Path) -> None:
    path = tmp_path / "a.ipa"
    path.write_bytes(b"<html>")
    assert min_ios.minimum_in_ipa(path) is None


@pytest.mark.parametrize(("extra", "expected"), [
    (["-m", "15.0"], "15.0"),
    (["-m15.0"], "15.0"),
    (["-u", "-m", "14.2", "-q"], "14.2"),
    (["-m"], None),
    (["--minimum", "15.0"], None),
    (["-m", "fifteen"], None),
])
def test_cyans_minimum_from_extra_args(extra, expected) -> None:
    assert min_ios.cyan_minimum(extra) == expected


def test_extra_args_minimum_comes_before_the_ipas(tmp_path: Path) -> None:
    """cyan writes it into the build, so it's the one installd reads."""
    ipa = _ipa(tmp_path / "a.ipa", "17.0")
    assert min_ios.effective_minimum(ipa, _app(extra_args=["-m", "15.0"])) == "15.0"
    assert min_ios.effective_minimum(ipa, _app()) == "17.0"
    assert min_ios.effective_minimum(ipa, _app(minimum_ios="16.0")) == "16.0"


def test_edit_apps_minimum_ios_is_the_minimum_unless_extra_args_say_otherwise(tmp_path: Path) -> None:
    """Edit App's Minimum iOS comes after `extra_args`' `-m` (cyan takes the
    last, and `extra_args` follow Graft's flags) and before the IPA's own; an
    `extra_args` plist or .cyan file still makes it unknowable."""
    ipa = _ipa(tmp_path / "a.ipa", "17.0")
    assert min_ios.effective_minimum(ipa, _app(minimum_ios="15.0")) == "15.0"
    assert min_ios.effective_minimum(ipa, _app(minimum_ios="18.0")) == "18.0"
    assert min_ios.effective_minimum(ipa, _app(minimum_ios="15.0", extra_args=["-m", "16.0"])) == "16.0"
    assert min_ios.effective_minimum(ipa, _app(minimum_ios="15.0", extra_args=["-l", "/x.plist"])) is None
    assert min_ios.configured_minimum(_app(minimum_ios="15.0"), "17.0") == "15.0"
    assert min_ios.configured_minimum(_app(), "17.0") == "17.0"
    assert min_ios.configured_minimum(_app(extra_args=["-m", "16.0"], minimum_ios="15.0"), "17.0") == "16.0"
    assert min_ios.configured_minimum(_app(extra_args=["-z", "x.cyan"]), "17.0") is None
    assert min_ios.configured_minimum(_app(), "not a version") is None


def test_a_minimum_set_in_extra_args_is_named_there(opened, tmp_path: Path) -> None:
    """A `-m` in cyan.extra_args wins over Edit App's Minimum iOS and the IPA's,
    and a save of Minimum iOS beside it is refused: the hint names extra_args,
    not Edit App, and no older version helps (the verification of 70c6bd59)."""
    app = _app(extra_args=["-m", "17.0"])
    with pytest.raises(DeviceIOSTooOldError) as exc:
        min_ios.refuse_if_below(_cfg(tmp_path, app), app, _ipa(tmp_path / "a.ipa", "15.0"), UDID,
                                device="Example iPad")
    hint, cli = exc.value.hint, exc.value.cli_hint
    assert "Edit App" not in hint and "older version" not in hint
    assert "extra" in hint and "update the device to iOS 17.0 or later" in hint
    assert "cyan.extra_args" in cli and "--minimum-ios" not in cli


@pytest.mark.parametrize("override, own", [("17.0", "15.0"), (None, "17.0")])
def test_every_stop_gives_every_way_out_and_terminal_names_commands(
    opened, tmp_path: Path, override, own
) -> None:
    """Spec §9.6, whatever set the minimum: lower Minimum iOS (it may not run
    there), update the device, or hold an older version. The app's banner
    names its buttons; Terminal's hint names commands (`cli_hint`)."""
    app = _app(minimum_ios=override) if override else _app()
    with pytest.raises(DeviceIOSTooOldError) as exc:
        min_ios.refuse_if_below(_cfg(tmp_path, app), app, _ipa(tmp_path / "a.ipa", own), UDID,
                                device="Example iPad")
    hint, cli = exc.value.hint, exc.value.cli_hint
    assert "lower Minimum iOS in Edit App › Advanced" in hint and "may not run" in hint
    assert "update the device to iOS 17.0 or later" in hint
    assert "Get an older version… on the app's page" in hint
    assert "--" not in hint and "cyan:" not in hint, "no Terminal words in the app's banner"
    assert "graft --set-app-options --app example --minimum-ios" in cli and "may not run" in cli
    assert "update the device to iOS 17.0 or later" in cli
    assert "graft --appstore-versions --app example" in cli


# ---------- the device's iOS ----------

def test_the_read_never_pairs_and_says_the_version(opened) -> None:
    assert min_ios.read_ios_version(UDID) == "16.7"
    assert opened == [{"serial": UDID, "autopair": False}]


def test_a_device_that_doesnt_answer_is_unknown_in_time(opened) -> None:
    opened.answer = "hang"
    out: dict[str, Any] = {}
    worker = threading.Thread(target=lambda: out.setdefault("v", min_ios.read_ios_version(UDID)),
                              daemon=True)
    worker.start()
    worker.join(10)
    assert not worker.is_alive(), "the read waited on a device that didn't answer"
    assert out == {"v": None}


def test_a_close_that_hangs_is_bounded(opened, monkeypatch) -> None:
    opened.answer = _Session("16.7", close_hangs=True)
    out: dict[str, Any] = {}
    worker = threading.Thread(target=lambda: out.setdefault("v", min_ios.read_ios_version(UDID)),
                              daemon=True)
    worker.start()
    worker.join(10)
    assert not worker.is_alive()
    assert out == {"v": "16.7"}


@pytest.mark.parametrize("answer", [RuntimeError("refused"), _Session(None), _Session("1.0.x")])
def test_a_failed_or_unreadable_read_is_unknown(opened, answer) -> None:
    opened.answer = answer
    assert min_ios.read_ios_version(UDID) is None


def test_a_live_read_is_remembered(opened, tmp_path: Path) -> None:
    assert min_ios.device_ios(tmp_path, UDID, live=True) == "16.7"
    assert devices_seen.seen(tmp_path, UDID)["ios_version"] == "16.7"


def test_a_live_read_that_fails_uses_the_last_one_seen(opened, tmp_path: Path) -> None:
    devices_seen.remember(tmp_path, UDID, ios_version="16.5")
    opened.answer = RuntimeError("refused")
    assert min_ios.device_ios(tmp_path, UDID, live=True) == "16.5"


def test_without_live_no_session_is_opened(opened, tmp_path: Path) -> None:
    devices_seen.remember(tmp_path, UDID, ios_version="16.5")
    assert min_ios.device_ios(tmp_path, UDID, live=False) == "16.5"
    assert min_ios.device_ios(tmp_path, "PLACEHOLDER-NEVER-SEEN", live=False) is None
    assert opened == []


# ---------- the refusal ----------

def test_a_sideload_build_below_the_minimum_is_refused(opened, tmp_path: Path) -> None:
    app = _app()
    with pytest.raises(DeviceIOSTooOldError) as refused:
        min_ios.refuse_if_below(_cfg(tmp_path, app), app, _ipa(tmp_path / "a.ipa", "17.0"), UDID,
                                device="iPad mini")
    assert refused.value.message == "Example needs iOS 17.0; iPad mini has iOS 16.7."
    assert "17.0" in refused.value.hint
    assert isinstance(refused.value, PreflightError)


def test_the_device_is_named_as_graft_last_saw_it(opened, tmp_path: Path) -> None:
    app = _app()
    cfg = _cfg(tmp_path, app)
    devices_seen.remember(cfg.state_dir, UDID, name="iPad mini")
    with pytest.raises(DeviceIOSTooOldError) as refused:
        min_ios.refuse_if_below(cfg, app, _ipa(tmp_path / "a.ipa", "17.0"), UDID)
    assert "iPad mini has iOS 16.7" in refused.value.message


@pytest.mark.parametrize(("ios", "minimum"), [("17.0", "17.0"), ("26.1", "17.0"),
                                              (None, "17.0"), ("16.7", None)])
def test_at_or_above_the_minimum_or_unknown_passes(opened, tmp_path: Path, ios, minimum) -> None:
    opened.answer = _Session(ios)
    app = _app()
    min_ios.refuse_if_below(_cfg(tmp_path, app), app, _ipa(tmp_path / "a.ipa", minimum), UDID)


@pytest.mark.parametrize("delivery", ["livecontainer", "playcover"])
def test_only_sideload_is_checked(opened, tmp_path: Path, delivery) -> None:
    """LiveContainer never reads the key, and PlayCover lowers it."""
    app = _app(delivery)
    min_ios.refuse_if_below(_cfg(tmp_path, app), app, _ipa(tmp_path / "a.ipa", "27.0"), UDID)
    assert opened == []


# ---------- installd's words ----------

def test_installds_refusal_is_read() -> None:
    output = ("AppInstallError: DeviceOSVersionTooLow: The system version is lower than the "
              "minimum OS version specified for bundle at path /var/installd/x/y. Have 26.1; need 27.0")
    assert min_ios.from_installd(output) == ("26.1", "27.0")


@pytest.mark.parametrize("output", [
    "AppInstallError: ApplicationVerificationFailed",
    "DeviceOSVersionTooLow",
    "Have 26.1; need 27.0",
])
def test_anything_else_isnt_that_refusal(output) -> None:
    assert min_ios.from_installd(output) is None


# --- extra_args read as cyan reads them (2.4.2 review) ---------------------------

@pytest.mark.parametrize(("extra", "expected"), [
    (["-m=15.0"], "15.0"),
    (["-m", "14.0", "-m=15.0"], "15.0"),
    (["-um15.0"], "15.0"),
])
def test_every_spelling_of_cyans_minimum_is_read(tmp_path: Path, extra, expected) -> None:
    """argparse takes `-m=15.0`; read as anything else, the build was
    refused against the IPA's 17.0."""
    ipa = _ipa(tmp_path / "a.ipa", "17.0")
    assert min_ios.effective_minimum(ipa, _app(extra_args=extra)) == expected


@pytest.mark.parametrize("extra", [
    ["-m"], ["-m", "fifteen"], ["-m", "15.0", "-m=x"], ["-z", "my.cyan"], ["--cyan", "my.cyan"],
    ["-l", "extra.plist"], ["-l=extra.plist"],
])
def test_a_minimum_graft_cant_read_is_unknown_not_the_ipas(tmp_path: Path, extra) -> None:
    """A `-m` it can't read, or a .cyan file or merged plist that may set
    one: unknown, which never refuses, and never the IPA's own value."""
    ipa = _ipa(tmp_path / "a.ipa", "17.0")
    assert min_ios.effective_minimum(ipa, _app(extra_args=extra)) is None


def test_a_sideload_build_with_minus_m_equals_isnt_refused(opened, tmp_path: Path) -> None:
    app = _app(extra_args=["-m=15.0"])
    min_ios.refuse_if_below(_cfg(tmp_path, app), app, _ipa(tmp_path / "a.ipa", "17.0"), UDID)
