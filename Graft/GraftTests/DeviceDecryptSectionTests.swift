import SwiftUI
import XCTest
@testable import Graft

/// The decrypt card's own "Add as app" offer — Task 10 of the dump-to-app
/// plan, and the reason it exists: a row's Dump (`InstalledAppsSection`,
/// pinned by `InstalledAppsSectionTests`) needs a ~9s `--device-apps` listing
/// before there is a row to add from at all. This card's one-click button
/// needs no listing, so it is the route where "Add as app" would otherwise be
/// unreachable without ever pressing "List apps" — the card has to offer its
/// own Add rather than lean on a row that may not exist yet.
///
/// What is pinned below, as three separate propositions:
///
///  1. A dumped bundle id that is staged and not already configured offers
///     Add, and clicking it hands `onAdd` that row's own `StagedIPARecord`
///     — specifically *its* record, keyed by its own bundle id, not merely
///     the first thing sitting in the cache.
///  2. A dumped bundle id already claimed by a config key does not offer it.
///     Same map (`DeviceDetailView.configuredByBundleId`, shared with
///     `InstalledAppsSection.rowState`) and, as of this file's own guard
///     rewrite, the identical predicate too — see
///     `test_a_dumped_bundle_id_already_configured_does_not_offer_add`'s own
///     doc, and `DeviceDecryptSection.swift`'s own comment on the guard, for
///     how the two used to disagree on a shape neither can actually
///     construct.
///  3. A dumped bundle id the cache has not staged yet — reachable before
///     `staged.load()` following this dump has landed — does not offer it.
///
/// (2) and (3) are measured by height, not by clicking. A click-based
/// absence check would need to land *exactly* nowhere on the card to prove a
/// negative, which is the coordinate a small layout drift is likeliest to
/// get wrong in exactly the direction that makes the test lie — passing
/// because the click missed, not because the button was never drawn. Height
/// measures the property itself. It is also the safer technique on this
/// specific card, and not on the strength of a borrowed finding: this card's
/// `decryptOptions` carried a real AppKit `Picker` (2.4 removed it), and
/// `test_a_dumped_staged_unconfigured_bundle_id_offers_add_and_forwards_its_own_record`'s
/// own doc records a synthetic click sweep hanging for real against it —
/// menu tracking a synthetic `mouseUp` never reaches. `DeviceDetailAddWiringTests`
/// records an earlier, separate hang of its own against a full-pane render,
/// but that file is explicit that it never diagnosed a cause ("What it does
/// not prove is why") and its own guess at a mechanism — a real AppKit sheet
/// under synthetic events — is a *different* one than the Picker found here.
/// The two are cited as two data points that clicking a full render is
/// risky, not as one shared, diagnosed mechanism.
///
/// **What stays unpinned, and why no test here tries to close it:** the
/// literal closures `DeviceDetailView.body` builds for this card's `staged:`,
/// `configuredByBundleId:` and `onAdd:` — including that the frontmost route
/// deliberately hands `Prefill` a nil `installedVersion` — are not exercised
/// by anything below. `DeviceDecryptSection` has exactly one production
/// caller and no test file renders it embedded inside `DeviceDetailView`
/// while also driving a click into it; `DeviceDetailAddWiringTests` records
/// the same gap for the row route and the same reason (a full-pane click
/// sweep is the thing that hung). What closes it instead is reading
/// `DeviceDetailView.swift`'s `DeviceDecryptSection(...)` call site directly
/// against this file — the same discipline that file's own doc names.
@MainActor
final class DeviceDecryptSectionTests: XCTestCase {

    private static let udid = "00008030-0000000000000003"
    private static let bundleId = "com.a.one"

    private static func device() throws -> DeviceRecord {
        let json = #"{"udid":"\#(udid)","name":"Test iPhone","model":"iPhone14,2","ios_version":"17.0","connection_type":"USB","is_default":false}"#
        return try JSONDecoder().decode(DeviceRecord.self, from: Data(json.utf8))
    }

    /// A `DeviceAppsStore` carrying a real, completed frontmost dump of
    /// `bundleId` — the only way to populate `lastDecrypt`, which is
    /// `private(set)`. Same idiom `DeviceAppsStoreTests` and
    /// `DeviceDetailLayoutTests.deviceAppsStore` both use: a stubbed
    /// `/bin/sh -c "printf …"` standing in for the CLI, decoded by the real
    /// event decoder.
    private func dumpedStore() async throws -> DeviceAppsStore {
        let store = DeviceAppsStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        let end = #"{"type":"decrypt-end","bundle_id":"\#(Self.bundleId)","version":"1.0","path":"/c/f.ipa","binaries":3}"#
        _ = await store.decryptFrontmost(argsOverride: ["-c", "printf '\(end)\\n'"])
        XCTAssertEqual(
            store.lastDecrypt?.bundleId, Self.bundleId,
            "premise: the fixture dump never landed on the store, so every case below "
            + "would measure a card with no success line on it and prove nothing"
        )
        return store
    }

    // MARK: - Rendering harness
    //
    // `click(at:in:)` and `hosted(_:width:)` are shared from
    // ClickHarness.swift. This file used to carry its own fourth copy of
    // both, deliberately, on the reasoning that extracting one then would
    // have meant editing three other files this task was not asked to touch
    // — the predicted cost paid off exactly once, and not worth paying
    // again on the next file that needed it too.

    /// The card's own fitting height for a given cache/config pair, against
    /// an already-dumped store. `onAdd` is a no-op: every case that reaches
    /// this helper is about whether the row *exists*, and (1) below is what
    /// proves the row it draws is actually wired.
    private func cardHeight(
        deviceApps: DeviceAppsStore, staged: [String: StagedIPARecord],
        configured: [String: [String]]
    ) throws -> CGFloat {
        let section = DeviceDecryptSection(
            device: try Self.device(), deviceApps: deviceApps,
            staged: staged, configuredByBundleId: configured, onAdd: { _ in }
        )
        return hosted(section, width: 500).size.height
    }

    // MARK: - 1. Offered, and wired

    /// The one case that actually clicks. The sweep targets a small band
    /// near `y = 20` in `click`'s own coordinate space — which is *not* the
    /// card's visual bottom despite the small number.
    ///
    /// **`NSEvent.mouseEvent(location:)` is in the window's base coordinate
    /// system, which is unflipped (origin bottom-left) — `NSHostingView`'s
    /// own view coordinate space is flipped (origin top-left), and those are
    /// two different things.** This was measured, not assumed, after a first
    /// version of this test clicked a symmetric top/bottom probe (`y = 8` and
    /// `y = size.height - 8`) and missed both: walking the hosted `NSView`
    /// tree (the technique `DeviceDetailLayoutTests.worstOutOfBounds` uses)
    /// found this button's `_FocusRingView` at flipped-space frame
    /// `(12, 205, 99, 20)` in a 237pt-tall card — visually the lowest control
    /// on it, exactly as expected — which converts to window-base
    /// `y ∈ [12, 32]`, not `[205, 225]`. Clicking the *unconverted* flipped
    /// number is what a mutant introducing this exact bug would also produce:
    /// a click that lands nowhere and a test that reports "onAdd never
    /// fired" for the right button for the wrong reason.
    ///
    /// The same walk found `decryptOptions`' `Picker` — a real AppKit
    /// pop-up button, gone since 2.4 removed the backend picker — at
    /// window-base `y ∈ [119, 143]`, over 80pt from this band. That distance is why this test clicks a small, targeted region
    /// instead of the wide sweep tried first: that sweep hung for real,
    /// several minutes at near-zero CPU, landing on the Picker and opening a
    /// real menu-tracking session nothing here dismisses. Diagnosed with
    /// `sample` on the hung process — a cause `DeviceDetailAddWiringTests`'
    /// own earlier, separate hang against a full pane never established;
    /// that file says so itself ("What it does not prove is why"), and its
    /// own guess at a mechanism is a different one than this. The absence
    /// cases below route around the risk entirely rather than trying to aim
    /// more carefully around it.
    ///
    /// **A second, distinct hang was found the same way, while mutation-testing
    /// this test rather than while first writing it.** Deleting the whole `if
    /// let record = …` block (to confirm this test fails without a button to
    /// click) shrinks the card, which slides the success `Text` — the CLI's
    /// sentence just above the button, `.textSelection(.enabled)` — down into
    /// this sweep's band. A `sample` of the hung process during that run showed
    /// the real stack: `NSTextField.mouseDown:` on a `SelectionTextField`
    /// enters its own nested `NSTextView` tracking loop waiting on
    /// `nextEventMatchingMask:`, and the synthetic `mouseUp` this file's
    /// `click` sends next is queued *after* the still-blocked `mouseDown`
    /// call returns — which it never does. Any text carrying
    /// `.textSelection(.enabled)` is a click hazard by the same mechanism the
    /// Picker is, not only menus — worth knowing before widening this sweep or
    /// reusing the technique against another card that mixes clickable
    /// controls with selectable text. The mutation that found it is reverted;
    /// what stays is a band narrow enough (`y ∈ [10, 34]`, the button's own
    /// `[12, 32]` plus 2pt) to clear both hazards **against the shipping
    /// layout**. That qualifier is load-bearing, not throat-clearing: it is
    /// specifically the button's *absence* that slides the success text into
    /// this band, so anyone who deletes the button outright to re-check this
    /// test (the same mutation described above) should expect this run to
    /// hang rather than fail red — not a regression in the test, but the
    /// second hazard recurring exactly as diagnosed.
    func test_a_dumped_staged_unconfigured_bundle_id_offers_add_and_forwards_its_own_record() async throws {
        let record = try stagedIPARecord(
            bundleId: Self.bundleId, displayName: "ExamplePlayer", filename: "com.a.one_1.0.ipa"
        )
        let store = try await dumpedStore()
        var captured: StagedIPARecord?
        let section = DeviceDecryptSection(
            device: try Self.device(), deviceApps: store,
            staged: [Self.bundleId: record], configuredByBundleId: [:],
            onAdd: { captured = $0 }
        )
        let box = hosted(section, width: 500)

        for y in stride(from: CGFloat(10), through: 34, by: 4) {
            for x in stride(from: CGFloat(14), through: 105, by: 10) {
                click(at: NSPoint(x: x, y: y), in: box.window)
            }
        }

        let result = try XCTUnwrap(
            captured,
            "the click never reached onAdd — either the button did not render, or it "
            + "no longer sits in the window-base y ∈ [12, 32] band this sweep covers"
        )
        XCTAssertEqual(
            result.filename, record.filename,
            "the record this card's own dump just staged, not some other bundle id's"
        )
    }

    // MARK: - 2. Already configured: not offered a second time

    /// The minimum height difference a suppressed case must show against a
    /// shown one — the button's own row, not a rounding artifact.
    ///
    /// The measured delta between a card with the button and one without is
    /// 30pt (its own ~20pt plus the outer `VStack`'s 10pt spacing).
    /// `XCTAssertLessThan` alone accepts a 0.5pt gap just as happily as a
    /// real one, which is a floor a near-no-op mutation could slip under —
    /// this pins the *size* of what disappears, not merely that something,
    /// anything, got shorter.
    private static let suppressedRowMinimumDelta: CGFloat = 20

    /// The guard that stops an app already added from being offered again.
    /// Shares `DeviceDetailView`'s `configuredByBundleId` map with
    /// `InstalledAppsSection.rowState`, and now the same predicate too:
    /// `rowState` requires `names.first` to succeed, so a config key present
    /// with an empty name list reads as *not* configured, and this card's
    /// guard — `(configuredByBundleId[last.bundleId] ?? []).isEmpty` —
    /// reads that same shape the same way. See `DeviceDecryptSection.swift`'s
    /// own comment on the guard for why an earlier `== nil` spelling did not,
    /// and only agreed with `rowState` because `Dictionary(grouping:by:)`
    /// cannot actually build a present-but-empty array.
    func test_a_dumped_bundle_id_already_configured_does_not_offer_add() async throws {
        let store = try await dumpedStore()
        let record = try stagedIPARecord(bundleId: Self.bundleId)

        let shown = try cardHeight(deviceApps: store, staged: [Self.bundleId: record], configured: [:])
        let suppressed = try cardHeight(
            deviceApps: store, staged: [Self.bundleId: record],
            configured: [Self.bundleId: ["some_existing_app"]]
        )

        XCTAssertLessThan(
            suppressed, shown,
            "a bundle id a config key already claims must draw a shorter card than one "
            + "offering Add — a stray Add here would let the same dump be added twice"
        )
        XCTAssertGreaterThanOrEqual(
            shown - suppressed, Self.suppressedRowMinimumDelta,
            "the gap (\(shown - suppressed)pt) is too small to be the button's own row "
            + "disappearing — expected roughly 30pt, not a rounding difference"
        )
    }

    /// The shape `Dictionary(grouping:by:)` can never actually build for a
    /// present key, and so the one the two guards used to disagree about
    /// silently: a config key present with *no* names at all. This pins the
    /// guard's current shape against it directly rather than trusting that
    /// invariant to keep the two aligned forever — a present-but-empty array
    /// must read exactly like an absent key, matching
    /// `InstalledAppsSection.rowState`'s own `names.first` test, not like a
    /// real claim on the bundle id.
    func test_a_present_but_empty_configured_entry_still_offers_add() async throws {
        let store = try await dumpedStore()
        let record = try stagedIPARecord(bundleId: Self.bundleId)

        let shown = try cardHeight(deviceApps: store, staged: [Self.bundleId: record], configured: [:])
        let withEmptyEntry = try cardHeight(
            deviceApps: store, staged: [Self.bundleId: record], configured: [Self.bundleId: []]
        )

        XCTAssertEqual(
            withEmptyEntry, shown,
            "a config key present with an empty name list must not suppress Add — "
            + "it must read exactly like no entry at all"
        )
    }

    // MARK: - 3. Not yet staged: not offered before there is anything to add

    /// Reachable in practice for a moment after a fresh dump: `DeviceDetailView`
    /// reloads `staged.load()` on `deviceApps.isDumping`'s true→false edge, but
    /// that reload is asynchronous and this card can redraw before it lands —
    /// `deviceApps.lastDecrypt` updates the instant the dump's own `await`
    /// returns, ahead of the separate `Task` the reload runs in.
    ///
    /// The suppressed case stages *a different bundle id*, not an empty
    /// dictionary — `["com.other.app": otherRecord]`, not `[:]`. That is not
    /// cosmetic: an empty cache is what `staged: [:]` used to fixture here,
    /// and against it, `staged[last.bundleId]` and a mutant reading
    /// `staged.values.first` are indistinguishable — both find nothing, so
    /// both suppress the button, and the test passed whether the production
    /// code read the right key or no key at all. Confirmed by actually
    /// making that change and rerunning the file: with the lookup widened to
    /// `.values.first`, this test failed on both assertions as expected.
    /// (1) did **not** fail alongside it, which is worth recording rather
    /// than glossing over — its own `staged` dictionary also holds exactly
    /// one entry, so `.values.first` is indistinguishable from the correct
    /// lookup there too, for the identical reason this test's old `[:]`
    /// fixture was. Catching this mutation is this test's job alone, not a
    /// side effect (1) happens to share. Reverted after confirming. A cache
    /// holding some *other* app's record while this bundle id has none is
    /// also the more realistic shape: `StagedIPAStore` is host-wide, so a
    /// cache with entries for other apps but not yet this one is the
    /// ordinary state moments after a fresh dump, not an edge case invented
    /// for the test.
    func test_a_dumped_bundle_id_missing_from_the_cache_does_not_offer_add() async throws {
        let store = try await dumpedStore()
        let record = try stagedIPARecord(bundleId: Self.bundleId)
        let otherRecord = try stagedIPARecord(
            bundleId: "com.other.app", displayName: "Other App", filename: "com.other.app_1.0.ipa"
        )

        let shown = try cardHeight(deviceApps: store, staged: [Self.bundleId: record], configured: [:])
        let suppressed = try cardHeight(
            deviceApps: store, staged: ["com.other.app": otherRecord], configured: [:]
        )

        XCTAssertLessThan(
            suppressed, shown,
            "a bundle id the cache has not staged yet must draw a shorter card than one "
            + "offering Add for a record it does not have"
        )
        XCTAssertGreaterThanOrEqual(
            shown - suppressed, Self.suppressedRowMinimumDelta,
            "the gap (\(shown - suppressed)pt) is too small to be the button's own row "
            + "disappearing — expected roughly 30pt, not a rounding difference"
        )
    }

    // MARK: - The transcript

    /// The transcript opens on its newest line. The first batch of a dump is
    /// what puts the transcript on screen, so its tail-following `onChange`
    /// never saw that batch change anything, and the panel opened scrolled to
    /// the top of a dump that had already moved on.
    ///
    /// In production order: an empty log first, which draws nothing, then a
    /// batch longer than the panel's 140pt.
    func test_the_transcript_opens_scrolled_to_its_last_line() throws {
        let log = DumpLog()
        let box = hosted(DumpTranscriptView(log: log).frame(width: 420, height: 200, alignment: .top),
                         size: NSSize(width: 420, height: 200))
        settle(box, seconds: 0.2)

        for i in 1...60 { log.append(line: "line \(i) of a dump") }
        log.flush()
        settle(box, seconds: 0.5)

        func scrollViews(under view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews(under:))
        }
        let root = try XCTUnwrap(box.window.contentView)
        let scroll = try XCTUnwrap(scrollViews(under: root).first, "premise: the batch drew the transcript")
        let document = try XCTUnwrap(scroll.documentView)
        let visible = scroll.contentView.documentVisibleRect
        XCTAssertGreaterThan(document.frame.height, visible.height + 100,
                             "premise: sixty lines are taller than the panel")
        // Within the list's own 6pt padding of the end: the last line's
        // bottom is at the panel's bottom.
        XCTAssertEqual(visible.maxY, document.frame.height, accuracy: 8,
                       "the transcript opened at \(visible.minY) of \(document.frame.height), not at its last line")
    }

    // MARK: - Spec §7.8: the Dump card

    private typealias Row = (key: String, ok: Bool, fix: String?, reason: String?)

    /// A `decrypt-check` line, as the CLI writes it.
    private static func json(canDump: Bool = true, front: String? = "Forum", summary: String? = "Ready",
                             checks: [Row]) -> String {
        func quoted(_ text: String?) -> String { text.map { "\"" + $0 + "\"" } ?? "null" }
        let rows = checks.map { c in
            #"{"key":"\#(c.key)","label":"\#(c.key) row","ok":\#(c.ok),"detail":"detail of \#(c.key)","fix":\#(quoted(c.fix)),"blocking":true,"reason":\#(quoted(c.reason))}"#
        }.joined(separator: ",")
        return #"{"type":"decrypt-check","device":"\#(udid)","ready":true,"can_dump_from_list":\#(canDump),"frontmost_name":\#(quoted(front)),"checks":[\#(rows)],"backends":[],"summary":\#(quoted(summary))}"#
    }

    private static func record(canDump: Bool = true, front: String? = "Forum", summary: String? = "Ready",
                               checks: [Row]) throws -> DecryptCheckRecord {
        let line = json(canDump: canDump, front: front, summary: summary, checks: checks)
        return try JSONDecoder().decode(DecryptCheckRecord.self, from: Data(line.utf8))
    }

    /// The card on screen, its store answering `--decrypt-check` with `line`.
    private func hostedCard(_ line: String) async throws -> (Hosted, DeviceAppsStore) {
        let cli = try ScriptCLI("printf '%s\\n' '\(line)'", test: self)
        let store = DeviceAppsStore(runner: cli.runner)
        let section = DeviceDecryptSection(device: try Self.device(), deviceApps: store, staged: [:],
                                           configuredByBundleId: [:], onAdd: { _ in })
        let box = hosted(section, width: 560)
        await eventually({ store.readiness[Self.udid] != nil }, timeout: 10, "the readiness answer landed")
        settle(box, seconds: 0.5)
        return (box, store)
    }

    func test_the_cards_words() {
        XCTAssertEqual(DeviceDecryptSection.title, "Dump an app")
        XCTAssertEqual(DeviceDecryptSection.dumpLabel(appName: "Forum"), "Dump Forum")
        XCTAssertEqual(DeviceDecryptSection.dumpLabel(appName: "Other Example"), "Dump Other Example",
                       "the app on screen, never a fixed name")
        XCTAssertEqual(DeviceDecryptSection.dumpLabel(appName: nil), "Dump the app on screen")
        XCTAssertEqual(DeviceDecryptSection.titleHelp(kind: "iPhone"),
                       "Graft opens the app on the iPhone, dumps it, and checks that the dump is decrypted.")
        XCTAssertEqual(DeviceDecryptSection.checkAgainLabel, "Check again")
        XCTAssertEqual(DeviceDecryptSection.dumpingLabel, "Dumping…")
        XCTAssertEqual(DeviceDecryptSection.unavailableLine,
                       "On-device dumping needs a jailbroken device with frida-server. Without one, use Get "
                       + "latest from App Store on an app.")
        XCTAssertEqual(DeviceDecryptSection.unavailableLineWithoutAppStore,
                       "On-device dumping needs a jailbroken device with frida-server.")
        XCTAssertEqual(DeviceDecryptSection.keepExtensionsLabel, "Keep every extension (fail instead of dropping)")
        XCTAssertEqual(DeviceDecryptSection.verboseLabel, "Verbose")
    }

    func test_every_check_passing_folds_into_one_line_with_the_app_on_screen() throws {
        let pass = try Self.record(checks: [("ssh", true, nil, nil), ("frida", true, nil, nil),
                                            ("foreground", true, nil, nil)])
        XCTAssertTrue(DeviceDecryptSection.foldsChecks(pass))
        XCTAssertEqual(DeviceDecryptSection.statusLine(pass), "Ready · Forum is in the foreground")
        let other = try Self.record(front: "Other Example", checks: [("ssh", true, nil, nil)])
        XCTAssertEqual(DeviceDecryptSection.statusLine(other), "Ready · Other Example is in the foreground")
        // A caveat from the CLI stays, ahead of the app.
        let caveat = try Self.record(summary: "Ready to try with bagbak — untested against frida-server 17",
                                     checks: [("ssh", true, nil, nil)])
        XCTAssertEqual(DeviceDecryptSection.statusLine(caveat),
                       "Ready to try with bagbak — untested against frida-server 17 · Forum is in the foreground")
    }

    func test_a_failing_check_keeps_the_checks_inline_and_the_cli_s_own_line() throws {
        let fail = try Self.record(checks: [("ssh", true, nil, nil), ("foreground", false, "open an app", nil)])
        XCTAssertFalse(DeviceDecryptSection.foldsChecks(fail))
        XCTAssertEqual(DeviceDecryptSection.statusLine(fail), "Ready")
        XCTAssertFalse(DeviceDecryptSection.foldsChecks(try Self.record(checks: [])), "nothing to fold")
        // Nothing can dump: not "Ready · …", whatever the checks say.
        let none = try Self.record(canDump: false, summary: "No dump tool can run here",
                                   checks: [("ssh", true, nil, nil)])
        XCTAssertEqual(DeviceDecryptSection.statusLine(none), "No dump tool can run here")
        // No app name from an older CLI: the line alone.
        XCTAssertEqual(DeviceDecryptSection.statusLine(
            try Self.record(front: nil, checks: [("ssh", true, nil, nil)])), "Ready")
    }

    /// On screen, every check passing: the checks sit behind Details and
    /// the status line says so; the button names the app on screen; the two
    /// options are in the menu, not beside the button; Set root password…
    /// is not in the header while SSH passes.
    func test_a_passing_card_shows_the_status_line_and_details_without_rows() async throws {
        try AccessibilityTree.requireServed()
        let (box, store) = try await hostedCard(Self.json(checks: [
            ("ssh", true, nil, nil), ("frida", true, nil, nil), ("foreground", true, nil, nil)]))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains("Dump an app"), "\(texts)")
        XCTAssertTrue(texts.contains("Ready · Forum is in the foreground"), "\(texts)")
        XCTAssertFalse(texts.contains { $0.hasPrefix("ssh row:") || $0.hasPrefix("frida row:") }, "no check rows: \(texts)")
        let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(buttons.contains("Dump Forum"), "\(buttons)")
        XCTAssertTrue(nodes.contains { $0.name == DeviceDecryptSection.detailsLabel }, "Details: \(nodes.map(\.name))")
        XCTAssertFalse(nodes.contains { $0.role == kAXCheckBoxRole
            && [DeviceDecryptSection.keepExtensionsLabel, DeviceDecryptSection.verboseLabel].contains($0.name) },
                       "the options are in the menu, not on the card")
        XCTAssertTrue(buttons.contains(DeviceDecryptSection.checkAgainLabel), "\(buttons)")
        XCTAssertFalse(buttons.contains("Set root password…"), "SSH passes: it's in Details: \(buttons)")
        withExtendedLifetime(store) {}
    }

    func test_a_failing_ssh_check_is_inline_and_puts_the_password_in_the_header() async throws {
        try AccessibilityTree.requireServed()
        let (box, store) = try await hostedCard(Self.json(canDump: false, summary: "SSH refused", checks: [
            ("ssh", false, "set the password", "login_rejected"), ("frida", true, nil, nil)]))
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains("ssh row: detail of ssh"), "the failing row is inline: \(texts)")
        XCTAssertTrue(texts.contains("set the password"), "\(texts)")
        let buttons = try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(buttons.contains("Set root password…"), "\(buttons)")
        withExtendedLifetime(store) {}
    }
}
