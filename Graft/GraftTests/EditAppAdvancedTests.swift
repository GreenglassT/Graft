import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// Edit App's Advanced section, hosted in a real window and read through the
/// accessibility tree, as `StagedConfirmationTests` does. Each tree read is
/// its own statement, never an `XCTAssert…` argument: a skip thrown inside
/// one is recorded as a failure (`AccessibilityTree.requireServed`).
@MainActor
final class EditAppAdvancedTests: XCTestCase {
    /// The editor over a list it owns, so a row's Remove really removes.
    private struct Holder: View {
        @State var list: PlistList
        let delivery: DeliveryMode
        var refusing = true
        var body: some View {
            PlistKeyListEditor(title: AdvancedOptions.infoPlistLabel, help: AdvancedOptions.infoPlistHelp,
                               list: $list, refusing: refusing, delivery: delivery, addLabel: AdvancedOptions.addKey)
                .padding()
        }
    }

    private func editor(_ list: PlistList, _ delivery: DeliveryMode) -> Hosted {
        let box = hosted(Holder(list: list, delivery: delivery), width: 460)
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

    func test_a_row_shows_its_note_and_is_read_as_key_value_and_note() throws {
        try AccessibilityTree.requireServed()
        let box = editor(PlistList(["UIRequiresFullScreen": .bool(true)]), .livecontainer)
        let note = "No effect in LiveContainer: iOS uses LiveContainer's own setting."
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(note), "\(texts)")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertTrue(nodes.contains { $0.name.hasPrefix("UIRequiresFullScreen, On, No effect in LiveContainer") },
                      "\(nodes.map(\.name))")
        XCTAssertTrue(nodes.contains { $0.role == kAXPopUpButtonRole || $0.role == kAXMenuButtonRole },
                      "the Add key menu")
    }

    func test_a_refused_key_says_which_option_to_use_and_remove_takes_the_row() throws {
        try AccessibilityTree.requireServed()
        let box = editor(PlistList(["CFBundleIdentifier": .text("com.example.other")]), .sideload)
        let before = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(before.contains("Graft sets this itself: use Keep bundle id."), "\(before)")
        try clickButton(named: "Remove CFBundleIdentifier", in: box.window)
        settle(box, seconds: 0.2)
        let after = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(after.contains("Graft sets this itself: use Keep bundle id."), "\(after)")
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

    /// Phase 0: a key Graft hasn't tried on this delivery says so on its row.
    func test_a_key_graft_hasnt_tried_here_is_marked_untested() throws {
        try AccessibilityTree.requireServed()
        let untested = editor(PlistList(["CADisableMinimumFrameDurationOnPhone": .bool(true)]), .sideload)
        let marked = try AccessibilityTree.texts(in: untested.window)
        XCTAssertTrue(marked.contains(AdvancedOptions.untestedLabel), "\(marked)")
        let tested = editor(PlistList(["GCSupportsGameMode": .bool(true)]), .sideload)
        let unmarked = try AccessibilityTree.texts(in: tested.window)
        XCTAssertFalse(unmarked.contains(AdvancedOptions.untestedLabel), "\(unmarked)")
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
        XCTAssertEqual(record.keepBundleId, keepBundleId, "the fixture's Keep bundle id")
        return record
    }

    private func sheet(_ app: AppRecord, edit: AppOptionsDraft? = nil,
                       size: NSSize = NSSize(width: 460, height: 900)) -> Hosted {
        let store = ConfigStore(runner: accountTestShell, cliArgs: ["-c", "true"], notify: { _ in })
        let box = hosted(EditAppSheet(
            app: app, store: store, liveContainer: LiveContainerStore(runner: accountTestShell),
            devices: DevicesStore(runner: accountTestShell), settings: SettingsStore(runner: accountTestShell),
            stagedVersion: "21.16.2", appIcon: nil, onClose: {}, edit: edit
        ), size: size)
        settle(box)
        return box
    }

    private static let setValues: [String: Any] = [
        "app_version": "99.0", "minimum_ios": "15.0", "enable_documents": true,
        "info_plist": ["UIRequiresFullScreen": true],
    ]

    private func hasSection(_ box: Hosted) throws -> Bool {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        return nodes.contains { $0.name == AdvancedOptions.sectionTitle
            || ($0.role == kAXStaticTextRole && ($0.value as? String) == AdvancedOptions.sectionTitle) }
    }

    func test_an_app_with_nothing_set_opens_closed() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app())
        let shown = try hasSection(box)
        XCTAssertTrue(shown, "the section is there, closed")
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains(AdvancedOptions.versionHelp), "closed: its rows aren't drawn")
    }

    func test_a_livecontainer_app_with_values_opens_with_its_locks_and_reasons() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: Self.setValues))
        let texts = try AccessibilityTree.texts(in: box.window)
        for line in [AdvancedOptions.versionHelp, AdvancedOptions.minimumIOSLock, AdvancedOptions.documentsLock,
                     "No effect in LiveContainer: iOS uses LiveContainer's own setting.",
                     AdvancedOptions.exportHeader, AdvancedOptions.exportNote] {
            XCTAssertTrue(texts.contains(line), line)
        }
        XCTAssertFalse(texts.contains(AdvancedOptions.sideloadEntitlements))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let minimum = nodes.first { $0.name == AdvancedOptions.minimumIOSLabel && $0.role == kAXTextFieldRole }
        XCTAssertEqual(minimum?.enabled, false, "\(nodes.filter { $0.role == kAXTextFieldRole }.map(\.name))")
        let documents = nodes.first { $0.name == AdvancedOptions.documentsLabel && $0.role == kAXCheckBoxRole }
        XCTAssertEqual(documents?.enabled, false, "\(nodes.filter { $0.role == kAXCheckBoxRole }.map(\.name))")
    }

    func test_the_same_app_as_sideload_unlocks_them_and_says_where_entitlements_come_from() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(delivery: .sideload, advanced: Self.setValues))
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains(AdvancedOptions.minimumIOSLock))
        XCTAssertTrue(texts.contains(AdvancedOptions.minimumIOSHelp))
        XCTAssertTrue(texts.contains(AdvancedOptions.documentsHelp), "Files needs the app to save a file first")
        XCTAssertTrue(texts.contains(AdvancedOptions.sideloadEntitlements))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let minimum = nodes.first { $0.name == AdvancedOptions.minimumIOSLabel && $0.role == kAXTextFieldRole }
        XCTAssertEqual(minimum?.enabled, true)
        let documents = nodes.first { $0.name == AdvancedOptions.documentsLabel && $0.role == kAXCheckBoxRole }
        XCTAssertEqual(documents?.enabled, true)
    }

    func test_keep_bundle_id_off_checks_and_locks_the_watch_option() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(keepBundleId: false, advanced: ["thin": true]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let watch = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == AdvancedOptions.removeWatchLabel },
                                  "\(nodes.filter { $0.role == kAXCheckBoxRole }.map(\.name))")
        XCTAssertEqual((watch.value as? NSNumber)?.intValue, 1)
        XCTAssertEqual(watch.enabled, false)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(AdvancedOptions.removeWatchLock))
    }

    /// The release review's test gap: turning Keep bundle id off takes back
    /// an unsaved Remove the Apple Watch app (the sheet's `.onChange`), so
    /// turning it on again shows the saved value, not the edit that was locked.
    func test_turning_keep_bundle_id_off_takes_back_an_unsaved_watch_edit() throws {
        try AccessibilityTree.requireServed()
        let record = try app(keepBundleId: true, advanced: ["thin": true])
        var edit = AppOptionsDraft(app: record)
        edit.edited.removeWatchApp = true
        let box = sheet(record, edit: edit)
        func watch() throws -> AccessibilityTree.Node {
            try XCTUnwrap(try AccessibilityTree.nodes(in: box.window)
                .first { $0.role == kAXCheckBoxRole && $0.name == AdvancedOptions.removeWatchLabel })
        }
        /// The form's switches expose no name: Keep bundle id is the second
        /// (after Create the provisioning profile automatically).
        func keepBundleId() throws -> AccessibilityTree.Node {
            let unnamed = try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXCheckBoxRole && $0.name.isEmpty }
            XCTAssertGreaterThanOrEqual(unnamed.count, 2, "premise: the form's switches")
            return try XCTUnwrap(unnamed.dropFirst().first)
        }
        XCTAssertEqual((try watch().value as? NSNumber)?.intValue, 1, "premise: the unsaved edit shows")
        XCTAssertEqual((try keepBundleId().value as? NSNumber)?.intValue, 1, "premise: Keep bundle id is on")

        AccessibilityTree.press(try keepBundleId())
        settle(box)
        XCTAssertEqual((try keepBundleId().value as? NSNumber)?.intValue, 0, "premise: turned off")
        AccessibilityTree.press(try keepBundleId())
        settle(box)

        XCTAssertEqual((try watch().value as? NSNumber)?.intValue, 0, "the locked edit was taken back")
    }

    func test_with_keep_bundle_id_on_the_watch_option_is_the_apps() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(keepBundleId: true, advanced: ["thin": true]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let watch = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == AdvancedOptions.removeWatchLabel })
        XCTAssertEqual((watch.value as? NSNumber)?.intValue, 0)
        XCTAssertNotEqual(watch.enabled, false)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains(AdvancedOptions.removeWatchLock))
    }

    func test_an_app_from_a_2_4_cli_has_no_advanced_section() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: nil))
        let shown = try hasSection(box)
        XCTAssertFalse(shown)
    }

    func test_the_version_field_shows_the_staged_version() throws {
        try AccessibilityTree.requireServed()
        let box = sheet(try app(advanced: ["thin": true]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let field = try XCTUnwrap(nodes.first { $0.role == kAXTextFieldRole && $0.name == AdvancedOptions.versionLabel },
                                  "\(nodes.filter { $0.role == kAXTextFieldRole }.map(\.name))")
        let element = field.element
        let placeholder = AccessibilityTree.offMain {
            AccessibilityTree.attribute(element, kAXPlaceholderValueAttribute) as? String
        } ?? nil
        XCTAssertEqual(placeholder, "App's own (21.16.2)")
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
    }

    // MARK: - An Apple TV app (2.6 hands-on F4)

    /// example as a Sideload app of `platform`, from a CLI that reports
    /// `store_country` (so an iPhone app's sheet draws the App Store row) and
    /// the advanced options with none set (so the Advanced section is closed
    /// and draws neither its own switches nor its "Not for Apple TV apps"
    /// notes). Config has Strip supported devices on.
    private func platformApp(_ platform: String) throws -> AppRecord {
        let record = try app(delivery: .sideload, advanced: ["platform": platform, "store_country": NSNull()])
        XCTAssertEqual(record.platform.rawValue, platform, "the fixture's platform")
        XCTAssertTrue(record.stripSupportedDevices, "the fixture's Strip supported devices")
        return record
    }

    /// The form's switches carry no name (see above), so Strip supported
    /// devices is found by position: the fourth, after Create the
    /// provisioning profile automatically, Keep bundle id and Strip
    /// extensions. With the Advanced section closed there are no others.
    private func stripSupportedDevices(in box: Hosted) throws -> AccessibilityTree.Node {
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains("Strip supported devices"), "premise: the row is drawn: \(texts)")
        let switches = try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXCheckBoxRole }
        XCTAssertEqual(switches.count, 4, "premise: the form's four switches: \(switches.map(\.name))")
        return try XCTUnwrap(switches.last)
    }

    /// Hands-on F4: the CLI never gives cyan `-u` for an Apple TV app, so
    /// Strip supported devices does nothing there. It's locked off with the
    /// reason on the sheet, as the Advanced section's Apple TV rows are,
    /// though config.yaml has it on; it showed on and in effect editable.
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

    /// The App Store picker shows its value, "Not set (…)" for an app with
    /// no store yet.
    private func storePicker(in box: Hosted) throws -> AccessibilityTree.Node? {
        try AccessibilityTree.nodes(in: box.window).first {
            $0.role == kAXPopUpButtonRole && ($0.value as? String) == EditAppSheet.storeUnset
        }
    }

    /// Hands-on F4: Graft never asks the App Store about an Apple TV app (no
    /// update check, no search), so its sheet has no App Store row, as it
    /// has no LiveContainer picker.
    func test_an_apple_tv_app_s_sheet_has_no_app_store_row() throws {
        try AccessibilityTree.requireServed()
        let phone = sheet(try platformApp("ios"))
        let phonePicker = try storePicker(in: phone)
        XCTAssertNotNil(phonePicker, "premise: an iPhone app's sheet has it")

        let tv = sheet(try platformApp("tvos"))
        let tvPicker = try storePicker(in: tv)
        XCTAssertNil(tvPicker, "an App Store row on an Apple TV app's sheet")
        let texts = try AccessibilityTree.texts(in: tv.window)
        XCTAssertFalse(texts.contains(EditAppSheet.storeLabel), "\(texts)")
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
        XCTAssertTrue(lcTexts.contains(AdvancedOptions.documentsLock), "\(lcTexts)")
    }

    func test_the_app_store_row_is_for_an_iphone_app_from_a_cli_that_reports_its_store() throws {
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

    /// The form scrolls (`EditAppSheet.formMaxHeight`), so a row's button
    /// can be below its fold, where a click lands on nothing: scroll the
    /// form's own scroll view to it first, as a person would. (SwiftUI's
    /// form answers AXScrollToVisible without scrolling.)
    private func scrollIntoView(button name: String, in box: Hosted) throws {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let node = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name }, "no \(name)")
        let element = node.element
        let frame = AccessibilityTree.offMain { () -> CGRect? in
            guard let position = AccessibilityTree.attribute(element, kAXPositionAttribute),
                  let size = AccessibilityTree.attribute(element, kAXSizeAttribute) else { return nil }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return CGRect(origin: origin, size: extent)
        } ?? nil
        let onScreen = try XCTUnwrap(frame, "\(name) has no frame")
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let inWindow = NSPoint(x: onScreen.midX - box.window.frame.minX,
                               y: (primaryHeight - onScreen.midY) - box.window.frame.minY)
        var scrolled = false
        for scrollView in Self.views(in: box.window.contentView).compactMap({ $0 as? NSScrollView }) {
            guard let document = scrollView.documentView else { continue }
            let point = document.convert(inWindow, from: nil)
            guard document.bounds.contains(point) else { continue }
            scrolled = document.scrollToVisible(NSRect(x: point.x, y: point.y - 40, width: 1, height: 80)) || scrolled
        }
        XCTAssertTrue(scrolled, "no scroll view held \(name)")
        settle(box, seconds: 0.2)
    }

    private static func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    func test_a_refused_key_disables_save_until_its_row_goes() throws {
        try AccessibilityTree.requireServed()
        // Something set, so the section opens; turning it off is the
        // change Save has once the refused row goes.
        let record = try app(delivery: .sideload, advanced: ["thin": true])
        var edit = AppOptionsDraft(app: record)
        edit.edited.thin = false
        edit.edited.infoPlist.rows.append(PlistEntry(key: "CFBundleIdentifier", value: .text("com.example.other")))
        let box = sheet(record, edit: edit)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains("Graft sets this itself: use Keep bundle id."), "\(texts)")
        let held = try saveButton(in: box)
        XCTAssertEqual(held.enabled, false)
        try scrollIntoView(button: "Remove CFBundleIdentifier", in: box)
        try clickButton(named: "Remove CFBundleIdentifier", in: box.window)
        settle(box, seconds: 0.2)
        let gone = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(gone.contains("Graft sets this itself: use Keep bundle id."), "the row is still there")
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
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(AdvancedOptions.versionHelp), "the section is open: \(texts.prefix(8))")
        _ = try saveButton(in: box)
    }
}
