import AppKit
import SwiftUI
import XCTest
@testable import Graft

// A free Apple ID on an Apple TV, through the person's own Xcode (spec §5):
// the setup checklist `--xcode-tv-status` reports, the store that reads it
// and saves the one free team Xcode has (R25), what opens for a free account
// once Xcode's setup is ready, and the offer to install without extensions.
//
// Every command goes to a stand-in `graft` (`ScriptCLI`): nothing reaches
// Xcode, the App Store, the TV or the real config. A row's action opens
// through a recorder, never the real workspace.

/// Placeholders, and the stand-in CLI's answers.
@MainActor
enum XcodeTVFixture {
    // Nonisolated: default arguments below name them.
    nonisolated static let team = "ABCDE12345"
    nonisolated static let otherTeam = "KLMNO12345"
    static let tv = "0000XXXX-XXXXXXXXXXXXXX0A"
    static let tvName = "Example TV"
    static let xcodePath = "/Applications/Xcode.app"

    /// One row as the CLI sends it.
    struct Row {
        let key: String
        let ok: Bool
        var fix: String? = nil
        var action: String? = nil
        /// Not checked yet: a row above it can't pass.
        var waiting = false
    }

    static let labels = [
        "xcode": "Xcode installed",
        "first-launch": "Xcode opened once",
        "apple-id": "A free Apple ID in Xcode",
        "tv-in-graft": "The Apple TV paired in Graft",
        "tv-in-xcode": "The Apple TV paired in Xcode",
        "tvos-supported": "Xcode supports this tvOS",
    ]

    /// Top to bottom: the TV paired in Graft before Xcode's pairing.
    static let keys = ["xcode", "first-launch", "apple-id", "tv-in-graft", "tv-in-xcode", "tvos-supported"]

    static let openXcodeOnce = "Open Xcode once and finish its setup."
    static let addInGraft = "Graft installs apps over its own pairing. Choose Add Apple TV… in Settings › Apple TV."
    static let chooseID = "Choose which free Apple ID to use."
    static let pairInXcode = "Xcode makes the free profile over its own pairing. In Xcode, choose Product › "
        + "Destination › Manage Devices…, select the Apple TV and click Pair. On the TV, open Settings › Remotes "
        + "and Devices › Remote App and Devices."
    static let tvosWaits = "Checked once the rows above are done."
    /// The `tv-in-xcode` row's step when Xcode's device list couldn't be
    /// read (FIX_LIST_FAILED): no action.
    static let listFailed = "Graft couldn't read Xcode's device list. Try again."

    /// Every row ok.
    static var allOK: [Row] { keys.map { Row(key: $0, ok: true) } }

    /// Before pairing, Xcode not opened yet: two rows to do, and the two
    /// rows about the TV in Xcode waiting on them, each saying what to do
    /// with no action.
    static var twoFailing: [Row] {
        [
            Row(key: "xcode", ok: true),
            Row(key: "first-launch", ok: false, fix: openXcodeOnce, action: "open-xcode"),
            Row(key: "apple-id", ok: true),
            Row(key: "tv-in-graft", ok: false, fix: addInGraft, action: "add-apple-tv"),
            Row(key: "tv-in-xcode", ok: false, fix: pairInXcode, waiting: true),
            Row(key: "tvos-supported", ok: false, fix: tvosWaits, waiting: true),
        ]
    }

    /// No Xcode yet and no Apple TV paired: the first row to do, with its
    /// link, the two under it waiting on it, the Apple TV in Graft to do,
    /// and the two rows about Xcode's pairing waiting, each saying what to
    /// do. Taller than `twoFailing`.
    static var noXcode: [Row] {
        [
            Row(key: "xcode", ok: false, fix: "Install Xcode from the App Store.", action: "get-xcode"),
            Row(key: "first-launch", ok: false, fix: openXcodeOnce, waiting: true),
            Row(key: "apple-id", ok: false, fix: "In Xcode, open Settings › Apple Accounts and add your Apple ID.",
                waiting: true),
            Row(key: "tv-in-graft", ok: false, fix: addInGraft, action: "add-apple-tv"),
            Row(key: "tv-in-xcode", ok: false, fix: pairInXcode, waiting: true),
            Row(key: "tvos-supported", ok: false, fix: tvosWaits, waiting: true),
        ]
    }

    /// The CLI's answer about an Apple TV that isn't paired in Graft (one
    /// forgotten since a build or a pick named it): `resolve_tv` refuses it,
    /// so the tv-in-graft row asks to add it, and the two rows after it wait
    /// on it. The rows about Xcode and its Apple ID are done.
    static var unpairedTVRows: [Row] {
        [
            Row(key: "xcode", ok: true),
            Row(key: "first-launch", ok: true),
            Row(key: "apple-id", ok: true),
            Row(key: "tv-in-graft", ok: false, fix: addInGraft, action: "add-apple-tv"),
            Row(key: "tv-in-xcode", ok: false, fix: pairInXcode, waiting: true),
            Row(key: "tvos-supported", ok: false, fix: tvosWaits, waiting: true),
        ]
    }

    /// Two free teams and none chosen.
    static var choosing: [Row] {
        keys.map { key in
            key == "apple-id" ? Row(key: key, ok: false, fix: chooseID, action: "choose-team") : Row(key: key, ok: true)
        }
    }

    static func statusLine(
        rows: [Row], teamID: String? = team, freeTeams: [String] = [team], sameAppleID: Bool = false,
        teamSaved: Bool? = true, xcode: Bool = true
    ) -> String {
        func string(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
        let ready = rows.allSatisfy(\.ok)
        let rowsJSON = rows.map { row in
            #"{"key":"\#(row.key)","ok":\#(row.ok),"waiting":\#(row.waiting),"label":"\#(labels[row.key] ?? row.key)","fix":\#(string(row.fix)),"action":\#(string(row.action))}"#
        }.joined(separator: ",")
        let xcodeJSON = xcode ? #"{"path":"\#(xcodePath)","version":"27.0"}"# : "null"
        let teams = freeTeams.map { "\"\($0)\"" }.joined(separator: ",")
        let saved = teamSaved.map { #","team_saved":\#($0)"# } ?? ""
        return #"{"type":"xcode-tv-status","ready":\#(ready),"xcode":\#(xcodeJSON),"team_id":\#(string(teamID)),"free_teams":[\#(teams)],"rows":[\#(rowsJSON)],"same_apple_id":\#(sameAppleID)\#(saved)}"#
    }

    static func status(_ line: String) throws -> XcodeTVStatus {
        guard case let .xcodeTVStatus(status)? = line.buildEvents().first else {
            XCTFail("xcode-tv-status didn't decode: \(line)")
            throw CancellationError()
        }
        return status
    }

    static let tvLine = #"{"type":"device","udid":"\#(tv)","name":"\#(tvName)","model":"AppleTV14,1","ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","reachable":true,"developer_mode":true}"#
    static let phoneLine = #"{"type":"device","udid":"0000XXXX-XXXXXXXXXXXXXX01","name":"Example iPhone","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":null}"#

    static func device(_ line: String) throws -> DeviceRecord {
        guard case let .device(record)? = line.buildEvents().first else {
            XCTFail("device didn't decode"); throw CancellationError()
        }
        return record
    }

    static func app(platform: String, delivery: String = "sideload", name: String = "tv") throws -> AppRecord {
        let line = AppPageLayoutBTests.appLine(delivery: delivery, platform: platform, name: name,
                                               displayName: "Example Player", bundleId: "com.example.\(name)")
        guard case let .app(record)? = line.buildEvents().first else {
            XCTFail("app didn't decode"); throw CancellationError()
        }
        return record
    }

    /// A stand-in `graft`, logging each run's argv. `--xcode-tv-status`
    /// prints the file `status` holds, or `status-saved` once a team was
    /// saved; `--xcode-tv-team` saves it (the file `saved`), or with a file
    /// `refuse` there fails with exit 2 and "error: <its text>". `--settings`
    /// prints a free account's settings, and `--devices` the paired TV.
    static func cli(status: String, savedStatus: String? = nil, refuse: String? = nil,
                    test: XCTestCase) throws -> ScriptCLI {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcode_tv_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try status.write(to: dir.appending(path: "status"), atomically: true, encoding: .utf8)
        try (savedStatus ?? status).write(to: dir.appending(path: "status-saved"), atomically: true, encoding: .utf8)
        if let refuse { try refuse.write(to: dir.appending(path: "refuse"), atomically: true, encoding: .utf8) }
        return try ScriptCLI(#"""
        d='\#(dir.path)'
        case " $* " in
          *" --xcode-tv-status "*)
            if [ -e "$d/saved" ]; then cat "$d/status-saved"; else cat "$d/status"; fi
            printf '\n' ;;
          *" --xcode-tv-team "*)
            if [ -e "$d/refuse" ]; then printf 'error: %s\n' "$(cat "$d/refuse")" >&2; exit 2; fi
            : > "$d/saved" ;;
          *" --settings "*)
            printf '{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":null,"signing_profile":null,"signing_team_id":null,"default_tv_udid":null,"signing_tvos_profile":null}\n' ;;
          *" --devices "*)
            printf '%s\n' '\#(tvLine)'
            printf '{"type":"devices-end","count":1,"failed":0}\n' ;;
        esac
        exit 0
        """#, test: test)
    }

    /// The second Apple TV, and its name.
    static let otherTV = "0000XXXX-XXXXXXXXXXXXXX0B"
    static let otherTVName = "Example TV 2"

    /// Each TV's own answer, as `--xcode-tv-status --device <udid>` gives
    /// it, and the CLI's choice of TV with no `--device`.
    struct Answers {
        var byTV: [String: String] = [:]
        var defaultTV: String? = nil
        /// TVs whose check fails, as a devicectl that timed out would.
        var failing: Set<String> = []
    }

    /// A stand-in `graft` whose `--xcode-tv-status` answers for the TV
    /// asked (`answers`), and whose `--xcode-tv-team` saves nothing. A TV
    /// with no answer there gets none: a failed check.
    static func cli(answers: Answers, test: XCTestCase) throws -> ScriptCLI {
        func quoted(_ line: String) -> String { "'" + line.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let failing = answers.failing.map {
            #"*" --xcode-tv-status --device \#($0)"*) printf 'error: Check timed out.\n' >&2; exit 1 ;;"#
        }
        let arms = answers.byTV.map { tv, line in
            #"*" --xcode-tv-status --device \#(tv)"*) printf '%s\n' \#(quoted(line)) ;;"#
        }
        // Only a run with no `--device`: its arguments end at the flag.
        let fallback = answers.defaultTV.map { #"*" --xcode-tv-status") printf '%s\n' \#(quoted($0)) ;;"# } ?? ""
        return try ScriptCLI(#"""
        case "$*" in
        \#((failing + arms).joined(separator: "\n"))
        \#(fallback)
        esac
        exit 0
        """#, test: test)
    }

    /// Every row ok but the TV's own: the Apple TV paired in Graft, not yet
    /// in Xcode.
    static var tvRowsFailing: [Row] {
        keys.map { key in
            key == "tv-in-xcode" ? Row(key: key, ok: false, fix: pairInXcode, action: "open-xcode")
                : key == "tvos-supported" ? Row(key: key, ok: false, fix: tvosWaits, waiting: true)
                : Row(key: key, ok: true)
        }
    }

    /// Every URL a store opened, in order.
    final class Opened {
        var urls: [URL] = []
    }

    static func store(_ cli: ScriptCLI, opened: Opened = Opened(), clock: (() -> Date)? = nil) -> XcodeTVStore {
        XcodeTVStore(runner: cli.runner, open: { opened.urls.append($0) }, now: clock ?? Date.init,
                     hold: TerminationHold(control: TerminationHoldTests.FakeControl()))
    }

    /// A store that has read `rows` once.
    static func loaded(rows: [Row], sameAppleID: Bool = false, freeTeams: [String] = [team],
                       teamID: String? = team, test: XCTestCase) async throws -> (XcodeTVStore, ScriptCLI) {
        let cli = try cli(status: statusLine(rows: rows, teamID: teamID, freeTeams: freeTeams,
                                             sameAppleID: sameAppleID), test: test)
        let store = store(cli)
        await store.refresh(tv: nil)
        XCTAssertNotNil(store.status, "premise: the status loaded")
        return (store, cli)
    }
}

@MainActor
final class XcodeTVTests: XCTestCase {
    private typealias F = XcodeTVFixture

    // MARK: The status

    func testDecodesStatus() throws {
        let line = F.statusLine(rows: F.twoFailing, freeTeams: [F.team, F.otherTeam], sameAppleID: true,
                                teamSaved: false)
        let status = try F.status(line)
        XCTAssertFalse(status.ready)
        XCTAssertEqual(status.xcodePath, F.xcodePath)
        XCTAssertEqual(status.xcodeVersion, "27.0")
        XCTAssertEqual(status.teamID, F.team)
        XCTAssertEqual(status.freeTeams, [F.team, F.otherTeam])
        XCTAssertTrue(status.sameAppleID)
        XCTAssertFalse(status.teamSaved)
        XCTAssertEqual(status.rows.map(\.key), F.keys)
        XCTAssertEqual(status.rows.map(\.label), F.keys.map { F.labels[$0] })
        let launch = status.rows[1]
        XCTAssertFalse(launch.ok)
        XCTAssertEqual(launch.fix, F.openXcodeOnce, "the CLI's words, as sent")
        XCTAssertEqual(launch.action, .openXcode)
        XCTAssertFalse(launch.waits, "checked, and to do")
        let graft = status.rows[3]
        XCTAssertEqual(graft.key, XcodeTVRow.tvInGraft)
        XCTAssertEqual(graft.action, .addAppleTV)
        XCTAssertFalse(graft.waits)
        for row in status.rows[4...] {
            XCTAssertTrue(row.waits, "\(row.key) waits on a row above it")
            XCTAssertNotNil(row.fix, "\(row.key) still says what to do")
            XCTAssertNil(row.action)
        }
        XCTAssertEqual(status.rows.map(\.fix), [nil, F.openXcodeOnce, nil, F.addInGraft, F.pairInXcode, F.tvosWaits])
        XCTAssertNil(status.rows[0].fix)

        // `waits` is the CLI's `waiting`, never guessed from a missing fix:
        // a row to do with no fix doesn't wait, and a CLI that doesn't say
        // `waiting` reads as not waiting.
        let unsaid = try F.status(F.statusLine(rows: [F.Row(key: "tv-in-xcode", ok: false)])).rows[0]
        XCTAssertFalse(unsaid.waits)
        let silent = try F.status(F.statusLine(rows: F.twoFailing)
            .replacingOccurrences(of: #""waiting":true,"#, with: "")
            .replacingOccurrences(of: #""waiting":false,"#, with: "")).rows
        XCTAssertEqual(silent.map(\.waits), Array(repeating: false, count: 6))

        // No Xcode: a null `xcode`; an action this copy doesn't know costs
        // the action, not the line; a CLI that doesn't say `team_saved`
        // reads as not saved.
        let bare = F.statusLine(rows: F.allOK, teamID: nil, freeTeams: [], teamSaved: nil, xcode: false)
            .replacingOccurrences(of: #""action":null"#, with: #""action":"open-portal""#)
        let read = try F.status(bare)
        XCTAssertNil(read.xcodePath)
        XCTAssertNil(read.xcodeVersion)
        XCTAssertNil(read.teamID)
        XCTAssertFalse(read.teamSaved)
        XCTAssertTrue(read.rows.allSatisfy { $0.action == nil })

        // R12: the app reads it now, so it's no longer the CLI's alone.
        XCTAssertTrue(CLIContract.eventsHandled.contains("xcode-tv-status"))
        XCTAssertFalse(CLIContract.cliOnlyEvents.contains("xcode-tv-status"))
        XCTAssertEqual(CLIContract.Flag.xcodeTVStatus, "--xcode-tv-status")
        XCTAssertEqual(CLIContract.Flag.xcodeTVTeam, "--xcode-tv-team")
        XCTAssertEqual(CLIContract.Flag.noExtensions, "--no-extensions")
        XCTAssertTrue(CLIContract.Flag.all.isSuperset(of: [
            CLIContract.Flag.xcodeTVStatus, CLIContract.Flag.xcodeTVTeam, CLIContract.Flag.noExtensions,
        ]))
    }

    // MARK: Row actions

    /// `open-xcode` opens the Xcode the status found, and `get-xcode` Xcode's
    /// page in the Mac App Store. Nothing else opens, and no command runs a
    /// step for the person: the only one that ran is the status.
    func testRowActionsOpenOnlyXcodeOrTheAppStore() async throws {
        let cli = try F.cli(status: F.statusLine(rows: F.twoFailing), test: self)
        let opened = F.Opened()
        let store = F.store(cli, opened: opened)
        await store.refresh(tv: nil)

        store.open(.openXcode)
        store.open(.getXcode)
        store.open(.chooseTeam)
        store.open(.addAppleTV)
        XCTAssertEqual(opened.urls, [URL(fileURLWithPath: F.xcodePath),
                                     URL(string: "macappstore://apps.apple.com/app/id497799835")!])
        XCTAssertEqual(XcodeTVText.appStorePage.absoluteString, "macappstore://apps.apple.com/app/id497799835")
        XCTAssertNil(XcodeTVStore.link(for: .chooseTeam, status: store.status))
        XCTAssertNil(XcodeTVStore.link(for: .addAppleTV, status: store.status))
        XCTAssertNil(XcodeTVStore.link(for: .openXcode, status: nil), "no Xcode found: nothing to open")
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(cli.argv(), ["--json --xcode-tv-status"], "a row's action ran a command")

        // The link opens through `GraftApp`'s opener, which opens nothing in
        // a test host, first thing (`NoRealDefaultsTests`' tripwire).
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Graft")
        let source = try String(contentsOf: root.appending(path: "Services/XcodeTVStore.swift"), encoding: .utf8)
        let links = try XCTUnwrap(source.range(of: "enum XcodeTVLinks"), "premise: XcodeTVLinks is there")
        XCTAssertEqual(NoRealDefaultsTests.firstStatement(of: "static func open(_ url: URL)",
                                                          in: String(source[links.upperBound...])),
                       NoRealDefaultsTests.insideTestsGuard)

        XCTAssertEqual(XcodeTVText.linkLabel(.getXcode), "Open App Store")
        XCTAssertEqual(XcodeTVText.linkLabel(.openXcode), "Open Xcode")
        XCTAssertNil(XcodeTVText.linkLabel(.chooseTeam), "the picker on its row")
        XCTAssertNil(XcodeTVText.linkLabel(.addAppleTV), "the page's own Add Apple TV…")
    }

    /// The checklist's rows show the CLI's label and fix as sent, each fix
    /// with its action as a link on the row, a fix with the whole of it in
    /// its tooltip too (C9), and the rows waiting on an earlier
    /// one with their fix and no link. The `add-apple-tv` row has none: Add
    /// Apple TV… is the page's own button. A press of Open Xcode opens Xcode.
    func testChecklistRowsShowTheCLIsWordsWithTheirLinks() async throws {
        try AccessibilityTree.requireServed()
        let cli = try F.cli(status: F.statusLine(rows: F.twoFailing), test: self)
        let opened = F.Opened()
        let store = F.store(cli, opened: opened)
        await store.refresh(tv: nil)
        let box = hosted(XcodeTVChecklistView(store: store, tv: nil).padding(Metrics.paneGutter), width: 520)
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { ($0.value as? String) ?? $0.title }
        for label in F.labels.values {
            XCTAssertTrue(shown.contains(label), "no row \(label): \(shown)")
        }
        XCTAssertTrue(shown.contains(F.addInGraft), "the add-apple-tv row's fix, as sent")
        let fix = try XCTUnwrap(nodes.first { ($0.value as? String) == F.openXcodeOnce }, "no fix: \(shown)")
        XCTAssertEqual(fix.help, F.openXcodeOnce, "the whole fix in its tooltip")
        for waiting in [F.pairInXcode, F.tvosWaits] {
            let said = try XCTUnwrap(nodes.first { ($0.value as? String) == waiting }, "a waiting row's fix: \(shown)")
            XCTAssertEqual(said.help, waiting, "the whole fix in its tooltip")
        }
        XCTAssertTrue(shown.contains(XcodeTVText.state(ready: false)))
        let links = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertEqual(links, ["Open Xcode"], "one link, on the row with a fix it opens")
        try clickButton(named: "Open Xcode", in: box.window)
        settle(box, seconds: 0.2)
        XCTAssertEqual(opened.urls, [URL(fileURLWithPath: F.xcodePath)])
        XCTAssertEqual(cli.argv(), ["--json --xcode-tv-status"], "a link ran a command")
    }

    // MARK: A new user's setup (spec §5.2's 2026-12-18 amendment)

    /// The rows go top to bottom: the Apple TV paired in Graft comes before
    /// Xcode's pairing, which Graft checks for that TV.
    func testTheRowsGoTopToBottom() throws {
        XCTAssertEqual(F.keys, ["xcode", "first-launch", "apple-id", "tv-in-graft", "tv-in-xcode", "tvos-supported"])
        let rows = try F.status(F.statusLine(rows: F.twoFailing)).rows
        XCTAssertEqual(rows.map(\.key), F.keys)
        XCTAssertEqual(rows.firstIndex { $0.key == XcodeTVRow.tvInGraft }, 3)
        XCTAssertEqual(XcodeTVRow.appleID, "apple-id")
    }

    /// A row waiting on one above it draws the empty circle and says what
    /// to do, dimmed, with no link, whatever action the CLI sent. A row to
    /// do keeps ⚠ and its link; an ok row, its check mark.
    func testAWaitingRowSaysWhatToDoDimmedWithNoLink() async throws {
        XCTAssertEqual(XcodeTVText.waitingMark, "Waiting for a row above")
        let rows = try F.status(F.statusLine(rows: F.twoFailing)).rows
        let launch = rows[1], graft = rows[3], waiting = rows[4]
        XCTAssertEqual(rows.map(XcodeTVChecklistView.mark(for:)), [.done, .toDo, .done, .toDo, .waiting, .waiting])
        XCTAssertEqual(XcodeTVChecklistView.Mark.waiting.accessibilityLabel, "Waiting for a row above")
        XCTAssertEqual(XcodeTVChecklistView.Mark.toDo.accessibilityLabel, "To do")
        XCTAssertEqual(XcodeTVChecklistView.Mark.done.accessibilityLabel, "Done")
        XCTAssertEqual(XcodeTVChecklistView.fixColor(waiting), Palette.textDim, "a waiting row's fix is dimmed")
        XCTAssertEqual(XcodeTVChecklistView.fixColor(launch), Palette.textMuted)
        XCTAssertEqual(XcodeTVChecklistView.link(for: launch), "Open Xcode", "a row to do keeps its link")
        XCTAssertNil(XcodeTVChecklistView.link(for: graft), "Add Apple TV… is the page's own button")
        XCTAssertNil(XcodeTVChecklistView.link(for: waiting))
        XCTAssertNil(XcodeTVChecklistView.link(for: rows[0]), "an ok row has none")
        let sentAnAction = try F.status(F.statusLine(rows: [
            F.Row(key: "tv-in-xcode", ok: false, fix: F.pairInXcode, action: "open-xcode", waiting: true),
        ])).rows[0]
        XCTAssertNil(XcodeTVChecklistView.link(for: sentAnAction), "a waiting row has no link, whatever its action")
        XCTAssertEqual(XcodeTVChecklistView.mark(for: sentAnAction), .waiting)

        try AccessibilityTree.requireServed()
        let (store, _) = try await F.loaded(rows: F.twoFailing, test: self)
        let box = hosted(XcodeTVChecklistView(store: store, tv: nil).padding(Metrics.paneGutter), width: 520)
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        for fix in [F.pairInXcode, F.tvosWaits] {
            XCTAssertTrue(shown.contains(fix), "a waiting row says what to do: \(shown)")
        }
        let label = try XCTUnwrap(nodes.first { ($0.value as? String) == F.labels["tv-in-xcode"] }, "\(shown)")
        let fix = try XCTUnwrap(nodes.first { ($0.value as? String) == F.pairInXcode }, "\(shown)")
        let top = { (node: AccessibilityTree.Node) in AccessibilityTree.frame(of: node)?.minY ?? 0 }
        XCTAssertLessThan(top(label), top(fix), "the fix is under its row's label")
        XCTAssertEqual(nodes.filter { $0.role == kAXButtonRole }.map(\.name), ["Open Xcode"],
                       "no link on a waiting row")
    }

    /// Once the free Apple ID row passes, it names the team Graft uses, by
    /// team ID alone, in a dim line under it: never on another row, nor
    /// with no team. Nothing names the Apple ID or its email address: every
    /// text the checklist shows is one of its own words or the team ID's
    /// line, so any other line, a name or an address, fails it.
    func testTheFreeAppleIDRowNamesTheTeamInUse() async throws {
        XCTAssertEqual(XcodeTVText.usesTeam(F.team), "Uses the free team ABCDE12345.")
        let rows = try F.status(F.statusLine(rows: F.twoFailing)).rows
        let appleID = try XCTUnwrap(rows.first { $0.key == XcodeTVRow.appleID })
        XCTAssertEqual(XcodeTVChecklistView.teamLine(appleID, teamID: F.team), "Uses the free team ABCDE12345.")
        XCTAssertNil(XcodeTVChecklistView.teamLine(appleID, teamID: nil), "no team")
        XCTAssertNil(XcodeTVChecklistView.teamLine(appleID, teamID: ""), "no team")
        for row in rows where row.key != XcodeTVRow.appleID {
            XCTAssertNil(XcodeTVChecklistView.teamLine(row, teamID: F.team), "\(row.key)")
        }
        let choosing = try F.status(F.statusLine(rows: F.choosing, teamID: nil, freeTeams: [F.team, F.otherTeam]))
        let toChoose = try XCTUnwrap(choosing.rows.first { $0.key == XcodeTVRow.appleID })
        XCTAssertNil(XcodeTVChecklistView.teamLine(toChoose, teamID: F.team), "not before the row passes")

        try AccessibilityTree.requireServed()
        let line = XcodeTVText.usesTeam(F.team)
        for teamID in [F.team, nil] as [String?] {
            let (store, _) = try await F.loaded(rows: F.twoFailing, teamID: teamID, test: self)
            let box = hosted(XcodeTVChecklistView(store: store, tv: nil).padding(Metrics.paneGutter), width: 520)
            settle(box)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let shown = nodes.compactMap { $0.value as? String }
            let said = nodes.first { ($0.value as? String) == line }
            XCTAssertEqual(said != nil, teamID != nil, "team \(teamID ?? "none"): \(shown)")
            if let said {
                XCTAssertEqual(said.help, line, "whole in its tooltip")
                let label = try XCTUnwrap(nodes.first { ($0.value as? String) == F.labels["apple-id"] })
                let next = try XCTUnwrap(nodes.first { ($0.value as? String) == F.labels["tv-in-graft"] })
                let top = { (node: AccessibilityTree.Node) in AccessibilityTree.frame(of: node)?.minY ?? 0 }
                XCTAssertLessThan(top(label), top(said), "under the free Apple ID row")
                XCTAssertLessThan(top(said), top(next), "before the next row")
            }
            // The checklist's own words: its name and state, the rows'
            // labels and steps, their marks and link, and the team's line.
            let marks = [XcodeTVChecklistView.Mark.done, .waiting, .toDo].map(\.accessibilityLabel)
            let own = Set(F.labels.values).union(F.twoFailing.compactMap(\.fix)).union(marks)
                .union([XcodeTVText.title, XcodeTVText.ready, XcodeTVText.needsSetup, line])
                .union([XcodeTVText.linkLabel(.openXcode), XcodeTVText.linkLabel(.getXcode)].compactMap { $0 })
            XCTAssertEqual(Set(shown.filter { !$0.isEmpty }).subtracting(own), [],
                           "team \(teamID ?? "none"): a line that isn't the checklist's own: \(shown)")
        }
    }

    /// On a free account, Settings › Apple TV has no tvOS profile at all:
    /// Xcode makes a free Apple ID's profiles. A paid account's keeps it,
    /// with its Save and Revert.
    func testAFreeAccountsSettingsHasNoTVOSProfile() async throws {
        XCTAssertFalse(AppleTVSettingsSection.showsProfile(account: .free))
        XCTAssertTrue(AppleTVSettingsSection.showsProfile(account: .paid))
        XCTAssertTrue(AppleTVSettingsSection.showsProfile(account: nil))

        try AccessibilityTree.requireServed()
        let (store, cli) = try await F.loaded(rows: F.twoFailing, test: self)
        for account in [AccountMode.free, .paid] {
            let settings = SettingsStore(runner: cli.runner)
            _ = try await settings.loadSettings()
            settings.reseedDraftIfIdle()
            let devices = DevicesStore(runner: cli.runner)
            devices.announce = { _ in }
            _ = try await devices.load()
            let view = AppleTVSettingsSection(store: settings, devicesStore: devices, account: account,
                                              onAddAppleTV: {}, xcodeTV: store)
                .padding(Metrics.paneGutter)
            let box = hosted(view, size: NSSize(width: 760, height: 900))
            settle(box)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let fields = nodes.filter { $0.role == kAXTextFieldRole }
            let labels = Set(nodes.compactMap { ($0.value as? String) ?? $0.title }.map { $0.lowercased() })
            let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
            switch account {
            case .free:
                XCTAssertTrue(fields.isEmpty, "free: a tvOS profile field")
                XCTAssertFalse(labels.contains("tvos profile"), "free: \(labels)")
                XCTAssertFalse(buttons.contains("Save") || buttons.contains("Revert"), "free: \(buttons)")
            case .paid:
                XCTAssertEqual(fields.count, 1, "paid: the tvOS profile")
                XCTAssertEqual(fields.first?.enabled, true, "paid: the tvOS profile is open")
                XCTAssertTrue(buttons.contains("Save") && buttons.contains("Revert"), "paid: \(buttons)")
            }
        }
    }

    // MARK: Builds says why an Apple TV build's Reinstall… waits (spec §5.2's amendment)

    /// Every Apple TV control grayed out until the setup is done says why on
    /// the page. Builds' Reinstall… row button has room only for its tooltip,
    /// so the pane says it under its header: `PaidOnly.xcodeTVSetup`, or
    /// "Checking Xcode…" while the first check runs. Only for a build whose
    /// Reinstall… waits for it: not a ready setup, a paid account, an iPhone
    /// app, a build with nothing to reinstall, or a pane with no Xcode route.
    func testBuildsSaysWhyAnAppleTVBuildsReinstallWaits() throws {
        let tv = try F.app(platform: "tvos")
        let phone = try F.app(platform: "ios", name: "phone")
        let build = try buildRecord(app: "tv")
        func line(_ builds: [BuildRecord], account: AccountMode? = .free,
                  _ xcodeTV: XcodeTVReadiness?) -> String? {
            BuildsView.xcodeTVLine(builds: builds, apps: [tv, phone], account: account, xcodeTV: xcodeTV)
        }
        XCTAssertEqual(line([build], .needsSetup), PaidOnly.xcodeTVSetup)
        XCTAssertEqual(line([build], .checking), PaidOnly.xcodeTVChecking)
        XCTAssertNil(line([build], .ready))
        XCTAssertNil(line([build], account: .paid, .needsSetup), "a paid account's Reinstall… doesn't wait")
        XCTAssertNil(line([build], nil), "no Xcode route here: the row's own refusal")
        XCTAssertNil(line([try buildRecord(app: "phone")], .needsSetup), "an iPhone app's wait isn't Xcode's")
        XCTAssertNil(line([], .needsSetup), "no build, nothing waits")
        let failedLine = #"{"type":"build-record","id":8,"timestamp":"2026-11-17T10:00:00","app":"tv","bundle_id":"com.example.app","version":"1.0","tweaks":[],"ipa_path":null,"ipa_sha256":null,"log_path":null,"signing_team":null,"udid":null,"success":false,"error":"x","target":"device"}"#
        guard case let .buildRecord(failed)? = failedLine.buildEvents().first else {
            return XCTFail("build-record fixture did not decode")
        }
        XCTAssertEqual(BuildsView.action(for: failed), BuildsView.RowAction.none, "premise: nothing to reinstall")
        XCTAssertNil(line([failed], .needsSetup), "no Reinstall…, nothing waits")
    }

    /// Builds over a stand-in with a free Apple ID's Apple TV app, one build
    /// of it and Xcode's setup not ready: the reason is a line under the
    /// header, with Open Apple TV settings, whose press goes where it says.
    func testBuildsShowsTheReasonWithOpenAppleTVSettings() async throws {
        try AccessibilityTree.requireServed()
        let cli = try buildsCLI(status: F.statusLine(rows: F.twoFailing))
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        config.postNote = { _ in }
        _ = try await config.loadApps()
        let builds = BuildsStore(runner: cli.runner)
        _ = try await builds.load()
        XCTAssertEqual(builds.builds.count, 1, "premise: one build of the Apple TV app")
        let xcodeTV = F.store(cli)
        await xcodeTV.refresh(tv: nil)
        XCTAssertEqual(xcodeTV.readiness, .needsSetup, "premise: the setup isn't ready")
        final class Pressed { var count = 0 }
        let pressed = Pressed()
        let view = BuildsView(store: builds, config: config, artwork: ArtworkStore(runner: cli.runner),
                              staged: StagedIPAStore(runner: cli.runner), devices: DevicesStore(runner: cli.runner),
                              settings: SettingsStore(runner: cli.runner), appUpdates: nil, xcodeTV: xcodeTV,
                              onOpenAppleTVSettings: { pressed.count += 1 })
        let box = hosted(view, size: NSSize(width: 1100, height: 600))
        settle(box, seconds: 0.3)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        let said = try XCTUnwrap(nodes.first { ($0.value as? String) == PaidOnly.xcodeTVSetup },
                                 "the reason isn't on the page: \(shown)")
        let open = try XCTUnwrap(nodes.first {
            $0.role == kAXButtonRole && $0.name == SettingsRow.appleTV.openLabel
        }, "no \(SettingsRow.appleTV.openLabel)")
        XCTAssertNotEqual(open.enabled, false)
        let line = try XCTUnwrap(AccessibilityTree.frame(of: said))
        let button = try XCTUnwrap(AccessibilityTree.frame(of: open))
        XCTAssertTrue(line.minY < button.midY && button.midY < line.maxY, "beside the line: \(line), \(button)")
        let reinstall = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Reinstall…" },
                                      "premise: the build's Reinstall…")
        XCTAssertEqual(reinstall.enabled, false, "premise: Reinstall… waits for the setup")
        try clickButton(named: SettingsRow.appleTV.openLabel, in: box.window)
        settle(box, seconds: 0.2)
        XCTAssertEqual(pressed.count, 1)
    }

    /// A stand-in for Builds: a free account with `example`, an Apple TV app
    /// set to Sideload, one build of it, the paired TV, and `status` for
    /// `--xcode-tv-status`.
    private func buildsCLI(status: String) throws -> ScriptCLI {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcode_tv_builds_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try status.write(to: dir.appending(path: "status"), atomically: true, encoding: .utf8)
        let p = AppDetailLayoutTests.printing
        return try ScriptCLI(#"""
        d='\#(dir.path)'
        case " $* " in
          *" --xcode-tv-status "*) cat "$d/status"; printf '\n' ;;
          *" --list "*) \#(p([#"{"type":"account","account":"free"}"#, Self.tvApp])) ;;
          *" --builds "*) \#(p([BuildFixtures.buildLine()])) ;;
          *" --devices "*) \#(p([F.tvLine, AppDetailLayoutTests.devicesEnd])) ;;
        esac
        exit 0
        """#, test: self)
    }

    // MARK: Every Apple TV gate the app builds has the Xcode route

    /// A view with no Xcode route (`xcodeTV` nil) falls back on the paid-only
    /// words for an Apple TV app (`PaidOnly.sideloadTVApp`,
    /// `BuildTargetBar.needsPaidAccountTVHelp`), which are false for a free
    /// Apple ID. So every place the app itself builds a view that gates an
    /// Apple TV control hands it the window's route: the Cache pane's and a
    /// device page's Add App included. Only tests build one without it.
    func testEveryAppleTVGateTheAppBuildsHasTheXcodeRoute() throws {
        let gates = ["AddAppSheet", "AppDetailView", "BuildsView", "SettingsView", "AppleTVSettingsSection",
                     "AppleTVDetailView", "AddAppleTVSheet", "DeviceDetailView", "SidebarView"]
        var found: [String: Int] = [:]
        var missing: [String] = []
        for (path, source) in try ObservableStoresTests.appSources() {
            let code = NoRealDefaultsTests.blankCommentsAndStrings(source)
            for name in gates {
                for arguments in Self.callArguments(of: name, in: code) {
                    found[name, default: 0] += 1
                    if !arguments.contains("xcodeTV:") { missing.append("\(path): \(name)(…)") }
                }
            }
        }
        for name in gates {
            XCTAssertGreaterThan(found[name] ?? 0, 0, "premise: the scan found where the app builds \(name)")
        }
        XCTAssertGreaterThanOrEqual(found["AddAppSheet"] ?? 0, 3, "the sidebar's, the Cache pane's and a device page's")
        XCTAssertEqual(missing, [], "built with no Xcode route, so a free Apple ID reads the paid-only words")
    }

    /// The text between the parentheses of each call `name(…)` in `code`
    /// (comments and strings blanked), parentheses balanced: not a longer
    /// name ending in `name`, nor `name.member(…)`.
    static func callArguments(of name: String, in code: String) -> [String] {
        let chars = Array(code), target = Array(name + "(")
        var found: [String] = []
        var i = 0
        while i + target.count <= chars.count {
            guard chars[i] == target[0], chars[i..<i + target.count].elementsEqual(target) else { i += 1; continue }
            if i > 0, chars[i - 1].isLetter || chars[i - 1].isNumber || chars[i - 1] == "_" || chars[i - 1] == "." {
                i += 1; continue
            }
            var depth = 0, j = i + target.count - 1
            repeat {
                if chars[j] == "(" { depth += 1 } else if chars[j] == ")" { depth -= 1 }
                j += 1
            } while depth > 0 && j < chars.count
            found.append(String(chars[(i + target.count)..<max(i + target.count, j - 1)]))
            i = j
        }
        return found
    }

    func testTheCallScanFindsEachCallAndItsArguments() {
        let code = """
            AddAppSheet(store: s, onAdded: { f($0) }, xcodeTV: x)
            MyAddAppSheet(store: s)
            AddAppSheet.Prefill(staged: r)
            let v = AddAppSheet(store: s)
            """
        XCTAssertEqual(Self.callArguments(of: "AddAppSheet", in: code),
                       ["store: s, onAdded: { f($0) }, xcodeTV: x", "store: s"])
    }

    // MARK: Settings' row

    func testSettingsRowWords() async throws {
        XCTAssertEqual(XcodeTVText.title, "Free Apple ID through Xcode")
        XCTAssertEqual(XcodeTVText.state(ready: true), "Ready")
        XCTAssertEqual(XcodeTVText.state(ready: false), "Needs setup")
        XCTAssertEqual(XcodeTVText.ready, "Ready")
        XCTAssertEqual(XcodeTVText.needsSetup, "Needs setup")

        try AccessibilityTree.requireServed()
        for (rows, word) in [(F.allOK, "Ready"), (F.twoFailing, "Needs setup")] {
            let (store, cli) = try await F.loaded(rows: rows, test: self)
            let box = try await settingsRow(cli, store: store)
            let shown = try AccessibilityTree.nodes(in: box.window).compactMap { $0.value as? String }
            XCTAssertTrue(shown.contains(XcodeTVText.title), "\(shown)")
            XCTAssertTrue(shown.contains(word), "\(word): \(shown)")
        }
    }

    /// Settings › Apple TV, on a free account, with `store`.
    private func settingsRow(_ cli: ScriptCLI, store: XcodeTVStore) async throws -> Hosted {
        let settings = SettingsStore(runner: cli.runner)
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let view = AppleTVSettingsSection(store: settings, devicesStore: devices, account: .free,
                                          onAddAppleTV: {}, xcodeTV: store)
            .padding(Metrics.paneGutter)
        let box = hosted(view, size: NSSize(width: 760, height: 900))
        settle(box)
        return box
    }

    /// Settings › Apple TV as the page lays it out, in a pane `width` wide:
    /// inside the page's gutter and the Other card's padding, so the
    /// checklist gets the column it has there.
    private func settingsPane(_ cli: ScriptCLI, store: XcodeTVStore, width: CGFloat) async throws -> Hosted {
        let settings = SettingsStore(runner: cli.runner)
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let view = AppleTVSettingsSection(store: settings, devicesStore: devices, account: .free,
                                          onAddAppleTV: {}, xcodeTV: store)
            .padding(Metrics.cardPadding)
            .padding(Metrics.paneGutter)
        let box = hosted(view, size: NSSize(width: width, height: 900))
        settle(box)
        return box
    }

    /// The longest step, Xcode's pairing how-to (FIX_PAIR_27, spec §11.6),
    /// shows in full where it's narrowest: the 560 pt Add Apple TV sheet,
    /// and Settings › Apple TV at the window's minimum width, beside the
    /// widest sidebar and the usual one. On a row to do, which has Open
    /// Xcode beside it, and on one waiting, which has none. Its tooltip is
    /// still the whole of it.
    func testTheLongestStepShowsInFullWhereItsNarrowest() async throws {
        try AccessibilityTree.requireServed()
        let toDo = F.keys.map { key in
            key == "tv-in-xcode" ? F.Row(key: key, ok: false, fix: F.pairInXcode, action: "open-xcode")
                : key == "tvos-supported" ? F.Row(key: key, ok: false, fix: F.tvosWaits, waiting: true)
                : F.Row(key: key, ok: true)
        }
        let oneLine = NSLayoutManager().defaultLineHeight(for: AppFont.monoSmallNSFont)
        func assertWhole(_ box: Hosted, _ place: String) throws {
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let step = try XCTUnwrap(nodes.first { ($0.value as? String) == F.pairInXcode }, "\(place): no step")
            XCTAssertEqual(step.help, F.pairInXcode, "\(place): the whole step in its tooltip")
            let frame = try XCTUnwrap(AccessibilityTree.frame(of: step), "\(place): no frame")
            // The lines the whole step takes at the width it's drawn at.
            let whole = (F.pairInXcode as NSString).boundingRect(
                with: NSSize(width: frame.width + 1, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin], attributes: [.font: AppFont.monoSmallNSFont]
            ).height
            let (shown, needed) = ((frame.height / oneLine).rounded(), (whole / oneLine).rounded())
            XCTAssertGreaterThanOrEqual(needed, 3, "premise: \(place) wraps it")
            XCTAssertGreaterThanOrEqual(shown, needed,
                                        "\(place): cut to \(shown) of its \(needed) lines at \(frame.width) pt")
        }
        for (rows, row) in [(toDo, "to do"), (F.twoFailing, "waiting")] {
            for pane in [PaneFit.widestSidebarWidth, PaneFit.defaultWidths[0]] {
                let (store, cli) = try await F.loaded(rows: rows, test: self)
                let box = try await settingsPane(cli, store: store, width: pane)
                try assertWhole(box, "Settings in a \(pane) pt pane, a row \(row)")
                takeDown(box)
            }
            let (store, cli) = try await F.loaded(rows: rows, test: self)
            if row == "to do" {
                // These rows name a TV, so before pairing the sheet says
                // "Pair it below." on them; the row to do shows once the
                // sheet has paired its TV: the checklist for it, in the
                // sheet's column.
                await store.refresh(tv: F.tv)
                let paired = hosted(XcodeTVChecklistView(store: store, tv: F.tv, pairsHere: true)
                    .padding(Metrics.paneGutter), width: AddAppleTVSheet.width)
                settle(paired)
                try assertWhole(paired, "Add Apple TV once paired, a row \(row)")
                takeDown(paired)
                continue
            }
            let appleTV = AppleTVStore(runner: cli.runner)
            let sheet = hosted(AddAppleTVSheet(store: appleTV, settings: SettingsStore(runner: cli.runner),
                                               account: .free, xcodeTV: store), width: AddAppleTVSheet.width)
            settle(sheet, seconds: 0.6)
            try assertWhole(sheet, "Add Apple TV, a row \(row)")
            appleTV.cancelPairing()
            takeDown(sheet)
        }
    }

    func testSameAppleIDLine() async throws {
        XCTAssertEqual(XcodeTVText.sameAppleID, "This Apple ID also signs LiveContainer. A separate free Apple "
            + "ID in Xcode keeps them from replacing each other's certificates.")
        XCTAssertEqual(XcodeTVChecklistView.sameAppleIDLine(try F.status(F.statusLine(rows: F.allOK, sameAppleID: true))),
                       XcodeTVText.sameAppleID)
        XCTAssertNil(XcodeTVChecklistView.sameAppleIDLine(try F.status(F.statusLine(rows: F.allOK))))
        XCTAssertNil(XcodeTVChecklistView.sameAppleIDLine(nil))

        try AccessibilityTree.requireServed()
        for same in [true, false] {
            let (store, cli) = try await F.loaded(rows: F.allOK, sameAppleID: same, test: self)
            let box = try await settingsRow(cli, store: store)
            let lines = try AccessibilityTree.nodes(in: box.window).filter { ($0.value as? String) == XcodeTVText.sameAppleID }
            XCTAssertEqual(lines.count, same ? 1 : 0, "same Apple ID \(same)")
        }
    }

    /// Settings › Apple TV says Ready with no rows once the setup is ready,
    /// so the dim line under Ready names the team in use, by team ID alone,
    /// whole in its tooltip: "Uses the free team ABCDE12345." Not before
    /// Ready (the free Apple ID row names it then), not until the team is
    /// saved, not where the rows show once Ready, and not with no team.
    func testSettingsNamesTheTeamUnderReady() async throws {
        let line = XcodeTVText.usesTeam(F.team)
        XCTAssertEqual(line, "Uses the free team ABCDE12345.")
        let ready = try F.status(F.statusLine(rows: F.allOK))
        XCTAssertEqual(XcodeTVChecklistView.readyTeamLine(ready, rowsWhenReady: false), line)
        XCTAssertNil(XcodeTVChecklistView.readyTeamLine(ready, rowsWhenReady: true),
                     "where the rows show, the free Apple ID row names it")
        XCTAssertNil(XcodeTVChecklistView.readyTeamLine(try F.status(F.statusLine(rows: F.twoFailing)),
                                                         rowsWhenReady: false), "not before Ready")
        XCTAssertNil(XcodeTVChecklistView.readyTeamLine(try F.status(F.statusLine(rows: F.allOK, teamSaved: false)),
                                                         rowsWhenReady: false), "not Ready until the team is saved")
        XCTAssertNil(XcodeTVChecklistView.readyTeamLine(try F.status(F.statusLine(rows: F.allOK, teamID: nil)),
                                                         rowsWhenReady: false), "no team")
        XCTAssertNil(XcodeTVChecklistView.readyTeamLine(nil, rowsWhenReady: false), "no answer yet")

        try AccessibilityTree.requireServed()
        let (store, cli) = try await F.loaded(rows: F.allOK, test: self)
        XCTAssertTrue(store.isReady, "premise: the setup is ready")
        let box = try await settingsRow(cli, store: store)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertFalse(shown.contains(F.labels["apple-id"] ?? ""), "premise: Settings shows no rows once Ready: \(shown)")
        XCTAssertTrue(shown.contains(XcodeTVText.ready), "premise: Ready: \(shown)")
        let said = nodes.filter { ($0.value as? String) == line }
        XCTAssertEqual(said.count, 1, "the team, once, under Ready: \(shown)")
        if let said = said.first {
            XCTAssertEqual(said.help, line, "whole in its tooltip")
            let title = try XCTUnwrap(nodes.first { ($0.value as? String) == XcodeTVText.title })
            let top = { (node: AccessibilityTree.Node) in AccessibilityTree.frame(of: node)?.minY ?? 0 }
            XCTAssertLessThan(top(title), top(said), "under the row's name and Ready")
        }
    }

    // MARK: What opens on a free account

    /// Spec §5.1: Add Apple TV… opens for a free account before the setup
    /// check passes, because the checklist lives in its sheet, above pairing.
    func testAddAppleTVOpensOnFreeBeforeReady() async throws {
        XCTAssertNil(AppleTVSettingsSection.addLock(account: .free, xcodeTVRoute: true))
        XCTAssertNil(AppleTVSettingsSection.addLock(account: .paid, xcodeTVRoute: true))
        XCTAssertEqual(AppleTVSettingsSection.addLock(account: .free, xcodeTVRoute: false), PaidOnly.settings,
                       "a view with no Xcode route: the paid-only reason")

        try AccessibilityTree.requireServed()
        let (store, cli) = try await F.loaded(rows: F.twoFailing, test: self)
        XCTAssertFalse(store.isReady)
        let box = try await settingsRow(cli, store: store)
        let add = try XCTUnwrap(try AccessibilityTree.nodes(in: box.window).first {
            $0.role == kAXButtonRole && $0.name == AppleTVSettingsSection.addLabel
        }, "no Add Apple TV…")
        XCTAssertNotEqual(add.enabled, false, "Add Apple TV… waits for the checklist it holds")

        // The sheet: the checklist above pairing, which still searches.
        let appleTV = AppleTVStore(runner: cli.runner)
        let settings = SettingsStore(runner: cli.runner)
        let sheet = hosted(AddAppleTVSheet(store: appleTV, settings: settings, account: .free, xcodeTV: store),
                           width: 560)
        settle(sheet, seconds: 0.6)
        let nodes = try AccessibilityTree.nodes(in: sheet.window)
        let title = try XCTUnwrap(nodes.first { ($0.value as? String) == XcodeTVText.title }, "no checklist")
        let row = try XCTUnwrap(nodes.first { ($0.value as? String) == F.openXcodeOnce }, "no failing row")
        let pairing = try XCTUnwrap(nodes.first {
            guard let text = $0.value as? String else { return false }
            return text == AddAppleTVSheet.searchingLine || text.hasPrefix("Pair Apple TV")
                || text == AddAppleTVSheet.instructions
        }, "no pairing")
        let top = { (node: AccessibilityTree.Node) in AccessibilityTree.frame(of: node)?.minY ?? 0 }
        XCTAssertLessThan(top(title), top(pairing), "the checklist is above pairing")
        XCTAssertLessThan(top(row), top(pairing))
        await eventually({ cli.argv().contains("--json --pair-apple-tv") }, "pairing still starts: \(cli.argv())")
        appleTV.cancelPairing()

        // A paid account's sheet has no checklist.
        let paid = hosted(AddAppleTVSheet(store: AppleTVStore(runner: cli.runner), settings: settings, account: .paid,
                                          xcodeTV: store), width: 560)
        settle(paid, seconds: 0.3)
        XCTAssertFalse(try AccessibilityTree.nodes(in: paid.window).contains { ($0.value as? String) == XcodeTVText.title })
    }

    /// Whether the window's Add Apple TV sheet is up.
    final class SheetShown: ObservableObject {
        @Published var sheet = true
    }

    /// A window that opens Add Apple TV as the app does: a sheet. With an
    /// account, and the Xcode route's store for a free one.
    struct PresentsAddAppleTV: View {
        @ObservedObject var shown: SheetShown
        @PassedThrough var store: AppleTVStore
        @PassedThrough var settings: SettingsStore
        var account: AccountMode? = nil
        @PassedThrough var xcodeTV: XcodeTVStore? = nil

        var body: some View {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                .sheet(isPresented: $shown.sheet) {
                    AddAppleTVSheet(store: store, settings: settings, account: account, xcodeTV: xcodeTV)
                }
        }
    }

    /// Add Apple TV opens 560 pt wide, the width its checklist and pairing
    /// steps were laid out for, and inside the window at its minimum size.
    /// Its height follows its content
    /// (`testAddAppleTVFollowsItsContentInEachState`).
    func testAddAppleTVOpens560WideInsideTheSmallestWindow() async throws {
        let cli = try F.cli(status: F.statusLine(rows: F.allOK), test: self)
        let appleTV = AppleTVStore(runner: cli.runner)
        let shown = SheetShown()
        let box = hosted(PresentsAddAppleTV(shown: shown, store: appleTV, settings: SettingsStore(runner: cli.runner)))
        await eventually({ box.window.attachedSheet != nil }, "the sheet never opened")
        settle(box, seconds: 0.3)
        let sheet = try XCTUnwrap(box.window.attachedSheet)
        let content = sheet.contentRect(forFrameRect: sheet.frame)
        XCTAssertEqual(AddAppleTVSheet.width, 560)
        XCTAssertEqual(content.width, AddAppleTVSheet.width, "opened at \(content.size)")
        XCTAssertLessThanOrEqual(content.height, AddAppleTVSheet.maxHeight, "opened at \(content.size)")
        let window = box.window.contentRect(forFrameRect: box.window.frame)
        XCTAssertEqual(window.size, NSSize(width: Metrics.windowMinWidth, height: Metrics.windowMinHeight),
                       "premise: the window at its minimum size")
        XCTAssertLessThanOrEqual(content.height, window.height, "taller than the smallest window: \(content.size)")
        XCTAssertGreaterThanOrEqual(sheet.frame.minY, box.window.frame.minY - 0.5,
                                    "runs past the window's bottom: \(sheet.frame) in \(box.window.frame)")
        appleTV.cancelPairing()
        shown.sheet = false
        await eventually({ box.window.attachedSheet == nil }, "the sheet never closed")
    }

    /// On a free Apple ID before pairing, Add Apple TV shows the checklist
    /// with Xcode's pairing how-to whole, the instructions, and "Looking for
    /// an Apple TV waiting to pair…", whose line shows whole above the
    /// footer's divider at the default scroll, not on it or under it. At
    /// the room a sheet has (`Metrics.sheetRoom`) this content scrolls a
    /// little: its bottom margin is below the fold.
    func testAFreeAddAppleTVShowsItsSearchingLineAboveTheFooter() async throws {
        try AccessibilityTree.requireServed()
        let (store, cli) = try await F.loaded(rows: F.twoFailing, test: self)
        // A pairing run that keeps looking, as one does until a TV is
        // waiting, until it's canceled.
        let looking = try ScriptCLI(#"""
            case " $* " in
              *" --pair-apple-tv "*) i=0; while [ "$i" -lt 600 ]; do /bin/sleep 0.1; i=$((i+1)); done ;;
            esac
            exit 0
            """#, test: self)
        let appleTV = AppleTVStore(runner: looking.runner)
        let box = hosted(AddAppleTVSheet(store: appleTV, settings: SettingsStore(runner: cli.runner), account: .free,
                                         xcodeTV: store),
                         size: NSSize(width: AddAppleTVSheet.width, height: AddAppleTVSheet.maxHeight))
        addTeardownBlock { appleTV.cancelPairing() }
        settle(box, seconds: 0.6)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains(F.pairInXcode), "premise: the pairing how-to: \(shown)")
        let line = try XCTUnwrap(nodes.first { ($0.value as? String) == AddAppleTVSheet.searchingLine },
                                 "no searching line: \(shown)")
        let cancel = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Cancel" }, "no Cancel")
        let said = try XCTUnwrap(AccessibilityTree.frame(of: line), "the line has no frame")
        let footer = try XCTUnwrap(AccessibilityTree.frame(of: cancel), "Cancel has no frame")
        // The footer's divider, 1 pt, is a gutter above Cancel.
        XCTAssertLessThanOrEqual(said.maxY, footer.minY - Metrics.paneGutter - 1,
                                 "the searching line runs into the footer: \(said) over Cancel at \(footer)")
        XCTAssertTrue(cli.argv().allSatisfy { !$0.contains("--pair-apple-tv") }, "premise: pairing has its own CLI")
        await eventually({ looking.argv().contains("--json --pair-apple-tv") }, "premise: it's looking: \(looking.argv())")
    }

    // MARK: Add Apple TV's height

    /// Where a stand-in pairing run stops: each of Add Apple TV's states.
    enum PairingStep: String, CaseIterable {
        case searching, choosing, pin, pairing, paired, failed

        /// Whether the sheet's store is at this step.
        func shows(_ pairing: AppleTVStore.Pairing) -> Bool {
            switch (self, pairing) {
            case (.searching, .searching), (.choosing, .choosing), (.pin, .needsPIN), (.pairing, .pairing),
                 (.paired, .paired), (.failed, .failed):
                return true
            default:
                return false
            }
        }

        /// The steps after the PIN is sent.
        var afterPIN: Bool { self == .pairing || self == .paired }
    }

    private static func printed(_ json: String) -> String { "printf '%s\\n' '\(json)'" }
    /// A run that keeps going, as one does until a TV answers, until it's
    /// canceled (60 s at most).
    private static let keepsGoing = #"i=0; while [ "$i" -lt 600 ]; do /bin/sleep 0.1; i=$((i+1)); done"#
    private static func foundTV(_ identifier: String) -> String {
        printed(#"{"type":"appletv-found","name":"\#(F.tvName)","identifier":"\#(identifier)"}"#)
    }
    private static let asksPIN = printed(#"{"type":"appletv-pin","name":"\#(F.tvName)"}"#)
    /// No apostrophe: the stand-in prints it inside a shell's single quotes.
    private static let noAnswer = "The Apple TV did not answer. Check that it is on and on the same network as this Mac."
    private static let pairingPIN = "482913"

    /// A stand-in `graft` whose `--pair-apple-tv` stops at `step`, a failed
    /// run with `failure` as its message.
    private func pairingCLI(_ step: PairingStep, failure: String) throws -> ScriptCLI {
        let lines: [String]
        switch step {
        case .searching:
            lines = [Self.keepsGoing]
        case .choosing:
            lines = [Self.foundTV("P-1"), Self.foundTV("P-2"),
                     Self.printed(#"{"type":"appletv-pair-failed","kind":"appletv-several","message":"Several"}"#),
                     "exit 8"]
        case .pin:
            lines = [Self.foundTV("P-1"), Self.asksPIN, Self.keepsGoing]
        case .pairing:
            lines = [Self.foundTV("P-1"), Self.asksPIN, "IFS= read -r pin", Self.keepsGoing]
        case .paired:
            lines = [Self.foundTV("P-1"), Self.asksPIN, "IFS= read -r pin",
                     Self.printed(#"{"type":"appletv-paired","udid":"\#(F.tv)","replaced":false}"#),
                     Self.printed(F.tvLine), "exit 0"]
        case .failed:
            lines = [Self.printed(#"{"type":"appletv-pair-failed","kind":"appletv-unreachable","message":"\#(failure)"}"#),
                     "exit 8"]
        }
        return try ScriptCLI(lines.joined(separator: "\n"), test: self)
    }

    /// Add Apple TV as it's drawn over its window: the sheet's size; the
    /// scroll view's visible part and the bottom of the lowest thing in it,
    /// from the accessibility tree; and whether the content runs past the
    /// visible part.
    struct SheetFit {
        let size: CGSize
        let visible: CGRect
        let lowest: CGFloat
        /// How far the content runs past the visible part: what it scrolls.
        let overflow: CGFloat

        var scrolls: Bool { overflow > 1 }
        /// The content's own height: down to its lowest control, and the
        /// bottom margin under that.
        var content: CGFloat { lowest - visible.minY + Metrics.paneGutter }
        /// The footer's: its divider and buttons.
        var footer: CGFloat { size.height - visible.height }

        var said: String {
            "\(size.width) by \(size.height); content \(content), footer \(footer), visible \(visible.height), "
                + "scrolls \(overflow)"
        }
    }

    private func fit(of box: Hosted, _ place: String) throws -> SheetFit {
        let sheet = try XCTUnwrap(box.window.attachedSheet, "\(place): no sheet")
        let size = sheet.contentRect(forFrameRect: sheet.frame).size
        let scroll = try XCTUnwrap(Self.views(in: sheet.contentView).compactMap { $0 as? NSScrollView }
            .max { $0.frame.height < $1.frame.height }, "\(place): no scroll view")
        let document = try XCTUnwrap(scroll.documentView, "\(place): no document")
        let overflow = max(0, document.frame.height - scroll.contentView.bounds.height)
        // The sheet's own window isn't in the tree: its controls are in the
        // window it's over.
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let visible = try XCTUnwrap(nodes.filter { $0.role == kAXScrollAreaRole }
            .compactMap(AccessibilityTree.frame(of:)).max { $0.height < $1.height }, "\(place): no scroll area")
        let footer: Set<String> = ["Cancel", "Close", AddAppleTVSheet.tryAgainLabel]
        let roles: Set<String> = [kAXStaticTextRole, kAXButtonRole, kAXTextFieldRole, kAXTextAreaRole, kAXImageRole,
                                  kAXProgressIndicatorRole, kAXPopUpButtonRole, kAXCheckBoxRole, "AXLink"]
        let bottoms = nodes.filter { roles.contains($0.role) }.compactMap { node -> CGFloat? in
            guard let frame = AccessibilityTree.frame(of: node), frame.width > 0, frame.height > 0,
                  frame.minY >= visible.minY - 1 else { return nil }
            // The footer's buttons, under the scroll view.
            if node.role == kAXButtonRole, footer.contains(node.name), frame.minY >= visible.maxY - 1 { return nil }
            return frame.maxY
        }
        let lowest = try XCTUnwrap(bottoms.max(), "\(place): nothing in the scroll view")
        return SheetFit(size: size, visible: visible, lowest: lowest, overflow: overflow)
    }

    /// The frame of the first node in the open sheet that `match` picks,
    /// as the accessibility tree has it.
    private func frame(in box: Hosted, of what: String, _ place: String,
                       where match: (AccessibilityTree.Node) -> Bool) throws -> CGRect {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let node = try XCTUnwrap(nodes.first(where: match),
                                 "\(place): no \(what): \(nodes.compactMap { $0.value as? String })")
        return try XCTUnwrap(AccessibilityTree.frame(of: node), "\(place): \(what) has no frame")
    }

    /// Opens Add Apple TV as the app does, a sheet over a window at its
    /// minimum size; `close` takes it down.
    private func present(_ appleTV: AppleTVStore, settings: SettingsStore, account: AccountMode,
                         xcodeTV: XcodeTVStore?, _ place: String) async -> (Hosted, SheetShown) {
        let shown = SheetShown()
        let box = hosted(PresentsAddAppleTV(shown: shown, store: appleTV, settings: settings, account: account,
                                            xcodeTV: xcodeTV))
        await eventually({ box.window.attachedSheet != nil }, "\(place): the sheet never opened")
        return (box, shown)
    }

    private func close(_ box: Hosted, _ shown: SheetShown, _ appleTV: AppleTVStore, _ place: String) async {
        appleTV.cancelPairing()
        shown.sheet = false
        await eventually({ box.window.attachedSheet == nil }, "\(place): the sheet never closed")
        takeDown(box)
    }

    /// Add Apple TV over a window at its minimum size, for `account`, its
    /// pairing run stopped at `step`, measured (`fit`), read (`read`), then
    /// closed. A free Apple ID's has the checklist `rows` above pairing, with
    /// none the two rows to do of `F.twoFailing`. `startsFirst`: the run gets
    /// to `step` before the sheet opens, so the sheet opens at it.
    private func addAppleTV(at step: PairingStep, account: AccountMode, failure: String = noAnswer,
                            startsFirst: Bool = false, rows: [F.Row]? = nil, _ place: String,
                            reading read: (Hosted, SheetFit) throws -> Void = { _, _ in }) async throws -> SheetFit {
        let (checklist, cli) = try await F.loaded(rows: rows ?? F.twoFailing, test: self)
        let appleTV = AppleTVStore(runner: try pairingCLI(step, failure: failure).runner)
        addTeardownBlock { appleTV.cancelPairing() }
        if startsFirst {
            appleTV.startPairing()
            await eventually({ step.shows(appleTV.pairing) }, "\(place): premise: never got there: \(appleTV.pairing)")
        }
        let (box, shown) = await present(appleTV, settings: SettingsStore(runner: cli.runner), account: account,
                                         xcodeTV: account == .free ? checklist : nil, place)
        if step.afterPIN {
            await eventually({ PairingStep.pin.shows(appleTV.pairing) }, "\(place): no PIN asked: \(appleTV.pairing)")
            XCTAssertTrue(appleTV.submitPIN(Self.pairingPIN), "\(place): the PIN wasn't sent")
        }
        await eventually({ step.shows(appleTV.pairing) }, "\(place): never got there: \(appleTV.pairing)")
        if account == .free, step == .paired {
            await eventually({ checklist.status(for: F.tv) != nil }, "\(place): no checklist for the paired TV")
        }
        settle(box, seconds: 0.8)
        let measured = try fit(of: box, place)
        let read = Result { try read(box, measured) }
        await close(box, shown, appleTV, place)
        try read.get()
        return measured
    }

    /// K2: Add Apple TV's height follows its content in each pairing state,
    /// on a paid account and on a free one with the checklist above: the
    /// content's own height and the footer's (`AddAppleTVSheet.height`),
    /// with no empty space under the content, 560 wide, and up to the room
    /// a sheet has in the window at its smallest (`Metrics.sheetRoom`, 480),
    /// past which the content scrolls. A paid account's states all fit; a
    /// free account's, with two rows to do above pairing, are taller and
    /// stop there.
    func testAddAppleTVFollowsItsContentInEachState() async throws {
        XCTAssertEqual(AddAppleTVSheet.maxHeight, Metrics.sheetRoom)
        XCTAssertEqual(Metrics.sheetRoom, 480)
        XCTAssertEqual(AddAppleTVSheet.height(content: 200, footer: 61), 261)
        XCTAssertEqual(AddAppleTVSheet.height(content: 200.2, footer: 61), 262, "rounded up, so nothing scrolls")
        XCTAssertEqual(AddAppleTVSheet.height(content: 900, footer: 61), AddAppleTVSheet.maxHeight)
        XCTAssertEqual(AddAppleTVSheet.height(content: nil, footer: 61), AddAppleTVSheet.maxHeight, "before measuring")

        try AccessibilityTree.requireServed()
        for account in [AccountMode.paid, .free] {
            for step in PairingStep.allCases {
                let place = "\(account.rawValue), \(step.rawValue)"
                let fit = try await addAppleTV(at: step, account: account, place)
                XCTAssertEqual(fit.size.width, AddAppleTVSheet.width, "\(place): \(fit.said)")
                XCTAssertLessThanOrEqual(fit.size.height, AddAppleTVSheet.maxHeight, "\(place): \(fit.said)")
                if fit.scrolls {
                    XCTAssertEqual(fit.size.height, AddAppleTVSheet.maxHeight, accuracy: 0.5,
                                   "\(place) scrolls short of the room a sheet has: \(fit.said)")
                } else {
                    XCTAssertEqual(fit.size.height, AddAppleTVSheet.height(content: fit.content, footer: fit.footer),
                                   accuracy: 3, "\(place) doesn't follow its content: \(fit.said)")
                }
                if account == .paid { XCTAssertFalse(fit.scrolls, "\(place) scrolls: \(fit.said)") }
                if account == .free {
                    XCTAssertTrue(fit.scrolls, "\(place): premise: taller than the room a sheet has: \(fit.said)")
                }
            }
        }
    }

    /// K2: content taller than the room a sheet has in the window at its
    /// smallest stops the sheet there, 480 high, and scrolls: a long
    /// failure, on a paid account and under a free account's checklist.
    func testALongAddAppleTVStopsAtTheRoomASheetHasAndScrolls() async throws {
        try AccessibilityTree.requireServed()
        // Thirty lines, as JSON writes a line break.
        let long = (1...30).map { "Line \($0) of what went wrong." }.joined(separator: #"\n"#)
        for account in [AccountMode.paid, .free] {
            let place = "\(account.rawValue), a long failure"
            let fit = try await addAppleTV(at: .failed, account: account, failure: long, place)
            XCTAssertTrue(fit.scrolls, "\(place): premise: taller than the room a sheet has: \(fit.said)")
            XCTAssertEqual(fit.size.height, AddAppleTVSheet.maxHeight, accuracy: 0.5, "\(place): \(fit.said)")
            XCTAssertEqual(fit.size.width, AddAppleTVSheet.width, "\(place): \(fit.said)")
        }
    }

    /// A free Apple ID's Add Apple TV stops at the room a sheet has, with its
    /// pairing under the checklist, so it scrolls. What the person acts on
    /// is scrolled into view, inside the scroll view's visible part and so
    /// above the footer's divider: the PIN field and Pair, when the sheet
    /// asks for the PIN and when it opens asking for it, each Apple TV's
    /// button when several are waiting, and why pairing failed, whole, which
    /// Try again and Close in the footer act on: when it fails and when it
    /// opens failed, under two rows to do and under a taller checklist,
    /// every row to do (no Xcode yet).
    func testAFreeAddAppleTVScrollsWhatToActOnIntoView() async throws {
        try AccessibilityTree.requireServed()
        func assertInView(_ frame: CGRect, _ what: String, _ fit: SheetFit, _ place: String) {
            XCTAssertGreaterThanOrEqual(frame.minY, fit.visible.minY - 0.5,
                                        "\(place): \(what) is over the scroll view's top: \(frame) in \(fit.visible)")
            XCTAssertLessThanOrEqual(frame.maxY, fit.visible.maxY + 0.5,
                                     "\(place): \(what) is under the footer's divider: \(frame) in \(fit.visible)")
        }
        for startsFirst in [false, true] {
            let place = startsFirst ? "free, opened at the PIN" : "free, PIN"
            _ = try await addAppleTV(at: .pin, account: .free, startsFirst: startsFirst, place) { box, fit in
                XCTAssertTrue(fit.scrolls, "\(place): premise: taller than the room a sheet has: \(fit.said)")
                let field = try frame(in: box, of: "PIN field", place) {
                    $0.role == kAXTextFieldRole && $0.name == "PIN"
                }
                let pair = try frame(in: box, of: "Pair", place) { $0.role == kAXButtonRole && $0.name == "Pair" }
                assertInView(field, "the PIN field", fit, place)
                assertInView(pair, "Pair", fit, place)
            }
        }
        for (rows, checklist) in [(F.twoFailing, "two rows to do"), (F.noXcode, "every row to do")] {
            for startsFirst in [false, true] {
                let place = "free, \(checklist), " + (startsFirst ? "opened failed" : "failed")
                _ = try await addAppleTV(at: .failed, account: .free, startsFirst: startsFirst, rows: rows,
                                         place) { box, fit in
                    XCTAssertTrue(fit.scrolls, "\(place): premise: taller than the room a sheet has: \(fit.said)")
                    let failure = try frame(in: box, of: "the failure", place) { ($0.value as? String) == Self.noAnswer }
                    assertInView(failure, "the failure", fit, place)
                    // Its top is asked for, but the scroll stops at the
                    // content's end: under it, only the state's bottom margin.
                    XCTAssertEqual(fit.visible.maxY - failure.maxY, Metrics.paneGutter, accuracy: 2,
                                   "\(place): empty space under the failure: \(failure) in \(fit.visible)")
                }
            }
        }
        let place = "free, several TVs"
        let tvs = ["P-1", "P-2"].map { AppleTVStore.FoundTV(name: F.tvName, identifier: $0) }
        _ = try await addAppleTV(at: .choosing, account: .free, place) { box, fit in
            XCTAssertTrue(fit.scrolls, "\(place): premise: taller than the room a sheet has: \(fit.said)")
            for tv in tvs {
                let label = AppleTVStore.choiceLabel(tv, among: tvs)
                let button = try frame(in: box, of: label, place) { $0.role == kAXButtonRole && $0.name == label }
                assertInView(button, label, fit, place)
            }
        }
    }

    /// A free Apple ID's Add Apple TV at the room a sheet has, while it looks
    /// for a TV and while it pairs, shows as the wiki's picture does
    /// (docs/wiki/img/apple-tv-free-add.png): its top in view, 17 pt of
    /// scroll, and the line 3 pt above the footer's divider. Scrolling the
    /// PIN field and the choices into view leaves the steps after them so:
    /// the pairing after the PIN, and the search after a choice.
    func testAFreeAddAppleTVShowsItsTopWhileItSearchesAndPairs() async throws {
        try AccessibilityTree.requireServed()
        func assertAsTheWikiShows(_ box: Hosted, _ fit: SheetFit, line: String, _ place: String) throws {
            let title = try frame(in: box, of: "the title", place) {
                $0.role == "AXHeading" && (($0.value as? String) == AddAppleTVSheet.title || $0.name == AddAppleTVSheet.title)
            }
            let said = try frame(in: box, of: line, place) { ($0.value as? String) == line }
            XCTAssertEqual(title.minY - fit.visible.minY, Metrics.paneGutter, accuracy: 1,
                           "\(place): the top isn't in view: the title at \(title) in \(fit.visible)")
            XCTAssertEqual(fit.overflow, 17, accuracy: 0.5, "\(place): \(fit.said)")
            XCTAssertEqual(fit.visible.maxY - said.maxY, 3, accuracy: 0.5,
                           "\(place): the line over the divider: \(said) in \(fit.visible)")
        }
        _ = try await addAppleTV(at: .searching, account: .free, "free, searching") { box, fit in
            try assertAsTheWikiShows(box, fit, line: AddAppleTVSheet.searchingLine, "free, searching")
        }
        _ = try await addAppleTV(at: .pairing, account: .free, "free, pairing") { box, fit in
            try assertAsTheWikiShows(box, fit, line: "Pairing with \(F.tvName)…", "free, pairing")
        }

        // Several TVs, then the search for the one chosen.
        let place = "free, searching after a choice"
        let (checklist, cli) = try await F.loaded(rows: F.twoFailing, test: self)
        let several = [Self.foundTV("P-1"), Self.foundTV("P-2"),
                       Self.printed(#"{"type":"appletv-pair-failed","kind":"appletv-several","message":"Several"}"#),
                       "exit 8"].joined(separator: "\n")
        let pairing = try ScriptCLI("""
            case " $* " in
              *" --name "*) \(Self.keepsGoing); exit 0 ;;
            esac
            \(several)
            """, test: self)
        let appleTV = AppleTVStore(runner: pairing.runner)
        addTeardownBlock { appleTV.cancelPairing() }
        let (box, shown) = await present(appleTV, settings: SettingsStore(runner: cli.runner), account: .free,
                                         xcodeTV: checklist, place)
        await eventually({ PairingStep.choosing.shows(appleTV.pairing) }, "\(place): no choice: \(appleTV.pairing)")
        settle(box, seconds: 0.8)
        guard case let .choosing(tvs) = appleTV.pairing, let first = tvs.first else {
            return XCTFail("\(place): premise: several TVs: \(appleTV.pairing)")
        }
        appleTV.startPairing(tv: first)
        await eventually({ PairingStep.searching.shows(appleTV.pairing) }, "\(place): no search: \(appleTV.pairing)")
        await eventually({ pairing.argv().contains { $0.contains("--name P-1") } }, "\(place): \(pairing.argv())")
        settle(box, seconds: 0.8)
        let measured = try fit(of: box, place)
        let read = Result { try assertAsTheWikiShows(box, measured, line: AddAppleTVSheet.searchingLine, place) }
        await close(box, shown, appleTV, place)
        try read.get()
    }

    /// Where the paired TV's check stands in the hold test: it answers, it
    /// fails, or a failure from an earlier check of that TV is in the store
    /// as pairing ends and the new check answers.
    enum PairedCheck: String, CaseIterable {
        case answers, fails, staleFailureThenAnswers
    }

    /// Every height a sheet's content takes, in order, as AppKit resizes
    /// the sheet: a height that lasts one update is in it too.
    final class SheetHeights {
        var values: [CGFloat] = []
        var observer: NSObjectProtocol?
    }

    private func recordHeights(of sheet: NSWindow) -> SheetHeights {
        let heights = SheetHeights()
        heights.observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: sheet, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                heights.values.append(sheet.contentRect(forFrameRect: sheet.frame).height)
            }
        }
        addTeardownBlock {
            await MainActor.run {
                if let observer = heights.observer { NotificationCenter.default.removeObserver(observer) }
            }
        }
        return heights
    }

    /// Once a free Apple ID's Add Apple TV has paired, its checklist asks
    /// about the TV it paired, and has no rows until that answer, or a
    /// failure for it, lands. The sheet doesn't drop to that meanwhile, not
    /// even for one update: it keeps the height it had when pairing ended. A
    /// failure from an earlier check of that TV, still in the store, isn't
    /// the answer. Once the answer lands, or the check fails, it follows its
    /// content, straight to its new height, never the rowless one.
    func testAFreeAddAppleTVHoldsItsHeightUntilThePairedTVsAnswerLands() async throws {
        try AccessibilityTree.requireServed()
        for check in PairedCheck.allCases {
            let place = "free, paired, \(check.rawValue)"
            let dir = FileManager.default.temporaryDirectory.appending(path: "add_tv_\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
            try F.statusLine(rows: F.twoFailing).write(to: dir.appending(path: "status"), atomically: true,
                                                        encoding: .utf8)
            try F.statusLine(rows: F.allOK).write(to: dir.appending(path: "tv-status"), atomically: true,
                                                   encoding: .utf8)
            // While a gate is there, the run it holds waits (60 s at most).
            let answerGate = dir.appending(path: "hold-answer")
            let pairingGate = dir.appending(path: "hold-pairing")
            let fail = dir.appending(path: "fail")
            func touch(_ file: URL) {
                XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil), "premise: \(file)")
            }
            func waitsWhile(_ gate: URL) -> String {
                #"i=0; while [ -e '\#(gate.path)' ] && [ "$i" -lt 600 ]; do /bin/sleep 0.1; i=$((i+1)); done"#
            }
            // The paired TV's check waits for its gate, then answers, or
            // fails as a devicectl that timed out would.
            let xcode = try ScriptCLI(#"""
                d='\#(dir.path)'
                case " $* " in
                  *" --xcode-tv-status --device "*)
                    \#(waitsWhile(answerGate))
                    if [ -e "$d/fail" ]; then printf 'error: Check timed out.\n' >&2; exit 1; fi
                    cat "$d/tv-status"; printf '\n' ;;
                  *" --xcode-tv-status "*)
                    cat "$d/status"; printf '\n' ;;
                esac
                exit 0
                """#, test: self)
            final class Clock {
                var now = Date()
            }
            let clock = Clock()
            let checklist = F.store(xcode, clock: { clock.now })
            await checklist.refresh(tv: nil)
            XCTAssertNotNil(checklist.status, "\(place): premise: the checklist loaded")
            if check == .staleFailureThenAnswers {
                // An earlier check of the TV, before it was forgotten and
                // added again, timed out. Its 5 s have passed.
                touch(fail)
                await checklist.refresh(tv: F.tv)
                XCTAssertNotNil(checklist.checkFailure(for: F.tv), "\(place): premise: an earlier check failed")
                try FileManager.default.removeItem(at: fail)
                clock.now += 10
            }
            if check == .fails { touch(fail) }
            for gate in [answerGate, pairingGate] { touch(gate) }
            let pairing = try ScriptCLI([
                Self.foundTV("P-1"), Self.asksPIN, "IFS= read -r pin", waitsWhile(pairingGate),
                Self.printed(#"{"type":"appletv-paired","udid":"\#(F.tv)","replaced":false}"#),
                Self.printed(F.tvLine), "exit 0",
            ].joined(separator: "\n"), test: self)
            let appleTV = AppleTVStore(runner: pairing.runner)
            addTeardownBlock { appleTV.cancelPairing() }
            let (box, shown) = await present(appleTV, settings: SettingsStore(runner: xcode.runner), account: .free,
                                             xcodeTV: checklist, place)
            await eventually({ PairingStep.pin.shows(appleTV.pairing) }, "\(place): no PIN asked: \(appleTV.pairing)")
            XCTAssertTrue(appleTV.submitPIN(Self.pairingPIN), "\(place): the PIN wasn't sent")
            await eventually({ PairingStep.pairing.shows(appleTV.pairing) }, "\(place): not pairing: \(appleTV.pairing)")
            settle(box, seconds: 0.8)
            let ending = try fit(of: box, "\(place), pairing")
            let heights = recordHeights(of: try XCTUnwrap(box.window.attachedSheet, "\(place): no sheet"))

            try FileManager.default.removeItem(at: pairingGate)
            await eventually({ PairingStep.paired.shows(appleTV.pairing) }, "\(place): never paired: \(appleTV.pairing)")
            await eventually({ checklist.isChecking(F.tv) }, "\(place): premise: the paired TV is being checked")
            settle(box, seconds: 0.8)
            let held = try fit(of: box, "\(place), its answer on its way")
            XCTAssertNil(checklist.status(for: F.tv), "\(place): premise: the paired TV's answer is held back")
            XCTAssertEqual(checklist.checkFailure(for: F.tv) != nil, check == .staleFailureThenAnswers,
                           "\(place): premise: the store's failure for the TV")
            XCTAssertEqual(held.size.height, ending.size.height, accuracy: 0.5,
                           "\(place): the sheet dropped as pairing ended: \(ending.said), then \(held.said)")
            let waiting = heights.values
            XCTAssertTrue(waiting.allSatisfy { abs($0 - ending.size.height) < 0.5 },
                          "\(place): the sheet's heights while the answer was on its way: \(waiting)")

            try FileManager.default.removeItem(at: answerGate)
            await eventually({ !checklist.isChecking(F.tv) }, "\(place): the paired TV's check never ended")
            XCTAssertEqual(checklist.status(for: F.tv) == nil, check == .fails, "\(place): premise: its answer")
            settle(box, seconds: 0.8)
            let landed = try fit(of: box, "\(place), answered")
            if landed.scrolls {
                XCTAssertEqual(landed.size.height, AddAppleTVSheet.maxHeight, accuracy: 0.5, "\(place): \(landed.said)")
            } else {
                XCTAssertEqual(landed.size.height, AddAppleTVSheet.height(content: landed.content, footer: landed.footer),
                               accuracy: 3, "\(place): doesn't follow its content once answered: \(landed.said)")
            }
            if check == .fails {
                XCTAssertLessThan(landed.size.height, held.size.height - 50,
                                  "\(place): still held once the check failed: \(held.said), then \(landed.said)")
            }
            let after = heights.values.dropFirst(waiting.count)
            XCTAssertTrue(after.allSatisfy { $0 >= landed.size.height - 0.5 },
                          "\(place): the sheet's heights once the answer landed: \(Array(after)), to \(landed.said)")
            await close(box, shown, appleTV, place)
        }
    }

    /// Inside Add Apple TV, the step of the row for the Apple TV paired in
    /// Graft (`tv-in-graft`) is the sheet's own pairing, just below it: not
    /// the CLI's "choose Add Apple TV… in Settings › Apple TV", which is
    /// where the person already is. A row asking for a Default Apple TV
    /// keeps the CLI's words: pairing another TV doesn't choose one.
    /// Settings keeps the CLI's words.
    func testAddAppleTVsGraftPairingRowPointsAtItsOwnPairing() async throws {
        let pairBelow = XcodeTVText.pairBelow
        XCTAssertEqual(pairBelow, "Pair it below.")
        let chooseDefault = "Choose a Default Apple TV in Settings › Apple TV."
        // Only the tv-in-graft row, only where the sheet pairs, only while
        // it's to do.
        let rows = try F.status(F.statusLine(rows: F.twoFailing)).rows
        XCTAssertEqual(rows.map { XcodeTVChecklistView.fix($0, pairsHere: true) },
                       [nil, F.openXcodeOnce, nil, pairBelow, F.pairInXcode, F.tvosWaits])
        XCTAssertEqual(rows.map { XcodeTVChecklistView.fix($0, pairsHere: false) }, rows.map(\.fix))
        let done = try F.status(F.statusLine(rows: F.allOK)).rows
        XCTAssertEqual(done.map { XcodeTVChecklistView.fix($0, pairsHere: true) },
                       Array(repeating: nil as String?, count: done.count))
        try AccessibilityTree.requireServed()
        var askingDefault = F.twoFailing
        askingDefault[3] = F.Row(key: "tv-in-graft", ok: false, fix: chooseDefault)
        for (rows, cliWords, step) in [(F.twoFailing, F.addInGraft, pairBelow),
                                       (askingDefault, chooseDefault, chooseDefault)] {
            let (store, cli) = try await F.loaded(rows: rows, test: self)
            let appleTV = AppleTVStore(runner: cli.runner)
            let sheet = hosted(AddAppleTVSheet(store: appleTV, settings: SettingsStore(runner: cli.runner),
                                               account: .free, xcodeTV: store), width: 560)
            settle(sheet, seconds: 0.6)
            let nodes = try AccessibilityTree.nodes(in: sheet.window)
            let shown = nodes.compactMap { $0.value as? String }
            let fix = try XCTUnwrap(nodes.first { ($0.value as? String) == step },
                                    "the sheet's tv-in-graft row doesn't say \(step): \(shown)")
            XCTAssertEqual(fix.help, step, "the whole step in its tooltip")
            if step == pairBelow {
                XCTAssertFalse(shown.contains(cliWords), "the CLI's step, from inside the sheet: \(shown)")
            } else {
                XCTAssertFalse(shown.contains(pairBelow), "a missing default, pointed at pairing: \(shown)")
            }
            let pairing = try XCTUnwrap(nodes.first { ($0.value as? String) == AddAppleTVSheet.instructions },
                                        "no pairing")
            let top = { (node: AccessibilityTree.Node) in AccessibilityTree.frame(of: node)?.minY ?? 0 }
            XCTAssertLessThan(top(fix), top(pairing), "below it, as it says")
            XCTAssertTrue(shown.contains(F.openXcodeOnce), "the other rows keep the CLI's words")
            appleTV.cancelPairing()

            let settings = try await settingsRow(cli, store: store)
            let inSettings = try AccessibilityTree.nodes(in: settings.window).compactMap { $0.value as? String }
            XCTAssertTrue(inSettings.contains(cliWords), "Settings keeps the CLI's words: \(inSettings)")
            XCTAssertFalse(inSettings.contains(pairBelow), "\(inSettings)")
        }
    }

    /// The Default Apple TV, Add App's tvOS IPA (From IPA, and the Add it
    /// sends), and Build and Re-install of a TV app open on a free account
    /// only once Xcode's setup is ready, and say why until then. The tvOS
    /// profile stays a paid account's: a free account's Settings doesn't
    /// show it.
    func testTVControlsUnlockOnlyWhenReady() async throws {
        XCTAssertEqual(PaidOnly.xcodeTVSetup, "Finish setting up Free Apple ID through Xcode in Settings › Apple TV.")

        // Settings' Default Apple TV and tvOS profile.
        XCTAssertNil(AppleTVSettingsSection.defaultTVLock(account: .free, xcodeTV: .ready))
        XCTAssertEqual(AppleTVSettingsSection.defaultTVLock(account: .free, xcodeTV: .needsSetup), PaidOnly.xcodeTVSetup)
        XCTAssertNil(AppleTVSettingsSection.defaultTVLock(account: .free, xcodeTV: .needsSetup, asksForDefaultTV: true),
                     "the checklist asks for a Default Apple TV: its picker is how")
        XCTAssertFalse(AppleTVSettingsSection.showsProfile(account: .free))

        // Add App, From IPA.
        let tvIPA = tvInfo()
        XCTAssertEqual(FromIPA.xcodeTVLine(tvIPA, account: .free, xcodeTV: .needsSetup), PaidOnly.xcodeTVSetup)
        XCTAssertNil(FromIPA.xcodeTVLine(tvIPA, account: .free, xcodeTV: .ready))
        guard case let .fromIPA(_, _, _, delivery, _, _, platform) = FromIPA.request(
            tvIPA, file: URL(fileURLWithPath: "/x/Example.ipa"), action: .add(hold: false), name: "example-tv",
            displayName: "Example Player", delivery: AddAppSheet.delivery(chosen: .livecontainer, account: .free)
        ) else { return XCTFail("a From IPA add") }
        XCTAssertEqual(delivery, .sideload, "ready: it adds as Sideload, as on a paid account")
        XCTAssertEqual(platform, .tvos)

        // Build & Install and Re-install of a TV app.
        XCTAssertNil(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .tvos, xcodeTV: .ready))
        XCTAssertEqual(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .tvos,
                                                  xcodeTV: .needsSetup), PaidOnly.xcodeTVSetup)
        let tvApp = try F.app(platform: "tvos")
        let build = try buildRecord(app: "tv")
        XCTAssertNil(BuildsView.reinstallRefusal(for: build, apps: [tvApp], account: .free, xcodeTV: .ready))
        XCTAssertEqual(BuildsView.reinstallRefusal(for: build, apps: [tvApp], account: .free, xcodeTV: .needsSetup),
                       PaidOnly.xcodeTVSetup)

        // The device line: where the build goes once ready, and the way to
        // Settings › Apple TV until then.
        let tv = try F.device(F.tvLine)
        XCTAssertEqual(BuildTargetBar.target(devices: [tv], delivery: .sideload, account: .free, xcodeTV: .ready),
                       .fallback(name: F.tvName, mode: "Sideload", because: nil))
        XCTAssertEqual(BuildTargetBar.target(devices: [tv], delivery: .sideload, account: .free, xcodeTV: .needsSetup),
                       .needsXcodeTVSetup)
        XCTAssertTrue(BuildTarget.needsXcodeTVSetup.needsAttention)
        XCTAssertEqual(BuildTargetBar.line(for: .needsXcodeTVSetup, platform: .tvos), PaidOnly.xcodeTVSetup)
        XCTAssertEqual(BuildTargetBar.explanation(for: .needsXcodeTVSetup, platform: .tvos), PaidOnly.xcodeTVSetup)
        XCTAssertEqual(BuildTargetBar.settingsOffer(.needsXcodeTVSetup), SettingsRow.appleTV.openLabel)
        XCTAssertNil(BuildTargetBar.settingsOffer(.needsPaidAccount))
        XCTAssertNil(BuildTargetBar.switchOffer(.needsXcodeTVSetup, platform: .tvos), "no LiveContainer for a TV")
        XCTAssertEqual(AppDetailView.tvReadiness(platform: .tvos, .ready), .ready)
        XCTAssertNil(AppDetailView.tvReadiness(platform: .ios, .ready), "an iPhone app's gates don't ask")

        // While the first check runs, a gate says so in a neutral word, not
        // the setup reason, and waits; the setup reason and its button come
        // only once an answer says it isn't ready.
        XCTAssertEqual(PaidOnly.xcodeTVChecking, "Checking Xcode…")
        XCTAssertEqual(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .tvos,
                                                  xcodeTV: .checking), PaidOnly.xcodeTVChecking)
        XCTAssertEqual(BuildsView.reinstallRefusal(for: build, apps: [tvApp], account: .free, xcodeTV: .checking),
                       PaidOnly.xcodeTVChecking)
        XCTAssertEqual(BuildsView.refusalNote(PaidOnly.xcodeTVChecking), "checking Xcode")
        XCTAssertEqual(BuildsView.refusalNote(PaidOnly.xcodeTVSetup), "needs setup")
        XCTAssertEqual(AppleTVSettingsSection.defaultTVLock(account: .free, xcodeTV: .checking), PaidOnly.xcodeTVChecking)
        XCTAssertEqual(FromIPA.xcodeTVLine(tvIPA, account: .free, xcodeTV: .checking), PaidOnly.xcodeTVChecking)
        XCTAssertEqual(BuildTargetBar.target(devices: [tv], delivery: .sideload, account: .free, xcodeTV: .checking),
                       .checkingXcodeTV)
        XCTAssertFalse(BuildTarget.checkingXcodeTV.needsAttention, "a wait, not a problem")
        XCTAssertEqual(BuildTargetBar.line(for: .checkingXcodeTV, platform: .tvos), PaidOnly.xcodeTVChecking)
        XCTAssertNil(BuildTargetBar.settingsOffer(.checkingXcodeTV), "nothing to finish yet")

        // Hosted: the Default Apple TV picker and the tvOS profile field.
        try AccessibilityTree.requireServed()
        for (rows, opens) in [(F.allOK, true), (F.twoFailing, false)] {
            let (store, cli) = try await F.loaded(rows: rows, test: self)
            XCTAssertEqual(store.isReady, opens)
            let box = try await settingsRow(cli, store: store)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let picker = try XCTUnwrap(nodes.first { $0.role == kAXPopUpButtonRole }, "no Default Apple TV")
            XCTAssertEqual(picker.enabled != false, opens, "Default Apple TV, ready \(opens)")
            if !opens { XCTAssertEqual(picker.help, PaidOnly.xcodeTVSetup) }
            XCTAssertNil(nodes.first { $0.role == kAXTextFieldRole }, "a tvOS profile field, ready \(opens)")
            let names = Set(nodes.compactMap { ($0.value as? String) ?? $0.title }.map { $0.lowercased() })
            XCTAssertFalse(names.contains("tvos profile"), "the tvOS profile's label, ready \(opens)")
        }
    }

    /// The gates a paid account and a free account's iPhone and iPad apps
    /// go through don't move for Xcode's setup, ready or not
    /// (`PaidOnlyGateTests`, `FreeAccountTests` and the rest pass unedited).
    func testPaidAndFreeIPhoneLocksUnchanged() throws {
        for ready in [.ready, .checking, .needsSetup, nil] as [XcodeTVReadiness?] {
            XCTAssertEqual(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .ios,
                                                      xcodeTV: ready), PaidOnly.sideloadApp)
            XCTAssertNil(AppDetailView.buildRefusal(delivery: .livecontainer, account: .free, platform: .ios,
                                                    xcodeTV: ready))
            XCTAssertNil(AppDetailView.buildRefusal(delivery: .sideload, account: .paid, platform: .tvos,
                                                    xcodeTV: ready))
            XCTAssertNil(AppDetailView.buildRefusal(delivery: .sideload, account: .paid, platform: .ios,
                                                    xcodeTV: ready))
            XCTAssertNil(AppleTVSettingsSection.defaultTVLock(account: .paid, xcodeTV: ready))
            XCTAssertTrue(AppleTVSettingsSection.showsProfile(account: .paid))
            XCTAssertNil(FromIPA.xcodeTVLine(tvInfo(), account: .paid, xcodeTV: ready))
            XCTAssertNil(FromIPA.xcodeTVLine(iPhoneInfo(), account: .free, xcodeTV: ready))
            XCTAssertEqual(PaidOnly.appleTV(.paid, xcodeTV: ready, otherwise: PaidOnly.settings), nil)
        }
        // With no Xcode route in the view (nil), the paid-only reasons.
        XCTAssertEqual(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .tvos),
                       PaidOnly.sideloadTVApp)
        XCTAssertEqual(AppleTVSettingsSection.defaultTVLock(account: .free, xcodeTV: nil), PaidOnly.settings)
        XCTAssertTrue(AppleTVSettingsSection.showsProfile(account: nil), "an account not known yet shows it")
        XCTAssertNil(FromIPA.xcodeTVLine(tvInfo(), account: .free, xcodeTV: nil))
        XCTAssertEqual(BuildTargetBar.target(devices: [], delivery: .sideload, account: .free), .needsPaidAccount)
        // An iPhone app on a free account: LiveContainer, whatever Xcode says.
        XCTAssertEqual(AddAppSheet.delivery(chosen: .sideload, account: .free), .livecontainer)
        // Edit App's Delivery: an Apple TV app's picker is locked as on a
        // paid account, and on a free one it has no "needs a paid account"
        // tag (there's no LiveContainer for it to switch to).
        XCTAssertEqual(EditAppSheet.deliveryLock(app: try F.app(platform: "tvos"), account: .free),
                       AdvancedOptionsSection.tvosReason)
        XCTAssertFalse(EditAppSheet.showsFreeDeliveryTag(account: .free, platform: .tvos))
        XCTAssertTrue(EditAppSheet.showsFreeDeliveryTag(account: .free, platform: .ios))
        XCTAssertFalse(EditAppSheet.showsFreeDeliveryTag(account: .paid, platform: .ios))
        XCTAssertFalse(EditAppSheet.showsFreeDeliveryTag(account: nil, platform: .ios))
    }

    /// Build & Install waiting, for Xcode's setup or anything else, has no
    /// green dot: a green dot says it's ready to go. Its dot is dim, as the
    /// app's other waiting things are. A running build's stays amber.
    func testAWaitingBuildAndInstallHasNoGreenDot() async throws {
        let green = try AppPageLayoutBTests.drawn(Palette.success)
        let amber = try AppPageLayoutBTests.drawn(Palette.warn)
        let dim = try AppPageLayoutBTests.drawn(Palette.textDim)
        func isGreen(_ color: NSColor) -> Bool {
            abs(color.hueComponent - green.hueComponent) < 0.05 && color.saturationComponent > 0.3
        }
        /// The color at the middle of the dot: 7 pt wide, 14 pt in from the
        /// button's left edge, level with its title (`BuildButton`).
        func dot(_ state: BuildState, enabled: Bool) throws -> NSColor {
            let box = hosted(BuildButton(title: AppDetailView.buildLabel, state: state) {}
                .disabled(!enabled).padding(8), width: 240)
            settle(box, seconds: 0.2)
            defer { takeDown(box) }
            let content = try XCTUnwrap(box.window.contentView)
            let button = try XCTUnwrap(try AccessibilityTree.nodes(in: box.window).first {
                $0.role == kAXButtonRole && $0.name == AppDetailView.buildLabel
            }, "no Build & Install")
            let frame = try XCTUnwrap(AccessibilityTree.frame(of: button), "no frame")
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            let onScreen = NSRect(x: frame.minX + 14 + 3.5 - 1, y: screenHeight - frame.midY - 1, width: 2, height: 2)
            let rect = content.convert(box.window.convertFromScreen(onScreen), from: nil)
            let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: rect))
            content.cacheDisplay(in: rect, to: picture)
            return try XCTUnwrap(picture.colorAt(x: picture.pixelsWide / 2, y: picture.pixelsHigh / 2)?
                .usingColorSpace(.sRGB), "no pixel at the dot")
        }
        try AccessibilityTree.requireServed()
        XCTAssertTrue(isGreen(try dot(.idle, enabled: true)), "premise: an open Build & Install's dot is green")
        let waiting = try dot(.idle, enabled: false)
        XCTAssertFalse(isGreen(waiting), "a waiting Build & Install's dot is green: \(waiting)")
        XCTAssertLessThan(abs(waiting.hueComponent - dim.hueComponent), 0.06, "dim, as waiting things are: \(waiting)")
        XCTAssertFalse(isGreen(try dot(.ok, enabled: false)), "nor after a build that went well")
        let running = try dot(.running(stage: "sign"), enabled: false)
        XCTAssertLessThan(abs(running.hueComponent - amber.hueComponent), 0.05, "a running build's dot: \(running)")

        XCTAssertEqual(BuildButton.dotColor(.idle, enabled: true), Palette.success)
        XCTAssertEqual(BuildButton.dotColor(.idle, enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.dotColor(.ok, enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.dotColor(.failed(message: "x"), enabled: false), Palette.danger)
        XCTAssertFalse(BuildButton.glows(.idle, enabled: false))
        XCTAssertTrue(BuildButton.glows(.running(stage: "sign"), enabled: false))
    }

    /// A waiting Build & Install's title is dim too, not only its dot (ruling
    /// 287): a green title says "go". It's dim whenever the button can't be
    /// pressed: while the page waits, a failure's title too, and while a
    /// build runs, which disables the button itself. Red only on a failure
    /// the person can press; the dot keeps a failure's red either way.
    func testAWaitingBuildAndInstallDimsItsTitleToo() {
        XCTAssertEqual(BuildButton.labelColor(.idle, enabled: true), Palette.success)
        XCTAssertEqual(BuildButton.labelColor(.ok, enabled: true), Palette.success)
        XCTAssertEqual(BuildButton.labelColor(.cancelled, enabled: true), Palette.success)
        XCTAssertEqual(BuildButton.labelColor(.idle, enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.labelColor(.ok, enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.labelColor(.cancelled, enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.labelColor(.failed(message: "x"), enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.labelColor(.failed(message: "x"), enabled: true), Palette.danger)
        XCTAssertEqual(BuildButton.labelColor(.running(stage: "sign"), enabled: true), Palette.textDim)
        XCTAssertEqual(BuildButton.labelColor(.running(stage: "sign"), enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.dotColor(.failed(message: "x"), enabled: false), Palette.danger)
    }

    /// D1: a Build & Install that can't be pressed draws its title at
    /// `Palette.textDim` itself (`BuildButtonStyle`): waiting, waiting after
    /// a failure, and while a build runs. The plain style dimmed an off
    /// button's label again, to about half of textDim: #4B576C on #131C30,
    /// 2.33:1. The title's brightest pixels are textDim's, give or take
    /// rounding, and 3:1 or more against the fill at its top and at its
    /// bottom. One that can be pressed draws green, or red after a failure.
    /// An off one still takes no click and reads as off to VoiceOver; an
    /// open one's click goes through.
    func testAWaitingBuildAndInstallsTitleIsTextDimItself() async throws {
        try AccessibilityTree.requireServed()
        let dim = try AppPageLayoutBTests.drawn(Palette.textDim)
        let green = try AppPageLayoutBTests.drawn(Palette.success)
        let red = try AppPageLayoutBTests.drawn(Palette.danger)
        final class Presses {
            var count = 0
        }
        /// What `window` draws in `rect`, a frame from the accessibility
        /// tree (top-left based on the primary screen).
        func picture(of rect: CGRect, in window: NSWindow) throws -> NSBitmapImageRep {
            let content = try XCTUnwrap(window.contentView)
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            let bottomLeft = NSRect(x: rect.minX, y: screenHeight - rect.maxY, width: rect.width, height: rect.height)
            let inContent = content.convert(window.convertFromScreen(bottomLeft), from: nil)
            let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: inContent))
            content.cacheDisplay(in: inContent, to: picture)
            return picture
        }
        func colors(_ picture: NSBitmapImageRep) -> [NSColor] {
            (0..<picture.pixelsWide).flatMap { x in
                (0..<picture.pixelsHigh).compactMap { y in picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }
            }
        }
        func luminance(_ color: NSColor) -> Double {
            func linear(_ value: CGFloat) -> Double {
                let value = Double(value)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent)
                + 0.0722 * linear(color.blueComponent)
        }
        func contrast(_ one: NSColor, _ two: NSColor) -> Double {
            let (a, b) = (luminance(one), luminance(two))
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        func hex(_ color: NSColor) -> String {
            String(format: "#%02X%02X%02X", Int(color.redComponent * 255 + 0.5), Int(color.greenComponent * 255 + 0.5),
                   Int(color.blueComponent * 255 + 0.5))
        }

        let failed = BuildState.failed(message: "The iPhone was unplugged.")
        let cases: [(place: String, state: BuildState, enabled: Bool, title: NSColor)] = [
            ("waiting", .idle, false, dim),
            ("waiting after a failure", failed, false, dim),
            ("building", .running(stage: "sign"), true, dim),
            ("open", .idle, true, green),
            ("open after a failure", failed, true, red),
        ]
        for (place, state, enabled, expected) in cases {
            let running: Bool
            if case .running = state { running = true } else { running = false }
            let pressable = enabled && !running
            let presses = Presses()
            let box = hosted(BuildButton(title: AppDetailView.buildLabel, state: state) { presses.count += 1 }
                .disabled(!enabled).padding(8), width: 240)
            defer { takeDown(box) }
            settle(box, seconds: 0.2)
            let button = try XCTUnwrap(try AccessibilityTree.nodes(in: box.window).first {
                $0.role == kAXButtonRole && $0.name == AppDetailView.buildLabel
            }, "\(place): no Build & Install")
            XCTAssertEqual(button.enabled, pressable, "\(place): what it reads as to VoiceOver")
            let frame = try XCTUnwrap(AccessibilityTree.frame(of: button), "\(place): no frame")
            // The title: right of the dot (14 pt in, 7 wide, 7 after it),
            // inside the button's padding (14 across, 7 down).
            let title = colors(try picture(of: CGRect(x: frame.minX + 28, y: frame.minY + 7,
                                                      width: frame.width - 42, height: frame.height - 14),
                                           in: box.window))
            let brightest = try XCTUnwrap(title.max { luminance($0) < luminance($1) }, "\(place): no title pixels")
            XCTAssertTrue(AppPageLayoutBTests.same(brightest, expected),
                          "\(place): the title draws at \(hex(brightest)), not \(hex(expected))")
            if !pressable {
                // The fill in the padding above and under the title.
                for (end, y) in [("top", frame.minY + 2), ("bottom", frame.maxY - 3)] {
                    let fill = try XCTUnwrap(colors(try picture(of: CGRect(x: frame.midX, y: y, width: 1, height: 1),
                                                                in: box.window)).first, "\(place): no fill at the \(end)")
                    XCTAssertGreaterThanOrEqual(contrast(brightest, fill), 3,
                                                "\(place): \(hex(brightest)) on \(hex(fill)) at the fill's \(end)")
                }
            }
            try clickButton(named: AppDetailView.buildLabel, in: box.window)
            settle(box, seconds: 0.2)
            XCTAssertEqual(presses.count, pressable ? 1 : 0, "\(place): a click")
        }
    }

    /// D1's requirement, without the pixels: a waiting Build & Install's
    /// title, `Palette.textDim`, is at least 4.5:1 against `surface` and
    /// `bg`, as the palette's colors give it (WCAG's relative luminance).
    /// The pixel test above checks 3:1 on what's drawn: its samples are
    /// blended at the glyphs' edges.
    func testTextDimIsAtLeast4Point5To1OnSurfaceAndBg() throws {
        func luminance(_ color: Color) throws -> Double {
            let srgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB), "no sRGB form")
            func linear(_ value: CGFloat) -> Double {
                let value = Double(value)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(srgb.redComponent) + 0.7152 * linear(srgb.greenComponent)
                + 0.0722 * linear(srgb.blueComponent)
        }
        func contrast(_ one: Color, _ two: Color) throws -> Double {
            let (a, b) = (try luminance(one), try luminance(two))
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        let onSurface = try contrast(Palette.textDim, Palette.surface)
        let onBg = try contrast(Palette.textDim, Palette.bg)
        XCTAssertGreaterThanOrEqual(onSurface, 4.5, "textDim on surface")
        XCTAssertGreaterThanOrEqual(onBg, 4.5, "textDim on bg")
        XCTAssertEqual(onSurface, 4.504, accuracy: 0.001, "premise: the palette's colors as computed")
        XCTAssertEqual(onBg, 5.497, accuracy: 0.001, "premise: the palette's colors as computed")
    }

    /// `BuildButtonStyle` keeps what the plain style gives a button through
    /// accessibility: the same actions, AXPress running the action, and the
    /// same answer to whether AXFocused can be set. (With Full Keyboard
    /// Access off, as on the Mac these run on, neither style's button takes
    /// focus; a test host can't turn it on.)
    func testBuildButtonStyleKeepsThePlainStylesAccessibility() async throws {
        try AccessibilityTree.requireServed()
        final class Presses {
            var count = 0
        }
        struct Seen: Equatable {
            let actions: [String]
            let focusSettable: Bool
            let pressed: Int
        }
        func seen(ours: Bool) throws -> Seen {
            let presses = Presses()
            let button = Button { presses.count += 1 } label: { Text(AppDetailView.buildLabel).padding(8) }
            let styled = ours ? AnyView(button.buttonStyle(BuildButtonStyle())) : AnyView(button.buttonStyle(.plain))
            let box = hosted(styled.padding(8), width: 240)
            defer { takeDown(box) }
            settle(box, seconds: 0.2)
            let node = try XCTUnwrap(try AccessibilityTree.nodes(in: box.window).first {
                $0.role == kAXButtonRole && $0.name == AppDetailView.buildLabel
            }, "no button")
            var settable = DarwinBoolean(false)
            AXUIElementIsAttributeSettable(node.element, kAXFocusedAttribute as CFString, &settable)
            let actions = AccessibilityTree.actionNames(of: node)
            AccessibilityTree.press(node)
            settle(box, seconds: 0.2)
            return Seen(actions: actions, focusSettable: settable.boolValue, pressed: presses.count)
        }
        let plain = try seen(ours: false)
        XCTAssertEqual(plain.pressed, 1, "premise: AXPress presses a plain button")
        XCTAssertEqual(try seen(ours: true), plain)
    }

    /// A free Apple ID's TV page: the checklist where the developer-portal
    /// steps are, since Xcode registers the TV, and Copy UDID with Forget,
    /// with no Developer account row. A paid account's keeps the steps and
    /// the row.
    func testAFreeTVsPageShowsTheChecklistNotThePortalSteps() async throws {
        try AccessibilityTree.requireServed()
        let (store, cli) = try await F.loaded(rows: F.allOK, test: self)
        let line = F.tvLine.replacingOccurrences(of: #""developer_mode":true"#,
                                                 with: #""developer_mode":true,"registered":false"#)
        let device = try F.device(line)
        for account in ["free", "paid"] {
            let config = try await accountTestStore([accountEventLine(account)])
            let page = AppleTVDetailView(
                device: device, appleTV: AppleTVStore(runner: cli.runner), config: config,
                settings: SettingsStore(runner: cli.runner), delivery: DeviceDeliveryStore(runner: cli.runner),
                artwork: ArtworkStore(runner: cli.runner), xcodeTV: store
            )
            let box = hosted(page, size: NSSize(width: 700, height: 900))
            settle(box)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
            let checklist = nodes.contains { ($0.value as? String) == XcodeTVText.title }
            let portal = buttons.contains(AddAppleTVSheet.openPortalLabel)
            XCTAssertEqual(checklist, account == "free", "\(account): the checklist")
            XCTAssertEqual(portal, account == "paid", "\(account): the developer-portal steps")
            XCTAssertTrue(buttons.contains(AddAppleTVSheet.copyUDIDLabel), "\(account): Copy UDID: \(buttons)")
            let texts = nodes.compactMap { $0.value as? String }
            XCTAssertEqual(texts.contains("Developer account"), account == "paid", "\(account): \(texts)")
            XCTAssertEqual(texts.contains("Not registered"), account == "paid", "\(account): \(texts)")
        }
    }

    // MARK: Choosing a team

    /// Several free teams: the `choose-team` row lists their team IDs, and
    /// nothing else of the Apple ID (no names, no emails). A pick runs
    /// `--xcode-tv-team`; a refusal is said under the picker, in the CLI's
    /// words, with no alert.
    func testTeamPickerShowsTeamIDsOnly() async throws {
        let choosing = try F.status(F.statusLine(rows: F.choosing, teamID: nil, freeTeams: [F.team, F.otherTeam],
                                                 teamSaved: false))
        XCTAssertEqual(choosing.teamChoices, [F.team, F.otherTeam])
        XCTAssertEqual(try F.status(F.statusLine(rows: F.allOK)).teamChoices, [], "nothing to choose")

        try AccessibilityTree.requireServed()
        let cli = try F.cli(status: F.statusLine(rows: F.choosing, teamID: nil, freeTeams: [F.team, F.otherTeam],
                                                 teamSaved: false),
                            refuse: "Xcode doesn't list a free team \(F.otherTeam)", test: self)
        let store = F.store(cli)
        await store.refresh(tv: nil)
        XCTAssertEqual(cli.argv(), ["--json --xcode-tv-status"], "not ready: nothing is saved for the person")
        let box = hosted(XcodeTVChecklistView(store: store, tv: nil).padding(16), width: 520)
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let radios = nodes.filter { $0.role == kAXRadioButtonRole }.map { $0.title ?? $0.name }
        XCTAssertEqual(radios, [F.team, F.otherTeam], "the team IDs, and only those")
        XCTAssertFalse(nodes.contains { (($0.value as? String) ?? "").contains("@") }, "no email")

        do {
            try await store.chooseTeam(F.otherTeam)
            XCTFail("the refusal didn't throw")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Xcode doesn't list a free team \(F.otherTeam).")
        }
        XCTAssertEqual(cli.argv().last, "--json --xcode-tv-team \(F.otherTeam)")

        // Through the picker: the refusal under it.
        try clickButton(named: F.otherTeam, in: box.window, role: kAXRadioButtonRole)
        await eventually({ (try? AccessibilityTree.nodes(in: box.window))?.contains {
            ($0.value as? String) == "Xcode doesn't list a free team \(F.otherTeam)."
        } == true }, "the refusal isn't under the picker")
    }

    /// A pick that's saved: the status is read again.
    func testAChosenTeamIsSavedThenCheckedAgain() async throws {
        let cli = try F.cli(status: F.statusLine(rows: F.choosing, teamID: nil, freeTeams: [F.team, F.otherTeam],
                                                 teamSaved: false),
                            savedStatus: F.statusLine(rows: F.allOK, freeTeams: [F.team, F.otherTeam]), test: self)
        let store = F.store(cli)
        await store.refresh(tv: nil)
        try await store.chooseTeam(F.team)
        XCTAssertEqual(cli.argv(), ["--json --xcode-tv-status", "--json --xcode-tv-team \(F.team)",
                                    "--json --xcode-tv-status"])
        XCTAssertTrue(store.isReady)
    }

    // MARK: Saving Xcode's one free team (R25)

    /// Xcode's one free team stands in without being saved, and a build
    /// needs it saved: a ready status with `team_saved` false saves it once,
    /// with no click, then reads the status again. Ready only after that.
    func testAReadyStatusSavesItsUnsavedTeamOnceThenChecksAgain() async throws {
        let cli = try F.cli(status: F.statusLine(rows: F.allOK, teamSaved: false),
                            savedStatus: F.statusLine(rows: F.allOK, teamSaved: true), test: self)
        let store = F.store(cli)
        await store.refresh(tv: F.tv)
        XCTAssertEqual(cli.argv(), [
            "--json --xcode-tv-status --device \(F.tv)", "--json --xcode-tv-team \(F.team)",
            "--json --xcode-tv-status --device \(F.tv)",
        ])
        XCTAssertTrue(store.isReady(for: F.tv), "the TV asked about, by its own answer")
        XCTAssertNil(store.saveFailure)

        // Ready but not saved is not ready.
        let unsaved = try F.status(F.statusLine(rows: F.allOK, teamSaved: false))
        XCTAssertTrue(unsaved.ready)
        XCTAssertFalse(XcodeTVStore.isReady(unsaved))
        XCTAssertFalse(XcodeTVStore.isReady(nil))
    }

    /// A save that fails says why on Settings' row, in the CLI's words, with
    /// no alert, and leaves it not ready. It isn't tried again in a loop.
    func testAFailedTeamSaveIsSaidOnTheRowAndLeavesItNotReady() async throws {
        let cli = try F.cli(status: F.statusLine(rows: F.allOK, teamSaved: false),
                            refuse: "config.yaml is read-only", test: self)
        let store = F.store(cli)
        await store.refresh(tv: nil)
        XCTAssertEqual(cli.argv(), ["--json --xcode-tv-status", "--json --xcode-tv-team \(F.team)"])
        XCTAssertFalse(store.isReady)
        XCTAssertEqual(store.saveFailure, "config.yaml is read-only.")

        try AccessibilityTree.requireServed()
        let box = try await settingsRow(cli, store: store)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let said = try XCTUnwrap(nodes.first { ($0.value as? String) == "config.yaml is read-only." },
                                 "the failure isn't on the row")
        let title = try XCTUnwrap(nodes.first { ($0.value as? String) == XcodeTVText.title })
        XCTAssertGreaterThan(AccessibilityTree.frame(of: said)?.minY ?? 0, AccessibilityTree.frame(of: title)?.minY ?? 0,
                             "under the row's title")
        XCTAssertTrue(nodes.contains { ($0.value as? String) == XcodeTVText.needsSetup })
    }

    // MARK: When it checks

    /// At most once every 5 s for one TV; another TV, or 5 s later, asks again.
    func testRefreshIsThrottledToOnceEveryFiveSeconds() async throws {
        let cli = try F.cli(status: F.statusLine(rows: F.allOK), test: self)
        var now = Date(timeIntervalSinceReferenceDate: 1_000)
        let store = F.store(cli, clock: { now })
        await store.refresh(tv: nil)
        await store.refresh(tv: nil)
        XCTAssertEqual(cli.argv().count, 1)
        now += 4.9
        await store.refresh(tv: nil)
        XCTAssertEqual(cli.argv().count, 1)
        await store.refresh(tv: F.tv)
        XCTAssertEqual(cli.argv().count, 2, "another TV asks again")
        now += 5
        await store.refresh(tv: F.tv)
        XCTAssertEqual(cli.argv().count, 3)
        XCTAssertEqual(XcodeTVStore.throttle, 5)
    }

    /// The window's return checks again only on a free account with an
    /// Apple TV in play: one paired, or an Apple TV app. Never on a paid one.
    /// It checks the TV whose page is open; on an Apple TV app's page, the
    /// TV its Build & Install goes to, its pick, whose answer the page's gate
    /// reads; else the default.
    func testTheWindowChecksAgainOnlyOnFreeWithAnAppleTV() throws {
        let tv = try F.device(F.tvLine)
        let phone = try F.device(F.phoneLine)
        let tvApp = try F.app(platform: "tvos")
        let phoneApp = try F.app(platform: "ios", delivery: "livecontainer", name: "phone")
        XCTAssertTrue(ContentView.checksXcodeTV(account: .free, devices: [phone, tv], apps: [phoneApp]))
        XCTAssertTrue(ContentView.checksXcodeTV(account: .free, devices: [phone], apps: [phoneApp, tvApp]))
        XCTAssertFalse(ContentView.checksXcodeTV(account: .free, devices: [phone], apps: [phoneApp]))
        XCTAssertFalse(ContentView.checksXcodeTV(account: .paid, devices: [tv], apps: [tvApp]))
        XCTAssertFalse(ContentView.checksXcodeTV(account: nil, devices: [tv], apps: [tvApp]))
        // The TV it checks: the one whose page is open, else the default.
        let tvB = try F.device(F.tvLine.replacingOccurrences(of: F.tv, with: F.otherTV))
        let picks = [tvApp.name: F.otherTV, phoneApp.name: phone.udid]
        func target(_ selection: SidebarItem?, picks: [String: String] = picks) -> String? {
            ContentView.xcodeTVTarget(selection: selection, devices: [phone, tv, tvB], apps: [tvApp, phoneApp],
                                      pick: { picks[$0] })
        }
        XCTAssertEqual(target(.device(F.tv)), F.tv)
        XCTAssertNil(target(.device(phone.udid)))
        XCTAssertNil(target(nil))
        // An Apple TV app's page: its pick, the TV its gate reads; with none
        // (or an empty one), the default. An iPhone app's page: the default.
        XCTAssertEqual(target(.app(tvApp.id)), F.otherTV)
        XCTAssertNil(target(.app(tvApp.id), picks: [:]))
        XCTAssertNil(target(.app(tvApp.id), picks: [tvApp.name: ""]))
        XCTAssertNil(target(.app(phoneApp.id)))
        // A pick that isn't paired: the default, whose answer has the rows
        // about Xcode and its Apple ID that the pick's gate reads (S1).
        XCTAssertNil(target(.app(tvApp.id), picks: [tvApp.name: "0000XXXX-XXXXXXXXXXXXXX0C"]))
    }

    // MARK: Checking where the gates are (fix round 1)

    /// The readiness a gate reads: checking until the first answer (or a
    /// failure to get one), then ready only with the team saved.
    func testReadinessIsCheckingUntilTheFirstAnswer() throws {
        XCTAssertEqual(XcodeTVStore.readiness(nil, checkFailed: false), .checking)
        XCTAssertEqual(XcodeTVStore.readiness(nil, checkFailed: true), .needsSetup)
        XCTAssertEqual(XcodeTVStore.readiness(try F.status(F.statusLine(rows: F.allOK)), checkFailed: false), .ready)
        XCTAssertEqual(XcodeTVStore.readiness(try F.status(F.statusLine(rows: F.allOK, teamSaved: false)),
                                              checkFailed: false), .needsSetup)
        XCTAssertEqual(XcodeTVStore.readiness(try F.status(F.statusLine(rows: F.twoFailing)), checkFailed: false),
                       .needsSetup)
    }

    /// A check that runs and exits 0 but sends no `xcode-tv-status` is a
    /// failed check, said in the words of one that failed without saying
    /// why: never "Checking Xcode…" forever.
    func testACheckThatAnswersNothingIsAFailedCheck() async throws {
        let silent = try F.store(F.cli(status: "", test: self))
        await silent.refresh(tv: nil)
        XCTAssertNil(silent.status)
        XCTAssertEqual(silent.readiness, .needsSetup, "not checking forever")

        let failed = try F.store(ScriptCLI("exit 3", test: self))
        await failed.refresh(tv: nil)
        XCTAssertEqual(failed.checkFailure, "Check Xcode's setup failed", "premise: the failure path's own words")
        XCTAssertEqual(silent.checkFailure, failed.checkFailure, "the same words as a failed check")
    }

    // MARK: A check canceled, failed, or saving its team (2.8.1)

    /// A stand-in `graft` whose nth `--xcode-tv-status` prints `answers[n-1]`,
    /// or the last one past the end; nil fails, as a devicectl that timed out
    /// would ("error: Check timed out."). The runs numbered in `held` wait
    /// for the file `go` beside the script first (up to 10 s, `released`),
    /// and so does `--xcode-tv-team` with `holdSave`; it saves nothing.
    /// With `slowStop`, a run sent SIGTERM takes half a second to exit, as a
    /// CLI cleaning up does. `--settings` and `--devices` answer as `F.cli`'s
    /// do, for Settings' row.
    private func sequenceCLI(_ answers: [String?], held: Set<Int> = [], holdSave: Bool = false,
                             slowStop: Bool = false) throws -> ScriptCLI {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcode_tv_seq_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        for (index, answer) in answers.enumerated() {
            try answer?.write(to: dir.appending(path: "answer\(index + 1)"), atomically: true, encoding: .utf8)
        }
        let heldRuns = held.sorted().map(String.init).joined(separator: " ")
        return try ScriptCLI(#"""
        d='\#(dir.path)'
        g=$(dirname "$0")
        go() { i=0; while [ ! -e "$g/go" ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done; }
        case " $* " in
          *" --xcode-tv-status "*)
            \#(slowStop ? "trap 'sleep 0.5; exit 143' TERM" : ":")
            n=$(( $(cat "$d/runs" 2>/dev/null || echo 0) + 1 )); printf '%s' "$n" > "$d/runs"
            k=$n; [ "$k" -gt \#(answers.count) ] && k=\#(answers.count)
            case " \#(heldRuns) " in *" $n "*) go ;; esac
            if [ -e "$d/answer$k" ]; then cat "$d/answer$k"; printf '\n'
            else printf 'error: Check timed out.\n' >&2; exit 1; fi ;;
          *" --xcode-tv-team "*) \#(holdSave ? "go" : ":") ;;
          *" --settings "*)
            printf '{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":null,"signing_profile":null,"signing_team_id":null,"default_tv_udid":null,"signing_tvos_profile":null}\n' ;;
          *" --devices "*)
            printf '%s\n' '\#(F.tvLine)'
            printf '{"type":"devices-end","count":1,"failed":0}\n' ;;
        esac
        exit 0
        """#, test: self)
    }

    /// How many `--xcode-tv-status` runs `cli` has started.
    private static func statusRuns(_ cli: ScriptCLI) -> Int {
        cli.argv().filter { $0.contains(CLIContract.Flag.xcodeTVStatus) }.count
    }

    /// What the checklist's header shows beside its title for `tv`.
    private func header(_ store: XcodeTVStore, _ tv: String?) -> XcodeTVChecklistView.HeaderState {
        XcodeTVChecklistView.headerState(store, tv: tv,
                                         shown: XcodeTVChecklistView.shown(store, tv: tv, pairsHere: false))
    }

    /// S1: a check canceled before it answers (its page left, its sheet
    /// closed) records nothing: no failure and no answer, so the gates still
    /// say it's checking. The CLI the cancel stopped says nothing of Xcode's
    /// setup. Its 5 s are cleared, so the next visit checks at once.
    func testACanceledCheckRecordsNothingAndTheNextVisitChecksAtOnce() async throws {
        let cli = try sequenceCLI([F.statusLine(rows: F.allOK)], held: [1])
        let store = F.store(cli, clock: { Date(timeIntervalSinceReferenceDate: 1_000) })
        let visit = Task { await store.refresh(tv: F.tv) }
        await eventually({ Self.statusRuns(cli) == 1 }, "the check didn't start")
        XCTAssertTrue(store.isChecking(F.tv))
        visit.cancel()
        await visit.value
        await eventually({ !store.isChecking(F.tv) }, "the canceled check still runs")
        XCTAssertNil(store.checkFailure(for: F.tv), "a canceled check isn't a failed one")
        XCTAssertNil(store.status(for: F.tv))
        XCTAssertEqual(store.readiness(for: F.tv), .checking, "not Needs setup")
        XCTAssertEqual(header(store, F.tv), .checking)

        await store.refresh(tv: F.tv)
        XCTAssertEqual(Self.statusRuns(cli), 2, "the next visit, in the same second, didn't check")
        XCTAssertTrue(store.isReady(for: F.tv))
    }

    /// S1: a visit that comes while a canceled check's CLI is still stopping
    /// (one page's check canceled and another's for the same TV starting in
    /// the same update) checks at once. It doesn't wait on the check that's
    /// stopping, which records nothing.
    func testAVisitWhileACanceledCheckStopsChecksAgain() async throws {
        let cli = try sequenceCLI([F.statusLine(rows: F.allOK)], held: [1], slowStop: true)
        let store = F.store(cli, clock: { Date(timeIntervalSinceReferenceDate: 1_000) })
        let visit = Task { await store.refresh(tv: F.tv) }
        await eventually({ Self.statusRuns(cli) == 1 }, "the check didn't start")
        try await Task.sleep(nanoseconds: 100_000_000)  // its SIGTERM trap set
        visit.cancel()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(store.isChecking(F.tv), "premise: the canceled check's CLI is still stopping")

        await store.refresh(tv: F.tv)
        XCTAssertEqual(Self.statusRuns(cli), 2, "the visit joined the check that was stopping: \(cli.argv())")
        XCTAssertTrue(store.isReady(for: F.tv), "the visit's own answer")
        XCTAssertNil(store.checkFailure(for: F.tv))
        await visit.value
        XCTAssertTrue(store.isReady(for: F.tv), "the stopped check recorded nothing over it")
    }

    /// S1: a refresh of a TV whose check runs waits for that check, with no
    /// second run, even once its 5 s have passed; and the page that started
    /// it leaving doesn't stop it while another still waits for it.
    func testARefreshWhileACheckRunsJoinsIt() async throws {
        let cli = try sequenceCLI([F.statusLine(rows: F.allOK)], held: [1])
        var now = Date(timeIntervalSinceReferenceDate: 1_000)
        let store = F.store(cli, clock: { now })
        let first = Task { await store.refresh(tv: F.tv) }
        await eventually({ Self.statusRuns(cli) == 1 }, "the check didn't start")
        now += XcodeTVStore.throttle + 1
        let second = Task { await store.refresh(tv: F.tv) }
        try await Task.sleep(nanoseconds: 200_000_000)
        first.cancel()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(store.isChecking(F.tv), "the first page leaving stopped the check the second waits for")
        XCTAssertNil(store.checkFailure(for: F.tv))

        released(cli)
        await second.value
        await first.value
        XCTAssertEqual(Self.statusRuns(cli), 1, "a second check while the first ran: \(cli.argv())")
        XCTAssertTrue(store.isReady(for: F.tv), "the joined check's answer")
        XCTAssertNil(store.checkFailure(for: F.tv))
        XCTAssertFalse(store.isChecking(F.tv))
    }

    /// S2: a check that failed with no answer shows a failed state: no
    /// spinner, the failure line, and Try again, which checks again past the
    /// 5 s; the gates say to finish the setup. While that runs, the spinner
    /// and the gates' Checking Xcode… are back.
    func testAFailedCheckShowsTryAgainInPlaceOfTheSpinner() async throws {
        let cli = try sequenceCLI([nil, F.statusLine(rows: F.allOK), nil], held: [2])
        let store = F.store(cli, clock: { Date(timeIntervalSinceReferenceDate: 1_000) })
        func offers() -> Bool { XcodeTVChecklistView.offersTryAgain(store, tv: nil) }
        XCTAssertEqual(header(store, nil), .checking, "before the first answer")
        XCTAssertFalse(offers())
        await store.refresh(tv: nil)
        XCTAssertEqual(store.checkFailure, "Check timed out.")
        XCTAssertEqual(header(store, nil), .failed, "no spinner: no check runs")
        XCTAssertTrue(offers())
        XCTAssertEqual(store.readiness, .needsSetup)

        await store.refresh(tv: nil)
        XCTAssertEqual(Self.statusRuns(cli), 1, "premise: within its 5 s")
        let retry = Task { await store.refresh(tv: nil, force: true) }
        await eventually({ Self.statusRuns(cli) == 2 }, "Try again's check didn't run")
        XCTAssertEqual(header(store, nil), .checking, "the spinner while it's tried again")
        XCTAssertFalse(offers(), "no Try again while it's tried")
        XCTAssertEqual(store.readiness, .checking)
        released(cli)
        await retry.value
        XCTAssertEqual(header(store, nil), .ready)
        XCTAssertNil(store.checkFailure)
        XCTAssertFalse(offers())

        // A later check that fails keeps the answer before it, with the
        // failure line and Try again over it.
        await store.refresh(tv: nil, force: true)
        XCTAssertEqual(store.checkFailure, "Check timed out.", "premise: the third check failed")
        XCTAssertEqual(header(store, nil), .ready, "the answer before it")
        XCTAssertTrue(offers())
    }

    /// S2: the `tv-in-xcode` row that says Xcode's device list couldn't be
    /// read (FIX_LIST_FAILED: to do, with no action) has Try again too. No
    /// other row does.
    func testOnlyTheDeviceListRowAsksToTryAgain() throws {
        func row(_ key: String, ok: Bool = false, waits: Bool = false, fix: String? = F.listFailed,
                 action: XcodeTVAction? = nil) -> XcodeTVRow {
            XcodeTVRow(key: key, ok: ok, waits: waits, label: F.labels[key] ?? key, fix: fix, action: action)
        }
        XCTAssertTrue(row("tv-in-xcode").asksToTryAgain)
        XCTAssertFalse(row("tv-in-xcode", fix: F.pairInXcode, action: .openXcode).asksToTryAgain, "Open Xcode's")
        XCTAssertFalse(row("tv-in-xcode", waits: true, fix: F.pairInXcode).asksToTryAgain, "waiting on a row above")
        XCTAssertFalse(row("tv-in-xcode", ok: true, fix: nil).asksToTryAgain)
        XCTAssertFalse(row("tv-in-graft", fix: "Choose a Default Apple TV in Settings › Apple TV.").asksToTryAgain,
                       "the Default Apple TV picker's")
        XCTAssertEqual(XcodeTVText.tryAgain, "Try again")
    }

    /// S2, on screen: Try again under a failed check, and on the row whose
    /// device list couldn't be read, each checks again at once.
    func testTryAgainOnScreenChecksAgainAtOnce() async throws {
        try AccessibilityTree.requireServed()
        let listFailed = F.keys.map { key in
            key == "tv-in-xcode" ? F.Row(key: key, ok: false, fix: F.listFailed) : F.Row(key: key, ok: true)
        }
        let cli = try sequenceCLI([nil, F.statusLine(rows: listFailed), F.statusLine(rows: F.allOK)])
        let store = F.store(cli)
        let box = try await settingsRow(cli, store: store)
        await eventually({ store.checkFailure != nil }, "premise: the first check failed")
        settle(box)
        var shown = try AccessibilityTree.nodes(in: box.window).compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains("Check timed out."), "the failure line: \(shown)")
        XCTAssertFalse(shown.contains(XcodeTVText.needsSetup), "\(shown)")

        try clickButton(named: XcodeTVText.tryAgain, in: box.window)
        await eventually({ store.status != nil }, "the failed check's Try again didn't check: \(cli.argv())")
        XCTAssertEqual(store.status?.rows.filter(\.asksToTryAgain).map(\.key), ["tv-in-xcode"], "premise")
        settle(box)
        shown = try AccessibilityTree.nodes(in: box.window).compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains(F.listFailed), "\(shown)")

        try clickButton(named: XcodeTVText.tryAgain, in: box.window)
        await eventually({ store.isReady }, "the row's Try again didn't check: \(cli.argv())")
        XCTAssertEqual(Self.statusRuns(cli), 3)
    }

    /// S7: an answer that's ready with its team unsaved, while the store
    /// saves that team and checks again, reads as checking, in the header
    /// and at the gates, never Needs setup. Ready once the check after the
    /// save lands.
    func testAReadyAnswerWhoseTeamIsBeingSavedReadsAsChecking() async throws {
        let cli = try sequenceCLI([F.statusLine(rows: F.allOK, teamSaved: false), F.statusLine(rows: F.allOK)],
                                  holdSave: true)
        let store = F.store(cli)
        let visit = Task { await store.refresh(tv: F.tv) }
        await eventually({ store.status(for: F.tv) != nil }, "the first answer didn't land")
        XCTAssertFalse(store.isReady(for: F.tv), "premise: its team isn't saved")
        XCTAssertEqual(store.readiness(for: F.tv), .checking, "the gates, while the team saves")
        XCTAssertEqual(header(store, F.tv), .checking, "the header, over six check marks")
        released(cli)
        await visit.value
        XCTAssertEqual(cli.argv().filter { $0.contains(CLIContract.Flag.xcodeTVTeam) }.count, 1, "premise: one save")
        XCTAssertEqual(store.readiness(for: F.tv), .ready)
        XCTAssertEqual(header(store, F.tv), .ready)
    }

    /// S5: a Default Apple TV write that lands checks the default's setup
    /// again at once, past its 5 s: the last answer was the old default's
    /// ("Choose a Default Apple TV" under the picker, or another TV's Ready).
    /// So does "Ask each time". A write that changes no Default Apple TV
    /// doesn't, nor does the first read of the settings, nor a paid account.
    func testADefaultAppleTVWriteChecksTheDefaultAgain() async throws {
        let settingsCLI = try SettingsStandIn(test: self)
        let settings = SettingsStore(runner: settingsCLI.runner)
        settings.announce = { _ in }
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        let devices = DevicesStore(runner: settingsCLI.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let cli = try F.cli(status: F.statusLine(rows: F.allOK), test: self)
        let xcodeTV = F.store(cli, clock: { Date(timeIntervalSinceReferenceDate: 1_000) })
        await xcodeTV.refresh(tv: nil)
        let box = hosted(AppleTVSettingsSection(store: settings, devicesStore: devices, account: .free,
                                                onAddAppleTV: {}, xcodeTV: xcodeTV),
                         size: NSSize(width: 760, height: 900))
        settle(box)
        XCTAssertEqual(Self.statusRuns(cli), 1, "premise: the row's own check is within its 5 s")

        pickAtOnce(settings, devices, .defaultTV(SettingsStandIn.tv))
        await eventually({ Self.statusRuns(cli) == 2 }, "the new default's setup wasn't checked: \(cli.argv())")
        XCTAssertEqual(settings.settings?.defaultTVUDID, SettingsStandIn.tv, "premise: the write landed")
        XCTAssertEqual(cli.argv().last, Self.statusRun, "the default's: no --device")

        pickAtOnce(settings, devices, .defaultTV(""))
        await eventually({ Self.statusRuns(cli) == 3 }, "Ask each time wasn't checked: \(cli.argv())")
        XCTAssertNil(settings.settings?.defaultTVUDID, "premise: Ask each time landed")

        pickAtOnce(settings, devices, .archiveKeep(5))
        await eventually({ settings.settings?.archiveKeep == 5 }, "premise: the write landed")
        settle(box)
        XCTAssertEqual(Self.statusRuns(cli), 3, "a write that changed no Default Apple TV checked")

        func rechecks(_ previous: String??, _ current: String??, _ account: AccountMode? = .free) -> Bool {
            AppleTVSettingsSection.rechecksXcodeTV(from: previous, to: current, account: account)
        }
        XCTAssertTrue(rechecks(.some(nil), .some(SettingsStandIn.tv)))
        XCTAssertTrue(rechecks(.some(SettingsStandIn.tv), .some(nil)), "Ask each time")
        XCTAssertFalse(rechecks(.some(SettingsStandIn.tv), .some(SettingsStandIn.tv)))
        XCTAssertFalse(rechecks(nil, .some(SettingsStandIn.tv)), "the settings' first read")
        XCTAssertFalse(rechecks(.some(nil), .some(SettingsStandIn.tv), .paid), "a paid account never asks Xcode")
        XCTAssertFalse(rechecks(.some(nil), .some(SettingsStandIn.tv), nil))
    }

    /// S4: the app page's "Make … the default" for an Apple TV checks the
    /// default's setup again too, at once, past its 5 s, with no Settings
    /// on screen: the last answer for the default was the old default's. It
    /// writes first. A paid account asks nothing.
    func testMakingATVTheDefaultFromTheAppPageChecksTheDefaultAgain() async throws {
        let settingsCLI = try SettingsStandIn(test: self)
        let settings = SettingsStore(runner: settingsCLI.runner)
        settings.announce = { _ in }
        _ = try await settings.loadSettings()
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcode_tv_default_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let status = dir.appending(path: "status")
        try F.statusLine(rows: F.tvRowsFailing).write(to: status, atomically: true, encoding: .utf8)
        let cli = try ScriptCLI(#"""
        case " $* " in
          *" --xcode-tv-status "*) cat '\#(status.path)'; printf '\n' ;;
        esac
        exit 0
        """#, test: self)
        let xcodeTV = F.store(cli, clock: { Date(timeIntervalSinceReferenceDate: 1_000) })
        await xcodeTV.refresh(tv: nil)
        XCTAssertEqual(xcodeTV.readiness, .needsSetup, "premise: the old default isn't paired in Xcode")
        // The TV made the default is set up.
        try F.statusLine(rows: F.allOK).write(to: status, atomically: true, encoding: .utf8)

        try await AppDetailView.makeDefaultTV(SettingsStandIn.tv, settings: settings, xcodeTV: xcodeTV,
                                              account: .free)
        XCTAssertEqual(settings.settings?.defaultTVUDID, SettingsStandIn.tv, "premise: the write landed")
        await eventually({ xcodeTV.isReady }, "the new default's setup wasn't checked: \(cli.argv())")
        XCTAssertEqual(cli.argv(), [Self.statusRun, Self.statusRun], "the default's, once, within its 5 s")

        try await AppDetailView.makeDefaultTV(SettingsStandIn.tv, settings: settings, xcodeTV: xcodeTV,
                                              account: .paid)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(Self.statusRuns(cli), 2, "a paid account asked Xcode")
    }

    /// A stand-in for a whole window or page: `--list` prints `account` and
    /// `apps`, `--devices` the TV (or a phone), `--cached-ipa` an IPA for
    /// `example`, `--check` a passing check. `--xcode-tv-status` answers
    /// ready with its team saved, and with `held`, only once the test
    /// writes the file `go` (up to 10 s).
    private func windowCLI(account: String, apps: [String], tv: Bool = true, held: Bool = false) throws -> ScriptCLI {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcode_tv_window_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try F.statusLine(rows: F.allOK).write(to: dir.appending(path: "status"), atomically: true, encoding: .utf8)
        let p = AppDetailLayoutTests.printing
        let device = tv ? F.tvLine : F.phoneLine
        // `go` is beside the script, where `released` writes it.
        let cli = try ScriptCLI(#"""
        d='\#(dir.path)'
        g=$(dirname "$0")
        case " $* " in
          *" --xcode-tv-status "*)
            i=0; while [ ! -e "$g/go" ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done
            cat "$d/status"; printf '\n' ;;
          *" --list "*) \#(p([#"{"type":"account","account":"\#(account)"}"#] + apps)) ;;
          *" --cached-ipa "*) \#(p([AppDetailLayoutTests.cachedLine()])) ;;
          *" --brief "*) : ;;
          *" --devices "*) \#(p([device, AppDetailLayoutTests.devicesEnd])) ;;
          *" --check "*) \#(p([#"{"type":"preflight-check","name":"cyan","ok":true,"detail":"/x/cyan"}"#,
                               #"{"type":"preflight-end","ok_count":1,"fail_count":0,"account":"\#(account)"}"#])) ;;
        esac
        exit 0
        """#, test: self)
        if !held { released(cli) }
        return cli
    }

    private func released(_ cli: ScriptCLI) {
        FileManager.default.createFile(atPath: cli.log.deletingLastPathComponent().appending(path: "go").path,
                                       contents: nil)
    }

    private static let statusRun = "--json --xcode-tv-status"
    private static let tvApp = AppPageLayoutBTests.appLine(delivery: "sideload", platform: "tvos")
    private static let phoneApp = AppPageLayoutBTests.appLine(delivery: "livecontainer")

    /// `example`'s page over `cli`, with `xcodeTV`.
    private func appPage(_ cli: ScriptCLI, xcodeTV: XcodeTVStore) async throws -> Hosted {
        try await openAppPage(cli, xcodeTV: xcodeTV).box
    }

    /// `appPage`, with the store it builds through.
    private func openAppPage(_ cli: ScriptCLI, xcodeTV: XcodeTVStore,
                             showDevice: ((String) -> Void)? = nil) async throws -> (box: Hosted, config: ConfigStore) {
        let runner = cli.runner
        let config = ConfigStore(runner: runner, notify: { _ in })
        config.postNote = { _ in }
        let apps = try await config.loadApps()
        let app = try XCTUnwrap(apps.first { $0.name == "example" }, "premise: the app")
        let devices = DevicesStore(runner: runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let page = AppDetailView(
            app: app, runner: runner, store: config, artwork: ArtworkStore(runner: runner), devices: devices,
            tweaksStore: TweaksStore(runner: runner), staged: StagedIPAStore(runner: runner),
            appStore: AppStoreStore(runner: runner, shell: NoAdminShell()),
            liveContainer: LiveContainerStore(runner: runner), settings: SettingsStore(runner: runner),
            showSettings: { _ in }, showDevice: showDevice, playCover: .inert, xcodeTV: xcodeTV
        )
        return (hosted(page, size: NSSize(width: 1100, height: 1000)), config)
    }

    private func buildButton(_ box: Hosted) throws -> AccessibilityTree.Node {
        try XCTUnwrap(try AccessibilityTree.nodes(in: box.window).first {
            $0.role == kAXButtonRole && $0.name == "Build & Install"
        }, "no Build & Install")
    }

    /// A free Apple ID's Apple TV app: its page asks Xcode's setup as it
    /// appears, with no visit to Settings. Until the answer lands, Build &
    /// Install waits and says "Checking Xcode…", never the setup reason; once
    /// the stand-in answers ready with its team saved, it opens.
    func testATVAppsPageChecksXcodeAsItAppearsAndOpensOnceReady() async throws {
        try AccessibilityTree.requireServed()
        let cli = try windowCLI(account: "free", apps: [Self.tvApp], held: true)
        let store = F.store(cli)
        let box = try await appPage(cli, xcodeTV: store)
        await eventually({ cli.argv().contains(Self.statusRun) }, "the page didn't ask: \(cli.argv())")
        settle(box)
        XCTAssertEqual(store.readiness, .checking)
        var build = try buildButton(box)
        XCTAssertEqual(build.enabled, false, "Build & Install waits for the answer")
        XCTAssertEqual(build.help, PaidOnly.xcodeTVChecking)
        var shown = try AccessibilityTree.nodes(in: box.window).compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains(PaidOnly.xcodeTVChecking), "\(shown)")
        XCTAssertFalse(shown.contains(PaidOnly.xcodeTVSetup), "the setup reason, for a setup that may be done")

        released(cli)
        await eventually({ store.isReady }, "the answer never landed")
        settle(box)
        build = try buildButton(box)
        XCTAssertNotEqual(build.enabled, false, "ready, with its team saved: Build & Install opens (\(build.help ?? ""))")
        shown = try AccessibilityTree.nodes(in: box.window).compactMap { $0.value as? String }
        XCTAssertFalse(shown.contains(PaidOnly.xcodeTVChecking))
        XCTAssertFalse(shown.contains(PaidOnly.xcodeTVSetup))
        XCTAssertEqual(cli.argv().filter { $0 == Self.statusRun }.count, 1, "one check, under the throttle")
    }

    /// Builds, with an Apple TV app set to Sideload on a free Apple ID, asks
    /// as it appears too: its Reinstall… is gated the same way.
    func testBuildsChecksXcodeAsItAppearsForAFreeTVSideloadApp() async throws {
        let cli = try windowCLI(account: "free", apps: [Self.tvApp])
        let store = F.store(cli)
        let box = try await builds(cli, xcodeTV: store)
        await eventually({ cli.argv().contains(Self.statusRun) }, "Builds didn't ask: \(cli.argv())")
        await eventually({ store.isReady }, "the answer never landed")
        _ = box
    }

    private func builds(_ cli: ScriptCLI, xcodeTV: XcodeTVStore) async throws -> Hosted {
        let runner = cli.runner
        let config = ConfigStore(runner: runner, notify: { _ in })
        config.postNote = { _ in }
        _ = try await config.loadApps()
        let view = BuildsView(store: BuildsStore(runner: runner), config: config, artwork: ArtworkStore(runner: runner),
                              staged: StagedIPAStore(runner: runner), devices: DevicesStore(runner: runner),
                              settings: SettingsStore(runner: runner), appUpdates: nil, xcodeTV: xcodeTV)
        return hosted(view, size: NSSize(width: 1100, height: 800))
    }

    /// The window asks once its first load says a free Apple ID has an Apple
    /// TV in play, on a page that gates nothing (Tweaks), with no visit to
    /// Settings. A paid account, and a free one with only iPhone and iPad
    /// apps and no Apple TV, never ask: not the window, an app's page or
    /// Builds.
    func testOnlyAFreeAccountWithAnAppleTVChecksXcode() async throws {
        let free = try windowCLI(account: "free", apps: [Self.tvApp])
        _ = try await window(free, on: .section(.tweaks))
        await eventually({ free.argv().contains(Self.statusRun) }, timeout: 10,
                         "the window didn't ask after its first load: \(free.argv())")

        for (account, apps, tv) in [("paid", [Self.tvApp], true), ("free", [Self.phoneApp], false)] {
            let cli = try windowCLI(account: account, apps: apps, tv: tv)
            let config = try await window(cli, on: .section(.tweaks))
            _ = try await appPage(cli, xcodeTV: F.store(cli))
            _ = try await builds(cli, xcodeTV: F.store(cli))
            try await Task.sleep(nanoseconds: 1_000_000_000)
            XCTAssertTrue(config.hasLoadedApps, "premise: the window loaded its apps")
            XCTAssertFalse(cli.argv().contains(Self.statusRun), "\(account) with \(tv ? "a TV app" : "iPhone apps") "
                           + "asked Xcode: \(cli.argv())")
        }
    }

    /// `ContentView` over `cli`, opened on `selection`.
    private func window(_ cli: ScriptCLI, on selection: SidebarItem) async throws -> ConfigStore {
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        config.postNote = { _ in }
        config.announce = { _ in }
        _ = hosted(ContentView(store: config, selection: selection, adminShell: NoAdminShell())
                       .defaultAppStorage(throwawayDefaults("XcodeTVTests")),
                   size: NSSize(width: Metrics.windowMinWidth, height: Metrics.windowMinHeight))
        await eventually({ config.hasLoadedApps }, timeout: 10, "the window's first load")
        return config
    }

    // MARK: Each Apple TV's own answer (2.8.1)

    /// S5: an Apple TV forgotten in Graft (out of the TVs the window hands
    /// the store) loses its answer, its failure and its 5 s, as its dates
    /// do. Paired again, its checklist has no answer from before (Ready, six
    /// check marks) until its own lands, and its check runs at once. A check
    /// of it still running as it's forgotten records nothing, even once it's
    /// paired again. The default's answer stays, and before the window first
    /// hands the store its TVs, nothing goes.
    func testAForgottenTVsAnswerLeavesTheStore() async throws {
        let tvA = F.tv, tvB = F.otherTV, tvC = "0000XXXX-XXXXXXXXXXXXXX0C"
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcode_tv_forgot_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        // B answers Ready, once the file `go` is there while `hold` is; C's
        // check fails; the default answers Ready.
        let cli = try ScriptCLI(#"""
        d='\#(dir.path)'
        case "$*" in
          *" --xcode-tv-status --device \#(tvB)"*)
            if [ -e "$d/hold" ]; then
              i=0; while [ ! -e "$d/go" ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done
            fi
            printf '%s\n' '\#(F.statusLine(rows: F.allOK))' ;;
          *" --xcode-tv-status --device \#(tvC)"*) printf 'error: Check timed out.\n' >&2; exit 1 ;;
          *" --xcode-tv-status") printf '%s\n' '\#(F.statusLine(rows: F.allOK))' ;;
        esac
        exit 0
        """#, test: self)
        func runs(_ tv: String) -> Int { cli.argv().filter { $0.hasSuffix("--device \(tv)") }.count }
        let store = F.store(cli, clock: { Date(timeIntervalSinceReferenceDate: 1_000) })
        await store.refresh(tv: tvB)
        _ = await store.resignLoopStep(tvs: [tvA], busy: true)
        XCTAssertTrue(store.isReady(for: tvB), "before the window's first TVs, nothing goes")

        _ = await store.resignLoopStep(tvs: [tvA, tvB, tvC], busy: true)
        await store.refresh(tv: nil)
        await store.refresh(tv: tvC)
        XCTAssertTrue(store.isReady(for: tvB), "premise")
        XCTAssertNotNil(store.checkFailure(for: tvC), "premise")
        XCTAssertEqual(runs(tvB), 1)

        _ = await store.resignLoopStep(tvs: [tvA], busy: true)
        XCTAssertNil(store.status(for: tvB), "a forgotten TV's answer stayed")
        XCTAssertNil(store.checkFailure(for: tvC), "a forgotten TV's failure stayed")
        XCTAssertEqual(store.readiness(for: tvB), .checking, "no answer from before")
        XCTAssertTrue(store.isReady, "the default's answer stays")

        // Paired again: its own check, at once, though its last was within 5 s.
        _ = await store.resignLoopStep(tvs: [tvA, tvB], busy: true)
        XCTAssertNil(store.status(for: tvB))
        await store.refresh(tv: tvB)
        XCTAssertEqual(runs(tvB), 2, "its 5 s stayed")
        XCTAssertTrue(store.isReady(for: tvB))

        // A check of it running as it's forgotten, and paired again before
        // the check ends.
        FileManager.default.createFile(atPath: dir.appending(path: "hold").path, contents: nil)
        let late = Task { await store.refresh(tv: tvB, force: true) }
        await eventually({ runs(tvB) == 3 && store.isChecking(tvB) }, "the check never started: \(cli.argv())")
        _ = await store.resignLoopStep(tvs: [tvA], busy: true)
        _ = await store.resignLoopStep(tvs: [tvA, tvB], busy: true)
        FileManager.default.createFile(atPath: dir.appending(path: "go").path, contents: nil)
        await late.value
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(store.status(for: tvB), "the check from before it was forgotten kept its answer")

        // The last TV forgotten (`endResignScope`).
        await store.refresh(tv: tvB)
        XCTAssertTrue(store.isReady(for: tvB), "premise: its own check after pairing again")
        store.endResignScope()
        XCTAssertNil(store.status(for: tvB))
        XCTAssertTrue(store.isReady, "the default's answer stays")
    }

    /// `--xcode-tv-status` answers for the one TV it was asked about, so each
    /// answer is kept as that TV's (S4): a TV's page draws its own, with the
    /// checking spinner (no rows, no Ready) until it lands, never another
    /// TV's, and a check of the default (the window's, Add App's) leaves it
    /// be. A failed check, and the 5 s between checks, are each TV's own; a
    /// forced check skips the 5 s.
    func testEachTVsChecklistReadsItsOwnAnswer() async throws {
        let tvA = F.tv, tvB = F.otherTV, tvC = "0000XXXX-XXXXXXXXXXXXXX0C"
        let cli = try F.cli(answers: F.Answers(
            byTV: [tvA: F.statusLine(rows: F.allOK), tvB: F.statusLine(rows: F.tvRowsFailing)],
            defaultTV: F.statusLine(rows: F.twoFailing), failing: [tvC]
        ), test: self)
        var now = Date(timeIntervalSinceReferenceDate: 1_000)
        let store = F.store(cli, clock: { now })
        func shown(_ tv: String?) -> XcodeTVChecklistView.Shown? {
            XcodeTVChecklistView.shown(store, tv: tv, pairsHere: false)
        }
        func toDo(_ tv: String?) -> [String]? { shown(tv)?.rows.filter { !$0.ok }.map(\.key) }

        await store.refresh(tv: tvA)
        XCTAssertEqual(shown(tvA)?.ready, true, "premise: A's answer is Ready")
        XCTAssertNil(shown(tvB), "B's page before its answer: checking, not A's rows or Ready")
        XCTAssertNil(store.status(for: tvB))
        XCTAssertEqual(store.readiness(for: tvB), .checking)

        await store.refresh(tv: tvB)
        XCTAssertEqual(shown(tvB)?.ready, false)
        XCTAssertEqual(toDo(tvB), ["tv-in-xcode", "tvos-supported"], "B's own rows")
        XCTAssertEqual(shown(tvA)?.ready, true, "A's answer stays A's")
        XCTAssertEqual(store.readiness(for: tvA), .ready)
        XCTAssertEqual(store.readiness(for: tvB), .needsSetup)

        await store.refresh(tv: nil)
        XCTAssertEqual(toDo(nil), ["first-launch", "tv-in-graft", "tv-in-xcode", "tvos-supported"])
        XCTAssertEqual(store.readiness, .needsSetup, "the default's, its own")
        XCTAssertEqual(toDo(tvB), ["tv-in-xcode", "tvos-supported"], "a check of the default doesn't replace B's")
        XCTAssertEqual(store.readiness(for: tvA), .ready)

        await store.refresh(tv: tvC)
        XCTAssertNotNil(store.checkFailure(for: tvC))
        XCTAssertEqual(store.readiness(for: tvC), .needsSetup)
        XCTAssertNil(store.checkFailure(for: tvA), "a failed check is its TV's alone")
        XCTAssertNil(store.checkFailure)
        XCTAssertEqual(store.readiness(for: tvA), .ready)

        let runs = cli.argv().count
        now += 1
        for tv in [tvA, tvB, nil] { await store.refresh(tv: tv) }
        XCTAssertEqual(cli.argv().count, runs, "each TV was checked under 5 s ago")
        await store.refresh(tv: tvB, force: true)
        XCTAssertEqual(cli.argv().count, runs + 1, "a forced check")
        XCTAssertEqual(cli.argv().last, "--json --xcode-tv-status --device \(tvB)")
    }

    /// Settings' Default Apple TV picker locks only while the rows about
    /// this Mac's Xcode and Apple ID fail (`accountReadiness`, S3's ruling):
    /// a row about a TV never locks it, since choosing a TV that is set up
    /// is the way past one that isn't. Those rows are read from any TV's
    /// answer. Before any answer it says it's checking; after a check that
    /// failed with none, to finish the setup. A checklist that asks for a
    /// Default Apple TV still opens it.
    func testTheDefaultTVPickerLocksOnlyOnTheAccountRows() async throws {
        func lock(_ store: XcodeTVStore) -> String? {
            AppleTVSettingsSection.defaultTVLock(account: .free, store: store)
        }
        let (tvOnly, _) = try await F.loaded(rows: F.tvRowsFailing, test: self)
        XCTAssertEqual(tvOnly.readiness, .needsSetup, "premise: the default TV needs setup")
        XCTAssertEqual(tvOnly.accountReadiness, .ready)
        XCTAssertNil(lock(tvOnly), "only the TV's rows fail: the picker opens")

        var launch = F.tvRowsFailing
        launch[1] = F.Row(key: "first-launch", ok: false, fix: F.openXcodeOnce, action: "open-xcode")
        let (account, _) = try await F.loaded(rows: launch, test: self)
        XCTAssertEqual(account.accountReadiness, .needsSetup)
        XCTAssertEqual(lock(account), PaidOnly.xcodeTVSetup)

        var asking = launch
        asking[3] = F.Row(key: "tv-in-graft", ok: false, fix: "Choose a Default Apple TV in Settings › Apple TV.")
        let (asks, _) = try await F.loaded(rows: asking, test: self)
        XCTAssertTrue(asks.asksForDefaultTV)
        XCTAssertNil(lock(asks), "the checklist asks for a Default Apple TV: its picker is how")

        let cli = try F.cli(answers: F.Answers(byTV: [F.otherTV: F.statusLine(rows: F.allOK)]), test: self)
        let onlyB = F.store(cli)
        XCTAssertEqual(lock(onlyB), PaidOnly.xcodeTVChecking, "no answer yet")
        await onlyB.refresh(tv: F.otherTV)
        XCTAssertEqual(onlyB.readiness, .checking, "premise: the default TV wasn't asked")
        XCTAssertEqual(onlyB.accountReadiness, .ready, "any TV's answer has the account rows")
        XCTAssertNil(lock(onlyB))

        let failed = F.store(try ScriptCLI("exit 3", test: self))
        await failed.refresh(tv: nil)
        XCTAssertEqual(failed.accountReadiness, .needsSetup)
        XCTAssertEqual(lock(failed), PaidOnly.xcodeTVSetup)

        XCTAssertFalse(XcodeTVStore.accountReady(nil))
        XCTAssertTrue(XcodeTVStore.accountReady(try F.status(F.statusLine(rows: F.tvRowsFailing))))
        XCTAssertFalse(XcodeTVStore.accountReady(try F.status(F.statusLine(rows: F.choosing, teamID: nil))))
        XCTAssertFalse(XcodeTVStore.accountReady(try F.status(F.statusLine(rows: Array(F.allOK[3...])))),
                       "an answer without them")
    }

    /// A build is judged for the TV it goes to (S3): the app page's bar by
    /// its pick, else the default; Builds' Reinstall… by the TV its build
    /// went to, else the default. A ready TV builds while the default isn't
    /// ready, and the default's answer still holds a build that goes there.
    /// Builds asks the default and each TV its Apple TV builds went to.
    func testABuildToAReadyTVIsntHeldByTheDefault() async throws {
        let cli = try F.cli(answers: F.Answers(
            byTV: [F.otherTV: F.statusLine(rows: F.allOK)], defaultTV: F.statusLine(rows: F.tvRowsFailing)
        ), test: self)
        let store = F.store(cli)
        await store.refresh(tv: nil)
        await store.refresh(tv: F.otherTV)
        XCTAssertEqual(store.readiness, .needsSetup, "premise: the default TV isn't ready")

        let tvA = try F.device(F.tvLine)
        let tvB = try F.device(F.tvLine.replacingOccurrences(of: F.tv, with: F.otherTV)
            .replacingOccurrences(of: F.tvName, with: F.otherTVName))
        func toTV(_ pick: String?) -> XcodeTVReadiness? {
            AppDetailView.tvReadiness(platform: .tvos, xcodeTV: store, pick: pick, devices: [tvA, tvB])
        }
        XCTAssertEqual(toTV(F.otherTV), .ready)
        XCTAssertEqual(toTV(nil), .needsSetup)
        XCTAssertEqual(toTV(""), .needsSetup, "an empty pick is none")
        XCTAssertNil(AppDetailView.tvReadiness(platform: .ios, xcodeTV: store, pick: F.otherTV, devices: [tvA, tvB]))
        let toB = BuildTargetBar.target(devices: [tvA, tvB], delivery: .sideload, overrideUDID: F.otherTV,
                                        account: .free, xcodeTV: toTV(F.otherTV))
        guard case let .thisBuild(name, _, _) = toB else { return XCTFail("a build to B waits: \(toB)") }
        XCTAssertEqual(name, F.otherTVName)
        XCTAssertEqual(BuildTargetBar.target(devices: [tvA, tvB], delivery: .sideload, account: .free,
                                             xcodeTV: toTV(nil)), .needsXcodeTVSetup)
        XCTAssertNil(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .tvos,
                                                xcodeTV: toTV(F.otherTV)))

        let tvApp = try F.app(platform: "tvos")
        let phoneApp = try F.app(platform: "ios", delivery: "livecontainer", name: "phone")
        let toBBuild = try buildRecord(app: "tv", udid: F.otherTV)
        let unsaid = try buildRecord(app: "tv")
        let phoneBuild = try buildRecord(app: "phone", udid: "0000XXXX-XXXXXXXXXXXXXX01")
        XCTAssertEqual(BuildsView.reinstallTV(for: toBBuild), F.otherTV)
        XCTAssertNil(BuildsView.reinstallTV(for: unsaid))
        let paired = [tvA, tvB]
        XCTAssertEqual(BuildsView.reinstallReadiness(for: toBBuild, xcodeTV: store, devices: paired), .ready)
        XCTAssertEqual(BuildsView.reinstallReadiness(for: unsaid, xcodeTV: store, devices: paired), .needsSetup)
        XCTAssertNil(BuildsView.reinstallReadiness(for: unsaid, xcodeTV: nil, devices: paired), "no Xcode route")
        XCTAssertNil(BuildsView.reinstallRefusal(
            for: toBBuild, apps: [tvApp], account: .free,
            xcodeTV: BuildsView.reinstallReadiness(for: toBBuild, xcodeTV: store, devices: paired)))
        func line(_ builds: [BuildRecord]) -> String? {
            BuildsView.xcodeTVLine(builds: builds, apps: [tvApp], account: .free) {
                BuildsView.reinstallReadiness(for: $0, xcodeTV: store, devices: paired)
            }
        }
        XCTAssertNil(line([toBBuild]), "B's build reinstalls")
        XCTAssertEqual(line([toBBuild, unsaid]), PaidOnly.xcodeTVSetup)
        XCTAssertEqual(BuildsView.xcodeTVChecks(builds: [toBBuild, phoneBuild, unsaid, toBBuild],
                                                apps: [tvApp, phoneApp], devices: paired), [nil, F.otherTV],
                       "the default, and each TV an Apple TV build went to, once")
    }

    /// An Apple TV forgotten since a build was delivered to it, or since it
    /// was picked on the app page, and its name.
    private static let forgottenTV = "0000XXXX-XXXXXXXXXXXXXX0C"
    private static let forgottenTVName = "Example TV 3"

    /// S1: a build delivered to an Apple TV that isn't paired any more, or a
    /// pick of one, has no checklist of its own. The CLI's answer about it
    /// asks to add it (`F.unpairedTVRows`), which Settings › Apple TV, Ready
    /// for the default, can't finish. So it's judged by the rows about Xcode
    /// and its Apple ID: Reinstall… opens, to say the TV isn't connected, and
    /// the bar says the pick isn't paired. Builds and the page ask the
    /// default instead. With those rows to do, it waits, and the line points
    /// at Settings › Apple TV, which shows them.
    func testABuildOrPickWhoseTVIsntPairedIsJudgedByTheAccountRows() async throws {
        let forgotten = Self.forgottenTV
        let answers = F.Answers(byTV: [forgotten: F.statusLine(rows: F.unpairedTVRows)],
                                defaultTV: F.statusLine(rows: F.allOK))
        let store = F.store(try F.cli(answers: answers, test: self))
        await store.refresh(tv: nil)
        await store.refresh(tv: forgotten)
        XCTAssertEqual(store.readiness(for: forgotten), .needsSetup, "premise: its own answer asks to add it")
        let paired = [try F.device(F.tvLine)]
        let tvApp = try F.app(platform: "tvos")
        let toForgotten = try buildRecord(app: "tv", udid: forgotten)
        func wait(_ store: XcodeTVStore) -> (line: String, page: DeviceRecord?)? {
            BuildsView.xcodeTVWait(builds: [toForgotten], apps: [tvApp], account: .free,
                                   readiness: { BuildsView.reinstallReadiness(for: $0, xcodeTV: store, devices: paired) },
                                   tvPage: { BuildsView.reinstallTVPage(for: $0, devices: paired) })
        }

        // Builds.
        let reinstall = BuildsView.reinstallReadiness(for: toForgotten, xcodeTV: store, devices: paired)
        XCTAssertEqual(reinstall, .ready)
        XCTAssertNil(BuildsView.reinstallRefusal(for: toForgotten, apps: [tvApp], account: .free, xcodeTV: reinstall))
        XCTAssertNil(wait(store), "no setup line")
        XCTAssertEqual(BuildsView.xcodeTVChecks(builds: [toForgotten], apps: [tvApp], devices: paired), [nil],
                       "the default, not the TV that isn't paired")
        XCTAssertEqual(BuildsView.reinstallTarget(for: toForgotten, defaultDevice: F.tv, defaultKnown: true,
                                                  devices: paired, unreadable: []),
                       .notConnected("the device this build was delivered to"))

        // The app page.
        let build = AppDetailView.tvReadiness(platform: .tvos, xcodeTV: store, pick: forgotten, devices: paired)
        XCTAssertEqual(build, .ready)
        XCTAssertNil(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .tvos, xcodeTV: build))
        XCTAssertNil(AppDetailView.checkedTV(pick: forgotten, devices: paired), "the default is asked")
        XCTAssertEqual(AppDetailView.checkedTV(pick: F.tv, devices: paired), F.tv)
        let target = BuildTargetBar.target(devices: paired, delivery: .sideload, overrideUDID: forgotten,
                                           account: .free, overrideName: Self.forgottenTVName, xcodeTV: build)
        XCTAssertEqual(target, .overrideMissing(udid: forgotten, name: Self.forgottenTVName))
        XCTAssertEqual(BuildTargetBar.line(for: target, platform: .tvos),
                       "Example TV 3 isn't paired. Pair it again, or clear with ✕.")

        // The rows about Xcode and its Apple ID to do: Settings › Apple TV
        // shows them.
        let notOpened = F.store(try F.cli(answers: F.Answers(
            byTV: [forgotten: F.statusLine(rows: F.unpairedTVRows)], defaultTV: F.statusLine(rows: F.twoFailing)
        ), test: self))
        await notOpened.refresh(tv: nil)
        XCTAssertEqual(BuildsView.reinstallReadiness(for: toForgotten, xcodeTV: notOpened, devices: paired),
                       .needsSetup)
        XCTAssertEqual(wait(notOpened)?.line, PaidOnly.xcodeTVSetup)
        XCTAssertNil(wait(notOpened)?.page, "Settings › Apple TV's checklist, not a TV's page")
        XCTAssertEqual(AppDetailView.tvReadiness(platform: .tvos, xcodeTV: notOpened, pick: forgotten,
                                                 devices: paired), .needsSetup)
    }

    /// Add Apple TV before it has paired (S8): the TV it adds isn't one
    /// Graft has, so the checklist shows no other TV's Ready or rows. Once
    /// the answer names a TV, the three rows about a TV say "Pair it below.",
    /// the first to do and the two after it waiting on it, with no link,
    /// and the header isn't Ready. The rows about Xcode and the Apple ID are
    /// the answer's. With no TV named (none paired yet, or several and no
    /// default), the rows describe no TV and stay the answer's, a missing
    /// default's step included: pairing another TV doesn't choose one. Once
    /// the sheet has paired, its TV's own answer, checking until it lands.
    func testAddAppleTVBeforePairingShowsNoOtherTVsRows() async throws {
        let pairBelow = XcodeTVText.pairBelow
        let before = XcodeTVChecklistView.rowsBeforePairing(try F.status(F.statusLine(rows: F.allOK)).rows)
        XCTAssertEqual(before.map(\.key), F.keys)
        XCTAssertEqual(before.map(\.ok), [true, true, true, false, false, false])
        XCTAssertEqual(before.map(\.waits), [false, false, false, false, true, true])
        XCTAssertEqual(before.map { XcodeTVChecklistView.fix($0, pairsHere: true) },
                       [nil, nil, nil, pairBelow, pairBelow, pairBelow])
        XCTAssertEqual(before.map { XcodeTVChecklistView.link(for: $0) }, Array(repeating: nil as String?, count: 6))
        XCTAssertEqual(before.map { XcodeTVChecklistView.mark(for: $0) },
                       [.done, .done, .done, .toDo, .waiting, .waiting])
        XCTAssertEqual(XcodeTVChecklistView.rowsBeforePairing(try F.status(F.statusLine(rows: F.tvRowsFailing)).rows),
                       before, "the default TV paired in Graft, not yet in Xcode: still another TV's rows")
        let none = try F.status(F.statusLine(rows: F.twoFailing)).rows
        XCTAssertEqual(XcodeTVChecklistView.rowsBeforePairing(none), none, "none paired yet")
        let chooseDefault = "Choose a Default Apple TV in Settings › Apple TV."
        var askingRows = F.twoFailing
        askingRows[3] = F.Row(key: "tv-in-graft", ok: false, fix: chooseDefault)
        let asking = try F.status(F.statusLine(rows: askingRows)).rows
        XCTAssertEqual(XcodeTVChecklistView.rowsBeforePairing(asking), asking, "several paired, no default")
        XCTAssertEqual(XcodeTVChecklistView.fix(asking[3], pairsHere: true), chooseDefault,
                       "a missing default isn't fixed by pairing below")

        let tvC = "0000XXXX-XXXXXXXXXXXXXX0C"
        let cli = try F.cli(answers: F.Answers(byTV: [tvC: F.statusLine(rows: F.tvRowsFailing)],
                                               defaultTV: F.statusLine(rows: F.allOK)), test: self)
        let store = F.store(cli)
        await store.refresh(tv: nil)
        XCTAssertEqual(XcodeTVChecklistView.shown(store, tv: nil, pairsHere: false)?.ready, true,
                       "premise: Settings says Ready for the default TV")
        let sheet = try XCTUnwrap(XcodeTVChecklistView.shown(store, tv: nil, pairsHere: true))
        XCTAssertFalse(sheet.ready, "the sheet doesn't")
        XCTAssertEqual(sheet.rows, before)
        XCTAssertNil(XcodeTVChecklistView.shown(store, tv: tvC, pairsHere: true), "paired: checking its TV")
        await store.refresh(tv: tvC)
        let paired = try XCTUnwrap(XcodeTVChecklistView.shown(store, tv: tvC, pairsHere: true))
        XCTAssertEqual(paired.rows, try F.status(F.statusLine(rows: F.tvRowsFailing)).rows, "its own answer")
        XCTAssertFalse(paired.ready)
    }

    /// A wait for Xcode's setup judged for an Apple TV other than the
    /// default one (I1) points at that TV's page, whose checklist is the one
    /// it read: Settings › Apple TV's is the default TV's, and can say Ready
    /// while that TV isn't. On the app page, the bar's line, tooltip,
    /// VoiceOver line and button and Build & Install's tooltip, for the pick;
    /// in Builds, the line, its button, the row's tooltip and its menu note,
    /// for the TV a build went to. With no pick, a build with no TV of its
    /// own, or a TV that isn't paired: the line points at Settings › Apple TV.
    func testAWaitForAnotherTVPointsAtItsOwnPage() throws {
        let named = PaidOnly.xcodeTVSetup(for: F.otherTVName)
        XCTAssertEqual(named, "Finish setting up Free Apple ID through Xcode for Example TV 2, on its page.")
        XCTAssertEqual(XcodeTVText.openTVPage(F.otherTVName), "Open Example TV 2's page")
        XCTAssertTrue(PaidOnly.isXcodeTVSetup(named))
        XCTAssertTrue(PaidOnly.isXcodeTVSetup(PaidOnly.xcodeTVSetup))
        XCTAssertFalse(PaidOnly.isXcodeTVSetup(PaidOnly.xcodeTVChecking))
        XCTAssertFalse(PaidOnly.isXcodeTVSetup(nil))
        XCTAssertEqual(PaidOnly.appleTV(.free, xcodeTV: .needsSetup, tv: F.otherTVName), named)
        XCTAssertEqual(PaidOnly.appleTV(.free, xcodeTV: .needsSetup), PaidOnly.xcodeTVSetup)
        XCTAssertEqual(PaidOnly.appleTV(.free, xcodeTV: .checking, tv: F.otherTVName), PaidOnly.xcodeTVChecking)

        let tvA = try F.device(F.tvLine)
        let tvB = try F.device(F.tvLine.replacingOccurrences(of: F.tv, with: F.otherTV)
            .replacingOccurrences(of: F.tvName, with: F.otherTVName))
        let devices = [tvA, tvB]
        func page(_ target: BuildTarget, pick: String?) -> String? {
            BuildTargetBar.xcodeTVPage(target, pick: pick, devices: devices)?.udid
        }
        XCTAssertEqual(page(.needsXcodeTVSetup, pick: F.otherTV), F.otherTV)
        XCTAssertNil(page(.needsXcodeTVSetup, pick: nil), "the default's: Settings › Apple TV")
        XCTAssertNil(page(.needsXcodeTVSetup, pick: ""))
        XCTAssertNil(page(.needsXcodeTVSetup, pick: "0000XXXX-XXXXXXXXXXXXXX0C"), "not paired")
        XCTAssertNil(page(.checkingXcodeTV, pick: F.otherTV), "nothing to finish yet")
        XCTAssertEqual(BuildTargetBar.line(for: .needsXcodeTVSetup, platform: .tvos, tvPage: F.otherTVName), named)
        XCTAssertEqual(BuildTargetBar.line(for: .needsXcodeTVSetup, platform: .tvos), PaidOnly.xcodeTVSetup)
        XCTAssertEqual(BuildTargetBar.explanation(for: .needsXcodeTVSetup, platform: .tvos, tvPage: F.otherTVName),
                       named)
        XCTAssertEqual(BuildTargetBar.announcement(from: .checkingXcodeTV, to: .needsXcodeTVSetup, platform: .tvos,
                                                   tvPage: F.otherTVName), named)
        XCTAssertEqual(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .tvos,
                                                  xcodeTV: .needsSetup, tv: F.otherTVName), named)

        let tvApp = try F.app(platform: "tvos")
        let toB = try buildRecord(app: "tv", udid: F.otherTV)
        let unsaid = try buildRecord(app: "tv")
        XCTAssertEqual(BuildsView.reinstallTVPage(for: toB, devices: devices)?.udid, F.otherTV)
        XCTAssertNil(BuildsView.reinstallTVPage(for: unsaid, devices: devices), "the default's")
        XCTAssertNil(BuildsView.reinstallTVPage(for: try buildRecord(app: "tv", udid: "0000XXXX-XXXXXXXXXXXXXX0C"),
                                                devices: devices), "not paired")
        func wait(_ build: BuildRecord, _ ready: XcodeTVReadiness) -> (line: String, page: DeviceRecord?)? {
            BuildsView.xcodeTVWait(builds: [build], apps: [tvApp], account: .free, readiness: { _ in ready },
                                   tvPage: { BuildsView.reinstallTVPage(for: $0, devices: devices) })
        }
        XCTAssertEqual(wait(toB, .needsSetup)?.line, named)
        XCTAssertEqual(wait(toB, .needsSetup)?.page?.udid, F.otherTV)
        XCTAssertEqual(wait(unsaid, .needsSetup)?.line, PaidOnly.xcodeTVSetup)
        XCTAssertNil(wait(unsaid, .needsSetup)?.page)
        XCTAssertEqual(wait(toB, .checking)?.line, PaidOnly.xcodeTVChecking)
        XCTAssertNil(wait(toB, .checking)?.page, "nothing to finish yet")
        XCTAssertNil(wait(toB, .ready))
        XCTAssertEqual(BuildsView.reinstallRefusal(for: toB, apps: [tvApp], account: .free, xcodeTV: .needsSetup,
                                                   tv: F.otherTVName), named)
        XCTAssertEqual(BuildsView.refusalNote(named), "needs setup")
    }

    /// Two Apple TVs: Example TV the default, ready by its answer, and
    /// Example TV 2, paired in Graft and not yet in Xcode. `example`, an
    /// Apple TV app on a free Apple ID, and one build of it, delivered to
    /// Example TV 2.
    private func twoTVCLI() throws -> ScriptCLI {
        let p = AppDetailLayoutTests.printing
        let defaultTV = F.tvLine.replacingOccurrences(of: #""developer_mode":true"#,
                                                      with: #""developer_mode":true,"is_default":true"#)
        let otherTV = F.tvLine.replacingOccurrences(of: F.tv, with: F.otherTV)
            .replacingOccurrences(of: #""name":"\#(F.tvName)""#, with: #""name":"\#(F.otherTVName)""#)
        let devicesEnd = #"{"type":"devices-end","count":2,"failed":0}"#
        return try ScriptCLI(#"""
        case " $* " in
          *" --xcode-tv-status --device \#(F.otherTV) "*) printf '%s\n' '\#(F.statusLine(rows: F.tvRowsFailing))' ;;
          *" --xcode-tv-status "*) printf '%s\n' '\#(F.statusLine(rows: F.allOK))' ;;
          *" --list "*) \#(p([#"{"type":"account","account":"free"}"#, Self.tvApp])) ;;
          *" --cached-ipa "*) \#(p([AppDetailLayoutTests.cachedLine()])) ;;
          *" --builds "*) \#(p([BuildFixtures.buildLine(udid: F.otherTV)])) ;;
          *" --devices "*) \#(p([defaultTV, otherTV, devicesEnd])) ;;
        esac
        exit 0
        """#, test: self)
    }

    /// Who the panes sent the person to.
    private final class Sent {
        var tvs: [String] = []
        var settings = 0
    }

    /// The app page, with Example TV 2 picked and its setup not ready while
    /// the default's is: the bar names it and opens its page, and Build &
    /// Install's tooltip names it, with no Open Apple TV settings beside.
    func testAPickedTVsWaitOpensItsOwnPage() async throws {
        try AccessibilityTree.requireServed()
        let cli = try twoTVCLI()
        let xcodeTV = F.store(cli)
        let sent = Sent()
        let (box, config) = try await openAppPage(cli, xcodeTV: xcodeTV, showDevice: { sent.tvs.append($0) })
        await eventually({ xcodeTV.isReady }, "premise: the default TV is ready")
        config.pickDevice(F.otherTV, for: "example", name: F.otherTVName)
        await eventually({ xcodeTV.readiness(for: F.otherTV) == .needsSetup }, "premise: Example TV 2 isn't")
        settle(box)
        let named = PaidOnly.xcodeTVSetup(for: F.otherTVName)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains(named), "the bar names the TV: \(shown)")
        XCTAssertFalse(shown.contains(PaidOnly.xcodeTVSetup), "\(shown)")
        XCTAssertEqual(try buildButton(box).help, named)
        let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertFalse(buttons.contains(SettingsRow.appleTV.openLabel), "\(buttons)")
        try clickButton(named: XcodeTVText.openTVPage(F.otherTVName), in: box.window)
        settle(box, seconds: 0.2)
        XCTAssertEqual(sent.tvs, [F.otherTV])
    }

    /// Builds, with a build delivered to Example TV 2, whose setup isn't
    /// ready while the default's is: the line names it and opens its page,
    /// and the row's Reinstall… tooltip names it too.
    func testBuildsWaitForATVsOwnSetupOpensItsPage() async throws {
        try AccessibilityTree.requireServed()
        let cli = try twoTVCLI()
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        config.postNote = { _ in }
        _ = try await config.loadApps()
        let builds = BuildsStore(runner: cli.runner)
        _ = try await builds.load()
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let xcodeTV = F.store(cli)
        await xcodeTV.refresh(tv: nil)
        await xcodeTV.refresh(tv: F.otherTV)
        XCTAssertEqual(xcodeTV.readiness, .ready, "premise: the default TV is ready")
        let sent = Sent()
        let view = BuildsView(store: builds, config: config, artwork: ArtworkStore(runner: cli.runner),
                              staged: StagedIPAStore(runner: cli.runner), devices: devices,
                              settings: SettingsStore(runner: cli.runner), appUpdates: nil, xcodeTV: xcodeTV,
                              onOpenAppleTVSettings: { sent.settings += 1 }, onOpenTV: { sent.tvs.append($0) })
        let box = hosted(view, size: NSSize(width: 1100, height: 600))
        settle(box, seconds: 0.3)
        let named = PaidOnly.xcodeTVSetup(for: F.otherTVName)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains(named), "the line names the TV: \(shown)")
        let reinstall = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Reinstall…" })
        XCTAssertEqual(reinstall.help, named)
        let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertFalse(buttons.contains(SettingsRow.appleTV.openLabel), "\(buttons)")
        try clickButton(named: XcodeTVText.openTVPage(F.otherTVName), in: box.window)
        settle(box, seconds: 0.2)
        XCTAssertEqual(sent.tvs, [F.otherTV])
        XCTAssertEqual(sent.settings, 0)
    }

    /// One Apple TV paired, Example TV, the default, ready by its answer,
    /// and `example`, an Apple TV app on a free Apple ID, with one build
    /// delivered to a TV forgotten since (`forgottenTV`). The stand-in
    /// answers `--xcode-tv-status --device` for that TV as the CLI does for
    /// one that isn't paired: its tv-in-graft row asks to add it.
    private func forgottenTVCLI() throws -> ScriptCLI {
        let p = AppDetailLayoutTests.printing
        let defaultTV = F.tvLine.replacingOccurrences(of: #""developer_mode":true"#,
                                                      with: #""developer_mode":true,"is_default":true"#)
        let devicesEnd = #"{"type":"devices-end","count":1,"failed":0}"#
        return try ScriptCLI(#"""
        case " $* " in
          *" --xcode-tv-status --device \#(Self.forgottenTV) "*)
            printf '%s\n' '\#(F.statusLine(rows: F.unpairedTVRows))' ;;
          *" --xcode-tv-status "*) printf '%s\n' '\#(F.statusLine(rows: F.allOK))' ;;
          *" --list "*) \#(p([#"{"type":"account","account":"free"}"#, Self.tvApp])) ;;
          *" --cached-ipa "*) \#(p([AppDetailLayoutTests.cachedLine()])) ;;
          *" --builds "*) \#(p([BuildFixtures.buildLine(udid: Self.forgottenTV)])) ;;
          *" --devices "*) \#(p([defaultTV, devicesEnd])) ;;
        esac
        exit 0
        """#, test: self)
    }

    /// S1 in Builds: a build delivered to an Apple TV forgotten since waits
    /// for no setup Settings › Apple TV can't finish. No setup line and no
    /// Open Apple TV settings, its Reinstall… opens (to say the TV isn't
    /// connected), and Builds doesn't ask about that TV.
    func testABuildForAForgottenTVDoesntWaitForItsSetup() async throws {
        try AccessibilityTree.requireServed()
        let cli = try forgottenTVCLI()
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        config.postNote = { _ in }
        _ = try await config.loadApps()
        let builds = BuildsStore(runner: cli.runner)
        _ = try await builds.load()
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let xcodeTV = F.store(cli)
        let view = BuildsView(store: builds, config: config, artwork: ArtworkStore(runner: cli.runner),
                              staged: StagedIPAStore(runner: cli.runner), devices: devices,
                              settings: SettingsStore(runner: cli.runner), appUpdates: nil, xcodeTV: xcodeTV,
                              onOpenAppleTVSettings: {}, onOpenTV: { _ in })
        let box = hosted(view, size: NSSize(width: 1100, height: 600))
        await eventually({ xcodeTV.isReady }, "premise: the default's answer: \(cli.argv())")
        settle(box, seconds: 0.3)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertFalse(shown.contains { PaidOnly.isXcodeTVSetup($0) }, "a setup line: \(shown)")
        let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertFalse(buttons.contains(SettingsRow.appleTV.openLabel), "\(buttons)")
        let reinstall = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Reinstall…" })
        XCTAssertNotEqual(reinstall.enabled, false, "Reinstall… waits: \(reinstall.help ?? "")")
        XCTAssertFalse(cli.argv().contains { $0.contains(Self.forgottenTV) }, "asked about it: \(cli.argv())")
    }

    /// S1 on the app page: a pick of an Apple TV forgotten since says it
    /// isn't paired, with ✕ to clear it, not a setup Settings › Apple TV
    /// can't finish, and the page doesn't ask about that TV.
    func testAPickOfAForgottenTVSaysItIsntPaired() async throws {
        try AccessibilityTree.requireServed()
        let cli = try forgottenTVCLI()
        let xcodeTV = F.store(cli)
        let (box, config) = try await openAppPage(cli, xcodeTV: xcodeTV)
        await eventually({ xcodeTV.isReady }, "premise: the default is ready: \(cli.argv())")
        config.pickDevice(Self.forgottenTV, for: "example", name: Self.forgottenTVName)
        // Time for the page's check of its pick to start, were there one.
        try await Task.sleep(nanoseconds: 500_000_000)
        settle(box)
        let missing = BuildTarget.overrideMissing(udid: Self.forgottenTV, name: Self.forgottenTVName)
        let shown = try AccessibilityTree.nodes(in: box.window).compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains(BuildTargetBar.line(for: missing, platform: .tvos)), "\(shown)")
        XCTAssertFalse(shown.contains { PaidOnly.isXcodeTVSetup($0) }, "a setup line: \(shown)")
        let build = try buildButton(box)
        XCTAssertEqual(build.enabled, false, "premise: a build waits for a TV that isn't paired")
        XCTAssertEqual(build.help, BuildTargetBar.explanation(for: missing, account: .free))
        XCTAssertFalse(cli.argv().contains { $0.contains(Self.forgottenTV) }, "asked about it: \(cli.argv())")
    }

    // MARK: Install without extensions

    private static let otherTV = "0000XXXX-XXXXXXXXXXXXXX0B"
    private static let otherTVName = "Example TV 2"
    private static let overLimit = "Keeping its 2 extensions needs 2 more App IDs than this week has left."

    /// Two Apple TVs, Example TV the default, and `example`, an Apple TV app
    /// on a free Apple ID whose Xcode setup is ready. A build without
    /// `--no-extensions` stops at the week's App IDs
    /// (`extensions-over-limit`); one with it installs, once the test writes
    /// `go`. Both only for Example TV 2: a build anywhere else prints
    /// nothing.
    private func offerCLI() throws -> ScriptCLI {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcode_tv_offer_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try F.statusLine(rows: F.allOK).write(to: dir.appending(path: "status"), atomically: true, encoding: .utf8)
        let p = AppDetailLayoutTests.printing
        let defaultTV = F.tvLine.replacingOccurrences(of: #""developer_mode":true"#,
                                                      with: #""developer_mode":true,"is_default":true"#)
        let otherTV = F.tvLine.replacingOccurrences(of: F.tv, with: Self.otherTV)
            .replacingOccurrences(of: #""name":"\#(F.tvName)""#, with: #""name":"\#(Self.otherTVName)""#)
        let start = #"{"type":"build-start","app":"example","bundle_id":"com.example.app","delivery":"sideload"}"#
        let installed = p([
            start, #"{"type":"stage","name":"install","status":"start"}"#,
            #"{"type":"stage","name":"install","status":"end"}"#,
            #"{"type":"build-end","app":"example","ok":true,"error":null,"elapsed_seconds":1.0}"#,
        ])
        let stopped = p([
            start, #"{"type":"stage","name":"sign","status":"start"}"#,
            #"{"type":"build-end","app":"example","ok":false,"error":"\#(Self.overLimit)","elapsed_seconds":1.0,"#
                + #""next_step":"extensions-over-limit"}"#,
        ])
        let account = #"{"type":"account","account":"free"}"#
        let devicesEnd = #"{"type":"devices-end","count":2,"failed":0}"#
        return try ScriptCLI(#"""
        d='\#(dir.path)'
        g=$(dirname "$0")
        case " $* " in
          *" --xcode-tv-status "*) cat "$d/status"; printf '\n' ;;
          *" --list "*) \#(p([account, Self.tvApp])) ;;
          *" --cached-ipa "*) \#(p([AppDetailLayoutTests.cachedLine()])) ;;
          *" --devices "*) \#(p([defaultTV, otherTV, devicesEnd])) ;;
          *" --device \#(Self.otherTV) --no-extensions example ")
            i=0; while [ ! -e "$g/go" ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done
            \#(installed)
            exit 0 ;;
          *" --device \#(Self.otherTV) example ")
            \#(stopped)
            exit 1 ;;
        esac
        exit 0
        """#, test: self)
    }

    private static func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    /// The extensions offer's answer goes to, and names, the TV the stopped
    /// build was for: Stop's question and the status line say the TV the
    /// argv names, whatever the bar says by then. Here the pick is gone
    /// before the answer, so the bar names the default TV.
    func testInstallWithoutExtensionsGoesToAndNamesTheStoppedBuildsTV() async throws {
        try AccessibilityTree.requireServed()
        let cli = try offerCLI()
        let xcodeTV = F.store(cli)
        let (box, config) = try await openAppPage(cli, xcodeTV: xcodeTV)
        await eventually({ xcodeTV.isReady }, "premise: Xcode's setup is ready")
        config.pickDevice(Self.otherTV, for: "example", name: Self.otherTVName)
        // The gate reads the picked TV's own answer, which the page asks for.
        await eventually({ xcodeTV.isReady(for: Self.otherTV) }, "premise: the picked TV's setup is ready")
        settle(box)
        XCTAssertNotEqual(try buildButton(box).enabled, false, "premise: Build & Install opens")

        try clickButton(named: "Build & Install", in: box.window)
        await eventually({ box.window.attachedSheet != nil }, "the offer never came up: \(cli.argv())")
        XCTAssertTrue(cli.argv().contains("--json --device \(Self.otherTV) example"), "\(cli.argv())")
        let offer = try XCTUnwrap(box.window.attachedSheet)
        let said = Self.views(in: offer.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(said.contains(Self.overLimit), "the build's own message: \(said)")

        // The bar moves on before the answer.
        config.pickDevice(nil, for: "example")
        settle(box, seconds: 0.2)
        let install = try XCTUnwrap(Self.views(in: offer.contentView).compactMap { $0 as? NSButton }
            .first { $0.title == XcodeTVText.installWithoutExtensions }, "no Install without extensions")
        install.performClick(nil)
        let relaunch = "--json --device \(Self.otherTV) --no-extensions example"
        await eventually({ cli.argv().contains(relaunch) }, "no relaunch for the same TV: \(cli.argv())")
        XCTAssertEqual(config.buildingApp, "example")
        XCTAssertEqual(config.buildDevice, Self.otherTVName, "Stop's question names the TV the build goes to")

        released(cli)
        await eventually({ config.buildingApp == nil }, "the build never ended")
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(box, seconds: 0.2)
        let shown = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(shown.contains(AppStatusLine.text(.builtSideload(device: Self.otherTVName), now: Date())),
                      "the status line names the TV it installed on: \(shown)")
    }

    func testExtensionsOfferWords() throws {
        XCTAssertEqual(XcodeTVText.installWithoutExtensions, "Install without extensions")
        XCTAssertEqual(XcodeTVText.cancel, "Cancel")
        XCTAssertEqual(CLIContract.NextStep.extensionsOverLimit, "extensions-over-limit")
        XCTAssertEqual(XcodeTVText.updateExtensionsLine,
                       "Build & Install on the app's page can install it without its extensions.")

        // The offer comes from `build-end`'s `next_step`, its message from
        // `error`, as sent.
        let said = "Its 3 extensions need 3 more App IDs this week, and 1 is left."
        let over = #"{"type":"build-end","app":"tv","ok":false,"error":"\#(said)","elapsed_seconds":4.0,"next_step":"extensions-over-limit"}"#
        XCTAssertEqual(AppDetailView.extensionsOffer(in: over.buildEvents()), said)
        let developerMode = over.replacingOccurrences(of: "extensions-over-limit", with: "developer-mode")
        XCTAssertNil(AppDetailView.extensionsOffer(in: developerMode.buildEvents()))
        let failed = #"{"type":"build-end","app":"tv","ok":false,"error":"\#(said)","elapsed_seconds":4.0}"#
        XCTAssertNil(AppDetailView.extensionsOffer(in: failed.buildEvents()))
        // A step the build log calls a failure, not "Needs Developer Mode".
        XCTAssertNil(BuildNextStep(kind: CLIContract.NextStep.extensionsOverLimit, said: said))

        // The answer: the same build, the same TV, without its extensions.
        var options = BuildOptions()
        options.deviceUDID = F.tv
        XCTAssertEqual(options.withoutExtensions().cliArgs, [CLIContract.Flag.device, F.tv, CLIContract.Flag.noExtensions])
        XCTAssertFalse(options.cliArgs.contains(CLIContract.Flag.noExtensions))
        XCTAssertEqual(BuildOptions().exporting(to: "/x.ipa", replacing: false).withoutExtensions().cliArgs,
                       [CLIContract.Flag.exportIPA, "/x.ipa"], "an export signs nothing")

        // Update: the app whose build stopped there.
        XCTAssertEqual(AppUpdatesStore.extensionsOverLimit(in: over.buildEvents()[0]), "tv")
        XCTAssertNil(AppUpdatesStore.extensionsOverLimit(in: developerMode.buildEvents()[0]))
    }

    // MARK: Fixtures

    private func tvInfo() -> IPAInfoRecord {
        var record = iPhoneInfo()
        record.bundleId = "com.example.tv"
        record.minimumIOS = "17.0"
        record.deviceFamily = nil
        record.platform = .tvos
        return record
    }

    private func iPhoneInfo() -> IPAInfoRecord {
        let line = #"{"type":"ipa-info","ok":true,"path":"/x/Example.ipa","filename":"Example.ipa","bundle_id":"com.example.app","display_name":"Example","suggested_name":"example","version":"1.0","encrypted":false,"decrypt_ready":true}"#
        guard case let .ipaInfo(record)? = line.buildEvents().first else { fatalError("ipa-info fixture") }
        return record
    }

    /// A build of `app` that installed, on `udid` when given.
    private func buildRecord(app: String, udid: String? = nil) throws -> BuildRecord {
        let delivered = udid.map { "\"\($0)\"" } ?? "null"
        let line = #"{"type":"build-record","id":7,"timestamp":"2026-11-17T10:00:00","app":"\#(app)","bundle_id":"com.example.app","version":"1.0","tweaks":[],"ipa_path":"/b/x.ipa","ipa_sha256":null,"log_path":null,"signing_team":null,"udid":\#(delivered),"success":true,"error":null,"target":"device"}"#
        guard case let .buildRecord(record)? = line.buildEvents().first else {
            throw XCTSkip("build-record fixture did not decode")
        }
        return record
    }
}
