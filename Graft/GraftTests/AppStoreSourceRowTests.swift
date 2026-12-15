import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// The IPA section's App Store line, as text.
///
/// Four answers the line has to keep apart: an update to get, nothing to get,
/// nothing cached yet, and "couldn't tell" — the last one being the case that
/// must never render as "up to date".
final class AppStoreSourceRowTests: XCTestCase {
    private func record(
        store: String?, cached: String?, update: Bool, error: String? = nil
    ) -> AppStoreVersionRecord {
        AppStoreVersionRecord(
            app: "example", bundleId: "com.example.app",
            storeVersion: store, cachedVersion: cached,
            updateAvailable: update, error: error
        )
    }

    /// B5: the row says why Get waits before the App Store is set up, with
    /// Open App Store settings; without Apple silicon its own line says why
    /// in its place.
    func test_before_setup_the_row_says_where_to_set_it_up() {
        XCTAssertEqual(AppStoreSourceRow.setUpLine(AppStoreStore.setUpFirst, unavailable: nil),
                       AppStoreStore.setUpFirst)
        XCTAssertNil(AppStoreSourceRow.setUpLine(nil, unavailable: nil))
        XCTAssertNil(AppStoreSourceRow.setUpLine(AppStoreStore.setUpFirst, unavailable: MacSupport.needsAppleSilicon))
        XCTAssertEqual(AppStoreStore.setUpFirst, "Set up the App Store in Settings › App Store first.")
    }

    /// The row's button before the App Store is set up names where it goes,
    /// whole beside the line, and opens Settings there.
    @MainActor
    func test_before_setup_the_row_offers_open_app_store_settings() throws {
        try AccessibilityTree.requireServed()
        final class Opened { var count = 0 }
        let opened = Opened()
        let row = AppStoreSourceRow(version: nil, isGetting: false, stage: nil, isBlocked: false,
                                    onGet: {}, onStop: {}, setUpReason: AppStoreStore.setUpFirst,
                                    onOpenSettings: { opened.count += 1 })
        let box = hosted(row, width: 520)
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let button = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Open App Store settings" },
                                   "\(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
        let shown = try XCTUnwrap(AccessibilityTree.frame(of: button), "no frame")
        let words = ("Open App Store settings" as NSString)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]).width
        XCTAssertGreaterThan(shown.width, words, "the label is cut: the button is \(shown.width) pt, its words \(words)")
        try clickButton(named: "Open App Store settings", in: box.window)
        XCTAssertEqual(opened.count, 1)
    }

    func test_not_asked_yet() {
        XCTAssertEqual(AppStoreSourceRow.storePart(nil), "App Store: checking…")
    }

    func test_an_update() {
        XCTAssertEqual(AppStoreSourceRow.storePart(record(store: "21.46.3", cached: "21.40.0", update: true)),
                       "App Store: 21.46.3 available")
    }

    func test_up_to_date() {
        XCTAssertEqual(AppStoreSourceRow.storePart(record(store: "21.46.3", cached: "21.46.3", update: false)),
                       "App Store: up to date")
    }

    func test_nothing_cached() {
        XCTAssertEqual(AppStoreSourceRow.storePart(record(store: "21.46.3", cached: nil, update: true)),
                       "App Store: 21.46.3 available")
    }

    func test_couldnt_tell_is_not_up_to_date() {
        let failed = record(store: nil, cached: "21.40.0", update: false, error: "offline")
        XCTAssertEqual(AppStoreSourceRow.storePart(failed), "App Store: couldn't check")
        XCTAssertEqual(AppStoreSourceRow.storeDetail(failed), "Couldn't check the App Store: offline",
                       "the reason, in the line's tooltip")
    }

    /// The 2.6 hands-on's P1: a manual app whose bundle id no store has read
    /// "Couldn't check the App Store: no app found …", like a failure. The
    /// check says which it is (`not_in_store`), and the line says so.
    func test_an_app_the_app_store_has_not_got_is_not_on_it() throws {
        let line = #"{"type":"appstore-version","app":"example","bundle_id":"com.example.app","store_version":null,"cached_version":"1.0","update_available":false,"held_version":null,"held_version_id":null,"held_build":null,"setup_missing":null,"error":"no app found for bundle id com.example.app in the US App Store","not_in_store":true}"#
        guard case var .appStoreVersion(record) = try BuildEvent.decode(line: line) else {
            return XCTFail("not decoded: \(line)")
        }
        XCTAssertEqual(record.notInStore, true)

        XCTAssertEqual(AppStoreSourceRow.storePart(record), "Not on the App Store")
        XCTAssertNil(AppStoreSourceRow.storeDetail(record), "nothing failed")
        record.heldVersion = "1.0"
        XCTAssertEqual(AppStoreSourceRow.storePart(record), "Not on the App Store")
        XCTAssertEqual(AppStoreSourceRow.heldChip(record), "Held at 1.0")
    }

    /// Any other failure, and an older CLI's event without the field, still
    /// says the check failed, in its own words.
    func test_a_check_that_failed_is_still_said_as_one() {
        var failed = record(store: nil, cached: "1.0", update: false, error: "offline")
        failed.notInStore = false
        XCTAssertEqual(AppStoreSourceRow.storeDetail(failed), "Couldn't check the App Store: offline")
        let older = record(store: nil, cached: "1.0", update: false, error: "no app found for x in the US App Store")
        XCTAssertNil(older.notInStore)
        XCTAssertEqual(AppStoreSourceRow.storeDetail(older),
                       "Couldn't check the App Store: no app found for x in the US App Store")
    }

    func test_the_stage_labels() {
        XCTAssertEqual(AppStoreStage.download.label, "Downloading…")
        XCTAssertEqual(AppStoreStage.decrypt.label, "Decrypting…")
        XCTAssertEqual(AppStoreStage.stage.label, "Staging…")
        XCTAssertEqual(AppStoreStage.other("verify").label, "Working…")
    }

    func test_while_getting_before_the_first_stage_it_says_starting() {
        XCTAssertEqual(AppStoreSourceRow.progressLabel(nil), "Starting…")
        XCTAssertEqual(AppStoreSourceRow.progressLabel(.decrypt), "Decrypting…")
    }

    func test_the_rows_button_follows_the_licence() {
        XCTAssertEqual(AppStoreSourceRow.primaryAction(license: nil), .getLatest)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(
            license: .init(price: 0, formattedPrice: "Free", trackId: 1)), .claimFree)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(
            license: .init(price: 2.99, formattedPrice: "$2.99", trackId: 1)), .openInStore)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(
            license: .init(price: nil, formattedPrice: nil, trackId: nil)), .openInStore)
    }

    /// Get Again only where the line says up to date with the very version
    /// Get latest would fetch. "Couldn't tell" is never "again".
    func test_get_again_is_offered_only_for_the_version_already_staged() {
        let same = record(store: "21.46.3", cached: "21.46.3", update: false)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(license: nil, version: same), .getAgain)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(
            license: nil, version: record(store: "21.46.3", cached: "21.40.0", update: true)), .getLatest)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(
            license: nil, version: record(store: "21.46.3", cached: nil, update: true)), .getLatest)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(
            license: nil, version: record(store: "21.40.0", cached: "21.46.3", update: false)),
            .getLatest, "a newer copy staged: the get fetches another version, not this one again")
        XCTAssertEqual(AppStoreSourceRow.primaryAction(
            license: nil, version: record(store: nil, cached: "21.46.3", update: false, error: "offline")),
            .getLatest)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(license: nil, version: nil), .getLatest)

        // A license refusal still decides.
        XCTAssertEqual(AppStoreSourceRow.primaryAction(
            license: .init(price: 0, formattedPrice: "Free", trackId: 1), version: same), .claimFree)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(
            license: .init(price: 2.99, formattedPrice: "$2.99", trackId: 1), version: same), .openInStore)
    }

    // MARK: Get (free) asks first (fix-check #11), naming whom a fresh read found (get-4)

    /// What the confirmation's own Get (free) was given, in place of the claim.
    @MainActor
    private final class Claims {
        var given: [AppStoreStore.ClaimConfirmation] = []
    }

    /// The row as `AppDetailView` wires it, over a store whose stand-in CLI
    /// says `someone@example.invalid` is signed in and refuses the get for
    /// want of a license, at price 0. The claim itself is only recorded.
    @MainActor
    private struct Wired: View {
        @ObservedObject var store: AppStoreStore
        let claims: Claims

        var body: some View {
            AppStoreSourceRow(
                version: nil, isGetting: false, stage: nil, isBlocked: false,
                onGet: {}, onStop: {},
                license: store.licenseNeeded["example"],
                isClaiming: store.isClaiming("example"),
                isCheckingClaim: store.checkingClaim.contains("example"),
                claimConfirmation: store.claimConfirmations["example"],
                onCheckClaim: { Task { await store.checkBeforeClaim(app: "example") } },
                onClaim: { confirmation in
                    claims.given.append(confirmation)
                    store.cancelClaim(app: "example")
                },
                onCancelClaim: { store.cancelClaim(app: "example") },
                appName: "Example"
            )
        }
    }

    @MainActor
    private func offeredStore() async throws -> AppStoreStore {
        let dir = FileManager.default.temporaryDirectory.appending(path: "row_claim_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "graft.sh")
        try """
        #!/bin/sh
        case "$*" in
          *--appstore-status*)
            printf '%s\\n' '{"type":"appstore-status","ipatool":{"path":"/i","present":true,"version":"2.8.0","signed_in":true,"warning":null,"email":"someone@example.invalid","legacy_signin":false,"source":"bundled"},"unfairplay":{"path":"/u","present":true,"version":"v0.4.0","enrolled":true,"model_dir":"/m"},"setup_commands":[]}' ;;
          *--appstore-get*)
            printf '%s\\n' '{"type":"appstore-refused","app":"example","reason":"needs-license","price":0,"formatted_price":"Free","track_id":100000001}'
            exit 20 ;;
        esac
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        let store = AppStoreStore(runner: CLIRunner(executable: file), shell: NoAdminShell())
        store.startGet(app: "example")
        await eventually { !store.isBusy("example") }
        XCTAssertEqual(store.licenseNeeded["example"]?.offersClaim, true, "premise: Get (free) is on offer")
        XCTAssertNil(store.status, "premise: no status read yet, so nothing cached names anyone")
        return store
    }

    /// The confirmation `.alert` puts over the window, once it is there.
    @MainActor
    private func confirmation(over window: NSWindow) -> NSWindow? {
        let deadline = Date().addingTimeInterval(3)
        while window.attachedSheet == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return window.attachedSheet
    }

    @MainActor
    private func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    @MainActor
    private func button(_ title: String, in sheet: NSWindow) -> NSButton? {
        views(in: sheet.contentView).compactMap { $0 as? NSButton }.first { $0.title == title }
    }

    @MainActor
    private func waitUntilGone(_ sheet: NSWindow, from window: NSWindow) {
        let deadline = Date().addingTimeInterval(3)
        while window.attachedSheet === sheet, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// One click on Get (free) is a permanent entry in an Apple ID's purchase
    /// history, so the click only asks. It reads status first, and the
    /// question names the Apple ID that read found (whole-diff review,
    /// get-4). Nothing claims until the alert's own Get (free) is pressed, and
    /// Cancel claims nothing. Clicked through the window's own event pipeline,
    /// as a user's click would be.
    @MainActor
    func test_get_free_reads_status_then_asks_naming_that_apple_id_and_claims_only_once_confirmed() async throws {
        try AccessibilityTree.requireServed()
        let store = try await offeredStore()
        let claims = Claims()
        let box = hosted(Wired(store: store, claims: claims), width: 560)
        settle(box)

        try clickButton(named: "Get (free)", in: box.window)
        // The read runs on the main actor, which the run loop pumping below
        // doesn't give a turn to: wait for it here.
        await eventually { store.claimConfirmations["example"] != nil }
        let asked = confirmation(over: box.window)
        XCTAssertEqual(claims.given, [], "one click only asks")
        let sheet = try XCTUnwrap(asked, "Get (free) shows the confirmation")
        let texts = views(in: sheet.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
        let words = AppStoreStore.claimConfirmation(app: "Example", email: "someone@example.invalid")
        XCTAssertTrue(texts.contains(words.title), "\(texts)")
        XCTAssertTrue(texts.contains(words.message), "the Apple ID the read found: \(texts)")
        XCTAssertEqual(store.status?.ipatool.email, "someone@example.invalid", "status was read")

        try XCTUnwrap(button("Cancel", in: sheet)).performClick(nil)
        waitUntilGone(sheet, from: box.window)
        settle(box)
        XCTAssertEqual(claims.given, [], "Cancel claims nothing")
        XCTAssertNil(box.window.attachedSheet)
        XCTAssertNil(store.claimConfirmations["example"])

        try clickButton(named: "Get (free)", in: box.window)
        await eventually { store.claimConfirmations["example"] != nil }
        let again = try XCTUnwrap(confirmation(over: box.window), "asked again")
        XCTAssertEqual(claims.given, [])
        try XCTUnwrap(button("Get (free)", in: again), "the alert's own Get (free)").performClick(nil)
        waitUntilGone(again, from: box.window)
        settle(box)
        XCTAssertEqual(claims.given, [.init(email: "someone@example.invalid")],
                       "confirmed: the claim runs, once, for the Apple ID it named")
    }

    // MARK: Get again asks first

    @MainActor
    private final class Asking: ObservableObject {
        @Published var on = false
    }

    /// ⋯ as the IPA line has it, its gets wired to a store over a stand-in
    /// `graft` that logs each run, and Get again's question bound to a value
    /// the test can read and raise.
    @MainActor
    private struct MoreHarness: View {
        @ObservedObject var asking: Asking
        @ObservedObject var store: AppStoreStore
        var body: some View {
            AppStoreMoreMenu(
                items: [.olderVersions, .getAgain, .checkAppStore], appName: "Example", storeVersion: "21.46.3",
                onGetLatest: { _ = store.startGet(app: "example") },
                onGetAgain: { _ = store.startGet(app: "example", again: true) },
                confirmingGetAgain: $asking.on
            )
        }
    }

    /// Get again's menu item asks; it doesn't get.
    func test_get_again_in_more_asks_rather_than_gets() {
        let upToDate = record(store: "21.46.3", cached: "21.46.3", update: false)
        XCTAssertEqual(AppStoreSourceRow.primaryAction(license: nil, version: upToDate), .getAgain)
        XCTAssertTrue(AppStoreSourceRow.moreItems(license: nil, version: upToDate, downloaded: true, updateLine: false)
            .contains(.getAgain))
        XCTAssertEqual(AppStoreSourceRow.getAgainButton, "Get again")
    }

    @MainActor
    private func allViews(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { allViews(in: $0) }
    }

    /// Choose `title` in the window's one SwiftUI `Menu`, as a click does:
    /// SwiftUI fills the menu's `NSMenu` as it opens, so this asks for the
    /// same fill, then performs the item, which runs the item's own Button
    /// (`BuildsViewTests.choose`).
    @MainActor
    private func choose(_ title: String, in window: NSWindow) throws {
        let popups = allViews(in: window.contentView).compactMap { $0 as? NSPopUpButton }
        XCTAssertEqual(popups.count, 1, "one menu in the window")
        let popup = try XCTUnwrap(popups.first, "no menu in the window")
        let menu = try XCTUnwrap(popup.menu)
        let fill = NSSelectorFromString("popUpButtonCell:willShowMenu:")
        let coordinator = try XCTUnwrap(menu.delegate as AnyObject?, "the menu has no SwiftUI coordinator")
        guard coordinator.responds(to: fill) else {
            return XCTFail("SwiftUI doesn't fill a Menu through \(fill): this test needs another way in")
        }
        _ = coordinator.perform(fill, with: popup.cell, with: menu)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title }, "no \(title) in \(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
    }

    /// Get again downloads the whole app again, which is what the owner's
    /// hotspot paid for once already, so it asks first (D§6.1 item 4).
    /// Choosing it in ⋯ puts the question up and runs nothing; Cancel runs
    /// nothing; only the alert's own Get again runs the get, once.
    @MainActor
    func test_get_again_asks_first_and_gets_again_only_once_confirmed() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI("exit 0", test: self)
        let store = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        func gets() -> [String] { cli.argv().filter { $0.contains(CLIContract.Flag.appstoreGet) } }
        let asking = Asking()
        let box = hosted(MoreHarness(asking: asking, store: store), width: 560)
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertNotNil(nodes.first { $0.name == AppStoreMoreMenu.name },
                        "⋯ is named for VoiceOver")

        try choose(AppStoreSourceRow.getAgainButton, in: box.window)
        XCTAssertFalse(store.isGetting("example"), "choosing Get again started a get")
        settle(box)
        // Long enough for a get started by the choice to have run.
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(gets(), [], "choosing Get again ran a get before the question was answered")
        XCTAssertTrue(asking.on, "choosing Get again didn't put its question up")
        let sheet = try XCTUnwrap(confirmation(over: box.window), "Get again shows the confirmation")
        let texts = views(in: sheet.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
        let words = AppStoreSourceRow.getAgainConfirmation(app: "Example", version: "21.46.3")
        XCTAssertTrue(texts.contains(words.title), "\(texts)")
        XCTAssertTrue(texts.contains(words.message), "\(texts)")

        try XCTUnwrap(button("Cancel", in: sheet)).performClick(nil)
        waitUntilGone(sheet, from: box.window)
        settle(box)
        XCTAssertFalse(asking.on)
        XCTAssertEqual(gets(), [], "Cancel ran a get")

        asking.on = true
        settle(box)
        let again = try XCTUnwrap(confirmation(over: box.window), "asked again")
        try XCTUnwrap(button(AppStoreSourceRow.getAgainButton, in: again)).performClick(nil)
        waitUntilGone(again, from: box.window)
        await eventually { !gets().isEmpty }
        XCTAssertEqual(gets(), [AppStoreStore.getArgs(app: "example", again: true).joined(separator: " ")],
                       "confirmed: Get again runs, once, and never the plain get")
        await eventually { !store.isBusy("example") }
    }
}
