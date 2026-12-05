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
                       "On this iPhone, an app can use JIT only if it was built to ask for it, and most apps "
                       + "aren't. If Example wasn't, it opens as usual, without JIT.")
        XCTAssertEqual(try line(JITStoreTests.checkLine(seen: #""legacy""#, tested: "true")),
                       "Example asks for JIT when it needs it. Keep Example iPhone connected until Graft says "
                       + "JIT is on.")
        // T1: the universal protocol hasn't passed a phone test, so nothing promises it works.
        XCTAssertEqual(try line(JITStoreTests.checkLine(seen: #""universal""#, tested: "false")),
                       "Example asks for JIT in a way Graft hasn't been tested with yet. Graft answers it, and "
                       + "says whether it worked. Keep Example iPhone connected.")
        XCTAssertEqual(try line(JITStoreTests.checkLine(txm: "null")),
                       "Graft can't tell whether this iPhone needs apps to ask for JIT, so it waits for Example "
                       + "to ask. If Example doesn't need to ask, it has JIT while Graft waits.")
        XCTAssertEqual(try line(JITStoreTests.checkLine(txm: "false")),
                       "Graft opens Example with JIT. It takes a few seconds.")
    }

    func test_what_s_always_said_and_what_s_said_the_first_time() throws {
        XCTAssertEqual(OpenWithJITSheet.closesLine(appName: "Example"),
                       "Graft closes Example if it's open, then opens it again.")
        let first = OpenWithJITSheet.firstTimeLine(check: try check(JITStoreTests.checkLine()),
                                                   deviceName: "Example iPhone", kind: "iPhone")
        XCTAssertEqual(first, "The first time after Example iPhone restarts, Graft sets up Apple's developer disk "
                       + "image on it. Graft downloads it from GitHub once (about 18 MB), and Apple approves it "
                       + "for this iPhone, so this Mac needs to be online. It stays on the iPhone until it restarts.")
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
                       "Press Start Watching. When Graft says it's watching, tap Example in LiveContainer.")
        // Graft attaches only to a LiveProcess that starts once it watches:
        // one already open is never attached to (the hands-on's D6).
        XCTAssertEqual(OpenWithJITSheet.closeFirstStep(appName: "Example"),
                       "If Example is already open in LiveContainer, close it first: swipe it away in the App "
                       + "Switcher.")
        XCTAssertEqual(OpenWithJITSheet.livecontainerSteps(appName: "Example", deviceName: "Example iPhone"), [
            OpenWithJITSheet.multitaskStep(appName: "Example", deviceName: "Example iPhone"),
            OpenWithJITSheet.closeFirstStep(appName: "Example"),
            OpenWithJITSheet.tapStep(appName: "Example"),
        ], "the sheet's numbered steps, in order: closing it comes before Start Watching")
        XCTAssertEqual(OpenWithJITSheet.notYet(appName: "Example"),
                       "Don't tap Example yet: Graft says when.")
        XCTAssertEqual(OpenWithJITSheet.footnote(appName: "Example"),
                       "If another JIT tool opens when you tap Example, go back to LiveContainer.")
        XCTAssertEqual(OpenWithJITSheet.primaryButton(livecontainer: true), "Start Watching")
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
        XCTAssertEqual(OpenWithJITSheet.stopBody(appName: "Example"), "If Example asks for JIT after Graft lets go, it closes.")
        XCTAssertEqual([OpenWithJITSheet.keepWaiting, OpenWithJITSheet.stopButton], ["Keep Waiting", "Stop"])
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
        XCTAssertEqual(DeviceJITSection.txmLine(check: c, kind: "iPhone"),
                       "This iPhone gives JIT only to apps built to ask for it.")
        XCTAssertEqual(DeviceJITSection.txmLine(check: try check(JITStoreTests.checkLine(txm: "false")), kind: "iPhone"),
                       "Any app Graft installed for debugging can use JIT on this iPhone.")
        XCTAssertEqual(DeviceJITSection.txmLine(check: try check(JITStoreTests.checkLine(txm: "null")), kind: "iPhone"),
                       "Graft can't tell whether this iPhone needs apps to ask for JIT. Graft waits for the app "
                       + "to ask, so it works either way.")
        XCTAssertTrue(DeviceJITSection.offersRemove(check: try check(JITStoreTests.checkLine(
            ddi: "mounted", persists: "until-removed", ours: true))))
        XCTAssertFalse(DeviceJITSection.offersRemove(check: try check(JITStoreTests.checkLine(
            ddi: "mounted", persists: "until-removed", ours: false))))
        XCTAssertFalse(DeviceJITSection.offersRemove(check: try check(JITStoreTests.checkLine(
            ddi: "mounted", persists: "until-restart", ours: true))))
        XCTAssertEqual(DeviceJITSection.removingLine, "Removing the developer disk image…")
    }

    /// iOS 27's disk image Graft set up (by its record and the version the
    /// device reports): Remove, and when Graft set it up, dated as the app
    /// dates a CLI timestamp (`DateHelpers.readable`).
    func test_the_device_section_says_when_graft_set_up_the_disk_image_it_offers_to_remove() throws {
        let at = "2026-01-02T03:04:05Z"
        let ours = try check(JITStoreTests.checkLine(ios: "27.0", ddi: "mounted", persists: "until-removed",
                                                     ours: true, setUpAt: at))
        XCTAssertTrue(DeviceJITSection.offersRemove(check: ours))
        let date = DateHelpers.mediumDateShortTime.string(from: try XCTUnwrap(DateHelpers.parseISO8601(at)))
        XCTAssertEqual(DeviceJITSection.setUpLine(check: ours),
                       "Graft set up this disk image on \(date). If Xcode or another tool uses it too, that tool "
                       + "sets it up again when it needs it.")
        XCTAssertFalse(DeviceJITSection.setUpLine(check: ours)?.contains(at) ?? true, "a date, not the timestamp")
        // Where Remove isn't offered, nothing: not Graft's, or a restart takes it off.
        XCTAssertNil(DeviceJITSection.setUpLine(check: try check(JITStoreTests.checkLine(
            ios: "27.0", ddi: "mounted", persists: "until-removed", ours: false, setUpAt: at))))
        XCTAssertNil(DeviceJITSection.setUpLine(check: try check(JITStoreTests.checkLine(
            ddi: "mounted", persists: "until-restart", ours: true, setUpAt: at))))
        // Offered, with no date in Graft's record: no sentence.
        XCTAssertNil(DeviceJITSection.setUpLine(check: try check(JITStoreTests.checkLine(
            ios: "27.0", ddi: "mounted", persists: "until-removed", ours: true))))
    }
}
