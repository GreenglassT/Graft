import Foundation
import SwiftUI
import XCTest
@testable import Graft

/// The per-device delivery states, and the four sentences a row can say about
/// them.
///
/// The decision under test is the one the whole per-device pane rests on:
/// "delivered" is a question about a *phone*, and this store is the only place
/// in the app that asks it that way. `ConfigStore.deliveryStates` asks the
/// unscoped version and two live views depend on that meaning, so the two
/// answers must be able to disagree — and here they are made to.
@MainActor
final class DeviceDeliveryStoreTests: XCTestCase {

    private static let phoneA = "00008030-0000000000000003"
    private static let phoneB = "00008030-0000000000000001"

    private func sh() -> CLIRunner {
        CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
    }

    private static func stateJSON(
        app: String, kind: String, summary: String, reasons: [String] = []
    ) -> String {
        let joined = reasons.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"type":"delivery-state","app":"\#(app)","kind":"\#(kind)","summary":"\#(summary)","reasons":[\#(joined)],"pushed_at":null}\n"#
    }

    private func load(
        _ store: DeviceDeliveryStore, udid: String, printing lines: String
    ) async {
        await store.load(udid: udid, argsOverride: ["-c", "printf '\(lines)'"])
    }

    // MARK: - What reaches the CLI

    /// The flag that makes this store worth existing.
    ///
    /// `--delivery-state` without `--device` is not an error — it is a
    /// *successful* run answering the unscoped question, the same one `--list`
    /// already answers. Dropped, this pane would go on rendering, go on showing
    /// summaries, and quietly stop being about the phone whose name is at the
    /// top of it. Nothing else in the app could tell.
    func test_the_argv_scopes_the_query_to_one_phone() {
        XCTAssertEqual(
            DeviceDeliveryStore.stateArgs(udid: Self.phoneA),
            ["--json", "--delivery-state", "--device", Self.phoneA]
        )
    }

    // MARK: - Two phones, two answers

    /// The property the single-state view could not express: the same app,
    /// delivered to one phone and never to the other.
    func test_the_same_app_has_a_different_answer_on_each_phone() async {
        let store = DeviceDeliveryStore(runner: sh())
        await load(
            store, udid: Self.phoneA,
            printing: Self.stateJSON(
                app: "example", kind: "current", summary: "Matches the last delivery."
            )
        )
        await load(
            store, udid: Self.phoneB,
            printing: Self.stateJSON(
                app: "example", kind: "never", summary: "Not sent to a device yet."
            )
        )

        XCTAssertEqual(
            DeviceAppsSection.state(of: "example", in: store.readout(for: Self.phoneA))?.kind,
            .current
        )
        XCTAssertEqual(
            DeviceAppsSection.state(of: "example", in: store.readout(for: Self.phoneB))?.kind,
            .never,
            "loading a second phone must not overwrite the first phone's answer — the "
            + "readouts are keyed by udid precisely so both can stand"
        )
    }

    /// A phone nobody has asked about yet is `.pending`, not "no states".
    /// Everything downstream branches on that difference: before the first load
    /// every app is missing from the map, and reading missing as "the CLI said
    /// nothing" would have the pane make claims it hasn't checked.
    func test_an_unloaded_phone_reads_as_pending() {
        let store = DeviceDeliveryStore(runner: sh())
        XCTAssertEqual(store.readout(for: Self.phoneA), .pending)
    }

    /// stdout is the one input this process doesn't control, and
    /// `Dictionary(uniqueKeysWith:)` traps on a repeated key. A duplicated app
    /// should cost a row's status line, not the GUI.
    func test_a_repeated_app_keeps_the_last_line_rather_than_trapping() async {
        let store = DeviceDeliveryStore(runner: sh())
        await load(
            store, udid: Self.phoneA,
            printing: Self.stateJSON(
                app: "example", kind: "never", summary: "Not sent to a device yet."
            ) + Self.stateJSON(
                app: "example", kind: "stale", summary: "Changed since the last delivery."
            )
        )
        XCTAssertEqual(
            DeviceAppsSection.state(of: "example", in: store.readout(for: Self.phoneA))?.kind,
            .stale
        )
    }

    // MARK: - When the read fails

    /// A failure with nothing to fall back on is recorded, not swallowed.
    ///
    /// The stores that swallow — `ArtworkStore`, `DeviceInfoStore` — degrade to
    /// a letter tile and a dash, neither of which claims anything. A row with
    /// no delivery record has to *say* something, and the only honest options
    /// are "we haven't asked" and "we couldn't". So the failure has to survive
    /// to the view.
    func test_a_failed_read_with_nothing_to_keep_is_recorded() async {
        let store = DeviceDeliveryStore(runner: sh())
        await store.load(
            udid: Self.phoneA,
            argsOverride: ["-c", "printf 'database is locked\\n' >&2; exit 1"]
        )
        guard case let .failed(message) = store.readout(for: Self.phoneA) else {
            return XCTFail("a non-zero exit with no prior states should record .failed")
        }
        XCTAssertTrue(
            message.contains("database is locked"),
            "the CLI's own message is the only thing that says why: \(message)"
        )
    }

    /// A failed *refresh* leaves the states it already had standing.
    ///
    /// Same call `ConfigStore.refreshDeliveryStates` makes, for its reason:
    /// stale is closer to the truth than absent. Blanking a populated section
    /// because a re-read failed replaces four correct sentences with one
    /// apology.
    func test_a_failed_refresh_keeps_the_states_already_read() async {
        let store = DeviceDeliveryStore(runner: sh())
        await load(
            store, udid: Self.phoneA,
            printing: Self.stateJSON(
                app: "example", kind: "stale", summary: "Changed since the last delivery."
            )
        )
        await store.load(
            udid: Self.phoneA,
            argsOverride: ["-c", "printf 'device went away\\n' >&2; exit 1"]
        )
        XCTAssertEqual(
            DeviceAppsSection.state(of: "example", in: store.readout(for: Self.phoneA))?.kind,
            .stale,
            "the failed refresh replaced states that were true a moment ago"
        )
    }

    /// A phone the CLI answered for, with nothing to say about any app, is
    /// `.ready` and empty — not `.pending` and not `.failed`. This is what an
    /// empty config produces, and it is the one case where every row correctly
    /// reads "No delivery state reported for this app."
    func test_an_empty_answer_is_ready_rather_than_pending() async {
        let store = DeviceDeliveryStore(runner: sh())
        await load(store, udid: Self.phoneA, printing: "")
        XCTAssertEqual(store.readout(for: Self.phoneA), .ready([:]))
    }
}

/// The four sentences a row can carry, and which states earn a dot.
///
/// Tested as values rather than through a rendered view, the same way
/// `DeviceStatStripValueTests` treats the strip: asserting on a SwiftUI body is
/// expensive and brittle, and every decision worth pinning here is a pure
/// function of the readout.
///
/// The decision that matters most: **"we haven't asked" must never render as
/// "never delivered".** The section's whole claim is that it says something true
/// about *this* phone, and the one way to make it a liar is to let an unanswered
/// question look like an answer.
@MainActor
final class DeviceAppsSectionCopyTests: XCTestCase {

    private static func record(
        app: String = "example", kind: DeliveryKind, summary: String, reasons: [String] = []
    ) -> DeliveryStateRecord {
        DeliveryStateRecord(
            app: app, kind: kind, summary: summary, reasons: reasons, pushedAt: nil
        )
    }

    /// The answered case is one status (D§6.2), the app page's words
    /// (`DeliveryKind.statusLabel`), with the CLI's own sentence and its
    /// reasons, unedited, on the tooltip.
    func test_an_answered_app_shows_one_status_with_the_clis_summary_on_hover() {
        let readout = DeviceDeliveryStore.Readout.ready([
            "example": Self.record(kind: .stale, summary: "Changed since the last delivery.",
                                   reasons: ["a-tweak.deb added"]),
        ])
        XCTAssertEqual(DeviceAppsSection.statusLine(of: "example", in: readout, kind: "iPhone"), "Out of date")
        XCTAssertEqual(DeviceAppsSection.statusHelp(of: "example", in: readout, kind: "iPhone"),
                       Self.record(kind: .stale, summary: "Changed since the last delivery.",
                                   reasons: ["a-tweak.deb added"]).detail)
        for kind in [DeliveryKind.current, .unknown] {
            let one = DeviceDeliveryStore.Readout.ready(["example": Self.record(kind: kind, summary: "x")])
            XCTAssertEqual(DeviceAppsSection.statusLine(of: "example", in: one, kind: "iPhone"), kind.statusLabel)
        }
    }

    /// An app delivered through LiveContainer, on a device with none, never
    /// reads Up to date: the line says when it was delivered, as the app page's
    /// does, and the tooltip says what's missing in the bar's words. A
    /// sideloaded app's row, and a row whose device LiveContainer is unknown
    /// to be missing from, read as before.
    func test_a_livecontainer_app_where_livecontainer_is_gone_reads_as_the_app_page_does() {
        let pushed = "2026-05-13T16:20:00+00:00"
        let current = DeliveryStateRecord(app: "example", kind: .current, summary: "Up to date with the last delivery.",
                                          reasons: [], pushedAt: pushed)
        let readout = DeviceDeliveryStore.Readout.ready(["example": current])
        let now = Date()
        let delivered = AppStatusLine.delivered(at: DateHelpers.parseISO8601(pushed), now: now)
        XCTAssertEqual(
            DeviceAppsSection.statusLine(of: "example", in: readout, kind: "iPad",
                                         liveContainerMissingOn: "iPad mini", now: now), delivered)
        XCTAssertEqual(
            DeviceAppsSection.statusHelp(of: "example", in: readout, kind: "iPad",
                                         liveContainerMissingOn: "iPad mini"),
            BuildTargetBar.liveContainerMissingLine(name: "iPad mini"))
        XCTAssertEqual(
            DeviceAppsSection.statusHelp(of: "example", in: readout, kind: "iPad",
                                         liveContainerMissingOn: "iPad mini"),
            "LiveContainer isn't on iPad mini")
        // Present or unknown: nil says nothing, so the row is as before.
        XCTAssertEqual(DeviceAppsSection.statusLine(of: "example", in: readout, kind: "iPad", now: now),
                       "Up to date")
        XCTAssertEqual(DeviceAppsSection.statusHelp(of: "example", in: readout, kind: "iPad"),
                       "Up to date with the last delivery.")
        // Another state keeps its own words.
        let stale = DeviceDeliveryStore.Readout.ready([
            "example": Self.record(kind: .stale, summary: "Changed since the last delivery.")])
        XCTAssertEqual(DeviceAppsSection.statusLine(of: "example", in: stale, kind: "iPad",
                                                    liveContainerMissingOn: "iPad mini"), "Out of date")
    }

    /// The device's side of the rule: known missing only when the listing
    /// could read the phone's apps and found no LiveContainer.
    func test_a_device_is_known_to_lack_livecontainer_only_when_the_listing_could_tell() throws {
        func device(_ json: String) throws -> DeviceRecord {
            try JSONDecoder().decode(DeviceRecord.self, from: Data(json.utf8))
        }
        let base = #""udid":"u","name":"iPad mini","model":"iPad14,1","ios_version":"27.0","connection_type":"USB""#
        XCTAssertTrue(try device("{\(base),\"livecontainer_known\":true}").liveContainerKnownMissing)
        XCTAssertFalse(try device("{\(base),\"livecontainer_known\":false}").liveContainerKnownMissing)
        XCTAssertFalse(try device(
            "{\(base),\"livecontainer_known\":true,\"livecontainer_bundle_id\":\"com.example.lc\"}"
        ).liveContainerKnownMissing)
    }

    /// Bar one: `never` on a device's page is about that device. The CLI's
    /// "Not sent to a device yet." was untrue of an app delivered to another
    /// one (the 2.3.2 review), so the tooltip says it of this device, by its
    /// kind (tone §2 #74).
    func test_an_app_never_delivered_here_says_so_of_this_device() {
        let readout = DeviceDeliveryStore.Readout.ready([
            "example": Self.record(kind: .never, summary: "Not sent to a device yet."),
        ])
        XCTAssertEqual(DeviceAppsSection.statusLine(of: "example", in: readout, kind: "iPhone"), "Not delivered")
        XCTAssertEqual(DeviceAppsSection.statusHelp(of: "example", in: readout, kind: "iPhone"),
                       "Not delivered to this iPhone.")
        XCTAssertEqual(DeviceAppsSection.statusHelp(of: "example", in: readout, kind: "iPad"),
                       "Not delivered to this iPad.")
    }

    /// Asked, answered, and this app wasn't in the answer — an older CLI, or a
    /// state it declined to compute: Status unknown, with the reason
    /// `AppDetailView` uses for the same fact on hover.
    func test_an_app_the_cli_did_not_describe_says_so() {
        let readout = DeviceDeliveryStore.Readout.ready([
            "example": Self.record(kind: .current, summary: "Matches the last delivery."),
        ])
        XCTAssertEqual(DeviceAppsSection.statusLine(of: "charlie", in: readout, kind: "iPhone"), "Status unknown")
        XCTAssertEqual(DeviceAppsSection.statusHelp(of: "charlie", in: readout, kind: "iPhone"),
                       "No delivery state reported for this app.")
    }

    /// The load hasn't landed. This is the assertion the section exists to keep
    /// honest: an unanswered question must not read as `never`.
    func test_a_pending_read_says_it_is_still_reading() {
        let line = DeviceAppsSection.statusLine(of: "example", in: .pending, kind: "iPhone")
        XCTAssertEqual(line, "Reading this iPhone's delivery log…")
        XCTAssertFalse(
            line.lowercased().contains("never"),
            "a state nobody has read yet must never be phrased as a delivery verdict"
        )
    }

    /// The read failed. The reason is on screen once, above every row, so the
    /// row itself carries the app's established mark for "no reading" rather
    /// than the same apology N times.
    func test_a_failed_read_leaves_the_row_blank_rather_than_guessing() {
        XCTAssertEqual(
            DeviceAppsSection.statusLine(of: "example", in: .failed("database is locked"), kind: "iPhone"),
            "—"
        )
    }

    /// The dot is driven by `DeliveryKind.needsAttention` through
    /// `state(of:in:)`, so every state nobody has read yet produces no record
    /// and therefore no dot. A mark the user is meant to act on must not appear
    /// for a question that was never asked.
    func test_no_record_is_produced_for_a_state_that_was_never_read() {
        XCTAssertNil(DeviceAppsSection.state(of: "example", in: .pending))
        XCTAssertNil(DeviceAppsSection.state(of: "example", in: .failed("nope")))
    }

    /// The dot's predicate is `DeliveryKind`'s, not a second copy of it. This
    /// pins the pairing the row relies on: the one kind that earns a mark, and
    /// the three that stay quiet.
    func test_the_dot_follows_the_models_own_decision() {
        XCTAssertFalse(DeliveryKind.never.needsAttention, "every app starts there: a next step, not a mark (2.3.2)")
        XCTAssertTrue(DeliveryKind.stale.needsAttention)
        XCTAssertFalse(DeliveryKind.current.needsAttention)
        XCTAssertFalse(
            DeliveryKind.unknown.needsAttention,
            "`unknown` means we genuinely can't say — marking it trains the user to "
            + "ignore the mark that matters"
        )
    }

    // MARK: - The regression this section is one edit away from

    /// **The device pane must not read `ConfigStore.deliveryStates`.**
    ///
    /// That map is `--list`'s unscoped answer: "delivered anywhere". Two live
    /// views mean it that way — `SidebarView`'s warning dot and
    /// `AppDetailView`'s delivery card — and neither names a phone.
    ///
    /// The regression this guards is not hypothetical, it is the *obvious fix*:
    /// a row on phone B reading "Not sent to a device yet." for an app the
    /// sidebar shows as delivered looks exactly like a bug, and the one-line
    /// repair is to reach for the map that agrees with the sidebar. Nothing
    /// else here would fail — the rows would keep rendering, the section would
    /// simply stop being about a phone, which is the entire feature. So the
    /// scan is the test: `Views/Devices/` may not name that field at all.
    ///
    /// Source-scanned for the same reason `CLIContractTests` scans for bare
    /// flag literals: the property is about which *identifier* a caller reaches
    /// for, and no runtime assertion can see that choice.
    func test_the_device_pane_does_not_read_the_unscoped_delivery_states() throws {
        let dir = URL(fileURLWithPath: #filePath)   // …/GraftTests/…Tests.swift
            .deletingLastPathComponent()            // …/GraftTests
            .deletingLastPathComponent()            // …/Graft (project dir)
            .appendingPathComponent("Graft/Views/Devices")
        guard FileManager.default.fileExists(atPath: dir.path) else {
            throw XCTSkip("app sources not found at \(dir.path)")
        }
        let files = try FileManager.default
            .contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty, "no Swift sources under \(dir.path) — scanned nothing")

        var offenders: [String] = []
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8)
                .components(separatedBy: .newlines)
                .enumerated()
                // Comments dropped, so the doc comments that *explain* this
                // rule aren't reported as breaking it.
                .filter { !$0.element.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            for (offset, text) in lines where text.contains("deliveryStates") {
                offenders.append("\(file.lastPathComponent):\(offset + 1)")
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            """
            \(offenders.joined(separator: ", ")) reads ConfigStore.deliveryStates, which \
            answers "delivered anywhere". The per-device pane must read \
            DeviceDeliveryStore instead — an app delivered to another phone genuinely \
            reads as never delivered here, and that disagreement is the feature.
            """
        )
    }

    // MARK: - A row opens its app

    /// Two apps, one up to date and one out of date, in the section hosted
    /// alone with the page's gutter around it: a row's highlight reaches
    /// past its content, as on the page.
    private func rows(onSelectApp: ((String) -> Void)?) -> Hosted {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let section = DeviceAppsSection(
            apps: [UpdatePlanFixture.appRecord("example", displayName: "Example+"),
                   UpdatePlanFixture.appRecord("example-beta", displayName: "Example Beta")],
            readout: .ready([
                "example": Self.record(kind: .current, summary: "Matches the last delivery."),
                "example-beta": Self.outOfDate,
            ]),
            kind: "iPhone", artwork: ArtworkStore(runner: runner), onSelectApp: onSelectApp
        )
        return hosted(section.padding(.horizontal, Metrics.paneGutter), width: 520)
    }

    private static let outOfDate = record(
        app: "example-beta", kind: .stale, summary: "Changed since the last delivery.",
        reasons: ["example-tweak.deb added"]
    )

    /// The window's buttons, without its title bar's own.
    private func buttons(_ nodes: [AccessibilityTree.Node]) -> [AccessibilityTree.Node] {
        let titleBar: Set<String> = [kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole,
                                     kAXFullScreenButtonSubrole]
        return nodes.filter { $0.role == kAXButtonRole && !titleBar.contains($0.subrole ?? "") }
    }

    /// A point the accessibility tree gives (top-left based, on the primary
    /// screen), in `window`'s base coordinates, as `clickButton` aims.
    private func windowPoint(x: CGFloat, y: CGFloat, in window: NSWindow) -> NSPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return NSPoint(x: x - window.frame.minX, y: (primaryHeight - y) - window.frame.minY)
    }

    /// `Palette.hover` as AppKit draws it, in sRGB, over the window as the
    /// rows are: a square of it, hosted and drawn the way the rows are (as
    /// `OpenWithJITSheetTests` reads `Palette.bg`), since a drawn color
    /// isn't the palette's numbers.
    private func drawnHover() throws -> NSColor {
        let box = hosted(Palette.hover.frame(width: 40, height: 40), width: 40)
        settle(box)
        let content = try XCTUnwrap(box.window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        return try XCTUnwrap(picture.colorAt(x: 3, y: 3)?.usingColorSpace(.sRGB), "no pixel")
    }

    /// The share of the window's pixels drawn in `Palette.hover`, the
    /// highlight's fill, its opacity included: the content view's picture
    /// has no window background under it, so a half-opaque fill keeps its
    /// own color and an opaque one of the same color differs only there.
    /// Nothing else in these rows draws it.
    private func hoverShare(_ box: Hosted) throws -> Double {
        let content = try XCTUnwrap(box.window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        let fill = try drawnHover()
        var hits = 0
        for x in 0..<picture.pixelsWide {
            for y in 0..<picture.pixelsHigh {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if abs(color.redComponent - fill.redComponent) < 0.02,
                   abs(color.greenComponent - fill.greenComponent) < 0.02,
                   abs(color.blueComponent - fill.blueComponent) < 0.02,
                   abs(color.alphaComponent - fill.alphaComponent) < 0.02 {
                    hits += 1
                }
            }
        }
        return Double(hits) / Double(picture.pixelsWide * picture.pixelsHigh)
    }

    /// A click on a row opens that row's app, by its config key, and no
    /// other; a click on the row's empty right end, past its name and
    /// status, opens it too.
    func test_a_click_on_a_row_opens_that_app_and_no_other() throws {
        try AccessibilityTree.requireServed()
        final class Opened { var names: [String] = [] }
        let opened = Opened()
        let box = rows(onSelectApp: { opened.names.append($0) })
        settle(box)

        try clickButton(named: "Example Beta", in: box.window)
        XCTAssertEqual(opened.names, ["example-beta"], "the row's own app, by config key")
        try clickButton(named: "Example+", in: box.window)
        XCTAssertEqual(opened.names, ["example-beta", "example"])

        let nodes = try AccessibilityTree.nodes(in: box.window)
        let row = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Example+" })
        let found = AccessibilityTree.frame(of: row)
        let frame = try XCTUnwrap(found, "the row has no frame")
        click(at: windowPoint(x: frame.maxX - 12, y: frame.midY, in: box.window), in: box.window)
        XCTAssertEqual(opened.names, ["example-beta", "example", "example"], "the row's empty right end")
    }

    /// To VoiceOver each row is a button named for the app (its shown name),
    /// with its status as the value and the status's tooltip as its own.
    func test_each_row_is_a_button_named_for_its_app_with_its_status() throws {
        try AccessibilityTree.requireServed()
        let box = rows(onSelectApp: { _ in })
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let rowButtons = buttons(nodes)
        XCTAssertEqual(rowButtons.map(\.name), ["Example+", "Example Beta"])
        XCTAssertEqual(rowButtons.map { $0.value as? String }, ["Up to date", "Out of date"])
        XCTAssertEqual(rowButtons.map(\.help), ["Matches the last delivery.", Self.outOfDate.detail])
    }

    /// An up to date app with an update due on this device says when it
    /// was delivered, never Up to date, with the update as its tooltip, and
    /// draws no green dot; one with no update due here says Up to date, as
    /// before. Which apps have one comes from their plans, for this device
    /// only (`DeviceDetailView.updates`).
    func test_an_app_with_an_update_due_here_never_reads_up_to_date() throws {
        try AccessibilityTree.requireServed()
        typealias F = UpdatePlanFixture
        let plans = ["example": F.plan(F.app("example", to: "2.1.0")),
                     "example-beta": F.plan(F.app("example-beta", install: false))]
        let updates = DeviceDetailView.updates(plans, on: F.phone)
        XCTAssertEqual(Array(updates.keys), ["example"], "premise: an update due for Example+ alone")
        XCTAssertEqual(DeviceDetailView.updates(plans, on: F.pad), [:], "none on a device the app isn't on")
        let pushed = "2026-05-13T16:20:00+00:00"
        func current(_ app: String) -> DeliveryStateRecord {
            DeliveryStateRecord(app: app, kind: .current, summary: "Up to date with the last delivery.", reasons: [],
                                pushedAt: pushed)
        }
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let section = DeviceAppsSection(
            apps: [UpdatePlanFixture.appRecord("example", displayName: "Example+"),
                   UpdatePlanFixture.appRecord("example-beta", displayName: "Example Beta")],
            readout: .ready(["example": current("example"), "example-beta": current("example-beta")]),
            kind: "iPhone", artwork: ArtworkStore(runner: runner), onSelectApp: { _ in }, updates: updates
        )
        let box = hosted(section.padding(.horizontal, Metrics.paneGutter), width: 520)
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let rows = buttons(nodes)
        let delivered = AppStatusLine.delivered(at: DateHelpers.parseISO8601(pushed), now: Date())
        XCTAssertEqual(rows.map(\.name), ["Example+", "Example Beta"])
        XCTAssertEqual(rows.map { $0.value as? String }, [delivered, DeliveryKind.current.statusLabel],
                       "Example+ says when it was delivered; Example Beta, with no update, Up to date")
        XCTAssertEqual(rows.map(\.help), [updates["example"], "Up to date with the last delivery."],
                       "the update, in place of the CLI's Up to date")

        let green = try AppPageLayoutBTests.drawn(Palette.success)
        let content = try XCTUnwrap(box.window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        var greens = 0
        for x in 0..<picture.pixelsWide {
            for y in 0..<picture.pixelsHigh {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if AppPageLayoutBTests.same(color, green) { greens += 1 }
            }
        }
        XCTAssertEqual(greens, 0, "no green dot in the list")
    }

    /// On a device with no LiveContainer, a LiveContainer app's row says when
    /// it was delivered with the missing LiveContainer as its tooltip, and
    /// draws no green dot; a sideloaded app's row says Up to date.
    func test_a_livecontainer_app_row_where_livecontainer_is_gone_is_not_up_to_date() throws {
        try AccessibilityTree.requireServed()
        let pushed = "2026-05-13T16:20:00+00:00"
        func current(_ app: String) -> DeliveryStateRecord {
            DeliveryStateRecord(app: app, kind: .current, summary: "Up to date with the last delivery.", reasons: [],
                                pushedAt: pushed)
        }
        let sideloaded = UpdatePlanFixture.appRecord("example-beta", displayName: "Example Beta", delivery: "sideload")
        let lc = UpdatePlanFixture.appRecord("example", displayName: "Example+")
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let section = DeviceAppsSection(
            apps: [lc, sideloaded],
            readout: .ready(["example": current("example"), "example-beta": current("example-beta")]),
            kind: "iPad", artwork: ArtworkStore(runner: runner), onSelectApp: { _ in },
            liveContainerMissingOn: "iPad mini"
        )
        let box = hosted(section.padding(.horizontal, Metrics.paneGutter), width: 520)
        settle(box)
        let rows = buttons(try AccessibilityTree.nodes(in: box.window))
        let delivered = AppStatusLine.delivered(at: DateHelpers.parseISO8601(pushed), now: Date())
        XCTAssertEqual(rows.map(\.name), ["Example+", "Example Beta"])
        XCTAssertEqual(rows.map { $0.value as? String }, [delivered, DeliveryKind.current.statusLabel])
        XCTAssertEqual(rows.map(\.help), ["LiveContainer isn't on iPad mini", "Up to date with the last delivery."])
    }

    /// Without a way to open an app (the Apple TV's page), a row is no
    /// button, and says its status as it does on the page.
    func test_rows_that_open_nothing_are_no_buttons() throws {
        try AccessibilityTree.requireServed()
        let box = rows(onSelectApp: nil)
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertEqual(buttons(nodes).map(\.name), [])
        let shown = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains("Up to date") && shown.contains("Out of date"), "\(shown)")
    }

    /// The highlight: a row that opens its app draws `Palette.hover`
    /// behind it while the pointer is over it, and nothing otherwise; a
    /// row that opens nothing draws none even then. No tree read.
    func test_a_row_that_opens_its_app_is_highlighted_under_the_pointer() throws {
        func row(opens: Bool, hovering: Bool) -> DeviceAppDeliveryRow {
            var open: (() -> Void)?
            if opens { open = {} }
            return DeviceAppDeliveryRow(
                app: UpdatePlanFixture.appRecord("example", displayName: "Example+"),
                state: Self.record(kind: .current, summary: "Matches the last delivery."),
                status: "Up to date", help: "Matches the last delivery.", artwork: nil,
                onOpen: open, hovering: hovering
            )
        }
        let gutter = Metrics.paneGutter
        let hovered = try hoverShare(hosted(row(opens: true, hovering: true).padding(gutter), width: 520))
        let away = try hoverShare(hosted(row(opens: true, hovering: false).padding(gutter), width: 520))
        let inert = try hoverShare(hosted(row(opens: false, hovering: true).padding(gutter), width: 520))
        XCTAssertGreaterThan(hovered, 0.2, "under the pointer, the row's fill: \(hovered)")
        XCTAssertLessThan(away, 0.01, "away from the pointer, none: \(away)")
        XCTAssertLessThan(inert, 0.01, "a row that opens nothing, none: \(inert)")
        XCTAssertEqual(DeviceAppDeliveryRow.highlight(hovering: true), Palette.hover)
    }

    /// Graft's hover fill is `Palette.surface`, the card color, and shows
    /// against the window's background (`Palette.bg`) with less contrast than
    /// a selected row's fill (`Palette.accentSelect`, Add App's picked search
    /// result). A hover never reads as a selection. No tree read.
    func test_the_hover_fill_is_lighter_than_a_selected_row() throws {
        let hover = try XCTUnwrap(NSColor(Palette.hover).usingColorSpace(.sRGB))
        let selected = try XCTUnwrap(NSColor(Palette.accentSelect).usingColorSpace(.sRGB))
        let bg = try XCTUnwrap(NSColor(Palette.bg).usingColorSpace(.sRGB))
        XCTAssertEqual(hover, try XCTUnwrap(NSColor(Palette.surface).usingColorSpace(.sRGB)),
                       "the card color, opaque: a half-opaque one is too faint over the background")
        // WCAG relative luminance of `color` drawn over `bg`.
        func luminance(_ color: NSColor) -> CGFloat {
            func channel(_ c: CGFloat, _ under: CGFloat) -> CGFloat {
                let v = c * color.alphaComponent + under * (1 - color.alphaComponent)
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(color.redComponent, bg.redComponent)
                + 0.7152 * channel(color.greenComponent, bg.greenComponent)
                + 0.0722 * channel(color.blueComponent, bg.blueComponent)
        }
        func contrast(_ color: NSColor) -> CGFloat { (luminance(color) + 0.05) / (luminance(bg) + 0.05) }
        XCTAssertGreaterThan(contrast(hover), 1.0, "premise: the hover shows against the background")
        XCTAssertLessThan(contrast(hover), contrast(selected),
                          "the hover \(contrast(hover)):1 against the selected fill's \(contrast(selected)):1")
    }

    /// The pointer itself: with it over a row, the row is highlighted; with
    /// it off the rows, nothing is. A probe with its own hover handler, the
    /// pointer sent over it the same way first, says whether this run can
    /// put a pointer over a hosted window at all: when it can't, the test
    /// skips.
    func test_moving_the_pointer_over_a_row_highlights_it() throws {
        try AccessibilityTree.requireServed()
        func move(to point: NSPoint, in window: NSWindow) {
            window.acceptsMouseMovedEvents = true
            guard let event = NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ) else { return }
            window.sendEvent(event)
        }
        final class Hovered { var yes = false }
        let hovered = Hovered()
        let probe = hosted(
            Color.clear.frame(width: 120, height: 40).contentShape(Rectangle()).onHover { hovered.yes = $0 },
            width: 120
        )
        settle(probe)
        move(to: NSPoint(x: 60, y: 20), in: probe.window)
        settle(probe, seconds: 0.3)
        guard hovered.yes else {
            throw XCTSkip("a synthetic pointer move reaches no hover handler in this run")
        }
        takeDown(probe)

        let box = rows(onSelectApp: { _ in })
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let row = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Example+" })
        let found = AccessibilityTree.frame(of: row)
        let frame = try XCTUnwrap(found, "the row has no frame")
        let before = try hoverShare(box)
        XCTAssertLessThan(before, 0.01, "premise: nothing is highlighted: \(before)")

        move(to: windowPoint(x: frame.midX, y: frame.midY, in: box.window), in: box.window)
        settle(box, seconds: 0.3)
        let over = try hoverShare(box)
        XCTAssertGreaterThan(over, 0.05, "the row under the pointer: \(over)")
        move(to: NSPoint(x: 2, y: 2), in: box.window)
        settle(box, seconds: 0.3)
        let off = try hoverShare(box)
        XCTAssertLessThan(off, 0.01, "the pointer off the rows: \(off)")
    }
}

/// The device page names the device by its kind (hands-on of 2.3): an iPad's
/// page said "Your apps on this phone" and "Delivery state below is for this
/// phone alone." The kind is the model's, "iPad" or "iPhone", and "device"
/// when the model doesn't say.
@MainActor
final class DeviceKindWordingTests: XCTestCase {
    private static let udid = "00008030-0000000000000004"

    private static func device(model: String) throws -> DeviceRecord {
        let json = #"{"udid":"\#(udid)","name":"Example iPad","model":"\#(model)","ios_version":"17.0","connection_type":"USB","is_default":false}"#
        return try JSONDecoder().decode(DeviceRecord.self, from: Data(json.utf8))
    }

    func test_the_kind_is_the_models_or_device() throws {
        XCTAssertEqual(try Self.device(model: "iPad13,16").kindName, "iPad")
        XCTAssertEqual(try Self.device(model: "iPhone14,2").kindName, "iPhone")
        XCTAssertEqual(try Self.device(model: "iPod9,1").kindName, "iPod touch")
        XCTAssertEqual(try Self.device(model: "").kindName, "device")
        XCTAssertEqual(try Self.device(model: "Unknown1,1").kindName, "device")
    }

    /// The two lines a test can't catch on screen: a read still under way.
    func test_the_reading_lines_name_the_kind() {
        XCTAssertEqual(DeviceAppsSection.statusLine(of: "example", in: .pending, kind: "iPad"),
                       "Reading this iPad's delivery log…")
        XCTAssertEqual(InstalledAppsSection.emptyStateMessage(isLoading: true, kind: "iPad"),
                       "Listing the apps installed on this iPad…")
    }

    /// An iPad's page, rendered: every line that said "phone" says "iPad",
    /// and nothing on it says "phone".
    func test_an_ipads_page_says_ipad_not_phone() async throws {
        try AccessibilityTree.requireServed()
        let iPad = try Self.device(model: "iPad13,16")
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let deviceApps = DeviceAppsStore(runner: runner)
        let listing = #"{"type":"device-app","bundle_id":"com.example.app","name":"Example","version":"1.0","encrypted":true,"frontmost":false}\n"#
            + #"{"type":"device-apps-end","count":1,"encrypted":1}\n"#
        await deviceApps.load(udid: Self.udid, argsOverride: ["-c", "printf '\(listing)'"])
        XCTAssertEqual(deviceApps.apps[Self.udid]?.count, 1, "premise: the listing reached the store")
        let page = VStack(alignment: .leading) {
            DeviceAppsSection(apps: [UpdatePlanFixture.appRecord("example")], readout: .failed("database is locked"),
                              kind: iPad.kindName, artwork: ArtworkStore(runner: runner))
            DeviceDecryptSection(device: iPad, deviceApps: deviceApps, staged: [:], configuredByBundleId: [:],
                                 onAdd: { _ in })
            InstalledAppsSection(device: iPad, deviceApps: deviceApps)
        }
        let pane = hosted(page, width: 700)
        settle(pane)
        let sheet = hosted(SSHPasswordSheet(device: iPad, onSave: { _ in }), width: 420)
        settle(sheet)

        let words = try (AccessibilityTree.nodes(in: pane.window) + AccessibilityTree.nodes(in: sheet.window))
            .flatMap { [$0.name, $0.value as? String, $0.help].compactMap { $0 } }
            .joined(separator: "\n").lowercased()

        for line in [
            "each app's delivery status on this ipad",
            "couldn't read this ipad's delivery log.", "graft opens the app on the ipad",
            "launch example on the ipad",
            "graft uses this password to copy apps from example ipad over ssh",
        ] {
            XCTAssertTrue(words.contains(line), "\(line) isn't on the iPad's page")
        }
        XCTAssertFalse(words.replacingOccurrences(of: "iphone", with: "").contains("phone"),
                       "the iPad's page says phone:\n\(words)")
    }
}
