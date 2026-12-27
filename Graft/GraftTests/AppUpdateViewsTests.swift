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
        let defaults = throwawayDefaults("AppUpdateViewsTests")
        defaults.set(checkApps, forKey: AppUpdatesStore.Key.check)
        let hold = TerminationHold(control: InertControl())
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: hold)
        let store = AppUpdatesStore(runner: cli.runner, config: config, defaults: defaults, now: Date.init, hold: hold)
        return (store, config)
    }

    // MARK: The letter tile

    /// An app whose config key and display name differ draws the display
    /// name's letters on its sidebar row and on its page.
    func test_an_apps_letter_tile_shows_the_same_letters_on_the_row_and_the_page() async throws {
        try AccessibilityTree.requireServed()
        let app = F.appRecord("example-app", displayName: "Photos Plus")
        func tileLetters(_ found: [AccessibilityTree.Node]) -> Set<String> {
            Set((found.compactMap { $0.value as? String } + found.map(\.name)).filter { $0 == "PH" || $0 == "EX" })
        }
        let row = try nodes(AppSidebarRow(app: app, state: nil, isSelected: false, artwork: nil))
        XCTAssertEqual(tileLetters(row), ["PH"], "the sidebar row's tile")

        let cli = try fakeCLI()
        let (appUpdates, config) = try stores(cli, checkApps: false)
        let page = try nodes(detail(app, config: config, appUpdates: appUpdates), width: 900)
        XCTAssertEqual(tileLetters(page), ["PH"], "the app page's tile")
    }

    // MARK: The sidebar

    /// The chip is a button, named for what it does to which app, and its
    /// tooltip says what the update is, then that a click opens it. It wins
    /// over Out of date: one status chip per row.
    func test_a_row_with_an_update_shows_the_update_chip_not_out_of_date() throws {
        try AccessibilityTree.requireServed()
        let row = AppSidebarRow(app: F.appRecord("example", displayName: "Example+"), state: stale(),
                                isSelected: false, artwork: nil, update: F.plan(F.app("example")))

        let found = try nodes(row, width: 260)

        let chip = try XCTUnwrap(found.first { $0.name == "Update Example+…" },
                                 "VoiceOver's words for the chip: \(found.map(\.name))")
        XCTAssertEqual(chip.role, kAXButtonRole, "a button to VoiceOver")
        // The row's one button, and the name isn't in it: a click on the
        // rest of the row selects the app, as a list row does.
        XCTAssertEqual(found.filter { $0.role == kAXButtonRole }.map(\.name), ["Update Example+…"])
        let name = try frame(found.first { ($0.value as? String) == "Example+" }, "the name")
        let chipFrame = try frame(chip, "the chip")
        XCTAssertFalse(chipFrame.intersects(name), "the name is inside the chip's button: \(name), \(chipFrame)")
        XCTAssertEqual(chip.help, "Update available: the latest build isn't on Example iPhone yet. "
                       + "Click to see the update.", "its tooltip names the device, then what a click does")
        XCTAssertFalse(found.contains { $0.name == Self.outOfDate }, "one status chip per row: \(found.map(\.name))")
        XCTAssertFalse(found.contains { $0.name == DeliveryKind.stale.markLabel }, "no dot either")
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
        let chip = try XCTUnwrap(nodes.first { $0.name == AppUpdateText.chipLabel(app: long) }, "the chip is drawn")
        let frame = try XCTUnwrap(AccessibilityTree.frame(of: chip), "the chip's frame")
        let needed = (AppUpdateText.badge as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width
        XCTAssertGreaterThanOrEqual(frame.width + 0.5, needed + 12, "\"Update\" was cut to \(frame.width) pt")
        XCTAssertLessThanOrEqual(frame.maxX, 260 + 1, "the chip runs past the 260 pt sidebar")
        // The name gave the width, and doesn't run under the chip.
        let name = try XCTUnwrap(nodes.first { ($0.value as? String)?.hasPrefix("A very long app name") == true },
                                 "the name is drawn")
        let nameFrame = try XCTUnwrap(AccessibilityTree.frame(of: name))
        XCTAssertLessThanOrEqual(nameFrame.maxX, frame.minX + 0.5, "the name runs under the chip")
        XCTAssertGreaterThan(nameFrame.width, 40, "the name kept some room")
    }

    /// The sidebar's words for a stale delivery: the device page's.
    static let outOfDate = "Out of date"

    /// An out-of-date row with no update has the "Out of date" chip where
    /// the dot was: a label that says its words to VoiceOver, with the
    /// dot's tooltip, the CLI's sentence.
    func test_an_out_of_date_row_has_the_out_of_date_chip_with_the_dots_tooltip() throws {
        try AccessibilityTree.requireServed()
        XCTAssertEqual(DeliveryKind.stale.statusLabel, Self.outOfDate, "premise: the device page's words")
        let row = AppSidebarRow(app: F.appRecord("example", displayName: "Example+"), state: stale(),
                                isSelected: false, artwork: nil, update: nil)

        let found = try nodes(row, width: 260)

        let chip = try XCTUnwrap(found.first { $0.name == Self.outOfDate }, "\(found.map(\.name))")
        XCTAssertEqual(chip.help, "Something changed.", "its tooltip is still the CLI's sentence")
        XCTAssertNotEqual(chip.role, kAXButtonRole, "a label, not a button")
        XCTAssertFalse(found.contains { $0.name == DeliveryKind.stale.markLabel },
                       "the dot is gone: \(found.map(\.name))")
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

        let found = try nodes(row, width: 260)
        XCTAssertFalse(found.contains { $0.name == AppUpdateText.chipLabel(app: "Example+") })
        XCTAssertTrue(found.contains { $0.name == Self.outOfDate }, "with no update, Out of date: \(found.map(\.name))")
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
        /// The sidebar's width: 260, its usual, or 220, its narrowest.
        var sidebarWidth: CGFloat = 260

        var body: some View {
            NavigationSplitView {
                SidebarView(
                    store: config, selection: $selection,
                    artwork: ArtworkStore(runner: config.runner), devices: DevicesStore(runner: config.runner),
                    appStore: AppStoreStore(runner: config.runner, shell: NoAdminShell()),
                    appUpdates: appUpdates, jit: jit
                )
                .navigationSplitViewColumnWidth(min: 220, ideal: sidebarWidth, max: 360)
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

        let chips = ["example", "bravo", "charlie", "delta"].map { AppUpdateText.chipLabel(app: $0) }
        let shown = try AccessibilityTree.nodes(in: h.window).filter { chips.contains($0.name) }.map(\.name)
        XCTAssertEqual(shown.sorted(), [AppUpdateText.chipLabel(app: "bravo"), AppUpdateText.chipLabel(app: "example")])
        try clickButton(named: "Update all (2)", in: h.window)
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
            try AccessibilityTree.nodes(in: h.window).first { $0.role == kAXButtonRole && $0.name == "Update all (2)" }
        }
        let ready = try updateAll()
        XCTAssertEqual(ready?.enabled, true, "premise: Update All, ready")

        XCTAssertTrue(jit.start(app: "example", appName: "Example", device: try JITStoreTests.device(),
                                livecontainer: false))
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        settle(h)
        let inSession = try updateAll()
        let waiting = try XCTUnwrap(inSession, "Update All went")
        XCTAssertEqual(waiting.enabled, false, "it waits while example is open with JIT")
        XCTAssertEqual(waiting.help, JITStore.buildWait(appName: "Example", running: true))

        jit.quitStop()
        await jit.waitForEnd()
        settle(h)
        let afterSession = try updateAll()
        XCTAssertEqual(afterSession?.enabled, true, "it doesn't wait once the session ended")
    }

    /// A button's height, hosted alone and read off the tree: `title` as a
    /// regular bordered button. Checked against a small one, which is
    /// shorter. Hosted before the window under test, so that window is the
    /// one in front.
    private func regularButtonHeight(_ title: String) throws -> CGFloat {
        func height(_ size: ControlSize) throws -> CGFloat {
            let box = hosted(Button(title) {}.buttonStyle(.bordered).controlSize(size), width: 220)
            settle(box, seconds: 0.2)
            let node = try AccessibilityTree.nodes(in: box.window).first { $0.role == kAXButtonRole && $0.name == title }
            return try XCTUnwrap(node.flatMap(AccessibilityTree.frame(of:)), "\(title) alone").height
        }
        let regular = try height(.regular)
        let small = try height(.small)
        XCTAssertGreaterThan(regular, small + 1, "premise: a small button is shorter: \(regular) vs \(small)")
        return regular
    }

    /// A hosted row's parts: the name's text, the status chip (Update or
    /// Out of date) and the Sideload chip, each if it's there.
    private func chips(_ nodes: [AccessibilityTree.Node], name: String)
        -> (name: AccessibilityTree.Node?, update: AccessibilityTree.Node?, outOfDate: AccessibilityTree.Node?,
            sideload: AccessibilityTree.Node?) {
        (
            nodes.first { node in
                guard node.role == kAXStaticTextRole else { return false }
                return [name, "\(name), Sideload"].contains((node.value as? String) ?? node.name)
            },
            nodes.first { $0.name == AppUpdateText.chipLabel(app: name) },
            nodes.first { $0.name == Self.outOfDate },
            nodes.first { $0.name == AppSidebarRow.sideloadChip || ($0.value as? String) == AppSidebarRow.sideloadChip }
        )
    }

    /// One chip per row, at every width: Update or Out of date when the app
    /// has one (Update wins), otherwise Sideload for a Sideload app,
    /// otherwise none. A status chip in Sideload's place leaves Sideload in
    /// the name's tooltip and in what VoiceOver hears.
    func test_a_row_shows_one_chip_its_status_else_sideload() throws {
        try AccessibilityTree.requireServed()
        let withUpdate = F.plan(F.app("example"))
        for delivery in ["sideload", "livecontainer"] {
            let sideload = delivery == "sideload"
            let app = F.appRecord("example", displayName: "Example+", delivery: delivery)
            for (what, state, update) in [("Update", stale(), withUpdate), ("Out of date", stale(), nil),
                                          ("no status", nil, nil)] as [(String, DeliveryStateRecord?, UpdatePlanApp?)] {
                let row = AppSidebarRow(app: app, state: state, isSelected: false, artwork: nil, update: update)
                let found = try nodes(row, width: 260)
                let parts = chips(found, name: "Example+")
                let shown = [parts.update.map { _ in "Update" }, parts.outOfDate.map { _ in "Out of date" },
                             parts.sideload.map { _ in "Sideload" }].compactMap { $0 }
                let expected: [String]
                switch what {
                case "no status": expected = sideload ? ["Sideload"] : []
                default: expected = [what]
                }
                XCTAssertEqual(shown, expected, "\(delivery), \(what): one chip, \(found.map(\.name))")
                let mentions = sideload && what != "no status"
                let spoken = (parts.name?.value as? String) ?? parts.name?.name
                XCTAssertEqual(spoken, mentions ? "Example+, Sideload" : "Example+",
                               "\(delivery), \(what): what VoiceOver hears")
                XCTAssertEqual(parts.name?.help, mentions ? "com.example.app · Sideload" : "com.example.app",
                               "\(delivery), \(what): the name's tooltip")
            }
        }
    }

    /// A long name beside Out of date in the sidebar at 220 and 260 pt: the
    /// chip whole, the name giving the width and not running under it.
    func test_a_long_name_beside_out_of_date_at_220_and_260() async throws {
        try AccessibilityTree.requireServed()
        let long = "A very long app name that cannot fit in the sidebar"
        let stale = #"{"type":"delivery-state","app":"example","kind":"stale","summary":"Changed since the last "#
            + #"delivery.","reasons":["example-tweak.deb updated"],"pushed_at":"2026-05-13T16:20:00+00:00"}"#
        let chipWhole = NSHostingView(rootView: TagChip(label: Self.outOfDate, tint: Palette.warn).fixedSize())
            .fittingSize.width
        let nameWhole = NSHostingView(rootView: Text(long).font(AppFont.bodyMedium).fixedSize()).fittingSize.width
        for width: CGFloat in [220, 260] {
            let cli = try fakeCLI(list: F.appLine("example", displayName: long, delivery: "sideload") + "\n" + stale)
            let (appUpdates, config) = try stores(cli)
            _ = try await config.loadApps()
            XCTAssertEqual(config.deliveryStates["example"]?.kind, .stale, "premise: out of date")
            let h = hosted(SidebarHarness(config: config, appUpdates: appUpdates, sidebarWidth: width),
                           size: NSSize(width: 700, height: 600))
            settle(h)
            let found = try AccessibilityTree.nodes(in: h.window)
            let parts = chips(found, name: long)
            let name = try frame(parts.name, "the name at \(Int(width))")
            let chip = try frame(parts.outOfDate, "Out of date at \(Int(width))")
            print(String(format: "AppUpdateViewsTests: at %.0f pt beside Out of date, the name %.1f pt of %.1f, "
                         + "Out of date %.1f pt", width, name.width, nameWhole, chip.width))
            XCTAssertGreaterThanOrEqual(chip.width + 0.5, chipWhole, "Out of date was cut at \(Int(width)): \(chip)")
            XCTAssertLessThanOrEqual(chip.maxX - h.window.frame.minX, width + 1, "past the sidebar at \(Int(width))")
            XCTAssertLessThanOrEqual(name.maxX, chip.minX + 0.5, "the name runs under the chip: \(name), \(chip)")
            XCTAssertLessThan(name.width, nameWhole, "premise: the name is cut at \(Int(width))")
            XCTAssertNil(parts.sideload, "one chip at \(Int(width))")
        }
    }

    /// Update all (2) is a regular-size button, as tall as one, not a small
    /// one.
    func test_update_all_is_a_regular_size_button() async throws {
        try AccessibilityTree.requireServed()
        let regular = try regularButtonHeight("Update all (2)")
        let cli = try fakeCLI(quick: F.planLine([F.app("example"), F.app("bravo", tweaks: [F.tweak("a.deb")])]),
                              list: [F.appLine("example"), F.appLine("bravo")].joined(separator: "\n"))
        let (appUpdates, config) = try stores(cli)
        _ = try await config.loadApps()
        await appUpdates.checkIfDue()
        let h = hosted(SidebarHarness(config: config, appUpdates: appUpdates), size: NSSize(width: 700, height: 600))
        settle(h)

        let node = try AccessibilityTree.nodes(in: h.window)
            .first { $0.role == kAXButtonRole && $0.name == "Update all (2)" }
        let frame = try XCTUnwrap(node.flatMap(AccessibilityTree.frame(of:)), "Update all (2) in the sidebar")
        XCTAssertEqual(frame.height, regular, accuracy: 1, "a regular button's height, not a small one's: \(frame)")
    }

    /// `ContentView` on Builds, with Example+ and Bravo each with an update
    /// on Example iPhone and the quick plan read: the window and its stores.
    /// `selection`: the page the window opens on. `free`: the Apple ID is a
    /// free one and Example+ is a Sideload app, so Example+'s Update… waits
    /// (a build refusal).
    private func updatesWindow(on selection: SidebarItem = .section(.builds), free: Bool = false) async throws
        -> (window: NSWindow, appUpdates: AppUpdatesStore, config: ConfigStore) {
        let account = #"{"type":"account","account":"\#(free ? "free" : "paid")"}"#
        let cli = try fakeCLI(
            quick: F.planLine([F.app("example", to: "2.0"), F.app("bravo", to: "3.0")]),
            full: F.planLine([F.app("example", to: "2.0")], quick: false),
            list: [account, F.appLine("example", displayName: "Example+", delivery: free ? "sideload" : "livecontainer"),
                   F.appLine("bravo", displayName: "Bravo")]
                .joined(separator: "\n")
        )
        let (appUpdates, config) = try stores(cli)
        appUpdates.announce = { _ in }
        let window = hosted(ContentView(store: config, selection: selection, adminShell: NoAdminShell(),
                                        appUpdates: appUpdates),
                            size: NSSize(width: 1100, height: 700)).window
        addTeardownBlock {
            window.attachedSheet.map { window.endSheet($0) }
            appUpdates.closeSheet()
        }
        await eventually({ config.hasLoadedApps && config.apps.count == 2 }, timeout: 10, "the app list")
        await appUpdates.checkIfDue()
        await eventually({ appUpdates.plans.count == 2 }, "both apps' plans")
        try await Task.sleep(nanoseconds: 800_000_000)
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        XCTAssertNil(window.attachedSheet, "premise: nothing over the window")
        let showing = showsExamplePage(window)
        XCTAssertFalse(showing, "premise: Example+'s page isn't showing")
        return (window, appUpdates, config)
    }

    /// Whether `updatesWindow`'s window shows Example+'s page: its update
    /// line's headline, which only the page says.
    private func showsExamplePage(_ window: NSWindow) -> Bool {
        showsPage(window, headline: "Update available: App Store 2.0 · for Example iPhone")
    }

    /// Whether `window` shows the page whose update line says `headline`.
    private func showsPage(_ window: NSWindow, headline: String) -> Bool {
        let nodes = (try? AccessibilityTree.nodes(in: window)) ?? []
        return nodes.contains { $0.role == kAXStaticTextRole && ($0.value as? String) == headline }
    }

    /// The Update chip opens its app's page and that app's update, as the
    /// page's Update… does, and only that app's: Bravo also has one.
    func test_the_update_chip_opens_its_apps_update_and_only_that_apps() async throws {
        try AccessibilityTree.requireServed()
        let (window, appUpdates, config) = try await updatesWindow()
        let chip = AppUpdateText.chipLabel(app: "Example+")
        let bravo = try AccessibilityTree.nodes(in: window)
            .first { $0.role == kAXButtonRole && $0.name == AppUpdateText.chipLabel(app: "Bravo") }
        XCTAssertNotNil(bravo, "premise: Bravo has a chip too")

        try clickButton(named: chip, in: window)

        await eventually({ appUpdates.sheet == .confirm }, "the update's confirmation")
        XCTAssertEqual(appUpdates.confirmation?.apps, ["example"], "Example+'s update, and only it")
        await eventually({ self.showsExamplePage(window) }, "Example+'s page")
        XCTAssertNil(config.updateRequest, "the page took the request")
    }

    /// From another app's page, Bravo's, which has an update too, Example+'s
    /// chip opens Example+'s page and its update, and only it: Bravo's page
    /// never opens one.
    func test_from_another_apps_page_the_chip_opens_only_its_apps_update() async throws {
        try AccessibilityTree.requireServed()
        let (window, appUpdates, config) = try await updatesWindow(on: .app("bravo"))
        let onBravo = showsPage(window, headline: "Update available: App Store 3.0 · for Example iPhone")
        XCTAssertTrue(onBravo, "premise: Bravo's page")

        try clickButton(named: AppUpdateText.chipLabel(app: "Example+"), in: window)

        await eventually({ appUpdates.sheet == .confirm }, "the update's confirmation")
        XCTAssertEqual(appUpdates.confirmation?.apps, ["example"], "Example+'s update, not Bravo's")
        await eventually({ self.showsExamplePage(window) }, "Example+'s page")
        XCTAssertNil(config.updateRequest, "the page took the request")
    }

    /// A page takes only its own app's request: one for another app opens
    /// nothing and stays for that app's page; one for this app opens its
    /// update, once. The page hosted alone, with no sidebar to select it.
    func test_a_page_takes_only_its_own_apps_update_request() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example", to: "2.0"), F.app("bravo", to: "3.0")]),
                              full: F.planLine([F.app("example", to: "2.0")], quick: false))
        let (appUpdates, config) = try stores(cli)
        appUpdates.announce = { _ in }
        await appUpdates.checkIfDue()
        XCTAssertNotNil(appUpdates.plans["bravo"], "premise: Bravo has an update too")
        let h = hosted(detail(F.appRecord("example", displayName: "Example+"), config: config, appUpdates: appUpdates),
                       size: NSSize(width: 1000, height: 800))
        addTeardownBlock { appUpdates.closeSheet() }
        settle(h, seconds: 0.8)

        config.updateRequest = "bravo"
        settle(h, seconds: 0.5)
        XCTAssertNil(appUpdates.sheet, "Bravo's request opened an update on Example+'s page")
        XCTAssertEqual(config.updateRequest, "bravo", "Example+'s page took Bravo's request")

        config.updateRequest = "example"
        await eventually({ appUpdates.sheet == .confirm }, "Example+'s request opens its update")
        XCTAssertEqual(appUpdates.confirmation?.apps, ["example"])
        XCTAssertNil(config.updateRequest, "the request was used up")
    }

    /// While Update… on the page waits (here, as Example+ is a Sideload app
    /// on a free Apple ID), the chip does what a click on the row does:
    /// Example+'s page, and no update.
    func test_while_update_waits_the_chip_opens_the_page_only() async throws {
        try AccessibilityTree.requireServed()
        let (window, appUpdates, config) = try await updatesWindow(free: true)
        XCTAssertEqual(config.account, .free, "premise: a free Apple ID")

        try clickButton(named: AppUpdateText.chipLabel(app: "Example+"), in: window)

        await eventually({ self.showsExamplePage(window) }, "Example+'s page")
        await eventually({ config.updateRequest == nil }, "the page took the request")
        try await Task.sleep(nanoseconds: 500_000_000)
        let update = try AccessibilityTree.nodes(in: window)
            .first { $0.role == kAXButtonRole && $0.name == AppUpdateText.buttonTitle }
        XCTAssertEqual(update?.enabled, false, "premise: the page's Update… waits")
        XCTAssertNil(appUpdates.sheet, "no update opened")
        XCTAssertNil(appUpdates.confirmation, "no update opened")
        XCTAssertNil(window.attachedSheet, "nothing over the window")
    }

    /// While Update… on the page waits (here, as an update of Bravo holds
    /// the busy slot), the chip's request for this page's app opens
    /// nothing: the chip has done what a click on the row does, shown the
    /// page. The request is used up. The page hosted alone, waiting on the
    /// slot; the window's test above waits on a build refusal.
    func test_while_update_waits_a_request_for_the_update_opens_nothing() async throws {
        try AccessibilityTree.requireServed()
        let cli = try fakeCLI(quick: F.planLine([F.app("example", to: "2.0"), F.app("bravo", to: "3.0")]),
                              full: F.planLine([F.app("example", to: "2.0")], quick: false))
        let (appUpdates, config) = try stores(cli)
        appUpdates.announce = { _ in }
        await appUpdates.checkIfDue()
        let h = hosted(detail(F.appRecord("example", displayName: "Example+"), config: config, appUpdates: appUpdates),
                       size: NSSize(width: 1000, height: 800))
        addTeardownBlock { appUpdates.closeSheet() }
        settle(h, seconds: 0.8)
        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]), "premise: the slot was free")
        defer { config.endUpdate() }
        settle(h, seconds: 0.3)
        let update = try AccessibilityTree.nodes(in: h.window)
            .first { $0.role == kAXButtonRole && $0.name == AppUpdateText.buttonTitle }
        XCTAssertEqual(update?.enabled, false, "premise: the page's Update… waits")

        config.updateRequest = "example"
        await eventually({ config.updateRequest == nil }, "the page took the request")
        settle(h, seconds: 0.5)
        XCTAssertNil(appUpdates.sheet, "no update opened")
        XCTAssertNil(appUpdates.confirmation, "no update opened")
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

        XCTAssertTrue(found.contains { ($0.value as? String) == "Update available: App Store 2026.47.0 · 1 tweak · for Example iPhone" })
        let button = try XCTUnwrap(found.first { $0.role == kAXButtonRole && $0.name == "Update…" })
        XCTAssertEqual(button.enabled, true)
        XCTAssertEqual(button.help, "where it goes")
    }

    /// With an update, the page's status line says when the app was
    /// delivered, never Up to date, and its dot isn't green: the update
    /// line under it says the update. With none, Up to date with a green
    /// dot, as before.
    func test_with_an_update_the_status_line_never_says_up_to_date_and_its_dot_isnt_green() async throws {
        try AccessibilityTree.requireServed()
        let green = try AppPageLayoutBTests.drawn(Palette.success)
        let pushed = Date().addingTimeInterval(-3 * 86_400)
        let delivery = #"{"type":"delivery-state","app":"example","kind":"current","#
            + #""summary":"Up to date with the last delivery.","reasons":[],"#
            + #""pushed_at":"\#(DateHelpers.iso8601.string(from: pushed))"}"#
        for update in [true, false] {
            let plan = update ? F.app("example", to: "2.1.0") : F.app("example", install: false)
            let cli = try fakeCLI(quick: F.planLine([plan]),
                                  list: [F.appLine("example", displayName: "Example+"), delivery].joined(separator: "\n"))
            let (appUpdates, config) = try stores(cli)
            _ = try await config.loadApps()
            await appUpdates.checkIfDue()
            XCTAssertEqual(appUpdates.plans["example"]?.hasUpdate, update, "premise: an update, \(update)")
            XCTAssertEqual(config.deliveryStates["example"]?.kind, .current, "premise: up to date with its delivery")
            let h = hosted(detail(F.appRecord("example", displayName: "Example+"), config: config, appUpdates: appUpdates),
                           size: NSSize(width: 900, height: 700))
            try await Task.sleep(nanoseconds: 800_000_000)
            settle(h)
            let nodes = try AccessibilityTree.nodes(in: h.window)
            let texts = nodes.compactMap { $0.value as? String }
            let words = update ? AppStatusLine.delivered(at: pushed, now: Date())
                : AppStatusLine.text(.idle(.current, deliveredAt: pushed), now: Date())
            let line = try XCTUnwrap(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == words },
                                     "the status line, \(words): \(texts)")
            let dot = try AppPageLayoutBTests.statusDot(before: line, in: h.window)
            if update {
                XCTAssertFalse(texts.contains { $0.hasPrefix(DeliveryKind.current.statusLabel) },
                               "no Up to date beside an update: \(texts)")
                XCTAssertTrue(texts.contains { $0.hasPrefix("Update available:") }, "premise: the update line: \(texts)")
                XCTAssertFalse(AppPageLayoutBTests.same(dot, green), "the dot isn't green beside an update: \(dot)")
            } else {
                XCTAssertTrue(AppPageLayoutBTests.same(dot, green), "Up to date's dot is green, as before: \(dot)")
            }
            takeDown(h)
        }
    }

    /// Example+'s page with the update `plan` says, in a window like Graft's
    /// of `size`, beside a sidebar at its usual 260 pt.
    private func updatePage(_ plan: [String: Any], size: NSSize) async throws -> Hosted {
        let cli = try fakeCLI(quick: F.planLine([plan]))
        let (appUpdates, config) = try stores(cli)
        await appUpdates.checkIfDue()
        let pane = detail(F.appRecord("example", displayName: "Example+"), config: config, appUpdates: appUpdates)
        let h = AppPageLayoutBTests.hostedResizable(
            NavigationSplitView {
                List { Text("Bravo"); Text("Example+") }
                    .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
            } detail: { pane },
            size: size, fullSize: true)
        // The page's own loads, then its layout.
        try await Task.sleep(nanoseconds: 800_000_000)
        settle(h, seconds: 0.3)
        return h
    }

    /// Where `node` sits on screen, from the tree.
    private func frame(_ node: AccessibilityTree.Node?, _ what: String,
                       file: StaticString = #filePath, line: UInt = #line) throws -> CGRect {
        try XCTUnwrap(node.flatMap(AccessibilityTree.frame(of:)), "no \(what)", file: file, line: line)
    }

    /// Update… comes right after the headline, on its line, at the regular
    /// size, in a wide window and in the narrowest: no Spacer pushes it to
    /// the line's far end.
    func test_update_follows_the_headline_at_the_regular_size_at_1200_and_at_900() async throws {
        try AccessibilityTree.requireServed()
        let regular = try regularButtonHeight(AppUpdateText.buttonTitle)
        let headline = "Update available: App Store 2026.47.0 · for Example iPhone"
        for size in [NSSize(width: 1200, height: 780), NSSize(width: Metrics.windowMinWidth, height: 612)] {
            let h = try await updatePage(F.app("example", to: "2026.47.0"), size: size)
            let nodes = try AccessibilityTree.nodes(in: h.window)
            let text = try frame(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == headline },
                                 "headline at \(size.width)")
            let update = try frame(nodes.first { $0.role == kAXButtonRole && $0.name == AppUpdateText.buttonTitle },
                                   "Update… at \(size.width)")
            let gap = update.minX - text.maxX
            XCTAssertGreaterThanOrEqual(gap, 0, "Update… after the headline at \(size.width): \(text), \(update)")
            XCTAssertLessThanOrEqual(gap, Metrics.controlGap + 4,
                                     "Update… right after the headline at \(size.width), \(gap) pt from it")
            XCTAssertTrue(update.minY < text.midY && text.midY < update.maxY,
                          "on the headline's line at \(size.width): \(text), \(update)")
            XCTAssertEqual(update.height, regular, accuracy: 1,
                           "a regular button's height at \(size.width), not a small one's: \(update)")
            let content = try XCTUnwrap(h.window.contentView)
            XCTAssertEqual(content.bounds.size.width, size.width, accuracy: 0.5, "the window widened")
            XCTAssertEqual(content.bounds.size.height, size.height, accuracy: 0.5, "the window grew")
        }
    }

    /// In the narrowest window, a headline too long to share its line with
    /// Update… (a long version, three tweaks, three devices) wraps whole, in
    /// the line's width, and Update… goes under it, at its left edge, at the
    /// regular size. The window keeps its size.
    func test_a_long_headline_wraps_whole_with_update_under_it_in_the_narrowest_window() async throws {
        try AccessibilityTree.requireServed()
        let regular = try regularButtonHeight(AppUpdateText.buttonTitle)
        let version = "2026.47.0 (build 20261209.1234567890) release candidate 12 for iPhone and iPad"
        let plan = F.app("example", to: version, tweaks: [F.tweak("a.deb"), F.tweak("b.deb"), F.tweak("c.deb")],
                         targets: [F.target("iPhone 15 Pro"), F.target("iPad mini", udid: F.pad),
                                   F.target("Spare iPhone", udid: F.spare)])
        let headline = "Update available: App Store \(version) · 3 tweaks · for iPhone 15 Pro, iPad mini, and Spare iPhone"
        let size = NSSize(width: Metrics.windowMinWidth, height: 612)
        let h = try await updatePage(plan, size: size)

        let nodes = try AccessibilityTree.nodes(in: h.window)
        let text = try frame(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == headline },
                             "headline: \(nodes.compactMap { $0.value as? String })")
        let update = try frame(nodes.first { $0.role == kAXButtonRole && $0.name == AppUpdateText.buttonTitle },
                               "Update…")
        // As tall as the whole headline is at the width it was given.
        let whole = NSHostingView(rootView: Text(headline).font(AppFont.body)
            .frame(width: text.width + 1, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)).fittingSize.height
        XCTAssertGreaterThanOrEqual(text.height + 1, whole, "the headline is cut short: \(text), whole \(whole) pt tall")
        XCTAssertGreaterThanOrEqual(update.minY, text.maxY - 1, "Update… under the headline: \(text), \(update)")
        XCTAssertEqual(update.minX, text.minX, accuracy: 1, "at the headline's left edge: \(text), \(update)")
        XCTAssertEqual(update.height, regular, accuracy: 1, "a regular button's height: \(update)")
        let content = try XCTUnwrap(h.window.contentView)
        XCTAssertEqual(content.bounds.size.width, size.width, accuracy: 0.5, "the window widened")
        XCTAssertEqual(content.bounds.size.height, size.height, accuracy: 0.5, "the window grew")
    }

    /// A device block is a note, and Update stays offered (review S3).
    func test_a_blocked_app_shows_its_reason_and_keeps_its_button() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0",
                                                                     blocked: "Example iPad isn't connected"))))

        let found = try nodes(AppUpdateLine(line: line, isBusy: false) {})

        XCTAssertTrue(found.contains { ($0.value as? String) == "Example iPad isn't connected" })
        XCTAssertEqual(found.filter { $0.role == kAXButtonRole }.map(\.name), ["Update…"])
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

    /// The devices a new build installs on are named on the headline.
    func test_the_line_names_the_devices_it_installs_on() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Spare iPhone", udid: F.spare),
        ]))))

        let found = try nodes(AppUpdateLine(line: line, isBusy: false) {})

        XCTAssertTrue(found.contains { ($0.value as? String) == "Update available: App Store 2.0 · for Example iPhone and Spare iPhone" })
        XCTAssertNotNil(found.first { $0.role == kAXButtonRole && $0.name == "Update…" })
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

    /// B5: before the App Store is set up, the line's button names where it
    /// goes, whole in the narrowest pane, and opens Settings there.
    func test_before_the_app_store_is_set_up_the_line_offers_open_app_store_settings() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app(
            "example", to: "2.0", skipped: CLIContract.Update.decryptionNotSetUp, install: false,
            nothingToDo: true))))
        final class Opened { var count = 0 }
        let opened = Opened()
        let box = hosted(AppUpdateLine(line: line, isBusy: false, onOpenSettings: { opened.count += 1 }) {},
                         width: PaneFit.widestSidebarWidth - 2 * Metrics.paneGutter)
        settle(box)

        let found = try AccessibilityTree.nodes(in: box.window)
        XCTAssertEqual(found.filter { $0.role == kAXButtonRole }.map(\.name), ["Open App Store settings"])
        let button = try XCTUnwrap(found.first { $0.role == kAXButtonRole })
        let shown = try XCTUnwrap(AccessibilityTree.frame(of: button), "no frame")
        let words = ("Open App Store settings" as NSString)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]).width
        XCTAssertGreaterThan(shown.width, words, "the label is cut: the button is \(shown.width) pt, its words \(words)")
        try clickButton(named: "Open App Store settings", in: box.window)
        XCTAssertEqual(opened.count, 1)
    }

    func test_while_busy_the_button_waits() throws {
        try AccessibilityTree.requireServed()
        let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example"))))

        let found = try nodes(AppUpdateLine(line: line, isBusy: true) {})
        let button = try XCTUnwrap(found.first { $0.role == kAXButtonRole })

        XCTAssertEqual(button.name, "Update…")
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
            showSettings: { _ in }, playCover: .inert, appUpdates: appUpdates, jit: jit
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
        let ready = try button("Update…")
        XCTAssertEqual(ready?.enabled, true, "premise")

        XCTAssertTrue(jit.start(app: "example", appName: app.shownName, device: try JITStoreTests.device(),
                                livecontainer: true))
        jit.hide()
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        settle(h)
        let inSession = try button("Update…")
        let update = try XCTUnwrap(inSession)
        XCTAssertEqual(update.enabled, false)
        XCTAssertEqual(update.help, JITStore.buildWait(appName: app.shownName, running: true))
        XCTAssertNil(appUpdates.confirmation)

        jit.quitStop()
        await jit.waitForEnd()
        settle(h)
        let afterSession = try button("Update…")
        XCTAssertEqual(afterSession?.enabled, true, "it doesn't wait once the session ended")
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
        XCTAssertTrue(found.contains { ($0.value as? String) == "Update available: App Store 2026.47.0 · for Example iPhone" })
        XCTAssertEqual(found.first { $0.role == kAXButtonRole && $0.name == "Update…" }?.enabled, true)

        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]))
        settle(h)
        found = try AccessibilityTree.nodes(in: h.window)
        XCTAssertEqual(found.first { $0.role == kAXButtonRole && $0.name == "Update…" }?.enabled, false)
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
    /// The offered install's name on the page: Build & Install, named for
    /// its device, so it isn't taken for the header's Build & Install.
    static let offeredName = "Build & Install on Example iPad"

    /// `account`, when given, is the Apple ID `--list` names ("free",
    /// "paid").
    private func offeredPane(devices lines: [String], jit: JITStore? = nil, account: String? = nil) async throws
        -> (Hosted, ConfigStore, ScriptCLI) {
        let plan = F.planLine([F.app("example", targets: [
            F.target("Example iPhone", install: false),
            F.target("Example iPad", udid: F.pad, install: false, installSkipped: "Re-installed an older build",
                     manualInstall: true),
        ])])
        let listed = (account.map { [#"{"type":"account","account":"\#($0)"}"#] } ?? []) + [Self.appLine]
        let cli = try ScriptCLI("""
        case " $* " in
          *" --list "*) printf '%s\\n' \(listed.map { "'\($0)'" }.joined(separator: " ")) ;;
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
            showSettings: { _ in }, playCover: .inert, appUpdates: appUpdates, jit: jit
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

    /// J3 (the release review): an offered Build & Install waits while its
    /// app is open with JIT, with Build & Install's words.
    func test_an_offered_install_waits_while_its_app_is_open_with_jit() async throws {
        try AccessibilityTree.requireServed()
        let jit = try jitStore()
        let (h, config, cli) = try await offeredPane(devices: [
            Self.deviceLine(F.phone, "Example iPhone", isDefault: true), Self.deviceLine(F.pad, "Example iPad"),
        ], jit: jit)
        func install() throws -> AccessibilityTree.Node? {
            try AccessibilityTree.nodes(in: h.window).first { $0.role == kAXButtonRole && $0.name == Self.offeredName }
        }
        let ready = try install()
        XCTAssertEqual(ready?.enabled, true, "premise")

        XCTAssertTrue(jit.start(app: "example", appName: "Example+", device: try JITStoreTests.device(),
                                livecontainer: true))
        jit.hide()
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        settle(h)
        let inSession = try install()
        let waiting = try XCTUnwrap(inSession)
        XCTAssertEqual(waiting.enabled, false)
        XCTAssertEqual(waiting.help, JITStore.buildWait(appName: "Example+", running: true))
        XCTAssertFalse(cli.argv().contains(where: Self.isBuild))
        XCTAssertNil(config.devicePick(for: "example"))

        jit.quitStop()
        await jit.waitForEnd()
    }

    /// J3 (the release review): a press that reaches the offered Build &
    /// Install before the pane redrew for a session, the button still enabled, is refused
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
        let onPane = try AccessibilityTree.nodes(in: h.window)
        let node = try XCTUnwrap(onPane.first { $0.role == kAXButtonRole && $0.name == Self.offeredName })
        XCTAssertEqual(node.enabled, true, "premise: nothing runs yet, so the button is ready")
        let frame = try XCTUnwrap(AccessibilityTree.frame(of: node), "the offered Build & Install has no frame")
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

        try clickButton(named: Self.offeredName, in: h.window)

        var build: String?
        await eventually({
            build = cli.argv().first(where: Self.isBuild)
            return build != nil
        }, "the offered Build & Install never started a build")
        XCTAssertEqual(build, "--json --device \(F.pad) example")
    }

    /// Its device unplugged, the offered install waits, saying so, rather
    /// than going to the device that is connected, which the app was never
    /// on (review part 2, 3B).
    func test_an_offered_install_waits_while_its_device_is_unplugged() async throws {
        try AccessibilityTree.requireServed()
        let (h, config, _) = try await offeredPane(devices: [Self.deviceLine(F.spare, "Spare iPhone")])

        let onPane = try AccessibilityTree.nodes(in: h.window)
        let button = try XCTUnwrap(onPane.first { $0.role == kAXButtonRole && $0.name == Self.offeredName })
        XCTAssertEqual(button.enabled, false)
        XCTAssertEqual(button.help, "Example iPad isn't connected. Connect it to install the update there.")
        XCTAssertNil(config.devicePick(for: "example"))
    }

    /// The offered install's block, in words (spec §11.1, review part 2,
    /// 3B): its device unplugged says so; a device that can take the build
    /// blocks nothing.
    func test_an_offered_installs_block_says_its_device_isnt_connected() throws {
        XCTAssertEqual(AppDetailView.offeredBlock(.overrideMissing(udid: F.pad, name: "Example iPad"),
                                                  device: "Example iPad"),
                       "Example iPad isn't connected. Connect it to install the update there.")
        XCTAssertNil(AppDetailView.offeredBlock(.thisBuild(name: "Example iPad", mode: "LiveContainer",
                                                           then: BuildTargetBar.askEachTime), device: "Example iPad"))
        let missing = BuildTarget.liveContainerMissing(name: "Example iPad", udid: F.pad, kind: "iPad")
        XCTAssertEqual(AppDetailView.offeredBlock(missing, device: "Example iPad"),
                       BuildTargetBar.explanation(for: missing))
        // A free Apple ID's: the LiveContainer button the bar shows it.
        let free = try XCTUnwrap(AppDetailView.offeredBlock(missing, device: "Example iPad", account: .free))
        XCTAssertTrue(free.contains("Set up LiveContainer… sets it up on this iPad"), free)
        XCTAssertEqual(free, BuildTargetBar.explanation(for: missing, account: .free))
    }

    /// On a free Apple ID, an offered install on a device without
    /// LiveContainer waits with the bar's words as the page asks for them,
    /// with the account: they name Set up LiveContainer…, the button the bar
    /// shows there.
    func test_on_a_free_account_an_offered_installs_wait_names_set_up_livecontainer() async throws {
        try AccessibilityTree.requireServed()
        let bare = Self.deviceLine(F.pad, "Example iPad").replacingOccurrences(
            of: #""livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345""#,
            with: #""livecontainer_bundle_id":null"#)
        let (h, config, _) = try await offeredPane(
            devices: [Self.deviceLine(F.phone, "Example iPhone", isDefault: true), bare], account: "free")
        XCTAssertEqual(config.account, .free, "premise: a free Apple ID")

        let onPane = try AccessibilityTree.nodes(in: h.window)
        let button = try XCTUnwrap(onPane.first { $0.role == kAXButtonRole && $0.name == Self.offeredName },
                                   "no offered install: \(onPane.filter { $0.role == kAXButtonRole }.map(\.name))")
        XCTAssertEqual(button.enabled, false, "premise: the offered install waits")
        let help = try XCTUnwrap(button.help, "the offered install has no tooltip")
        XCTAssertTrue(help.contains("Set up LiveContainer… sets it up on this iPad"),
                      "the offered install's wait, on a free Apple ID: \(help)")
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
        XCTAssertTrue(texts.contains("Example+ → Example iPhone · import in LiveContainer"), "its device, and the import")
        XCTAssertTrue(texts.contains("also used by Bravo: it will need an install afterward"))
        XCTAssertTrue(texts.contains("Developer Mode is off on Example iPad"))
        let toggle = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole })
        XCTAssertEqual(toggle.name, "Also install Bravo now")
        XCTAssertEqual((toggle.value as? NSNumber)?.boolValue, false, "off by default")
        XCTAssertNotNil(nodes.first { $0.role == kAXButtonRole && $0.name == "Update" && $0.enabled == true },
                        "one app ready: Update")
        XCTAssertNotNil(nodes.first { $0.role == kAXButtonRole && $0.name == "Cancel" })
        XCTAssertTrue(texts.contains("Update apps"), "sentence case: \(texts)")
        XCTAssertFalse(texts.contains { $0.contains("You'll import") },
                       "the import is said on the device's line: \(texts)")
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
        XCTAssertTrue(texts.contains("Example+ → Example iPad · import in LiveContainer"), "the second device's line names its app too")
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
        XCTAssertTrue(texts.contains("Couldn't check the App Store; showing the last known results."), "\(texts)")
        XCTAssertTrue(texts.contains("App Store 1.0 → 2.0: couldn't reach the App Store; Update downloads it when the App Store responds"))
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
        XCTAssertTrue(texts.contains("cyan exited with code 1. Remaining: the build and install."))
        XCTAssertTrue(texts.contains { $0.contains("→ Example+: Building") }, "the live log")
        let names = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(names.contains("Try again"))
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
        XCTAssertTrue(texts.contains("the install failed. Remaining: the install."))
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
                       ["Finishing the install, then stopping…", "Force stop is available"])

        var ended = stopping
        ended.finish(UpdateAppEndRecord(app: "example", ok: true, stopped: false, done: ["build"], left: [], error: nil))
        ended.isRunning = false
        XCTAssertEqual(AppUpdatesSheet.announcements(from: stopping, to: ended), ["Example+: Done", "Update finished"])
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
        XCTAssertEqual(AppUpdatesSheet.stopTitle(progress), "Stop now")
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
        let defaults = throwawayDefaults("AppUpdateViewsTests.self")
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
        let ready = try updateButton()
        XCTAssertEqual(ready?.enabled, true, "premise")

        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]))
        settle(pane)
        let duringBravo = try updateButton()
        XCTAssertEqual(duringBravo?.enabled, true, "an update of an app that doesn't use it")
        config.endUpdate()

        XCTAssertTrue(config.beginUpdate(apps: ["example"]))
        settle(pane)
        let duringExample = try updateButton()
        XCTAssertEqual(duringExample?.enabled, false, "example uses it")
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
    /// Edit App… or `graft --set-app-options` in Terminal does; the quick plan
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

    /// Composition (hands-on of 2.3): releasing a hold in Edit App… left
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

    /// Composition: one app's delivery switched outside Settings (its page,
    /// Edit App… or Terminal) is read with the next list, and the window
    /// then runs Settings' checks once. A change the checks don't read runs
    /// none.
    func test_the_window_reruns_settings_checks_when_one_apps_delivery_changes() async throws {
        let (cli, list) = try listFromFile([F.appLine("bravo"), F.appLine("example")])
        func checks() -> Int { cli.argv().filter { $0.contains("--check") }.count }
        let (appUpdates, config) = try stores(cli)
        let settings = SettingsStore(runner: cli.runner)
        let h = hosted(ContentView(store: config, adminShell: NoAdminShell(), appUpdates: appUpdates, settings: settings),
                       size: NSSize(width: 1100, height: 700))
        await eventually({ config.hasLoadedApps && settings.hasChecked }, timeout: 10, "the list read, the first checks")
        try await Task.sleep(for: .milliseconds(300))
        let first = checks()

        try [F.appLine("bravo", with: ["tweaks": ["example.deb"]]), F.appLine("example")].joined(separator: "\n")
            .write(to: list, atomically: true, encoding: .utf8)
        try await config.reload()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(checks(), first, "a tweak attached is not read by the checks")

        try [F.appLine("bravo", with: ["tweaks": ["example.deb"]]), F.appLine("example", delivery: "sideload")]
            .joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
        try await config.reload()
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertEqual(config.apps.last?.delivery, .sideload, "premise: the switch was read")
        XCTAssertEqual(checks(), first + 1, "the checks ran once for the switch: \(cli.argv())")
        _ = h
    }

    /// The launch's plan, made before the window's first `--devices` listed
    /// the iPad, says the iPad isn't connected. That first listing holds
    /// it, and the window passes it to the store: the plan is read again.
    func test_the_first_device_listing_reads_again_a_plan_that_waits_for_a_device() async throws {
        let pad = #"{"type":"device","udid":"\#(F.pad)","name":"Example iPad","model":"iPad14,1","#
            + #""ios_version":"26.1","connection_type":"USB","device_class":"ipad","livecontainer_bundle_id":null}"#
        try await assertTheFirstListingReadsThePlanAgain([pad, #"{"type":"devices-end","count":1,"failed":0}"#])
    }

    /// The same, with the iPad locked on Wi-Fi: the listing couldn't read
    /// it, and usbmux lists it by its network name. The window passes it to
    /// the store by the UDID it was seen as (`seen_as`), which is the one
    /// the plan waits for, and the plan is read again.
    func test_a_device_the_listing_couldnt_read_reaches_the_store_by_the_udid_it_was_seen_as() async throws {
        let locked = #"{"type":"device-error","udid":"02:00:00:00:00:01@fe80::ff:fe00:1","error":"locked","#
            + #""seen_as":"\#(F.pad)"}"#
        try await assertTheFirstListingReadsThePlanAgain([locked, #"{"type":"devices-end","count":0,"failed":1}"#])
    }

    /// The window over a launch's plan that waits for the iPad, and a first
    /// `--devices` that prints `listing` once the plan is in: the listing
    /// reads the plan again, for every app.
    private func assertTheFirstListingReadsThePlanAgain(_ listing: [String],
                                                        file: StaticString = #filePath,
                                                        line: UInt = #line) async throws {
        let listed = FileManager.default.temporaryDirectory.appending(path: "devices-go-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: listed) }
        let waiting = F.planLine([F.app("example", targets: [
            F.target("Example iPhone", install: false),
            F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
        ])])
        // The first listing answers once `listed` exists; the poll's brief
        // listing fails, so it lists nothing more.
        let cli = try ScriptCLI("""
        case "$*" in
        *--quick*)
        cat <<'EOF'
        \(waiting)
        EOF
        ;;
        *--brief*)
        exit 1
        ;;
        *--devices*)
        i=0
        while [ ! -e '\(listed.path)' ] && [ $i -lt 400 ]; do sleep 0.05; i=$((i+1)); done
        cat <<'EOF'
        \(listing.joined(separator: "\n"))
        EOF
        ;;
        *--list*)
        cat <<'EOF'
        \(F.appLine("example"))
        EOF
        ;;
        esac
        """, test: self)
        func quickPlans() -> Int { cli.argv().filter { $0.hasSuffix("--plan --quick") }.count }
        let (appUpdates, config) = try stores(cli)
        let h = hosted(ContentView(store: config, adminShell: NoAdminShell(), appUpdates: appUpdates),
                       size: NSSize(width: 1100, height: 700))
        await eventually({ appUpdates.plans["example"]?.waitingTargets.isEmpty == false && !appUpdates.isChecking },
                         timeout: 10, "premise: the launch's plan waits for the iPad", file: file, line: line)
        XCTAssertTrue(cli.argv().contains("--json --devices"), "premise: the first listing has started, and waits",
                      file: file, line: line)
        XCTAssertEqual(quickPlans(), 1, "premise", file: file, line: line)

        FileManager.default.createFile(atPath: listed.path, contents: nil)

        await eventually({ quickPlans() == 2 }, timeout: 10, "the first listing reads the plan again",
                         file: file, line: line)
        XCTAssertEqual(cli.argv().filter { $0.hasSuffix("--plan --quick") }.last, "--json --update --all --plan --quick",
                       file: file, line: line)
        _ = h
    }

    /// What the window passes the store as listed is what the CLI counts as
    /// connected: each device it read, and each one on usbmux it couldn't
    /// read, by the UDID it was seen as when usbmux listed it by its network
    /// name. Not a paired Apple TV that didn't answer.
    func test_the_window_lists_the_devices_the_cli_counts_as_connected() throws {
        let phoneLine = #"{"type":"device","udid":"\#(F.phone)","name":"Example iPhone","model":"iPhone16,1","#
            + #""ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":null}"#
        let tvLine = #"{"type":"device","udid":"0000XXXX-XXXXXXXXXXXXXX0A","name":"Example TV","model":"AppleTV14,1","#
            + #""ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","#
            + #""reachable":false}"#
        guard case let .device(phone) = try BuildEvent.decode(line: phoneLine),
              case let .device(tv) = try BuildEvent.decode(line: tvLine) else { return XCTFail("not device events") }
        let lockedOnWiFi = DeviceErrorRecord(udid: "02:00:00:00:00:01@fe80::ff:fe00:1", error: "locked", seenAs: F.pad)
        let lockedOnUSB = DeviceErrorRecord(udid: F.spare, error: "locked")

        XCTAssertEqual(ContentView.connectedUDIDs([phone, tv], errors: [lockedOnWiFi, lockedOnUSB]),
                       [F.phone, F.pad, F.spare])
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
            says: "App Store 1.0 → 2.0: couldn't reach the App Store; Update downloads it when the App Store responds")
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
            says: "a.deb 1.0 → 1.1 from repo.example.com: couldn't reach canister.me; Update downloads it when canister.me responds")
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
