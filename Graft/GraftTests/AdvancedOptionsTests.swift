import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// The app's copy of the advanced options' tables, and the plist values the
/// `app` event carries. `CLIContractTests` pins the tables to `--describe`.
final class AdvancedOptionsTests: XCTestCase {
    private func value(_ json: String) throws -> PlistValue {
        try JSONDecoder().decode(PlistValue.self, from: Data(json.utf8))
    }

    func test_plist_values_decode_as_the_cli_writes_them() throws {
        XCTAssertEqual(try value(#"{"b":true,"i":2,"r":2.5,"t":"x","l":[1,"a"],"d":{"k":false}}"#),
                       .dictionary(["b": .bool(true), "i": .integer(2), "r": .real(2.5), "t": .text("x"),
                                    "l": .list([.integer(1), .text("a")]), "d": .dictionary(["k": .bool(false)])]))
    }

    /// The limit `app_options.keep_reals` answers on the CLI's side.
    func test_a_whole_number_real_decodes_as_an_integer() throws {
        XCTAssertEqual(try value("2.0"), .integer(2))
    }

    func test_json_sorts_keys_escapes_text_and_keeps_a_reals_point() {
        let mapping: [String: PlistValue] = ["b": .real(2.0), "a": .text("x\"y"), "c": .list([.bool(true)])]
        XCTAssertEqual(PlistValue.json(mapping), #"{"a":"x\"y","b":2.0,"c":[true]}"#)
    }

    func test_the_targets_lock_minimum_ios_and_files_on_livecontainer() {
        XCTAssertFalse(AdvancedOptions.applies(.minimumIOS, to: .livecontainer))
        XCTAssertFalse(AdvancedOptions.applies(.enableDocuments, to: .livecontainer))
        XCTAssertTrue(AdvancedOptions.applies(.minimumIOS, to: .sideload))
        XCTAssertTrue(AdvancedOptions.applies(.appVersion, to: .livecontainer))
        XCTAssertFalse(AdvancedOptions.applies(.exportFakesign, to: .sideload))
    }

    func test_the_livecontainer_menu_disables_what_does_nothing_and_says_when_ipad_works() {
        let menu = AdvancedOptions.menu(for: .livecontainer)
        XCTAssertEqual(menu.map(\.label), ["Full screen only on iPad", "Run as an iPad app on iPad",
                                           "Allow 120 Hz on ProMotion iPhones", "Allow Game Mode",
                                           "Screen orientations"])
        XCTAssertEqual(menu.filter { !$0.enabled }.map(\.label), ["Full screen only on iPad", "Allow Game Mode"])
        XCTAssertEqual(menu[0].condition, "no effect in LiveContainer")
        XCTAssertEqual(menu[1].condition, "needs Compatibility Mode")
        XCTAssertTrue(menu[1].enabled)
        XCTAssertEqual(menu[3].keys, ["GCSupportsGameMode", "LSSupportsGameMode", "LSApplicationCategoryType"])
        XCTAssertEqual(menu[4].condition, "limited in LiveContainer")
    }

    func test_the_sideload_menu_offers_everything() {
        XCTAssertTrue(AdvancedOptions.menu(for: .sideload).allSatisfy(\.enabled))
    }

    /// Phase 0: what Graft hasn't tried on a delivery says so in the menu,
    /// in the words of the row's tag (the iPad rows and 120 Hz on Sideload,
    /// 120 Hz in LiveContainer).
    func test_a_menu_entry_graft_hasnt_tried_says_untested() {
        XCTAssertEqual(AdvancedOptions.menu(for: .sideload).map(\.condition),
                       ["untested on iPad", "untested on iPad", "untested", nil, nil])
        XCTAssertEqual(AdvancedOptions.menu(for: .livecontainer)[2].condition, "untested")
        XCTAssertEqual(AdvancedOptions.menu(for: .livecontainer)[2].title,
                       "Allow 120 Hz on ProMotion iPhones — CADisableMinimumFrameDurationOnPhone (untested)")
    }

    /// The refusals name Edit App's controls by their 2.7 names (D§5.3).
    func test_a_refused_key_and_a_prefix_name_the_option() {
        XCTAssertEqual(AdvancedOptions.reservedReason("CFBundleIdentifier"),
                       "Graft sets this itself: use Keep bundle ID.")
        XCTAssertEqual(AdvancedOptions.reservedReason("CFBundleDisplayName"), "Graft sets this itself: use Name.")
        XCTAssertEqual(AdvancedOptions.reservedReason("CFBundleVersion"),
                       "Graft sets this itself: use Version number.")
        XCTAssertEqual(AdvancedOptions.reservedReason("LCPatchRevision"),
                       "LiveContainer uses keys that start with LC for itself.")
        XCTAssertNil(AdvancedOptions.reservedReason("LSApplicationCategoryType"))
    }

    /// Tone §2 #38 and #39, in the notes the rows' tooltips show.
    func test_the_notes_say_untested_on_ipad_and_more_reliable() {
        XCTAssertEqual(AdvancedOptions.knownKeys["UIRequiresFullScreen"]?.notes["sideload"],
                       "On iPad only. Untested on iPad.")
        XCTAssertEqual(AdvancedOptions.knownKeys["UIDeviceFamily"]?.notes["sideload"],
                       "The app's layout may not fit an iPad. Untested on iPad.")
        XCTAssertEqual(AdvancedOptions.knownKeys["UISupportedInterfaceOrientations"]?.notes["livecontainer"],
                       "In LiveContainer, LiveContainer's own list limits what iOS allows on iPhone. Its "
                        + "Orientation Lock is more reliable.")
    }

    func test_no_string_the_app_shows_names_a_cli_flag() {
        let shown = [AdvancedOptions.versionHelp, AdvancedOptions.minimumOSHelp(.ios),
                     AdvancedOptions.minimumOSWarning(.ios), AdvancedOptions.minimumIOSLock,
                     AdvancedOptions.iconHelp, AdvancedOptions.documentsHelp, AdvancedOptions.documentsLock,
                     AdvancedOptions.removeWatchLock, AdvancedOptions.infoPlistHelp, AdvancedOptions.infoPlistWarning,
                     AdvancedOptions.exportHelp, AdvancedOptions.sideloadEntitlements, AdvancedOptions.thinHelp,
                     AdvancedOptions.stripExtensionsHelp, AdvancedOptions.stripSupportedDevicesHelp,
                     AdvancedOptions.compressionHelp, AdvancedOptions.versionProblem, AdvancedOptions.minimumIOSProblem]
            + AdvancedOptions.reserved.map(\.reason)
            + AdvancedOptions.knownKeys.values.flatMap { $0.notes.values.compactMap { $0 } }
            + AdvancedOptions.otherKeyNotes.values.compactMap { $0 }
        for text in shown { XCTAssertFalse(text.contains("--"), text) }
    }

    // MARK: - The app record, from both CLIs

    static func appLine(advanced: [String: Any]?) -> String {
        var json: [String: Any] = [
            "type": "app", "name": "example", "bundle_id": "com.example.app", "preferred_version": "latest",
            "tweaks": [], "display_name": "Example", "delivery": "livecontainer", "auto_profile": false,
            "keep_bundle_id": true, "strip_extensions": false, "strip_supported_devices": true,
            "compression_level": 6,
        ]
        if let advanced {
            json.merge([
                "app_version": NSNull(), "minimum_ios": NSNull(), "icon": NSNull(), "info_plist": [String: Any](),
                "export_entitlements": [String: Any](), "remove_watch_app": false, "enable_documents": false,
                "export_fakesign": false, "thin": false,
            ]) { $1 }
            json.merge(advanced) { $1 }
        }
        let data = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func record(advanced: [String: Any]?) throws -> AppRecord {
        guard case let .app(record) = try BuildEvent.decode(line: appLine(advanced: advanced)) else {
            throw XCTSkip("not an app event")
        }
        return record
    }

    func test_a_2_4_cli_reports_no_advanced_options() throws {
        let app = try Self.record(advanced: nil)
        XCTAssertFalse(app.reportsAdvancedOptions)
    }

    func test_a_2_5_cli_reports_them_unset_or_set() throws {
        let unset = try Self.record(advanced: [:])
        XCTAssertTrue(unset.reportsAdvancedOptions)
        let set = try Self.record(advanced: ["app_version": "99.0", "icon": "/x/icons/example-1a2b3c4d.png",
                                             "info_plist": ["UIDeviceFamily": [1, 2]], "thin": true])
        XCTAssertEqual(set.appVersion, "99.0")
        XCTAssertEqual(set.icon, "/x/icons/example-1a2b3c4d.png")
        XCTAssertEqual(set.infoPlist, ["UIDeviceFamily": .list([.integer(1), .integer(2)])])
        XCTAssertTrue(set.thin)
    }

    // MARK: - Rows and lists

    func test_a_row_is_made_from_each_kind_of_value() {
        XCTAssertEqual(PlistEntry(key: "A", value: .bool(false)).kind, .boolean)
        XCTAssertEqual(PlistEntry(key: "A", value: .list([.integer(1), .integer(2)])).text, "1, 2")
        XCTAssertEqual(PlistEntry(key: "A", value: .list([.integer(1), .integer(2)])).kind, .numberList)
        XCTAssertEqual(PlistEntry(key: "A", value: .list([.text("a"), .text("b")])).kind, .textList)
        XCTAssertEqual(PlistEntry(key: "A", value: .real(1.5)).kind, .fixed)
        XCTAssertEqual(PlistEntry(key: "A", value: .dictionary(["k": .bool(true)])).kind, .fixed)
        XCTAssertEqual(PlistEntry(key: "A", value: .list([.bool(true)])).kind, .fixed)
    }

    /// Reviewer N4: a list of text the comma-separated field can't give back
    /// as it came is shown read-only, so a save can't split or trim it.
    func test_a_text_list_the_field_cant_hold_is_read_only() {
        for items in [["a,b"], [" a"], ["a "], [""], ["a\nb"], ["a", "b, c"]] {
            let row = PlistEntry(key: "A", value: .list(items.map(PlistValue.text)))
            XCTAssertEqual(row.kind, .fixed, "\(items)")
            XCTAssertEqual(row.value, .list(items.map(PlistValue.text)), "kept as it came: \(items)")
        }
        XCTAssertEqual(PlistEntry(key: "A", value: .list([.text("a b"), .text("c")])).kind, .textList)
    }

    func test_a_rows_value_is_what_it_would_send() {
        var row = PlistEntry(key: "A", kind: .number)
        row.text = " 7 "
        XCTAssertEqual(row.value, .integer(7))
        row.text = "seven"
        XCTAssertNil(row.value)
        row.kind = .numberList
        row.text = "1, 2,"
        XCTAssertEqual(row.value, .list([.integer(1), .integer(2)]))
        row.kind = .text
        row.text = ""
        XCTAssertNil(row.value, "an empty value is no value")
    }

    func test_two_lists_with_the_same_keys_and_values_are_equal_in_any_order() {
        let a = PlistList(["A": .bool(true), "B": .integer(1)])
        var b = PlistList(["B": .integer(1)])
        b.rows.append(PlistEntry(key: "A", value: .bool(true)))
        XCTAssertEqual(a, b)
        b.rows[1].bool = false
        XCTAssertNotEqual(a, b)
    }

    private func problem(_ key: String, _ value: PlistValue = .bool(true), refusing: Bool = true,
                         also: [PlistEntry] = []) -> String? {
        let row = PlistEntry(key: key, value: value)
        return AdvancedOptions.problem(of: row, in: PlistList(rows: [row] + also), refusing: refusing)
    }

    func test_each_row_problem_is_named() {
        XCTAssertEqual(problem("CFBundleIdentifier", .text("x")), "Graft sets this itself: use Keep bundle ID.")
        XCTAssertNil(problem("CFBundleIdentifier", .text("x"), refusing: false), "entitlements refuse nothing")
        XCTAssertEqual(problem(""), AdvancedOptions.keyEmpty)
        XCTAssertEqual(problem(" A"), AdvancedOptions.keySpaces)
        XCTAssertEqual(problem("A\u{7F}"), AdvancedOptions.keySpaces)
        XCTAssertEqual(problem(String(repeating: "K", count: 129)), AdvancedOptions.keyTooLong)
        XCTAssertNil(problem(String(repeating: "K", count: 128)))
        XCTAssertEqual(problem("A", also: [PlistEntry(key: "A", value: .bool(false))]), AdvancedOptions.listedTwice)
        XCTAssertEqual(problem("UIRequiresFullScreen", .text("yes")), "UIRequiresFullScreen takes a Boolean.")
        XCTAssertEqual(problem("UIDeviceFamily", .list([.integer(3)])), "UIDeviceFamily takes only 1, 2.")
        XCTAssertNil(problem("UIStatusBarHidden"))
    }

    /// Reviewer S1, the CLI's `plist_value`: text may hold a tab or a line
    /// feed and no other C0 control, a carriage return included, in a value,
    /// a list's items and a dictionary's values; a key inside a value holds
    /// none. The same for entitlements.
    func test_a_control_character_in_a_value_is_a_problem() {
        for refusing in [true, false] {
            XCTAssertNil(problem("A", .text("a\tb\nc"), refusing: refusing))
            XCTAssertNil(problem("A", .text("a\u{7F}"), refusing: refusing), "DEL is text a plist holds")
            for bad in ["a\rb", "a\u{0}b", "\u{1B}", "a\u{0B}", "a\u{1F}"] {
                XCTAssertEqual(problem("A", .text(bad), refusing: refusing), AdvancedOptions.controlInValue,
                               "\(bad.unicodeScalars.map(\.value))")
                XCTAssertEqual(problem("A", .list([.text("ok"), .text(bad)]), refusing: refusing),
                               AdvancedOptions.controlInValue)
                XCTAssertEqual(problem("A", .dictionary(["k": .list([.text(bad)])]), refusing: refusing),
                               AdvancedOptions.controlInValue)
            }
            for badKey in ["", " k", "k\t", "k\u{7F}", String(repeating: "k", count: 129)] {
                XCTAssertEqual(problem("A", .dictionary([badKey: .bool(true)]), refusing: refusing),
                               AdvancedOptions.keyInsideValue, badKey)
            }
        }
    }

    /// Reviewer S5, the CLI's `MAX_KEYS` and `MAX_BYTES`: at most 32
    /// Info.plist keys, and 16 KB of JSON as the CLI measures it (ASCII,
    /// escapes counted), so Save waits rather than the CLI refusing.
    func test_a_list_past_the_clis_limits_is_a_problem() {
        let thirtyTwo = PlistList(Dictionary(uniqueKeysWithValues: (1...32).map { ("K\($0)", PlistValue.bool(true)) }))
        XCTAssertNil(AdvancedOptions.problem(of: thirtyTwo, refusing: true))
        var thirtyThree = thirtyTwo
        thirtyThree.rows.append(PlistEntry(key: "K33", value: .bool(true)))
        XCTAssertEqual(AdvancedOptions.problem(of: thirtyThree, refusing: true), AdvancedOptions.tooManyKeys)
        XCTAssertNil(AdvancedOptions.problem(of: thirtyThree, refusing: false), "entitlements have no key limit")

        // {"A":"…"} is the text and 8 more characters: 16,384 is the limit.
        let full = PlistList(["A": .text(String(repeating: "x", count: 16_376))])
        XCTAssertNil(AdvancedOptions.problem(of: full, refusing: true))
        let over = PlistList(["A": .text(String(repeating: "x", count: 16_377))])
        for refusing in [true, false] {
            XCTAssertEqual(AdvancedOptions.problem(of: over, refusing: refusing), AdvancedOptions.tooLarge)
        }
        // Each é is six characters to the CLI (é): 2,730 of them are 16,388.
        let wide = PlistList(["A": .text(String(repeating: "é", count: 2_730))])
        XCTAssertEqual(AdvancedOptions.problem(of: wide, refusing: true), AdvancedOptions.tooLarge)
    }

    func test_the_clis_size_counts_escapes_as_python_writes_them() {
        XCTAssertEqual(AdvancedOptions.cliSize(["A": .text("a/b\"c\\d\u{1}\u{7F}\t")]), 31)
        XCTAssertEqual(AdvancedOptions.cliSize(["A": .text("\u{1F600}")]), 20)
        XCTAssertEqual(AdvancedOptions.cliSize(["A": .list([.integer(1), .bool(false)]), "B": .real(2.0)]),
                       #"{"A":[1,false],"B":2.0}"#.count)
    }

    /// Reviewer S4: "Other key…" then a key Edit App knows. The type picker
    /// goes for a known key, so the row takes the key's type rather than
    /// keeping one it can't hold with no way to change it.
    func test_typing_a_known_key_into_a_new_row_takes_its_type() {
        var row = PlistEntry()
        XCTAssertEqual(row.kind, .boolean)
        row.setKey("LSApplicationCategoryType", refusing: true)
        XCTAssertEqual(row.kind, .text)
        row.text = "public.app-category.games"
        XCTAssertNil(AdvancedOptions.problem(of: row, in: PlistList(rows: [row]), refusing: true))
        row.setKey("UIDeviceFamily", refusing: true)
        XCTAssertEqual(row.kind, .numberList)
        row.setKey("SomethingElse", refusing: true)
        XCTAssertEqual(row.kind, .numberList, "an unknown key keeps the type, and the picker is back")

        var entitlement = PlistEntry()
        entitlement.setKey("LSApplicationCategoryType", refusing: false)
        XCTAssertEqual(entitlement.kind, .boolean, "entitlements know no keys")
        var fixed = PlistEntry(key: "A", value: .dictionary(["k": .bool(true)]))
        fixed.setKey("UIRequiresFullScreen", refusing: true)
        XCTAssertEqual(fixed.kind, .fixed, "a value from config.yaml stays as it came")
    }

    func test_a_menu_entry_adds_only_keys_the_list_lacks() {
        let list = PlistList(["GCSupportsGameMode": .bool(true)])
        XCTAssertEqual(AdvancedOptions.rows(adding: "Allow Game Mode", to: list).map(\.key),
                       ["LSSupportsGameMode", "LSApplicationCategoryType"])
    }

    func test_a_row_is_spoken_as_key_value_and_note() {
        let row = PlistEntry(key: "UIRequiresFullScreen", value: .bool(true))
        XCTAssertEqual(AdvancedOptions.spoken(row, status: "No effect in LiveContainer: iOS uses LiveContainer's own setting."),
                       "UIRequiresFullScreen, On, No effect in LiveContainer: iOS uses LiveContainer's own setting.")
    }

    /// D§6.4: each key's note has a short tag, from its effect on the
    /// delivery (phase 0: 120 Hz is untested on both iPhone deliveries; Game
    /// Mode is tested on Sideload). A key with no note has no tag, and every
    /// key with a note has one.
    func test_a_key_s_tag_is_its_note_s_short_form() {
        let tag = AdvancedOptions.tag(forKey:delivery:)
        XCTAssertEqual(tag("UIRequiresFullScreen", .livecontainer), "no effect in LiveContainer")
        XCTAssertEqual(tag("GCSupportsGameMode", .livecontainer), "no effect in LiveContainer")
        XCTAssertEqual(tag("UIDeviceFamily", .livecontainer), "needs Compatibility Mode")
        XCTAssertEqual(tag("UISupportedInterfaceOrientations", .livecontainer), "limited in LiveContainer")
        XCTAssertEqual(tag("CADisableMinimumFrameDurationOnPhone", .livecontainer), "untested")
        XCTAssertEqual(tag("CADisableMinimumFrameDurationOnPhone", .sideload), "untested")
        XCTAssertEqual(tag("UIRequiresFullScreen", .sideload), "untested on iPad")
        XCTAssertEqual(tag("UIDeviceFamily", .sideload), "untested on iPad")
        XCTAssertNil(tag("GCSupportsGameMode", .sideload))
        XCTAssertNil(tag("UISupportedInterfaceOrientations", .sideload))
        XCTAssertEqual(tag("UIStatusBarHidden", .livecontainer), "untested in LiveContainer")
        XCTAssertNil(tag("UIStatusBarHidden", .sideload))
        for key in Array(AdvancedOptions.knownKeys.keys) + ["UIStatusBarHidden"] {
            for delivery in DeliveryMode.allCases {
                XCTAssertEqual(tag(key, delivery) == nil, AdvancedOptions.note(forKey: key, delivery: delivery) == nil,
                               "\(key), \(delivery): a tag without a note, or a note without a tag")
            }
        }
    }

    /// D§6.4: a locked control shows its lock's short form beside it; the
    /// lock is its tooltip.
    func test_each_lock_has_its_tag() {
        let tag = AdvancedOptionsSection.tag(forLock:)
        XCTAssertEqual(tag(AdvancedOptionsSection.minimumIOSLock(.livecontainer)), "no effect in LiveContainer")
        XCTAssertEqual(tag(AdvancedOptionsSection.documentsLock(.livecontainer)), "already on in LiveContainer")
        XCTAssertEqual(tag(AdvancedOptionsSection.watchLock(keepBundleId: false)), "always on with a new bundle ID")
        XCTAssertEqual(tag(AdvancedOptionsSection.tvosLock(.tvos)), "Not for Apple TV apps")
        XCTAssertNil(tag(AdvancedOptionsSection.minimumIOSLock(.sideload)))
        XCTAssertNil(tag(nil))
    }

    /// D§6.4's App Store version: "latest" is the placeholder, and an
    /// emptied field is latest again.
    func test_app_store_version_shows_latest_as_empty() throws {
        var draft = AppOptionsDraft(app: try Self.record(advanced: [:]))
        XCTAssertEqual(draft.edited.preferredVersion, "latest", "premise")
        XCTAssertEqual(draft.edited.appStoreVersion, "")
        draft.edited.appStoreVersion = "4.1.0"
        XCTAssertEqual(draft.changed(\.preferredVersion), "4.1.0")
        draft.edited.appStoreVersion = "  "
        XCTAssertEqual(draft.edited.preferredVersion, "latest")
        XCTAssertNil(draft.changed(\.preferredVersion), "back to latest: no change")
        draft.edited.appStoreVersion = ""
        XCTAssertFalse(draft.hasChanges)
    }

    func test_versions_are_checked_as_the_cli_checks_them() {
        XCTAssertTrue(AdvancedOptions.isVersion("99.0"))
        XCTAssertTrue(AdvancedOptions.isVersion(" 1.2.3 "))
        XCTAssertFalse(AdvancedOptions.isVersion("1.2.3.4"))
        XCTAssertFalse(AdvancedOptions.isVersion("v2"))
        XCTAssertTrue(AdvancedOptions.isMinimumIOS("15.0"))
        XCTAssertTrue(AdvancedOptions.isMinimumIOS("40"))
        XCTAssertFalse(AdvancedOptions.isMinimumIOS("8.0"))
        XCTAssertFalse(AdvancedOptions.isMinimumIOS("41.0"))
    }

    // MARK: - Export

    private func exported(_ extra: String, dryRun: Bool = false) throws -> IPAExportedRecord {
        let line = #"{"type":"ipa-exported","app":"example","version":"1.0","path":"/x/Example.ipa","filename":"Example.ipa","size_bytes":10,"tweaks":[],"replaced":false,"dry_run":\#(dryRun)\#(extra)}"#
        guard case let .ipaExported(r) = try BuildEvent.decode(line: line) else { throw XCTSkip("not decoded") }
        return r
    }

    /// Reviewer S6: the export line says what the CLI says, and never
    /// "unsigned" once cyan merged entitlements (its `-x` signs the main
    /// binary ad hoc).
    func test_the_export_line_says_how_the_cli_signed_it() throws {
        let cases: [(String, String)] = [
            (#","fakesigned":false,"signed_with_entitlements":false"#, "(unsigned, "),
            (#","fakesigned":true,"signed_with_entitlements":false"#, "(fakesigned, "),
            (#","fakesigned":true,"signed_with_entitlements":true"#, "(fakesigned, with the entitlements, "),
            (#","fakesigned":false,"signed_with_entitlements":true"#,
             "(its main binary signed ad hoc with the entitlements, "),
            ("", "(unsigned, "),
        ]
        for (extra, words) in cases {
            let line = BuildLogView.exportLine(try exported(extra))
            XCTAssertTrue(line.contains(words), "\(extra): \(line)")
        }
        let dry = BuildLogView.exportLine(try exported(#","fakesigned":false,"signed_with_entitlements":true"#,
                                                      dryRun: true))
        XCTAssertTrue(dry.contains(", its main binary signed ad hoc with the entitlements — dry run"), dry)
        XCTAssertFalse(dry.contains("unsigned"), dry)
    }

    /// What Export IPA… will do, said before it runs: the pane's first line
    /// and the note after it, from the app's own options.
    func test_an_exports_signing_is_named_from_the_apps_options() {
        XCTAssertEqual(IPAExportedRecord.signing(fakesigned: false, withEntitlements: false), "unsigned")
        XCTAssertEqual(IPAExportedRecord.signing(fakesigned: true, withEntitlements: false), "fakesigned")
        XCTAssertEqual(IPAExportedRecord.signing(fakesigned: true, withEntitlements: true),
                       "fakesigned, with the entitlements")
        XCTAssertEqual(IPAExportedRecord.signing(fakesigned: false, withEntitlements: true),
                       "its main binary signed ad hoc with the entitlements")
    }

    /// The release review's finding 14: "1.5" isn't a missing value.
    func test_a_number_field_with_a_fraction_says_whole_numbers_only() {
        func problem(_ kind: PlistKind, _ text: String) -> String? {
            var row = PlistEntry(key: "UIExampleKey", kind: kind)
            row.text = text
            return AdvancedOptions.problem(of: row, in: PlistList(rows: [row]), refusing: true)
        }
        XCTAssertEqual(problem(.number, "1.5"), AdvancedOptions.wholeNumbersOnly)
        XCTAssertEqual(problem(.numberList, "1, 2.5"), AdvancedOptions.wholeNumbersOnly)
        XCTAssertEqual(problem(.number, " "), AdvancedOptions.needsValue)
        XCTAssertEqual(problem(.text, ""), AdvancedOptions.needsValue)
        XCTAssertNil(problem(.number, "2"))
    }

    /// The release review's finding 9: a row's binding finds the row by id,
    /// so a field's end-of-editing write arriving after its row was removed
    /// goes nowhere, instead of into the row that took its place or past the
    /// end of the list.
    func test_a_write_to_a_removed_row_goes_nowhere() {
        var rows = [PlistEntry(key: "A"), PlistEntry(key: "B"), PlistEntry(key: "C")]
        let list = Binding(get: { rows }, set: { rows = $0 })
        let last = PlistKeyListEditor.row(rows[2].id, in: list)
        let middle = PlistKeyListEditor.row(rows[1].id, in: list)
        rows.remove(at: 2)
        last.wrappedValue.key = "late"
        XCTAssertEqual(rows.map(\.key), ["A", "B"], "nothing written, nothing crashed")
        rows.remove(at: 1)
        middle.wrappedValue.text = "late"
        XCTAssertEqual(rows.map(\.key), ["A"])
        XCTAssertEqual(rows[0].text, "", "not into the row before it either")
        PlistKeyListEditor.row(rows[0].id, in: list).wrappedValue.key = "A2"
        XCTAssertEqual(rows.map(\.key), ["A2"], "a row still there takes the write")
    }

    /// The release review's finding 10: the preview reads a chosen file once,
    /// not on every keystroke in the sheet.
    func test_the_icon_preview_reads_a_file_once() {
        var reads = 0
        let cache = IconPreviewCache { _ in reads += 1; return NSImage(size: NSSize(width: 1, height: 1)) }
        let a = URL(fileURLWithPath: "/Users/x/a.png"), b = URL(fileURLWithPath: "/Users/x/b.png")
        for _ in 0..<5 { _ = cache.image(at: a) }
        XCTAssertEqual(reads, 1)
        _ = cache.image(at: b)
        _ = cache.image(at: b)
        XCTAssertEqual(reads, 2, "another file is read, once")
    }

    /// The release review's finding 6: JSONDecoder reads `2.0` as the integer
    /// 2, so a stored real became an editable Number that saved as an integer.
    /// The lists are read as JSONSerialization reads them, which tells them
    /// apart, so a real is a real, and read-only on its row (spec §7).
    func test_a_stored_real_stays_a_real_and_read_only() throws {
        let line = #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"Example","delivery":"livecontainer","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6,"app_version":null,"minimum_ios":null,"icon":null,"info_plist":{"Ratio":2.0,"Count":2,"On":true,"Scales":[1.0,2],"Nested":{"r":3.0}},"export_entitlements":{"e":1.5},"remove_watch_app":false,"enable_documents":false,"export_fakesign":false,"thin":false}"#
        guard case let .app(record) = try BuildEvent.decode(line: line) else { return XCTFail("not an app") }
        XCTAssertEqual(record.infoPlist["Ratio"], .real(2.0))
        XCTAssertEqual(record.infoPlist["Count"], .integer(2))
        XCTAssertEqual(record.infoPlist["On"], .bool(true))
        XCTAssertEqual(record.infoPlist["Scales"], .list([.real(1.0), .integer(2)]))
        XCTAssertEqual(record.infoPlist["Nested"], .dictionary(["r": .real(3.0)]))
        XCTAssertEqual(record.exportEntitlements["e"], .real(1.5))
        XCTAssertEqual(PlistEntry(key: "Ratio", value: .real(2.0)).kind, .fixed, "read-only")
        XCTAssertEqual(PlistValue.real(2.0).json, "2.0", "and sent back as a real")
    }

    /// The release review's finding 2: a list as the CLI stored it (here 33
    /// keys, which an older CLI loads from a hand edit) is checked only once
    /// it's edited, as version and minimum iOS are. Untouched, it can't
    /// block a Save of the display name.
    func test_an_unchanged_list_doesnt_block_saving_something_else() throws {
        let stored = Dictionary(uniqueKeysWithValues: (1...33).map { ("UIExampleKey\($0)", true) })
        var draft = AppOptionsDraft(app: try Self.record(advanced: ["info_plist": stored]))
        XCTAssertNil(draft.problem, "premise: nothing edited")
        draft.edited.displayName = "Renamed"
        XCTAssertNil(draft.problem, "the untouched list isn't this Save's to refuse")
        draft.edited.infoPlist.rows.removeLast()
        draft.edited.infoPlist.rows.append(PlistEntry(key: "UIExampleKeyNew", value: .bool(true)))
        XCTAssertEqual(draft.problem, AdvancedOptions.tooManyKeys, "edited, it's checked")
    }

    func test_the_exported_card_says_how_it_was_signed() throws {
        XCTAssertEqual(AppDetailView.exportedNote(for: try exported(#","fakesigned":false,"signed_with_entitlements":false"#)),
                       AppDetailView.exportedNote)
        XCTAssertEqual(AppDetailView.exportedNote(for: try exported("")), AppDetailView.exportedNote, "a 2.4 CLI")
        let signed = AppDetailView.exportedNote(for: try exported(#","fakesigned":true,"signed_with_entitlements":true"#))
        XCTAssertFalse(signed.localizedCaseInsensitiveContains("unsigned"), signed)
        XCTAssertTrue(signed.contains("fakesigned, with the entitlements"), signed)
        let adHoc = AppDetailView.exportedNote(for: try exported(#","fakesigned":false,"signed_with_entitlements":true"#))
        XCTAssertFalse(adHoc.localizedCaseInsensitiveContains("unsigned"), adHoc)
    }

    /// Export IPA… moves the CLI's file into place: the record it hands on
    /// still says how the file was signed.
    func test_a_placed_export_keeps_how_it_was_signed() throws {
        let record = try exported(#","fakesigned":true,"signed_with_entitlements":true"#)
        let placed = record.placed(at: URL(fileURLWithPath: "/y/Example.ipa"), replaced: true)
        XCTAssertEqual(placed.signing, "fakesigned, with the entitlements")
    }
}
