import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// Edit App (D§6.4), hosted in a real window and read through the
/// accessibility tree, as `StagedConfirmationTests` does: its groups, labels,
/// tags, inline lines and tooltips. Each tree read is its own statement,
/// never an `XCTAssert…` argument: a skip thrown inside one is recorded as a
/// failure (`AccessibilityTree.requireServed`).
@MainActor
final class EditAppAdvancedTests: XCTestCase {
    /// The editor over a list it owns, in a grouped Form as the sheet has it,
    /// so a row's Remove really removes.
    private struct Holder: View {
        @State var list: PlistList
        let delivery: DeliveryMode
        var refusing = true
        var body: some View {
            Form {
                Section {
                    PlistKeyListEditor(title: AdvancedOptions.infoPlistLabel, help: AdvancedOptions.infoPlistHelp,
                                       list: $list, refusing: refusing, delivery: delivery,
                                       addLabel: AdvancedOptions.addKey)
                }
            }
            .formStyle(.grouped)
        }
    }

    private func editor(_ list: PlistList, _ delivery: DeliveryMode) -> Hosted {
        let box = hosted(Holder(list: list, delivery: delivery), size: NSSize(width: 460, height: 700))
        settle(box)
        return box
    }

    private static func editableFields(in view: NSView?) -> [NSTextField] {
        guard let view else { return [] }
        var found: [NSTextField] = []
        if let field = view as? NSTextField, field.isEditable { found.append(field) }
        for sub in view.subviews { found += editableFields(in: sub) }
        return found
    }

    /// D§6.4: a key's note is a short tag on its row, with the full note as
    /// the tag's tooltip. VoiceOver still reads the note with the row.
    func test_a_row_shows_its_tag_with_the_note_as_its_tooltip() throws {
        try AccessibilityTree.requireServed()
        let box = editor(PlistList(["UIRequiresFullScreen": .bool(true)]), .livecontainer)
        let note = "No effect in LiveContainer: iOS uses LiveContainer's own setting."
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains("no effect in LiveContainer"), "the tag: \(texts)")
        XCTAssertFalse(texts.contains(note), "the note is the tooltip, not a line: \(texts)")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertTrue(nodes.contains { $0.name.hasPrefix("UIRequiresFullScreen, On, \(note)") },
                      "read as key, value and note: \(nodes.map(\.name))")
        let tag = try XCTUnwrap(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == "no effect in LiveContainer" })
        XCTAssertEqual(tag.help, note)
        XCTAssertTrue(nodes.contains { $0.role == kAXPopUpButtonRole || $0.role == kAXMenuButtonRole },
                      "the Add key menu")
    }

    /// D§6.4's other example tags, on the delivery each is for.
    func test_each_note_has_its_short_tag() throws {
        try AccessibilityTree.requireServed()
        let cases: [(String, PlistValue, DeliveryMode, String)] = [
            ("UIDeviceFamily", .list([.integer(1), .integer(2)]), .livecontainer, "needs Compatibility Mode"),
            ("UIDeviceFamily", .list([.integer(1), .integer(2)]), .sideload, "untested on iPad"),
            ("UIRequiresFullScreen", .bool(true), .sideload, "untested on iPad"),
            ("CADisableMinimumFrameDurationOnPhone", .bool(true), .sideload, "untested"),
            ("UISupportedInterfaceOrientations", .list([.text("UIInterfaceOrientationPortrait")]), .livecontainer,
             "limited in LiveContainer"),
            ("UIExampleKey", .bool(true), .livecontainer, "untested in LiveContainer"),
        ]
        for (key, value, delivery, tag) in cases {
            let box = editor(PlistList([key: value]), delivery)
            let texts = try AccessibilityTree.texts(in: box.window)
            XCTAssertTrue(texts.contains(tag), "\(key), \(delivery): \(texts)")
        }
    }

    func test_a_refused_key_says_which_option_to_use_and_remove_takes_the_row() throws {
        try AccessibilityTree.requireServed()
        let box = editor(PlistList(["CFBundleIdentifier": .text("com.example.other")]), .sideload)
        let before = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(before.contains("Graft sets this itself: use Keep bundle ID."), "\(before)")
        try clickButton(named: "Remove CFBundleIdentifier", in: box.window)
        settle(box, seconds: 0.2)
        let after = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(after.contains("Graft sets this itself: use Keep bundle ID."), "\(after)")
    }

    func test_a_known_list_shows_its_choices_as_checkboxes() throws {
        try AccessibilityTree.requireServed()
        let box = editor(PlistList(["UIDeviceFamily": .list([.integer(1)])]), .sideload)
        let boxes = try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXCheckBoxRole }
        XCTAssertEqual(boxes.map(\.name), ["iPhone", "iPad"])
        XCTAssertEqual(boxes.map { ($0.value as? NSNumber)?.intValue }, [1, 0])
    }

    /// Reviewer S4, typed as a person would: "Other key…" gives a row with a
    /// type picker, and typing a key Edit App knows takes that key's type
    /// (the picker goes), rather than leaving a Boolean the key can't hold.
    func test_typing_a_known_key_into_a_new_row_takes_its_type() throws {
        try AccessibilityTree.requireServed()
        let box = editor(PlistList(rows: [PlistEntry()]), .sideload)
        let pickers = try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXPopUpButtonRole }
        XCTAssertTrue(pickers.contains { ($0.value as? String) == PlistKind.boolean.label }, "the type picker")

        let key = try XCTUnwrap(Self.editableFields(in: box.window.contentView).first, "the key field")
        XCTAssertTrue(box.window.makeFirstResponder(key))
        let typing = try XCTUnwrap(box.window.firstResponder as? NSTextView, "the field editor")
        typing.insertText("LSApplicationCategoryType", replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(box, seconds: 0.3)

        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains("LSApplicationCategoryType takes text."), "stuck as a Boolean: \(texts)")
        XCTAssertTrue(texts.contains(AdvancedOptions.needsValue), "a text row, empty: \(texts)")
        XCTAssertTrue(texts.contains(PlistKind.text.label), "\(texts)")
        let after = try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXPopUpButtonRole }
        XCTAssertFalse(after.contains { ($0.value as? String) == PlistKind.boolean.label }, "the picker went")
    }

    /// Reviewer N4: a list of text the comma-separated field can't give back
    /// as it came is shown read-only, with no field to edit it in.
    func test_a_list_the_field_cant_hold_is_read_only() throws {
        try AccessibilityTree.requireServed()
        let box = editor(PlistList(["UIExampleList": .list([.text("a,b"), .text("c")])]), .sideload)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(AdvancedOptions.fixedLabel(.list([]))), "\(texts)")
        XCTAssertEqual(Self.editableFields(in: box.window.contentView).count, 1, "only the key")
    }

    /// Phase 0: a key Graft hasn't tried on this delivery says so in its tag;
    /// one it has tried has none.
    func test_a_key_graft_hasnt_tried_here_is_tagged_untested() throws {
        try AccessibilityTree.requireServed()
        let untested = editor(PlistList(["CADisableMinimumFrameDurationOnPhone": .bool(true)]), .sideload)
        let marked = try AccessibilityTree.texts(in: untested.window)
        XCTAssertTrue(marked.contains("untested"), "\(marked)")
        let tested = editor(PlistList(["GCSupportsGameMode": .bool(true)]), .sideload)
        let unmarked = try AccessibilityTree.texts(in: tested.window)
        XCTAssertFalse(unmarked.contains { $0.hasPrefix("untested") }, "\(unmarked)")
    }

    /// Reviewer S5: a 33rd key is said under the list.
    func test_a_list_past_the_clis_limit_says_so() throws {
        try AccessibilityTree.requireServed()
        let keys = Dictionary(uniqueKeysWithValues: (1...33).map { ("UIExampleKey\($0)", PlistValue.bool(true)) })
        let box = editor(PlistList(keys), .sideload)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(AdvancedOptions.tooManyKeys), "\(texts.suffix(5))")
    }

    // MARK: - The sheet

    private func app(delivery: DeliveryMode = .livecontainer, keepBundleId: Bool = true,
                     advanced: [String: Any]? = [:]) throws -> AppRecord {
        var line = AdvancedOptionsTests.appLine(advanced: advanced)
        line = line.replacingOccurrences(of: #""delivery":"livecontainer""#, with: #""delivery":"\#(delivery.rawValue)""#)
        if !keepBundleId {
            line = line.replacingOccurrences(of: #""keep_bundle_id":true"#, with: #""keep_bundle_id":false"#)
        }
        guard case let .app(record) = try BuildEvent.decode(line: line) else { throw XCTSkip("not an app event") }
        XCTAssertEqual(record.delivery, delivery, "the fixture's delivery")
        XCTAssertEqual(record.keepBundleId, keepBundleId, "the fixture's Keep bundle ID")
        return record
    }

    private func sheet(_ app: AppRecord, edit: AppOptionsDraft? = nil, stagedVersion: String? = "21.16.2",
                       size: NSSize = NSSize(width: 460, height: 900)) -> Hosted {
        let store = ConfigStore(runner: accountTestShell, cliArgs: ["-c", "true"], notify: { _ in })
        let box = hosted(EditAppSheet(
            app: app, store: store, liveContainer: LiveContainerStore(runner: accountTestShell),
            devices: DevicesStore(runner: accountTestShell), settings: SettingsStore(runner: accountTestShell),
            stagedVersion: stagedVersion, appIcon: nil, onClose: {}, edit: edit
        ), size: size)
        settle(box)
        return box
    }

    /// The static texts and every node's name: a Form draws a control's
    /// label as either.
    private static func shown(_ nodes: [AccessibilityTree.Node]) -> [String] {
        nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String } + nodes.map(\.name)
    }

    private static let headings = ["General", "Source", "Installation", "Modifications", "Export options"]

    private static let setValues: [String: Any] = [
        "app_version": "99.0", "minimum_ios": "15.0", "enable_documents": true,
        "info_plist": ["UIRequiresFullScreen": true, "UIDeviceFamily": [1, 2]],
    ]

    /// D§6.4, B: five groups in order, and no Advanced fold. An app with no
    /// option set still draws the last group's last control.
    func test_the_sheet_reads_in_five_groups_with_nothing_folded_away() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: [:]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        let headings = nodes.filter { $0.role == "AXHeading" }.map(\.name)
        XCTAssertEqual(headings, Self.headings, "\(texts)")
        XCTAssertFalse(nodes.contains { $0.role == "AXDisclosureTriangle" }, "a fold")
        XCTAssertFalse(Self.shown(nodes).contains("Advanced"), "\(texts)")
        XCTAssertTrue(nodes.contains { $0.role == kAXButtonRole && $0.name == "Add entitlement" },
                      "Export options' last control is drawn")
    }

    /// D§5.3's names, and the command name read-only under the title.
    func test_the_labels_are_the_names_2_7_gives_them() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: ["store_country": "US"]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = Self.shown(nodes)
        for label in ["Name", "App Store version", "App Store region", "Version number", "Keep bundle ID",
                      "Command name: example"] {
            XCTAssertTrue(shown.contains(label), "\(label): \(shown)")
        }
        for old in ["Display name", "Preferred version", "Keep bundle id", "Version", "App Store"] {
            XCTAssertFalse(shown.contains(old), "\(old) is still on the sheet")
        }
        let name = try XCTUnwrap(nodes.first { $0.role == kAXTextFieldRole && $0.name == "Name" },
                                 "\(nodes.filter { $0.role == kAXTextFieldRole }.map(\.name))")
        XCTAssertEqual(name.help, "Shown in the sidebar and under the app's icon on the device.")
        XCTAssertEqual(name.value as? String, "Example", "the display name")
        let fields = nodes.filter { $0.role == kAXTextFieldRole }
        XCTAssertFalse(fields.contains { ($0.value as? String) == "example" }, "the command name isn't editable")
        let version = try XCTUnwrap(fields.first { $0.name == "App Store version" })
        XCTAssertEqual(version.value as? String, "", "latest is the placeholder, not a value")
        XCTAssertEqual(AccessibilityTree.placeholder(of: version), "Latest")
    }

    /// A held app shows its version in App Store version.
    func test_a_held_app_shows_its_version() throws {
        try AccessibilityTree.requireServed()
        let line = AdvancedOptionsTests.appLine(advanced: [:])
            .replacingOccurrences(of: #""preferred_version":"latest""#, with: #""preferred_version":"4.1.0""#)
        guard case let .app(record) = try BuildEvent.decode(line: line) else { throw XCTSkip("not an app event") }
        let box = sheet(record)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let version = try XCTUnwrap(nodes.first { $0.role == kAXTextFieldRole && $0.name == "App Store version" })
        XCTAssertEqual(version.value as? String, "4.1.0")
    }

    /// D§6.4's tags on a LiveContainer app, the full reasons as tooltips, and
    /// the controls they lock still locked.
    func test_a_livecontainer_app_s_notes_are_tags() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: Self.setValues))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        for tag in ["no effect in LiveContainer", "already on in LiveContainer", "needs Compatibility Mode",
                    "Graft adds keys; it can't remove them."] {
            XCTAssertTrue(texts.contains(tag), "\(tag): \(texts)")
        }
        for line in ["LiveContainer doesn't check an app's minimum iOS, so this has no effect there.",
                     "In LiveContainer, iOS uses LiveContainer's own Files setting, which is already on.",
                     "Replaces the app's own version number in every build, App Store updates included. "
                        + "Leave empty to keep it.",
                     "Graft uses these only when you export an IPA."] {
            XCTAssertFalse(texts.contains(line), "a tooltip, not a line: \(line)")
        }
        XCTAssertFalse(texts.contains { $0.hasPrefix("Sideload builds get only") })
        let minimum = try XCTUnwrap(nodes.first { $0.name == "Minimum iOS" && $0.role == kAXTextFieldRole })
        XCTAssertEqual(minimum.enabled, false)
        XCTAssertEqual(minimum.help, "LiveContainer doesn't check an app's minimum iOS, so this has no effect there.")
        let documents = try XCTUnwrap(nodes.first { $0.name == "Show its Documents in Files" && $0.role == kAXCheckBoxRole })
        XCTAssertEqual(documents.enabled, false)
        XCTAssertEqual(documents.help,
                       "In LiveContainer, iOS uses LiveContainer's own Files setting, which is already on.")
        let version = try XCTUnwrap(nodes.first { $0.name == "Version number" && $0.role == kAXTextFieldRole })
        XCTAssertEqual(version.help, "Replaces the app's own version number in every build, App Store updates "
                       + "included. Leave empty to keep it.")
        XCTAssertTrue(nodes.contains { $0.help == "Used only by Export IPA…." }, "Export options' tooltip")
    }

    /// The same app as Sideload: the controls unlock, and D§6.4's two
    /// Sideload warnings show.
    func test_a_sideload_app_says_the_minimum_ios_and_entitlements_warnings() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(delivery: .sideload, advanced: Self.setValues))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("The app may crash on older iOS if it uses newer features."), "\(texts)")
        XCTAssertTrue(texts.contains("Sideload builds get only the entitlements your provisioning profile grants. "
                                     + "Turn them on for this app's App ID at developer.apple.com; a wildcard "
                                     + "App ID can't have any."), "\(texts)")
        XCTAssertFalse(texts.contains("no effect in LiveContainer"))
        XCTAssertFalse(texts.contains("already on in LiveContainer"))
        let minimum = try XCTUnwrap(nodes.first { $0.name == "Minimum iOS" && $0.role == kAXTextFieldRole })
        XCTAssertNotEqual(minimum.enabled, false)
        let documents = try XCTUnwrap(nodes.first { $0.name == "Show its Documents in Files" && $0.role == kAXCheckBoxRole })
        XCTAssertNotEqual(documents.enabled, false)
        XCTAssertEqual(documents.help, "Shows the app's Documents folder in the Files app. The folder appears "
                       + "there once the app saves a file in it.")
    }

    /// The saved-warnings block shows the CLI's lines as sentences.
    func test_a_saved_warning_reads_as_a_sentence() {
        XCTAssertEqual(
            EditAppSheet.warningLine("Photos will make its own provisioning profile"),
            "Photos will make its own provisioning profile.")
        XCTAssertEqual(EditAppSheet.warningLine("minimum iOS is lower than the app's"),
                       "Minimum iOS is lower than the app's.")
    }

    func test_keep_bundle_id_off_warns_and_locks_the_watch_option_on() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(keepBundleId: false, advanced: ["thin": true]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let watch = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == "Remove the Apple Watch app" },
                                  "\(nodes.filter { $0.role == kAXCheckBoxRole }.map(\.name))")
        XCTAssertEqual((watch.value as? NSNumber)?.intValue, 1)
        XCTAssertEqual(watch.enabled, false)
        XCTAssertEqual(watch.help, "A new bundle ID always removes the Apple Watch app.")
        let texts = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("Changing the bundle ID can break sign-in in some apps."), "\(texts)")
        XCTAssertTrue(texts.contains("always on with a new bundle ID"), "\(texts)")
        let keep = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == "Keep bundle ID" })
        XCTAssertEqual(keep.help, "Keep the app's own bundle ID. Some apps tie sign-in to it. When off, the bundle "
                       + "ID gets a .plus suffix and the Apple Watch app is removed.")
    }

    /// The release review's test gap: turning Keep bundle ID off takes back
    /// an unsaved Remove the Apple Watch app (the sheet's `.onChange`), so
    /// turning it on again shows the saved value, not the edit that was locked.
    func test_turning_keep_bundle_id_off_takes_back_an_unsaved_watch_edit() throws {
        try AccessibilityTree.requireServed()
        let record = try app(keepBundleId: true, advanced: ["thin": true])
        var edit = AppOptionsDraft(app: record)
        edit.edited.removeWatchApp = true
        let box = sheet(record, edit: edit)
        func toggle(_ name: String) throws -> AccessibilityTree.Node {
            let nodes = try AccessibilityTree.nodes(in: box.window)
            return try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == name }, "no \(name)")
        }
        let watch = try toggle("Remove the Apple Watch app")
        XCTAssertEqual((watch.value as? NSNumber)?.intValue, 1,
                       "premise: the unsaved edit shows")
        let keep = try toggle("Keep bundle ID")
        XCTAssertEqual((keep.value as? NSNumber)?.intValue, 1, "premise: Keep bundle ID is on")

        AccessibilityTree.press(try toggle("Keep bundle ID"))
        settle(box)
        let keepTurnedOff = try toggle("Keep bundle ID")
        XCTAssertEqual((keepTurnedOff.value as? NSNumber)?.intValue, 0, "premise: turned off")
        AccessibilityTree.press(try toggle("Keep bundle ID"))
        settle(box)

        let watchAfter = try toggle("Remove the Apple Watch app")
        XCTAssertEqual((watchAfter.value as? NSNumber)?.intValue, 0,
                       "the locked edit was taken back")
    }

    func test_with_keep_bundle_id_on_the_watch_option_is_the_apps() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(keepBundleId: true, advanced: ["thin": true]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let watch = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == AdvancedOptions.removeWatchLabel })
        XCTAssertEqual((watch.value as? NSNumber)?.intValue, 0)
        XCTAssertNotEqual(watch.enabled, false)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains("always on with a new bundle ID"))
        XCTAssertFalse(texts.contains("Changing the bundle ID can break sign-in in some apps."))
    }

    /// A 2.4 CLI reports none of the advanced options, so their rows and the
    /// Export options group aren't drawn; the Modifications it does report
    /// still are.
    func test_an_app_from_a_2_4_cli_has_no_advanced_rows() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: nil))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = Self.shown(nodes)
        for gone in ["Version number", "Minimum iOS", "Icon", "Remove the Apple Watch app", "Info.plist keys",
                     "Export options", "Fakesign (for TrollStore)"] {
            XCTAssertFalse(shown.contains(gone), gone)
        }
        for kept in ["Modifications", "Strip extensions", "Strip supported devices"] {
            XCTAssertTrue(shown.contains(kept), "\(kept): \(shown)")
        }
    }

    func test_the_version_field_shows_the_staged_version() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: ["thin": true]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let field = try XCTUnwrap(nodes.first { $0.role == kAXTextFieldRole && $0.name == AdvancedOptions.versionLabel },
                                  "\(nodes.filter { $0.role == kAXTextFieldRole }.map(\.name))")
        XCTAssertEqual(AccessibilityTree.placeholder(of: field), "App's own (21.16.2)")
    }

    /// D3: with no IPA staged, Version number and Minimum iOS are empty
    /// fields whose placeholders say what empty keeps, the app's own: not a
    /// blank beside the label. On LiveContainer too, where Minimum iOS is
    /// locked.
    func test_with_no_staged_ipa_the_version_fields_say_they_keep_the_apps_own() throws {
        XCTAssertEqual(AdvancedOptions.versionPlaceholder(staged: nil), "App's own")
        XCTAssertEqual(AdvancedOptions.versionPlaceholder(staged: "21.16.2"), "App's own (21.16.2)")
        XCTAssertEqual(AdvancedOptions.minimumOSPlaceholder, "App's own")

        try AccessibilityTree.requireServed()
        for delivery in [DeliveryMode.sideload, .livecontainer] {
            let box = sheet(try app(delivery: delivery, advanced: ["thin": true]), stagedVersion: nil)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let fields = nodes.filter { $0.role == kAXTextFieldRole }
            for label in [AdvancedOptions.versionLabel, AdvancedOptions.minimumIOSLabel] {
                let field = try XCTUnwrap(fields.first { $0.name == label }, "\(label): \(fields.map(\.name))")
                XCTAssertEqual(field.value as? String, "", "\(label) on \(delivery): empty")
                XCTAssertEqual(AccessibilityTree.placeholder(of: field), "App's own", "\(label) on \(delivery)")
            }
        }
    }

    /// D3: a version number that breaks the rule says the rule on a row of
    /// its own under the field, across the form's width, not wrapped inside
    /// the label column beside the field (about 170 pt, four lines there).
    func test_the_version_rule_shows_under_its_field_across_the_form() throws {
        try AccessibilityTree.requireServed()
        let record = try app(delivery: .sideload, advanced: ["thin": true])
        var edit = AppOptionsDraft(app: record)
        edit.edited.appVersion = "1.2.x"
        let box = sheet(record, edit: edit)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let rule = try XCTUnwrap(nodes.first {
            $0.role == kAXStaticTextRole && ($0.value as? String) == AdvancedOptions.versionProblem
        }, "no rule: \(Self.shown(nodes))")
        let field = try XCTUnwrap(nodes.first { $0.role == kAXTextFieldRole && $0.name == AdvancedOptions.versionLabel },
                                  "no Version number field")
        let said = try XCTUnwrap(AccessibilityTree.frame(of: rule), "the rule has no frame")
        let under = try XCTUnwrap(AccessibilityTree.frame(of: field), "the field has no frame")
        XCTAssertGreaterThanOrEqual(said.minY, under.maxY - 0.5, "beside the field, not under it: \(said) by \(under)")
        XCTAssertGreaterThan(said.maxX, under.minX, "in the label column beside the field: \(said) by \(under)")
    }

    /// D3: around its groups the form shows the sheet's own background, not
    /// the grouped style's backdrop, a grey slab on the sheet's navy.
    func test_the_form_shows_the_sheets_background_around_its_groups() throws {
        let box = sheet(try app(advanced: ["thin": true]))
        let content = try XCTUnwrap(box.window.contentView)
        let form = try XCTUnwrap(Self.views(in: content).compactMap { $0 as? NSScrollView }
            .max { $0.frame.height < $1.frame.height }, "no form")
        // Just inside the form's top left corner, above and beside its
        // first group.
        let corner = NSRect(x: form.bounds.minX + 2, y: form.isFlipped ? form.bounds.minY + 2 : form.bounds.maxY - 4,
                            width: 2, height: 2)
        let rect = form.convert(corner, to: content)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: rect))
        content.cacheDisplay(in: rect, to: picture)
        let drawn = try XCTUnwrap(picture.colorAt(x: picture.pixelsWide / 2, y: picture.pixelsHigh / 2)?
            .usingColorSpace(.sRGB), "no pixel")
        let navy = try AppPageLayoutBTests.drawn(Palette.bg)
        XCTAssertTrue(AppPageLayoutBTests.same(drawn, navy), "the form's corner is \(drawn), the sheet's \(navy)")
    }

    /// The icon row: Remove for Graft's copy, which is a change to save.
    func test_remove_takes_graft_s_icon_and_is_a_change() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: ["icon": "/x/icons/example-1a2b3c4d.png"]))
        let save = try AccessibilityTree.nodes(in: box.window).first { $0.role == kAXButtonRole && $0.name == "Save" }
        XCTAssertEqual(save?.enabled, false, "nothing changed yet")
        try clickButton(named: AdvancedOptions.removeIcon, in: box.window)
        settle(box, seconds: 0.2)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertNotEqual(nodes.first { $0.role == kAXButtonRole && $0.name == "Save" }?.enabled, false)
        XCTAssertFalse(nodes.contains { $0.role == kAXButtonRole && $0.name == AdvancedOptions.removeIcon },
                       "removed: nothing left to remove")
        XCTAssertTrue(nodes.contains { $0.role == kAXButtonRole && $0.name == AdvancedOptions.chooseIcon })
    }

    func test_an_app_with_no_icon_of_graft_s_offers_only_choose() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: ["thin": true]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertTrue(nodes.contains { $0.role == kAXButtonRole && $0.name == AdvancedOptions.chooseIcon })
        XCTAssertFalse(nodes.contains { $0.role == kAXButtonRole && $0.name == AdvancedOptions.removeIcon })
        let icon = try XCTUnwrap(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == "Icon" })
        XCTAssertEqual(icon.help, "A square PNG or JPEG, at least 180 by 180 pixels. Graft keeps its own copy.")
    }

    // MARK: - Remove app…

    /// D§6.4's footer: Remove app… asks with the sidebar's alert (D§7.1),
    /// and Remove removes the app through the sidebar's call, then closes.
    func test_remove_app_asks_with_the_sidebars_alert_then_removes() async throws {
        try AccessibilityTree.requireServed()
        let appLine = AdvancedOptionsTests.appLine(advanced: [:])
        let cli = try ScriptCLI("""
        case " $* " in
          *" --remove-app "*) printf '%s\\n' '{"type":"app-removed","name":"example"}' ;;
          *) printf '%s\\n' '\(appLine)' ;;
        esac
        """, test: self)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        _ = try await store.loadApps()
        let record = try XCTUnwrap(store.apps.first)
        var closed = 0, removed = 0
        let box = hosted(EditAppSheet(
            app: record, store: store, liveContainer: LiveContainerStore(runner: accountTestShell),
            devices: DevicesStore(runner: accountTestShell), settings: SettingsStore(runner: accountTestShell),
            onClose: { closed += 1 }, onRemoved: { removed += 1 }
        ), size: NSSize(width: 460, height: 900))
        settle(box)

        try clickButton(named: "Remove app…", in: box.window)
        await eventually({ box.window.attachedSheet != nil }, "the confirmation never came up")
        let alert = try XCTUnwrap(box.window.attachedSheet)
        let said = Self.views(in: alert.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(said.contains("Remove Example from Graft?"), "\(said)")
        XCTAssertTrue(said.contains("Its IPAs, builds and build history are kept."), "\(said)")
        XCTAssertFalse(cli.argv().contains { $0.contains("--remove-app") }, "nothing runs before the yes")

        let remove = try XCTUnwrap(Self.views(in: alert.contentView).compactMap { $0 as? NSButton }
            .first { $0.title == "Remove" })
        remove.performClick(nil)
        await eventually({ closed == 1 }, "the sheet didn't close after the remove")
        XCTAssertTrue(cli.argv().contains { $0.contains("--remove-app example") }, "\(cli.argv())")
        XCTAssertEqual(removed, 1, "the window is told, to clear its selection")
    }

    private static func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    // MARK: - An Apple TV app (2.6 hands-on F4)

    /// example as a Sideload app of `platform`, from a CLI that reports
    /// `store_country` (so an iPhone app's sheet draws the App Store region
    /// row) and the advanced options with none set. Config has Strip
    /// supported devices on.
    private func platformApp(_ platform: String) throws -> AppRecord {
        let record = try app(delivery: .sideload, advanced: ["platform": platform, "store_country": NSNull()])
        XCTAssertEqual(record.platform.rawValue, platform, "the fixture's platform")
        XCTAssertTrue(record.stripSupportedDevices, "the fixture's Strip supported devices")
        return record
    }

    private func stripSupportedDevices(in box: Hosted) throws -> AccessibilityTree.Node {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        return try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == "Strip supported devices" },
                             "\(nodes.filter { $0.role == kAXCheckBoxRole }.map(\.name))")
    }

    /// Hands-on F4: the CLI never gives cyan `-u` for an Apple TV app, so
    /// Strip supported devices does nothing there. It's locked off with the
    /// reason on the sheet, though config.yaml has it on.
    func test_an_apple_tv_app_s_strip_supported_devices_is_locked_off_with_its_reason() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try platformApp("tvos"))
        let strip = try stripSupportedDevices(in: box)
        XCTAssertEqual(strip.enabled, false, "locked")
        XCTAssertEqual((strip.value as? NSNumber)?.intValue, 0, "shown off, whatever config.yaml says")
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(AdvancedOptionsSection.tvosReason), "the reason, on the sheet: \(texts)")
    }

    func test_an_iphone_app_s_strip_supported_devices_is_its_own() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try platformApp("ios"))
        let strip = try stripSupportedDevices(in: box)
        XCTAssertNotEqual(strip.enabled, false)
        XCTAssertEqual((strip.value as? NSNumber)?.intValue, 1, "config.yaml's")
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains(AdvancedOptionsSection.tvosReason), "\(texts)")
    }

    /// The App Store region picker shows its value, "Not set (…)" for an app
    /// with no region yet.
    private func storePicker(in box: Hosted) throws -> AccessibilityTree.Node? {
        try AccessibilityTree.nodes(in: box.window).first {
            $0.role == kAXPopUpButtonRole && ($0.value as? String) == EditAppSheet.storeUnset
        }
    }

    /// Hands-on F4: Graft never asks the App Store about an Apple TV app (no
    /// update check, no search), so its sheet has no App Store region row, as
    /// it has no LiveContainer picker. Its version row stays, as in 2.6, named
    /// for the IPA (IPA version), since its version never comes from the App
    /// Store; an iPhone app's is App Store version.
    func test_an_apple_tv_app_s_sheet_has_no_app_store_region_row() throws {
        try AccessibilityTree.requireServed()
        let phone = sheet(try platformApp("ios"))
        let phonePicker = try storePicker(in: phone)
        XCTAssertNotNil(phonePicker, "premise: an iPhone app's sheet has it")
        let phoneShown = Self.shown(try AccessibilityTree.nodes(in: phone.window))
        XCTAssertTrue(phoneShown.contains("App Store version"), "\(phoneShown)")
        XCTAssertFalse(phoneShown.contains("IPA version"), "\(phoneShown)")

        let tv = sheet(try platformApp("tvos"))
        let tvPicker = try storePicker(in: tv)
        XCTAssertNil(tvPicker, "an App Store region row on an Apple TV app's sheet")
        let shown = Self.shown(try AccessibilityTree.nodes(in: tv.window))
        XCTAssertFalse(shown.contains("App Store region"), "\(shown)")
        XCTAssertFalse(shown.contains("App Store version"), "\(shown)")
        XCTAssertTrue(shown.contains("IPA version"), "2.6 had the version row for an Apple TV app")
    }

    /// Show its Documents in Files for an Apple TV app is locked off, as
    /// Remove the Apple Watch app is, whatever config.yaml says: an app
    /// adopted as tvOS from its IPA keeps the iPhone app's options. A
    /// LiveContainer app's lock still shows the saved value, which applies
    /// again if it goes back to Sideload.
    func test_an_apple_tv_app_s_documents_switch_is_off_whatever_config_says() throws {
        try AccessibilityTree.requireServed()
        func documents(_ record: AppRecord) throws -> (AccessibilityTree.Node, [String]) {
            let box = sheet(record)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let toggle = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == AdvancedOptions.documentsLabel },
                                       "\(nodes.filter { $0.role == kAXCheckBoxRole }.map(\.name))")
            return (toggle, try AccessibilityTree.texts(in: box.window))
        }
        let (tv, tvTexts) = try documents(try app(delivery: .sideload,
                                                  advanced: ["platform": "tvos", "enable_documents": true]))
        XCTAssertEqual(tv.enabled, false, "locked")
        XCTAssertEqual((tv.value as? NSNumber)?.intValue, 0, "shown off, whatever config.yaml says")
        XCTAssertTrue(tvTexts.contains(AdvancedOptionsSection.tvosReason), "\(tvTexts)")

        let (lc, lcTexts) = try documents(try app(delivery: .livecontainer, advanced: ["enable_documents": true]))
        XCTAssertEqual(lc.enabled, false, "premise: locked for LiveContainer")
        XCTAssertEqual((lc.value as? NSNumber)?.intValue, 1, "the saved value, for when it's Sideload again")
        XCTAssertTrue(lcTexts.contains("already on in LiveContainer"), "\(lcTexts)")
    }

    func test_the_app_store_region_row_is_for_an_iphone_app_from_a_cli_that_reports_its_store() throws {
        XCTAssertTrue(EditAppSheet.offersStoreCountry(try platformApp("ios")))
        XCTAssertFalse(EditAppSheet.offersStoreCountry(try platformApp("tvos")))
        let older = try app()
        XCTAssertFalse(older.reportsStoreCountry, "premise: no store_country in the event")
        XCTAssertFalse(EditAppSheet.offersStoreCountry(older))
    }

    // MARK: - Save, and the sheet's height

    private func saveButton(in box: Hosted) throws -> AccessibilityTree.Node {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        return try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Save" }, "no Save")
    }

    func test_a_refused_key_disables_save_until_its_row_goes() throws {
        try AccessibilityTree.requireServed()
        let record = try app(delivery: .sideload, advanced: ["thin": true])
        var edit = AppOptionsDraft(app: record)
        edit.edited.thin = false
        edit.edited.infoPlist.rows.append(PlistEntry(key: "CFBundleIdentifier", value: .text("com.example.other")))
        let box = sheet(record, edit: edit)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains("Graft sets this itself: use Keep bundle ID."), "\(texts)")
        let held = try saveButton(in: box)
        XCTAssertEqual(held.enabled, false)
        try scrollIntoView(button: "Remove CFBundleIdentifier", in: box)
        try clickButton(named: "Remove CFBundleIdentifier", in: box.window)
        settle(box, seconds: 0.2)
        let gone = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(gone.contains("Graft sets this itself: use Keep bundle ID."), "the row is still there")
        let freed = try saveButton(in: box)
        XCTAssertEqual(freed.enabled, true, "thin off is still a change to save")
    }

    /// The tallest the sheet may be: a 13-inch screen's 900 points, less the
    /// menu bar and the window's title bar and toolbar it hangs from.
    private static let sheetMaxHeight: CGFloat = 800

    /// Reviewer S3: measured at the sheet's own height (`hosted(_:width:)`,
    /// fittingSize), not inside a window of a height picked by hand, where
    /// Save would sit inside the frame whatever the form held.
    func test_with_every_row_filled_the_sheet_fits_a_900_point_screen() throws {
        try AccessibilityTree.requireServed()
        let full: [String: Any] = [
            "app_version": "99.0", "minimum_ios": "15.0", "remove_watch_app": true, "enable_documents": true,
            "thin": true, "export_fakesign": true, "icon": "/x/icons/example-1a2b3c4d.png",
            "info_plist": ["UIRequiresFullScreen": true, "UIDeviceFamily": [1, 2],
                           "CADisableMinimumFrameDurationOnPhone": true, "GCSupportsGameMode": true,
                           "LSSupportsGameMode": true, "LSApplicationCategoryType": "public.app-category.games",
                           "UISupportedInterfaceOrientations": AdvancedOptions.orientations],
            "export_entitlements": ["get-task-allow": true, "keychain-access-groups": ["ABCDE12345.*"]],
        ]
        let store = ConfigStore(runner: accountTestShell, cliArgs: ["-c", "true"], notify: { _ in })
        let box = hosted(EditAppSheet(
            app: try app(delivery: .sideload, keepBundleId: false, advanced: full), store: store,
            liveContainer: LiveContainerStore(runner: accountTestShell),
            devices: DevicesStore(runner: accountTestShell), settings: SettingsStore(runner: accountTestShell),
            stagedVersion: "21.16.2", appIcon: nil, onClose: {}
        ), width: 460)
        settle(box)
        XCTAssertLessThanOrEqual(box.size.height, Self.sheetMaxHeight,
                                 "the sheet grew with the form: Save is below a 13-inch screen")
        _ = try saveButton(in: box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertTrue(nodes.contains { $0.role == kAXButtonRole && $0.name == "Remove app…" }, "the footer")
    }
}
