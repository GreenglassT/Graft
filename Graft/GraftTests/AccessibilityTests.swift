import ApplicationServices
import SwiftUI
import XCTest
@testable import Graft

/// Every control on the panes a new user meets has a name VoiceOver can read,
/// and every checkbox is a checkbox.
///
/// The tree is read through `AccessibilityTree` — the Accessibility API, the
/// one VoiceOver reads — which says how and why.
///
/// **What a name is here: `AXDescription`, or `AXTitle`.** SwiftUI puts a
/// button's label in `AXDescription` (and lists only `AXAttributedDescription`
/// among the element's attribute *names*), AppKit's table headers in
/// `AXTitle`. That listing is why System Events reports these buttons as
/// nameless — it reads only attributes an element advertises — while VoiceOver
/// and this test get the label by asking for it. Measured on the hand-test
/// build, 2026-11-18: "Get latest from App Store", "Choose IPA…", "Attach…",
/// "Edit App…", Canister's "Fetch", and both sheets' Cancel/Add/Attach all answer
/// `AXDescription` with their title. What was genuinely unnamed was the
/// options chevron ("Go Down", the symbol's own name), Canister's empty
/// column header, the Paths section's Reveal icons, and the Attach sheet's
/// checkbox — which was an `AXImage` with no action at all.
@MainActor
final class AccessibilityTests: XCTestCase {
    private static let controlRoles: Set<String> = [
        kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
        kAXMenuButtonRole, "AXSwitch",
    ]

    /// The title bar's own buttons, which AppKit names by subrole alone.
    private static let windowChrome: Set<String> = [
        kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole,
        kAXFullScreenButtonSubrole,
    ]

    /// Controls VoiceOver can't name for what they do: no name at all, or
    /// only their glyph's (`glyphNames`), "Trash" for a delete.
    private func unnamedControls(in window: NSWindow) throws -> [String] {
        let glyphs = try Self.glyphNames()
        return try AccessibilityTree.nodes(in: window)
            .filter { Self.controlRoles.contains($0.role) }
            .filter { !($0.subrole.map(Self.windowChrome.contains) ?? false) }
            .filter { node in
                if node.name.isEmpty { return true }
                if let symbol = node.identifier, glyphs.buttons[symbol] == node.name { return true }
                return node.role == kAXMenuButtonRole && glyphs.menus.contains(node.name)
            }
            .map { "\($0.role)\($0.subrole.map { "/\($0)" } ?? "") \($0.name)" }
    }

    /// What VoiceOver reads for a control labeled with a glyph alone: every
    /// symbol in the vocabulary (`Symbols.all`) in a bare button and a bare
    /// menu, read back. A button keys it by its symbol (`AXIdentifier`), so
    /// "Add" on a glyph is caught and a button titled Add isn't; a menu
    /// carries no identifier, so its glyph names ("More") are a set.
    private static var glyphs: (buttons: [String: String], menus: Set<String>)?

    private static func glyphNames() throws -> (buttons: [String: String], menus: Set<String>) {
        if let glyphs { return glyphs }
        let box = hosted(BareGlyphs(), size: NSSize(width: 520, height: 420))
        defer { takeDown(box) }
        settle(box, seconds: 0.3)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        var buttons: [String: String] = [:]
        for node in nodes where node.role == kAXButtonRole {
            if let symbol = node.identifier, !node.name.isEmpty { buttons[symbol] = node.name }
        }
        let menus = Set(nodes.filter { $0.role == kAXMenuButtonRole && !$0.name.isEmpty }.map(\.name))
        XCTAssertGreaterThanOrEqual(buttons.count, 30, "premise: the bare glyphs were read: \(buttons)")
        XCTAssertEqual(buttons[Symbols.delete.name], "Trash", "premise: a bare trash reads Trash")
        XCTAssertTrue(menus.contains("More"), "premise: a bare ellipsis menu reads More: \(menus)")
        let found = (buttons, menus)
        glyphs = found
        return found
    }

    /// Each vocabulary symbol as a button's whole label, and a menu's.
    private struct BareGlyphs: View {
        var body: some View {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(44)), count: 10)) {
                ForEach(Array(Symbols.all.enumerated()), id: \.offset) { _, symbol in
                    Button {} label: { symbol.image }
                    Menu { Button("One") {} } label: { symbol.image }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
            .padding()
        }
    }

    private func controls(in window: NSWindow) throws -> [AccessibilityTree.Node] {
        try AccessibilityTree.nodes(in: window).filter { Self.controlRoles.contains($0.role) }
    }

    // MARK: - Fixtures

    private static func appLine(tweaks: [String]) -> String {
        let attached = tweaks.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[\#(attached)],"display_name":"Example+","delivery":"livecontainer","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}\n"#
    }

    private func configStore(tweaks: [String] = ["a.deb"]) -> ConfigStore {
        ConfigStore(
            runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")),
            cliArgs: ["-c", "printf '\(Self.appLine(tweaks: tweaks))'"], notify: { _ in })
    }

    private func tweakLibrary() async -> TweaksStore {
        let lines = [
            #"{"type":"tweak","filename":"a.deb","size_bytes":19154,"used_by":["example"],"name":"Alpha Tweak","version":"1.0"}"#,
            #"{"type":"tweak","filename":"b.deb","size_bytes":2048,"used_by":[],"name":"Bravo Tweak","version":"2.1"}"#,
        ].joined(separator: "\\n") + "\\n"
        let store = TweaksStore(
            runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")),
            cliArgs: ["-c", "printf '\(lines)'"]
        )
        _ = try? await store.loadTweaks()
        return store
    }

    private func wait(seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: - The panes

    /// The app pane, as the window shows it: header, build-target bar, source
    /// IPA, tweaks and log.
    func test_every_control_on_the_app_pane_has_a_name() async throws {
        try AccessibilityTree.requireServed()
        let store = configStore()
        let layout = laidOutForMeasurement(
            ContentView(store: store, selection: .app("example"), adminShell: NoAdminShell()), width: 1100, height: 900
        )
        // On screen: the Accessibility API lists only windows that are. Taken
        // down when the test ends, as `hosted`'s windows are: left up, it
        // stayed on screen with its `ContentView` running for the rest of
        // the run.
        layout.window.orderFront(nil)
        HostedWindows.track(layout.window)
        let deadline = Date().addingTimeInterval(5)
        while store.apps.isEmpty, Date() < deadline { await wait(seconds: 0.02) }
        await wait(seconds: 0.5)
        layout.root.layoutSubtreeIfNeeded()

        let names = try controls(in: layout.window).map(\.name)
        for expected in ["Edit App…", "Build & Install", "Build options", "Choose IPA…",
                         "Get latest from App Store", "Attach…", "Add App"] {
            XCTAssertTrue(names.contains(expected), "no control named \(expected): \(names)")
        }
        XCTAssertTrue(names.contains { $0.hasPrefix("Detach ") }, "no Detach for the attached tweak: \(names)")
        let unnamed = try unnamedControls(in: layout.window)
        XCTAssertEqual(unnamed, [])
    }

    /// The Tweaks pane's glyph-only buttons: VoiceOver read them by their
    /// symbols' names, "Arrow Up Circle" for Check for Updates and "Trash" on
    /// every row. Each says what it does, and a row's which tweak.
    func test_the_tweaks_panes_icon_buttons_say_what_they_do() async throws {
        try AccessibilityTree.requireServed()
        let library = await tweakLibrary()
        let update = #"{"type":"tweak-update","filename":"a.deb","package_id":"com.example.alpha","installed":"1.0","latest":"1.1","source":"canister","update_available":true}"#
        let end = #"{"type":"tweak-updates-end","checked":2,"outdated":1,"unchecked":0}"#
        await library.checkForUpdates(argsOverride: ["-c", "printf '%s\\n' '\(update)' '\(end)'"])
        XCTAssertEqual(library.outdatedCount, 1, "premise: Alpha Tweak has an update")
        let pane = hosted(TweaksView(store: library, config: configStore()), size: NSSize(width: 760, height: 560))
        settle(pane)

        let names = try controls(in: pane.window).map(\.name)
        for expected in [TweaksView.checkUpdatesLabel, TweaksView.reloadLabel,
                         "Update Alpha Tweak", "Delete Alpha Tweak", "Delete Bravo Tweak"] {
            XCTAssertTrue(names.contains(expected), "no control named \(expected): \(names)")
        }
        for glyph in ["Arrow Up Circle", "Trash"] {
            XCTAssertFalse(names.contains(glyph), "a control is still read as \(glyph): \(names)")
        }
        XCTAssertTrue(names.contains("Unused only"), "\(names)")
        for expected in ["Add tweak file…", "Show in Finder"] {
            XCTAssertTrue(names.contains(expected), "no control named \(expected): \(names)")
        }
        let unnamed = try unnamedControls(in: pane.window)
        XCTAssertEqual(unnamed, [])
    }

    /// The IPAs page's three row controls: two text buttons and a glyph, which
    /// VoiceOver read as "Trash".
    func test_the_cache_rows_controls_say_what_they_do() async throws {
        try AccessibilityTree.requireServed()
        let row = stagedIPAStreamLine(bundleId: "com.example.app", version: "1.0", displayName: "Example")
        let cli = try ScriptCLI("printf '%s\\n' '\(row)' '\(stagedIPAsEndLine(1))'", test: self)
        let store = StagedIPAStore(runner: cli.runner)
        let pane = hosted(CachePaneView(staged: store, onInstallToMac: { _ in MacInstall(handed: nil, ending: .handedOnly) }, onAddAsApp: { _ in },
                                        onDelete: { _, _ in .deleted }),
                          size: NSSize(width: 760, height: 520))
        await eventually({ store.hasLoaded }, "premise: the cache was read")
        settle(pane)

        let names = try controls(in: pane.window).map(\.name)
        for expected in ["Install Example on Mac…", "Add Example as app", "Delete com.example.app_1.0.ipa"] {
            XCTAssertTrue(names.contains(expected), "no control named \(expected): \(names)")
        }
        let unnamed = try unnamedControls(in: pane.window)
        XCTAssertEqual(unnamed, [])
    }

    /// The Builds row's menu, a glyph: VoiceOver read it as "More". And its
    /// column's header, which had no title, is a sort button with no name.
    func test_the_builds_row_menu_says_what_it_is() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI("printf '%s\\n' '\(BuildFixtures.buildLine())'", test: self)
        let builds = BuildsStore(runner: cli.runner)
        _ = try await builds.load()
        let pane = hosted(BuildsView(store: builds, config: configStore(), artwork: ArtworkStore(runner: cli.runner),
                                     staged: StagedIPAStore(runner: cli.runner), devices: DevicesStore(runner: cli.runner),
                                     settings: SettingsStore(runner: cli.runner)),
                          size: NSSize(width: 900, height: 500))
        settle(pane)

        let names = try controls(in: pane.window).map(\.name)
        XCTAssertTrue(names.contains("Build actions"), "\(names)")
        let unnamed = try unnamedControls(in: pane.window)
        XCTAssertEqual(unnamed, [])
    }

    /// The sidebar's retry on a phone it couldn't read, and an error banner's
    /// dismiss: glyphs, read as "Refresh" and "Close".
    func test_the_sidebar_retry_and_an_error_banners_dismiss_say_what_they_do() throws {
        try AccessibilityTree.requireServed()
        let line = #"{"type":"device-error","udid":"00008030-0000000000000003","error":"the device is locked"}"#
        guard case let .deviceError(failure)? = line.buildEvents().first else {
            return XCTFail("fixture did not decode: \(line)")
        }
        let row = hosted(UndescribableDeviceRow(failure: failure, isRetrying: false, onRetry: {}), width: 260)
        settle(row)
        let rowControls = try controls(in: row.window)
        XCTAssertTrue(rowControls.map(\.name).contains("Read this device again"))
        let rowUnnamed = try unnamedControls(in: row.window)
        XCTAssertEqual(rowUnnamed, [])

        let banner = hosted(ErrorBanner(message: "Example failure", onDismiss: {}), width: 420)
        settle(banner)
        let bannerControls = try controls(in: banner.window)
        XCTAssertTrue(bannerControls.map(\.name).contains("Dismiss"))
        let bannerUnnamed = try unnamedControls(in: banner.window)
        XCTAssertEqual(bannerUnnamed, [])
    }

    /// The URL form, opened explicitly: this was written for it, and a sheet
    /// with no `initialMode` now opens on Search (covered below).
    func test_every_control_on_the_add_app_sheet_has_a_name() throws {
        try AccessibilityTree.requireServed()
        let config = configStore()
        let hosted = hosted(
            AddAppSheet(store: config, appStore: AppStoreStore(runner: config.runner, shell: NoAdminShell()), initialMode: .url),
            width: 480
        )
        settle(hosted)
        let names = try controls(in: hosted.window).map(\.name)
        XCTAssertTrue(names.contains("Cancel"), "\(names)")
        XCTAssertTrue(names.contains("Add"), "\(names)")
        let nodes = try AccessibilityTree.nodes(in: hosted.window)
        XCTAssertTrue(
            nodes.contains {
                $0.role == kAXRadioButtonRole && $0.name == AddAppSheet.Mode.url.rawValue
                    && ($0.value as? NSNumber)?.boolValue == true
            },
            "premise: the URL form"
        )
        let unnamed = try unnamedControls(in: hosted.window)
        XCTAssertEqual(unnamed, [])
    }

    /// Search with results on screen: each row, the store picker, Try Again's
    /// absence aside, every control is named.
    func test_every_control_on_add_app_search_with_results_has_a_name() async throws {
        try AccessibilityTree.requireServed()
        let result = #"{"type":"appstore-search-result","track_id":100000001,"bundle_id":"com.example.app","name":"Example 1","developer":"Dev 1","version":"1.0","price":0,"formatted_price":"Free","currency":"USD","artwork_url":null,"icon_path":null,"configured_as":"example"}"#
        let end = #"{"type":"appstore-search-end","term":"example","country":"US","count":1}"#
        let cli = try ScriptCLI("printf '%s\\n' '\(result)' '\(end)'", test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let hosted = hosted(AddAppSheet(store: config, appStore: appStore), width: 480)
        settle(hosted)
        appStore.search.update(term: "example")
        await eventually({ appStore.search.state != .idle && !appStore.search.isSearching }, timeout: 10,
                         "the search's results")
        settle(hosted)
        let names = try controls(in: hosted.window).map(\.name)
        XCTAssertTrue(names.contains("Example 1, Dev 1, Free, In Graft"), "\(names)")
        let unnamed = try unnamedControls(in: hosted.window)
        XCTAssertEqual(unnamed, [])
    }

    /// A failed search or download sets `lastError`; the view shows it in an
    /// error banner, the way `ReposView` does.
    @MainActor
    func test_canister_shows_a_failed_search() async throws {
        try AccessibilityTree.requireServed()
        let canister = CanisterStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        canister.lastError = "The search service didn't answer."
        let hosted = hosted(CanisterView(store: canister), size: NSSize(width: 800, height: 400))
        settle(hosted)
        let texts = try AccessibilityTree.texts(in: hosted.window).joined(separator: "\n")
        XCTAssertTrue(texts.contains("The search service didn't answer."), texts)
        hosted.window.orderOut(nil)
    }

    func test_every_control_on_canisters_results_has_a_name() async throws {
        try AccessibilityTree.requireServed()
        let canister = CanisterStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        let result = #"{"type":"canister-result","package_id":"com.example.ctweak","name":"C Tweak","version":"1.0","description":"x","author":"a","section":"Tweaks","repository_id":"example-repo","price":"Free","size_bytes":100,"depiction":null}"#
        _ = try await canister.search(query: "x", argsOverride: ["-c", "printf '%s\\n' '\(result)'"])
        let hosted = hosted(CanisterView(store: canister), size: NSSize(width: 800, height: 400))
        settle(hosted)
        let names = try controls(in: hosted.window).map(\.name)
        XCTAssertTrue(names.contains("Download"), "\(names)")
        let unnamed = try unnamedControls(in: hosted.window)
        XCTAssertEqual(unnamed, [])
    }

    func test_every_control_on_the_setup_screen_has_a_name() throws {
        try AccessibilityTree.requireServed()
        for need in [SetupNeed.cli, .config(path: "/x/config.yaml")] {
            let hosted = hosted(
                SetupView(need: need, isChecking: false, onCheckAgain: {},
                          accountSetup: AccountSetupStore(
                              runner: CLIRunner(executable: URL(fileURLWithPath: "/usr/bin/false"))
                          )),
                size: NSSize(width: 700, height: 900)
            )
            settle(hosted)
            let names = try controls(in: hosted.window).map(\.name)
            XCTAssertTrue(names.contains("Check again"), "\(need): \(names)")
            let unnamed = try unnamedControls(in: hosted.window)
            XCTAssertEqual(unnamed, [], "\(need)")
        }
    }

    // MARK: - The Attach sheet's checkboxes

    /// The per-tweak checkbox was an `AXImage` — VoiceOver could read that it
    /// was "Selected" and do nothing about it. It is a checkbox now: named for
    /// the tweak, carrying its state, and pressable.
    func test_each_tweak_in_the_attach_sheet_is_a_checkbox_voiceover_can_toggle() async throws {
        try AccessibilityTree.requireServed()
        let store = configStore(tweaks: ["a.deb"])
        _ = try await store.loadApps()
        let app = try XCTUnwrap(store.apps.first)
        let hosted = hosted(
            AttachTweaksSheet(store: store, app: app, tweaksStore: await tweakLibrary()),
            width: 480
        )
        settle(hosted, seconds: 0.8)

        func checkbox(_ name: String) throws -> AccessibilityTree.Node? {
            try AccessibilityTree.nodes(in: hosted.window).first { $0.role == kAXCheckBoxRole && $0.name.contains(name) }
        }
        func isOn(_ node: AccessibilityTree.Node?) -> Bool? { (node?.value as? NSNumber)?.boolValue }

        // Each read is its own statement, never an `XCTAssert…`/`XCTUnwrap`
        // argument: a skip thrown in there is caught by XCTest and recorded
        // as a failure (see `AccessibilityTree.requireServed`).
        let alpha = try checkbox("Alpha Tweak")
        let attached = try XCTUnwrap(alpha, "no checkbox for the attached tweak")
        XCTAssertEqual(isOn(attached), true, "already attached reads as checked")
        let bravo = try checkbox("Bravo Tweak")
        let other = try XCTUnwrap(bravo, "no checkbox for the library tweak")
        XCTAssertEqual(isOn(other), false)

        AccessibilityTree.press(other)
        settle(hosted)
        let pressed = try checkbox("Bravo Tweak")
        XCTAssertEqual(isOn(pressed), true, "pressing it checks it")
        let after = try controls(in: hosted.window).map(\.name)
        XCTAssertTrue(after.contains("Attach 1"), "and the sheet counts it: \(after)")
        let unnamed = try unnamedControls(in: hosted.window)
        XCTAssertEqual(unnamed, [])
    }
}

/// `AccessibilityTree.requireServed()`'s memory of whether macOS serves
/// this process's tree, with a stand-in probe: no window, no tree needed.
///
/// A "not served" is never remembered. In the 2.2 runs one miss at the
/// first on-screen test skipped every one after it (109), though the tree
/// was served a moment later. So a miss is asked again a few times, briefly,
/// and asked again at the next test; only "served" is remembered.
///
/// Every call that should not skip is inside `XCTAssertNoThrow`: a skip
/// leaving the test method is reported as a skip, and would hide a
/// regression here behind a green run.
@MainActor
final class AccessibilityProbeTests: XCTestCase {
    private typealias Memory = AccessibilityTree.ServedMemory

    func test_a_tree_not_served_at_first_then_served_is_found() {
        var memory = Memory(tries: 3, pause: 0.5)
        var answers = [false, true]
        var waits: [TimeInterval] = []
        XCTAssertNoThrow(try AccessibilityTree.requireServed(&memory, probe: { answers.removeFirst() },
                                                             wait: { waits.append($0) }))
        XCTAssertEqual(answers, [], "asked twice")
        XCTAssertEqual(waits, [0.5], "with a pause between, none before the first ask")
    }

    func test_a_tree_never_served_skips_after_the_bounded_tries_and_is_asked_again_next_time() {
        var memory = Memory(tries: 3, pause: 0.5)
        var asked = 0
        var waits: [TimeInterval] = []
        for run in 1...2 {
            XCTAssertThrowsError(
                try AccessibilityTree.requireServed(&memory, probe: { asked += 1; return false },
                                                    wait: { waits.append($0) })
            ) { error in
                XCTAssertTrue(error is XCTSkip, "a skip, not a failure: \(error)")
            }
            XCTAssertEqual(asked, 3 * run, "three tries, every time: a miss is not remembered")
            XCTAssertEqual(waits.count, 2 * run, "no pause after the last try")
        }
    }

    func test_a_served_tree_is_remembered() {
        var memory = Memory(tries: 3, pause: 0.5)
        var asked = 0
        XCTAssertNoThrow(try AccessibilityTree.requireServed(&memory, probe: { asked += 1; return true }, wait: { _ in }))
        XCTAssertNoThrow(try AccessibilityTree.requireServed(&memory, probe: { asked += 1; return false }, wait: { _ in }))
        XCTAssertEqual(asked, 1, "asked once, then remembered")
    }

    /// `nodes(in:)` finding its window missing forgets a "served": the tree
    /// can go away mid-run, and the next ask probes again.
    func test_forgetting_a_served_tree_asks_again() {
        var memory = Memory(tries: 2, pause: 0.5)
        var asked = 0
        XCTAssertNoThrow(try AccessibilityTree.requireServed(&memory, probe: { asked += 1; return true }, wait: { _ in }))
        memory.forget()
        XCTAssertThrowsError(
            try AccessibilityTree.requireServed(&memory, probe: { asked += 1; return false }, wait: { _ in })
        )
        XCTAssertEqual(asked, 3)
    }

    /// Bounded: a run on a Mac that never serves the tree spends about a
    /// second per on-screen test on it, not more.
    func test_the_real_memory_asks_a_few_times_briefly() {
        let memory = AccessibilityTree.ServedMemory.standard
        XCTAssertEqual(memory.tries, 3)
        XCTAssertEqual(memory.pause, 0.5)
    }
}

/// `AccessibilityTree` asks on the main thread, as a real assistive app is
/// answered. In this process AppKit answers a query on the thread that asks,
/// so a read from a background thread runs SwiftUI and AppKit there: until
/// 2.7 every read did, which wedged the sidebar's `List` (2.6's C9).
///
/// A window and an AppKit view that note each thing the Accessibility API
/// asks them, and on which thread, put through each of the helper's ways in:
/// `nodes(in:)` (the window found by its identifier, then the walk),
/// `frame(of:)`, `placeholder(of:)`, `actionNames(of:)` and `press(_:)`.
@MainActor
final class AccessibilityMainThreadTests: XCTestCase {
    /// What was asked, in which of the helper's calls, and whether on the
    /// main thread. Locked: a call that regresses asks from another thread.
    final class Asks: @unchecked Sendable {
        struct Ask: Equatable {
            let call: String
            let what: String
            let onMain: Bool
        }

        private let lock = NSLock()
        private var asks: [Ask] = []
        private var call = ""

        func during(_ call: String) {
            lock.lock(); defer { lock.unlock() }
            self.call = call
        }

        func note(_ what: String) {
            lock.lock(); defer { lock.unlock() }
            asks.append(Ask(call: call, what: what, onMain: Thread.isMainThread))
        }

        var all: [Ask] {
            lock.lock(); defer { lock.unlock() }
            return asks
        }
    }

    /// A window that notes each time its identifier is asked: how
    /// `nodes(in:)` finds it.
    final class NotingWindow: NSWindow {
        var asks: Asks?

        override func accessibilityIdentifier() -> String {
            asks?.note("identifier")
            return super.accessibilityIdentifier()
        }
    }

    /// A button, to the Accessibility API, that notes every ask.
    final class NotingView: NSView {
        static let name = "Noting button"
        let asks: Asks

        init(asks: Asks) {
            self.asks = asks
            super.init(frame: NSRect(x: 20, y: 20, width: 120, height: 24))
        }

        required init?(coder: NSCoder) { nil }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { asks.note("role"); return .button }
        override func accessibilityLabel() -> String? { asks.note("label"); return Self.name }
        override func accessibilityValue() -> Any? { asks.note("value"); return "noted" }
        override func accessibilityChildren() -> [Any]? { asks.note("children"); return [] }
        override func accessibilityPlaceholderValue() -> String? { asks.note("placeholder"); return "none" }
        override func accessibilityFrame() -> NSRect { asks.note("frame"); return super.accessibilityFrame() }
        override func accessibilityPerformPress() -> Bool { asks.note("press"); return true }
        override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
            asks.note("allowed \(selector)")
            return super.isAccessibilitySelectorAllowed(selector)
        }
    }

    func test_every_query_and_press_runs_on_the_main_thread() throws {
        try AccessibilityTree.requireServed()
        let asks = Asks()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 70))
        content.addSubview(NotingView(asks: asks))
        let window = NotingWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = content
        window.asks = asks
        window.makeKeyAndOrderFront(nil)
        HostedWindows.track(window)

        asks.during("nodes")
        let nodes = try AccessibilityTree.nodes(in: window)
        let button = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == NotingView.name },
                                   "premise: the view is in the tree: \(nodes.map { "\($0.role) \($0.name)" })")
        asks.during("frame")
        XCTAssertNotNil(AccessibilityTree.frame(of: button), "premise: a frame")
        asks.during("placeholder")
        XCTAssertEqual(AccessibilityTree.placeholder(of: button), "none", "premise: the placeholder")
        asks.during("actions")
        XCTAssertTrue(AccessibilityTree.actionNames(of: button).contains(kAXPressAction), "premise: AXPress")
        asks.during("press")
        AccessibilityTree.press(button)
        asks.during("")

        let asked = asks.all
        func whats(_ call: String) -> Set<String> { Set(asked.filter { $0.call == call }.map(\.what)) }
        XCTAssertTrue(whats("nodes").isSuperset(of: ["identifier", "role", "value", "children"]),
                      "premise: the window and the view were asked: \(whats("nodes"))")
        XCTAssertTrue(whats("frame").contains("frame"), "premise: \(whats("frame"))")
        XCTAssertTrue(whats("placeholder").contains("placeholder"), "premise: \(whats("placeholder"))")
        XCTAssertFalse(whats("actions").isEmpty, "premise: the view was asked for its actions")
        XCTAssertTrue(whats("press").contains("press"), "premise: pressed inside `press`: \(whats("press"))")
        for call in ["nodes", "frame", "placeholder", "actions", "press"] {
            let elsewhere = asked.filter { $0.call == call && !$0.onMain }.map(\.what)
            XCTAssertEqual(elsewhere, [], "\(call): asked off the main thread")
        }
    }
}

/// Every `Button` and `Menu` in the app whose label is a glyph alone says what
/// it does in an `.accessibilityLabel`: VoiceOver otherwise reads the
/// symbol's own name ("Trash", "Arrow Up Circle", "More"). Read from the
/// source, with comments and strings blanked, so it covers the controls no
/// test hosts; `AccessibilityTests` reads the ones it hosts from the tree.
@MainActor
final class IconButtonScanTests: XCTestCase {
    struct Scan {
        /// Glyph-only buttons and menus found.
        var glyphOnly = 0
        /// Those with no `.accessibilityLabel` in their modifiers: each
        /// one's line, trimmed.
        var unlabeled: [String] = []
    }

    static func scan(_ source: String) -> Scan {
        let code = Array(NoRealDefaultsTests.blankCommentsAndStrings(source))
        let lines = source.components(separatedBy: "\n")
        func at(_ i: Int) -> Character? { i >= 0 && i < code.count ? code[i] : nil }
        func isWord(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false }
        func space(_ i: Int) -> Int { var j = i; while let c = at(j), c.isWhitespace { j += 1 }; return j }
        func word(_ i: Int) -> (text: String, end: Int) {
            var j = i, text = ""
            while isWord(at(j)), let c = at(j) { text.append(c); j += 1 }
            return (text, j)
        }
        /// Just past the bracket that closes the one at `i`.
        func past(_ i: Int) -> Int? {
            guard let open = at(i) else { return nil }
            let close: Character = open == "(" ? ")" : (open == "{" ? "}" : "]")
            var depth = 0, j = i
            while let c = at(j) {
                if c == open { depth += 1 }
                if c == close { depth -= 1; if depth == 0 { return j + 1 } }
                j += 1
            }
            return nil
        }
        func text(_ range: Range<Int>) -> String { String(code[range]) }
        let glyph = try! NSRegularExpression(pattern: #"\b(Symbols|Marks)\.\w+\.image\b|\bsymbol\.image\b|\bImage\("#)
        let words = try! NSRegularExpression(pattern: #"\bText\(|\.label\(|\bLabel\(|\bTextField\("#)
        func matches(_ regex: NSRegularExpression, _ s: String) -> Bool {
            regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }

        var scan = Scan()
        var i = 0
        while i < code.count {
            guard isWord(at(i)) else { i += 1; continue }
            let (name, end) = word(i)
            defer { i = end }
            guard name == "Button" || name == "Menu", !isWord(at(i - 1)), at(i - 1) != "." else { continue }
            // Its arguments, then its closures: `{ … }` and `label: { … }`.
            var j = space(end)
            var arguments: String?
            if at(j) == "(" {
                guard let k = past(j) else { continue }
                arguments = text(j + 1 ..< k - 1)
                j = k
            }
            var closures: [String] = []
            var label: String?
            while true {
                let k = space(j)
                if at(k) == "{", let close = past(k) {
                    closures.append(text(k + 1 ..< close - 1))
                    j = close
                    continue
                }
                let (next, after) = word(k)
                if next == "label", at(space(after)) == ":", at(space(space(after) + 1)) == "{",
                   let close = past(space(space(after) + 1)) {
                    label = text(space(space(after) + 1) + 1 ..< close - 1)
                    j = close
                    continue
                }
                break
            }
            // A title as the first argument (`Button("Add")`, `Menu(title)`)
            // is a name. Otherwise the label is `label:`'s, or a button's
            // one closure after `action:`.
            let firstLabel = arguments.flatMap { args -> String? in
                let trimmed = args.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let colon = trimmed.firstIndex(of: ":") else { return nil }
                let head = trimmed[..<colon]
                return head.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } ? String(head) : nil
            }
            if let arguments, !arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !["action", "role"].contains(firstLabel ?? "") {
                continue
            }
            if label == nil, name == "Button", arguments != nil, closures.count == 1 { label = closures[0] }
            guard let label, matches(glyph, label), !matches(words, label) else { continue }
            scan.glyphOnly += 1
            // Its modifiers, to the end of the chain.
            var modifiers: [String] = []
            var m = space(j)
            while at(m) == "." {
                let (modifier, after) = word(m + 1)
                guard !modifier.isEmpty else { break }
                modifiers.append(modifier)
                var n = after
                if at(n) == "(", let close = past(n) { n = close }
                while at(space(n)) == "{", let close = past(space(n)) { n = close }
                m = space(n)
            }
            // A Menu's name is its label's: VoiceOver reads the glyph's
            // whatever `.accessibilityLabel` says (measured on the Builds
            // row's), so a Menu needs words in its label.
            if name == "Menu" || !modifiers.contains("accessibilityLabel") {
                let line = code[..<i].filter { $0 == "\n" }.count
                scan.unlabeled.append(lines[line].trimmingCharacters(in: .whitespaces))
            }
        }
        return scan
    }

    func test_the_scan_finds_a_glyph_only_button_without_a_label() {
        let sample = #"""
        struct Sample: View {
            var body: some View {
                Button { go() } label: { Symbols.delete.image }
                Button { go() } label: { Symbols.delete.image }
                    .help("Move it to the Trash")
                    .accessibilityLabel("Delete it")
                Button(action: go) { Symbols.refresh.image(size: 10).foregroundStyle(.red) }
                    .buttonStyle(.plain)
                Button("Add") { go() }
                Button(Self.title) { go() }
                Button { go() } label: { Symbols.add.label("Attach…") }
                Button { go() } label: { HStack { Text("Dry run"); Symbols.clearOption.image(size: 8) } }
                Menu { Button("One") {} } label: { Symbols.rowMenu.image }
                    .menuStyle(.borderlessButton)
                Menu { Button("One") {} } label: { Symbols.rowMenu.image }.accessibilityLabel("Actions")
                Menu { Button("One") {} } label: { Label { Text("Actions") } icon: { Symbols.rowMenu.image } }
                // Button { go() } label: { Symbols.delete.image }
                Text("Button { go() } label: { Symbols.delete.image }")
                Button(role: .destructive) { go() } label: { if busy { ProgressView() } else { Symbols.delete.image } }
                Button(action: go) { symbol.image }
                    .contextMenu { Button("Copy") {} }
                    .accessibilityLabel(name)
            }
        }
        """#
        let scan = Self.scan(sample)
        XCTAssertEqual(scan.unlabeled, [
            "Button { go() } label: { Symbols.delete.image }",
            "Button(action: go) { Symbols.refresh.image(size: 10).foregroundStyle(.red) }",
            #"Menu { Button("One") {} } label: { Symbols.rowMenu.image }"#,
            #"Menu { Button("One") {} } label: { Symbols.rowMenu.image }.accessibilityLabel("Actions")"#,
            "Button(role: .destructive) { go() } label: { if busy { ProgressView() } else { Symbols.delete.image } }",
        ])
        XCTAssertEqual(scan.glyphOnly, 7)
    }

    func test_every_glyph_only_button_in_the_app_has_an_accessibility_label() throws {
        let sources = try ObservableStoresTests.appSources()
        XCTAssertGreaterThan(sources.count, 50, "premise: the app's sources were found")
        var glyphOnly = 0
        var unlabeled: [String] = []
        for (path, source) in sources {
            let scan = Self.scan(source)
            glyphOnly += scan.glyphOnly
            unlabeled += scan.unlabeled.map { "\(path): \($0)" }
        }
        XCTAssertGreaterThanOrEqual(glyphOnly, 12, "premise: the app's glyph-only controls were found")
        XCTAssertEqual(unlabeled, [], """
            A Button or Menu labeled with a glyph alone has no .accessibilityLabel, so \
            VoiceOver reads the symbol's name. Say what it does, and for a row's, which item:
            \(unlabeled.joined(separator: "\n"))
            """)
    }
}

/// No control is set in the section-label font. `AppFont.label`, semibold
/// small caps, reads as capitals: it's for a group's or a row's label, and a
/// Button, Link, DisclosureGroup, Menu, Toggle or Picker set in it reads as
/// one ("COPY HINT", "OPTIONS"). Each takes its neighbors' control font, in
/// sentence case. Read from the source, with comments and strings blanked,
/// so it covers the controls no test hosts: the font set on the control,
/// in its modifiers, or on what its label draws.
@MainActor
final class ControlLabelFontScanTests: XCTestCase {
    static let controls: Set<String> = ["Button", "Link", "DisclosureGroup", "Menu", "Toggle", "Picker"]

    struct Scan {
        /// Controls found.
        var controls = 0
        /// Those set in the section-label font: each one's first line,
        /// trimmed.
        var inLabelFont: [String] = []
    }

    static func scan(_ source: String) -> Scan {
        func inLabelFont(_ s: String) -> Bool { s.contains("AppFont.label") || s.contains("labelCaps(") }
        var scan = Scan()
        for control in Self.controls(in: source, named: controls) {
            scan.controls += 1
            if control.modifiers.contains(where: inLabelFont) || control.label.map(inLabelFont) == true {
                scan.inLabelFont.append(control.line)
            }
        }
        return scan
    }

    /// One control in a source: its name, its first line (trimmed), its
    /// label if it has one, and its modifiers to the end of its chain, each
    /// with its arguments.
    struct Control {
        let name: String
        let line: String
        let label: String?
        let modifiers: [String]
    }

    /// Every control named in `names` in `source`, comments and strings left
    /// out. Shared with `ButtonTintTests`, which reads the modifiers.
    static func controls(in source: String, named names: Set<String>) -> [Control] {
        let code = Array(NoRealDefaultsTests.blankCommentsAndStrings(source))
        let lines = source.components(separatedBy: "\n")
        func at(_ i: Int) -> Character? { i >= 0 && i < code.count ? code[i] : nil }
        func isWord(_ c: Character?) -> Bool { c.map { $0.isLetter || $0.isNumber || $0 == "_" } ?? false }
        func space(_ i: Int) -> Int { var j = i; while let c = at(j), c.isWhitespace { j += 1 }; return j }
        func word(_ i: Int) -> (text: String, end: Int) {
            var j = i, text = ""
            while isWord(at(j)), let c = at(j) { text.append(c); j += 1 }
            return (text, j)
        }
        /// Just past the bracket that closes the one at `i`.
        func past(_ i: Int) -> Int? {
            guard let open = at(i) else { return nil }
            let close: Character = open == "(" ? ")" : (open == "{" ? "}" : "]")
            var depth = 0, j = i
            while let c = at(j) {
                if c == open { depth += 1 }
                if c == close { depth -= 1; if depth == 0 { return j + 1 } }
                j += 1
            }
            return nil
        }
        func text(_ range: Range<Int>) -> String { String(code[range]) }

        var found: [Control] = []
        var i = 0
        while i < code.count {
            guard isWord(at(i)) else { i += 1; continue }
            let (name, end) = word(i)
            defer { i = end }
            guard names.contains(name), !isWord(at(i - 1)), at(i - 1) != "." else { continue }
            // Its arguments, then its closures: `{ … }`, and `label: { … }`.
            var j = space(end)
            var arguments: String?
            if at(j) == "(" {
                guard let k = past(j) else { continue }
                arguments = text(j + 1 ..< k - 1)
                j = k
            }
            var trailing: [String] = []
            var label: String?
            while true {
                let k = space(j)
                if at(k) == "{", let close = past(k) {
                    trailing.append(text(k + 1 ..< close - 1))
                    j = close
                    continue
                }
                let (next, after) = word(k)
                let open = space(space(after) + 1)
                if !next.isEmpty, at(space(after)) == ":", at(open) == "{", let close = past(open) {
                    if next == "label" { label = text(open + 1 ..< close - 1) }
                    j = close
                    continue
                }
                break
            }
            // A control whose one trailing closure is its label, by its
            // first argument: Button(action:), Toggle(isOn:), Link(destination:).
            let first = arguments.flatMap { args -> String? in
                let trimmed = args.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let colon = trimmed.firstIndex(of: ":") else { return nil }
                let head = trimmed[..<colon]
                return head.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } ? String(head) : nil
            }
            let labelFirst = ["Button": "action", "Toggle": "isOn", "Link": "destination"]
            if label == nil, trailing.count == 1, let first, labelFirst[name] == first { label = trailing[0] }
            // Its modifiers, to the end of the chain, each with its arguments.
            var modifiers: [String] = []
            var m = space(j)
            while at(m) == "." {
                let (modifier, after) = word(m + 1)
                guard !modifier.isEmpty else { break }
                var n = after
                var argument = ""
                if at(n) == "(", let close = past(n) {
                    argument = text(n ..< close)
                    n = close
                }
                while at(space(n)) == "{", let close = past(space(n)) { n = close }
                modifiers.append(modifier + argument)
                m = space(n)
            }
            let line = code[..<i].filter { $0 == "\n" }.count
            found.append(Control(name: name, line: lines[line].trimmingCharacters(in: .whitespaces),
                                 label: label, modifiers: modifiers))
        }
        return found
    }

    func test_the_scan_finds_a_control_set_in_the_section_label_font() {
        let sample = #"""
        struct Sample: View {
            var body: some View {
                Button("Copy hint") { copy() }
                    .buttonStyle(.borderless)
                    .font(AppFont.label)
                Link(Self.title, destination: url).font(AppFont.label)
                DisclosureGroup(Self.optionsLabel, isExpanded: $open) {
                    VStack { Text(note) }
                }
                .font(AppFont.label)
                .foregroundStyle(Palette.textDim)
                Button { go() } label: { Text("Show").labelCaps() }
                Menu { Button("One") {} } label: { Text("More").font(AppFont.label) }
                Button(action: go) { Text("Copy").font(AppFont.label) }
                Text("Run in Terminal").font(AppFont.label).labelCaps()
                Button("Copy") { copy() }.buttonStyle(.borderless).controlSize(.small)
                DisclosureGroup("Details") { Text(detail).font(AppFont.label) }
                Link(destination: url) { Text("Keys") }
                // Button("Copy").font(AppFont.label)
                Text("Button(\"Copy\").font(AppFont.label)")
                Toggle(isOn: $on) { Text("Dry run") }
                    .font(AppFont.body)
            }
        }
        """#
        let scan = Self.scan(sample)
        XCTAssertEqual(scan.inLabelFont, [
            #"Button("Copy hint") { copy() }"#,
            "Link(Self.title, destination: url).font(AppFont.label)",
            "DisclosureGroup(Self.optionsLabel, isExpanded: $open) {",
            #"Button { go() } label: { Text("Show").labelCaps() }"#,
            #"Menu { Button("One") {} } label: { Text("More").font(AppFont.label) }"#,
            #"Button(action: go) { Text("Copy").font(AppFont.label) }"#,
        ])
        XCTAssertEqual(scan.controls, 11)
    }

    func test_no_control_in_the_app_is_set_in_the_section_label_font() throws {
        let sources = try ObservableStoresTests.appSources()
        XCTAssertGreaterThan(sources.count, 50, "premise: the app's sources were found")
        var controls = 0
        var found: [String] = []
        for (path, source) in sources {
            let scan = Self.scan(source)
            controls += scan.controls
            found += scan.inLabelFont.map { "\(path): \($0)" }
        }
        XCTAssertGreaterThanOrEqual(controls, 200, "premise: the app's controls were found")
        XCTAssertEqual(found, [], """
            A control is set in AppFont.label, the section-label font, so it reads as a label in \
            capitals. Set it in its neighbors' control font, in sentence case:
            \(found.joined(separator: "\n"))
            """)
    }
}

/// The app's tint is a text color, and its fill is a second, darker purple
/// (`Palette.accent` and `Palette.accentSelect`). An ordinary button's title
/// in the tint reads on the page, and white reads on a default or filled
/// button only because those two take the fill (`defaultButton()`,
/// `FilledButtonStyle`). A menu picker's chosen value and a link are text,
/// so they take the tint (`controlText()`, `linkText()`).
@MainActor
final class ButtonTintTests: XCTestCase {

    /// Where `defaultButton()` and `FilledButtonStyle` are written: the one
    /// file that may make either by hand.
    static let home = "DesignSystem/Components.swift"

    /// `color`'s sRGB components, from the palette's values.
    private static func components(_ color: Color) throws -> (r: Double, g: Double, b: Double) {
        let srgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB), "no sRGB for \(color)")
        return (srgb.redComponent, srgb.greenComponent, srgb.blueComponent)
    }

    /// WCAG's contrast ratio of two colors.
    private static func contrast(_ one: Color, _ two: Color) throws -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func luminance(_ c: (r: Double, g: Double, b: Double)) -> Double {
            0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        }
        let (a, b) = (luminance(try components(one)), luminance(try components(two)))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// A menu picker's bezel on a card, where it draws its chosen value, as
    /// the 2.8 pictures measured it (Settings' Default device and Default
    /// Apple TV, t12d-7b): #18203B.
    static let menuPickerOnCard = Color(.sRGB, red: 0x18 / 255.0, green: 0x20 / 255.0, blue: 0x3B / 255.0)

    /// From the palette's values: the tint reads as text on the page and on
    /// a card, and white reads on the fill. Neither color does both, which
    /// is why there are two. A menu picker's chosen value is text: in the
    /// tint it reads on its bezel on a card, and in the fill it doesn't
    /// (2.57:1 in the pictures). A link on the page is the tint on `bg`.
    func test_the_tint_reads_as_text_and_the_fill_carries_white_text() throws {
        XCTAssertGreaterThanOrEqual(try Self.contrast(Palette.accent, Palette.bg), 4.5, "the tint on the page")
        XCTAssertGreaterThanOrEqual(try Self.contrast(Palette.accent, Palette.surface), 4.5, "the tint on a card")
        XCTAssertGreaterThanOrEqual(try Self.contrast(.white, Palette.accentSelect), 4.5, "white on the fill")
        XCTAssertGreaterThanOrEqual(try Self.contrast(Palette.accent, Self.menuPickerOnCard), 4.5,
                                    "a menu picker's value in the tint, on a card")
        XCTAssertLessThan(try Self.contrast(Palette.accentSelect, Palette.bg), 4.5, "premise: the fill as text")
        XCTAssertLessThan(try Self.contrast(.white, Palette.accent), 4.5, "premise: white on the tint")
        XCTAssertLessThan(try Self.contrast(Palette.accentSelect, Self.menuPickerOnCard), 4.5,
                          "premise: a menu picker's value in the fill, on a card")
    }

    /// The lines of `source` that make a default or filled button by hand:
    /// the default-action shortcut, or the prominent style. Comments and
    /// string literals don't count, so a doc comment that quotes the code it
    /// explains is no offender.
    static func handMade(in source: String) -> [Int] {
        let code = NoRealDefaultsTests.blankCommentsAndStrings(source)
        return code.components(separatedBy: "\n").enumerated().compactMap { index, line in
            let found = line.contains(".defaultAction") || line.contains("borderedProminent")
                || line.contains("BorderedProminentButtonStyle")
            return found ? index + 1 : nil
        }
    }

    /// The scan finds a default button and a prominent style made by hand,
    /// and passes over the same words in a doc comment, a trailing comment
    /// and a string, and over `defaultButton()` itself.
    func test_the_scan_finds_a_hand_made_default_or_filled_button() {
        let sample = """
            /// Quotes `.keyboardShortcut(.defaultAction)` and `.borderedProminent` in prose.
            Button("Save") {}
                .keyboardShortcut(.defaultAction)
            Button("Get") {}.buttonStyle(.borderedProminent)
            static let style = BorderedProminentButtonStyle()
            Button("Open") {} // not `.keyboardShortcut(.defaultAction)`
            Text(".defaultAction")
            Button("Done") {}.defaultButton()
            Button("Update") {}.buttonStyle(FilledButtonStyle())
            """
        XCTAssertEqual(Self.handMade(in: sample), [3, 4, 5])
    }

    /// Every default button in the app goes through `defaultButton()`, and
    /// every filled one through `FilledButtonStyle`, so each is filled with
    /// `accentSelect`. One made by hand is filled with the app's tint, and
    /// its white title is 2.98:1.
    func test_every_default_and_filled_button_takes_the_fill() throws {
        let sources = try ObservableStoresTests.appSources()
        XCTAssertGreaterThan(sources.count, 50, "premise: the app's sources were found")
        var offenders: [String] = []
        var atHome: [Int] = []
        var defaultButtons = 0
        for (path, source) in sources {
            let lines = Self.handMade(in: source)
            if path.hasSuffix(Self.home) {
                atHome = lines
            } else {
                offenders += lines.map { "\(path):\($0)" }
            }
            defaultButtons += NoRealDefaultsTests.blankCommentsAndStrings(source)
                .components(separatedBy: ".defaultButton(").count - 1
        }
        XCTAssertEqual(atHome.count, 2, "premise: the scan finds defaultButton()'s and FilledButtonStyle's own")
        XCTAssertGreaterThanOrEqual(defaultButtons, 20, "premise: the app's default buttons were found")
        XCTAssertEqual(offenders, [], """
            A default or filled button is made by hand, so it's filled with the app's tint \
            (Palette.accent), and white on it is 2.98:1. Use .defaultButton() for a default \
            button and FilledButtonStyle for a filled one:
            \(offenders.joined(separator: "\n"))
            """)
    }

    /// The controls that can draw a fill under a white glyph, or, a menu
    /// picker, its chosen value as text.
    static let filledControls: Set<String> = ["Toggle", "Picker", "Stepper"]

    /// The picker styles that draw the chosen value as tinted text, by
    /// their `pickerStyle(…)` argument: the menu, which is also macOS's
    /// automatic style, so a picker that names no style (nil) is one.
    static let textPickerStyles: Set<String?> = [nil, ".menu", "MenuPickerStyle()", ".automatic",
                                                 "DefaultPickerStyle()"]

    /// The one modifier `control` takes: `controlText()` for a picker that
    /// draws its chosen value as tinted text, `controlFill()` for every
    /// other toggle, picker and stepper.
    static func wantedTint(_ control: ControlLabelFontScanTests.Control) -> String {
        guard control.name == "Picker" else { return "controlFill()" }
        let style = control.modifiers.last { $0.hasPrefix("pickerStyle(") }
            .map { String($0.dropFirst("pickerStyle(".count).dropLast()) }
        return textPickerStyles.contains(style) ? "controlText()" : "controlFill()"
    }

    /// `source`'s toggles, pickers and steppers that don't take exactly the
    /// one they want of `controlFill()` and `controlText()`: each one's first
    /// line, and the one it wants.
    static func mistinted(in source: String) -> [String] {
        ControlLabelFontScanTests.controls(in: source, named: filledControls).compactMap { control in
            let wanted = wantedTint(control)
            let taken = control.modifiers.filter { $0 == "controlFill()" || $0 == "controlText()" }
            return taken == [wanted] ? nil : "\(control.line) wants .\(wanted)"
        }
    }

    /// The scan finds a toggle, a picker and a stepper without the control
    /// fill, passes over the ones with it wherever it sits in the chain, and
    /// over a doc comment and a view whose name only ends in Toggle. A menu
    /// picker, named or automatic, wants the control text instead; a
    /// segmented picker and a toggle don't; and a picker with both is
    /// found too.
    func test_the_scan_finds_a_toggle_picker_or_stepper_without_its_tint() {
        let sample = """
            /// A doc comment's `Toggle("x", isOn: $y)` is no control.
            Toggle("Dry run", isOn: $dry)
                .font(AppFont.body)
            Toggle("Thin", isOn: $thin).controlFill()
            Picker("Team", selection: $team) { Text("One").tag(1) }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                .controlFill()
            Picker("Level", selection: $level) { Text("One").tag(1) }
                .pickerStyle(.segmented)
            Stepper(value: $n, in: 0...9) { Text("\\(n)") }
            AppUpdatesToggle(store: store)
            Picker("Device", selection: $device) { Text("One").tag(1) }
                .controlFill()
                .labelsHidden()
                .pickerStyle(.menu)
            Picker("TV", selection: $tv) { Text("One").tag(1) }
                .controlText()
                .labelsHidden()
                .pickerStyle(.menu)
            Picker("Store", selection: $store) { Text("One").tag(1) }.controlFill()
            Picker("Country", selection: $country) { Text("One").tag(1) }.controlText().help(note)
            Picker("Mode", selection: $mode) { Text("One").tag(1) }.controlText().pickerStyle(.segmented)
            Picker("Both", selection: $both) { Text("One").tag(1) }.controlFill().controlText()
            Toggle("Text", isOn: $text).controlText()
            """
        XCTAssertEqual(Self.mistinted(in: sample), [
            #"Toggle("Dry run", isOn: $dry) wants .controlFill()"#,
            #"Picker("Level", selection: $level) { Text("One").tag(1) } wants .controlFill()"#,
            #"Stepper(value: $n, in: 0...9) { Text("\(n)") } wants .controlFill()"#,
            #"Picker("Device", selection: $device) { Text("One").tag(1) } wants .controlText()"#,
            #"Picker("Store", selection: $store) { Text("One").tag(1) }.controlFill() wants .controlText()"#,
            #"Picker("Mode", selection: $mode) { Text("One").tag(1) }.controlText().pickerStyle(.segmented) wants .controlFill()"#,
            #"Picker("Both", selection: $both) { Text("One").tag(1) }.controlFill().controlText() wants .controlText()"#,
            #"Toggle("Text", isOn: $text).controlText() wants .controlFill()"#,
        ])
    }

    /// Every toggle, picker and stepper in the app takes exactly one of
    /// `controlFill()` and `controlText()`. A checkbox's tick, a switch's
    /// knob, a radio dot and a segmented selection sit on `accentSelect`,
    /// white at 6.29:1; without it they take the app's tint, and white on
    /// that is 2.98:1. A menu picker draws its chosen value as text in its
    /// tint, which takes the tint itself, `accent`: in the fill it was
    /// 2.57:1 on its card.
    func test_every_toggle_picker_and_stepper_takes_the_control_fill_or_a_menu_picker_the_control_text() throws {
        let sources = try ObservableStoresTests.appSources()
        XCTAssertGreaterThan(sources.count, 50, "premise: the app's sources were found")
        var controls = 0
        var menuPickers = 0
        var mistinted: [String] = []
        for (path, source) in sources {
            let found = ControlLabelFontScanTests.controls(in: source, named: Self.filledControls)
            controls += found.count
            menuPickers += found.filter { Self.wantedTint($0) == "controlText()" }.count
            mistinted += Self.mistinted(in: source).map { "\(path): \($0)" }
        }
        XCTAssertGreaterThanOrEqual(controls, 40, "premise: the app's toggles, pickers and steppers were found")
        XCTAssertGreaterThanOrEqual(menuPickers, 3, "premise: the app's menu pickers were found")
        XCTAssertEqual(mistinted, [], """
            A toggle, picker or stepper doesn't take the one tint it wants. With .controlFill() \
            missing, its fill is the app's tint (Palette.accent), and a white glyph on it is \
            2.98:1. A menu picker (.menu, or no style, which is the menu on macOS) draws its \
            value as text: with .controlFill() it's the fill as text, 2.57:1. Take exactly the \
            one named:
            \(mistinted.joined(separator: "\n"))
            """)
    }

    // MARK: Links

    /// A link: a `Link`, or a button in the link style.
    static func isLink(_ control: ControlLabelFontScanTests.Control) -> Bool {
        control.name == "Link"
            || control.modifiers.contains { $0 == "buttonStyle(.link)" || $0 == "buttonStyle(LinkButtonStyle())" }
    }

    /// The first lines of `source`'s links that don't take `linkText()`.
    static func unthemedLinks(in source: String) -> [String] {
        ControlLabelFontScanTests.controls(in: source, named: ["Link", "Button"])
            .filter { isLink($0) && !$0.modifiers.contains("linkText()") }
            .map(\.line)
    }

    /// The scan finds a `Link` and a link-style button without the link
    /// text, passes over the ones with it wherever it sits in the chain,
    /// and over a doc comment, a string, another button and a
    /// `NavigationLink`.
    func test_the_scan_finds_a_link_without_the_link_text() {
        let sample = #"""
            /// A doc comment's `Link("Docs", destination: url)` is no control.
            Link(Self.linkLabel, destination: Self.keysURL)
                .controlSize(.small)
            Link(FreeSetupStep.linkLabel(for: url), destination: url)
                .linkText()
                .controlSize(.small)
            Button(link.title) { NSWorkspace.shared.open(link.url) }
                .buttonStyle(.link)
                .controlSize(.small)
            Button(other.title) { open(other.url) }.buttonStyle(.link).controlSize(.small).linkText()
            Button("Copy") { copy() }.buttonStyle(.borderless)
            NavigationLink("Next", value: 1)
            Text("Link(\"Docs\", destination: url)")
            """#
        XCTAssertEqual(Self.unthemedLinks(in: sample), [
            "Link(Self.linkLabel, destination: Self.keysURL)",
            "Button(link.title) { NSWorkspace.shared.open(link.url) }",
        ])
    }

    /// Every link in the app takes `linkText()`, so its title is the app's
    /// tint, `accent`, 5.98:1 on the page. SwiftUI draws a `Link` and a
    /// link-style button in the system link blue whatever the tint. Each
    /// `.buttonStyle(.link)` is on a button of its own, where the scan sees
    /// it.
    func test_every_link_takes_the_link_text() throws {
        let sources = try ObservableStoresTests.appSources()
        XCTAssertGreaterThan(sources.count, 50, "premise: the app's sources were found")
        var links = 0
        var linkStyles = 0
        var linkStyledButtons = 0
        var unthemed: [String] = []
        for (path, source) in sources {
            let found = ControlLabelFontScanTests.controls(in: source, named: ["Link", "Button"])
            links += found.filter(Self.isLink).count
            linkStyledButtons += found.filter { $0.name == "Button" && Self.isLink($0) }.count
            let code = NoRealDefaultsTests.blankCommentsAndStrings(source)
            linkStyles += code.components(separatedBy: ".buttonStyle(.link)").count - 1
                + code.components(separatedBy: ".buttonStyle(LinkButtonStyle())").count - 1
            unthemed += Self.unthemedLinks(in: source).map { "\(path): \($0)" }
        }
        XCTAssertGreaterThanOrEqual(links, 3, "premise: the app's links were found")
        XCTAssertEqual(linkStyles, linkStyledButtons, "a .buttonStyle(.link) not on a button of its own")
        XCTAssertEqual(unthemed, [], """
            A link doesn't take .linkText(), so it's drawn in the system link blue: on macOS, \
            SwiftUI's link look ignores the app's tint. Add .linkText():
            \(unthemed.joined(separator: "\n"))
            """)
    }

    /// Drawn, a `Link` and a link-style button are the system link blue
    /// under the app's tint, and the tint with `linkText()`.
    func test_a_link_with_the_link_text_is_drawn_in_the_tint() throws {
        let tint = try AppPageLayoutBTests.drawn(Palette.accent)
        let blue = try AppPageLayoutBTests.drawn(Color(nsColor: .linkColor))
        func distance(_ a: NSColor, _ b: NSColor) -> Double {
            let (r, g, bl) = (a.redComponent - b.redComponent, a.greenComponent - b.greenComponent,
                              a.blueComponent - b.blueComponent)
            return Double(r * r + g * g + bl * bl)
        }
        let url = URL(string: "https://example.invalid")!
        // Large and heavy: enough pixels of the title's own color to count.
        let font = Font.system(size: 48, weight: .black)
        let links: [(String, AnyView, Bool)] = [
            ("a Link", AnyView(Link("WWWW", destination: url).font(font).tint(Palette.accent)), false),
            ("a Link with linkText()", AnyView(Link("WWWW", destination: url).linkText().font(font)
                .tint(Palette.accent)), true),
            ("a link-style button", AnyView(Button("WWWW") {}.buttonStyle(.link).font(font)
                .tint(Palette.accent)), false),
            ("a link-style button with linkText()", AnyView(Button("WWWW") {}.buttonStyle(.link).linkText()
                .font(font).tint(Palette.accent)), true),
        ]
        for (name, view, themed) in links {
            let drawn = try XCTUnwrap(try fill(of: view, minSaturation: 0.25), "\(name) drew nothing colored")
            XCTAssertEqual(distance(drawn, tint) < distance(drawn, blue), themed,
                           "\(name) is drawn in \(themed ? "the tint" : "the link blue"): \(drawn)")
        }
    }

    /// The color most of `view`'s strongly colored pixels are, drawn alone
    /// as the front window's, or nil when it draws none. Colored is at
    /// least `minSaturation`: the tint, a pale purple, is about 0.4 drawn.
    private func fill<V: View>(of view: V, minSaturation: CGFloat = 0.45) throws -> NSColor? {
        let box = hosted(view.padding(8).environment(\.controlActiveState, .key), width: 200)
        settle(box, seconds: 0.2)
        defer { takeDown(box) }
        let content = try XCTUnwrap(box.window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        var counts: [Int: (count: Int, color: NSColor)] = [:]
        for x in 0..<picture.pixelsWide {
            for y in 0..<picture.pixelsHigh {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      color.saturationComponent > minSaturation, color.brightnessComponent > 0.3 else { continue }
                let key = Int(color.redComponent * 31) << 10 | Int(color.greenComponent * 31) << 5
                    | Int(color.blueComponent * 31)
                counts[key] = (count: (counts[key]?.count ?? 0) + 1, color: color)
            }
        }
        guard let top = counts.values.max(by: { $0.count < $1.count }), top.count > 50 else { return nil }
        return top.color
    }

    /// Drawn under the app's tint, a default button and a filled one are
    /// filled with `accentSelect`: nearer it than the tint. So are a checked
    /// checkbox, a switch that's on and a segmented picker's selection, each
    /// one that this run draws with a fill. Skips when neither button draws
    /// a fill (the test host isn't the active app).
    func test_default_and_filled_buttons_and_controls_are_filled_with_the_darker_purple() throws {
        let want = try AppPageLayoutBTests.drawn(Palette.accentSelect)
        let tint = try AppPageLayoutBTests.drawn(Palette.accent)
        func distance(_ a: NSColor, _ b: NSColor) -> Double {
            let (r, g, bl) = (a.redComponent - b.redComponent, a.greenComponent - b.greenComponent,
                              a.blueComponent - b.blueComponent)
            return Double(r * r + g * g + bl * bl)
        }
        let buttons: [(String, AnyView)] = [
            ("a default button", AnyView(Button("Save") {}.defaultButton().tint(Palette.accent))),
            ("a filled button", AnyView(Button("Get") {}.buttonStyle(FilledButtonStyle()).tint(Palette.accent))),
        ]
        for (name, view) in buttons {
            guard let drawn = try fill(of: view) else {
                throw XCTSkip("this run draws \(name) without a fill: the test host isn't the active app")
            }
            XCTAssertLessThan(distance(drawn, want), distance(drawn, tint),
                              "\(name) is filled with accentSelect, not the tint: \(drawn)")
        }
        let controls: [(String, AnyView)] = [
            ("a checked checkbox", AnyView(Toggle("On", isOn: .constant(true)).controlFill()
                .toggleStyle(.checkbox).tint(Palette.accent))),
            ("a switch that's on", AnyView(Toggle("On", isOn: .constant(true)).controlFill()
                .toggleStyle(.switch).tint(Palette.accent))),
            ("a segmented picker", AnyView(Picker("Pick", selection: .constant(1)) {
                Text("One").tag(1)
                Text("Two").tag(2)
            }.controlFill().pickerStyle(.segmented).labelsHidden().tint(Palette.accent))),
        ]
        for (name, view) in controls {
            // A control this run draws with no colored fill has none to check.
            guard let drawn = try fill(of: view) else { continue }
            XCTAssertLessThan(distance(drawn, want), distance(drawn, tint),
                              "\(name) is filled with accentSelect, not the tint: \(drawn)")
        }
    }
}
