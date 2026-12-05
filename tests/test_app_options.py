"""The advanced options' tables (spec §3, §4.2, §9.1): one place every reader asks."""

from __future__ import annotations

import json

import pytest

from graft_ipa import app_options
from graft_ipa.config import CyanOptions
from graft_ipa.errors import ConfigError


def test_the_targets_table_is_section_4_2() -> None:
    every = {"livecontainer", "sideload", "export", "mac"}
    assert app_options.APPLIES == {
        "app_version": every,
        "minimum_ios": {"sideload", "export"},
        "icon": every,
        "info_plist": every,
        "export_entitlements": {"export"},
        "remove_watch_app": every,
        "enable_documents": {"sideload", "export"},
        "export_fakesign": {"export"},
        "thin": every,
    }


def test_each_field_a_target_skips_says_why() -> None:
    for field in app_options.FIELDS:
        for target in app_options.TARGETS:
            reason = app_options.not_used_reason(field, target)
            assert (reason is None) == app_options.applies(field, target), (field, target)
    assert app_options.not_used_reason("minimum_ios", "livecontainer") == (
        "LiveContainer doesn't check an app's minimum iOS"
    )


def test_for_target_puts_back_only_what_the_target_skips() -> None:
    full = CyanOptions(
        app_version="99.0", minimum_ios="15.0", enable_documents=True,
        export_fakesign=True, export_entitlements={"get-task-allow": True}, thin=True,
    )
    lc = app_options.for_target(full, "livecontainer")
    assert (lc.app_version, lc.thin) == ("99.0", True)
    assert (lc.minimum_ios, lc.enable_documents) == (None, False)
    assert (lc.export_fakesign, lc.export_entitlements) == (False, {})
    export = app_options.for_target(full, "export")
    assert export == full
    assert full.minimum_ios == "15.0", "the app's own options are never changed"


def test_report_lists_what_was_set_by_whether_the_target_uses_it() -> None:
    opts = CyanOptions(app_version="99.0", minimum_ios="15.0")
    applied, skipped = app_options.report(opts, "livecontainer")
    assert applied == ["app_version"]
    assert skipped == [{"field": "minimum_ios",
                        "reason": "LiveContainer doesn't check an app's minimum iOS"}]
    assert app_options.log_line(applied, skipped, "livecontainer") == (
        "Applied: version. Not used for LiveContainer: minimum iOS."
    )
    assert app_options.report(CyanOptions(), "sideload") == ([], [])
    assert app_options.log_line([], [], "sideload") is None


@pytest.mark.parametrize("name", ["app_version", "minimum_ios", "icon", "info_plist",
                                  "export_entitlements", "enable_documents"])
def test_a_cyan_file_overlaps_what_it_sets(name: str) -> None:
    """A .cyan file (`-z`) sets the version, minimum iOS, icon, Info.plist and
    entitlements after argparse, so beside any of them it's refused as their
    own flag is (the release review's 16); the check after cyan otherwise
    blamed the install."""
    assert app_options.extra_args_overlap(name, ["-z", "tweaks.cyan"]) == "-z"
    assert app_options.extra_args_overlap(name, ["--cyan=tweaks.cyan"]) == "--cyan=tweaks.cyan"


def test_a_cyan_file_beside_what_it_doesnt_set_is_fine() -> None:
    for name in ("remove_watch_app", "export_fakesign", "thin"):
        assert app_options.extra_args_overlap(name, ["-z", "tweaks.cyan"]) is None


def test_the_overlap_names_the_entry() -> None:
    assert app_options.extra_args_overlap("app_version", ["-u", "-v", "1.0"]) == "-v"
    assert app_options.extra_args_overlap("thin", ["--thin"]) == "--thin"
    # cyan's argparse doesn't take an option as a value: this -q is -q.
    assert app_options.extra_args_overlap("thin", ["-n", "-q"]) == "-q"
    assert app_options.extra_args_overlap("thin", ["-n=-q"]) is None
    assert app_options.extra_args_overlap("thin", ["-dq"]) == "-dq"
    assert app_options.extra_args_overlap("thin", ["--th"]) == "--th"
    assert app_options.extra_args_overlap("app_version", ["-v1.0"]) == "-v1.0"
    assert app_options.extra_args_overlap("icon", ["-n", "x", "-k", "/i.png"]) == "-k"
    assert app_options.extra_args_overlap("icon", []) is None


def test_show_its_documents_overlaps_an_extra_args_plist() -> None:
    """It merges LSSupportsOpeningDocumentsInPlace through `-l`, which an
    extra_args `-l` would replace (cyan takes the last)."""
    assert app_options.extra_args_overlap("enable_documents", ["-l", "/x.plist"]) == "-l"
    assert app_options.extra_args_overlap("enable_documents", ["--enable-documents"]) == "--enable-documents"
    assert app_options.extra_args_overlap("thin", ["-l", "/x.plist"]) is None


@pytest.mark.parametrize("text", ["1", "99.0", "1.10", "2026.42.0", " 99.0 "])
def test_a_version_of_one_to_three_numbers_is_taken(text: str) -> None:
    assert app_options.check_app_version(text) == text.strip()


@pytest.mark.parametrize("text", ["", "v2", "1.2.3.4", "1..2", "1.2-beta", "\uff11.\uff10"])
def test_any_other_version_is_refused(text: str) -> None:
    with pytest.raises(ConfigError) as exc:
        app_options.check_app_version(text)
    assert exc.value.message.startswith("--app-version must be one to three whole numbers")


@pytest.mark.parametrize("text, ok", [
    ("9", True), ("15.0", True), ("17.4.1", True), ("40", True),
    ("8.0", False), ("41", False), ("15.0.0.1", False), ("100", False),
])
def test_minimum_ios_is_9_to_40(text: str, ok: bool) -> None:
    if ok:
        assert app_options.check_minimum_ios(text) == text
    else:
        with pytest.raises(ConfigError):
            app_options.check_minimum_ios(text)


def test_the_add_menu_is_section_4_3_with_phase_0s_game_mode() -> None:
    assert [(e.label, e.adds) for e in app_options.ADD_MENU] == [
        ("Full screen only on iPad", {"UIRequiresFullScreen": True}),
        ("Run as an iPad app on iPad", {"UIDeviceFamily": [1, 2]}),
        ("Allow 120 Hz on ProMotion iPhones", {"CADisableMinimumFrameDurationOnPhone": True}),
        ("Allow Game Mode", {"GCSupportsGameMode": True, "LSSupportsGameMode": True,
                             "LSApplicationCategoryType": "public.app-category.games"}),
        ("Screen orientations", {"UISupportedInterfaceOrientations": list(app_options.ORIENTATIONS)}),
    ]
    for entry in app_options.ADD_MENU:
        assert app_options.check_info_plist(entry.adds) == entry.adds, entry.label


def test_livecontainer_effects_are_phase_0s() -> None:
    effects = {k: v.effects["livecontainer"] for k, v in app_options.KNOWN_KEYS.items()}
    assert effects == {
        "UIRequiresFullScreen": "none",
        "UIDeviceFamily": "conditional",
        "CADisableMinimumFrameDurationOnPhone": "untested",
        "GCSupportsGameMode": "none",
        "LSSupportsGameMode": "none",
        "LSApplicationCategoryType": "none",
        "UISupportedInterfaceOrientations": "partial",
    }
    assert app_options.KNOWN_KEYS["GCSupportsGameMode"].effects["sideload"] == "works"
    assert app_options.KNOWN_KEYS["UIRequiresFullScreen"].effects["sideload"] == "untested"
    assert "Compatibility Mode on" in app_options.KNOWN_KEYS["UIDeviceFamily"].notes["livecontainer"]


def test_no_note_claims_what_phase_0_didnt_see() -> None:
    for key, known in app_options.KNOWN_KEYS.items():
        for target, effect in known.effects.items():
            note = known.notes[target] or ""
            if effect == "untested":
                assert "works" not in note.lower(), (key, target)


@pytest.mark.parametrize("key, says", [
    ("CFBundleIdentifier", "Graft sets this itself: use Keep bundle id."),
    ("CFBundleName", "Graft sets this itself: use Display name."),
    ("CFBundleVersion", "Graft sets this itself: use Version."),
    ("MinimumOSVersion", "Graft sets this itself: use Minimum iOS."),
    ("CFBundleIcons~ipad", "Graft sets this itself: use Icon."),
    ("UISupportedDevices", "Graft sets this itself: use Strip supported devices."),
    ("LSSupportsOpeningDocumentsInPlace", "Graft sets this itself: use Show its Documents in Files."),
    ("CFBundleExecutable", "Changing this stops the app from installing."),
    ("LCPatchRevision", "LiveContainer uses keys that start with LC for itself."),
])
def test_a_refused_key_names_the_option_to_use(key: str, says: str) -> None:
    with pytest.raises(ConfigError) as exc:
        app_options.check_info_plist({key: "x"})
    assert exc.value.message == f"--info-plist can't set {key}: {says}"


def test_a_key_starting_ls_is_not_livecontainers() -> None:
    assert app_options.reserved("LSApplicationCategoryType") is None


@pytest.mark.parametrize("mapping, says", [
    ({"": True}, "--info-plist has an empty key"),
    ({" UIRequiresFullScreen": True}, "starts or ends with a space"),
    ({"A\tB": True}, "control character"),
    ({"K" * 129: True}, "longer than 128 characters"),
    ({"Key": ""}, "--info-plist: Key has an empty value"),
    ({"Key": []}, "--info-plist: Key has an empty value"),
    ({"Key": None}, "null"),
    ({"Key": [1, None]}, "null"),
    ({"Key": float("nan")}, "isn't a finite number"),
    ({"UIDeviceFamily": [1, 3]}, "UIDeviceFamily takes only 1, 2"),
    ({"UIDeviceFamily": [True]}, "UIDeviceFamily takes a list of numbers"),
    ({"UIRequiresFullScreen": "yes"}, "UIRequiresFullScreen takes a Boolean"),
    ({"UISupportedInterfaceOrientations": ["Sideways"]}, "takes only UIInterfaceOrientationPortrait"),
    ({f"K{i}": True for i in range(33)}, "Graft takes at most 32"),
    ({"K": "x" * 17000}, "larger than 16 KB"),
])
def test_a_bad_info_plist_is_refused(mapping: dict, says: str) -> None:
    with pytest.raises(ConfigError) as exc:
        app_options.check_info_plist(mapping)
    assert says in exc.value.message


@pytest.mark.parametrize("value", [
    "a\x00b", "a\rb", "a\x1fb", "line\r\n", ["ok", "a\x01"], {"Inner": "a\r"},
])
def test_a_control_character_in_a_text_value_is_refused(value: object) -> None:
    """plistlib can't write them, so every build of the app failed; and a CR
    comes back from the plist as a LF, so the check after cyan failed too."""
    with pytest.raises(ConfigError, match="control character"):
        app_options.check_info_plist({"UIExampleKey": value})
    with pytest.raises(ConfigError, match="control character"):
        app_options.check_entitlements({"com.example.entitlement": value})


@pytest.mark.parametrize("mapping", [
    {"UIExampleKey": "\ud800"}, {"K\udcff": True}, {"UIExampleKey": ["ok", "a\udcff"]},
    {"UIExampleKey": {"In\ud800ner": "x"}}, {"UIExampleKey": {"Inner": "\udfff"}},
])
def test_text_that_isnt_utf8_is_refused(mapping: dict) -> None:
    """A lone surrogate (invalid UTF-8 in argv arrives as one) saved and
    reloaded quietly, then failed every build, and the `app` event carrying
    it was one Swift's JSONDecoder refuses: the app vanished from the list."""
    with pytest.raises(ConfigError, match="UTF-8"):
        app_options.check_info_plist(mapping)
    with pytest.raises(ConfigError, match="UTF-8"):
        app_options.check_entitlements({"com.example.entitlement": mapping[next(iter(mapping))]}
                                       if "UIExampleKey" in mapping else mapping)


@pytest.mark.parametrize("value", [2**63, 2**64 - 1, -(2**63) - 1])
def test_a_whole_number_past_64_signed_bits_is_refused(value: int) -> None:
    """The app reads one past 2^63-1 as a real, and its next save sent the
    list back with a lossy real in its place (the release review's finding 4)."""
    with pytest.raises(ConfigError, match="too large a number"):
        app_options.check_info_plist({"N": value})


def test_the_ends_of_64_signed_bits_are_taken() -> None:
    mapping = {"Max": 2**63 - 1, "Min": -(2**63)}
    assert app_options.check_info_plist(mapping) == mapping


def test_a_tab_and_a_line_feed_in_a_text_value_are_taken() -> None:
    assert app_options.check_info_plist({"UIExampleKey": "a\tb\nc"}) == {"UIExampleKey": "a\tb\nc"}
    with pytest.raises(ConfigError, match="control character"):
        app_options.check_info_plist({"UIExampleKey": {"In\tner": "x"}})


def test_any_other_key_and_a_dictionary_are_taken() -> None:
    mapping = {"UIStatusBarStyle": "UIStatusBarStyleLightContent",
               "NSAppTransportSecurity": {"NSAllowsArbitraryLoads": True}, "Ratio": 1.5}
    assert app_options.check_info_plist(mapping) == mapping


def test_entitlements_take_dictionaries_and_empty_lists_but_no_null() -> None:
    ok = {"com.apple.developer.kernel.increased-memory-limit": True, "keychain-access-groups": []}
    assert app_options.check_entitlements(ok) == ok
    with pytest.raises(ConfigError, match="null"):
        app_options.check_entitlements({"a": None})
    with pytest.raises(ConfigError, match="empty key"):
        app_options.check_entitlements({"": True})


def test_json_duplicates_nan_and_non_objects_are_refused_naming_the_flag() -> None:
    with pytest.raises(ConfigError, match="--info-plist names A twice"):
        app_options.parse_json_object('{"A": 1, "A": 2}', flag="--info-plist")
    with pytest.raises(ConfigError, match="--info-plist isn't valid JSON"):
        app_options.parse_json_object('{"A": NaN}', flag="--info-plist")
    with pytest.raises(ConfigError, match="--export-entitlements must be a JSON object"):
        app_options.parse_json_object("[1]", flag="--export-entitlements")
    assert app_options.parse_json_object("{}", flag="--info-plist") == {}


def test_keep_reals_keeps_a_stored_real_the_app_sent_back_whole() -> None:
    old = {"Scale": 2.0, "Nested": {"R": 1.0, "I": 3}, "List": [1.0, 2]}
    new = {"Scale": 2, "Nested": {"R": 1, "I": 3}, "List": [1, 2], "New": 4}
    kept = app_options.keep_reals(old, new)
    assert kept == {"Scale": 2.0, "Nested": {"R": 1.0, "I": 3}, "List": [1.0, 2], "New": 4}
    assert type(kept["Scale"]) is float and type(kept["New"]) is int
    assert app_options.keep_reals({"Scale": 2.0}, {"Scale": 3})["Scale"] == 3


def test_save_warnings_name_what_the_delivery_doesnt_use() -> None:
    warnings = app_options.save_warnings("example", "livecontainer", {
        "minimum_ios": "15.0", "app_version": "99.0", "export_fakesign": True,
        "info_plist": {"UIRequiresFullScreen": True, "UIDeviceFamily": [1, 2]},
    })
    assert warnings == [
        "example is delivered by LiveContainer, and minimum_ios has no effect there: "
        "LiveContainer doesn't check an app's minimum iOS. It's kept, and applies if its "
        "delivery is sideload",
        "example's UIRequiresFullScreen: No effect in LiveContainer: iOS uses LiveContainer's "
        "own setting.",
    ]
    assert app_options.save_warnings("example", "sideload", {"minimum_ios": "15.0"}) == []


def test_save_warnings_name_only_keys_this_save_adds_or_changes() -> None:
    before = {"UIRequiresFullScreen": True, "GCSupportsGameMode": True}
    warnings = app_options.save_warnings("example", "livecontainer", {
        "info_plist": {"UIRequiresFullScreen": True, "GCSupportsGameMode": False,
                       "LSSupportsGameMode": True},
    }, before=before)
    assert [w.split(":")[0] for w in warnings] == [
        "example's GCSupportsGameMode", "example's LSSupportsGameMode"]


@pytest.mark.parametrize("a, b, same", [
    (True, True, True), (1, 1, True), ([1, 2], (1, 2), True), ({"A": [1.5]}, {"A": [1.5]}, True),
    (True, 1, False), (1, 1.0, False), ({"A": 1}, {"A": True}, False), ([1], [1, 2], False),
    ({"A": 1}, {"B": 1}, False), ("1", 1, False),
])
def test_same_value_tells_the_types_a_plist_tells(a, b, same: bool) -> None:
    assert app_options.same_value(a, b) is same


def test_the_log_line_leaves_out_what_only_an_export_uses() -> None:
    opts = CyanOptions(app_version="99.0", export_fakesign=True,
                       export_entitlements={"get-task-allow": True})
    for target in ("livecontainer", "sideload", "mac"):
        applied, skipped = app_options.report(opts, target)
        assert [s["field"] for s in skipped] == ["export_entitlements", "export_fakesign"]
        assert app_options.log_line(applied, skipped, target) == "Applied: version."
    applied, skipped = app_options.report(CyanOptions(export_fakesign=True), "sideload")
    assert app_options.log_line(applied, skipped, "sideload") is None


def test_describe_carries_the_five_tables() -> None:
    d = json.loads(json.dumps(app_options.describe()))
    assert set(d) == {"app_option_targets", "info_plist_keys", "info_plist_add_menu",
                      "info_plist_other_key_notes", "info_plist_reserved"}
    assert d["app_option_targets"]["minimum_ios"] == ["export", "sideload"]
    assert d["info_plist_keys"]["UIDeviceFamily"]["allowed"] == [1, 2]
    assert d["info_plist_keys"]["UIRequiresFullScreen"]["type"] == "boolean"
    assert {"prefix": "LC", "reason": "LiveContainer uses keys that start with LC for itself.",
            "flag": None} in d["info_plist_reserved"]
