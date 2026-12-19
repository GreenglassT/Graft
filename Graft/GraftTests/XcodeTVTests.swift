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
    /// with its Save and Revert, as before.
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
        XCTAssertNil(line([build], nil), "no Xcode route here: the row's own refusal, as before it")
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
                       "a view with no Xcode route, as before")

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

    /// A window that opens Add Apple TV as the app does: a sheet.
    struct PresentsAddAppleTV: View {
        @ObservedObject var shown: SheetShown
        @PassedThrough var store: AppleTVStore
        @PassedThrough var settings: SettingsStore

        var body: some View {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                .sheet(isPresented: $shown.sheet) { AddAppleTVSheet(store: store, settings: settings) }
        }
    }

    /// Add Apple TV opens at its ideal size, 560 pt wide, not its minimum:
    /// the width its checklist and pairing steps were laid out for, and the
    /// height a free Apple ID's checklist fits in before pairing
    /// (`testAFreeAddAppleTVShowsItsSearchingLineAboveTheFooter`). At that
    /// size it fits inside the window at its minimum size.
    func testAddAppleTVOpensAtItsIdealSize() async throws {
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
        XCTAssertEqual(content.height, AddAppleTVSheet.idealHeight, "opened at \(content.size)")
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

    /// On a free Apple ID before pairing, Add Apple TV at its ideal size
    /// fits its content: the checklist with Xcode's pairing how-to whole,
    /// the instructions, and "Looking for an Apple TV waiting to pair…",
    /// whose line sits above the footer's divider with the content's bottom
    /// margin under it, not on the divider at the default scroll.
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
                         size: NSSize(width: AddAppleTVSheet.width, height: AddAppleTVSheet.idealHeight))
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
        // The footer's divider is a gutter above Cancel, and the content's
        // bottom margin a gutter above the divider.
        XCTAssertLessThanOrEqual(said.maxY, footer.minY - 2 * Metrics.paneGutter,
                                 "the searching line runs into the footer: \(said) over Cancel at \(footer)")
        XCTAssertTrue(cli.argv().allSatisfy { !$0.contains("--pair-apple-tv") }, "premise: pairing has its own CLI")
        await eventually({ looking.argv().contains("--json --pair-apple-tv") }, "premise: it's looking: \(looking.argv())")
    }

    /// Inside Add Apple TV, the step of the row for the Apple TV paired in
    /// Graft (`tv-in-graft`) is the sheet's own pairing, just below it: not
    /// the CLI's "choose Add Apple TV… in Settings › Apple TV", which is
    /// where the person already is. That holds when the row asks for a
    /// Default Apple TV too, since the sheet asks about the TV it pairs.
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
        for (rows, cliWords) in [(F.twoFailing, F.addInGraft), (askingDefault, chooseDefault)] {
            let (store, cli) = try await F.loaded(rows: rows, test: self)
            let appleTV = AppleTVStore(runner: cli.runner)
            let sheet = hosted(AddAppleTVSheet(store: appleTV, settings: SettingsStore(runner: cli.runner),
                                               account: .free, xcodeTV: store), width: 560)
            settle(sheet, seconds: 0.6)
            let nodes = try AccessibilityTree.nodes(in: sheet.window)
            let shown = nodes.compactMap { $0.value as? String }
            let fix = try XCTUnwrap(nodes.first { ($0.value as? String) == pairBelow },
                                    "the sheet's tv-in-graft row doesn't point at its pairing: \(shown)")
            XCTAssertEqual(fix.help, pairBelow, "the whole step in its tooltip")
            XCTAssertFalse(shown.contains(cliWords), "the CLI's step, from inside the sheet: \(shown)")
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
        // With no Xcode route in the view (nil), the paid-only reasons, as before.
        XCTAssertEqual(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .tvos),
                       PaidOnly.sideloadTVApp)
        XCTAssertEqual(AppleTVSettingsSection.defaultTVLock(account: .free, xcodeTV: nil), PaidOnly.settings)
        XCTAssertTrue(AppleTVSettingsSection.showsProfile(account: nil), "an account not known yet: as before")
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
    /// 287): a green title says "go". A failure's red stays, as its dot's does.
    func testAWaitingBuildAndInstallDimsItsTitleToo() {
        XCTAssertEqual(BuildButton.labelColor(.idle, enabled: true), Palette.success)
        XCTAssertEqual(BuildButton.labelColor(.idle, enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.labelColor(.ok, enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.labelColor(.cancelled, enabled: false), Palette.textDim)
        XCTAssertEqual(BuildButton.labelColor(.failed(message: "x"), enabled: false), Palette.danger)
        XCTAssertEqual(BuildButton.labelColor(.failed(message: "x"), enabled: true), Palette.danger)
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
        XCTAssertTrue(store.isReady)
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
        XCTAssertEqual(ContentView.xcodeTVTarget(selection: .device(F.tv), devices: [phone, tv]), F.tv)
        XCTAssertNil(ContentView.xcodeTVTarget(selection: .device(phone.udid), devices: [phone, tv]))
        XCTAssertNil(ContentView.xcodeTVTarget(selection: nil, devices: [tv]))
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
    private func openAppPage(_ cli: ScriptCLI, xcodeTV: XcodeTVStore) async throws -> (box: Hosted, config: ConfigStore) {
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
            showSettings: { _ in }, playCover: .inert, xcodeTV: xcodeTV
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

    private func buildRecord(app: String) throws -> BuildRecord {
        let line = #"{"type":"build-record","id":7,"timestamp":"2026-11-17T10:00:00","app":"\#(app)","bundle_id":"com.example.app","version":"1.0","tweaks":[],"ipa_path":"/b/x.ipa","ipa_sha256":null,"log_path":null,"signing_team":null,"udid":null,"success":true,"error":null,"target":"device"}"#
        guard case let .buildRecord(record)? = line.buildEvents().first else {
            throw XCTSkip("build-record fixture did not decode")
        }
        return record
    }
}
