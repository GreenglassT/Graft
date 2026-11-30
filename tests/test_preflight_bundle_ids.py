"""Pre-flight checks that the signing profile covers every bundle id cyan
will write (`preflight.check_bundle_ids_covered`).

A profile for one App ID (`TEAM.com.example.app`), a renamed bundle id
(`keep_bundle_id: false`, cyan's `.plus`), an app extension the profile's App
ID doesn't cover, an `exact_app_id` auto profile beside a rename, or a
per-app profile kept after a rename: each built for minutes, and the device
then refused the install with a hint about the wrong thing. The row reads
the profile's `application-identifier` and fnmatches it against the bundle
ids the build will have, before stage 2.
"""

from __future__ import annotations

import plistlib
import zipfile
from pathlib import Path

import pytest

from graft_ipa import cyan_runner, mobileprovision, preflight
from graft_ipa.config import AppConfig, AppStoreConnectConfig, Config, CyanOptions, SigningConfig

ROW = preflight.BUNDLE_IDS_CHECK_NAME
TEAM = "ABCDE12345"


def _profile(path: Path, app_id: str | None) -> Path:
    entitlements = {"get-task-allow": True}
    if app_id is not None:
        entitlements["application-identifier"] = f"{TEAM}.{app_id}"
    path.write_bytes(plistlib.dumps({
        "Name": "Example", "TeamIdentifier": [TEAM], "ApplicationIdentifierPrefix": [TEAM],
        "Entitlements": entitlements,
    }))
    return path


def _ipa(cache: Path, extensions: dict[str, str] | None = None) -> Path:
    path = cache / "com.example.app_1.0.ipa"
    cache.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w") as zf:
        zf.writestr("Payload/App.app/Info.plist", plistlib.dumps({
            "CFBundleIdentifier": "com.example.app", "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "App"}))
        for where, bundle_id in (extensions or {}).items():
            zf.writestr(f"Payload/App.app/{where}/Info.plist",
                        plistlib.dumps({"CFBundleIdentifier": bundle_id}))
    return path


def _cfg(tmp_path: Path, app_id: str | None = "com.example.app", **app_fields) -> tuple[Config, AppConfig]:
    cyan = app_fields.pop("cyan", CyanOptions())
    app = AppConfig(name="example", bundle_id="com.example.app", preferred_version="latest",
                    tweaks=[], cyan=cyan, delivery=app_fields.pop("delivery", "sideload"),
                    **app_fields)
    cfg = Config(
        path=tmp_path / "config.yaml",
        signing=SigningConfig(cert=tmp_path / "cert.p12", cert_password_env="X",
                              profile=_profile(tmp_path / "wildcard.mobileprovision", app_id),
                              team_id=TEAM),
        cache_dir=tmp_path / "cache", built_dir=tmp_path / "built",
        tweaks_dir=tmp_path / "tweaks", state_dir=tmp_path / "state",
        apps={"example": app},
        app_store_connect=AppStoreConnectConfig(
            key_id="KEY", issuer_id="ISSUER", key_file=tmp_path / "key.p8",
            device_udids=["PLACEHOLDER-PHONE-ONE"], profile_cache_dir=tmp_path / "profiles"),
    )
    return cfg, app


def _row(cfg: Config, app: AppConfig):
    rows = [r for r in preflight.check_bundle_ids_covered(cfg, app) if r.name == ROW]
    return rows[0] if rows else None


# ---------- the pattern ----------

@pytest.mark.parametrize(("pattern", "bundle_id", "covered"), [
    ("com.example.app", "com.example.app", True),
    ("com.example.app", "com.example.app.plus", False),
    ("com.example.*", "com.example.app.plus", True),
    ("com.example.*", "com.other.app", False),
    ("*", "anything.at.all", True),
    ("com.example.app", "COM.Example.App", True),
    # Unconfirmed whether the device takes `tv.example.*` for `tv.example`:
    # never refused on it, so a working build is never stopped.
    ("tv.example.*", "tv.example", True),
])
def test_covers(pattern, bundle_id, covered) -> None:
    assert mobileprovision.covers(pattern, bundle_id) is covered


def test_the_pattern_is_the_application_identifier_without_its_prefix() -> None:
    assert mobileprovision.app_id_pattern(
        {"Entitlements": {"application-identifier": f"{TEAM}.com.example.*"}}) == "com.example.*"
    assert mobileprovision.app_id_pattern({"Entitlements": {}}) is None
    assert mobileprovision.app_id_pattern({"Entitlements": {"application-identifier": 5}}) is None


# ---------- what cyan writes ----------

def test_cyan_writes_the_renamed_id_and_renames_extensions(tmp_path: Path) -> None:
    ipa = _ipa(tmp_path / "cache", {"PlugIns/Widget.appex": "com.example.app.widget"})
    _c, app = _cfg(tmp_path, cyan=CyanOptions(keep_bundle_id=False))

    assert cyan_runner.written_bundle_ids(app, ipa) == ["com.example.app.plus",
                                                       "com.example.app.plus.widget"]


def test_stripped_extensions_arent_written(tmp_path: Path) -> None:
    ipa = _ipa(tmp_path / "cache", {"PlugIns/Widget.appex": "com.example.app.widget"})
    _c, app = _cfg(tmp_path, cyan=CyanOptions(strip_extensions=True))
    assert cyan_runner.written_bundle_ids(app, ipa) == ["com.example.app"]
    _c, app = _cfg(tmp_path, cyan=CyanOptions(extra_args=["-e"]))
    assert cyan_runner.written_bundle_ids(app, ipa) == ["com.example.app"]


# ---------- the row ----------

def test_an_explicit_profile_for_the_kept_id_passes(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path)
    _ipa(cfg.cache_dir)

    assert _row(cfg, app).ok is True


def test_an_explicit_profile_and_a_renamed_id_fails_before_the_build(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path, cyan=CyanOptions(keep_bundle_id=False))
    _ipa(cfg.cache_dir)

    row = _row(cfg, app)
    assert row.ok is False
    assert "com.example.app.plus" in row.detail
    assert "Keep bundle id" in row.hint


def test_an_extension_the_profile_doesnt_cover_fails(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path)
    _ipa(cfg.cache_dir, {"PlugIns/Widget.appex": "com.example.app.widget"})

    row = _row(cfg, app)
    assert row.ok is False
    assert "com.example.app.widget" in row.detail
    assert "Strip extensions" in row.hint


@pytest.mark.parametrize("app_id", ["com.example.*", "*"])
def test_a_wildcard_covers_a_rename_and_its_extensions(tmp_path: Path, app_id: str) -> None:
    cfg, app = _cfg(tmp_path, app_id, cyan=CyanOptions(keep_bundle_id=False))
    _ipa(cfg.cache_dir, {"PlugIns/Widget.appex": "com.example.app.widget"})

    assert _row(cfg, app).ok is True


def test_a_per_app_profile_for_another_id_fails(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path, profile_override=_profile(tmp_path / "other.mobileprovision",
                                                         "com.example.old"))
    _ipa(cfg.cache_dir)

    assert _row(cfg, app).ok is False


def test_an_exact_auto_profile_beside_a_rename_fails(tmp_path: Path) -> None:
    """Graft makes it for the app's own id, and cyan writes `.plus`."""
    cfg, app = _cfg(tmp_path, auto_profile=True, exact_app_id=True,
                    cyan=CyanOptions(keep_bundle_id=False))
    _ipa(cfg.cache_dir)

    row = _row(cfg, app)
    assert row.ok is False
    assert "com.example.app.plus" in row.detail


def test_a_wildcard_auto_profile_passes_without_being_on_disk(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path, auto_profile=True, cyan=CyanOptions(keep_bundle_id=False))
    _ipa(cfg.cache_dir)

    assert _row(cfg, app).ok is True


@pytest.mark.parametrize("app_id", [None])
def test_a_profile_naming_no_app_id_says_nothing(tmp_path: Path, app_id) -> None:
    cfg, app = _cfg(tmp_path, app_id)
    assert _row(cfg, app) is None


def test_nothing_staged_still_checks_the_main_id(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path, cyan=CyanOptions(keep_bundle_id=False))

    assert _row(cfg, app).ok is False


def test_a_livecontainer_app_isnt_checked(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path, delivery="livecontainer", cyan=CyanOptions(keep_bundle_id=False))
    assert preflight.check_bundle_ids_covered(cfg, app) == []


def test_a_builds_preflight_has_the_row(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path, cyan=CyanOptions(keep_bundle_id=False))
    _ipa(cfg.cache_dir)

    rows = preflight.run_all_checks(cfg, delivery="sideload", will_install=False, app=app)

    assert [r.ok for r in rows if r.name == ROW] == [False]


# --- extra_args read as cyan reads them (2.4.2 review) ---------------------------

@pytest.mark.parametrize("extra", [["--remove-extensions"], ["--remove-ext"], ["-ue"], ["-g"]])
def test_extensions_extra_args_remove_arent_written(tmp_path: Path, extra) -> None:
    """`-g` removes the encrypted ones, which can't be told from here: none
    is counted, so the row never refuses over one cyan removes."""
    ipa = _ipa(tmp_path / "cache", {"PlugIns/Widget.appex": "com.example.app.widget"})
    _c, app = _cfg(tmp_path, cyan=CyanOptions(extra_args=extra))
    assert cyan_runner.written_bundle_ids(app, ipa) == ["com.example.app"]


@pytest.mark.parametrize(("keep", "extra"), [
    (True, ["-b", "com.example.other"]),
    (False, ["-b=com.example.other"]),
    (False, ["-b", "com.example.first", "-b", "com.example.other"]),
])
def test_the_last_bundle_id_in_extra_args_is_the_apps(tmp_path: Path, keep, extra) -> None:
    """cyan takes the last `-b`, and extra_args come after Graft's own."""
    ipa = _ipa(tmp_path / "cache", {"PlugIns/Widget.appex": "com.example.app.widget"})
    _c, app = _cfg(tmp_path, cyan=CyanOptions(keep_bundle_id=keep, extra_args=extra))
    assert cyan_runner.written_bundle_ids(app, ipa) == ["com.example.other",
                                                       "com.example.other.widget"]


def test_a_bundle_id_from_extra_args_is_checked(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path, cyan=CyanOptions(extra_args=["-b", "com.other.app"]))
    _ipa(cfg.cache_dir)

    row = _row(cfg, app)
    assert row.ok is False and "com.other.app" in row.detail


@pytest.mark.parametrize("extra", [["-l", "extra.plist"], ["-z", "my.cyan"], ["--cyan=my.cyan"], ["-b"]])
def test_extra_args_that_may_change_the_bundle_id_unseen_skip_the_row(tmp_path: Path, extra) -> None:
    """A merged plist or a .cyan file may set it, and a `-b` with no value
    can't be read: no claim, so no refusal."""
    cfg, app = _cfg(tmp_path, cyan=CyanOptions(keep_bundle_id=False, extra_args=extra))
    _ipa(cfg.cache_dir)

    assert _row(cfg, app) is None


# --- the hints offer only what would fix it (2.4.2 review) -----------------------

def test_keep_bundle_id_is_offered_when_the_apps_own_id_is_covered(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path, "com.example.app", cyan=CyanOptions(keep_bundle_id=False))
    _ipa(cfg.cache_dir)
    assert "Keep bundle id" in _row(cfg, app).hint


def test_keep_bundle_id_isnt_offered_when_it_wouldnt_help(tmp_path: Path) -> None:
    """The profile covers neither the app's own id nor the renamed one."""
    cfg, app = _cfg(tmp_path, "com.other.*", cyan=CyanOptions(keep_bundle_id=False))
    _ipa(cfg.cache_dir)
    row = _row(cfg, app)
    assert row.ok is False and "Keep bundle id" not in row.hint


def test_the_exact_profile_fix_is_offered_only_when_it_is_on_and_in_plain_words(tmp_path: Path) -> None:
    cfg, app = _cfg(tmp_path, auto_profile=True, exact_app_id=True,
                    cyan=CyanOptions(keep_bundle_id=False))
    _ipa(cfg.cache_dir)
    hint = _row(cfg, app).hint
    assert "wildcard App ID" in hint
    assert "exact_app_id" not in hint

    cfg, app = _cfg(tmp_path, auto_profile=True,
                    cyan=CyanOptions(extra_args=["-b", "com.other.app"]))
    hint = _row(cfg, app).hint
    assert "wildcard App ID" not in hint and "exact_app_id" not in hint
    assert "Keep bundle id" not in hint, "extra_args' -b would still win"


def test_keep_bundle_id_isnt_offered_over_a_bundle_id_in_extra_args(tmp_path: Path) -> None:
    """extra_args' `-b` comes after Graft's own and wins either way."""
    cfg, app = _cfg(tmp_path, "com.example.app",
                    cyan=CyanOptions(keep_bundle_id=False, extra_args=["-b", "com.other.app"]))
    _ipa(cfg.cache_dir)
    row = _row(cfg, app)
    assert row.ok is False and "Keep bundle id" not in row.hint
