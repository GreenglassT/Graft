import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// One Open with JIT session in the app (spec §7.2, §7.5, with the release
/// review's fixes): the CLI's events become one progress line and one
/// ending, Stop asks first only while a TXM device waits for the app (and
/// asks at window level), Hide keeps it running, and the hold and the quit
/// question know it.
@MainActor
final class JITSessionTests: XCTestCase {
    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    static let udid = JITStoreTests.udid

    private func session(livecontainer: Bool = false) -> JITStore.Session {
        JITStore.Session(key: .init(app: "example", udid: Self.udid), appName: "Example",
                         deviceName: "Example iPhone", livecontainer: livecontainer)
    }

    private func applying(_ lines: [String], to start: JITStore.Session? = nil) throws -> JITStore.Session {
        try lines.reduce(start ?? session()) { s, line in JITStore.applying(try BuildEvent.decode(line: line), to: s) }
    }

    static let attachedTXM = #"{"type":"jit-attached","pid":4242,"process":"app","mode":"wait","txm":true}"#
    static let waiting = #"{"type":"jit-waiting","for":"request"}"#
    static let legacyAsked = #"{"type":"jit-request","kind":"legacy","size":134217728,"ok":true}"#

    func test_each_phase_has_its_line() throws {
        let s = session()
        let lines: [(String, String)] = [
            (#"{"type":"jit-step","step":"connect","status":"start"}"#, "Connecting to Example iPhone…"),
            (#"{"type":"jit-step","step":"ddi","status":"progress","phase":"download","bytes":4100000,"total_bytes":17800000}"#,
             "Downloading the developer disk image (4.1 of 17.8 MB)…"),
            (#"{"type":"jit-step","step":"ddi","status":"start","phase":"approve"}"#,
             "Asking Apple to approve the developer disk image…"),
            (#"{"type":"jit-step","step":"ddi","status":"start","phase":"mount"}"#, "Setting up the developer disk image…"),
            (#"{"type":"jit-step","step":"launch","status":"start"}"#, "Opening Example…"),
            // B4: the tap comes only once the baseline is taken.
            (#"{"type":"jit-step","step":"watch","status":"start"}"#,
             "Watching for Example to start. Tap Example in LiveContainer."),
            (#"{"type":"jit-step","step":"attach","status":"start"}"#, "Turning on JIT…"),
            (Self.waiting, "Waiting for Example to request JIT. Open the part of the app that needs it, such as a "
             + "game or a virtual machine. Keep Example iPhone connected."),
            (#"{"type":"jit-region","size":134217728,"pages":8192,"pages_done":10}"#, "Preparing 134 MB for JIT…"),
            (#"{"type":"jit-stopping","waiting_for_request":true}"#, "Detaching from Example…"),
        ]
        for (line, said) in lines {
            XCTAssertEqual(JITStore.progressLine(try applying([line], to: s)), said, line)
        }
    }

    func test_a_legacy_request_then_the_end_is_done() throws {
        let s = try applying([Self.attachedTXM, Self.waiting, Self.legacyAsked,
                              #"{"type":"jit-end","ok":true,"stopped":false,"asked":true,"regions":1,"let_go_by":"app"}"#])
        XCTAssertEqual(s.ending, .done)
        XCTAssertEqual(JITStore.endingLine(s), "JIT is on for Example until you close it.")
    }

    func test_an_app_that_asked_and_got_no_memory_isn_t_told_jit_is_on() throws {
        let warning = #"{"type":"log","source":"warning","line":"Example iPhone couldn't set aside 16 KB for Example's JIT. Close other apps…"}"#
        let s = try applying([Self.attachedTXM, Self.waiting, warning,
                              #"{"type":"jit-request","kind":"legacy","size":16384,"ok":false}"#,
                              #"{"type":"jit-end","ok":true,"stopped":false,"asked":true,"regions":0,"let_go_by":"app"}"#])
        XCTAssertEqual(JITStore.endingLine(s), "Example iPhone couldn't set aside 16 KB for Example's JIT. Close other apps…")
        let quiet = try applying([Self.attachedTXM, Self.waiting,
                                  #"{"type":"jit-request","kind":"detach","ok":true}"#,
                                  #"{"type":"jit-end","ok":true,"stopped":false,"asked":true,"regions":0,"let_go_by":"app"}"#])
        XCTAssertEqual(JITStore.endingLine(quiet), "Graft detached when Example requested JIT; Example didn't request JIT memory.")
    }

    /// A universal-protocol app is always told first that Graft hasn't been
    /// tested with its way of asking (and an untested iOS is told so at the
    /// start). The ending shows what went wrong after that notice, never
    /// the notice itself.
    func test_the_ending_shows_a_failure_over_an_untested_notice() throws {
        let universal = #"{"type":"log","source":"warning","line":"Graft hasn't been tested yet with apps that ask for JIT the way Example does. Graft attempts it anyway and reports the result."}"#
        let ios = #"{"type":"log","source":"warning","line":"Opening apps with JIT isn't tested on iOS 27 yet. Graft attempts it anyway and reports the result."}"#
        let refused = #"{"type":"log","source":"warning","line":"Example iPhone couldn't set aside 1 MB for Example's JIT. Close other apps on Example iPhone, then open Example with JIT again."}"#
        let end = #"{"type":"jit-end","ok":true,"stopped":false,"asked":true,"regions":0,"let_go_by":"app"}"#
        let failed = try applying([ios, Self.attachedTXM, Self.waiting, universal,
                                   #"{"type":"jit-request","kind":"prepare","size":1048576,"ok":false}"#,
                                   refused, #"{"type":"jit-request","kind":"detach","ok":true}"#, end])
        XCTAssertEqual(failed.warnings.count, 3, "premise: two notices and the failure")
        XCTAssertTrue(failed.warnings.first?.hasPrefix("Opening apps with JIT isn't tested") == true,
                      "premise: the notices come first")
        XCTAssertEqual(JITStore.endingLine(failed), "Example iPhone couldn't set aside 1 MB for Example's JIT. "
                       + "Close other apps on Example iPhone, then open Example with JIT again.")
        // Only a notice: what happened, not the notice.
        let quiet = try applying([ios, Self.attachedTXM, Self.waiting,
                                  #"{"type":"jit-request","kind":"detach","ok":true}"#, end])
        XCTAssertEqual(JITStore.endingLine(quiet), "Graft detached when Example requested JIT; Example didn't request JIT memory.")
    }

    /// The two untested notices end in the contract's hints, which the ending
    /// line looks for; the CLI's words are pinned from the Python side.
    func test_the_untested_notices_end_in_the_contracts_hints() {
        XCTAssertEqual(CLIContract.JIT.universalUntestedHint, "Graft attempts it anyway and reports the result.")
        XCTAssertEqual(CLIContract.JIT.iosUntestedHint, "Graft attempts it anyway and reports the result.")
    }

    func test_an_app_that_keeps_graft_attached_says_so_then_closes() throws {
        var s = try applying([Self.attachedTXM, Self.waiting,
                              #"{"type":"jit-request","kind":"prepare","size":1048576,"ok":true}"#])
        XCTAssertEqual(s.phase, .attachedAfterAsking)
        XCTAssertEqual(JITStore.progressLine(s), "JIT is on. Graft stays connected while Example runs; close "
                       + "the app or click Stop when you're done.")
        s = try applying([#"{"type":"jit-end","ok":true,"stopped":false,"asked":true,"regions":1,"let_go_by":"exit"}"#], to: s)
        XCTAssertEqual(JITStore.endingLine(s), "Example closed.")
    }

    func test_a_stop_before_the_app_asked() throws {
        let s = try applying([Self.attachedTXM, Self.waiting,
                              #"{"type":"jit-stopping","waiting_for_request":true}"#,
                              #"{"type":"jit-end","ok":false,"stopped":true,"asked":false,"let_go_by":"stop"}"#])
        XCTAssertEqual(JITStore.endingLine(s), "Stopped. Graft detached from Example without turning on JIT.")
    }

    func test_an_app_that_closes_without_asking_on_a_txm_device() throws {
        let s = try applying([Self.attachedTXM, Self.waiting,
                              #"{"type":"jit-end","ok":false,"stopped":false,"txm":true,"failure":"app-exited","error":"Example closed before it asked for JIT","hint":"If it closed…"}"#])
        XCTAssertEqual(JITStore.endingLine(s), "Example closed. It may not support JIT on Example iPhone.")
    }

    func test_a_failure_shows_the_cli_s_words() throws {
        let s = try applying([#"{"type":"jit-end","ok":false,"stopped":false,"failure":"already-debugged","error":"Example is still held by an earlier debugging session","hint":"Close Example in the App Switcher and open it again, then try again."}"#])
        XCTAssertEqual(s.ending, .failed(message: "Example is still held by an earlier debugging session",
                                         hint: "Close Example in the App Switcher and open it again, then try again."))
    }

    func test_developer_mode_off_is_a_step_not_a_failure() throws {
        let s = try applying([#"{"type":"jit-end","ok":false,"stopped":false,"next_step":"developer-mode","error":"Developer Mode is off on Example iPhone","hint":"Turn it on."}"#])
        XCTAssertEqual(s.ending, .nextStep(message: "Developer Mode is off on Example iPhone", hint: "Turn it on."))
    }

    func test_stop_asks_first_only_while_a_txm_device_waits_for_the_app() throws {
        XCTAssertTrue(JITStore.asksBeforeStopping(try applying([Self.attachedTXM, Self.waiting])))
        let unknown = #"{"type":"jit-attached","pid":1,"process":"app","mode":"wait","txm":null}"#
        XCTAssertTrue(JITStore.asksBeforeStopping(try applying([unknown, Self.waiting])))
        let asked = try applying([Self.attachedTXM, Self.waiting,
                                  #"{"type":"jit-request","kind":"prepare","size":16384,"ok":true}"#])
        XCTAssertFalse(JITStore.asksBeforeStopping(asked))
        let noTXM = #"{"type":"jit-attached","pid":1,"process":"app","mode":"wait","txm":false}"#
        XCTAssertFalse(JITStore.asksBeforeStopping(try applying([noTXM, Self.waiting])))
    }

    /// The release review's minor item: `finish`, replaying the run's
    /// events, stops at the ending as `apply` does. A warning or a step
    /// after `jit-end` changes nothing.
    func test_a_replay_stops_at_the_ending() throws {
        let events = try [Self.attachedTXM, Self.waiting, Self.legacyAsked,
                          #"{"type":"jit-end","ok":true,"stopped":false,"asked":true,"regions":1,"let_go_by":"app"}"#,
                          #"{"type":"log","source":"warning","line":"A warning after the end."}"#,
                          #"{"type":"jit-step","step":"connect","status":"start"}"#]
            .map { try BuildEvent.decode(line: $0) }
        let everything = events.reduce(session()) { JITStore.applying($1, to: $0) }
        XCTAssertEqual(everything.warnings, ["A warning after the end."], "premise: the reducer alone takes it")
        let replayed = JITStore.replaying(events, onto: session())
        XCTAssertEqual(replayed.ending, .done)
        XCTAssertEqual(replayed.warnings, [])
        XCTAssertNotEqual(replayed.phase, .connecting)
        XCTAssertEqual(JITStore.endingLine(replayed), "JIT is on for Example until you close it.")
    }

    private func store(_ body: String, hold: TerminationHold) throws -> (JITStore, ScriptCLI) {
        let cli = try ScriptCLI(body, test: self)
        return (JITStore(runner: cli.runner, hold: hold, stopGrace: 1), cli)
    }

    func test_a_run_through_the_cli_ends_keeps_its_device_and_lets_the_hold_go() async throws {
        let events = [#"{"type":"jit-step","step":"connect","status":"start"}"#, Self.attachedTXM, Self.waiting,
                      Self.legacyAsked,
                      #"{"type":"jit-end","ok":true,"stopped":false,"asked":true,"regions":1,"let_go_by":"app"}"#]
        let hold = TerminationHold(control: InertControl())
        let (jit, cli) = try store(events.map { "echo '\($0)'" }.joined(separator: "\n"), hold: hold)
        let device = try JITStoreTests.device()
        XCTAssertTrue(jit.start(app: "example", appName: "Example", device: device, livecontainer: false))
        XCTAssertEqual(jit.sheetDevice?.udid, device.udid)  // B7: kept, not looked up again
        XCTAssertTrue(hold.reasons.contains(TerminationHold.openingWithJIT))
        jit.hide()
        XCTAssertEqual(jit.session?.hidden, true)
        await jit.waitForEnd()
        XCTAssertEqual(jit.session?.ending, .done)
        XCTAssertFalse(hold.reasons.contains(TerminationHold.openingWithJIT))
        XCTAssertEqual(cli.argv().first, "--json --jit --app example --device \(Self.udid)")
        XCTAssertFalse(jit.isRunning)
        // S5: the checks are asked again once it's over.
        await eventually({ cli.argv().contains { $0.hasPrefix("--json --jit-check") } }, "the refresh")
    }

    /// Stop, Keep Waiting, then Stop for real, against a stand-in CLI that
    /// answers a SIGTERM the way `--jit` does (S11). The question is asked
    /// with the sheet hidden, at window level (B6).
    func test_stop_asks_keep_waiting_keeps_it_then_stop_stops() async throws {
        let body = #"""
        stopped() { kill $! 2>/dev/null; echo '{"type":"jit-stopping","waiting_for_request":true}'; echo '{"type":"jit-end","ok":false,"stopped":true,"asked":false,"let_go_by":"stop"}'; exit 143; }
        trap stopped TERM
        echo '{"type":"jit-attached","pid":4242,"process":"app","mode":"wait","txm":true}'
        echo '{"type":"jit-waiting","for":"request"}'
        /bin/sleep 30 & wait $!
        """#
        let (jit, _) = try store(body, hold: TerminationHold(control: InertControl()))
        XCTAssertTrue(jit.start(app: "example", appName: "Example", device: try JITStoreTests.device(),
                                livecontainer: false))
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        jit.stop()
        XCTAssertEqual(jit.session?.confirmingStop, true)
        XCTAssertEqual(jit.session?.hidden, true)
        XCTAssertNil(jit.sheetFor)
        jit.keepWaiting()
        XCTAssertEqual(jit.session?.confirmingStop, false)
        XCTAssertNil(jit.session?.ending)
        jit.stop()
        jit.confirmStop()
        await jit.waitForEnd()
        XCTAssertEqual(jit.session?.ending, .stopped(asked: false))
    }

    func test_a_stop_that_ends_with_no_jit_end_is_a_stop() async throws {
        let body = #"""
        trap 'kill $! 2>/dev/null; exit 143' TERM
        echo '{"type":"jit-attached","pid":4242,"process":"app","mode":"wait","txm":false}'
        echo '{"type":"jit-waiting","for":"request"}'
        /bin/sleep 30 & wait $!
        """#
        let (jit, _) = try store(body, hold: TerminationHold(control: InertControl()))
        jit.start(app: "example", appName: "Example", device: try JITStoreTests.device(), livecontainer: false)
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        jit.stop()  // no TXM: no question
        await jit.waitForEnd()
        XCTAssertEqual(jit.session?.ending, .stopped(asked: false))
    }

    func test_quit_anyway_stops_once_and_never_twice() async throws {
        let body = #"""
        trap 'kill $! 2>/dev/null; exit 143' TERM
        echo '{"type":"jit-waiting","for":"request"}'
        /bin/sleep 30 & wait $!
        """#
        let (jit, _) = try store(body, hold: TerminationHold(control: InertControl()))
        jit.start(app: "example", appName: "Example", device: try JITStoreTests.device(), livecontainer: false)
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        jit.quitStop()
        XCTAssertEqual(jit.session?.stopRequested, true)
        jit.quitStop()  // S1: a second Quit Anyway sends nothing more
        await jit.waitForEnd()
        XCTAssertEqual(jit.session?.ending, .stopped(asked: false))
    }

    func test_the_quit_question_names_the_app_only_while_it_s_waited_for() async throws {
        let body = #"""
        trap 'kill $! 2>/dev/null; exit 143' TERM
        echo '{"type":"jit-attached","pid":4242,"process":"app","mode":"wait","txm":true}'
        echo '{"type":"jit-waiting","for":"request"}'
        /bin/sleep 30 & wait $!
        """#
        let hold = TerminationHold(control: InertControl())
        let (jit, _) = try store(body, hold: hold)
        jit.start(app: "example", appName: "Example", device: try JITStoreTests.device(), livecontainer: false)
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        XCTAssertEqual(hold.details, ["If Example requests JIT after Graft quits, Example closes."])
        let question = QuitQuestion(reasons: hold.reasons, details: hold.details)
        XCTAssertEqual(question.title, "Quit while Graft is opening an app with JIT?")
        XCTAssertTrue(question.detail.contains("If Example requests JIT after Graft quits, Example closes."))
        jit.quitStop()
        await jit.waitForEnd()
        XCTAssertEqual(hold.details, [])
        XCTAssertEqual(TerminationHold.activities[TerminationHold.openingWithJIT], "opening an app with JIT")
    }

    /// What the store announces, and when: each moment once.
    func test_what_voiceover_hears() throws {
        let s = session(livecontainer: true)
        var watching = s
        watching.phase = .watching
        XCTAssertEqual(JITStore.announcement(from: s, to: watching), "Tap Example in LiveContainer.")
        XCTAssertNil(JITStore.announcement(from: watching, to: watching), "said once")
        var waiting = s
        waiting.phase = .waiting
        XCTAssertEqual(JITStore.announcement(from: watching, to: waiting), "Waiting for Example to request JIT.")
        var opening = s
        opening.phase = .opening
        XCTAssertNil(JITStore.announcement(from: s, to: opening), "the steps on the way aren't announced")
        var kept = s
        kept.phase = .attachedAfterAsking
        XCTAssertEqual(JITStore.announcement(from: waiting, to: kept), "JIT is on for Example.")
        let done = try applying([Self.attachedTXM, Self.waiting, Self.legacyAsked,
                                 #"{"type":"jit-end","ok":true,"stopped":false,"asked":true,"regions":1,"let_go_by":"app"}"#])
        XCTAssertEqual(JITStore.announcement(from: waiting, to: done), "JIT is on for Example until you close it.")
        XCTAssertNil(JITStore.announcement(from: done, to: done))
        let failed = try applying([#"{"type":"jit-end","ok":false,"stopped":false,"failure":"already-debugged","error":"Example is still held by an earlier debugging session","hint":"Close it."}"#])
        XCTAssertEqual(JITStore.announcement(from: s, to: failed), "Example is still held by an earlier debugging session")
    }

    @MainActor private final class Heard { var lines: [String] = [] }

    func test_a_run_announces_the_tap_then_its_ending_once() async throws {
        let body = #"""
        trap 'kill $! 2>/dev/null; exit 143' TERM
        echo '{"type":"jit-step","step":"connect","status":"start"}'
        echo '{"type":"jit-step","step":"watch","status":"start"}'
        /bin/sleep 30 & wait $!
        """#
        let heard = Heard()
        let cli = try ScriptCLI(body, test: self)
        let jit = JITStore(runner: cli.runner, hold: TerminationHold(control: InertControl()), stopGrace: 1,
                           announce: { heard.lines.append($0) })
        jit.start(app: "example", appName: "Example", device: try JITStoreTests.device(), livecontainer: true)
        await eventually({ heard.lines == ["Tap Example in LiveContainer."] }, "the tap")
        jit.quitStop()
        await jit.waitForEnd()
        XCTAssertEqual(heard.lines, ["Tap Example in LiveContainer.",
                                     "Stopped. Graft detached from Example without turning on JIT."])
    }

    // MARK: On screen

    /// A stand-in `--jit` waiting on a device where apps must ask, until a
    /// Stop (SIGTERM), which it answers as `--jit` does.
    private static let waitingForTheApp = #"""
    stopped() { kill $! 2>/dev/null; echo '{"type":"jit-stopping","waiting_for_request":true}'; echo '{"type":"jit-end","ok":false,"stopped":true,"asked":false,"let_go_by":"stop"}'; exit 143; }
    trap stopped TERM
    echo '{"type":"jit-attached","pid":4242,"process":"app","mode":"wait","txm":true}'
    echo '{"type":"jit-waiting","for":"request"}'
    /bin/sleep 30 & wait $!
    """#

    private static func app() throws -> AppRecord {
        let line = #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"Example","delivery":"sideload","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
        guard case let .app(record) = try BuildEvent.decode(line: line) else { throw CocoaError(.coderReadCorrupt) }
        return record
    }

    /// The pane's session line, from the store, as `AppDetailView` shows it.
    private struct SessionLineHarness: View {
        @ObservedObject var store: JITStore

        var body: some View {
            if let s = store.session { JITSessionLine(store: store, session: s) }
        }
    }

    /// The sheet over a view, and the Stop question at the window's root, as
    /// `AppDetailView` and `ContentView` place them (B6).
    private struct SheetAndQuestionHarness: View {
        @ObservedObject var store: JITStore
        let app: AppRecord
        let device: DeviceRecord

        var body: some View {
            Text("The app's pane")
                .frame(width: 640, height: 420)
                .sheet(isPresented: Binding(
                    get: { store.sheetFor?.app == app.name },
                    set: { if !$0, store.sheetFor?.app == app.name { store.hide() } }
                )) {
                    OpenWithJITSheet(store: store, app: app, device: device, check: nil)
                }
                .modifier(JITStopQuestion(store: store))
        }
    }

    /// The button the accessibility tree names `name`, and its frame on
    /// screen (top-left based, as the Accessibility API gives it).
    private static func button(_ name: String, in window: NSWindow) throws -> CGRect {
        let nodes = try AccessibilityTree.nodes(in: window)
        let node = try XCTUnwrap(nodes.first {
            $0.role == kAXButtonRole && $0.name == name
        }, "no \(name) button")
        return try XCTUnwrap(AccessibilityTree.frame(of: node), "\(name) has no frame")
    }

    /// Click `name` in `sheet` through the sheet's own event pipeline. A
    /// sheet is its window's child in the accessibility tree, so it's found
    /// in `window`'s.
    private static func press(_ name: String, inSheet sheet: NSWindow, of window: NSWindow) throws {
        let onScreen = try button(name, in: window)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        sheet.makeKey()
        click(at: NSPoint(x: onScreen.midX - sheet.frame.minX,
                          y: (primaryHeight - onScreen.midY) - sheet.frame.minY), in: sheet)
    }

    /// What a sheet over a window says: its text fields and its buttons, as
    /// AppKit draws a SwiftUI confirmation (`NSAlert`).
    private static func words(in sheet: NSWindow) -> [String] {
        func walk(_ view: NSView?) -> [String] {
            guard let view else { return [] }
            var said: [String] = []
            if let field = view as? NSTextField { said.append(field.stringValue) }
            if let button = view as? NSButton { said.append(button.title) }
            return said + view.subviews.flatMap(walk)
        }
        return walk(sheet.contentView)
    }

    /// VoiceOver reaches the pane's session line's Show and Stop one at a
    /// time: each is a button of its own, which a press reaches, beside the
    /// line it reads (spec §7.5).
    func test_the_session_line_s_show_and_stop_are_each_a_button() async throws {
        try AccessibilityTree.requireServed()
        let (jit, _) = try store(Self.waitingForTheApp, hold: TerminationHold(control: InertControl()))
        XCTAssertTrue(jit.start(app: "example", appName: "Example", device: try JITStoreTests.device(),
                                livecontainer: false))
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        jit.hide()
        let box = hosted(SessionLineHarness(store: jit), width: 520)
        settle(box)

        let nodes = try AccessibilityTree.nodes(in: box.window)
        let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertEqual(buttons.filter { ["Show", "Stop"].contains($0) }.sorted(), ["Show", "Stop"],
                       "Show and Stop are two buttons: \(nodes.map { "\($0.role) \($0.name)" })")
        let line = JITStore.progressLine(try XCTUnwrap(jit.session))
        XCTAssertTrue(nodes.contains { ($0.value as? String) == line || $0.name == line },
                      "the line is read: \(nodes.map { "\($0.role) \($0.name) \($0.value ?? "")" })")

        try clickButton(named: "Stop", in: box.window)
        await eventually({ jit.session?.confirmingStop == true }, "Stop, pressed on its own, asks first")
        jit.keepWaiting()
        try clickButton(named: "Show", in: box.window)
        await eventually({ jit.sheetFor == jit.session?.key && jit.session?.hidden == false },
                         "Show, pressed on its own, brings the sheet back")
        jit.quitStop()
        await jit.waitForEnd()
    }

    /// The sheet's Stop while the app is waited for: the sheet goes, and
    /// "Stop waiting?" comes up over the window as it goes, asked at window
    /// level (B6), not lost behind the sheet's exit. Keep Waiting keeps it.
    func test_the_sheet_s_stop_brings_the_question_up_as_the_sheet_goes() async throws {
        try AccessibilityTree.requireServed()
        let (jit, _) = try store(Self.waitingForTheApp, hold: TerminationHold(control: InertControl()))
        let device = try JITStoreTests.device()
        let box = hosted(SheetAndQuestionHarness(store: jit, app: try Self.app(), device: device),
                         size: NSSize(width: 640, height: 420))
        XCTAssertTrue(jit.start(app: "example", appName: "Example", device: device, livecontainer: false))
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        await eventually({ box.window.attachedSheet != nil }, "the sheet never opened")
        let sheet = try XCTUnwrap(box.window.attachedSheet)
        settle(box, seconds: 0.5)

        try Self.press(OpenWithJITSheet.stopButton, inSheet: sheet, of: box.window)
        await eventually({ jit.session?.confirmingStop == true }, "the sheet's Stop asks first")
        // Read as AppKit draws it (an `NSAlert`'s fields) or, whatever draws
        // it, off the accessibility tree, where a sheet is its window's child.
        func says(_ text: String, _ over: NSWindow) -> Bool {
            Self.words(in: over).contains(text)
                || ((try? AccessibilityTree.nodes(in: box.window)) ?? []).contains {
                    ($0.value as? String) == text || $0.name == text
                }
        }
        var asked: NSWindow?
        let deadline = Date().addingTimeInterval(5)
        while asked == nil, Date() < deadline {
            if let over = box.window.attachedSheet, over !== sheet, says(OpenWithJITSheet.stopTitle, over) {
                asked = over
            } else {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        let question = try XCTUnwrap(asked, "\"Stop waiting?\" never came up over the window within 5 s; "
                                     + "over it now: \(box.window.attachedSheet.map { Self.words(in: $0) } ?? ["nothing"])")
        XCTAssertTrue(says(OpenWithJITSheet.stopBody(appName: "Example"), question), "\(Self.words(in: question))")
        if let keep = Self.views(NSButton.self, in: question.contentView).first(where: {
            $0.title == OpenWithJITSheet.keepWaiting
        }) {
            keep.performClick(nil)
        } else {
            try Self.press(OpenWithJITSheet.keepWaiting, inSheet: question, of: box.window)
        }
        await eventually({ box.window.attachedSheet == nil }, "the question never went")
        XCTAssertEqual(jit.session?.confirmingStop, false)
        XCTAssertNil(jit.session?.ending, "still waiting")
        jit.quitStop()
        await jit.waitForEnd()
    }

    private static func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    // MARK: The pane

    /// `--devices`' line for the device `JITStoreTests.checkLine` is about,
    /// the default, on `connection` ("USB" or "Network").
    private static func deviceLine(connection: String = "USB") -> String {
        #"{"type":"device","udid":"\#(udid)","name":"Example iPhone","model":"iPhone16,1","ios_version":"26.1","connection_type":"\#(connection)","livecontainer_bundle_id":null,"is_default":true}"#
    }

    /// `devices` loaded with `lines`, through `/bin/sh`.
    private static func load(_ devices: DevicesStore, _ lines: [String]) async throws {
        let listing = (lines + [#"{"type":"devices-end","count":\#(lines.count),"failed":0}"#])
            .map { "'\($0)'" }.joined(separator: " ")
        _ = try await devices.load(argsOverride: ["-c", "printf '%s\\n' \(listing)"])
    }

    /// A stand-in graft for the pane: `--jit-check` answers `check`, and
    /// `--jit` waits for the app to ask until a Stop.
    private func paneJIT(check: String) throws -> (JITStore, ScriptCLI) {
        try store("""
            case "$*" in
              *--jit-check*) echo '\(check)'; exit 0 ;;
            esac
            trap 'kill $! 2>/dev/null; exit 143' TERM
            echo '{"type":"jit-waiting","for":"request"}'
            /bin/sleep 30 & wait $!
            """, hold: TerminationHold(control: InertControl()))
    }

    /// example's pane over `jit`, with `devices` (loaded) and `config`,
    /// whose own CLI is `/bin/sh` and answers nothing.
    private func pane(_ jit: JITStore, devices: DevicesStore, config: ConfigStore) throws -> Hosted {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let view = AppDetailView(
            app: try Self.app(), runner: sh, store: config,
            artwork: ArtworkStore(runner: sh), devices: devices,
            tweaksStore: TweaksStore(runner: sh), staged: StagedIPAStore(runner: sh),
            appStore: AppStoreStore(runner: sh, shell: NoAdminShell()),
            liveContainer: LiveContainerStore(runner: sh), settings: SettingsStore(runner: sh),
            showSettings: { _ in }, playCover: .inert, jit: jit
        )
        let h = hosted(view, size: NSSize(width: 1200, height: 800))
        settle(h)
        return h
    }

    private func makeConfig() -> ConfigStore {
        ConfigStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")), cliArgs: ["-c", ":"],
                    notify: { _ in }, hold: TerminationHold(control: InertControl()))
    }

    private static func checks(_ cli: ScriptCLI) -> Int {
        cli.argv().filter { $0 == "--json --jit-check --app example --device \(udid)" }.count
    }

    /// The release review's tests to add: the header's Open with JIT,
    /// pressed, opens the sheet for this app on the bar's device.
    func test_the_pane_s_button_opens_the_sheet() async throws {
        try AccessibilityTree.requireServed()
        let (jit, _) = try paneJIT(check: JITStoreTests.checkLine(txm: "false"))
        let devices = DevicesStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        try await Self.load(devices, [Self.deviceLine()])
        let h = try pane(jit, devices: devices, config: makeConfig())
        await eventually({ jit.check(app: "example", udid: Self.udid) != nil }, "the pane's check")
        settle(h)
        XCTAssertEqual(JITStore.placement(check: jit.check(app: "example", udid: Self.udid)), .header, "premise")

        try clickButton(named: JITStore.buttonLabel, in: h.window)

        await eventually({ jit.sheetFor == JITStore.Key(app: "example", udid: Self.udid) }, "the press opens it")
        await eventually({ h.window.attachedSheet != nil }, "the sheet never came up over the pane")
        XCTAssertEqual(jit.sheetDevice?.udid, Self.udid)
        XCTAssertNil(jit.session, "nothing runs until the sheet's own button")
        jit.dismiss()
    }

    /// The release review's tests to add: Build options' Open with JIT…,
    /// pressed, closes the popover and opens the sheet.
    func test_the_build_options_entry_opens_the_sheet() async throws {
        try AccessibilityTree.requireServed()
        let (jit, _) = try paneJIT(check: JITStoreTests.checkLine(txm: "null"))
        let devices = DevicesStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        try await Self.load(devices, [Self.deviceLine()])
        let h = try pane(jit, devices: devices, config: makeConfig())
        await eventually({ jit.check(app: "example", udid: Self.udid) != nil }, "the pane's check")
        settle(h)
        XCTAssertEqual(JITStore.placement(check: jit.check(app: "example", udid: Self.udid)), .buildOptions,
                       "premise")

        try clickButton(named: "Build options", in: h.window)
        var popover: NSWindow?
        await eventually({
            popover = NSApp.windows.first { $0 !== h.window && $0.isVisible && $0.className.contains("Popover") }
            return popover != nil
        }, "Build options never opened")
        let over = try XCTUnwrap(popover)
        settle(h, seconds: 0.5)
        try Self.press(JITStore.menuLabel, inPopover: over, of: h.window)

        await eventually({ jit.sheetFor == JITStore.Key(app: "example", udid: Self.udid) }, "the press opens it")
        await eventually({ h.window.attachedSheet != nil }, "the sheet never came up over the pane")
        jit.dismiss()
    }

    /// Click `name` in the popover `over` shows over `window`, through the
    /// popover's own window. A popover is its window's child in the
    /// accessibility tree, so it's found in `window`'s.
    private static func press(_ name: String, inPopover over: NSWindow, of window: NSWindow) throws {
        let onScreen = try button(name, in: window)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        over.makeKey()
        click(at: NSPoint(x: onScreen.midX - over.frame.minX,
                          y: (primaryHeight - onScreen.midY) - over.frame.minY), in: over)
    }

    /// The release review: the pane asks again when its device moves
    /// between the cable and Wi-Fi (it keeps its udid), so the reason
    /// follows the cable.
    func test_the_pane_asks_again_when_its_device_s_cable_changes() async throws {
        let (jit, cli) = try paneJIT(check: JITStoreTests.checkLine(txm: "false"))
        let devices = DevicesStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        try await Self.load(devices, [Self.deviceLine(connection: "USB")])
        let h = try pane(jit, devices: devices, config: makeConfig())
        await eventually({ Self.checks(cli) == 1 }, "the pane's first check")
        try await Self.load(devices, [Self.deviceLine(connection: "Network")])
        XCTAssertEqual(devices.devices.first?.connectionType, .network, "premise")
        settle(h)
        await eventually({ Self.checks(cli) == 2 }, "asked again on Wi-Fi")
    }

    /// The release review: a build starting asks nothing (it would race a
    /// session for nothing to learn); one ending asks again, so a Build &
    /// Install that just finished is seen (S5).
    func test_the_pane_asks_again_when_a_build_ends_not_when_one_starts() async throws {
        let (jit, cli) = try paneJIT(check: JITStoreTests.checkLine(txm: "false"))
        let devices = DevicesStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        try await Self.load(devices, [Self.deviceLine()])
        let config = makeConfig()
        let h = try pane(jit, devices: devices, config: config)
        await eventually({ Self.checks(cli) == 1 }, "the pane's first check")
        XCTAssertTrue(config.launchBuild(appName: "bravo", delivery: .sideload) {})
        XCTAssertEqual(config.buildingApp, "bravo", "premise: the slot is held")
        settle(h, seconds: 1)
        XCTAssertEqual(Self.checks(cli), 1, "a build starting asks nothing")
        config.endBuild(appName: "bravo")
        settle(h)
        await eventually({ Self.checks(cli) == 2 }, "asked again once it ended")
    }
}
