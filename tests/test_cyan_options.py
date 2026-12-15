"""cyan's command for the advanced options (spec §9.2), across the four targets."""

from __future__ import annotations

import dataclasses
import plistlib
import subprocess
import zipfile
from pathlib import Path
from unittest.mock import patch

import pytest

from graft_ipa import app_icons, app_options, macho, tools
from graft_ipa.config import CyanOptions
from graft_ipa.cyan_runner import (
    build_command,
    removes_watch,
    run_cyan,
    verify_applied,
)
from graft_ipa.errors import CyanError
from tests.test_cyan_runner import make_app, make_cfg
from tests.tool_fakes import fake_path

ICON = "example-1a2b3c4d.png"
FULL = dict(
    app_version="99.0", minimum_ios="15.0", icon=ICON, remove_watch_app=True,
    enable_documents=True, thin=True, info_plist={"UIRequiresFullScreen": True},
    export_fakesign=True, export_entitlements={"get-task-allow": True},
)
FLAG_OF = {"app_version": "-v", "minimum_ios": "-m", "icon": "-k", "export_entitlements": "-x",
           "remove_watch_app": "-w", "enable_documents": "-d", "export_fakesign": "-s", "thin": "-q"}


@pytest.fixture(autouse=True)
def _cyan_on_path(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(tools, "which", fake_path(tmp_path / "path-bin"))


@pytest.fixture
def icon() -> Path:
    app_icons.icons_dir().mkdir(parents=True, exist_ok=True)
    path = app_icons.icons_dir() / ICON
    path.write_bytes(b"\x89PNG an icon")
    return path


def _app(**cyan):
    app = make_app()
    return dataclasses.replace(app, cyan=dataclasses.replace(app.cyan, **cyan))


@pytest.mark.parametrize("target", app_options.TARGETS)
def test_each_flag_is_there_exactly_when_the_target_uses_it(
    tmp_path: Path, icon: Path, target: str
) -> None:
    app = _app(**FULL)
    app = dataclasses.replace(app, cyan=app_options.for_target(app.cyan, target))
    work = tmp_path / "work"
    work.mkdir()
    cmd = build_command(make_cfg(tmp_path), app, tmp_path / "in.ipa", tmp_path / "out.ipa", workdir=work)
    for field, flag in FLAG_OF.items():
        assert (flag in cmd) == app_options.applies(field, target), (field, target, cmd)
    assert "-l" in cmd, "Info.plist keys apply everywhere"
    assert cmd[cmd.index("-v") + 1] == "99.0"
    assert cmd[cmd.index("-k") + 1] == str(icon)


def test_the_merged_plist_holds_the_keys_and_the_documents_key(tmp_path: Path) -> None:
    work = tmp_path / "work"
    work.mkdir()
    cmd = build_command(make_cfg(tmp_path), _app(info_plist={"UIDeviceFamily": [1, 2]}, enable_documents=True),
                        tmp_path / "in.ipa", tmp_path / "out.ipa", workdir=work)
    path = Path(cmd[cmd.index("-l") + 1])
    assert path.parent == work
    assert path.read_bytes() == plistlib.dumps(
        {"LSSupportsOpeningDocumentsInPlace": True, "UIDeviceFamily": [1, 2]},
        fmt=plistlib.FMT_XML, sort_keys=True,
    )
    assert "-d" in cmd


def test_the_entitlements_plist_is_written_beside_it(tmp_path: Path) -> None:
    work = tmp_path / "work"
    work.mkdir()
    cmd = build_command(make_cfg(tmp_path), _app(export_entitlements={"get-task-allow": True}),
                        tmp_path / "in.ipa", tmp_path / "out.ipa", workdir=work)
    assert plistlib.loads(Path(cmd[cmd.index("-x") + 1]).read_bytes()) == {"get-task-allow": True}


def test_no_plist_is_passed_when_nothing_is_merged(tmp_path: Path) -> None:
    cmd = build_command(make_cfg(tmp_path), _app(), tmp_path / "in.ipa", tmp_path / "out.ipa",
                        workdir=tmp_path)
    assert "-l" not in cmd and "-x" not in cmd


def test_a_renamed_id_and_the_watch_option_pass_w_once(tmp_path: Path) -> None:
    cmd = build_command(make_cfg(tmp_path), _app(keep_bundle_id=False, remove_watch_app=True),
                        tmp_path / "in.ipa", tmp_path / "out.ipa")
    assert cmd.count("-w") == 1


def test_the_watch_option_alone_passes_w(tmp_path: Path) -> None:
    app = _app(remove_watch_app=True)
    assert removes_watch(app.cyan)
    assert build_command(make_cfg(tmp_path), app, tmp_path / "in.ipa", tmp_path / "out.ipa").count("-w") == 1


def test_the_installed_bundle_id_is_the_one_cyan_gives_a_b_in_extra_args_included() -> None:
    """What the installed-copy hint asks the device about (the release
    review's finding 5): a `-b` in extra_args comes after Graft's own and wins."""
    from graft_ipa.cyan_runner import renamed_bundle_id

    assert renamed_bundle_id(_app()) == "com.example.app"
    assert renamed_bundle_id(_app(keep_bundle_id=False)) == "com.example.app.plus"
    assert renamed_bundle_id(_app(keep_bundle_id=False, new_bundle_id="org.example.x")) == "org.example.x"
    assert renamed_bundle_id(_app(extra_args=["-b", "org.example.given"])) == "org.example.given"
    assert renamed_bundle_id(_app(keep_bundle_id=False, extra_args=["-borg.example.given"])) == "org.example.given"


@pytest.mark.parametrize("spelled", [["-w"], ["--no-watch"], ["-uw"], ["--no-wat"]])
def test_the_watch_option_in_extra_args_is_seen_however_it_is_spelled(tmp_path: Path, spelled) -> None:
    """cyan's argparse takes a run of short flags and a unique long prefix
    (`cyan_flags`): `-uw` and `--no-wat` remove the Watch app too, so the
    capability warnings say nothing about it, and Graft adds no second -w."""
    app = _app(keep_bundle_id=False, extra_args=spelled)  # a renamed id removes it too
    assert removes_watch(_app(extra_args=spelled).cyan)
    cmd = build_command(make_cfg(tmp_path), app, tmp_path / "in.ipa", tmp_path / "out.ipa")
    assert cmd.count("-w") == spelled.count("-w"), "no -w of Graft's own beside the person's"


def test_a_dry_run_writes_nothing_and_prints_the_plists(tmp_path: Path) -> None:
    res = run_cyan(make_cfg(tmp_path), _app(info_plist={"UIRequiresFullScreen": True}),
                   tmp_path / "in.ipa", tmp_path / "work" / "out.ipa", dry_run=True)
    assert not (tmp_path / "work").exists()
    assert not list(tmp_path.rglob("*.plist"))
    assert "-l <info-plist-keys.plist>" in res.stdout
    assert "<key>UIRequiresFullScreen</key>" in res.stdout


def test_a_missing_icon_copy_stops_before_cyan(tmp_path: Path) -> None:
    with patch("subprocess.run", side_effect=lambda *a, **k: pytest.fail("cyan ran")), \
         pytest.raises(CyanError) as exc:
        run_cyan(make_cfg(tmp_path), _app(icon=ICON), tmp_path / "in.ipa", tmp_path / "out.ipa")
    assert exc.value.message.startswith("the icon file for example is missing")
    # The Icon row is in Edit App's General group (D§6.4).
    assert "Edit App › General" in exc.value.hint


def test_an_extra_args_overlap_from_a_hand_edit_stops_the_build(tmp_path: Path) -> None:
    with pytest.raises(CyanError) as exc:
        build_command(make_cfg(tmp_path), _app(thin=True, extra_args=["--thin"]),
                      tmp_path / "in.ipa", tmp_path / "out.ipa")
    assert exc.value.message == (
        "cyan.extra_args for example passes --thin, which sets thin too: cyan would take "
        "the extra_args value"
    )


def test_the_real_run_writes_its_plists_into_cyans_scratch_folder(tmp_path: Path) -> None:
    out = tmp_path / "work" / "out.ipa"
    seen: dict = {}

    def cyan(cmd, **kw):
        plist = Path(cmd[cmd.index("-l") + 1])
        seen["inside"] = plist.parent == Path(kw["env"]["TMPDIR"].rstrip("/"))
        seen["there"] = plist.is_file()
        out.write_bytes(b"not a zip: nothing new was asked of cyan that verify reads")
        return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")

    with patch("subprocess.run", side_effect=cyan), \
         patch("graft_ipa.cyan_runner.verify_applied"):
        run_cyan(make_cfg(tmp_path), _app(info_plist={"UIRequiresFullScreen": True}),
                 tmp_path / "in.ipa", out)
    assert seen == {"inside": True, "there": True}
    assert not list((tmp_path / "work").glob(".cyan-tmp-*")), "removed with cyan's scratch folder"


# ---- verify_applied: cyan exits 0 on three failures (spec §2, §9.4) ----

GOOD_ICONS = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["cyan_1234567a60x60"],
                                      "CFBundleIconName": "cyan_1234567a"}}
GOOD_IPAD_ICONS = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["cyan_1234567a60x60",
                                                                 "cyan_1234567a76x76"],
                                           "CFBundleIconName": "cyan_1234567a"}}
ICON_FILES = ("cyan_1234567a60x60@2x.png", "cyan_1234567a76x76@2x~ipad.png")


def _output(tmp_path: Path, info: dict, files=ICON_FILES) -> Path:
    path = tmp_path / "out.ipa"
    base = {"CFBundleIdentifier": "com.example.app", "CFBundleExecutable": "Example"}
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", plistlib.dumps({**base, **info}))
        zf.writestr("Payload/Example.app/Example", b"a binary")
        for name in files:
            zf.writestr(f"Payload/Example.app/{name}", b"png")
    return path


GOOD = {
    "CFBundleShortVersionString": "99.0", "CFBundleVersion": "99.0", "MinimumOSVersion": "15.0",
    "CFBundleIcons": GOOD_ICONS, "CFBundleIcons~ipad": GOOD_IPAD_ICONS,
    "UIRequiresFullScreen": True, "UIFileSharingEnabled": True,
    "UISupportsDocumentBrowser": True, "LSSupportsOpeningDocumentsInPlace": True,
}
ASKED = CyanOptions(app_version="99.0", minimum_ios="15.0", icon=ICON,
                    info_plist={"UIRequiresFullScreen": True}, enable_documents=True)


def test_an_output_with_everything_asked_passes(tmp_path: Path) -> None:
    verify_applied(_output(tmp_path, GOOD), ASKED, output="")


@pytest.mark.parametrize("drop, says", [
    ("CFBundleVersion", "the version"),
    ("MinimumOSVersion", "the minimum iOS"),
    ("UIRequiresFullScreen", "UIRequiresFullScreen"),
    ("LSSupportsOpeningDocumentsInPlace", "Show its Documents in Files"),
    ("CFBundleIcons", "the icon"),
])
def test_an_output_without_one_fails_the_build(tmp_path: Path, drop: str, says: str) -> None:
    info = {k: v for k, v in GOOD.items() if k != drop}
    with pytest.raises(CyanError) as exc:
        verify_applied(_output(tmp_path, info), ASKED, output="")
    assert exc.value.message.startswith("cyan didn't apply what Graft asked: ")
    assert says in exc.value.message


def test_icon_keys_naming_files_that_arent_there_fail(tmp_path: Path) -> None:
    with pytest.raises(CyanError, match="the icon"):
        verify_applied(_output(tmp_path, GOOD, files=()), ASKED, output="")


@pytest.mark.parametrize("line, opts, says", [
    ("[?] pillow is not installed, -k is not available", CyanOptions(icon=ICON),
     "cyan didn't change the icon: the cyan in use has no Pillow (a cyan from PATH?)"),
    ("[!] couldn't parse /tmp/x.plist", CyanOptions(info_plist={"A": True}),
     "cyan didn't set the Info.plist keys: it couldn't read the file Graft gave it"),
    ("[!] failed to merge new entitlements, are they valid?",
     CyanOptions(export_entitlements={"get-task-allow": True}),
     "cyan didn't add the entitlements: ldid refused them"),
])
def test_each_soft_failure_line_fails_the_build(tmp_path: Path, line, opts, says: str) -> None:
    with pytest.raises(CyanError) as exc:
        verify_applied(_output(tmp_path, GOOD), opts, output=f"[*] ok\n{line}\n")
    assert exc.value.message == says


def test_a_soft_failure_line_for_something_graft_didnt_ask_is_cyans_business(tmp_path: Path) -> None:
    verify_applied(_output(tmp_path, GOOD), CyanOptions(app_version="99.0"),
                   output="[?] pillow is not installed, -k is not available\n")


def test_with_nothing_new_asked_the_output_is_not_opened(tmp_path: Path) -> None:
    out = tmp_path / "out.ipa"
    out.write_bytes(b"not a zip")
    verify_applied(out, CyanOptions(display_name="Example+"), output="")


def test_the_entitlements_are_read_off_the_main_binary(tmp_path: Path, monkeypatch) -> None:
    out = _output(tmp_path, GOOD)
    asked = CyanOptions(export_entitlements={"get-task-allow": True, "platform-application": True})
    monkeypatch.setattr(macho, "entitlements_from", lambda f, name, size: {"get-task-allow": True})
    with pytest.raises(CyanError, match="the binary lacks platform-application"):
        verify_applied(out, asked, output="")
    monkeypatch.setattr(macho, "entitlements_from",
                        lambda f, name, size: {"get-task-allow": True, "platform-application": True})
    verify_applied(out, asked, output="")


def test_a_watch_app_left_behind_fails(tmp_path: Path) -> None:
    out = _output(tmp_path, GOOD, files=(*ICON_FILES, "Watch/Example Watch.app/Info.plist"))
    with pytest.raises(CyanError, match="the Apple Watch app"):
        verify_applied(out, CyanOptions(remove_watch_app=True), output="")


def test_a_real_run_checks_cyans_output(tmp_path: Path) -> None:
    out = tmp_path / "work" / "out.ipa"

    def cyan(cmd, **kw):
        _output(tmp_path / "work", {"CFBundleShortVersionString": "1.0", "CFBundleVersion": "1"})
        return subprocess.CompletedProcess(cmd, 0, stdout="[*] done\n", stderr="")

    with patch("subprocess.run", side_effect=cyan), pytest.raises(CyanError) as exc:
        run_cyan(make_cfg(tmp_path), _app(app_version="99.0"), tmp_path / "in.ipa", out)
    assert exc.value.message.startswith("cyan didn't apply what Graft asked: the version")


@pytest.mark.parametrize("dry_run", [True, False])
def test_a_value_no_plist_can_hold_is_a_cyan_error(tmp_path: Path, dry_run: bool) -> None:
    """A value that reached `CyanOptions` without the checks (config.yaml's
    loader refuses one) stops the build in words, not with plistlib's
    ValueError."""
    cfg = make_cfg(tmp_path)
    with patch("subprocess.run", side_effect=lambda *a, **k: pytest.fail("cyan ran")), \
         pytest.raises(CyanError) as exc:
        run_cyan(cfg, _app(info_plist={"UIExampleKey": "a\x01b"}),
                 tmp_path / "in.ipa", tmp_path / "work" / "out.ipa", dry_run=dry_run)
    assert exc.value.message.startswith("the Info.plist keys for example can't be written as a plist")
    # Info.plist keys are in Edit App's Modifications group (D§6.4).
    assert "Edit App › Modifications" in exc.value.hint
    with pytest.raises(CyanError, match="the entitlements for example can't be written"):
        build_command(cfg, _app(export_entitlements={"k": "a\x01"}),
                      tmp_path / "in.ipa", tmp_path / "out.ipa")


def test_show_its_documents_and_an_extra_args_plist_stop_the_build(tmp_path: Path) -> None:
    with pytest.raises(CyanError) as exc:
        build_command(make_cfg(tmp_path), _app(enable_documents=True, extra_args=["-l", "/x.plist"]),
                      tmp_path / "in.ipa", tmp_path / "out.ipa")
    assert exc.value.message.startswith("cyan.extra_args for example passes -l, which sets "
                                        "enable_documents too")


def test_the_check_after_cyan_names_no_flag_for_the_app_and_a_command_for_terminal(
    tmp_path: Path,
) -> None:
    with pytest.raises(CyanError) as exc:
        verify_applied(_output(tmp_path, {}), CyanOptions(app_version="99.0"), output="")
    assert "--" not in exc.value.hint
    assert "`graft --check`" in exc.value.cli_hint


def test_the_outputs_info_plist_is_read_bounded_as_every_other(tmp_path: Path) -> None:
    """The release review's finding 17: only a member whose read can be
    bounded, and no more than an Info.plist ever is."""
    lzma = tmp_path / "lzma.ipa"
    with zipfile.ZipFile(lzma, "w") as zf:
        zf.writestr("Payload/Example.app/Info.plist", plistlib.dumps(GOOD), compress_type=zipfile.ZIP_LZMA)
    with pytest.raises(CyanError, match="compressed in a way Graft doesn't read"):
        verify_applied(lzma, CyanOptions(app_version="99.0"), output="")
    huge = _output(tmp_path, {**GOOD, "Padding": "x" * (4 * 1024 * 1024)})
    with pytest.raises(CyanError, match="larger than any app's"):
        verify_applied(huge, CyanOptions(app_version="99.0"), output="")


@pytest.mark.parametrize("asked, got", [
    (1, True), (True, 1), (1.0, 1), (1, 1.0), ([1, 2], [True, 2]),
    ({"a": True, "b": [1]}, {"a": 1, "b": [True]}),
])
def test_a_value_cyan_left_for_being_equal_is_applied(tmp_path: Path, asked, got) -> None:
    """cyan's `Plist.change` leaves a key whose value is already `==` the one
    asked in Python's sense (`1 == True == 1.0`, inside a dict or list too)
    and counts it done, so the check after it must too, or every build of
    such an app fails (the release review's finding 1)."""
    out = _output(tmp_path, {"UIExampleKey": got})
    verify_applied(out, CyanOptions(info_plist={"UIExampleKey": asked}), output="")


@pytest.mark.parametrize("asked, got", [(2, 1), (True, False), ("1", 1), ([1, 2], [1]), ({"a": 1}, {"a": 2})])
def test_a_value_that_isnt_what_was_asked_fails(tmp_path: Path, asked, got) -> None:
    out = _output(tmp_path, {"UIExampleKey": got})
    with pytest.raises(CyanError, match="UIExampleKey"):
        verify_applied(out, CyanOptions(info_plist={"UIExampleKey": asked}), output="")


def test_files_already_on_as_a_number_is_files_on(tmp_path: Path) -> None:
    """`-d` is `change(True, ...)` too: an app whose plist says
    `UIFileSharingEnabled = 1` keeps it, and that is on."""
    info = {**GOOD, "UIFileSharingEnabled": 1, "UISupportsDocumentBrowser": 1.0}
    verify_applied(_output(tmp_path, info), CyanOptions(enable_documents=True), output="")
    off = {**GOOD, "UIFileSharingEnabled": 0}
    with pytest.raises(CyanError, match="UIFileSharingEnabled"):
        verify_applied(_output(tmp_path, off), CyanOptions(enable_documents=True), output="")


def test_icon_keys_naming_the_apps_own_icons_arent_cyans(tmp_path: Path) -> None:
    """cyan's -k names its PNGs `cyan_<7 hex>a60x60`/`…76x76`: the app's own
    icons, all there, mean -k did nothing."""
    own = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60"], "CFBundleIconName": "AppIcon"}}
    info = {**GOOD, "CFBundleIcons": own, "CFBundleIcons~ipad": own}
    out = _output(tmp_path, info, files=("AppIcon60x60@2x.png",))
    with pytest.raises(CyanError, match="the icon"):
        verify_applied(out, CyanOptions(icon=ICON), output="")
