import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// The sheet's words (spec §7.2, §7.3, with the phone tests' and the
/// review's changes): the opening line per TXM reading and signal, what's
/// always said, the first time's disk image, iOS 27, and LiveContainer's
/// exact multitask steps with the tap held back until Graft is watching.
@MainActor
final class OpenWithJITSheetTests: XCTestCase {
    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    private func check(_ line: String) throws -> JITCheckRecord { try JITStoreTests.record(line) }

    /// The top-left corner of `view` as AppKit draws it, in sRGB.
    private static func corner(of view: some View, width: CGFloat) throws -> NSColor {
        let box = hosted(view, width: width)
        settle(box)
        let content = try XCTUnwrap(box.window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        return try XCTUnwrap(picture.colorAt(x: 3, y: 3)?.usingColorSpace(.sRGB), "no corner pixel")
    }

    /// The sheet draws Graft's own background (`Palette.bg`), as every other
    /// sheet does, under words drawn for it: its corner, drawn by AppKit, is
    /// the palette's color drawn the same way, not the window's nor clear.
    func test_the_sheet_draws_graft_s_own_background() throws {
        let line = #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"Example","delivery":"sideload","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
        guard case let .app(app) = try BuildEvent.decode(line: line) else { return XCTFail("not an app") }
        let cli = try ScriptCLI(":", test: self)
        let jit = JITStore(runner: cli.runner, hold: TerminationHold(control: InertControl()), announce: { _ in })
        let sheet = try Self.corner(
            of: OpenWithJITSheet(store: jit, app: app, device: try JITStoreTests.device(), check: nil), width: 520)
        let palette = try Self.corner(of: Palette.bg.frame(width: 40, height: 40), width: 40)
        for (drawn, expected, part) in [(sheet.redComponent, palette.redComponent, "red"),
                                        (sheet.greenComponent, palette.greenComponent, "green"),
                                        (sheet.blueComponent, palette.blueComponent, "blue"),
                                        (sheet.alphaComponent, palette.alphaComponent, "alpha")] {
            XCTAssertEqual(drawn, expected, accuracy: 0.01, "the corner's \(part): \(sheet) against \(palette)")
        }
    }

    func test_the_opening_line_per_device_and_signal() throws {
        func line(_ c: String) throws -> String {
            OpenWithJITSheet.openingLine(check: try check(c), appName: "Example", deviceName: "Example iPhone",
                                         kind: "iPhone")
        }
        XCTAssertEqual(try line(JITStoreTests.checkLine()),
                       "Most apps aren't built to request JIT. If Example wasn't, it opens as usual, without JIT.")
        XCTAssertEqual(try line(JITStoreTests.checkLine(seen: #""legacy""#, tested: "true")),
                       "Example asks for JIT when it needs it. Keep Example iPhone connected until Graft shows "
                       + "JIT is on.")
        // T1: the universal protocol hasn't passed a phone test, so nothing promises it works.
        XCTAssertEqual(try line(JITStoreTests.checkLine(seen: #""universal""#, tested: "false")),
                       "Example asks for JIT in a way Graft hasn't been tested with yet. Graft attempts it "
                       + "and reports the result. Keep Example iPhone connected.")
        XCTAssertEqual(try line(JITStoreTests.checkLine(txm: "null")),
                       "Graft can't tell whether this iPhone requires apps to request JIT, so it waits for "
                       + "Example's request. If none is needed, Example has JIT while Graft waits.")
        XCTAssertEqual(try line(JITStoreTests.checkLine(txm: "false")),
                       "Graft opens Example with JIT. It takes a few seconds.")
    }

    func test_what_s_always_said_and_what_s_said_the_first_time() throws {
        XCTAssertEqual(OpenWithJITSheet.closesLine(appName: "Example"),
                       "Graft closes Example if it's open, then opens it again.")
        let first = OpenWithJITSheet.firstTimeLine(check: try check(JITStoreTests.checkLine()),
                                                   deviceName: "Example iPhone", kind: "iPhone")
        // Spec §7.6's "After" text, word for word.
        XCTAssertEqual(first, "After each restart of Example iPhone, Graft sets up Apple's developer disk image on "
                       + "it. Apple approves it for this iPhone each time, so this Mac must be online. The 18 MB "
                       + "download from GitHub happens once.")
        let mounted = try check(JITStoreTests.checkLine(ddi: "mounted"))
        XCTAssertNil(OpenWithJITSheet.firstTimeLine(check: mounted, deviceName: "Example iPhone", kind: "iPhone"))
        let ios27 = try check(JITStoreTests.checkLine(ios: "27.0", persists: "until-removed", untested: true))
        let line27 = try XCTUnwrap(OpenWithJITSheet.firstTimeLine(check: ios27, deviceName: "Example iPhone",
                                                                  kind: "iPhone"))
        XCTAssertTrue(line27.hasSuffix("It stays on the iPhone until you remove it on this iPhone's page in Graft."))
        XCTAssertEqual(OpenWithJITSheet.untestedLine(check: ios27), "Not tested on iOS 27 yet.")
    }

    func test_livecontainer_s_steps_are_exact_and_the_tap_waits_for_the_watch() {
        XCTAssertEqual(OpenWithJITSheet.title(appName: "Example", livecontainer: true),
                       "Open Example with JIT in LiveContainer")
        XCTAssertEqual(OpenWithJITSheet.multitaskStep(appName: "Example", deviceName: "Example iPhone"),
                       "In LiveContainer on Example iPhone, touch and hold Example, tap Settings, and set "
                       + "Multitask to Yes.")
        XCTAssertEqual(OpenWithJITSheet.tapStep(appName: "Example"),
                       "Click Start watching. When Graft shows that it's watching, tap Example in LiveContainer.")
        // Graft attaches only to a LiveProcess that starts once it watches:
        // one already open is never attached to (the hands-on's D6).
        XCTAssertEqual(OpenWithJITSheet.closeFirstStep(appName: "Example"),
                       "If Example is already open in LiveContainer, close it first: swipe it away in the App "
                       + "Switcher.")
        XCTAssertEqual(OpenWithJITSheet.livecontainerSteps(appName: "Example", deviceName: "Example iPhone"), [
            OpenWithJITSheet.multitaskStep(appName: "Example", deviceName: "Example iPhone"),
            OpenWithJITSheet.closeFirstStep(appName: "Example"),
            OpenWithJITSheet.tapStep(appName: "Example"),
        ], "the sheet's numbered steps, in order: closing it comes before Start watching")
        XCTAssertEqual(OpenWithJITSheet.notYet(appName: "Example"),
                       "Don't tap Example until Graft prompts you.")
        XCTAssertEqual(OpenWithJITSheet.footnote(appName: "Example"),
                       "If another JIT tool opens when you tap Example, go back to LiveContainer.")
        XCTAssertEqual(OpenWithJITSheet.primaryButton(livecontainer: true), "Start watching")
        XCTAssertEqual(OpenWithJITSheet.primaryButton(livecontainer: false), "Open with JIT")
        let before = JITStore.Session(key: .init(app: "example", udid: JITStoreTests.udid), appName: "Example",
                                      deviceName: "Example iPhone", livecontainer: true)
        var watching = before
        watching.phase = .watching
        XCTAssertTrue(OpenWithJITSheet.holdsTheTap(before))
        XCTAssertFalse(OpenWithJITSheet.holdsTheTap(watching))
    }

    func test_the_stop_question() {
        XCTAssertEqual(OpenWithJITSheet.stopTitle, "Stop waiting?")
        XCTAssertEqual(OpenWithJITSheet.stopBody(appName: "Example"),
                       "If Example requests JIT after Graft stops waiting, Example closes.")
        XCTAssertEqual([OpenWithJITSheet.keepWaiting, OpenWithJITSheet.stopButton], ["Keep waiting", "Stop"])
    }

    /// Every button that opens the sheet reads "Open with JIT…" (spec
    /// §7.6): the build card's link and Build options' entry. The sheet's
    /// own confirm button acts at once, so it reads "Open with JIT", with no
    /// "…".
    func test_every_open_with_jit_button_reads_the_same() {
        XCTAssertEqual(JITStore.buttonLabel, "Open with JIT…")
        XCTAssertEqual(JITStore.menuLabel, "Open with JIT…")
        XCTAssertEqual(OpenWithJITSheet.confirmLabel, "Open with JIT")
        XCTAssertEqual(OpenWithJITSheet.primaryButton(livecontainer: false), OpenWithJITSheet.confirmLabel)
        XCTAssertNotEqual(OpenWithJITSheet.primaryButton(livecontainer: false), JITStore.buttonLabel)
    }

    /// The sheet's confirm button, as drawn, for each delivery: Open with
    /// JIT for an app outside LiveContainer, Start watching for one in it;
    /// neither sheet has a button reading "Open with JIT…".
    func test_the_sheets_confirm_button_for_each_delivery() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI(":", test: self)
        let jit = JITStore(runner: cli.runner, hold: TerminationHold(control: InertControl()), announce: { _ in })
        let c = try check(JITStoreTests.checkLine(seen: #""legacy""#, tested: "true"))
        for (delivery, confirm) in [("sideload", "Open with JIT"), ("livecontainer", "Start watching")] {
            let line = #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","#
                + #""tweaks":[],"display_name":"Example","delivery":"\#(delivery)","auto_profile":false,"#
                + #""keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
            guard case let .app(app) = try BuildEvent.decode(line: line) else { return XCTFail("not an app") }
            let box = hosted(OpenWithJITSheet(store: jit, app: app, device: try JITStoreTests.device(), check: c),
                             width: 520)
            settle(box)
            let buttons = try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXButtonRole }.map(\.name)
            XCTAssertTrue(buttons.contains(confirm), "\(delivery): \(buttons)")
            XCTAssertFalse(buttons.contains(JITStore.buttonLabel), "\(delivery): \(buttons)")
            box.window.orderOut(nil)
        }
    }

    /// The disk image paragraph on iOS 27, where the image stays until it's
    /// removed: no "After each restart", which would be untrue there.
    func test_the_disk_image_paragraph_on_ios_27_says_where_it_stays() throws {
        let ios27 = try check(JITStoreTests.checkLine(ios: "27.0", persists: "until-removed", untested: true))
        let line = try XCTUnwrap(OpenWithJITSheet.firstTimeLine(check: ios27, deviceName: "Example iPhone",
                                                                kind: "iPhone"))
        XCTAssertFalse(line.contains("After each restart"), line)
        XCTAssertTrue(line.contains("this Mac must be online"), line)
        XCTAssertTrue(line.contains("The 18 MB download from GitHub happens once."), line)
    }

    /// Spec §7.6: the app-setting line is the title's tooltip, and the TXM
    /// line (the device page's, moved here) is in the sheet.
    func test_the_setting_line_is_the_titles_help_and_the_txm_line_is_in_the_sheet() async throws {
        try AccessibilityTree.requireServed()
        let line = #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"Example","delivery":"sideload","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
        guard case let .app(app) = try BuildEvent.decode(line: line) else { return XCTFail("not an app") }
        let cli = try ScriptCLI(":", test: self)
        let jit = JITStore(runner: cli.runner, hold: TerminationHold(control: InertControl()), announce: { _ in })
        let c = try check(JITStoreTests.checkLine(seen: #""legacy""#, tested: "true"))
        XCTAssertEqual(c.txm, true, "premise")
        let box = hosted(OpenWithJITSheet(store: jit, app: app, device: try JITStoreTests.device(), check: c), width: 520)
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let setting = OpenWithJITSheet.settingLine(appName: "Example")
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains(setting), "the line is a tooltip, not a Text: \(texts)")
        XCTAssertTrue(nodes.contains { $0.help == setting }, "the title carries it: \(nodes.map { $0.help ?? "-" })")
        XCTAssertTrue(texts.contains("This iPhone allows JIT only for apps built to request it."), "\(texts)")
        let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(buttons.contains("Open with JIT"), "\(buttons)")
    }

    func test_the_titles_help_and_the_txm_line_follow_what_the_check_found() throws {
        let legacy = try check(JITStoreTests.checkLine(seen: #""legacy""#, tested: "true"))
        XCTAssertEqual(OpenWithJITSheet.titleHelp(check: legacy, appName: "Example"),
                       OpenWithJITSheet.settingLine(appName: "Example"))
        XCTAssertNil(OpenWithJITSheet.titleHelp(check: try check(JITStoreTests.checkLine()), appName: "Example"),
                     "no request in the app's code: nothing to set")
        XCTAssertNil(OpenWithJITSheet.titleHelp(check: nil, appName: "Example"))
        XCTAssertEqual(OpenWithJITSheet.txmLine(check: legacy, kind: "iPhone"),
                       "This iPhone allows JIT only for apps built to request it.")
        XCTAssertNil(OpenWithJITSheet.txmLine(check: try check(JITStoreTests.checkLine(txm: "false")), kind: "iPhone"))
        XCTAssertNil(OpenWithJITSheet.txmLine(check: try check(JITStoreTests.checkLine(txm: "null")), kind: "iPhone"))
    }

    func test_no_word_names_a_flag() throws {
        let said = [
            OpenWithJITSheet.closesLine(appName: "Example"),
            OpenWithJITSheet.multitaskStep(appName: "Example", deviceName: "Example iPhone"),
            OpenWithJITSheet.closeFirstStep(appName: "Example"),
            OpenWithJITSheet.tapStep(appName: "Example"), OpenWithJITSheet.footnote(appName: "Example"),
            OpenWithJITSheet.settingLine(appName: "Example"), OpenWithJITSheet.notYet(appName: "Example"),
        ]
        XCTAssertFalse(said.contains { $0.contains("--") })
    }

    func test_the_device_section_s_lines() throws {
        let c = try check(JITStoreTests.checkLine())
        XCTAssertEqual(DeviceJITSection.diskImageLine(check: c, kind: "iPhone"),
                       "Developer disk image: not set up. Graft sets it up the first time you open an app with JIT.")
        XCTAssertEqual(DeviceJITSection.diskImageLine(check: try check(JITStoreTests.checkLine(ddi: "mounted")),
                                                      kind: "iPhone"),
                       "Developer disk image: on this iPhone until it restarts")
        XCTAssertEqual(DeviceJITSection.diskImageLine(
            check: try check(JITStoreTests.checkLine(ddi: "mounted", persists: "until-removed")), kind: "iPad"),
                       "Developer disk image: on this iPad until you remove it")
        // The release review: an image mounter Graft couldn't read (`ddi`
        // null) is no answer, so not "not set up".
        let unread = try check(JITStoreTests.checkLine().replacingOccurrences(of: #""ddi":"not-mounted""#,
                                                                              with: #""ddi":null"#))
        XCTAssertNil(unread.ddi, "premise")
        XCTAssertTrue(unread.reachable, "premise: the device was read; only its image wasn't")
        XCTAssertEqual(DeviceJITSection.diskImageLine(check: unread, kind: "iPhone"),
                       "Developer disk image: Graft couldn't read it on this iPhone.")
        XCTAssertFalse(DeviceJITSection.offersRemove(check: unread))
        XCTAssertTrue(DeviceJITSection.offersRemove(check: try check(JITStoreTests.checkLine(
            ddi: "mounted", persists: "until-removed", ours: true))))
        XCTAssertFalse(DeviceJITSection.offersRemove(check: try check(JITStoreTests.checkLine(
            ddi: "mounted", persists: "until-removed", ours: false))))
        XCTAssertFalse(DeviceJITSection.offersRemove(check: try check(JITStoreTests.checkLine(
            ddi: "mounted", persists: "until-restart", ours: true))))
        XCTAssertEqual(DeviceJITSection.removingLine, "Removing the developer disk image…")
    }

    /// iOS 27's disk image Graft set up (by its record and the version the
    /// device reports): one line with the day Graft set it up (D§6.2), and
    /// Remove, whose tooltip carries the Xcode sentence.
    func test_the_device_section_says_when_graft_set_up_the_disk_image_it_offers_to_remove() throws {
        let at = "2026-12-06T18:00:00Z"
        let ours = try check(JITStoreTests.checkLine(ios: "27.0", ddi: "mounted", persists: "until-removed",
                                                     ours: true, setUpAt: at))
        XCTAssertTrue(DeviceJITSection.offersRemove(check: ours))
        let day = DeviceJITSection.setUpDay(try XCTUnwrap(DateHelpers.parseISO8601(at)))
        XCTAssertEqual(DeviceJITSection.diskImageLine(check: ours, kind: "iPhone"),
                       "Developer disk image (set up by Graft on \(day))")
        XCTAssertEqual(DeviceJITSection.removeHelp(kind: "iPhone"),
                       "Remove the developer disk image Graft set up on this iPhone. If Xcode or another tool "
                       + "uses it too, that tool sets it up again when it needs it.")
        // The day, in the reader's locale: "Dec 6" in US English.
        XCTAssertEqual(DeviceJITSection.setUpDay(try XCTUnwrap(DateHelpers.parseISO8601(at)),
                                                 locale: Locale(identifier: "en_US"),
                                                 timeZone: TimeZone(identifier: "UTC")!), "Dec 6")
        // Not Graft's, or a restart takes it off: the plain line, no date.
        XCTAssertEqual(DeviceJITSection.diskImageLine(check: try check(JITStoreTests.checkLine(
            ios: "27.0", ddi: "mounted", persists: "until-removed", ours: false, setUpAt: at)), kind: "iPhone"),
                       "Developer disk image: on this iPhone until you remove it")
        XCTAssertEqual(DeviceJITSection.diskImageLine(check: try check(JITStoreTests.checkLine(
            ddi: "mounted", persists: "until-restart", ours: true, setUpAt: at)), kind: "iPhone"),
                       "Developer disk image: on this iPhone until it restarts")
        // Offered, with no date in Graft's record: the plain line.
        XCTAssertEqual(DeviceJITSection.diskImageLine(check: try check(JITStoreTests.checkLine(
            ios: "27.0", ddi: "mounted", persists: "until-removed", ours: true)), kind: "iPhone"),
                       "Developer disk image: on this iPhone until you remove it")
    }

    /// D§6.2: the device page shows the JIT section only with something to
    /// say. Absent with no session, no disk image of Graft's to remove, one
    /// Graft could read, and a tested iOS; present in each of those four
    /// cases.
    func test_the_device_section_shows_only_with_something_to_say() throws {
        let quiet = try check(JITStoreTests.checkLine(ddi: "mounted"))
        XCTAssertFalse(DeviceJITSection.shows(check: quiet, sessionHere: false))
        XCTAssertTrue(DeviceJITSection.shows(check: quiet, sessionHere: true), "a session on this device")
        XCTAssertTrue(DeviceJITSection.shows(check: try check(JITStoreTests.checkLine(
            ios: "27.0", ddi: "mounted", persists: "until-removed", ours: true)), sessionHere: false),
                      "Graft's disk image, to remove")
        let unread = try check(JITStoreTests.checkLine().replacingOccurrences(of: #""ddi":"not-mounted""#,
                                                                              with: #""ddi":null"#))
        XCTAssertTrue(DeviceJITSection.shows(check: unread, sessionHere: false), "a disk image Graft couldn't read")
        XCTAssertTrue(DeviceJITSection.shows(check: try check(JITStoreTests.checkLine(ddi: "mounted", untested: true)),
                                             sessionHere: false), "an untested iOS")
        XCTAssertFalse(DeviceJITSection.shows(check: try check(JITStoreTests.checkLine(
            ios: "27.0", ddi: "mounted", persists: "until-removed", ours: false)), sessionHere: false),
                       "another tool's disk image: nothing to remove")
    }
}
