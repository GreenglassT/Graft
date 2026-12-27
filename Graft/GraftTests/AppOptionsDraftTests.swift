import XCTest
@testable import Graft

/// EditAppSheet's diffing, tested where it now lives.
///
/// The sheet decides two things: whether Save is enabled, and which of the
/// seven fields go on the wire. The second is the dangerous one — the CLI
/// writes every field it receives, so a field sent unchanged rewrites itself,
/// and `ConfigStore.updateAppOptions` throws when the CLI's reported `changed`
/// list doesn't match what was asked for. Neither question is answerable from a
/// SwiftUI `@State`, which is why the pair lives in `AppOptionsDraft`.
final class AppOptionsDraftTests: XCTestCase {

    // MARK: - After a save the sheet stays open for

    /// After a save Edit App stays open for (warnings), the draft's
    /// baseline is what was just saved: nothing differs, and a change made
    /// since is the only one Save sends. A change made while the save ran
    /// stays a change.
    func test_after_saving_the_draft_compares_against_what_was_just_saved() throws {
        var draft = AppOptionsDraft(app: try makeApp())
        draft.edited.displayName = "Example Two"
        var saved = draft.afterSaving(draft.edited)
        XCTAssertFalse(saved.hasChanges, "nothing differs from what was just saved")
        XCTAssertEqual(saved.original.displayName, "Example Two", "the baseline is what was saved")
        saved.edited.compressionLevel = 9
        XCTAssertTrue(saved.hasChanges)
        XCTAssertNil(saved.changed(\.displayName), "the saved name would be sent again")
        XCTAssertEqual(saved.changed(\.compressionLevel), 9, "the change since isn't sent")

        var running = AppOptionsDraft(app: try makeApp())
        running.edited.displayName = "Example Two"
        let sent = running.edited
        running.edited.displayName = "Example Three"
        let after = running.afterSaving(sent)
        XCTAssertEqual(after.changed(\.displayName), "Example Three", "a change made while the save ran was dropped")
    }

    // MARK: - Fixture

    private struct NotAnAppEvent: Error {}

    /// How the `app` event carries `lc_bundle_id` (C-LCPIN): not at all (a CLI
    /// from before it), as null (unpinned), or as an id.
    enum PinKey { case absent, null, id(String) }

    /// `AppRecord` has no memberwise init on purpose — it exists only as
    /// decoded CLI output, so that a missing key fails the decode instead of
    /// fabricating a default the sheet would later write back as fact. Build
    /// one the way the app does.
    private func makeApp(
        displayName: String? = "Example+",
        preferredVersion: String = "latest",
        delivery: DeliveryMode = .livecontainer,
        keepBundleId: Bool = true,
        stripExtensions: Bool = false,
        stripSupportedDevices: Bool = true,
        compressionLevel: Int = 6,
        pin: PinKey = .null,
        autoProfile: Bool = false,
        advanced: [String: Any]? = nil
    ) throws -> AppRecord {
        var json: [String: Any] = [
            "type": "app",
            "name": "example",
            "bundle_id": "com.example.app",
            "preferred_version": preferredVersion,
            "tweaks": [],
            "display_name": displayName.map { $0 as Any } ?? NSNull(),
            "delivery": delivery.rawValue,
            "auto_profile": autoProfile,
            "keep_bundle_id": keepBundleId,
            "strip_extensions": stripExtensions,
            "strip_supported_devices": stripSupportedDevices,
            "compression_level": compressionLevel,
        ]
        switch pin {
        case .absent: break
        case .null: json["lc_bundle_id"] = NSNull()
        case let .id(id): json["lc_bundle_id"] = id
        }
        // nil: the shape of a CLI before the advanced options, which every
        // older test here uses; `[:]`: a CLI that has them, all unset.
        if let advanced {
            json.merge([
                "app_version": NSNull(), "minimum_ios": NSNull(), "icon": NSNull(), "info_plist": [String: Any](),
                "export_entitlements": [String: Any](), "remove_watch_app": false, "enable_documents": false,
                "export_fakesign": false, "thin": false,
            ]) { $1 }
            json.merge(advanced) { $1 }
        }
        let line = try XCTUnwrap(
            String(data: JSONSerialization.data(withJSONObject: json), encoding: .utf8)
        )
        guard case let .app(record) = try BuildEvent.decode(line: line) else {
            throw NotAnAppEvent()
        }
        return record
    }

    /// The CLI config-key names the draft would send, derived by asking it
    /// field by field. Restating the list here is the point: it fails if a
    /// field stops being diffed, and it is written independently of the
    /// argv-building code it checks.
    private func changedFields(_ draft: AppOptionsDraft) -> [String] {
        var names: [String] = []
        if draft.changed(\.preferredVersion) != nil { names.append("preferred_version") }
        if draft.changed(\.displayName) != nil { names.append("display_name") }
        if draft.changed(\.delivery) != nil { names.append("delivery") }
        if draft.changed(\.keepBundleId) != nil { names.append("keep_bundle_id") }
        if draft.changed(\.stripExtensions) != nil { names.append("strip_extensions") }
        if draft.changed(\.stripSupportedDevices) != nil { names.append("strip_supported_devices") }
        if draft.changed(\.compressionLevel) != nil { names.append("compression_level") }
        if draft.changed(\.lcPin) != nil { names.append("lc_bundle_id") }
        if draft.changed(\.autoProfile) != nil { names.append("auto_profile") }
        if draft.changed(\.appVersion) != nil { names.append("app_version") }
        if draft.changed(\.minimumIOS) != nil { names.append("minimum_ios") }
        if draft.changed(\.icon) != nil { names.append("icon") }
        if draft.changed(\.infoPlist) != nil { names.append("info_plist") }
        if draft.changed(\.exportEntitlements) != nil { names.append("export_entitlements") }
        if draft.changed(\.removeWatchApp) != nil { names.append("remove_watch_app") }
        if draft.changed(\.enableDocuments) != nil { names.append("enable_documents") }
        if draft.changed(\.exportFakesign) != nil { names.append("export_fakesign") }
        if draft.changed(\.thin) != nil { names.append("thin") }
        return names
    }

    // MARK: - hasChanges

    func test_a_fresh_draft_is_clean() throws {
        let draft = AppOptionsDraft(app: try makeApp())
        XCTAssertFalse(draft.hasChanges, "opening the sheet must not enable Save")
        XCTAssertEqual(changedFields(draft), [], "and must not send anything")
    }

    func test_a_missing_display_name_edits_as_empty_and_stays_clean() throws {
        // The `?? ""` case: an app with no display_name shows an empty field,
        // and leaving it empty means "unchanged", not "set it to empty".
        let draft = AppOptionsDraft(app: try makeApp(displayName: nil))
        XCTAssertEqual(draft.edited.displayName, "")
        XCTAssertFalse(draft.hasChanges)
        XCTAssertNil(draft.changed(\.displayName))
    }

    func test_each_field_flips_hasChanges_and_diffs_only_itself() throws {
        // The failure this guards: adding a field to the form but not to the
        // change test grays Save out forever on a real edit, and adding it to
        // neither the change test nor the write drops it silently. One list
        // now, so both follow — but only if every field is actually in it.
        let edits: [(field: String, apply: (inout AppOptionsDraft.Fields) -> Void)] = [
            ("preferred_version", { $0.preferredVersion = "21.16.2" }),
            ("display_name", { $0.displayName = "Example" }),
            ("delivery", { $0.delivery = .sideload }),
            ("keep_bundle_id", { $0.keepBundleId = false }),
            ("strip_extensions", { $0.stripExtensions = true }),
            ("strip_supported_devices", { $0.stripSupportedDevices = false }),
            ("compression_level", { $0.compressionLevel = 9 }),
            ("lc_bundle_id", { $0.lcPin = .bundleId("com.kdt.livecontainer2.ABCDE12345") }),
            ("auto_profile", { $0.autoProfile = true }),
        ]
        for edit in edits {
            var draft = AppOptionsDraft(app: try makeApp())
            edit.apply(&draft.edited)
            XCTAssertTrue(draft.hasChanges, "editing \(edit.field) must enable Save")
            XCTAssertEqual(
                changedFields(draft), [edit.field],
                "editing \(edit.field) must diff that field and no other"
            )
        }
    }

    func test_reverting_an_edit_is_clean_again() throws {
        var draft = AppOptionsDraft(app: try makeApp(compressionLevel: 6))
        draft.edited.compressionLevel = 9
        XCTAssertTrue(draft.hasChanges)
        draft.edited.compressionLevel = 6
        XCTAssertFalse(draft.hasChanges, "stepping back to the original is not a change")
        XCTAssertEqual(changedFields(draft), [])
    }

    func test_clearing_a_display_name_is_a_change_that_sends_the_empty_string() throws {
        var draft = AppOptionsDraft(app: try makeApp(displayName: "Example+"))
        draft.edited.displayName = ""
        XCTAssertTrue(draft.hasChanges)
        XCTAssertEqual(draft.changed(\.displayName), "", "clearing the field must be sent, not skipped")
    }

    // MARK: - What actually reaches the CLI

    /// Spawn a real script in place of `graft` and return the exact
    /// argument vector `updateAppOptions(appName:draft:)` handed it — the same
    /// technique as `ConfigStoreTests.test_updateAppOptions_sends_only_changed_flags`,
    /// pointed at the draft path EditAppSheet's `save()` calls.
    ///
    /// `echoing` is the `changed` list the stub CLI reports back. It is written
    /// out per test rather than derived, so a leaked flag fails twice over: the
    /// argv assertion sees it, and `updateAppOptions` throws because a field it
    /// requested is missing from `changed`.
    @MainActor
    private func capturedArgs(
        for draft: AppOptionsDraft,
        echoing changed: [String]
    ) async throws -> [String] {
        let dir = NSTemporaryDirectory()
        let capturePath = dir + "draft_args_\(UUID().uuidString).txt"
        let scriptPath = dir + "draft_capture_\(UUID().uuidString).sh"
        let changedJSON = changed.map { "\"\($0)\"" }.joined(separator: ",")
        let script = """
        #!/bin/sh
        for arg in "$@"; do printf '%s\\n' "$arg" >> "\(capturePath)"; done
        printf '{"type":"app-updated","name":"example","changed":[\(changedJSON)]}\\n'
        """
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptPath)
        defer {
            try? FileManager.default.removeItem(atPath: scriptPath)
            try? FileManager.default.removeItem(atPath: capturePath)
        }

        // The post-write reload runs the same stub and appends to the same
        // file; a marker argument nobody else uses separates the two calls.
        let runner = CLIRunner(executable: URL(fileURLWithPath: scriptPath))
        let store = ConfigStore(runner: runner, cliArgs: ["--reload-marker"], notify: { _ in })
        _ = try await store.updateAppOptions(appName: "example", draft: draft)

        let captured = try String(contentsOfFile: capturePath, encoding: .utf8)
        // One line per argument, an empty one included: clearing a text
        // field sends "" (`--icon ""`), which an empty line stands for.
        var lines = captured.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return Array(lines.prefix(while: { $0 != "--reload-marker" }))
    }

    // MARK: - A switch in one click

    /// A line's Switch to LiveContainer or Switch to Sideload sends Edit
    /// App's draft for the same change: the picker's change, with the edits
    /// a switch takes back, and nothing but Delivery on the wire. An app
    /// with options a switch hides (a pin, auto_profile) keeps them.
    func test_a_switch_is_edit_apps_draft_with_only_delivery_changed() async throws {
        let cases: [(DeliveryMode, DeliveryMode, AccountMode?)] = [
            (.sideload, .livecontainer, .free), (.sideload, .livecontainer, .paid),
            (.livecontainer, .sideload, .paid), (.sideload, .livecontainer, nil),
        ]
        for (from, to, account) in cases {
            let app = try makeApp(delivery: from, pin: .id("com.kdt.livecontainer.ABCDE12345"), autoProfile: true,
                                  advanced: ["minimum_ios": "15.0", "enable_documents": true])
            let what = "\(from) to \(to) on \(String(describing: account))"
            let draft = try XCTUnwrap(EditAppSheet.deliverySwitch(app, to: to, account: account), what)
            var picked = AppOptionsDraft(app: app)
            picked.edited.delivery = to
            picked.revertEditsHiddenByDelivery(lcPinShown: EditAppSheet.offersLCPin(app: app, delivery: to))
            XCTAssertEqual(draft, picked, what)
            XCTAssertEqual(changedFields(draft), ["delivery"], what)
            let args = try await capturedArgs(for: draft, echoing: ["delivery"])
            XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example", "--delivery", to.rawValue], what)
        }
    }

    /// No switch where Edit App's picker couldn't make it: an Apple TV app
    /// is Sideload only, a free Apple ID can't sideload, and a switch to the
    /// app's own delivery changes nothing.
    func test_no_switch_where_edit_apps_picker_is_locked_or_nothing_changes() throws {
        let tv = try makeApp(delivery: .sideload, advanced: ["platform": "tvos"])
        XCTAssertEqual(tv.platform, .tvos, "premise: an Apple TV app")
        XCTAssertNil(EditAppSheet.deliverySwitch(tv, to: .livecontainer, account: .paid))
        XCTAssertNil(EditAppSheet.deliverySwitch(tv, to: .livecontainer, account: .free))
        XCTAssertNil(EditAppSheet.deliverySwitch(try makeApp(delivery: .livecontainer), to: .sideload, account: .free))
        XCTAssertNil(EditAppSheet.deliverySwitch(try makeApp(delivery: .sideload), to: .sideload, account: .paid))
    }

    /// An Apple TV app's switch sends nothing and says why, in Edit App's
    /// words for a failed save, where the button would be.
    @MainActor
    func test_an_apple_tv_apps_switch_sends_nothing_and_says_why() async throws {
        let cli = try ScriptCLI("exit 0", test: self)
        let store = ConfigStore(runner: cli.runner, cliArgs: ["--list"], notify: { _ in })
        let tv = try makeApp(delivery: .sideload, advanced: ["platform": "tvos"])
        let failure = await store.switchDelivery(of: tv, to: .livecontainer)
        XCTAssertEqual(failure, EditAppSheet.saveFailed(tv, AdvancedOptionsSection.tvosReason))
        XCTAssertEqual(store.deliverySwitchFailures["example"]?.message, failure)
        XCTAssertEqual(cli.argv(), [], "nothing sent")
    }

    // MARK: - The advanced options

    func test_each_advanced_field_flips_hasChanges_and_diffs_only_itself() throws {
        let edits: [(field: String, apply: (inout AppOptionsDraft.Fields) -> Void)] = [
            ("app_version", { $0.appVersion = "99.0" }),
            ("minimum_ios", { $0.minimumIOS = "15.0" }),
            ("icon", { $0.icon = .file(URL(fileURLWithPath: "/tmp/icon.png")) }),
            ("info_plist", { $0.infoPlist.rows.append(PlistEntry(key: "UIRequiresFullScreen", value: .bool(true))) }),
            ("export_entitlements", {
                $0.exportEntitlements.rows.append(PlistEntry(key: "get-task-allow", value: .bool(true)))
            }),
            ("remove_watch_app", { $0.removeWatchApp = true }),
            ("enable_documents", { $0.enableDocuments = true }),
            ("export_fakesign", { $0.exportFakesign = true }),
            ("thin", { $0.thin = true }),
        ]
        for edit in edits {
            var draft = AppOptionsDraft(app: try makeApp(advanced: [:]))
            XCTAssertFalse(draft.hasChanges, edit.field)
            edit.apply(&draft.edited)
            XCTAssertTrue(draft.hasChanges, edit.field)
            XCTAssertEqual(changedFields(draft), [edit.field], edit.field)
        }
    }

    func test_a_draft_starts_from_the_apps_advanced_options() throws {
        let draft = AppOptionsDraft(app: try makeApp(advanced: [
            "app_version": "99.0", "minimum_ios": "15.0", "icon": "/x/icons/example-1a2b3c4d.png",
            "info_plist": ["UIRequiresFullScreen": true], "export_entitlements": ["get-task-allow": true],
            "remove_watch_app": true, "enable_documents": true, "export_fakesign": true, "thin": true,
        ]))
        XCTAssertEqual(draft.edited.appVersion, "99.0")
        XCTAssertEqual(draft.edited.minimumIOS, "15.0")
        XCTAssertEqual(draft.edited.icon, .keep, "the saved icon is config's: nothing to send")
        XCTAssertEqual(draft.edited.infoPlist.mapping, ["UIRequiresFullScreen": .bool(true)])
        XCTAssertEqual(draft.edited.exportEntitlements.mapping, ["get-task-allow": .bool(true)])
        XCTAssertTrue(draft.edited.removeWatchApp && draft.edited.enableDocuments)
        XCTAssertTrue(draft.edited.exportFakesign && draft.edited.thin)
        XCTAssertFalse(draft.hasChanges)
    }

    @MainActor
    func test_each_icon_choice_maps_to_its_flag() async throws {
        var draft = AppOptionsDraft(app: try makeApp(advanced: ["icon": "/x/icons/example-1a2b3c4d.png"]))
        draft.edited.icon = .file(URL(fileURLWithPath: "/tmp/new icon.png"))
        var args = try await capturedArgs(for: draft, echoing: ["icon"])
        XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example", "--icon", "/tmp/new icon.png"])
        draft.edited.icon = .remove
        args = try await capturedArgs(for: draft, echoing: ["icon"])
        XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example", "--icon", ""])
    }

    @MainActor
    func test_each_text_field_sends_its_value_and_an_empty_one_clears_it() async throws {
        var draft = AppOptionsDraft(app: try makeApp(advanced: ["app_version": "99.0"]))
        draft.edited.appVersion = ""
        draft.edited.minimumIOS = "15.0"
        let args = try await capturedArgs(for: draft, echoing: ["app_version", "minimum_ios"])
        XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example",
                              "--app-version", "", "--minimum-ios", "15.0"])
    }

    @MainActor
    func test_a_key_list_edit_sends_one_info_plist_with_the_whole_mapping() async throws {
        var draft = AppOptionsDraft(app: try makeApp(advanced: ["info_plist": ["UIRequiresFullScreen": true]]))
        draft.edited.infoPlist.rows.append(PlistEntry(key: "UIDeviceFamily", value: .list([.integer(1), .integer(2)])))
        let args = try await capturedArgs(for: draft, echoing: ["info_plist"])
        XCTAssertEqual(args, [
            "--json", "--set-app-options", "--app", "example",
            "--info-plist", #"{"UIDeviceFamily":[1,2],"UIRequiresFullScreen":true}"#,
        ])
    }

    @MainActor
    func test_removing_every_entitlement_sends_an_empty_object() async throws {
        var draft = AppOptionsDraft(app: try makeApp(advanced: ["export_entitlements": ["get-task-allow": true]]))
        draft.edited.exportEntitlements.rows.removeAll()
        let args = try await capturedArgs(for: draft, echoing: ["export_entitlements"])
        XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example", "--export-entitlements", "{}"])
    }

    @MainActor
    func test_turning_toggles_on_and_off_sends_each_flag() async throws {
        var draft = AppOptionsDraft(app: try makeApp(advanced: ["thin": true, "export_fakesign": true]))
        draft.edited.thin = false
        draft.edited.exportFakesign = false
        draft.edited.removeWatchApp = true
        draft.edited.enableDocuments = true
        let args = try await capturedArgs(
            for: draft, echoing: ["thin", "export_fakesign", "remove_watch_app", "enable_documents"]
        )
        XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example", "--remove-watch-app",
                              "--enable-documents", "--no-export-fakesign", "--no-thin"])
    }

    func test_a_row_removed_and_added_back_is_no_change() throws {
        var draft = AppOptionsDraft(app: try makeApp(advanced: ["info_plist": ["A": true, "B": 1]]))
        let removed = draft.edited.infoPlist.rows.removeFirst()
        draft.edited.infoPlist.rows.append(PlistEntry(key: removed.key, value: try XCTUnwrap(removed.value)))
        XCTAssertFalse(draft.hasChanges)
    }

    func test_switching_to_livecontainer_drops_unsaved_minimum_ios_and_files_edits() throws {
        var draft = AppOptionsDraft(app: try makeApp(delivery: .sideload, advanced: ["minimum_ios": "16.0"]))
        draft.edited.minimumIOS = "15.0"
        draft.edited.enableDocuments = true
        draft.edited.delivery = .livecontainer
        draft.revertEditsHiddenByDelivery(lcPinShown: false)
        XCTAssertEqual(draft.edited.minimumIOS, "16.0", "the saved value stays")
        XCTAssertFalse(draft.edited.enableDocuments)
        XCTAssertEqual(changedFields(draft), ["delivery"])
    }

    func test_switching_to_sideload_keeps_minimum_ios_and_files_edits() throws {
        var draft = AppOptionsDraft(app: try makeApp(delivery: .livecontainer, advanced: [:]))
        draft.edited.delivery = .sideload
        draft.edited.minimumIOS = "15.0"
        draft.edited.enableDocuments = true
        draft.revertEditsHiddenByDelivery(lcPinShown: false)
        XCTAssertEqual(changedFields(draft), ["delivery", "minimum_ios", "enable_documents"])
    }

    func test_turning_keep_bundle_id_off_drops_an_unsaved_watch_edit() throws {
        var draft = AppOptionsDraft(app: try makeApp(advanced: [:]))
        draft.edited.removeWatchApp = true
        draft.edited.keepBundleId = false
        draft.revertEditsLockedByBundleId()
        XCTAssertFalse(draft.edited.removeWatchApp)
        var kept = AppOptionsDraft(app: try makeApp(advanced: [:]))
        kept.edited.removeWatchApp = true
        kept.revertEditsLockedByBundleId()
        XCTAssertTrue(kept.edited.removeWatchApp, "with Keep bundle ID on, the edit stays")
    }

    func test_a_bad_version_or_a_refused_key_is_the_drafts_problem() throws {
        var draft = AppOptionsDraft(app: try makeApp(advanced: [:]))
        XCTAssertNil(draft.problem)
        draft.edited.appVersion = "v2"
        XCTAssertEqual(draft.problem, AdvancedOptions.versionProblem)
        draft.edited.appVersion = ""
        draft.edited.minimumIOS = "8.0"
        XCTAssertEqual(draft.problem, AdvancedOptions.minimumIOSProblem)
        draft.edited.minimumIOS = ""
        draft.edited.infoPlist.rows.append(PlistEntry(key: "CFBundleIdentifier", value: .text("x")))
        XCTAssertEqual(draft.problem, "Graft sets this itself: use Keep bundle ID.")
        draft.edited.infoPlist.rows.removeAll()
        draft.edited.exportEntitlements.rows.append(PlistEntry(key: "", value: .bool(true)))
        XCTAssertEqual(draft.problem, AdvancedOptions.keyEmpty, "entitlements are checked too")
    }

    /// Reviewer S1 and S5, through the draft: a carriage return in an
    /// entitlement's text, or a 33rd Info.plist key, holds Save.
    func test_a_control_character_or_a_33rd_key_is_the_drafts_problem() throws {
        var draft = AppOptionsDraft(app: try makeApp(advanced: [:]))
        draft.edited.exportEntitlements.rows.append(PlistEntry(key: "com.example.group", value: .text("a\rb")))
        XCTAssertEqual(draft.problem, AdvancedOptions.controlInValue)
        draft.edited.exportEntitlements.rows.removeAll()
        draft.edited.infoPlist = PlistList(Dictionary(uniqueKeysWithValues: (1...33).map {
            ("UIExampleKey\($0)", PlistValue.bool(true))
        }))
        XCTAssertEqual(draft.problem, AdvancedOptions.tooManyKeys)
        draft.edited.infoPlist.rows.removeLast()
        XCTAssertNil(draft.problem)
        draft.edited.exportEntitlements = PlistList(["A": .text(String(repeating: "x", count: 16_377))])
        XCTAssertEqual(draft.problem, AdvancedOptions.tooLarge)
    }

    /// The legacy shape: from a CLI before the advanced options nothing new
    /// is drawn or sent, and an old field's edit sends what it always did,
    /// from either CLI.
    @MainActor
    func test_an_old_field_edit_sends_only_its_flag_from_either_cli() async throws {
        for advanced in [nil, [String: Any]()] as [[String: Any]?] {
            var draft = AppOptionsDraft(app: try makeApp(compressionLevel: 6, advanced: advanced))
            draft.edited.compressionLevel = 9
            XCTAssertNil(draft.problem)
            let args = try await capturedArgs(for: draft, echoing: ["compression_level"])
            XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example", "--compression-level", "9"],
                           "advanced: \(String(describing: advanced))")
        }
    }

    @MainActor
    func test_editing_one_field_sends_only_that_flag() async throws {
        var draft = AppOptionsDraft(app: try makeApp(compressionLevel: 6))
        draft.edited.compressionLevel = 9

        let args = try await capturedArgs(for: draft, echoing: ["compression_level"])

        XCTAssertEqual(
            args,
            ["--json", "--set-app-options", "--app", "example", "--compression-level", "9"],
            "a compression nudge must not also rewrite delivery or preferred_version"
        )
    }

    @MainActor
    func test_editing_delivery_sends_only_delivery() async throws {
        var draft = AppOptionsDraft(app: try makeApp(delivery: .livecontainer))
        draft.edited.delivery = .sideload

        let args = try await capturedArgs(for: draft, echoing: ["delivery"])

        XCTAssertEqual(
            args,
            ["--json", "--set-app-options", "--app", "example", "--delivery", "sideload"]
        )
    }

    @MainActor
    func test_turning_a_toggle_off_sends_the_negated_flag_alone() async throws {
        var draft = AppOptionsDraft(app: try makeApp(keepBundleId: true))
        draft.edited.keepBundleId = false

        let args = try await capturedArgs(for: draft, echoing: ["keep_bundle_id"])

        XCTAssertEqual(
            args,
            ["--json", "--set-app-options", "--app", "example", "--no-keep-bundle-id"]
        )
    }

    @MainActor
    func test_an_untouched_draft_sends_no_field_flags_at_all() async throws {
        // Save is disabled in this state, but nothing about the write path
        // depends on that — if a field leaked here it would leak from every
        // save, rewriting config for an app the user only looked at.
        let draft = AppOptionsDraft(app: try makeApp())

        let args = try await capturedArgs(for: draft, echoing: [])

        XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example"])
    }

    @MainActor
    func test_two_edits_send_both_flags_and_nothing_more() async throws {
        var draft = AppOptionsDraft(app: try makeApp(displayName: nil, preferredVersion: "latest"))
        draft.edited.displayName = "Example+"
        draft.edited.preferredVersion = "21.16.2"

        let args = try await capturedArgs(
            for: draft, echoing: ["display_name", "preferred_version"]
        )

        XCTAssertEqual(
            args,
            [
                "--json", "--set-app-options", "--app", "example",
                "--preferred-version", "21.16.2",
                "--display-name", "Example+",
            ]
        )
    }

    // MARK: - The LiveContainer pin (C-LCPIN)

    func test_the_pin_decodes_as_the_cli_reports_it() throws {
        let old = try makeApp(pin: .absent)
        XCTAssertFalse(old.reportsLCPin, "a CLI from before C-LCPIN says nothing")
        XCTAssertNil(old.lcBundleId)

        let unpinned = try makeApp(pin: .null)
        XCTAssertTrue(unpinned.reportsLCPin)
        XCTAssertNil(unpinned.lcBundleId)
        XCTAssertEqual(AppOptionsDraft(app: unpinned).edited.lcPin, .automatic)

        let pinned = try makeApp(pin: .id("com.kdt.livecontainer2.ABCDE12345"))
        XCTAssertEqual(pinned.lcBundleId, "com.kdt.livecontainer2.ABCDE12345")
        XCTAssertEqual(
            AppOptionsDraft(app: pinned).edited.lcPin,
            .bundleId("com.kdt.livecontainer2.ABCDE12345")
        )
    }

    @MainActor
    func test_pinning_a_livecontainer_sends_the_pin_alone() async throws {
        var draft = AppOptionsDraft(app: try makeApp(pin: .null))
        draft.edited.lcPin = .bundleId("com.kdt.livecontainer2.ABCDE12345")

        let args = try await capturedArgs(for: draft, echoing: ["lc_bundle_id"])

        XCTAssertEqual(args, [
            "--json", "--set-app-options", "--app", "example",
            "--lc-bundle-id", "com.kdt.livecontainer2.ABCDE12345",
        ])
    }

    /// Automatic is a write too — the one that clears a pin — and it is its
    /// own flag, never `--lc-bundle-id ""`.
    @MainActor
    func test_choosing_automatic_clears_the_pin() async throws {
        var draft = AppOptionsDraft(app: try makeApp(pin: .id("com.kdt.livecontainer2.ABCDE12345")))
        draft.edited.lcPin = .automatic

        let args = try await capturedArgs(for: draft, echoing: ["lc_bundle_id"])

        XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example", "--no-lc-bundle-id"])
    }

    /// Reconciled like every other field: a pin the CLI did not report
    /// applying is a failure, not a quiet success.
    @MainActor
    func test_a_pin_the_cli_did_not_apply_is_reported() async throws {
        var draft = AppOptionsDraft(app: try makeApp(pin: .null))
        draft.edited.lcPin = .bundleId("com.kdt.livecontainer2.ABCDE12345")
        do {
            _ = try await capturedArgs(for: draft, echoing: [])
            XCTFail("a dropped pin reported success")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("lc_bundle_id"),
                          error.localizedDescription)
        }
    }
}

// MARK: - Auto-provisioning (C-AUTOPROFILE)

extension AppOptionsDraftTests {
    @MainActor
    func test_turning_auto_provisioning_on_sends_the_flag_alone() async throws {
        var draft = AppOptionsDraft(app: try makeApp(autoProfile: false))
        draft.edited.autoProfile = true

        let args = try await capturedArgs(for: draft, echoing: ["auto_profile"])

        XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example", "--auto-profile"])
    }

    @MainActor
    func test_turning_it_off_sends_the_negated_flag() async throws {
        var draft = AppOptionsDraft(app: try makeApp(autoProfile: true))
        XCTAssertTrue(draft.original.autoProfile, "seeded from the app event")
        draft.edited.autoProfile = false

        let args = try await capturedArgs(for: draft, echoing: ["auto_profile"])

        XCTAssertEqual(args, ["--json", "--set-app-options", "--app", "example", "--no-auto-profile"])
    }

    // `autoProfileLock`: why the toggle can't be changed, or nil.

    private static let key = #","app_store_connect":{"key_id":"K","issuer_id":"I","key_file":"/k.p8","key_file_exists":true}"#
    private static let noKey = #","app_store_connect":null"#
    private static let lostKey = #","app_store_connect":{"key_id":"K","issuer_id":"I","key_file":"/k.p8","key_file_exists":false}"#

    private func settings(_ part: String) throws -> SettingsRecord {
        let line = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c","signing_profile":"/p","signing_team_id":"T"\#(part)}"#
        guard case let .settings(record)? = line.buildEvents().first else { throw XCTSkip("fixture") }
        return record
    }

    func test_a_free_account_locks_it_with_the_paid_reason() throws {
        XCTAssertEqual(
            EditAppSheet.autoProfileLock(account: .free, settings: try settings(Self.key), current: false),
            PaidOnly.autoProfile
        )
    }

    func test_no_key_locks_turning_it_on() throws {
        XCTAssertEqual(
            EditAppSheet.autoProfileLock(account: .paid, settings: try settings(Self.noKey), current: false),
            EditAppSheet.autoProfileNeedsKey
        )
        XCTAssertEqual(
            EditAppSheet.autoProfileLock(account: .paid, settings: try settings(Self.lostKey), current: false),
            EditAppSheet.autoProfileNeedsKey,
            "a key whose .p8 is gone signs nothing"
        )
    }

    func test_no_key_still_lets_it_be_turned_off() throws {
        XCTAssertNil(EditAppSheet.autoProfileLock(account: .paid, settings: try settings(Self.noKey), current: true))
    }

    func test_a_key_unlocks_it() throws {
        XCTAssertNil(EditAppSheet.autoProfileLock(account: .paid, settings: try settings(Self.key), current: false))
    }

    /// Nil disables nothing: settings not read yet, or a CLI too old to say.
    func test_not_knowing_locks_nothing() throws {
        XCTAssertNil(EditAppSheet.autoProfileLock(account: .paid, settings: nil, current: false))
        XCTAssertNil(EditAppSheet.autoProfileLock(account: .paid, settings: try settings(""), current: false))
        XCTAssertNil(EditAppSheet.autoProfileLock(account: nil, settings: try settings(Self.key), current: false))
    }

    /// D§6.4's B decision: only a Sideload build uses a profile, so
    /// the toggle is on the sheet for Sideload alone.
    func test_the_profile_switch_is_offered_only_for_sideload() {
        XCTAssertTrue(EditAppSheet.offersAutoProfile(.sideload))
        XCTAssertFalse(EditAppSheet.offersAutoProfile(.livecontainer))
    }

    // `revertEditsHiddenByDelivery`: what a delivery switch takes back.

    /// The toggle leaves the sheet on LiveContainer: one turned on under
    /// Sideload would otherwise go out on Save as `--auto-profile`, with
    /// nothing on screen to say so.
    func test_switching_to_livecontainer_drops_an_unsaved_auto_profile_edit() throws {
        var draft = AppOptionsDraft(app: try makeApp(delivery: .sideload, autoProfile: false))
        draft.edited.autoProfile = true
        draft.edited.delivery = .livecontainer

        draft.revertEditsHiddenByDelivery(lcPinShown: true)

        XCTAssertFalse(draft.edited.autoProfile)
        XCTAssertEqual(changedFields(draft), ["delivery"], "only what the sheet still shows goes out")
    }

    /// Back to what config holds, not to off: the switch drops an edit and
    /// never changes a saved value.
    func test_switching_to_livecontainer_keeps_a_saved_auto_profile() throws {
        var untouched = AppOptionsDraft(app: try makeApp(delivery: .sideload, autoProfile: true))
        untouched.edited.delivery = .livecontainer
        untouched.revertEditsHiddenByDelivery(lcPinShown: true)
        XCTAssertTrue(untouched.edited.autoProfile)
        XCTAssertEqual(changedFields(untouched), ["delivery"])

        var turnedOff = AppOptionsDraft(app: try makeApp(delivery: .sideload, autoProfile: true))
        turnedOff.edited.autoProfile = false
        turnedOff.edited.delivery = .livecontainer
        turnedOff.revertEditsHiddenByDelivery(lcPinShown: true)
        XCTAssertTrue(turnedOff.edited.autoProfile, "the saved value, which the switch leaves alone")
        XCTAssertEqual(changedFields(turnedOff), ["delivery"])
    }

    /// Sideload shows the toggle, so an edit made there stands.
    func test_an_auto_profile_edit_on_sideload_stands() throws {
        var draft = AppOptionsDraft(app: try makeApp(delivery: .livecontainer, autoProfile: false))
        draft.edited.delivery = .sideload
        draft.revertEditsHiddenByDelivery(lcPinShown: false)
        draft.edited.autoProfile = true
        draft.revertEditsHiddenByDelivery(lcPinShown: false)

        XCTAssertEqual(changedFields(draft), ["delivery", "auto_profile"])
    }

    /// The pin's picker is off the sheet on Sideload, so its edit goes too.
    func test_a_pin_edit_goes_when_its_picker_does() throws {
        var draft = AppOptionsDraft(app: try makeApp(delivery: .livecontainer))
        draft.edited.lcPin = .bundleId("com.kdt.livecontainer2.ABCDE12345")
        draft.edited.delivery = .sideload

        draft.revertEditsHiddenByDelivery(lcPinShown: false)

        XCTAssertEqual(draft.edited.lcPin, .automatic)
        XCTAssertEqual(changedFields(draft), ["delivery"])
    }
}

/// The Edit sheet's LiveContainer picker, as values.
final class LiveContainerPinPickerTests: XCTestCase {
    private func instances(_ list: [(String, String)]) throws -> [LCInstanceRecord] {
        let body = list.map { #"{"bundle_id":"\#($0.0)","version":"3.8.14","role":"\#($0.1)","wildcard_signed":false}"# }
            .joined(separator: ",")
        let line = #"{"type":"lc-status","udid":"U","reachable":true,"instances":[\#(body)],"managed_by":"unknown","latest":null,"update_available":false,"sources":{}}"#
        guard case let .lcStatus(status)? = line.buildEvents().first else {
            throw XCTSkip("lc-status fixture did not decode")
        }
        return status.instances
    }

    private let primary = ("com.kdt.livecontainer.ABCDE12345", "primary")
    private let second = ("com.kdt.livecontainer2.ABCDE12345", "2")

    func test_unpinned_lists_automatic_first_then_each_livecontainer() throws {
        let choices = EditAppSheet.lcPinChoices(
            instances: try instances([primary, second]), current: nil, deviceName: "Example Phone"
        )
        XCTAssertEqual(choices.map(\.label), ["Automatic", "LiveContainer", "LiveContainer2"])
        XCTAssertEqual(choices.map(\.pin), [
            .automatic, .bundleId("com.kdt.livecontainer.ABCDE12345"),
            .bundleId("com.kdt.livecontainer2.ABCDE12345"),
        ])
    }

    /// Two primaries — two Apple IDs' installs — share a name, and are told
    /// apart by id: that is the case a pin exists to settle.
    func test_two_livecontainers_with_one_name_are_told_apart_by_id() throws {
        let choices = EditAppSheet.lcPinChoices(
            instances: try instances([primary, ("com.kdt.livecontainer.FGHIJ67890", "primary")]),
            current: nil, deviceName: "Example Phone"
        )
        XCTAssertEqual(choices.map(\.label), [
            "Automatic",
            "LiveContainer — com.kdt.livecontainer.ABCDE12345",
            "LiveContainer — com.kdt.livecontainer.FGHIJ67890",
        ])
    }

    /// The pin matches as the CLI matches it — ignoring case, or as the
    /// prefix of one id — and the matching row carries the pin's own spelling,
    /// so the picker shows it selected instead of showing nothing.
    func test_a_pin_matching_an_installed_livecontainer_selects_it() throws {
        let list = try instances([primary, second])
        for pin in ["com.kdt.livecontainer2.ABCDE12345", "COM.KDT.LIVECONTAINER2.abcde12345",
                    "com.kdt.livecontainer2"] {
            let choices = EditAppSheet.lcPinChoices(instances: list, current: pin, deviceName: "Example Phone")
            XCTAssertEqual(choices.count, 3, "no extra row for \(pin): \(choices.map(\.label))")
            XCTAssertEqual(choices[2].pin, .bundleId(pin), "the pinned row carries the pin")
        }
    }

    /// A pin nothing on the phone matches stays listed, and says so: dropping
    /// it would re-point the app at Automatic on the next save.
    func test_a_pin_not_on_the_device_stays_and_says_where_it_is_not() throws {
        let choices = EditAppSheet.lcPinChoices(
            instances: try instances([primary]), current: "com.kdt.livecontainer3.ABCDE12345",
            deviceName: "Example Phone"
        )
        XCTAssertEqual(choices.last?.label, "com.kdt.livecontainer3.ABCDE12345 (not on Example Phone)")
        XCTAssertEqual(choices.last?.pin, .bundleId("com.kdt.livecontainer3.ABCDE12345"))
    }

    func test_with_no_device_the_pin_and_automatic_are_all_there_is() {
        let choices = EditAppSheet.lcPinChoices(
            instances: nil, current: "com.kdt.livecontainer.ABCDE12345", deviceName: nil
        )
        XCTAssertEqual(choices.map(\.label), ["Automatic", "com.kdt.livecontainer.ABCDE12345"])
    }

    /// F8/S4: an exact match wins, as in the CLI's `_pinned`. The bare id is a
    /// prefix of the primary's too, and counting both as matches found two,
    /// called the pin not installed, and listed it again as "(not on …)" —
    /// a second row with the same tag as the one it was installed as.
    func test_an_exact_match_wins_over_a_prefix_match() throws {
        let list = try instances([("com.kdt.livecontainer", "legacy"), primary])
        let choices = EditAppSheet.lcPinChoices(
            instances: list, current: "com.kdt.livecontainer", deviceName: "Example Phone"
        )
        XCTAssertEqual(choices.map(\.label), ["Automatic", "com.kdt.livecontainer", "LiveContainer"])
        XCTAssertEqual(choices.map(\.pin), [
            .automatic, .bundleId("com.kdt.livecontainer"), .bundleId("com.kdt.livecontainer.ABCDE12345"),
        ])
        XCTAssertEqual(Set(choices.map(\.pin)).count, choices.count, "every tag is distinct")
    }

    /// A prefix is only the fallback, and only when it names exactly one.
    func test_a_prefix_of_two_livecontainers_matches_neither() throws {
        let list = try instances([primary, ("com.kdt.livecontainer.FGHIJ67890", "primary")])
        let choices = EditAppSheet.lcPinChoices(
            instances: list, current: "com.kdt.livecontainer", deviceName: "Example Phone"
        )
        XCTAssertEqual(choices.last?.label, "com.kdt.livecontainer (not on Example Phone)")
        XCTAssertEqual(
            EditAppSheet.pinnedInstance("com.kdt.livecontainer", in: list)?.bundleId, nil
        )
    }

    /// The CLI's other rules, mirrored: ignoring case, the id spelled as
    /// pinned wins a tie, and a pin that is not a LiveContainer id at all
    /// matches nothing — the CLI refuses it — even as a prefix of one.
    func test_the_pin_is_matched_exactly_as_the_cli_matches_it() throws {
        let list = try instances([primary, second])
        XCTAssertEqual(
            EditAppSheet.pinnedInstance("COM.KDT.LIVECONTAINER2.abcde12345", in: list)?.bundleId,
            "com.kdt.livecontainer2.ABCDE12345"
        )
        XCTAssertEqual(
            EditAppSheet.pinnedInstance("com.kdt.LiveContainer2", in: list)?.bundleId,
            "com.kdt.livecontainer2.ABCDE12345"
        )
        let twins = try instances([("COM.KDT.LIVECONTAINER", "legacy"), ("com.kdt.livecontainer", "legacy")])
        XCTAssertEqual(
            EditAppSheet.pinnedInstance("com.kdt.livecontainer", in: twins)?.bundleId,
            "com.kdt.livecontainer"
        )
        XCTAssertNil(EditAppSheet.pinnedInstance("com.kdt", in: try instances([primary])))
    }

    /// F8/S5: no answer from the phone is not an answer that the pin is
    /// missing from it. Before the status loads, or when the phone could not
    /// be read, the pin is listed by itself — the note beside it says which.
    func test_a_pin_is_not_called_missing_before_the_phone_has_answered() {
        let choices = EditAppSheet.lcPinChoices(
            instances: nil, current: "com.kdt.livecontainer2.ABCDE12345", deviceName: "Example Phone"
        )
        XCTAssertEqual(choices.map(\.label), ["Automatic", "com.kdt.livecontainer2.ABCDE12345"])
    }

    /// The sheet's reading of the store: a status that was read and reached
    /// the phone is a list, anything else is no list at all.
    func test_only_a_reachable_status_lists_instances() throws {
        let reachable = #"{"type":"lc-status","udid":"U","reachable":true,"instances":[],"managed_by":"unknown","latest":null,"update_available":false,"sources":{}}"#
        let unreachable = #"{"type":"lc-status","udid":"U","reachable":false,"error":"locked","instances":[],"managed_by":"unknown","latest":null,"update_available":false,"sources":{}}"#
        guard case let .lcStatus(read)? = reachable.buildEvents().first,
              case let .lcStatus(refused)? = unreachable.buildEvents().first else {
            throw XCTSkip("lc-status fixture did not decode")
        }
        XCTAssertEqual(EditAppSheet.instances(from: read)?.count, 0, "read, and none there")
        XCTAssertNil(EditAppSheet.instances(from: refused))
        XCTAssertNil(EditAppSheet.instances(from: nil))
    }

    /// F8/S6: the list is loaded for whichever phone is the default *now* —
    /// so plugging it in with the sheet open loads it, rather than the task
    /// having run once, found no phone, and never run again.
    func test_the_list_is_loaded_for_the_default_device_as_it_arrives() throws {
        let app = try XCTUnwrap(try pinnedApp(#","lc_bundle_id":null"#))
        XCTAssertNil(EditAppSheet.lcPinLoadTarget(app: app, delivery: .livecontainer, defaultUDID: nil))
        XCTAssertEqual(EditAppSheet.lcPinLoadTarget(app: app, delivery: .livecontainer, defaultUDID: "U1"), "U1")
        XCTAssertNil(EditAppSheet.lcPinLoadTarget(app: app, delivery: .sideload, defaultUDID: "U1"),
                     "no picker, nothing to load")
    }

    private func pinnedApp(_ pinPart: String) throws -> AppRecord? {
        let line = accountTestAppLine().replacingOccurrences(
            of: #""compression_level":6"#, with: #""compression_level":6\#(pinPart)"#
        )
        guard case let .app(record)? = line.buildEvents().first else {
            throw XCTSkip("app fixture did not decode")
        }
        return record
    }

    /// D§6.4: a line under the picker only when it matters.
    func test_the_line_says_only_what_matters() throws {
        let one = try instances([("com.kdt.livecontainer.ABCDE12345", "primary"),
                                 ("com.kdt.livecontainer2.ABCDE12345", "2")])
        let two = try instances([("com.kdt.livecontainer.ABCDE12345", "primary"),
                                 ("com.kdt.livecontainer.FGHIJ67890", "primary")])
        XCTAssertEqual(EditAppSheet.lcPinLine(deviceName: nil, instances: nil, pin: .automatic),
                       "Connect the default device to choose one of its LiveContainers.")
        XCTAssertEqual(EditAppSheet.lcPinLine(deviceName: "Example Phone", instances: two, pin: .automatic),
                       "Two primary LiveContainers. Choose one.")
        XCTAssertNil(EditAppSheet.lcPinLine(deviceName: "Example Phone", instances: one, pin: .automatic))
        XCTAssertNil(EditAppSheet.lcPinLine(deviceName: "Example Phone", instances: nil, pin: .automatic),
                     "nothing read: nothing to say")
        XCTAssertNil(EditAppSheet.lcPinLine(deviceName: "Example Phone", instances: two,
                                            pin: .bundleId("com.kdt.livecontainer.FGHIJ67890")),
                     "pinned: the choice is made")
    }

    /// As the CLI chooses (`lc_discovery._unpinned`): the bare upstream id is
    /// a primary, and the configured team's primary settles two.
    func test_two_primaries_count_as_the_cli_counts_them() throws {
        let bare = try instances([("com.kdt.livecontainer", "legacy"), ("com.kdt.livecontainer.ABCDE12345", "primary")])
        XCTAssertEqual(EditAppSheet.lcPinLine(deviceName: "Example Phone", instances: bare, pin: .automatic),
                       EditAppSheet.twoPrimaries)
        let two = try instances([("com.kdt.livecontainer.ABCDE12345", "primary"),
                                 ("com.kdt.livecontainer.FGHIJ67890", "primary")])
        XCTAssertNil(EditAppSheet.lcPinLine(deviceName: "Example Phone", instances: two, pin: .automatic,
                                            team: "abcde12345"))
        XCTAssertEqual(EditAppSheet.lcPinLine(deviceName: "Example Phone", instances: two, pin: .automatic,
                                              team: "KLMNO12345"), EditAppSheet.twoPrimaries)
    }

    func test_the_picker_is_offered_only_where_a_pin_means_something() throws {
        func app(_ pinPart: String, delivery: DeliveryMode = .livecontainer) throws -> AppRecord {
            let line = accountTestAppLine(delivery: delivery).replacingOccurrences(
                of: #""compression_level":6"#, with: #""compression_level":6\#(pinPart)"#
            )
            guard case let .app(record)? = line.buildEvents().first else {
                throw XCTSkip("app fixture did not decode")
            }
            return record
        }
        XCTAssertTrue(EditAppSheet.offersLCPin(app: try app(#","lc_bundle_id":null"#), delivery: .livecontainer))
        XCTAssertFalse(EditAppSheet.offersLCPin(app: try app(#","lc_bundle_id":null"#), delivery: .sideload),
                       "a sideload app has no LiveContainer to pin")
        XCTAssertFalse(EditAppSheet.offersLCPin(app: try app(""), delivery: .livecontainer),
                       "a CLI that does not report the pin cannot set it either")
    }

    // MARK: Hosted

    private static let udid = "00008030-0000000000000001"

    /// A primary LiveContainer and LiveContainer2, as `--lc-status` lists them.
    private static let primaryAndSecond = #"[{"bundle_id":"com.kdt.livecontainer.ABCDE12345","version":"3.8.14","role":"primary","wildcard_signed":false},{"bundle_id":"com.kdt.livecontainer2.ABCDE12345","version":"3.8.14","role":"2","wildcard_signed":false}]"#

    /// Two primaries, from two Apple IDs: the case Automatic can't settle.
    private static let twoPrimaries = #"[{"bundle_id":"com.kdt.livecontainer.ABCDE12345","version":"3.8.14","role":"primary","wildcard_signed":false},{"bundle_id":"com.kdt.livecontainer.FGHIJ67890","version":"3.8.14","role":"primary","wildcard_signed":false}]"#

    /// The sheet, hosted against a default device whose `--lc-status` lists
    /// `instances`, or with no device connected at all, read off the
    /// accessibility tree.
    @MainActor
    private func sheet(
        pinPart: String, instances: String = primaryAndSecond, connected: Bool = true
    ) async throws -> [AccessibilityTree.Node] {
        try AccessibilityTree.requireServed()
        let appLine = accountTestAppLine().replacingOccurrences(
            of: #""compression_level":6"#, with: #""compression_level":6\#(pinPart)"#
        )
        let config = try await accountTestStore([accountEventLine("free"), appLine])
        let app = try XCTUnwrap(config.apps.first)
        let device = #"{"type":"device","udid":"\#(Self.udid)","name":"Example Phone","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345","is_default":true}"#
        let devices = DevicesStore(runner: accountTestShell)
        if connected {
            _ = try await devices.load(argsOverride: ["-c", "printf '%s\\n' '\(device)'"])
        }
        let status = #"{"type":"lc-status","udid":"\#(Self.udid)","reachable":true,"instances":\#(instances),"managed_by":"altstore","latest":null,"update_available":false,"sources":{}}"#
        let script = NSTemporaryDirectory() + "pin_lc_status_\(UUID().uuidString).sh"
        try "#!/bin/sh\nprintf '%s\\n' '\(status)'\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: script) }
        let lc = LiveContainerStore(runner: CLIRunner(executable: URL(fileURLWithPath: script)))
        let box = hosted(
            EditAppSheet(
                app: app, store: config, liveContainer: lc, devices: devices,
                settings: SettingsStore(runner: accountTestShell), onClose: {}
            ),
            width: 460
        )
        if connected {
            // Waits for the load itself, not a fixed 600 ms: under load the
            // lc-status child could still be running when the tree was read,
            // and the picker wasn't there yet.
            await eventually({ lc.hasLoaded.contains(Self.udid) }, timeout: 10,
                             "the sheet asked the default device")
        }
        settle(box, seconds: 0.3)
        return try AccessibilityTree.nodes(in: box.window)
    }

    private static let twoPrimariesLine = "Two primary LiveContainers. Choose one."
    private static let connectLine = "Connect the default device to choose one of its LiveContainers."
    private static let pickerHelp = "Automatic uses the device's only LiveContainer, or its primary one. "
        + "Choose one to deliver into another."

    private static func texts(_ nodes: [AccessibilityTree.Node]) -> [String] {
        nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
    }

    /// One primary: Automatic knows where to deliver, so no line; what
    /// Automatic does is the picker's tooltip.
    @MainActor
    func test_an_unpinned_app_shows_automatic() async throws {
        let nodes = try await sheet(pinPart: #","lc_bundle_id":null"#)
        let picker = nodes.first { $0.role == kAXPopUpButtonRole && ($0.value as? String) == "Automatic" }
        XCTAssertNotNil(picker, "\(nodes.filter { $0.role == kAXPopUpButtonRole }.map(\.value))")
        XCTAssertEqual(picker?.help, Self.pickerHelp)
        let texts = Self.texts(nodes)
        XCTAssertFalse(texts.contains(Self.twoPrimariesLine), "\(texts)")
        XCTAssertFalse(texts.contains(Self.connectLine), "\(texts)")
        XCTAssertFalse(texts.contains { $0.hasPrefix("Automatic uses") }, "a tooltip, not a line: \(texts)")
    }

    /// D§6.4: two primaries, unpinned, is when the choice matters.
    @MainActor
    func test_two_primaries_say_to_choose_one() async throws {
        let nodes = try await sheet(pinPart: #","lc_bundle_id":null"#, instances: Self.twoPrimaries)
        let texts = Self.texts(nodes)
        XCTAssertTrue(texts.contains(Self.twoPrimariesLine), "\(texts)")
        XCTAssertFalse(texts.contains(Self.connectLine))
    }

    /// Pinned to one of the two, the choice is made: no line.
    @MainActor
    func test_two_primaries_with_one_pinned_say_nothing() async throws {
        let nodes = try await sheet(pinPart: #","lc_bundle_id":"com.kdt.livecontainer.FGHIJ67890""#,
                                    instances: Self.twoPrimaries)
        XCTAssertFalse(Self.texts(nodes).contains(Self.twoPrimariesLine), "\(Self.texts(nodes))")
    }

    /// D§6.4: with no default device connected, the line says to connect it.
    @MainActor
    func test_no_default_device_says_to_connect_it() async throws {
        let nodes = try await sheet(pinPart: #","lc_bundle_id":null"#, connected: false)
        let texts = Self.texts(nodes)
        XCTAssertTrue(texts.contains(Self.connectLine), "\(texts)")
        XCTAssertFalse(texts.contains(Self.twoPrimariesLine))
    }

    @MainActor
    func test_a_pinned_app_shows_its_livecontainer() async throws {
        let nodes = try await sheet(pinPart: #","lc_bundle_id":"com.kdt.livecontainer2.ABCDE12345""#)
        XCTAssertNotNil(nodes.first {
            $0.role == kAXPopUpButtonRole && ($0.value as? String) == "LiveContainer2"
        }, "\(nodes.filter { $0.role == kAXPopUpButtonRole }.map(\.value))")
    }

    /// Fix-check #6/#26: Save for an app whose own `profile:` outranks the
    /// `auto_profile` just turned on. The CLI saves it and warns; the sheet
    /// stays open to show the warning, with Done, and closes on Done.
    @MainActor
    func test_a_save_the_cli_warns_about_stays_open_and_shows_the_warning() async throws {
        try AccessibilityTree.requireServed()
        let warning = "example has its own profile: line (/Users/x/old.mobileprovision), which outranks "
            + "auto_profile. Remove that line to use the profile Graft makes"
        let shown = EditAppSheet.warningLine(warning)
        let appLine = accountTestAppLine(delivery: .sideload)
        let cli = try ScriptCLI("""
        case " $* " in
          *" --set-app-options "*)
            printf '%s\\n' '{"type":"log","source":"warning","line":"\(warning)"}'
            printf '%s\\n' '{"type":"app-updated","name":"example","changed":["auto_profile"]}' ;;
          *) printf '%s\\n' '\(accountEventLine("paid"))' '\(appLine)' ;;
        esac
        """, test: self)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        _ = try await store.loadApps()
        let app = try XCTUnwrap(store.apps.first)
        var edit = AppOptionsDraft(app: app)
        edit.edited.autoProfile = true
        var closed = 0
        let box = hosted(
            EditAppSheet(
                app: app, store: store, liveContainer: LiveContainerStore(runner: accountTestShell),
                devices: DevicesStore(runner: accountTestShell), settings: SettingsStore(runner: accountTestShell),
                onClose: { closed += 1 }, edit: edit
            ),
            size: NSSize(width: 460, height: 700)
        )
        settle(box)
        try clickButton(named: "Save", in: box.window)
        // Sleeping, not only settling: the save is a Task on the main actor,
        // and it runs only while this test is suspended.
        var texts: [String] = []
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            settle(box, seconds: 0.05)
            texts = try AccessibilityTree.texts(in: box.window)
            if texts.contains(shown) { break }
        }
        XCTAssertTrue(cli.argv().contains { $0.contains("--set-app-options --app example --auto-profile") },
                      "\(cli.argv())")
        XCTAssertTrue(texts.contains("Saved with warnings:"), "\(texts)")
        XCTAssertTrue(texts.contains(shown), "the CLI's line, as a sentence: \(texts)")
        XCTAssertEqual(closed, 0, "the sheet closed over the warning")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertFalse(nodes.contains { $0.role == kAXButtonRole && $0.name == "Save" }, "Save again would resend it")

        try clickButton(named: EditAppSheet.doneLabel, in: box.window)
        settle(box, seconds: 0.2)
        XCTAssertEqual(closed, 1, "Done closes it")
    }

    /// The control: a save with nothing to warn about closes the sheet, as
    /// it always has.
    @MainActor
    func test_a_save_with_no_warning_closes_the_sheet() async throws {
        try AccessibilityTree.requireServed()
        let appLine = accountTestAppLine(delivery: .sideload)
        let cli = try ScriptCLI("""
        case " $* " in
          *" --set-app-options "*)
            printf '%s\\n' '{"type":"app-updated","name":"example","changed":["auto_profile"]}' ;;
          *) printf '%s\\n' '\(accountEventLine("paid"))' '\(appLine)' ;;
        esac
        """, test: self)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        _ = try await store.loadApps()
        let app = try XCTUnwrap(store.apps.first)
        var edit = AppOptionsDraft(app: app)
        edit.edited.autoProfile = true
        var closed = 0
        let box = hosted(
            EditAppSheet(
                app: app, store: store, liveContainer: LiveContainerStore(runner: accountTestShell),
                devices: DevicesStore(runner: accountTestShell), settings: SettingsStore(runner: accountTestShell),
                onClose: { closed += 1 }, edit: edit
            ),
            size: NSSize(width: 460, height: 700)
        )
        settle(box)
        try clickButton(named: "Save", in: box.window)
        let deadline = Date().addingTimeInterval(5)
        while closed == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            settle(box, seconds: 0.05)
        }
        XCTAssertEqual(closed, 1)
    }

    /// F8/S6, through the sheet's own `.task`: opened with no default device
    /// connected, then the phone is plugged in. The task was keyed on whether
    /// the picker shows, which plugging a phone in does not change, so it ran
    /// once, found no phone, and never asked. Read off the store, not the
    /// accessibility tree.
    @MainActor
    func test_plugging_the_default_device_in_with_the_sheet_open_lists_it() async throws {
        let appLine = accountTestAppLine().replacingOccurrences(
            of: #""compression_level":6"#, with: #""compression_level":6,"lc_bundle_id":null"#
        )
        let config = try await accountTestStore([accountEventLine("free"), appLine])
        let app = try XCTUnwrap(config.apps.first)
        let devices = DevicesStore(runner: accountTestShell)
        let status = #"{"type":"lc-status","udid":"\#(Self.udid)","reachable":true,"instances":[],"managed_by":"unknown","latest":null,"update_available":false,"sources":{}}"#
        let script = NSTemporaryDirectory() + "pin_lc_arrives_\(UUID().uuidString).sh"
        try "#!/bin/sh\nprintf '%s\\n' '\(status)'\n".write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: script) }
        let lc = LiveContainerStore(runner: CLIRunner(executable: URL(fileURLWithPath: script)))
        let box = hosted(
            EditAppSheet(
                app: app, store: config, liveContainer: lc, devices: devices,
                settings: SettingsStore(runner: accountTestShell), onClose: {}
            ),
            width: 460
        )
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box, seconds: 0.1)
        XCTAssertFalse(lc.hasLoaded.contains(Self.udid), "premise: no phone yet, nothing asked")

        let device = #"{"type":"device","udid":"\#(Self.udid)","name":"Example Phone","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":null,"is_default":true}"#
        _ = try await devices.load(argsOverride: ["-c", "printf '%s\\n' '\(device)'"])
        let deadline = Date().addingTimeInterval(3)
        while !lc.hasLoaded.contains(Self.udid), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(lc.hasLoaded.contains(Self.udid), "the sheet never asked the phone that arrived")
    }
}
