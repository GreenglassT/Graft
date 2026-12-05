import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// The update UI on screen: hosted views, read through the accessibility
/// tree, and the views that compose them. Each on-screen test skips in its
/// first line when macOS isn't serving the tree.
@MainActor
final class AppUpdateViewsTests: XCTestCase {
    private typealias F = UpdatePlanFixture

    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    private func stale(_ app: String = "example") -> DeliveryStateRecord {
        DeliveryStateRecord(app: app, kind: .stale, summary: "Something changed.", reasons: [], pushedAt: nil)
    }

    private func nodes<V: View>(_ view: V, width: CGFloat = 520) throws -> [AccessibilityTree.Node] {
        let h = hosted(view, width: width)
        settle(h)
        return try AccessibilityTree.nodes(in: h.window)
    }

    /// A stand-in `graft`: `quick` for the quick plan, `full` for the full
    /// one, `list` for `--list`, and `run` for anything else, after
    /// `runFirst`.
    private func fakeCLI(quick: String = "", full: String = "", list: String = "", run: String = "",
                         runFirst: String = ":") throws -> ScriptCLI {
        try ScriptCLI("""
        case "$*" in
        *--quick*)
        cat <<'EOF'
        \(quick)
        EOF
        ;;
        *--plan*)
        cat <<'EOF'
        \(full)
        EOF
        ;;
        *--list*)
        cat <<'EOF'
        \(list)
        EOF
        ;;
        *)
        \(runFirst)
        cat <<'EOF'
        \(run)
        EOF
        ;;
        esac
        """, test: self)
    }

    /// A store and its `ConfigStore` over `cli`, with a throwaway defaults
    /// suite and a hold that does nothing.
    private func stores(_ cli: ScriptCLI, checkApps: Bool = true) throws -> (AppUpdatesStore, ConfigStore) {
        let name = "AppUpdateViewsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        defaults.set(checkApps, forKey: AppUpdatesStore.Key.check)
        let hold = TerminationHold(control: InertControl())
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: hold)
        let store = AppUpdatesStore(runner: cli.runner, config: config, defaults: defaults, now: Date.init, hold: hold)
        return (store, config)
    }

    // MARK: The sidebar

    func test_a_row_with_an_update_shows_the_chip_in_place_of_the_dot() throws {
        try AccessibilityTree.requireServed()
        let row = AppSidebarRow(app: F.appRecord("example", displayName: "Example+"), state: stale(),
                                isSelected: false, artwork: nil, update: F.plan(F.app("example")))

        let found = try nodes(row, width: 260)

        let chip = try XCTUnwrap(found.first { $0.name == AppUpdateText.badgeLabel }, "VoiceOver's words for the chip")
        XCTAssertEqual(chip.help, "Update available: the latest build isn't on Example iPhone yet",
                       "its tooltip names the device")
        XCTAssertFalse(found.contains { $0.name == DeliveryKind.stale.markLabel }, "one mark per row")
    }

    /// The chip reads "Update", whole, in the real sidebar at its 260 pt
    /// width (2.4), beside a name long enough to be cut: the name gives the
    /// width, the chip doesn't.
    func test_the_update_chip_is_laid_out_whole_in_the_260pt_sidebar() async throws {
        try AccessibilityTree.requireServed()
        let long = "A very long app name that cannot fit in the sidebar"
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]), list: F.appLine("example", displayName: long))
        let (appUpdates, config) = try stores(cli)
        _ = try await config.loadApps()
        XCTAssertEqual(config.apps.first?.shownName, long, "premise: the long name reached the list")
        await appUpdates.checkIfDue()
        let h = hosted(SidebarHarness(config: config, appUpdates: appUpdates), size: NSSize(width: 700, height: 600))
        settle(h)

        let nodes = try AccessibilityTree.nodes(in: h.window)
        let chip = try XCTUnwrap(nodes.first { $0.name == AppUpdateText.badgeLabel }, "the chip is drawn")
        let frame = try XCTUnwrap(Self.frame(of: chip), "the chip's frame")
        let needed = (AppUpdateText.badge as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        XCTAssertGreaterThanOrEqual(frame.width + 0.5, needed + 12, "\"Update\" was cut to \(frame.width) pt")
        XCTAssertLessThanOrEqual(frame.maxX, 260 + 1, "the chip runs past the 260 pt sidebar")
        // The name gave the width, and doesn't run under the chip.
        let name = try XCTUnwrap(nodes.first { ($0.value as? String)?.hasPrefix("A very long app name") == true },
                                 "the name is drawn")
        let nameFrame = try XCTUnwrap(Self.frame(of: name))
        XCTAssertLessThanOrEqual(nameFrame.maxX, frame.minX + 0.5, "the name runs under the chip")
        XCTAssertGreaterThan(nameFrame.width, 40, "the name kept some room")
    }

    /// An element's frame on screen, off the accessibility tree.
    private static func frame(of node: AccessibilityTree.Node) -> CGRect? {
        let element = node.element
        return AccessibilityTree.offMain { () -> CGRect? in
            guard let size = AccessibilityTree.attribute(element, kAXSizeAttribute),
                  let origin = AccessibilityTree.attribute(element, kAXPositionAttribute),
                  CFGetTypeID(size) == AXValueGetTypeID(), CFGetTypeID(origin) == AXValueGetTypeID()
            else { return nil }
            var s = CGSize.zero, o = CGPoint.zero
            AXValueGetValue(size as! AXValue, .cgSize, &s)
            AXValueGetValue(origin as! AXValue, .cgPoint, &o)
            return CGRect(origin: o, size: s)
        } ?? nil
    }

    /// VoiceOver's words for the row's delivery dot (2.3.2): what it means,
    /// as a shape alone has none.
    func test_the_rows_delivery_dot_says_what_it_means() throws {
        try AccessibilityTree.requireServed()
        let row = AppSidebarRow(app: F.appRecord("example", displayName: "Example+"), state: stale(),
                                isSelected: false, artwork: nil, update: nil)

        let found = try nodes(row, width: 260)

        let dot = try XCTUnwrap(found.first { $0.name == DeliveryKind.stale.markLabel }, "\(found.map(\.name))")
        XCTAssertEqual(dot.help, "Something changed.", "its tooltip is still the CLI's sentence")
    }

    /// The LiveContainer chip says "LiveContainer" to VoiceOver, not "L C"
    /// (2.3.2).
    func test_the_livecontainer_chip_says_livecontainer() throws {
        try AccessibilityTree.requireServed()
        let row = AppSidebarRow(app: F.appRecord("example", displayName: "Example+"), state: nil,
                                isSelected: false, artwork: nil, update: nil)

        let found = try nodes(row, width: 260)

        XCTAssertTrue(found.contains { $0.name == "LiveContainer" }, "\(found.map(\.name))")
        XCTAssertFalse(found.contains { $0.name == "LC" }, "read as \"L C\"")
    }

    /// An app not sent to a device yet has no mark at all (2.3.2): every app
    /// starts there.
    func test_a_row_not_sent_to_a_device_yet_has_no_dot() throws {
        try AccessibilityTree.requireServed()
        let never = DeliveryStateRecord(app: "example", kind: .never,
                                        summary: "Not sent to a device yet.",
                                        reasons: [], pushedAt: nil)
        let row = AppSidebarRow(app: F.appRecord("example", displayName: "Example+"), state: never,
                                isSelected: false, artwork: nil, update: nil)

        let found = try nodes(row, width: 260)

        XCTAssertFalse(found.contains { $0.name == DeliveryKind.never.markLabel }, "\(found.map(\.name))")
        XCTAssertFalse(found.contains { $0.help == never.summary }, "no dot carrying its sentence")
    }

    func test_a_row_with_nothing_to_update_has_no_glyph() throws {
        try AccessibilityTree.requireServed()
        let row = AppSidebarRow(app: F.appRecord("example", displayName: "Example+"), state: stale(),
                                isSelected: false, artwork: nil,
                                update: F.plan(F.app("example", install: false, nothingToDo: true)))

        XCTAssertFalse(try nodes(row, width: 260).contains { $0.name == AppUpdateText.badgeLabel })
    }

    func test_update_all_shows_for_two_or_more_apps() {
        XCTAssertFalse(SidebarView.showsUpdateAll(count: 1))
        XCTAssertTrue(SidebarView.showsUpdateAll(count: 2))
    }

    private struct SidebarHarness: View {
        @ObservedObject var config: ConfigStore
        @PassedThrough var appUpdates: AppUpdatesStore
        /// Handed on, not observed, as `ContentView` hands it on: the
        /// sidebar must observe it itself.
        @PassedThrough var jit: JITStore? = nil
        @State var selection: SidebarItem?

        var body: some View {
            NavigationSplitView {
                SidebarView(
                    store: config, selection: $selection,
                    artwork: ArtworkStore(runner: config.runner), devices: DevicesStore(runner: config.runner),
                    appStore: AppStoreStore(runner: config.runner, shell: NoAdminShell()),
                    appUpdates: appUpdates, jit: jit
                )
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
            } detail: {
                Text("detail")
            }
        }
    }

    /// Composition (review S10): the sidebar reads the store's plans in its
    /// own order, marks and offers Update All for the apps Update can do
    /// something for now (not one waiting for a device, spec §11.3), and
    /// Update All opens the confirmation for them.
    func test_the_sidebar_offers_update_all_for_the_apps_with_an_update_and_opens_the_confirmation() async throws {
        try AccessibilityTree.requireServed()
        let cli = try fakeCLI(
            quick: F.planLine([F.app("example"), F.app("bravo", tweaks: [F.tweak("a.deb")]),
                               F.app("charlie", to: "2.0", waiting: F.notConnected("Example iPad")),
                               F.app("delta", install: false, nothingToDo: true)]),
            list: [F.appLine("example"), F.appLine("bravo"), F.appLine("charlie"), F.appLine("delta")]
                .joined(separator: "\n")
        )
        let (appUpdates, config) = try stores(cli)
        _ = try await config.loadApps()
        await appUpdates.checkIfDue()
        let h = hosted(SidebarHarness(config: config, appUpdates: appUpdates), size: NSSize(width: 700, height: 600))
        settle(h)

        XCTAssertEqual(try AccessibilityTree.nodes(in: h.window).filter { $0.name == AppUpdateText.badgeLabel }.count, 2)
        try clickButton(named: "Update All (2)", in: h.window)
        settle(h, seconds: 0.2)

        XCTAssertEqual(appUpdates.sheet, .confirm)
        XCTAssertEqual(appUpdates.confirmation?.apps, ["bravo", "example"], "sidebar order")
    }

    /// A stand-in `--jit`, waiting for the app to ask until a Stop; a
    /// `--jit-check` answers nothing.
    private func jitStore() throws -> JITStore {
        let cli = try ScriptCLI("""
            case "$*" in *--jit-check*) exit 0 ;; esac
            trap 'kill $! 2>/dev/null; exit 143' TERM
            echo '{"type":"jit-waiting","for":"request"}'
            /bin/sleep 30 & wait $!
            """, test: self)
        return JITStore(runner: cli.runner, hold: TerminationHold(control: InertControl()), stopGrace: 1,
                        announce: { _ in })
    }

    /// The release review: Update All waits while an app it covers is open
    /// with JIT, saying why, and follows the session as it starts and as it
    /// ends; the sidebar observes the JIT store, which `appUpdates` doesn't
    /// republish.
    func test_update_all_follows_an_open_with_jit_session_as_it_starts_and_ends() async throws {
        try AccessibilityTree.requireServed()
        let cli = try fakeCLI(
            quick: F.planLine([F.app("example"), F.app("bravo", tweaks: [F.tweak("a.deb")])]),
            list: [F.appLine("example"), F.appLine("bravo")].joined(separator: "\n")
        )
        let (appUpdates, config) = try stores(cli)
        _ = try await config.loadApps()
        await appUpdates.checkIfDue()
        let jit = try jitStore()
        appUpdates.jit = jit
        let h = hosted(SidebarHarness(config: config, appUpdates: appUpdates, jit: jit),
                       size: NSSize(width: 700, height: 600))
        settle(h)
        func updateAll() throws -> AccessibilityTree.Node? {
            try AccessibilityTree.nodes(in: h.window).first { $0.role == kAXButtonRole && $0.name == "Update All (2)" }
        }
        XCTAssertEqual(try updateAll()?.enabled, true, "premise: Update All, ready")

        XCTAssertTrue(jit.start(app: "example", appName: "Example", device: try JITStoreTests.device(),
                                livecontainer: false))
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        settle(h)
        let waiting = try XCTUnwrap(try updateAll(), "Update All went")
        XCTAssertEqual(waiting.enabled, false, "it waits while example is open with JIT")
        XCTAssertEqual(waiting.help, JITStore.buildWait(appName: "Example", running: true))

        jit.quitStop()
        await jit.waitForEnd()
        settle(h)
        XCTAssertEqual(try updateAll()?.enabled, true, "it doesn't wait once the session ended")
    }

    /// With the switch off, the sidebar still offers the check by hand, which
    /// runs the quick plan (spec §11.4).
    func test_with_the_switch_off_the_sidebar_offers_check_for_updates_now() async throws {
        try AccessibilityTree.requireServed()
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]), list: F.appLine("example"))
        let (appUpdates, config) = try stores(cli, checkApps: false)
        _ = try await config.loadApps()
        let h = hosted(SidebarHarness(config: config, appUpdates: appUpdates), size: NSSize(width: 700, height: 600))
        settle(h)

        try clickButton(named: AppUpdateText.checkNow, in: h.window)

        await eventually { cli.argv().contains("--json --update --all --plan --quick") }
        await eventually { appUpdates.plans["example"] != nil }
    }

    // MARK: The app pane

    func test_the_pane_line_says_what_is_due_with_its_button() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example", to: "2026.47.0",
                                                                     tweaks: [F.tweak("a.deb")]))))

        let found = try nodes(AppUpdateLine(line: line, isBusy: false, help: "where it goes") {})

        XCTAssertTrue(found.contains { ($0.value as? String) == "Update available: App Store 2026.47.0 · 1 tweak" })
        let button = try XCTUnwrap(found.first { $0.role == kAXButtonRole && $0.name == "Update & Install" })
        XCTAssertEqual(button.enabled, true)
        XCTAssertEqual(button.help, "where it goes")
    }

    /// A device block is a note, and Update stays offered (review S3).
    func test_a_blocked_app_shows_its_reason_and_keeps_its_button() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0",
                                                                     blocked: "Example iPad isn't connected"))))

        let found = try nodes(AppUpdateLine(line: line, isBusy: false) {})

        XCTAssertTrue(found.contains { ($0.value as? String) == "Example iPad isn't connected" })
        XCTAssertEqual(found.filter { $0.role == kAXButtonRole }.map(\.name), ["Update & Install"])
    }

    /// Work waiting for a device (spec §11.3): its sentence, a menu that
    /// holds Stop updating, and no Update button, as nothing could run.
    func test_a_waiting_device_shows_its_sentence_and_a_menu_and_no_button() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example", targets: [
            F.target("Example iPhone", install: false),
            F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
        ])), title: "Example+"))

        let found = try nodes(AppUpdateLine(line: line, isBusy: false) {})

        XCTAssertTrue(found.contains { ($0.value as? String) == F.notConnected("Example iPad") })
        XCTAssertNotNil(found.first { $0.name == AppUpdateText.waitingMenuName(device: "Example iPad") }, "its menu")
        XCTAssertEqual(found.filter { $0.role == kAXButtonRole }.map(\.name), [], "nothing can run")
    }

    /// The devices a new build installs on are named under the headline.
    func test_the_line_names_the_devices_it_installs_on() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Spare iPhone", udid: F.spare),
        ]))))

        let found = try nodes(AppUpdateLine(line: line, isBusy: false) {})

        XCTAssertTrue(found.contains { ($0.value as? String) == "Installs on Example iPhone and Spare iPhone" })
        XCTAssertNotNil(found.first { $0.role == kAXButtonRole && $0.name == "Update & Install" })
    }

    func test_intel_shows_the_newer_version_with_no_button_for_it() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app(
            "example", to: "2026.47.0", skipped: CLIContract.Update.needsAppleSilicon, install: false,
            nothingToDo: true))))

        let found = try nodes(AppUpdateLine(line: line, isBusy: false) {})

        XCTAssertTrue(found.contains { ($0.value as? String) == AppUpdateText.intelNote(version: "2026.47.0") })
        XCTAssertEqual(found.filter { $0.role == kAXButtonRole }.map(\.name), [])
    }

    func test_while_busy_the_button_waits() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example"))))

        let button = try XCTUnwrap(try nodes(AppUpdateLine(line: line, isBusy: true) {})
            .first { $0.role == kAXButtonRole })

        XCTAssertEqual(button.name, "Install Update")
        XCTAssertEqual(button.enabled, false)
    }

    /// Review S9: the button waits for the busy slot, and for this app's own
    /// Get, an update of a tweak it uses, and a build refusal.
    func test_the_panes_update_waits_for_what_stands_in_its_way() {
        XCTAssertFalse(AppDetailView.updateIsBusy(busy: false, getting: false, updatingTweak: false, refused: false))
        XCTAssertTrue(AppDetailView.updateIsBusy(busy: true, getting: false, updatingTweak: false, refused: false))
        XCTAssertTrue(AppDetailView.updateIsBusy(busy: false, getting: true, updatingTweak: false, refused: false))
        XCTAssertTrue(AppDetailView.updateIsBusy(busy: false, getting: false, updatingTweak: true, refused: false))
        XCTAssertTrue(AppDetailView.updateIsBusy(busy: false, getting: false, updatingTweak: false, refused: true))
        XCTAssertTrue(AppDetailView.updateIsBusy(busy: false, getting: false, updatingTweak: false, refused: false,
                                                 setUp: true), "B5: the get would fail before the App Store's setup")
        XCTAssertTrue(AppDetailView.updateIsBusy(busy: false, getting: false, updatingTweak: false, refused: false,
                                                 openWithJIT: true), "J3: the install would close it")
    }

    private func detail(_ app: AppRecord, config: ConfigStore, appUpdates: AppUpdatesStore,
                        jit: JITStore? = nil) -> some View {
        let runner = config.runner
        return AppDetailView(
            app: app, runner: runner, store: config,
            artwork: ArtworkStore(runner: runner), devices: DevicesStore(runner: runner),
            tweaksStore: TweaksStore(runner: runner), staged: StagedIPAStore(runner: runner),
            appStore: AppStoreStore(runner: runner, shell: NoAdminShell()),
            liveContainer: LiveContainerStore(runner: runner), settings: SettingsStore(runner: runner),
            showSettings: {}, playCover: .inert, appUpdates: appUpdates, jit: jit
        )
    }

    /// J3 (the release review): Update & Install waits while its app is
    /// open with JIT, with Build & Install's words: the install would close
    /// it. It used to open its confirmation, and refuse only after the plan
    /// loaded.
    func test_update_and_install_waits_while_its_app_is_open_with_jit() async throws {
        try AccessibilityTree.requireServed()
        let cli = try fakeCLI(quick: F.planLine([F.app("example", to: "2026.47.0")]))
        let (appUpdates, config) = try stores(cli)
        await appUpdates.checkIfDue()
        let app = F.appRecord("example")
        let jit = try jitStore()
        let h = hosted(detail(app, config: config, appUpdates: appUpdates, jit: jit),
                       size: NSSize(width: 900, height: 700))
        settle(h)
        func button(_ name: String) throws -> AccessibilityTree.Node? {
            try AccessibilityTree.nodes(in: h.window).first { $0.role == kAXButtonRole && $0.name == name }
        }
        XCTAssertEqual(try button("Update & Install")?.enabled, true, "premise")

        XCTAssertTrue(jit.start(app: "example", appName: app.shownName, device: try JITStoreTests.device(),
                                livecontainer: true))
        jit.hide()
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        settle(h)
        let update = try XCTUnwrap(try button("Update & Install"))
        XCTAssertEqual(update.enabled, false)
        XCTAssertEqual(update.help, JITStore.buildWait(appName: app.shownName, running: true))
        XCTAssertNil(appUpdates.confirmation)

        jit.quitStop()
        await jit.waitForEnd()
        settle(h)
        XCTAssertEqual(try button("Update & Install")?.enabled, true, "it doesn't wait once the session ended")
    }

    /// Composition (review S10): the pane reads its app's plan from the store,
    /// shows its line with its button, and the button waits while the busy
    /// slot is held (here by an update of another app).
    func test_the_pane_shows_its_apps_update_line_and_waits_while_busy() async throws {
        try AccessibilityTree.requireServed()
        let cli = try fakeCLI(quick: F.planLine([F.app("example", to: "2026.47.0")]))
        let (appUpdates, config) = try stores(cli)
        await appUpdates.checkIfDue()
        let h = hosted(detail(F.appRecord("example"), config: config, appUpdates: appUpdates),
                       size: NSSize(width: 900, height: 700))
        settle(h)

        var found = try AccessibilityTree.nodes(in: h.window)
        XCTAssertTrue(found.contains { ($0.value as? String) == "Update available: App Store 2026.47.0" })
        XCTAssertEqual(found.first { $0.role == kAXButtonRole && $0.name == "Update & Install" }?.enabled, true)

        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]))
        settle(h)
        found = try AccessibilityTree.nodes(in: h.window)
        XCTAssertEqual(found.first { $0.role == kAXButtonRole && $0.name == "Update & Install" }?.enabled, false)
        XCTAssertEqual(found.first { $0.role == kAXButtonRole && $0.name == "Build & Install" }?.enabled, false,
                       "Build & Install waits for an update of any app")
        config.endUpdate()
    }

    /// Composition: the pane passes its app's waiting devices on, and says
    /// when Stop updating was refused.
    func test_the_pane_shows_a_waiting_device_and_a_refused_stop_updating() async throws {
        try AccessibilityTree.requireServed()
        let cli = try fakeCLI(
            quick: F.planLine([F.app("example", to: "2.0", targets: [
                F.target("Example iPhone"), F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
            ])]),
            runFirst: "echo \"error: example isn't on that device\" >&2; exit 2"
        )
        let (appUpdates, config) = try stores(cli)
        await appUpdates.checkIfDue()
        let h = hosted(detail(F.appRecord("example"), config: config, appUpdates: appUpdates),
                       size: NSSize(width: 900, height: 700))
        settle(h)

        var found = try AccessibilityTree.nodes(in: h.window)
        XCTAssertTrue(found.contains { ($0.value as? String) == F.notConnected("Example iPad") })
        XCTAssertNotNil(found.first { $0.name == AppUpdateText.waitingMenuName(device: "Example iPad") })

        await appUpdates.dropTarget(app: "example", udid: F.pad)
        settle(h)
        found = try AccessibilityTree.nodes(in: h.window)
        XCTAssertTrue(found.contains { ($0.value as? String)?.contains("isn't on that device") == true },
                      "the refusal, under the line")
    }

    private static let appLine = #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"Example+","delivery":"livecontainer","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#

    private static func deviceLine(_ udid: String, _ name: String, isDefault: Bool = false) -> String {
        #"{"type":"device","udid":"\#(udid)","name":"\#(name)","model":"iPad13,16","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345","livecontainer_known":true,"is_default":\#(isDefault)}"#
    }

    /// example's pane with its update line: the quick plan offers an
    /// install on the iPad after a Re-install of an older build there (spec
    /// §11.1), the iPhone being current. `devices` is what `--devices`
    /// listed.
    private func offeredPane(devices lines: [String], jit: JITStore? = nil) async throws
        -> (Hosted, ConfigStore, ScriptCLI) {
        let plan = F.planLine([F.app("example", targets: [
            F.target("Example iPhone", install: false),
            F.target("Example iPad", udid: F.pad, install: false, installSkipped: "Re-installed an older build",
                     manualInstall: true),
        ])])
        let cli = try ScriptCLI("""
        case " $* " in
          *" --list "*) printf '%s\\n' '\(Self.appLine)' ;;
          *" --quick "*) printf '%s\\n' '\(plan)' ;;
        esac
        exit 0
        """, test: self)
        let (appUpdates, config) = try stores(cli)
        config.postNote = { _ in }
        let apps = try await config.loadApps()
        let app = try XCTUnwrap(apps.first)
        await appUpdates.checkIfDue()
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let devices = DevicesStore(runner: sh)
        let listing = (lines + [#"{"type":"devices-end","count":\#(lines.count),"failed":0}"#])
            .map { "'\($0)'" }.joined(separator: " ")
        _ = try await devices.load(argsOverride: ["-c", "printf '%s\\n' \(listing)"])
        let view = AppDetailView(
            app: app, runner: cli.runner, store: config,
            artwork: ArtworkStore(runner: sh), devices: devices,
            tweaksStore: TweaksStore(runner: sh), staged: StagedIPAStore(runner: sh),
            appStore: AppStoreStore(runner: sh, shell: NoAdminShell()),
            liveContainer: LiveContainerStore(runner: sh), settings: SettingsStore(runner: sh),
            showSettings: {}, playCover: .inert, appUpdates: appUpdates, jit: jit
        )
        let h = hosted(view, size: NSSize(width: 1000, height: 1000))
        settle(h)
        return (h, config, cli)
    }

    /// A build's argv: `--json`, its options (a pick's `--device <udid>`),
    /// then the app: no other verb.
    private static func isBuild(_ argv: String) -> Bool {
        let words = argv.split(separator: " ")
        return words.last == "example"
            && words.dropLast().allSatisfy { $0 == "--json" || $0 == "--device" || !$0.hasPrefix("--") }
    }

    /// J3 (the release review): an offered Install Update waits while its
    /// app is open with JIT, with Build & Install's words.
    func test_an_offered_install_waits_while_its_app_is_open_with_jit() async throws {
        try AccessibilityTree.requireServed()
        let jit = try jitStore()
        let (h, config, cli) = try await offeredPane(devices: [
            Self.deviceLine(F.phone, "Example iPhone", isDefault: true), Self.deviceLine(F.pad, "Example iPad"),
        ], jit: jit)
        func install() throws -> AccessibilityTree.Node? {
            try AccessibilityTree.nodes(in: h.window).first { $0.role == kAXButtonRole && $0.name == "Install Update" }
        }
        XCTAssertEqual(try install()?.enabled, true, "premise")

        XCTAssertTrue(jit.start(app: "example", appName: "Example+", device: try JITStoreTests.device(),
                                livecontainer: true))
        jit.hide()
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        settle(h)
        let waiting = try XCTUnwrap(try install())
        XCTAssertEqual(waiting.enabled, false)
        XCTAssertEqual(waiting.help, JITStore.buildWait(appName: "Example+", running: true))
        XCTAssertFalse(cli.argv().contains(where: Self.isBuild))
        XCTAssertNil(config.devicePick(for: "example"))

        jit.quitStop()
        await jit.waitForEnd()
    }

    /// J3 (the release review): a press that reaches Install Update before
    /// the pane redrew for a session, the button still enabled, is refused
    /// by the build's own start (`startBuild`): no build, and no pick of
    /// the device it offered. The session is drawn first with nothing
    /// running; then its task (unpublished) is set, so the pane doesn't
    /// redraw before the click, as a press that beats the redraw finds it.
    func test_an_install_update_that_beats_the_redraw_for_a_session_is_refused() async throws {
        try AccessibilityTree.requireServed()
        let jit = try jitStore()
        let (h, config, cli) = try await offeredPane(devices: [
            Self.deviceLine(F.phone, "Example iPhone", isDefault: true), Self.deviceLine(F.pad, "Example iPad"),
        ], jit: jit)
        var session = JITStore.Session(key: .init(app: "example", udid: JITStoreTests.udid), appName: "Example+",
                                       deviceName: "Example iPhone", livecontainer: true)
        session.phase = .waiting
        jit.session = session
        settle(h, seconds: 1)
        let node = try XCTUnwrap(try AccessibilityTree.nodes(in: h.window)
            .first { $0.role == kAXButtonRole && $0.name == "Install Update" })
        XCTAssertEqual(node.enabled, true, "premise: nothing runs yet, so the button is ready")
        let element = node.element
        let frame = try XCTUnwrap(AccessibilityTree.offMain { () -> CGRect? in
            guard let position = AccessibilityTree.attribute(element, kAXPositionAttribute),
                  let size = AccessibilityTree.attribute(element, kAXSizeAttribute) else { return nil }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return CGRect(origin: origin, size: extent)
        } ?? nil, "Install Update has no frame")
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0

        jit.runTask = Task {}
        defer {
            jit.runTask = nil
            jit.session = nil
        }
        XCTAssertTrue(jit.isRunning(app: "example"), "premise: it runs now")
        click(at: NSPoint(x: frame.midX - h.window.frame.minX,
                          y: (primaryHeight - frame.midY) - h.window.frame.minY), in: h.window)

        XCTAssertNil(config.buildingApp, "no build started")
        XCTAssertNil(config.devicePick(for: "example"), "nor was its device picked")
        settle(h)
        XCTAssertFalse(cli.argv().contains(where: Self.isBuild))
    }

    /// An install offered after a Re-install of an older build (spec §11.1)
    /// is a Build & Install to the device it names, here the iPad, not to the
    /// bar's device (the default iPhone): its press picks the iPad for that
    /// build, which carries it as `--device`.
    func test_an_offered_install_builds_for_the_device_it_names() async throws {
        try AccessibilityTree.requireServed()
        let (h, config, cli) = try await offeredPane(devices: [
            Self.deviceLine(F.phone, "Example iPhone", isDefault: true), Self.deviceLine(F.pad, "Example iPad"),
        ])
        XCTAssertNil(config.devicePick(for: "example"), "premise: nothing picked, so the bar's device is the iPhone")

        try clickButton(named: "Install Update", in: h.window)

        var build: String?
        await eventually({
            build = cli.argv().first(where: Self.isBuild)
            return build != nil
        }, "Install Update never started a build")
        XCTAssertEqual(build, "--json --device \(F.pad) example")
    }

    /// Its device unplugged, the offered install waits, saying so, rather
    /// than going to the device that is connected, which the app was never
    /// on (review part 2, 3B).
    func test_an_offered_install_waits_while_its_device_is_unplugged() async throws {
        try AccessibilityTree.requireServed()
        let (h, config, _) = try await offeredPane(devices: [Self.deviceLine(F.spare, "Spare iPhone")])

        let button = try XCTUnwrap(try AccessibilityTree.nodes(in: h.window)
            .first { $0.role == kAXButtonRole && $0.name == "Install Update" })
        XCTAssertEqual(button.enabled, false)
        XCTAssertEqual(button.help, "Example iPad isn't connected. Connect it to install the update there.")
        XCTAssertNil(config.devicePick(for: "example"))
    }

    /// The offered install's block, in words (spec §11.1, review part 2,
    /// 3B): its device unplugged says so; a device that can take the build
    /// blocks nothing.
    func test_an_offered_installs_block_says_its_device_isnt_connected() {
        XCTAssertEqual(AppDetailView.offeredBlock(.overrideMissing(udid: F.pad, name: "Example iPad"),
                                                  device: "Example iPad"),
                       "Example iPad isn't connected. Connect it to install the update there.")
        XCTAssertNil(AppDetailView.offeredBlock(.thisBuild(name: "Example iPad", mode: "LiveContainer",
                                                           then: BuildTargetBar.askEachTime), device: "Example iPad"))
        let missing = BuildTarget.liveContainerMissing(name: "Example iPad", udid: F.pad, kind: "iPad")
        XCTAssertEqual(AppDetailView.offeredBlock(missing, device: "Example iPad"),
                       BuildTargetBar.explanation(for: missing))
    }

    // MARK: The sheet

    private func sheetNodes(_ store: AppUpdatesStore, names: [String: String] = [:]) throws -> [AccessibilityTree.Node] {
        let h = hosted(AppUpdatesSheet(store: store, names: names), width: 520)
        settle(h)
        return try AccessibilityTree.nodes(in: h.window)
    }

    func test_the_confirmation_lists_each_app_with_the_import_note_and_the_shared_tweak_toggle() async throws {
        try AccessibilityTree.requireServed()
        let full = F.planLine([
            F.app("example", displayName: "Example+", to: "2.0",
                  tweaks: [F.tweak("a-tweak.deb", name: "A Tweak", also: ["bravo"])], readiness: "checked"),
            F.app("delta", blocked: "Developer Mode is off on Example iPad", readiness: "checked"),
        ], quick: false)
        let (store, _) = try stores(try fakeCLI(full: full))
        store.openConfirmation(apps: ["example", "delta"])
        await eventually { store.confirmation?.plan != nil }

        let nodes = try sheetNodes(store, names: ["bravo": "Bravo"])

        let texts = nodes.compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("App Store 1.0 → 2.0"))
        XCTAssertTrue(texts.contains("A Tweak 1.0 → 1.1 from repo.example.com"), "and where it comes from")
        XCTAssertTrue(texts.contains("Example+ → Example iPhone via LiveContainer"), "its device")
        XCTAssertTrue(texts.contains(AppUpdateText.importNote(device: "Example iPhone")))
        XCTAssertTrue(texts.contains("also used by Bravo: it will need an install afterward"))
        XCTAssertTrue(texts.contains("Developer Mode is off on Example iPad"))
        let toggle = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole })
        XCTAssertEqual(toggle.name, "Also install Bravo now")
        XCTAssertEqual((toggle.value as? NSNumber)?.boolValue, false, "off by default")
        XCTAssertNotNil(nodes.first { $0.role == kAXButtonRole && $0.name == "Update" && $0.enabled == true },
                        "one app ready: Update")
        XCTAssertNotNil(nodes.first { $0.role == kAXButtonRole && $0.name == "Cancel" })
    }

    /// A tweak update whose source isn't verified (2.3.1 A1): where it comes
    /// from, why, and its own "Trust this source", off, so Update waits for it.
    func test_an_unverified_tweak_has_its_reason_and_a_trust_toggle_off_by_default() async throws {
        try AccessibilityTree.requireServed()
        let full = F.planLine([
            F.app("example", displayName: "Example+",
                  tweaks: [F.tweak("a-tweak.deb", name: "A Tweak", verified: false,
                                   reason: "source unknown: https://repo.example.com")],
                  install: false, readiness: "checked"),
        ], quick: false)
        let (store, _) = try stores(try fakeCLI(full: full))
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }

        var nodes = try sheetNodes(store)

        let texts = nodes.compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("A Tweak 1.0 → 1.1 from repo.example.com"))
        XCTAssertTrue(texts.contains("Not verified (source unknown: https://repo.example.com)"))
        let toggle = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole })
        XCTAssertEqual(toggle.name, "Trust repo.example.com for A Tweak")
        XCTAssertEqual((toggle.value as? NSNumber)?.boolValue, false, "off by default")
        XCTAssertNotNil(nodes.first { $0.role == kAXButtonRole && $0.name == "Done" }, "nothing runs yet")

        store.setTrusted("a-tweak.deb", true)
        nodes = try sheetNodes(store)
        XCTAssertNotNil(nodes.first { $0.role == kAXButtonRole && $0.name == "Update" && $0.enabled == true })
    }

    /// A device that isn't connected is listed with its sentence and its
    /// Stop updating, which drops that device for that app (spec §11.3).
    func test_the_confirmations_waiting_row_offers_stop_updating_for_that_device() async throws {
        try AccessibilityTree.requireServed()
        let full = F.planLine([F.app("example", displayName: "Example+", to: "2.0", readiness: "checked", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
        ])], quick: false)
        let cli = try fakeCLI(full: full)
        let (store, _) = try stores(cli)
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }
        let h = hosted(AppUpdatesSheet(store: store, names: [:]), width: 520)
        settle(h)

        let texts = try AccessibilityTree.nodes(in: h.window).compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("Example+ → Example iPad via LiveContainer"), "the second device's line names its app too")
        XCTAssertTrue(texts.contains(F.notConnected("Example iPad")))
        try clickButton(named: "Stop updating Example+ on Example iPad", in: h.window)

        await eventually {
            cli.argv().contains("--json \(CLIContract.Flag.dropUpdateTarget) example --device \(F.pad)")
        }
        await eventually { cli.argv().filter { $0 == "--json --update example --plan" }.count == 2 }
    }

    /// The button waits for the full plan: Update, disabled, while it is read.
    func test_the_update_button_waits_for_the_full_plan() async throws {
        try AccessibilityTree.requireServed()
        // The full plan doesn't answer until the test says so.
        let go = FileManager.default.temporaryDirectory.appending(path: "plan-go-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: go) }
        let cli = try ScriptCLI("""
        case "$*" in *--plan*)
        i=0
        while [ ! -e '\(go.path)' ] && [ $i -lt 200 ]; do /bin/sleep 0.05; i=$((i+1)); done
        echo '\(F.planLine([F.app("example", readiness: "checked")], quick: false))'
        ;; esac
        """, test: self)
        let (store, _) = try stores(cli)
        store.openConfirmation(apps: ["example"])
        let h = hosted(AppUpdatesSheet(store: store, names: [:]), width: 520)
        settle(h)

        XCTAssertEqual(store.confirmation?.isLoading, true, "premise: still reading the plan")
        let update = try AccessibilityTree.nodes(in: h.window).first { $0.role == kAXButtonRole && $0.name == "Update" }
        XCTAssertEqual(update?.enabled, false, "not before the full plan is read")

        FileManager.default.createFile(atPath: go.path, contents: nil)
        await eventually { store.confirmation?.plan != nil }
        settle(h)
        let ready = try AccessibilityTree.nodes(in: h.window).first { $0.role == kAXButtonRole && $0.name == "Update" }
        XCTAssertEqual(ready?.enabled, true)
    }

    /// A full plan with nothing left says so, and Done closes the sheet.
    func test_nothing_left_says_so_and_offers_done() async throws {
        try AccessibilityTree.requireServed()
        let full = F.planLine([F.app("example", install: false, readiness: "checked", nothingToDo: true)], quick: false)
        let (store, _) = try stores(try fakeCLI(full: full))
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }

        let nodes = try sheetNodes(store)

        XCTAssertTrue(nodes.contains { ($0.value as? String) == AppUpdateText.nothingLeft })
        XCTAssertEqual(nodes.first { $0.role == kAXButtonRole && $0.name == "Done" }?.enabled, true)
    }

    /// Half online (2.4 F1): the note says which source Graft couldn't
    /// check, and the App Store's last answer is on a line of its own, apart
    /// from what Update runs.
    func test_half_online_the_sheet_names_the_source_and_shows_the_kept_answer_apart() async throws {
        try AccessibilityTree.requireServed()
        let quick = F.planLine([F.app("example", displayName: "Example+", to: "2.0", storeLookupFailed: false)])
        let full = F.planLine([F.app("example", displayName: "Example+", skipped: CLIContract.Update.lookupFailed,
                                     install: false, readiness: "checked", storeLookupFailed: true)], quick: false)
        let (store, _) = try stores(try fakeCLI(quick: quick, full: full))
        await store.checkIfDue()
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }

        let nodes = try sheetNodes(store)

        let texts = nodes.compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("Couldn't check the App Store; showing what Graft knows."), "\(texts)")
        XCTAssertTrue(texts.contains("App Store 1.0 → 2.0: couldn't check the App Store now; Update gets it once it answers"))
        XCTAssertFalse(texts.contains("App Store 1.0 → 2.0"), "not among what Update runs")
        XCTAssertFalse(texts.contains(AppUpdateText.nothingLeft))
        XCTAssertEqual(nodes.first { $0.role == kAXButtonRole && $0.name == "Done" }?.enabled, true)
    }

    func test_the_progress_sheet_shows_each_app_the_log_and_try_again() async throws {
        try AccessibilityTree.requireServed()
        let run = [F.step("example", "build", "start", "Example iPhone"),
                   F.appEnd("example", ok: true, done: ["build"], targets: [F.targetEnd(ok: true)]),
                   F.appEnd("bravo", ok: false, left: ["build", "install"], error: "cyan exited with code 1",
                            targets: [F.targetEnd(ok: false, left: ["install"])]),
                   F.end(ok: false, updated: ["example"], failed: ["bravo"])].joined(separator: "\n")
        let (store, _) = try stores(try fakeCLI(run: run))
        store.start(apps: ["example", "bravo"], withAffected: false,
                    plan: F.record([F.app("example", displayName: "Example+"), F.app("bravo")]))
        await eventually { store.lastFinished != nil }

        let nodes = try sheetNodes(store)

        let texts = nodes.compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("Example+"))
        XCTAssertTrue(texts.contains(AppUpdateText.deviceLabel("Example iPhone")), "each device under its app")
        XCTAssertTrue(texts.contains("Done"))
        XCTAssertTrue(texts.contains("Open LiveContainer on Example iPhone to import it"))
        XCTAssertTrue(texts.contains("Failed"))
        XCTAssertTrue(texts.contains("cyan exited with code 1. Left to do: the build and install."))
        XCTAssertTrue(texts.contains { $0.contains("→ Example+: Building") }, "the live log")
        let names = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(names.contains("Try Again"))
        XCTAssertTrue(names.contains("Done"))
        XCTAssertFalse(names.contains("Stop"), "nothing to stop")
        XCTAssertFalse(names.contains(AppUpdateText.tryAgainName(app: "Example+", device: "Example iPhone")),
                       "a device that's done has nothing to try again")
    }

    /// A device that didn't get its install has its own Try Again, which
    /// confirms its app again.
    func test_a_device_that_did_not_install_has_its_own_try_again() async throws {
        try AccessibilityTree.requireServed()
        let run = [F.appEnd("example", ok: true, targets: [F.targetEnd(ok: true)]),
                   F.appEnd("bravo", ok: false, left: ["install"], error: "the install failed",
                            targets: [F.targetEnd(ok: true),
                                      F.targetEnd(F.pad, device: "Example iPad", ok: false, error: "the install failed",
                                                  left: ["install"])]),
                   F.end(ok: false, updated: ["example"], failed: ["bravo"])].joined(separator: "\n")
        let (store, _) = try stores(try fakeCLI(full: F.planLine([F.app("bravo", readiness: "checked")], quick: false),
                                                run: run))
        store.start(apps: ["example", "bravo"], withAffected: false, plan: F.record([
            F.app("example"),
            F.app("bravo", displayName: "Bravo+", targets: [F.target("Example iPhone"), F.target("Example iPad", udid: F.pad)]),
        ]))
        await eventually { store.lastFinished != nil }
        let h = hosted(AppUpdatesSheet(store: store, names: [:]), width: 520)
        settle(h)

        let texts = try AccessibilityTree.nodes(in: h.window).compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("the install failed. Left to do: the install."))
        try clickButton(named: AppUpdateText.tryAgainName(app: "Bravo+", device: "Example iPad"), in: h.window)

        await eventually { store.sheet == .confirm }
        XCTAssertEqual(store.confirmation?.apps, ["bravo"])
    }

    func test_while_it_runs_the_sheet_offers_stop_and_says_what_stop_waits_for() async throws {
        try AccessibilityTree.requireServed()
        let go = FileManager.default.temporaryDirectory.appending(path: "sheet-go-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: go) }
        let (store, _) = try stores(try fakeCLI(run: F.end(ok: true, updated: ["example"]),
                                               runFirst: "while [ ! -e '\(go.path)' ]; do /bin/sleep 0.05; done"))
        store.start(apps: ["example"], withAffected: false, plan: nil)

        let names = try sheetNodes(store).filter { $0.role == kAXButtonRole }.map(\.name)

        XCTAssertTrue(names.contains("Stop"), "Stop while it runs")
        XCTAssertFalse(names.contains("Done"), "no Done while it runs")
        var stopping = AppUpdatesStore.Progress(rows: [])
        stopping.stopRequested = true
        stopping.stopping = UpdateStoppingRecord(app: "example", step: "install")
        XCTAssertEqual(AppUpdatesSheet.stopLine(stopping), "Finishing the install, then stopping…")
        XCTAssertNil(AppUpdatesSheet.stopLine(AppUpdatesStore.Progress(rows: [])))
        stopping.isRunning = false
        XCTAssertNil(AppUpdatesSheet.stopLine(stopping), "not once the run has ended (review part 2, #4)")
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await eventually { store.lastFinished != nil }
    }

    /// VoiceOver hears what changes on the sheet (review part 2, #8): the
    /// confirmation's plan read, each device and app finishing, a Stop
    /// waiting for an install, Force Stop offered, and the end.
    func test_the_sheet_says_what_changes_to_voiceover() {
        let loading = AppUpdatesStore.Confirmation(apps: ["example"])
        var ready = loading
        ready.plan = F.record([F.app("example", to: "2.0", readiness: "checked")])
        XCTAssertEqual(AppUpdatesSheet.announcement(from: loading, to: ready), "Ready to update 1 app")
        XCTAssertNil(AppUpdatesSheet.announcement(from: ready, to: ready), "said once")
        var failed = AppUpdatesStore.Confirmation(apps: ["example"])
        failed.failure = "graft gave no plan."
        XCTAssertEqual(AppUpdatesSheet.announcement(from: loading, to: failed), "graft gave no plan.")

        let plan = F.record([F.app("example", displayName: "Example+", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
        ])])
        var running = AppUpdatesStore.Progress(rows: [])
        running.adopt(plan)
        XCTAssertEqual(AppUpdatesSheet.announcements(from: nil, to: running), [], "a device waiting from the start isn't news")

        var installed = running
        installed.installStep(UpdateStepRecord(app: "example", step: "install", status: "end", detail: nil,
                                               udid: F.phone, deviceName: "Example iPhone"))
        XCTAssertEqual(AppUpdatesSheet.announcements(from: running, to: installed), ["Example+ on Example iPhone: Done"])

        var stopping = installed
        stopping.stopping = UpdateStoppingRecord(app: "example", step: "install")
        stopping.offersForceStop = true
        XCTAssertEqual(AppUpdatesSheet.announcements(from: installed, to: stopping),
                       ["Finishing the install, then stopping…", "Force Stop is available"])

        var ended = stopping
        ended.finish(UpdateAppEndRecord(app: "example", ok: true, stopped: false, done: ["build"], left: [], error: nil))
        ended.isRunning = false
        XCTAssertEqual(AppUpdatesSheet.announcements(from: stopping, to: ended), ["Example+: Done", "Update Finished"])
    }

    /// Update All across many apps and devices (review part 2, #6): the
    /// rows scroll, so the sheet stays short enough to keep Stop and Done
    /// on a laptop's screen.
    func test_the_progress_sheet_scrolls_its_rows_and_stays_on_screen() async throws {
        let go = FileManager.default.temporaryDirectory.appending(path: "sheet-tall-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: go) }
        let (store, _) = try stores(try fakeCLI(run: F.end(ok: true),
                                               runFirst: "while [ ! -e '\(go.path)' ]; do /bin/sleep 0.05; done"))
        let names = (1...12).map { "app\($0)" }
        let plan = F.record(names.map { name in
            F.app(name, to: "2.0", targets: [F.target("Example iPhone"), F.target("Example iPad", udid: F.pad)])
        })
        XCTAssertTrue(store.start(apps: names, withAffected: false, plan: plan))

        let height = NSHostingView(rootView: AppUpdatesSheet(store: store, names: [:])).fittingSize.height

        XCTAssertLessThanOrEqual(height, AppUpdatesSheet.rowsMaxHeight + 360,
                                 "twelve apps on two devices each, and the sheet still fits")
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await eventually { store.lastFinished != nil }
    }

    /// Stop, then Stop Now while an install the first Stop waits for is
    /// finishing (a second Stop cancels it, spec §11.2).
    func test_the_stop_button_becomes_stop_now_while_an_install_finishes() {
        var progress = AppUpdatesStore.Progress(rows: [])
        XCTAssertEqual(AppUpdatesSheet.stopTitle(progress), "Stop")
        progress.stopRequested = true
        XCTAssertNil(AppUpdatesSheet.stopTitle(progress), "stopping: nothing more to press")
        progress.stopping = UpdateStoppingRecord(app: "example", step: "lc-push")
        XCTAssertEqual(AppUpdatesSheet.stopTitle(progress), "Stop Now")
        progress.isRunning = false
        XCTAssertNil(AppUpdatesSheet.stopTitle(progress))
    }

    // MARK: Settings

    /// Composition (review S10): Settings › Updates shows the third switch,
    /// on by default, with what it sends; turning it off is the store's
    /// switch; Check for updates now runs the quick plan with it off.
    func test_settings_shows_the_switch_and_check_for_updates_now() async throws {
        try AccessibilityTree.requireServed()
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]))
        let (appUpdates, _) = try stores(cli)
        let name = "AppUpdateViewsTests.self.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let log = FileManager.default.temporaryDirectory.appending(path: "update-\(UUID().uuidString).log")
        let updates = UpdateStore(runner: cli.runner, defaults: defaults, now: Date.init, appVersion: "2.3",
                                  open: { _ in }, updateLog: log)
        let h = hosted(UpdatesSection(updates: updates, appUpdates: appUpdates), width: 520)
        settle(h)

        var nodes = try AccessibilityTree.nodes(in: h.window)
        let toggle = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == AppUpdatesToggle.title })
        XCTAssertEqual((toggle.value as? NSNumber)?.boolValue, true, "on by default")
        XCTAssertTrue(nodes.contains { ($0.value as? String) == AppUpdatesToggle.note })
        XCTAssertTrue(AppUpdatesToggle.note.contains("bundle IDs") && AppUpdatesToggle.note.contains("canister.me"))

        appUpdates.checkApps = false
        settle(h)
        nodes = try AccessibilityTree.nodes(in: h.window)
        XCTAssertEqual((nodes.first { $0.role == kAXCheckBoxRole && $0.name == AppUpdatesToggle.title }?.value
                        as? NSNumber)?.boolValue, false)
        try clickButton(named: AppUpdateText.checkNow, in: h.window)

        await eventually { cli.argv().contains("--json --update --all --plan --quick") }
        await eventually { appUpdates.plans["example"] != nil }
    }

    // MARK: The Tweaks pane

    func test_a_tweak_an_app_in_the_update_uses_waits_for_it() throws {
        let json = #"{"type":"tweak","filename":"a-tweak.deb","size_bytes":1,"used_by":["example","bravo"]}"#
        guard case let .tweak(tweak) = try BuildEvent.decode(line: json) else { return XCTFail("not a tweak") }

        XCTAssertTrue(TweaksView.inRunningUpdate(tweak, updating: ["bravo"]))
        XCTAssertFalse(TweaksView.inRunningUpdate(tweak, updating: ["delta"]))
        XCTAssertFalse(TweaksView.inRunningUpdate(tweak, updating: nil))
    }

    /// Composition (review S10): on the Tweaks pane, a tweak's Update waits
    /// while an update of an app that uses it runs, and only then.
    func test_the_tweaks_pane_holds_a_tweaks_update_during_an_update_of_its_app() async throws {
        try AccessibilityTree.requireServed()
        let line = #"{"type":"tweak","filename":"a.deb","size_bytes":19154,"used_by":["example"],"name":"Alpha Tweak","version":"1.0"}"#
        let library = TweaksStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")),
                                  cliArgs: ["-c", "printf '%s\\n' '\(line)'"])
        _ = try await library.loadTweaks()
        let update = #"{"type":"tweak-update","filename":"a.deb","package_id":"com.example.alpha","installed":"1.0","latest":"1.1","source":"canister","update_available":true}"#
        let end = #"{"type":"tweak-updates-end","checked":1,"outdated":1,"unchecked":0}"#
        await library.checkForUpdates(argsOverride: ["-c", "printf '%s\\n' '\(update)' '\(end)'"])
        let config = ConfigStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/usr/bin/true")), notify: { _ in })
        let pane = hosted(TweaksView(store: library, config: config), size: NSSize(width: 760, height: 560))
        settle(pane)
        func updateButton() throws -> AccessibilityTree.Node? {
            try AccessibilityTree.nodes(in: pane.window).first { $0.role == kAXButtonRole && $0.name == "Update Alpha Tweak" }
        }
        XCTAssertEqual(try updateButton()?.enabled, true, "premise")

        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]))
        settle(pane)
        XCTAssertEqual(try updateButton()?.enabled, true, "an update of an app that doesn't use it")
        config.endUpdate()

        XCTAssertTrue(config.beginUpdate(apps: ["example"]))
        settle(pane)
        XCTAssertEqual(try updateButton()?.enabled, false, "example uses it")
        config.endUpdate()
    }

    // MARK: The window

    /// Composition (review S10): the window runs the daily check once setup
    /// is done and the list read; a check that came due while the slot was
    /// held runs when it frees; and the store's sheet goes over the window.
    func test_the_window_runs_the_daily_check_once_the_slot_frees_and_shows_the_sheet() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]),
                              full: F.planLine([F.app("example", readiness: "checked")], quick: false),
                              list: F.appLine("example"))
        let (appUpdates, config) = try stores(cli)
        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]), "the slot is held: the daily check waits")
        let h = hosted(ContentView(store: config, adminShell: NoAdminShell(), appUpdates: appUpdates),
                       size: NSSize(width: 1100, height: 700))
        await eventually({ config.hasLoadedApps }, timeout: 10, "setup checked, the list read")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(cli.argv().contains("--json --update --all --plan --quick"), "it waits for the slot")

        config.endUpdate()

        await eventually({ cli.argv().contains("--json --update --all --plan --quick") }, timeout: 10,
                         "it runs when the slot frees")
        appUpdates.openConfirmation(apps: ["example"])
        await eventually({ h.window.attachedSheet != nil }, timeout: 5, "the sheet over the window")
        appUpdates.cancelConfirmation()
        await eventually({ h.window.attachedSheet == nil }, timeout: 5)
    }

    /// A stand-in `graft` whose `--list` prints what `list` holds when it
    /// runs, so a test can change an app's config between two reads, as
    /// Edit… or `graft --set-app-options` in Terminal does; the quick plan
    /// says example has an update.
    private func listFromFile(_ lines: [String]) throws -> (ScriptCLI, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "list_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let list = dir.appending(path: "list.jsonl")
        try lines.joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
        let cli = try ScriptCLI("""
        case "$*" in
        *--quick*)
        cat <<'EOF'
        \(F.planLine([F.app("example", to: "2.0")]))
        EOF
        ;;
        *--list*)
        cat '\(list.path)'
        ;;
        esac
        """, test: self)
        return (cli, list)
    }

    /// Composition (hands-on of 2.3): releasing a hold in Edit… left
    /// "Update available" up while the CLI had nothing to do. The window
    /// now reads an app's plan again when the list, read again, changes
    /// that app's config. Not on the first read, which the daily check
    /// covers, nor on a read that changes nothing.
    func test_the_window_reads_an_apps_plan_again_when_its_config_changes() async throws {
        let held = F.appLine("example", with: ["preferred_version": "1.2.0"])
        let (cli, list) = try listFromFile([F.appLine("bravo"), held])
        func plans() -> [String] { cli.argv().filter { $0.contains("--plan") } }
        let (appUpdates, config) = try stores(cli)
        let h = hosted(ContentView(store: config, adminShell: NoAdminShell(), appUpdates: appUpdates),
                       size: NSSize(width: 1100, height: 700))
        await eventually({ !plans().isEmpty }, timeout: 10, "the daily check")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(plans(), ["--json --update --all --plan --quick"], "the first read is the daily check's alone")

        try await config.reload()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(plans().count, 1, "a read that changes nothing reads no plan")

        try [F.appLine("bravo"), F.appLine("example")].joined(separator: "\n")
            .write(to: list, atomically: true, encoding: .utf8)
        try await config.reload()

        await eventually({ plans().count == 2 }, timeout: 10, "the hold let go")
        XCTAssertEqual(plans().last, "--json --update example --plan --quick")
        _ = h
    }

    /// With "Check my apps for updates" off, a change to an app's config
    /// sends no plan either (spec §11.4).
    func test_with_the_switch_off_the_window_reads_no_plan_when_an_apps_config_changes() async throws {
        let (cli, list) = try listFromFile([F.appLine("example", with: ["preferred_version": "1.2.0"])])
        let (appUpdates, config) = try stores(cli, checkApps: false)
        let h = hosted(ContentView(store: config, adminShell: NoAdminShell(), appUpdates: appUpdates),
                       size: NSSize(width: 1100, height: 700))
        await eventually({ config.hasLoadedApps }, timeout: 10, "setup checked, the list read")

        try F.appLine("example").write(to: list, atomically: true, encoding: .utf8)
        try await config.reload()
        XCTAssertEqual(config.apps.first?.preferredVersion, "latest", "premise: the change was read")
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertFalse(cli.argv().contains { $0.contains("--plan") }, "no plan sent")
        _ = h
    }

    // MARK: The window's height

    /// A stand-in `graft` for the window: `--list` lists bravo and Example+;
    /// the quick plan says `online` for example, then `down` once `downFile`
    /// exists (a check with a source down, 2.4 F1). bravo has nothing to do.
    private func windowCLI(online: [String: Any], down: [String: Any]?, downFile: URL) throws -> ScriptCLI {
        let bravo = F.app("bravo", install: false)
        return try ScriptCLI("""
        case "$*" in
        *--quick*)
        if [ -e '\(downFile.path)' ]; then
        cat <<'EOF'
        \(F.planLine([down ?? online, bravo]))
        EOF
        else
        cat <<'EOF'
        \(F.planLine([online, bravo]))
        EOF
        fi
        ;;
        *--list*)
        cat <<'EOF'
        \(F.appLine("bravo"))
        \(F.appLine("example", displayName: "Example+"))
        EOF
        ;;
        esac
        """, test: self)
    }

    /// The window's heights with `app` selected: `minimum`, its content's
    /// fitting height, which the window's minimum follows; `split`, the split
    /// view's height as laid out in it; `frame`, the window's own.
    private struct WindowHeights {
        let minimum: CGFloat
        let split: CGFloat
        let frame: CGFloat
        let content: CGFloat
        let title: String
    }

    /// The window as `GraftApp` builds it, on `app`, at 1200 × 780:
    /// `ContentView` under the window's minimum frame, in a hosting
    /// controller whose content's minimum size is the window's, as the
    /// scene's `.windowResizability(.contentSize)` makes it.
    private func window(_ config: ConfigStore, _ appUpdates: AppUpdatesStore, on app: String) async throws
        -> WindowHeights {
        let root = ContentView(store: config, selection: .app(app), adminShell: NoAdminShell(), appUpdates: appUpdates)
            .frame(minWidth: Metrics.windowMinWidth, minHeight: Metrics.windowMinHeight)
        let controller = NSHostingController(rootView: root)
        let size = NSSize(width: 1200, height: 780)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.contentViewController = controller
        window.setContentSize(size)
        window.orderFront(nil)
        HostedWindows.track(window)
        defer { window.orderOut(nil) }
        await eventually({ config.hasLoadedApps }, timeout: 10, "the app list")
        // The pane's own loads, then its layout.
        try await Task.sleep(for: .seconds(2))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        func splitView(_ view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            return view.subviews.lazy.compactMap(splitView).first
        }
        let content = try XCTUnwrap(window.contentView)
        let split = try XCTUnwrap(splitView(content), "the window's split view")
        return WindowHeights(minimum: controller.view.fittingSize.height,
                             split: split.convert(split.bounds, to: content).height,
                             frame: window.frame.height, content: content.bounds.height, title: window.title)
    }

    /// Example+'s pane after a check whose plan is `online`, then one whose
    /// plan is `down`, when given: its update line `says` a sentence. The
    /// window keeps its height with it selected, as with bravo, which has no
    /// update line; so does the split view in it; and the content's minimum
    /// height, which the window's follows, is no more than bravo's.
    ///
    /// Each of these sentences is under `.fixedSize(horizontal: false,
    /// vertical: true)` above the pane's scroll view, and the split view
    /// works out the pane's minimum height at no width at all: unbounded, a
    /// sentence of 85 characters stood one character to a line, 1,001 pt
    /// tall, and the pane asked for 1,172 pt in a 780 pt window. The excess
    /// came off the top, and the window's minimum, which follows the
    /// content's (1,224 pt), was past the screen's height.
    private func assertTheWindowKeepsItsHeight(online: [String: Any], down: [String: Any]? = nil,
                                               says sentence: String,
                                               file: StaticString = #filePath, line: UInt = #line) async throws {
        let downFile = FileManager.default.temporaryDirectory.appending(path: "down_\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: downFile) }
        let cli = try windowCLI(online: online, down: down, downFile: downFile)
        let (appUpdates, config) = try stores(cli)
        appUpdates.announce = { _ in }
        await appUpdates.checkIfDue()
        if down != nil {
            FileManager.default.createFile(atPath: downFile.path, contents: Data())
            await appUpdates.checkNow()
        }
        let paneLine = try XCTUnwrap(AppUpdateText.paneLine(appUpdates.plans["example"], title: "Example+"),
                                     "premise: Example+ has an update line", file: file, line: line)
        XCTAssertTrue((paneLine.notes + paneLine.waiting.map(\.sentence)).contains(sentence),
                      "premise: the line says \(sentence): \(paneLine)", file: file, line: line)

        let bravo = try await window(config, appUpdates, on: "bravo")
        let example = try await window(config, appUpdates, on: "example")

        XCTAssertEqual(bravo.title, "bravo", "premise: bravo's pane", file: file, line: line)
        XCTAssertEqual(example.title, "Example+", "premise: Example+'s pane", file: file, line: line)
        XCTAssertEqual(bravo.split, bravo.content, accuracy: 2, "premise: the control fits", file: file, line: line)
        XCTAssertEqual(example.frame, bravo.frame, "the window's height", file: file, line: line)
        XCTAssertEqual(example.split, example.content, accuracy: 2,
                       "the split view is laid out \(example.split) pt tall in a window \(example.content) pt tall: "
                       + "the excess comes off the top, with the header and Build & Install", file: file, line: line)
        XCTAssertLessThanOrEqual(example.minimum, bravo.minimum + 2,
                                 "the window's minimum height follows its content's: \(example.minimum) pt, "
                                 + "against \(bravo.minimum) pt with no update line", file: file, line: line)
    }

    /// 2.4 F1: the App Store couldn't be asked now, and its last answer is
    /// kept on a line of its own (the screenshot round found the window
    /// grown to the screen's height).
    func test_a_kept_app_store_change_leaves_the_window_its_height() async throws {
        try await assertTheWindowKeepsItsHeight(
            online: F.app("example", displayName: "Example+", to: "2.0", storeLookupFailed: false),
            down: F.app("example", displayName: "Example+", skipped: CLIContract.Update.lookupFailed, install: false,
                        storeLookupFailed: true),
            says: "App Store 1.0 → 2.0: couldn't check the App Store now; Update gets it once it answers")
    }

    /// 2.4 F1: canister.me couldn't be asked now, and a tweak's last answer
    /// is kept.
    func test_a_kept_tweak_change_leaves_the_window_its_height() async throws {
        let attached = [F.attachment("a.deb")]
        try await assertTheWindowKeepsItsHeight(
            online: F.app("example", displayName: "Example+", tweaks: [F.tweak("a.deb")], storeLookupFailed: false,
                          attached: attached),
            down: F.app("example", displayName: "Example+",
                        tweaks: [F.tweak("a.deb", to: nil, unchecked: true, lookupFailed: true, staleIndex: false)],
                        install: false, storeLookupFailed: false, attached: attached),
            says: "a.deb 1.0 → 1.1 from repo.example.com: couldn't check canister.me now; Update gets it once it answers")
    }

    /// The same line since 2.3: a device the update waits for, in the CLI's
    /// words.
    func test_a_device_the_update_waits_for_leaves_the_window_its_height() async throws {
        try await assertTheWindowKeepsItsHeight(
            online: F.app("example", displayName: "Example+", to: "2.0", targets: [
                F.target("iPhone 15 Pro"), F.target("iPad Air", udid: F.pad, waiting: F.notConnected("iPad Air")),
            ]),
            says: F.notConnected("iPad Air"))
    }

    /// The same line since 2.3: what a quick plan remembers about the phone,
    /// in the CLI's words (`update_readiness.DEVELOPER_MODE_WAS_OFF`).
    func test_a_readiness_note_leaves_the_window_its_height() async throws {
        let note = "Developer Mode was off on iPhone 15 Pro when Graft last checked"
        try await assertTheWindowKeepsItsHeight(
            online: F.app("example", displayName: "Example+", to: "2.0", readinessNote: note), says: note)
    }
}
