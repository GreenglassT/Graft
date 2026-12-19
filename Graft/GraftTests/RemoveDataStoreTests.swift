import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// Help › Remove Graft's Data…: the listing, what is checked to start with,
/// the refusal while Graft works, and what a removal reports.
///
/// The CLI is a script (`ScriptCLI`) that logs its argv and prints canned
/// events in the shape `graft_ipa/remove_data.py` writes them; what it
/// finds and removes is tested on the Python side
/// (tests/test_remove_data.py). The hold is a private one over
/// `TerminationHoldTests.FakeControl`, and removing the app's settings and
/// quitting are closures that count. Nothing here touches a real file,
/// keychain or preference.
@MainActor
final class RemoveDataStoreTests: XCTestCase {
    private var settingsRemoved = 0
    private var quits = 0
    private let control = TerminationHoldTests.FakeControl()
    private lazy var hold = TerminationHold(control: control)

    // MARK: Fixtures

    private static func item(
        _ id: String, group: String = "files", groupTitle: String = "Graft's folders",
        title: String? = nil, size: Int? = 100, present: Bool? = true, isDefault: Bool = true,
        removable: Bool = true, keychain: [[String: String]] = [], note: String? = nil
    ) -> String {
        let payload: [String: Any] = [
            "type": "data-item", "id": id, "group": group, "group_title": groupTitle,
            "title": title ?? "Title of \(id)", "detail": "What \(id) is.",
            "note": note as Any? ?? NSNull(), "how": NSNull(),
            "paths": keychain.isEmpty ? ["/Users/example/\(id)"] : [],
            "keychain": keychain, "size_bytes": size as Any? ?? NSNull(),
            "present": present as Any? ?? NSNull(), "default": isDefault, "removable": removable,
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return String(data: data, encoding: .utf8)!
    }

    private static let end = #"{"type":"data-items-end","count":7,"total_bytes":300,"keychain":"checked"}"#

    private static let listing = [
        item("config"),
        item("cache", size: 5_000_000),
        item("state", size: 0, present: false),
        item("appstore-signin", group: "app-store", groupTitle: "App Store", size: nil,
             keychain: [["service": "ipatool-auth.service", "account": "account"]],
             note: "If you use ipatool on its own, it signs in with these same items."),
        item("passwords", group: "passwords", groupTitle: "Passwords", size: nil, isDefault: false,
             keychain: [["service": "graft", "account": "p12-ABCDE12345"]]),
        item("app-settings", group: "app", groupTitle: "Graft.app", size: 2000, removable: false),
        item("kept-cache_dir", group: "kept", groupTitle: "Not removed", isDefault: false, removable: false),
        end,
    ].joined(separator: "\n")

    private static func removed(_ id: String, ok: Bool = true, freed: Int = 100) -> String {
        let failed = ok ? "[]" : #"[{"what":"/Users/example/\#(id)","reason":"Operation not permitted"}]"#
        return #"{"type":"data-removed","id":"\#(id)","ok":\#(ok),"dry_run":false,"removed":[],"failed":\#(failed),"freed_bytes":\#(freed)}"#
    }

    /// A graft that lists on `--remove-data` alone and prints `removal` when
    /// `--items` is given, exiting `status` then.
    private func fakeCLI(removal: String = "", status: Int = 0) throws -> ScriptCLI {
        try ScriptCLI("""
        case "$*" in
        *--items*)
        cat <<'EOF'
        \(removal)
        EOF
        exit \(status) ;;
        *)
        cat <<'EOF'
        \(Self.listing)
        EOF
        ;;
        esac
        """, test: self)
    }

    private func store(_ cli: ScriptCLI) -> RemoveDataStore {
        RemoveDataStore(
            runner: cli.runner, hold: hold,
            removeAppSettings: { [weak self] in self?.settingsRemoved += 1 },
            quit: { [weak self] in self?.quits += 1 }
        )
    }

    // MARK: The listing

    func test_the_listing_decodes_what_the_cli_writes() throws {
        let events = Self.listing.buildEvents()
        XCTAssertEqual(events.count, 8)
        guard case let .dataItem(signIn) = events[3] else { return XCTFail("\(events[3])") }
        XCTAssertEqual(signIn.id, "appstore-signin")
        XCTAssertEqual(signIn.groupTitle, "App Store")
        XCTAssertEqual(signIn.keychain, [DataItemRecord.KeychainEntry(service: "ipatool-auth.service", account: "account")])
        XCTAssertNil(signIn.sizeBytes)
        guard case let .dataItemsEnd(end) = events[7] else { return XCTFail("\(events[7])") }
        XCTAssertEqual(end.keychain, DataItemsEndRecord.keychainChecked)
    }

    func test_what_is_checked_to_start_with() async throws {
        let cli = try fakeCLI()
        let sut = store(cli)

        await sut.load()

        XCTAssertEqual(cli.argv(), ["--json --remove-data"])
        XCTAssertEqual(sut.phase, .listed)
        XCTAssertEqual(sut.chosen, ["config", "cache", "appstore-signin", "app-settings"],
                       "the passwords are off, and what the user chose is never offered")
        XCTAssertEqual(sut.shown.map(\.id).contains("state"), false, "nothing there, not shown")
        XCTAssertEqual(sut.groups.map(\.title),
                       ["Graft's folders", "App Store", "Passwords", "Graft.app", "Not removed"])
        let kept = try XCTUnwrap(sut.items.first { $0.id == "kept-cache_dir" })
        XCTAssertFalse(RemoveDataStore.isChoosable(kept))
        XCTAssertEqual(sut.chosenBytes, 100 + 5_000_000 + 2000)
        XCTAssertTrue(sut.canRemove)
    }

    func test_an_item_the_keychain_couldnt_answer_for_has_no_checkbox() throws {
        let line = Self.item("passwords", size: nil, present: nil,
                             keychain: [["service": "graft", "account": "p12-ABCDE12345"]])
        guard case let .dataItem(record) = try BuildEvent.decode(line: line) else { return XCTFail() }
        XCTAssertFalse(RemoveDataStore.isChoosable(record))
        XCTAssertEqual(RemoveDataSheet.sizeText(record), "Couldn't check")
    }

    func test_a_listing_that_failed_says_why() async throws {
        let cli = try ScriptCLI("echo 'error: something broke' >&2; exit 1", test: self)
        let sut = store(cli)

        await sut.load()

        guard case let .failed(message) = sut.phase else { return XCTFail("\(sut.phase)") }
        XCTAssertTrue(message.contains("Something broke"), message)
        XCTAssertFalse(sut.canRemove)
    }

    // MARK: Refusing while Graft works

    func test_nothing_is_removed_while_graft_works() async throws {
        let cli = try fakeCLI(removal: Self.removed("config"))
        let sut = store(cli)
        await sut.load()
        let ticket = hold.begin(TerminationHold.building, stop: nil)
        defer { hold.end(ticket) }

        sut.refreshWork()
        XCTAssertFalse(sut.canRemove)
        XCTAssertEqual(RemoveDataStore.refusal(sut.working),
                       "Graft is building and installing an app. Wait for it to finish, then remove its data.")

        await sut.remove()

        XCTAssertEqual(cli.argv(), ["--json --remove-data"], "no removal ran")
        XCTAssertEqual(settingsRemoved, 0)
        XCTAssertEqual(sut.phase, .listed)
    }

    func test_work_that_starts_after_the_sheet_opened_still_stops_it() async throws {
        let cli = try fakeCLI(removal: Self.removed("config"))
        let sut = store(cli)
        await sut.load()
        sut.refreshWork()
        XCTAssertTrue(sut.canRemove)
        let ticket = hold.begin(TerminationHold.gettingFromAppStore, stop: nil)
        defer { hold.end(ticket) }

        await sut.remove()

        XCTAssertEqual(cli.argv().count, 1)
        XCTAssertNil(RemoveDataStore.refusal([]))
    }

    // MARK: Removing

    func test_removing_sends_exactly_whats_checked_and_the_app_removes_its_own_settings() async throws {
        let removal = [Self.removed("config", freed: 100), Self.removed("cache", freed: 5_000_000),
                       Self.removed("passwords", freed: 0),
                       #"{"type":"data-removal-end","ok":true,"dry_run":false,"removed":["config","cache","passwords"],"failed":[],"freed_bytes":5000100}"#]
            .joined(separator: "\n")
        let cli = try fakeCLI(removal: removal)
        let sut = store(cli)
        await sut.load()
        sut.chosen.insert("passwords")
        sut.chosen.remove("appstore-signin")

        await sut.remove()

        XCTAssertEqual(cli.argv().last, "--json --remove-data --items config,cache,passwords",
                       "in listing order; never the app's settings, never all")
        XCTAssertEqual(settingsRemoved, 1)
        guard case let .done(summary) = sut.phase else { return XCTFail("\(sut.phase)") }
        XCTAssertEqual(summary.removed.map(\.title),
                       ["Title of config", "Title of cache", "Title of passwords", "Title of app-settings"])
        XCTAssertTrue(summary.failed.isEmpty)
        XCTAssertTrue(summary.removedFolders)
        XCTAssertTrue(control.isLetGo(TerminationHold.removingData), "held while it ran, then let go")
        XCTAssertTrue(control.isBalanced)
    }

    func test_only_the_apps_settings_needs_no_cli() async throws {
        let cli = try fakeCLI()
        let sut = store(cli)
        await sut.load()
        sut.chosen = ["app-settings"]

        await sut.remove()

        XCTAssertEqual(cli.argv(), ["--json --remove-data"])
        XCTAssertEqual(settingsRemoved, 1)
        guard case let .done(summary) = sut.phase else { return XCTFail("\(sut.phase)") }
        XCTAssertFalse(summary.removedFolders)
    }

    func test_what_wasnt_removed_is_said_with_why() async throws {
        let cli = try fakeCLI(removal: Self.removed("cache", ok: false, freed: 10), status: 1)
        let sut = store(cli)
        await sut.load()
        sut.chosen = ["config", "cache"]

        await sut.remove()

        guard case let .done(summary) = sut.phase else { return XCTFail("\(sut.phase)") }
        XCTAssertEqual(summary.failed.map(\.title), ["Title of cache", "Title of config"])
        XCTAssertEqual(summary.failed.first?.reasons, ["/Users/example/cache: Operation not permitted"])
        XCTAssertTrue(summary.removed.isEmpty)
        XCTAssertTrue(control.isBalanced)
    }

    func test_quit_removes_the_apps_settings_once_more_first() async throws {
        let cli = try fakeCLI()
        let sut = store(cli)
        await sut.load()
        sut.chosen = ["app-settings"]
        await sut.remove()

        sut.quitGraft()

        XCTAssertEqual(settingsRemoved, 2)
        XCTAssertEqual(quits, 1)
    }

    func test_quit_after_keeping_the_settings_leaves_them() async throws {
        let cli = try fakeCLI(removal: Self.removed("cache"))
        let sut = store(cli)
        await sut.load()
        sut.chosen = ["cache"]
        await sut.remove()

        sut.quitGraft()

        XCTAssertEqual(settingsRemoved, 0)
        XCTAssertEqual(quits, 1)
    }

    func test_opening_again_starts_from_a_fresh_listing() async throws {
        let cli = try fakeCLI()
        let sut = store(cli)
        await sut.load()
        sut.chosen = ["app-settings"]
        await sut.remove()
        guard case .done = sut.phase else { return XCTFail("\(sut.phase)") }

        sut.open()

        XCTAssertEqual(sut.phase, .loading, "never the last removal's result")
        XCTAssertTrue(sut.isPresented)
        let deadline = Date().addingTimeInterval(5)
        while sut.phase != .listed, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(sut.phase, .listed)
        XCTAssertEqual(cli.argv(), ["--json --remove-data", "--json --remove-data"])
    }

    /// The test host's own Help menu: the item is there, after Licenses.
    /// Not chosen: in a test host it would open nothing anyway.
    func test_help_has_remove_grafts_data() throws {
        let items = NSApplication.shared.mainMenu?.items ?? []
        let help = try XCTUnwrap(items.first { $0.title == "Help" }?.submenu, "\(items.map(\.title))")
        let titles = help.items.map(\.title)
        let licenses = try XCTUnwrap(titles.firstIndex(of: "Licenses"), "\(titles)")
        let remove = try XCTUnwrap(titles.firstIndex(of: RemoveDataSheet.menuTitle), "\(titles)")
        XCTAssertGreaterThan(remove, licenses)
        XCTAssertEqual(RemoveDataSheet.menuTitle, "Remove Graft's Data…")
    }

    func test_a_link_shows_no_size() throws {
        let line = Self.item("graft-link", size: 0)
        guard case let .dataItem(record) = try BuildEvent.decode(line: line) else { return XCTFail() }
        XCTAssertEqual(RemoveDataSheet.sizeText(record), "")
    }

    /// Title, intro, confirmation and loading line, as the sheet words them.
    func test_the_sheets_words() {
        XCTAssertEqual(RemoveDataSheet.title, "Remove Graft's data")
        XCTAssertEqual(
            RemoveDataSheet.intro,
            "Moving Graft.app to the Trash removes only the app. Graft also keeps the items below "
                + "on this Mac. Select the ones to remove."
        )
        XCTAssertEqual(RemoveDataSheet.confirmTitle, "Remove the selected items?")
        XCTAssertEqual(RemoveDataSheet.finding, "Finding Graft's data…")
        XCTAssertEqual(RemoveDataSheet.confirmation(count: 3, bytes: 1_200_000_000),
                       "This removes 3 items (\(fileSize(1_200_000_000))). Removing can't be undone.")
    }

    // MARK: The sheet in Graft's window

    /// The sheet over a window `height` tall and 900 wide, as Graft's, its
    /// content under a one-item toolbar, opened as Help › Remove Graft's
    /// Data… opens it, with the listing in. Its store is `given`, else one
    /// over the usual fake CLI. Taken down when the test ends.
    private func sheetInWindow(height: CGFloat, store given: RemoveDataStore? = nil) async throws
        -> (window: NSWindow, sheet: NSWindow, store: RemoveDataStore) {
        let sut = try given ?? store(try fakeCLI())
        let toolbar = AddAppSearchTests.OneItemToolbar()
        let size = NSSize(width: Metrics.windowMinWidth, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        let bar = NSToolbar(identifier: "RemoveDataStoreTests.toolbar")
        bar.delegate = toolbar
        window.toolbar = bar
        window.toolbarStyle = .unified
        window.contentView = NSHostingView(rootView: Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(RemoveDataSheet.Presenter(store: sut)))
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        HostedWindows.track(window)
        addTeardownBlock { withExtendedLifetime(toolbar) {} }
        sut.open()
        await eventually({ window.attachedSheet != nil && sut.phase == .listed }, timeout: 10, "the listed sheet")
        let sheet = try XCTUnwrap(window.attachedSheet)
        settle(Hosted(window: window, size: size), seconds: 1)
        return (window, sheet, sut)
    }

    private func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views(in: $0) } }

    /// Remove Graft's Data, listing every kind of item, over a window as
    /// Graft's opens for a new user, 900 × 612, and over one at its
    /// smallest, 560 tall, its content under a toolbar: the sheet, its title
    /// and its footer's buttons are inside the window, and the list between
    /// them scrolls.
    func test_the_sheet_fits_a_612_pt_window_with_its_footer_inside() async throws {
        try AccessibilityTree.requireServed()
        for height in [612, Metrics.windowMinHeight] {
            try await assertFits(height: height)
        }
    }

    private func assertFits(height: CGFloat) async throws {
        let (window, sheet, sut) = try await sheetInWindow(height: height)
        let nodes = try AccessibilityTree.nodes(in: window)
        XCTAssertGreaterThanOrEqual(window.frame.maxY - sheet.frame.maxY, 50,
                                    "premise: the sheet starts under a toolbar, as over Graft's window: "
                                    + "\(sheet.frame) in \(window.frame)")
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let windowBottom = screenHeight - window.frame.minY
        let windowTop = screenHeight - window.frame.maxY
        for name in ["Cancel", "Remove…"] {
            let button = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name },
                                       "no \(name): \(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
            let read = AccessibilityTree.frame(of: button)
            let frame = try XCTUnwrap(read, "\(name) has no frame")
            XCTAssertLessThanOrEqual(frame.maxY, windowBottom,
                                     "\(name) inside the \(height)-pt window: \(frame), bottom \(windowBottom)")
        }
        let title = try XCTUnwrap(
            nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == RemoveDataSheet.title }, "no title"
        )
        let read = AccessibilityTree.frame(of: title)
        let titleFrame = try XCTUnwrap(read, "the title has no frame")
        XCTAssertGreaterThanOrEqual(titleFrame.minY, windowTop, "the title inside the \(height)-pt window: \(titleFrame)")
        XCTAssertGreaterThanOrEqual(sheet.frame.minY, window.frame.minY - 0.5,
                                    "the sheet inside the \(height)-pt window: \(sheet.frame) in \(window.frame)")
        let scrolls = (sheet.contentView.map { views(in: $0) } ?? []).compactMap { $0 as? NSScrollView }
            .filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1 }
        XCTAssertFalse(scrolls.isEmpty, "the list scrolls in the \(height)-pt window, holding what's past the room")
        sut.close()
    }

    /// The share of `node`'s frame, as `window` draws it, in a red like
    /// `Palette.danger`'s: strongly colored pixels whose hue is red.
    private static func redShare(of node: AccessibilityTree.Node, in window: NSWindow) throws -> Double {
        let content = try XCTUnwrap(window.contentView)
        let read = AccessibilityTree.frame(of: node)
        let onScreen = try XCTUnwrap(read, "\(node.name) has no frame")
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let bottomLeft = NSRect(x: onScreen.minX, y: screenHeight - onScreen.maxY,
                                width: onScreen.width, height: onScreen.height)
        let rect = content.convert(window.convertFromScreen(bottomLeft), from: nil).insetBy(dx: 1, dy: 1)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: rect))
        content.cacheDisplay(in: rect, to: picture)
        var red = 0
        for x in 0..<picture.pixelsWide {
            for y in 0..<picture.pixelsHigh {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let hue = color.hueComponent
                if (hue < 0.05 || hue > 0.95), color.saturationComponent > 0.3, color.brightnessComponent > 0.4 {
                    red += 1
                }
            }
        }
        return Double(red) / Double(max(1, picture.pixelsWide * picture.pixelsHigh))
    }

    /// Remove… is the footer's destructive action: its role, and the danger
    /// color that shows it. Drawn as the front window's, with items checked,
    /// Remove… has that red in its frame and Cancel none.
    func test_remove_is_the_destructive_button() async throws {
        XCTAssertEqual(RemoveDataSheet.removeLabel, "Remove…")
        XCTAssertEqual(RemoveDataSheet.removeRole, .destructive)
        XCTAssertEqual(RemoveDataSheet.removeTint, Palette.danger)
        try AccessibilityTree.requireServed()
        let sut = store(try fakeCLI())
        await sut.load()
        XCTAssertTrue(sut.canRemove, "premise: something to remove")
        let box = hosted(RemoveDataSheet(store: sut).environment(\.controlActiveState, .key),
                         size: NSSize(width: 620, height: RemoveDataSheet.height))
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let remove = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == RemoveDataSheet.removeLabel },
                                   "no Remove…: \(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
        let cancel = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Cancel" }, "no Cancel")
        let removeRed = try Self.redShare(of: remove, in: box.window)
        let cancelRed = try Self.redShare(of: cancel, in: box.window)
        // What a bordered button tinted with the danger color draws in this
        // run, alone: about 0 when this run draws no tint.
        let probe = hosted(Button("Remove…") {}.tint(Palette.danger).padding(8)
            .environment(\.controlActiveState, .key), width: 220)
        settle(probe, seconds: 0.2)
        let probeNodes = try AccessibilityTree.nodes(in: probe.window)
        let probeButton = try XCTUnwrap(probeNodes.first { $0.role == kAXButtonRole }, "the probe")
        let probeRed = try Self.redShare(of: probeButton, in: probe.window)
        takeDown(probe)

        XCTAssertEqual(remove.enabled, true, "premise: Remove… can be clicked")
        guard probeRed > 0.02 else {
            throw XCTSkip("this run draws a bordered button without its tint (\(probeRed)), so the red can't be seen")
        }
        XCTAssertGreaterThan(removeRed, 0.02, "Remove… is in the danger color: \(removeRed)")
        XCTAssertLessThan(cancelRed, 0.005, "Cancel isn't: \(cancelRed)")
    }

    /// A key's name, for a message.
    private static func named(_ key: String) -> String {
        switch key {
        case "\r": return "Return"
        case "\u{1b}": return "Escape"
        case "": return "none"
        default: return key.debugDescription
        }
    }

    /// In the confirmation, Return never presses Remove: Remove holds no
    /// key and keeps its destructive role, and Cancel answers Escape, as in
    /// the app's other destructive alerts. Read off the alert's own
    /// buttons over the sheet, opened as Help › Remove Graft's Data… opens
    /// it, with the footer's Remove… pressed. Nothing presses Remove: the
    /// store removes through a script that only logs its arguments, and a
    /// removal reaching it, or the app's settings or a quit, fails the test.
    func test_return_in_the_confirmation_never_presses_remove() async throws {
        try AccessibilityTree.requireServed()
        let cli = try fakeCLI(status: 1)
        let inert = RemoveDataStore(
            runner: cli.runner, hold: hold,
            removeAppSettings: { XCTFail("the remove path ran: the app's settings were removed") },
            quit: { XCTFail("the remove path ran: Graft quit") }
        )
        addTeardownBlock {
            let runs = cli.argv()
            XCTAssertFalse(runs.contains { $0.contains("--items") }, "the remove path ran: \(runs)")
        }
        let (window, sheet, sut) = try await sheetInWindow(height: 612, store: inert)
        XCTAssertTrue(sut.canRemove, "premise: something is checked, so Remove… opens the confirmation")
        let nodes = try AccessibilityTree.nodes(in: window)
        let opener = try XCTUnwrap(
            nodes.first { $0.role == kAXButtonRole && $0.name == RemoveDataSheet.removeLabel },
            "no Remove…: \(nodes.filter { $0.role == kAXButtonRole }.map(\.name))"
        )
        AccessibilityTree.press(opener)
        await eventually({ sheet.attachedSheet != nil }, "the confirmation never came up over the sheet")
        let alert = try XCTUnwrap(sheet.attachedSheet)
        let content = try XCTUnwrap(alert.contentView)
        let texts = views(in: content).compactMap { ($0 as? NSTextField)?.stringValue }
        let buttons = views(in: content).compactMap { $0 as? NSButton }
        let remove = try XCTUnwrap(buttons.first { $0.title == "Remove" }, "no Remove: \(buttons.map(\.title))")
        let cancel = try XCTUnwrap(buttons.first { $0.title == "Cancel" }, "no Cancel: \(buttons.map(\.title))")
        let removeKey = remove.keyEquivalent
        let cancelKey = cancel.keyEquivalent
        let removeIsDestructive = remove.hasDestructiveAction
        cancel.performClick(nil)
        await eventually({ sheet.attachedSheet == nil }, "Cancel didn't close the confirmation")
        sut.close()

        XCTAssertTrue(texts.contains(RemoveDataSheet.confirmTitle), "premise: the confirmation is up: \(texts)")
        XCTAssertEqual(removeKey, "", "Remove holds no key, so Return never presses it: its key is "
                       + "\(Self.named(removeKey)), Cancel's \(Self.named(cancelKey))")
        XCTAssertEqual(cancelKey, "\u{1b}", "Cancel answers Escape: its key is \(Self.named(cancelKey))")
        XCTAssertTrue(removeIsDestructive, "Remove keeps its destructive role")
    }

    func test_the_confirmation_says_it_cant_be_undone() {
        let one = RemoveDataSheet.confirmation(count: 1, bytes: 0)
        XCTAssertTrue(one.hasPrefix("This removes 1 item ("), one)
        XCTAssertTrue(one.hasSuffix(". Removing can't be undone."), one)
        let three = RemoveDataSheet.confirmation(count: 3, bytes: 5_000_000)
        XCTAssertTrue(three.hasPrefix("This removes 3 items (5 MB)"), three)
    }
}
