import AppKit
import SwiftUI
import XCTest
@testable import Graft

// Day 7 for a free Apple ID's Apple TV app (spec §5.6): each install's profile
// expiry on the Apple TV page with Re-sign, the hourly loop that re-signs an
// app right after its profile ends, and the loop's wake.
//
// Every command goes to a stand-in `graft` (`ScriptCLI`): nothing reaches
// Xcode, a TV or the real config. Every date is derived from the clock the
// test hands the store.

@MainActor
final class XcodeTVExpiryTests: XCTestCase {
    private typealias F = XcodeTVFixture

    private static let tvA = "0000XXXX-XXXXXXXXXXXXXX0A"
    private static let tvB = "0000XXXX-XXXXXXXXXXXXXX0B"

    /// A calendar that doesn't depend on the Mac's zone.
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }

    /// Today at noon in `calendar`, from the clock.
    private static var noon: Date {
        calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    }

    private static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// One `delivery-state` line, with `profile_expires` when `expires` is given.
    private static func stateLine(_ app: String, expires: Date?) -> String {
        let stamp = expires.map { #","profile_expires":"\#(iso($0))""# } ?? ""
        return #"{"type":"delivery-state","app":"\#(app)","kind":"current","summary":"Up to date with the last delivery.","reasons":[],"pushed_at":null\#(stamp)}"#
    }

    /// A stand-in `graft`: `--delivery-state --device <tv>` prints each of
    /// `states[tv]`; `--resign-tv` succeeds, or exits 7 with `failure`.
    private func cli(states: [String: [String]], failure: String? = nil) throws -> ScriptCLI {
        let arms = states.map { tv, lines in
            "*\" --delivery-state --device \(tv)\"*) " + lines.map { "printf '%s\\n' '\($0)';" }.joined(separator: " ") + " ;;"
        }.joined(separator: "\n")
        // (A single quote in the sentence is closed, escaped and opened again.)
        let resign = failure.map {
            "printf 'error: %s\\n' '\($0.replacingOccurrences(of: "'", with: "'\\''"))' >&2; exit 7"
        } ?? "exit 0"
        return try ScriptCLI(#"""
        case "$*" in
        \#(arms)
        *" --resign-tv "*) \#(resign) ;;
        esac
        exit 0
        """#, test: self)
    }

    private func resignRuns(_ cli: ScriptCLI) -> [String] {
        cli.argv().filter { $0.contains("--resign-tv") }
    }

    // MARK: The words

    /// The CLI's `expiry_text` cases, the same table: calendar days in the
    /// zone, normal until the profile ends, amber after.
    func testExpiryTextMirrorsTheCLIsCases() {
        let calendar = Self.calendar
        let now = Self.noon
        func ends(inDays days: Int) -> Date {
            calendar.date(bySettingHour: 6, minute: 0, second: 0,
                          of: calendar.date(byAdding: .day, value: days, to: now)!)!
        }
        for (days, text) in [(3, "Expires in 3 days"), (2, "Expires in 2 days"), (1, "Expires in 1 day")] {
            let got = XcodeTVExpiry.text(expires: ends(inDays: days), now: now, calendar: calendar)
            XCTAssertEqual(got.text, text)
            XCTAssertEqual(got.tone, .normal)
        }
        let today = XcodeTVExpiry.text(expires: now.addingTimeInterval(3 * 3600), now: now, calendar: calendar)
        XCTAssertEqual(today.text, "Expires today")
        XCTAssertEqual(today.tone, .normal)
        let past = XcodeTVExpiry.text(expires: now.addingTimeInterval(-60), now: now, calendar: calendar)
        XCTAssertEqual(past.text, "Stopped opening. Re-sign to fix.")
        XCTAssertEqual(past.tone, .amber)
        // Amber only once the profile has ended, not a minute before.
        XCTAssertEqual(XcodeTVExpiry.text(expires: now.addingTimeInterval(60), now: now, calendar: calendar).tone, .normal)
        XCTAssertTrue(XcodeTVExpiry.isExpired(now, now: now))
        XCTAssertFalse(XcodeTVExpiry.isExpired(now.addingTimeInterval(1), now: now))
    }

    func testTheSevenDayLineAndButtonWords() {
        XCTAssertEqual(XcodeTVExpiry.sevenDayLine,
                       "Free profiles last 7 days. When one ends, Graft re-signs that app the next time Graft is open "
                       + "and can reach the TV.")
        XCTAssertEqual(XcodeTVExpiry.resignLabel, "Re-sign")
        XCTAssertEqual(CLIContract.Flag.resignTV, "--resign-tv")
        XCTAssertTrue(CLIContract.Flag.all.contains(CLIContract.Flag.resignTV))
    }

    func testDeliveryStateCarriesTheExpiryOnlyWhenTheCLISaysIt() throws {
        let ends = Self.noon.addingTimeInterval(86_400)
        guard case let .deliveryState(with)? = Self.stateLine("tv", expires: ends).buildEvents().first,
              case let .deliveryState(without)? = Self.stateLine("tv", expires: nil).buildEvents().first
        else { return XCTFail("delivery-state didn't decode") }
        XCTAssertEqual(with.profileExpiresDate, ends)
        XCTAssertNil(without.profileExpiresDate)
    }

    // MARK: The loop

    func testLoopWakesTwoMinutesAfterTheEarliestExpiry() async throws {
        let now = Self.noon
        func wake(_ expiries: [TimeInterval]) async throws -> TimeInterval {
            let lines = expiries.enumerated().map { Self.stateLine("app\($0.offset)", expires: now.addingTimeInterval($0.element)) }
            let cli = try cli(states: [Self.tvA: lines])
            let store = F.store(cli, clock: { now })
            await store.loadExpiries(tvs: [Self.tvA])
            return store.nextResignWake(now: now)
        }
        let none = try await wake([])
        let tenMinutes = try await wake([600, 3 * 3600])
        let threeHours = try await wake([3 * 3600])
        let justEnded = try await wake([-100])
        let tried = try await wake([-200])
        XCTAssertEqual(none, 3600, "no expiries: the hour")
        XCTAssertEqual(tenMinutes, 720, "2 minutes after the earliest, 10 minutes ahead")
        XCTAssertEqual(threeHours, 3600, "farther than an hour: the hour")
        XCTAssertEqual(justEnded, 30, "its wake is 20 s away: the floor")
        XCTAssertEqual(tried, 3600, "its wake has passed: the hour covers a retry")
    }

    /// Whether a TV answers is `--resign-tv`'s to find out as it runs, not the
    /// window's device list, which is read only while the window is in front:
    /// each app whose profile ended is tried, on every TV, and no other.
    func testHourlyResignTriesEachEndedAppOnEveryTV() async throws {
        let now = Self.noon
        let cli = try cli(states: [
            Self.tvA: [Self.stateLine("ended", expires: now.addingTimeInterval(-60)),
                       Self.stateLine("live", expires: now.addingTimeInterval(60)),
                       Self.stateLine("paid", expires: nil)],
            Self.tvB: [Self.stateLine("ended", expires: now.addingTimeInterval(-3600))],
        ])
        let store = F.store(cli, clock: { now })
        await store.loadExpiries(tvs: [Self.tvA, Self.tvB])
        XCTAssertEqual(store.expiries.count, 3, "premise: the paid install has no expiry")

        await store.resignDueApps(busy: false)

        XCTAssertEqual(resignRuns(cli), ["--json --resign-tv ended --device \(Self.tvA) --if-installed",
                                         "--json --resign-tv ended --device \(Self.tvB) --if-installed"],
                       "only the apps whose profile ended, one at a time, in order")
    }

    func testHourlyResignWaitsWhileBusy() async throws {
        let now = Self.noon
        let cli = try cli(states: [Self.tvA: [Self.stateLine("ended", expires: now.addingTimeInterval(-60))]])
        let store = F.store(cli, clock: { now })
        await store.loadExpiries(tvs: [Self.tvA])

        await store.resignDueApps(busy: true)
        XCTAssertEqual(resignRuns(cli), [], "a build or an update holds the slot")

        await store.resignDueApps(busy: false)
        XCTAssertEqual(resignRuns(cli).count, 1)
    }

    /// The loop covers a free Apple ID's paired TVs, and is keyed on them and
    /// the account alone: a TV that stops answering, or an iPhone plugged in,
    /// doesn't start it again (which canceled a re-sign halfway).
    func testTheLoopsScopeIsTheAccountAndThePairedTVsOnly() throws {
        let tv = try F.device(F.tvLine)
        let away = try F.device(F.tvLine.replacingOccurrences(of: #""reachable":true"#, with: #""reachable":false"#))
        let other = try F.device(F.tvLine.replacingOccurrences(of: "XXXXXXXXXXXXXX0A", with: "XXXXXXXXXXXXXX0B"))
        let phone = try F.device(F.phoneLine)
        XCTAssertNil(ContentView.resignScope(account: .paid, devices: [tv]))
        XCTAssertNil(ContentView.resignScope(account: .free, devices: [phone]))
        let scope = ContentView.resignScope(account: .free, devices: [tv, other])
        XCTAssertEqual(scope?.tvs, [F.tv, "0000XXXX-XXXXXXXXXXXXXX0B"])
        XCTAssertEqual(ContentView.resignScope(account: .free, devices: [away, other]), scope,
                       "a TV that stopped answering")
        XCTAssertEqual(ContentView.resignScope(account: .free, devices: [phone, other, tv]), scope,
                       "an iPhone plugged in, and the list in another order")
        XCTAssertNotEqual(ContentView.resignScope(account: .free, devices: [tv]), scope,
                          "a TV paired or forgotten does")
    }

    /// A slot a build, a device check or an update let go runs a pass; one a
    /// re-sign let go doesn't: it would try again at once what just failed.
    func testAFreedSlotRunsAPassOnlyAfterABuildACheckOrAnUpdate() {
        typealias B = ConfigStore.Busy
        for previous in [B.building("a"), .checking("a"), .updating(["a"]), .reinstalling("a")] {
            XCTAssertTrue(ContentView.resignsWhenFreed(from: previous, to: nil), "\(previous)")
        }
        XCTAssertFalse(ContentView.resignsWhenFreed(from: .resigning("a"), to: nil))
        XCTAssertFalse(ContentView.resignsWhenFreed(from: nil, to: .building("a")))
        XCTAssertFalse(ContentView.resignsWhenFreed(from: .building("a"), to: .updating(["a"])))
        XCTAssertFalse(ContentView.resignsWhenFreed(from: nil, to: nil))
    }

    // MARK: The row

    func testResignFailureShowsOnTheRowNotAsAnAlert() async throws {
        let now = Self.noon
        let sentence = "Xcode didn't make a new profile yet. Graft tries again within the hour."
        let cli = try cli(states: [Self.tvA: [Self.stateLine("ended", expires: now.addingTimeInterval(-60))]],
                          failure: sentence)
        let store = F.store(cli, clock: { now })
        await store.loadExpiries(tvs: [Self.tvA])

        await store.resignDueApps(busy: false)

        let row = try XCTUnwrap(store.rowExpiry(app: "ended", tv: Self.tvA, now: now, calendar: Self.calendar))
        XCTAssertEqual(row.message, sentence, "the CLI's sentence, on the row")
        XCTAssertFalse(row.resigning)
        XCTAssertEqual(row.tone, .amber)
        XCTAssertNotNil(store.expiries.first, "the old date stays: the app still says it stopped")
        // Pressing it again clears the message while it runs, and a pass that
        // works reads the dates again.
        XCTAssertNil(store.saveFailure, "no setup failure either")
        XCTAssertNil(store.checkFailure)
    }

    func testRowShowsExpiryAndResign() async throws {
        try AccessibilityTree.requireServed()
        let now = Self.noon
        let app = try F.app(platform: "tvos", name: "tv")
        let live = XcodeTVRowExpiry(text: "Expires in 3 days", tone: .normal, resigning: false, message: nil)
        let ended = XcodeTVRowExpiry(text: XcodeTVExpiry.stopped, tone: .amber, resigning: false,
                                     message: "Xcode didn't make a new profile yet. Graft tries again within the hour.")
        // Amber only once expired: the store's rows say so.
        let cli = try cli(states: [Self.tvA: [Self.stateLine("tv", expires: now.addingTimeInterval(3 * 86_400))]])
        let store = F.store(cli, clock: { now })
        await store.loadExpiries(tvs: [Self.tvA])
        XCTAssertEqual(store.rowExpiry(app: "tv", tv: Self.tvA, now: now, calendar: Self.calendar)?.tone, .normal)
        XCTAssertEqual(store.rowExpiry(app: "tv", tv: Self.tvA, now: now.addingTimeInterval(4 * 86_400),
                                       calendar: Self.calendar)?.tone, .amber)
        XCTAssertNil(store.rowExpiry(app: "other", tv: Self.tvA, now: now), "no recorded expiry, no line")

        for (row, words) in [(live, [live.text]), (ended, [ended.text, ended.message!])] {
            var pressed: [String] = []
            let section = DeviceAppsSection(
                apps: [app], readout: .ready([:]), kind: "Apple TV", artwork: ArtworkStore(runner: cli.runner),
                expiries: ["tv": row], onResign: { pressed.append($0) }
            ).padding(Metrics.paneGutter)
            let box = hosted(section, width: 520)
            settle(box)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let shown = nodes.compactMap { ($0.value as? String) ?? $0.title }
            for word in words + [XcodeTVExpiry.sevenDayLine] {
                XCTAssertTrue(shown.contains(word), "no \(word): \(shown)")
            }
            try clickButton(named: XcodeTVExpiry.resignLabel, in: box.window)
            settle(box, seconds: 0.2)
            XCTAssertEqual(pressed, ["tv"], "Re-sign names the app")
        }

        // With none recorded: no 7-day line, no button.
        let plain = hosted(DeviceAppsSection(apps: [app], readout: .ready([:]), kind: "Apple TV",
                                             artwork: ArtworkStore(runner: cli.runner)), width: 520)
        settle(plain)
        let nodes = try AccessibilityTree.nodes(in: plain.window)
        XCTAssertFalse(nodes.contains { ($0.value as? String) == XcodeTVExpiry.sevenDayLine })
        XCTAssertFalse(nodes.contains { $0.role == kAXButtonRole && $0.name == XcodeTVExpiry.resignLabel })
    }

    // MARK: Quit, a freed slot and overlap

    /// A stand-in `graft` whose `--delivery-state` prints the file `state`, and whose
    /// `--resign-tv` waits while the file `block` exists, then fails if `fail` does,
    /// prints the file `away` if it's there (the TV didn't answer), or the file `gone`
    /// (the TV doesn't have the app), and otherwise leaves the file `done`.
    /// `--xcode-tv-status` prints the file `status`, or with none fails as a devicectl
    /// that timed out would.
    private func stateful(_ lines: [String]) throws -> (cli: ScriptCLI, dir: URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "resign_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try setState(lines, in: dir)
        let cli = try ScriptCLI(#"""
        d='\#(dir.path)'
        case "$*" in
          *" --delivery-state --device "*) cat "$d/state" ;;
          *" --xcode-tv-status"*)
            if [ -e "$d/status" ]; then cat "$d/status"; printf '\n'
            else printf 'error: Graft couldn'"'"'t read Xcode'"'"'s device list.\n' >&2; exit 1; fi ;;
          *" --resign-tv "*)
            while [ -e "$d/block" ]; do sleep 0.05; done
            if [ -e "$d/fail" ]; then printf 'error: nope\n' >&2; exit 7; fi
            if [ -e "$d/away" ]; then cat "$d/away"; exit 0; fi
            if [ -e "$d/gone" ]; then cat "$d/gone"; exit 0; fi
            : > "$d/done" ;;
        esac
        exit 0
        """#, test: self)
        return (cli, dir)
    }

    /// What `--resign-tv` says of a TV that didn't answer its browse: nothing
    /// signed, `build-end` waiting with the sentence, exit 0.
    private static let away = "Couldn't reach Example TV. Make sure it's on and on the same network as this Mac."
    private static var awayLines: String {
        #"{"type":"build-start","app":"ended","bundle_id":"com.example.ended","delivery":"sideload"}"# + "\n"
            + #"{"type":"build-end","app":"ended","ok":false,"stopped":false,"elapsed_seconds":2.0,"error":"\#(away)","waiting":true}"#
            + "\n"
    }

    private func statusRuns(_ cli: ScriptCLI) -> Int {
        cli.argv().filter { $0.contains("--xcode-tv-status") }.count
    }

    /// A clock a test moves.
    private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    private func setState(_ lines: [String], in dir: URL) throws {
        try (lines.joined(separator: "\n") + "\n").write(to: dir.appending(path: "state"), atomically: true,
                                                         encoding: .utf8)
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition(), what)
    }

    /// A re-sign signs and installs, so it holds macOS off ending Graft, and the quit question can
    /// name it; the hold is let go when it ends, however it ends.
    func testResignHoldsTerminationWhileItRuns() async throws {
        let now = Self.noon
        let (cli, dir) = try stateful([Self.stateLine("ended", expires: now.addingTimeInterval(-60))])
        let control = TerminationHoldTests.FakeControl()
        let hold = TerminationHold(control: control)
        let store = XcodeTVStore(runner: cli.runner, open: { _ in }, now: { now }, hold: hold)
        await store.loadExpiries(tvs: [Self.tvA])
        try Data().write(to: dir.appending(path: "block"))

        let running = Task { await store.resign(app: "ended", tv: Self.tvA) }
        try await eventually("held while it runs") { control.isHeld(TerminationHold.resigning) }
        XCTAssertEqual(hold.reasons, [TerminationHold.resigning])
        XCTAssertEqual(QuitQuestion(reasons: hold.reasons).title,
                       "Quit while Graft is signing an app again for an Apple TV?")
        XCTAssertEqual(TerminationHold.activities[TerminationHold.resigning], "signing an app again for an Apple TV")

        try FileManager.default.removeItem(at: dir.appending(path: "block"))
        await running.value
        XCTAssertTrue(control.isLetGo(TerminationHold.resigning))
        XCTAssertTrue(control.isBalanced)
        XCTAssertTrue(hold.reasons.isEmpty)
    }

    /// A freed busy slot reads the dates first: the build, Re-install or update that held it may have
    /// renewed the app, and it isn't signed again on the old date. The row stops saying it stopped,
    /// and what an earlier re-sign said is gone with the old date.
    func testAFreedSlotReadsTheDatesBeforeResigning() async throws {
        let now = Self.noon
        let (cli, dir) = try stateful([Self.stateLine("ended", expires: now.addingTimeInterval(-60))])
        let store = F.store(cli, clock: { now })
        await store.loadExpiries(tvs: [Self.tvA])
        try Data().write(to: dir.appending(path: "fail"))
        await store.resign(app: "ended", tv: Self.tvA)
        XCTAssertEqual(store.rowExpiry(app: "ended", tv: Self.tvA, now: now)?.message, "Nope.")
        try FileManager.default.removeItem(at: dir.appending(path: "fail"))
        let before = resignRuns(cli).count

        // Renewed while Graft was busy.
        try setState([Self.stateLine("ended", expires: now.addingTimeInterval(7 * 86_400))], in: dir)
        await store.refreshAndResignDue(tvs: [Self.tvA], busy: false)

        XCTAssertEqual(resignRuns(cli).count, before, "no second re-sign on the old date")
        let row = try XCTUnwrap(store.rowExpiry(app: "ended", tv: Self.tvA, now: now, calendar: Self.calendar))
        XCTAssertEqual(row.tone, .normal)
        XCTAssertNil(row.message, "the new date clears the old failure")

        // Still busy: nothing is read or run.
        let reads = cli.argv().count
        await store.refreshAndResignDue(tvs: [Self.tvA], busy: true)
        XCTAssertEqual(cli.argv().count, reads)
    }

    /// The hourly loop and a freed slot can both start a pass: the second does nothing while the
    /// first runs, so no app is installed twice.
    func testTwoPassesNeverOverlap() async throws {
        let now = Self.noon
        let (cli, dir) = try stateful([Self.stateLine("one", expires: now.addingTimeInterval(-60)),
                                       Self.stateLine("two", expires: now.addingTimeInterval(-60))])
        let store = F.store(cli, clock: { now })
        await store.loadExpiries(tvs: [Self.tvA])
        try Data().write(to: dir.appending(path: "block"))

        let first = Task { await store.resignDueApps(busy: false) }
        try await eventually("the first pass started") { !self.resignRuns(cli).isEmpty }
        await store.resignDueApps(busy: false)
        await store.refreshAndResignDue(tvs: [Self.tvA], busy: false)
        _ = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(resignRuns(cli).count, 1, "one re-sign at a time, and no second pass")

        try FileManager.default.removeItem(at: dir.appending(path: "block"))
        await first.value
        XCTAssertEqual(resignRuns(cli).count, 2, "each app once")
    }

    // MARK: The loop in the background (final review I1)

    /// A pass the window's loop started runs to the end when the loop starts
    /// again (its scope changed) or the window goes: `--resign-tv` isn't stopped
    /// halfway through signing or installing, and the row says nothing failed.
    func testATeardownDuringAResignDoesntCancelIt() async throws {
        let now = Self.noon
        let (cli, dir) = try stateful([Self.stateLine("ended", expires: now.addingTimeInterval(-60))])
        let store = F.store(cli, clock: { now })
        try Data().write(to: dir.appending(path: "block"))

        let loop = Task { await store.refreshAndResignDue(tvs: [Self.tvA], busy: false) }
        try await eventually("the re-sign started") { !self.resignRuns(cli).isEmpty }
        loop.cancel()
        try await Task.sleep(nanoseconds: 300_000_000)
        try FileManager.default.removeItem(at: dir.appending(path: "block"))

        try await eventually("the re-sign ran to the end") {
            FileManager.default.fileExists(atPath: dir.appending(path: "done").path)
        }
        await loop.value
        XCTAssertNil(store.rowExpiry(app: "ended", tv: Self.tvA, now: now)?.message, "nothing stopped it")
        XCTAssertTrue(store.resigning.isEmpty)
    }

    /// A TV that didn't answer `--resign-tv`'s browse: nothing was signed, the
    /// date stays, and the loop says nothing on the row (it tries again within
    /// the hour). A press says why nothing happened.
    func testATVThatDidntAnswerIsQuietInTheLoopAndSaidOnAPress() async throws {
        let now = Self.noon
        let (cli, dir) = try stateful([Self.stateLine("ended", expires: now.addingTimeInterval(-60))])
        try Self.awayLines.write(to: dir.appending(path: "away"), atomically: true, encoding: .utf8)
        let store = F.store(cli, clock: { now })

        await store.refreshAndResignDue(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(resignRuns(cli).count, 1, "premise: the loop tried it")
        var row = try XCTUnwrap(store.rowExpiry(app: "ended", tv: Self.tvA, now: now, calendar: Self.calendar))
        XCTAssertNil(row.message, "the loop says nothing of a TV that's off")
        XCTAssertEqual(row.text, XcodeTVExpiry.stopped, "the date stays")

        await store.resign(app: "ended", tv: Self.tvA)
        row = try XCTUnwrap(store.rowExpiry(app: "ended", tv: Self.tvA, now: now, calendar: Self.calendar))
        XCTAssertEqual(row.message, Self.away, "a press says why nothing happened")
        XCTAssertEqual(row.text, XcodeTVExpiry.stopped)
    }

    /// Until Xcode's setup is ready the loop re-signs nothing. A check that
    /// failed at launch (devicectl timing out, say) is asked again at the
    /// loop's next wake, once, when an app is due: the loop doesn't wait for a
    /// page or the window to come forward.
    func testANotReadyStartChecksAgainAtTheNextWake() async throws {
        let clock = Clock(Self.noon)
        let (cli, dir) = try stateful([Self.stateLine("ended", expires: Self.noon.addingTimeInterval(-60))])
        let store = F.store(cli, clock: { clock.now })
        await store.refresh(tv: nil)
        XCTAssertFalse(store.isReady, "premise: the launch check failed")
        XCTAssertNotNil(store.checkFailure)

        clock.now = clock.now.addingTimeInterval(60)
        let wake = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(statusRuns(cli), 2, "checked again at the wake, once")
        XCTAssertEqual(resignRuns(cli), [], "nothing re-signed while it isn't ready")
        XCTAssertEqual(wake, XcodeTVStore.notReadyWake)

        try F.statusLine(rows: F.allOK).write(to: dir.appending(path: "status"), atomically: true, encoding: .utf8)
        clock.now = clock.now.addingTimeInterval(60)
        _ = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(statusRuns(cli), 3)
        XCTAssertTrue(store.isReady)
        XCTAssertEqual(resignRuns(cli).count, 1, "and the app due re-signed at the same wake")
    }

    /// A setup that stays not ready doesn't hold the loop to a minute: the one
    /// quick retry after a check that failed at launch, then the normal wake,
    /// so Xcode isn't asked every 60 s with no end. A check that comes back
    /// ready re-signs at once, and a later not-ready spell gets its quick
    /// retry again.
    func testANotReadyLoopBacksOffToTheNormalWake() async throws {
        let clock = Clock(Self.noon)
        let (cli, dir) = try stateful([Self.stateLine("ended", expires: Self.noon.addingTimeInterval(-60))])
        let store = F.store(cli, clock: { clock.now })
        await store.refresh(tv: nil)
        XCTAssertFalse(store.isReady, "premise: the launch check failed")

        clock.now = clock.now.addingTimeInterval(60)
        let first = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(first, XcodeTVStore.notReadyWake, "one quick retry")
        clock.now = clock.now.addingTimeInterval(60)
        let second = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(statusRuns(cli), 3, "premise: checked again, still not ready")
        XCTAssertEqual(second, store.nextResignWake(now: clock.now), "then the normal wake")
        XCTAssertEqual(second, XcodeTVExpiry.hourly)
        XCTAssertNotEqual(second, XcodeTVStore.notReadyWake)
        clock.now = clock.now.addingTimeInterval(XcodeTVExpiry.hourly)
        let third = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(third, XcodeTVExpiry.hourly, "and stays on it")

        try F.statusLine(rows: F.allOK).write(to: dir.appending(path: "status"), atomically: true, encoding: .utf8)
        clock.now = clock.now.addingTimeInterval(XcodeTVExpiry.hourly)
        _ = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertTrue(store.isReady)
        XCTAssertEqual(resignRuns(cli).count, 1, "a check that comes back ready re-signs in that same wake")
    }

    /// With nothing due, the loop asks Xcode nothing, ready or not.
    func testANotReadyLoopWithNothingDueChecksNothing() async throws {
        let (cli, _) = try stateful([Self.stateLine("live", expires: Self.noon.addingTimeInterval(3 * 3600))])
        let store = F.store(cli, clock: { Self.noon })
        let wake = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(statusRuns(cli), 0)
        XCTAssertEqual(resignRuns(cli), [])
        XCTAssertEqual(wake, XcodeTVExpiry.hourly)
    }

    // MARK: Re-sign and the busy slot (final review M6)

    private func storeWithSlot(_ cli: ScriptCLI, now: Date) async throws -> (XcodeTVStore, ConfigStore) {
        let config = try await accountTestStore([accountEventLine("free")])
        let store = XcodeTVStore(runner: cli.runner, open: { _ in }, now: { now },
                                 hold: TerminationHold(control: TerminationHoldTests.FakeControl()), config: config)
        return (store, config)
    }

    /// A re-sign takes Graft's busy slot while it runs, as a build does: no
    /// build starts halfway through it, so it can't put an older archive back
    /// over a newer build. It lets go when it ends.
    func testAResignHoldsTheBusySlot() async throws {
        let now = Self.noon
        let (cli, dir) = try stateful([Self.stateLine("ended", expires: now.addingTimeInterval(-60))])
        let (store, config) = try await storeWithSlot(cli, now: now)
        await store.loadExpiries(tvs: [Self.tvA])
        try Data().write(to: dir.appending(path: "block"))

        let running = Task { await store.resign(app: "ended", tv: Self.tvA) }
        try await eventually("the re-sign runs") { !self.resignRuns(cli).isEmpty }
        XCTAssertEqual(config.busy, .resigning("ended"))
        XCTAssertEqual(config.busy?.explanation, "Re-signing ended — wait for it to finish")
        let launched = config.launchBuild(appName: "ended", delivery: .unknown) {}
        XCTAssertFalse(launched, "no build starts halfway through a re-sign")

        try FileManager.default.removeItem(at: dir.appending(path: "block"))
        await running.value
        XCTAssertNil(config.busy, "let go once it ends")
    }

    /// While a re-sign holds the slot, Build & Install, Build without installing
    /// and the App menu's Build wait, as for a running build, with the re-sign
    /// as the reason; they're free again once it ends.
    func testBuildActionsWaitWhileAResignHoldsTheSlot() async throws {
        let (_, config) = try await storeWithSlot(try cli(states: [:]), now: Self.noon)
        XCTAssertFalse(config.buildSlotTaken)
        XCTAssertTrue(config.beginResign(appName: "ended"))
        XCTAssertTrue(config.buildSlotTaken, "the build actions are disabled")
        XCTAssertEqual(config.busy?.explanation, "Re-signing ended — wait for it to finish", "and say why")
        config.endResign(appName: "ended")
        XCTAssertFalse(config.buildSlotTaken)
        XCTAssertTrue(config.beginUpdate(apps: ["x"]))
        XCTAssertTrue(config.buildSlotTaken)
    }

    /// While a build, a device check or an update holds the slot, a re-sign
    /// runs nothing and says nothing failed.
    func testAResignWaitsForABuildOrAnUpdate() async throws {
        let now = Self.noon
        let (cli, _) = try stateful([Self.stateLine("ended", expires: now.addingTimeInterval(-60))])
        let (store, config) = try await storeWithSlot(cli, now: now)
        await store.loadExpiries(tvs: [Self.tvA])
        XCTAssertTrue(config.beginUpdate(apps: ["other"]))

        await store.resign(app: "ended", tv: Self.tvA)
        XCTAssertEqual(resignRuns(cli), [])
        XCTAssertNil(store.rowExpiry(app: "ended", tv: Self.tvA, now: now)?.message)

        config.endUpdate()
        await store.resign(app: "ended", tv: Self.tvA)
        XCTAssertEqual(resignRuns(cli).count, 1)
    }

    /// Re-sign is off while Graft is busy, with the busy reason on its tooltip,
    /// as Build & Install's is.
    func testResignIsOffWhileGraftIsBusy() throws {
        try AccessibilityTree.requireServed()
        let cli = try cli(states: [:])
        let app = try F.app(platform: "tvos", name: "tv")
        let row = XcodeTVRowExpiry(text: XcodeTVExpiry.stopped, tone: .amber, resigning: false, message: nil)
        let reason = ConfigStore.Busy.building("Example Player").explanation
        for busy in [reason, nil] {
            let section = DeviceAppsSection(
                apps: [app], readout: .ready([:]), kind: "Apple TV", artwork: ArtworkStore(runner: cli.runner),
                expiries: ["tv": row], onResign: { _ in }, resignBusy: busy
            ).padding(Metrics.paneGutter)
            let box = hosted(section, width: 520)
            settle(box)
            let button = try XCTUnwrap(try AccessibilityTree.nodes(in: box.window).first {
                $0.role == kAXButtonRole && $0.name == XcodeTVExpiry.resignLabel
            }, "no Re-sign")
            XCTAssertEqual(button.enabled, busy == nil, "busy: \(String(describing: busy))")
            if let busy { XCTAssertEqual(button.help, busy) }
        }
    }

    // MARK: One line per row (Task 12 carried item)

    /// While its profile has ended, a row's line is the expiry's alone: "Up to
    /// date" above amber "Stopped opening. Re-sign to fix." read as two answers
    /// to one question. Before then, both.
    func testAnEndedRowShowsTheExpiryInPlaceOfItsStatus() throws {
        try AccessibilityTree.requireServed()
        let cli = try cli(states: [:])
        let app = try F.app(platform: "tvos", name: "tv")
        guard case let .deliveryState(current)? = Self.stateLine("tv", expires: nil).buildEvents().first
        else { return XCTFail("delivery-state didn't decode") }
        let ended = XcodeTVRowExpiry(text: XcodeTVExpiry.stopped, tone: .amber, resigning: false, message: nil)
        let live = XcodeTVRowExpiry(text: "Expires in 3 days", tone: .normal, resigning: false, message: nil)
        XCTAssertFalse(DeviceAppDeliveryRow.showsStatus(expiry: ended))
        XCTAssertTrue(DeviceAppDeliveryRow.showsStatus(expiry: live))
        XCTAssertTrue(DeviceAppDeliveryRow.showsStatus(expiry: nil))
        // An app the person deleted from the TV: its ended profile's line alone too.
        let removed = XcodeTVRowExpiry(text: XcodeTVExpiry.removed, tone: .normal, resigning: false, message: nil,
                                       removed: true)
        XCTAssertFalse(DeviceAppDeliveryRow.showsStatus(expiry: removed))
        for (expiry, statusShown) in [(ended, false), (live, true), (removed, false)] {
            let section = DeviceAppsSection(
                apps: [app], readout: .ready(["tv": current]), kind: "Apple TV",
                artwork: ArtworkStore(runner: cli.runner), expiries: ["tv": expiry], onResign: { _ in }
            ).padding(Metrics.paneGutter)
            let box = hosted(section, width: 520)
            settle(box)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let shown = nodes.compactMap { ($0.value as? String) ?? $0.title }
            XCTAssertEqual(shown.contains(DeliveryKind.current.statusLabel), statusShown, "\(expiry.text): \(shown)")
            XCTAssertTrue(shown.contains(expiry.text), "\(shown)")
            XCTAssertTrue(nodes.contains { $0.role == kAXButtonRole && $0.name == XcodeTVExpiry.resignLabel },
                          "Re-sign beside \(expiry.text)")
        }
    }

    // MARK: An app the person deleted from the TV (spec §5.6, Task 12b)

    /// What `--resign-tv --if-installed` says of a TV that doesn't have the app:
    /// nothing signed, `build-end` with `not_on_tv` and the sentence, exit 0.
    private static let notOnTV = "ended isn't on Example TV anymore, so Graft didn't put it back."
    private static let startLine = #"{"type":"build-start","app":"ended","bundle_id":"com.example.ended","delivery":"sideload"}"#
    private static let goneEnd = #"{"type":"build-end","app":"ended","ok":false,"stopped":false,"elapsed_seconds":2.0,"error":"\#(notOnTV)","not_on_tv":true}"#
    private static var goneLines: String { startLine + "\n" + goneEnd + "\n" }

    private func writeGone(in dir: URL) throws {
        try Self.goneLines.write(to: dir.appending(path: "gone"), atomically: true, encoding: .utf8)
    }

    /// Only the automatic pass asks the CLI to check the TV still has the app
    /// first (`--if-installed`). Re-sign, the button, doesn't: the person asked
    /// for it.
    func testOnlyTheAutomaticPassAsksWhetherTheTVStillHasTheApp() async throws {
        let now = Self.noon
        let (cli, _) = try stateful([Self.stateLine("ended", expires: now.addingTimeInterval(-60))])
        let store = F.store(cli, clock: { now })
        await store.loadExpiries(tvs: [Self.tvA])

        await store.resignDueApps(busy: false)
        await store.resign(app: "ended", tv: Self.tvA)

        XCTAssertEqual(resignRuns(cli), ["--json --resign-tv ended --device \(Self.tvA) --if-installed",
                                         "--json --resign-tv ended --device \(Self.tvA)"])
        XCTAssertEqual(CLIContract.Flag.ifInstalled, "--if-installed")
        XCTAssertTrue(CLIContract.Flag.all.contains(CLIContract.Flag.ifInstalled))
    }

    /// An app the TV doesn't have isn't signed or installed. Its row says it was
    /// removed, in the normal tone, with no failure; the loop leaves it alone,
    /// with no re-sign, no check of Xcode and no early wake, until its recorded
    /// expiry changes. Then it's due again once that one ends.
    func testAnAppTheTVDoesntHaveIsLeftAloneUntilItsExpiryChanges() async throws {
        let clock = Clock(Self.noon)
        let ended = Self.noon.addingTimeInterval(-60)
        let (cli, dir) = try stateful([Self.stateLine("ended", expires: ended)])
        try writeGone(in: dir)
        try F.statusLine(rows: F.allOK).write(to: dir.appending(path: "status"), atomically: true, encoding: .utf8)
        let store = F.store(cli, clock: { clock.now })
        await store.refresh(tv: nil)
        XCTAssertTrue(store.isReady, "premise: Xcode's setup is ready")

        _ = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(resignRuns(cli).count, 1, "premise: the loop asked")
        let row = try XCTUnwrap(store.rowExpiry(app: "ended", tv: Self.tvA, now: clock.now, calendar: Self.calendar))
        XCTAssertEqual(row.text, "Removed from this Apple TV. Re-sign to put it back.")
        XCTAssertEqual(row.text, XcodeTVExpiry.removed)
        XCTAssertEqual(row.tone, .normal, "not amber")
        XCTAssertTrue(row.removed)
        XCTAssertNil(row.message, "the CLI's sentence isn't the row's: the line says it")
        XCTAssertFalse(row.resigning)
        XCTAssertEqual(store.removed, [XcodeTVStore.Install(tv: Self.tvA, app: "ended"): ended],
                       "marked at the expiry it was found at")

        // Later wakes, and a freed slot: not due, so nothing is run, and the wake is the hour.
        let checks = statusRuns(cli)
        clock.now = clock.now.addingTimeInterval(XcodeTVExpiry.hourly)
        let wake = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        await store.resignDueApps(busy: false)
        await store.refreshAndResignDue(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(resignRuns(cli).count, 1, "left alone")
        XCTAssertEqual(statusRuns(cli), checks)
        XCTAssertEqual(wake, XcodeTVExpiry.hourly)
        XCTAssertEqual(store.nextResignWake(now: clock.now), XcodeTVExpiry.hourly, "no early wake for it")
        XCTAssertEqual(store.rowExpiry(app: "ended", tv: Self.tvA, now: clock.now)?.text, XcodeTVExpiry.removed)

        // Built again elsewhere (a build, Re-install, Update or Re-sign): a new expiry clears the mark.
        let renewed = clock.now.addingTimeInterval(3600)
        try setState([Self.stateLine("ended", expires: renewed)], in: dir)
        try FileManager.default.removeItem(at: dir.appending(path: "gone"))
        _ = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertTrue(store.removed.isEmpty, "a changed expiry clears the mark")
        XCTAssertEqual(store.rowExpiry(app: "ended", tv: Self.tvA, now: clock.now, calendar: Self.calendar)?.text,
                       "Expires today")
        XCTAssertEqual(resignRuns(cli).count, 1, "premise: not due yet")

        // Once that profile ends, the loop re-signs it again.
        clock.now = renewed.addingTimeInterval(XcodeTVExpiry.wakeAfterExpiry)
        _ = await store.resignLoopStep(tvs: [Self.tvA], busy: false)
        XCTAssertEqual(resignRuns(cli).count, 2, "due again after its expiry changed")
        XCTAssertEqual(resignRuns(cli).last, "--json --resign-tv ended --device \(Self.tvA) --if-installed")
    }

    /// Re-sign, the button, puts the app back: the press clears the mark, and
    /// the app is due again while its profile stays ended.
    func testAPressClearsTheRemovedMark() async throws {
        let now = Self.noon
        let (cli, dir) = try stateful([Self.stateLine("ended", expires: now.addingTimeInterval(-60))])
        try writeGone(in: dir)
        let store = F.store(cli, clock: { now })
        await store.loadExpiries(tvs: [Self.tvA])
        await store.resignDueApps(busy: false)
        XCTAssertEqual(store.rowExpiry(app: "ended", tv: Self.tvA, now: now)?.text, XcodeTVExpiry.removed, "premise")
        try FileManager.default.removeItem(at: dir.appending(path: "gone"))

        await store.resign(app: "ended", tv: Self.tvA)

        XCTAssertEqual(resignRuns(cli).last, "--json --resign-tv ended --device \(Self.tvA)", "a press doesn't ask")
        XCTAssertTrue(store.removed.isEmpty, "the press cleared the mark")
        let row = try XCTUnwrap(store.rowExpiry(app: "ended", tv: Self.tvA, now: now, calendar: Self.calendar))
        XCTAssertEqual(row.text, XcodeTVExpiry.stopped, "the stand-in recorded no new date")
        XCTAssertEqual(row.tone, .amber)
        XCTAssertFalse(row.removed)
        await store.resignDueApps(busy: false)
        XCTAssertEqual(resignRuns(cli).count, 3, "due again")
    }

    /// `not_on_tv` is read beside the events, not from `.buildEnd`, whose seven
    /// fields are matched by position across the app: a `build-end` without it
    /// decodes as it always did, one with it decodes to the same event, and
    /// neither reads as a wait.
    func testANotOnTVEndIsReadBesideTheEventsWhichDecodeAsBefore() throws {
        let without = #"{"type":"build-end","app":"ended","ok":false,"stopped":false,"elapsed_seconds":2.0,"error":"\#(Self.notOnTV)"}"#
        for line in [without, Self.goneEnd] {
            guard case let .buildEnd(app, ok, error, elapsed, stopped, waiting, nextStep)? = line.buildEvents().first
            else { return XCTFail("build-end didn't decode: \(line)") }
            XCTAssertEqual(app, "ended")
            XCTAssertFalse(ok)
            XCTAssertEqual(error, Self.notOnTV)
            XCTAssertEqual(elapsed, 2.0)
            XCTAssertFalse(stopped)
            XCTAssertFalse(waiting)
            XCTAssertNil(nextStep)
            XCTAssertNil(XcodeTVStore.waitingSentence(line.buildEvents()))
        }
        XCTAssertTrue(XcodeTVStore.notOnTV(Self.goneLines))
        XCTAssertFalse(XcodeTVStore.notOnTV(Self.startLine + "\n" + without + "\n"))
        XCTAssertFalse(XcodeTVStore.notOnTV(Self.awayLines), "a TV that didn't answer")
        XCTAssertFalse(XcodeTVStore.notOnTV(Self.goneEnd.replacingOccurrences(of: #""not_on_tv":true"#,
                                                                              with: #""not_on_tv":false"#)))
        XCTAssertFalse(XcodeTVStore.notOnTV(#"{"type":"log","source":"warning","line":"x","not_on_tv":true}"#))
        XCTAssertFalse(XcodeTVStore.notOnTV("not json\n\n"))
        XCTAssertFalse(XcodeTVStore.notOnTV(""))
    }
}
