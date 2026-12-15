import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// The menu bar's File › New App… (⌘N), Settings… (⌘,) and App menu (Edit
/// App… ⌘E, Build & Install ⌘B, Update…), read and chosen through this test
/// host's own `NSApp.mainMenu`, never opened on screen
/// (`MainWindowCommands`). The App menu's items are checked against the app
/// page's own buttons, in a window over a stand-in CLI that records each
/// run's argv; nothing reaches a device, a keychain or a real config.
@MainActor
final class MainMenuTests: XCTestCase {
    private typealias Command = MainWindowCommands.Command
    private typealias F = UpdatePlanFixture

    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    private static let appItems: [Command] = [.editApp, .build, .update]

    /// What a test left in the app's menu bar commands goes with it: a
    /// command waiting for a window, the page's word, the window.
    override func tearDown() async throws {
        MainWindowCommands.shared.resetForTests()
        try await super.tearDown()
    }

    // MARK: The menu bar

    private func mainMenu() throws -> NSMenu {
        try XCTUnwrap(NSApp.mainMenu, "no main menu")
    }

    /// Every item of `menu` and its submenus, with the titles of the menus
    /// above it.
    private func items(in menu: NSMenu, under path: [String] = []) -> [(path: [String], item: NSMenuItem)] {
        menu.items.flatMap { item -> [(path: [String], item: NSMenuItem)] in
            [(path, item)] + (item.submenu.map { items(in: $0, under: path + [item.title]) } ?? [])
        }
    }

    /// The menu `command`'s item is in, and the item, read again each time:
    /// SwiftUI may build an item again.
    private func find(_ command: Command) throws -> (menu: NSMenu, item: NSMenuItem) {
        let bar = try mainMenu()
        let titles = bar.items.map(\.title)
        let menu: NSMenu
        switch command {
        case .newApp:
            menu = try XCTUnwrap(bar.items.first { $0.title == "File" }?.submenu, "no File menu: \(titles)")
        case .settings:
            menu = try XCTUnwrap(bar.items.first?.submenu, "no app menu")
        case .editApp, .build, .update:
            menu = try XCTUnwrap(bar.items.first { $0.title == MainWindowCommands.appMenuTitle }?.submenu,
                                 "no App menu: \(titles)")
        }
        let item = try XCTUnwrap(menu.items.first { $0.title == command.title },
                                 "no \(command.title) in \(menu.items.map(\.title))")
        return (menu, item)
    }

    /// Brings `command`'s menu up to date as AppKit does before it opens
    /// the menu or looks for a shortcut in it: its delegate fills it in
    /// (SwiftUI's, which draws the commands again), then the menu validates
    /// its items. Nothing opens on screen.
    private func validate(_ command: Command) throws {
        let menu = try find(command).menu
        menu.delegate?.menuNeedsUpdate?(menu)
        try find(command).menu.update()
    }

    /// Whether `command`'s item is enabled once its menu validates.
    private func enabled(_ command: Command) throws -> Bool {
        try validate(command)
        return try find(command).item.isEnabled
    }

    /// Waits up to 3 s for `command`'s item to be `expected`, then says
    /// whether it is.
    private func becomes(_ command: Command, _ expected: Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while try enabled(command) != expected, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return try enabled(command) == expected
    }

    /// Choose `command`'s item, as a click on it in its menu does, once
    /// the menu is up to date.
    private func choose(_ command: Command) throws {
        try validate(command)
        let (menu, item) = try find(command)
        menu.performActionForItem(at: menu.index(of: item))
    }

    private func modifiers(_ item: NSMenuItem) -> NSEvent.ModifierFlags {
        item.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask)
    }

    /// Each command's title, shortcut and place: New App… first in File,
    /// Settings… in the app menu after About Graft, and the App menu, right
    /// before Window, with its three items in the page's order.
    func test_each_command_has_its_title_and_shortcut_where_it_belongs() throws {
        let expected: [(Command, String, String)] = [
            (.newApp, "New App…", "n"), (.settings, "Settings…", ","),
            (.editApp, "Edit App…", "e"), (.build, "Build & Install", "b"), (.update, "Update…", ""),
        ]
        for (command, title, key) in expected {
            let (_, item) = try find(command)
            XCTAssertEqual(item.title, title)
            XCTAssertEqual(item.keyEquivalent, key, "\(title)'s shortcut")
            if !key.isEmpty {
                XCTAssertEqual(modifiers(item), .command, "\(title): ⌘ alone")
            }
        }
        XCTAssertEqual(Command.editApp.title, EditAppButton.label, "the page's label")
        XCTAssertEqual(Command.build.title, AppDetailView.buildLabel, "the page's label")
        XCTAssertEqual(Command.update.title, AppUpdateText.buttonTitle, "the page's label")

        let bar = try mainMenu().items.map(\.title)
        let app = try XCTUnwrap(bar.firstIndex(of: "App"), "\(bar)")
        let window = try XCTUnwrap(bar.firstIndex(of: "Window"), "\(bar)")
        XCTAssertEqual(window, app + 1, "the App menu right before Window: \(bar)")
        if let view = bar.firstIndex(of: "View") {
            XCTAssertEqual(app, view + 1, "the App menu right after View: \(bar)")
        }
        let appItems = try find(.editApp).menu.items.map(\.title)
        XCTAssertEqual(appItems, ["Edit App…", "Build & Install", "Update…"])
        let file = try find(.newApp).menu.items.map(\.title)
        XCTAssertEqual(file.first, "New App…", "\(file)")
        let appMenu = try find(.settings).menu.items.map(\.title)
        let about = try XCTUnwrap(appMenu.firstIndex(of: "About Graft"), "\(appMenu)")
        let settings = try XCTUnwrap(appMenu.firstIndex(of: "Settings…"), "\(appMenu)")
        XCTAssertGreaterThan(settings, about, "\(appMenu)")
    }

    /// Each of the four shortcuts is on one item of the whole menu bar, the
    /// command's own: no default command has one.
    func test_each_of_the_four_shortcuts_is_on_one_item_only() async throws {
        try await Task.sleep(nanoseconds: 300_000_000)
        let all = items(in: try mainMenu())
        for command in Command.allCases {
            guard let key = command.key else { continue }
            let holders = all.filter { $0.item.keyEquivalent == String(key) && modifiers($0.item) == .command }
            XCTAssertEqual(holders.map(\.item.title), [command.title],
                           "⌘\(key): \(holders.map { ($0.path + [$0.item.title]).joined(separator: " › ") })")
        }
    }

    // MARK: The window

    /// What the window's stand-in CLI says: a paid or free Apple ID; Example+
    /// (`example`, with an update), Bravo (`bravo`, none) and Example TV
    /// (`example-tv`, an Apple TV app), or no apps; the iPhone 15 Pro, the
    /// default, with LiveContainer, and an Apple TV.
    private struct Fixture {
        var account = "paid"
        var exampleDelivery = "livecontainer"
        var exampleHasIPA = true
        var apps = true
    }

    private struct Win {
        let hosted: Hosted
        let config: ConfigStore
        let settings: SettingsStore
        let appUpdates: AppUpdatesStore
        let cli: ScriptCLI
        var window: NSWindow { hosted.window }

        /// The stand-in's builds of Example+, oldest first.
        func builds() -> [String] {
            cli.argv().filter { $0 == "--json example" || ($0.hasPrefix("--json --") && $0.hasSuffix(" example")
                && !$0.contains("--cached-ipa") && !$0.contains("--app ") && !$0.contains("--builds")) }
        }

        /// A running build of Example+ ends.
        func releaseBuild() {
            FileManager.default.createFile(atPath: cli.log.deletingLastPathComponent().appending(path: "release").path,
                                           contents: nil)
        }
    }

    private static let phone = "0000XXXX-XXXXXXXXXXXXXX01"
    private static let tv = "0000XXXX-XXXXXXXXXXXXXX02"

    /// The window over `f`'s stand-in, opened on `selection`, registered as
    /// the main window. A build of Example+ runs until `releaseBuild()`, 15 s
    /// at most. Any sheet still up, and any build, ends before the window
    /// goes. `updates` and `removeData`, where given, are Check for
    /// Updates…'s and Remove Graft's Data…'s, as the app puts them in its
    /// main window.
    private func window(on selection: SidebarItem?, _ f: Fixture = Fixture(), sheetExpected: Bool = false,
                        updates: UpdateStore? = nil, removeData: RemoveDataStore? = nil)
        async throws -> Win {
        try AccessibilityTree.requireServed()
        let lines: ([String]) -> String = { $0.map { "'\($0)'" }.joined(separator: " ") }
        let account = #"{"type":"account","account":"\#(f.account)"}"#
        let apps = f.apps ? [
            AppPageLayoutBTests.appLine(delivery: f.exampleDelivery),
            AppPageLayoutBTests.appLine(name: "bravo", displayName: "Bravo", bundleId: "com.bravo.app"),
            AppPageLayoutBTests.appLine(delivery: "sideload", platform: "tvos", name: "example-tv",
                                        displayName: "Example TV", bundleId: "com.example-tv.app"),
        ] : []
        let plan = F.planLine(f.apps ? [F.app("example", to: "2.0")] : [])
        let settings = #"{"type":"settings","default_device_udid":"\#(Self.phone)","archive_keep":3,"signing_cert":"/signing/dev.p12","signing_profile":"/signing/dev.mobileprovision","signing_team_id":"ABCDE12345","default_tv_udid":"\#(Self.tv)","signing_tvos_profile":"/profiles/example-tvos.mobileprovision","app_store_connect":null}"#
        let phoneLine = AppDetailLayoutTests.deviceEvent(udid: Self.phone)
        let tvLine = #"{"type":"device","udid":"\#(Self.tv)","name":"Apple TV","model":"AppleTV14,1","ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","reachable":true,"developer_mode":true}"#
        let end = #"{"type":"devices-end","count":2,"failed":0}"#
        let brief = [#"{"type":"device-brief","udid":"\#(Self.phone)","connection_type":"USB"}"#,
                     #"{"type":"device-brief","udid":"\#(Self.tv)","connection_type":"Network"}"#, end]
        let checks = [#"{"type":"preflight-check","name":"cyan","ok":true,"detail":"/x/cyan"}"#,
                      #"{"type":"preflight-end","ok_count":1,"fail_count":0,"account":"\#(f.account)"}"#]
        let ipa = #"{"type":"cached-ipa","app":"%s","exists":true,"bundle_id":"com.%s.app","version":"4.1.0","filename":"com.%s.app_4.1.0.ipa","path":"/nonexistent/com.%s.app_4.1.0.ipa","size_bytes":86200000}"#
        let noIPA = #"{"type":"cached-ipa","app":"%s","exists":false}"#
        let started = #"{"type":"build-start","app":"example","bundle_id":"com.example.app","delivery":"livecontainer"}"#
        let ended = #"{"type":"build-end","app":"example","ok":true,"error":null,"elapsed_seconds":1.0}"#
        let cli = try ScriptCLI("""
            d=$(dirname "$0")
            last=""; for a in "$@"; do last="$a"; done
            case " $* " in
              *" --plan "*) printf '%s\\n' '\(plan)' ;;
              *" --list "*) printf '%s\\n' \(lines([account] + apps)) ;;
              *" --cached-ipa "*)
                if [ "$last" = example ] && [ \(f.exampleHasIPA ? "1" : "0") = 0 ]; then
                  printf '\(noIPA)\\n' "$last"
                else
                  printf '\(ipa)\\n' "$last" "$last" "$last" "$last"
                fi ;;
              *" --settings "*) printf '%s\\n' '\(settings)' ;;
              *" --check "*) printf '%s\\n' \(lines(checks)) ;;
              *" --brief "*) printf '%s\\n' \(lines(brief)) ;;
              *" --devices "*) printf '%s\\n' \(lines([phoneLine, tvLine, end])) ;;
              *" --builds "*|*" --appstore-status "*|*" --appstore-check "*|*" --reconcile "*|*" --tweaks "*|*" --delivery-state "*|*" --lc-status "*) : ;;
              *" example ")
                printf '%s\\n' '\(started)'
                i=0; while [ ! -e "$d/release" ] && [ $i -lt 150 ]; do sleep 0.1; i=$((i+1)); done
                printf '%s\\n' '\(ended)' ;;
            esac
            exit 0
            """, test: self)
        let defaults = throwawayDefaults("MainMenuTests")
        defaults.set(true, forKey: AppUpdatesStore.Key.check)
        let hold = TerminationHold(control: InertControl())
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: hold)
        config.postNote = { _ in }
        config.announce = { _ in }
        let appUpdates = AppUpdatesStore(runner: cli.runner, config: config, defaults: defaults, now: Date.init,
                                         hold: hold)
        appUpdates.announce = { _ in }
        let settingsStore = SettingsStore(runner: cli.runner)
        settingsStore.announce = { _ in }
        let content = ContentView(store: config, selection: selection, adminShell: NoAdminShell(), updates: updates,
                                  appUpdates: appUpdates, settings: settingsStore, commands: .shared)
            .defaultAppStorage(throwawayDefaults("MainMenuTests.window"))
        let size = NSSize(width: 1100, height: 760)
        let box = removeData.map { hosted(content.modifier(RemoveDataSheet.Presenter(store: $0)), size: size) }
            ?? hosted(content, size: size)
        let window = box.window
        // Closed at the end, as the app's window closes, so it stops being
        // the main window; kept, as the harness takes it down after.
        window.isReleasedWhenClosed = false
        let release = cli.log.deletingLastPathComponent().appending(path: "release")
        addTeardownBlock {
            FileManager.default.createFile(atPath: release.path, contents: nil)
            appUpdates.closeSheet()
            if let sheet = window.attachedSheet {
                if let inner = sheet.attachedSheet { sheet.endSheet(inner) }
                window.endSheet(sheet)
            }
            window.close()
        }
        await eventually({ config.hasLoadedApps && config.apps.count == (f.apps ? 3 : 0) }, timeout: 10, "the app list")
        await eventually({ MainWindowCommands.shared.hasWindow }, "the window didn't register as the main window")
        if case let .app(name) = selection {
            await eventually({ MainWindowCommands.shared.appPage?.app == name }, "premise: \(name)'s page said nothing")
        }
        try await Task.sleep(nanoseconds: 800_000_000)
        settle(box, seconds: 0.2)
        if !sheetExpected {
            XCTAssertNil(window.attachedSheet, "premise: nothing over the window")
        }
        return Win(hosted: box, config: config, settings: settingsStore, appUpdates: appUpdates, cli: cli)
    }

    /// The text fields in `view`, at any depth.
    private func fields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
    }

    private func fields(in window: NSWindow) -> [NSTextField] {
        window.contentView.map { fields(in: $0) } ?? []
    }

    private func placeholder(_ field: NSTextField) -> String? {
        field.placeholderString ?? field.placeholderAttributedString?.string
    }

    /// Add App, by its App Store search field.
    private func isAddApp(_ sheet: NSWindow) -> Bool {
        fields(in: sheet).contains { placeholder($0) == AppStoreSearchForm.placeholder }
    }

    /// Edit App for Example+, by its name field.
    private func isEditApp(_ sheet: NSWindow) -> Bool {
        fields(in: sheet).contains { $0.isEditable && $0.stringValue == "Example+" }
    }

    /// The page's Edit App…, Build & Install and Update…: enabled, or
    /// false where the page doesn't show it. Read off the tree.
    private func pageButtons(_ w: Win) throws -> [Command: Bool] {
        let nodes = try AccessibilityTree.nodes(in: w.window)
        var found: [Command: Bool] = [:]
        for command in Self.appItems {
            let button = nodes.first { $0.role == kAXButtonRole && $0.name == command.title }
            found[command] = button.map { $0.enabled ?? true } ?? false
        }
        return found
    }

    private func menuItems() throws -> [Command: Bool] {
        var found: [Command: Bool] = [:]
        for command in Self.appItems { found[command] = try enabled(command) }
        return found
    }

    /// In `state`, each App menu item is enabled exactly when the page's
    /// own button is (or the page doesn't show it), within 3 s of the
    /// page's change; and, where given, the page's Build & Install and
    /// Update… are `build` and `update`.
    private func assertAgree(_ w: Win, _ state: String, build: Bool? = nil, update: Bool? = nil,
                             file: StaticString = #filePath, line: UInt = #line) async throws {
        settle(w.hosted, seconds: 0.4)
        var page = try pageButtons(w)
        var menu = try menuItems()
        let deadline = Date().addingTimeInterval(3)
        while page != menu, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            settle(w.hosted, seconds: 0.05)
            page = try pageButtons(w)
            menu = try menuItems()
        }
        for command in Self.appItems {
            XCTAssertEqual(menu[command], page[command],
                           "\(state): \(command.title) in the App menu, against the page's", file: file, line: line)
        }
        if let build {
            XCTAssertEqual(page[.build], build, "\(state): premise: the page's Build & Install", file: file, line: line)
        }
        if let update {
            XCTAssertEqual(page[.update], update, "\(state): premise: the page's Update…", file: file, line: line)
        }
    }

    /// Every command waits, `why`, within 3 s.
    private func assertAllWait(_ why: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        await eventually({ MainWindowCommands.shared.sheetUp }, "premise: what's over the window wasn't counted",
                         file: file, line: line)
        for command in Command.allCases {
            let waits = try await becomes(command, false)
            XCTAssertTrue(waits, "\(command.title) \(why)", file: file, line: line)
        }
    }

    // MARK: File › New App… and Settings…

    /// New App… opens Add App, as the sidebar's + does, and every command
    /// waits while it's up.
    func test_new_app_opens_add_app() async throws {
        let w = try await window(on: .app("example"))
        let ready = try await becomes(.newApp, true)
        XCTAssertTrue(ready, "New App… waits with nothing over the window")

        try choose(.newApp)

        await eventually({ w.window.attachedSheet != nil }, "Add App didn't open")
        let sheet = try XCTUnwrap(w.window.attachedSheet)
        settle(w.hosted, seconds: 0.3)
        XCTAssertTrue(isAddApp(sheet), "not Add App: \(fields(in: sheet).map { placeholder($0) ?? $0.stringValue })")
        XCTAssertFalse(w.config.addAppRequest, "the sidebar took the request")
        try await assertAllWait("with Add App up")
    }

    /// Collapses the window's sidebar, as View › Hide Sidebar does: its
    /// split view item, or Toggle Sidebar sent up from the sidebar.
    private func collapseSidebar(in w: Win) throws {
        func split(_ view: NSView) -> NSSplitView? {
            (view as? NSSplitView) ?? view.subviews.lazy.compactMap(split).first
        }
        let splitView = try XCTUnwrap(w.window.contentView.flatMap(split), "no split view")
        let sidebar = try XCTUnwrap(splitView.arrangedSubviews.first, "no sidebar")
        if let controller = splitView.delegate as? NSSplitViewController,
           let item = controller.splitViewItems.first {
            item.isCollapsed = true
        } else {
            XCTAssertTrue(sidebar.tryToPerform(#selector(NSSplitViewController.toggleSidebar(_:)), with: nil),
                          "premise: Toggle Sidebar went nowhere")
        }
        settle(w.hosted, seconds: 0.8)
        XCTAssertTrue(splitView.isSubviewCollapsed(sidebar) || sidebar.isHidden || sidebar.frame.width < 1,
                      "premise: the sidebar is still open, \(sidebar.frame.width) wide")
    }

    /// With the sidebar collapsed, New App… opens Add App at once.
    func test_with_the_sidebar_collapsed_new_app_opens_add_app() async throws {
        let w = try await window(on: .app("example"))
        try collapseSidebar(in: w)
        let ready = try await becomes(.newApp, true)
        XCTAssertTrue(ready, "premise: New App… waits")

        try choose(.newApp)

        await eventually({ w.window.attachedSheet != nil }, timeout: 3, "Add App didn't open with the sidebar collapsed")
        let sheet = try XCTUnwrap(w.window.attachedSheet)
        settle(w.hosted, seconds: 0.3)
        XCTAssertTrue(isAddApp(sheet), "not Add App")
    }

    /// Settings… shows the Settings page at its top with no row
    /// highlighted, as the sidebar's Settings does.
    func test_settings_opens_the_settings_page_at_its_top_with_no_highlight() async throws {
        let w = try await window(on: .app("example"))
        let ready = try await becomes(.settings, true)
        XCTAssertTrue(ready, "Settings… waits with nothing over the window")

        try choose(.settings)

        await eventually({ w.window.title == "Settings" }, "Settings didn't open")
        for _ in 0..<4 {
            XCTAssertNil(w.settings.highlightedRow, "a row highlighted")
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        XCTAssertNil(w.settings.requestedRow, "a row asked for")
        settle(w.hosted, seconds: 0.3)
        let nodes = try AccessibilityTree.nodes(in: w.window)
        let checks = nodes.first {
            $0.role == kAXStaticTextRole
                && (($0.value as? String) ?? "").caseInsensitiveCompare(SettingsView.checksTitle) == .orderedSame
        }
        let title = try XCTUnwrap(checks.flatMap(AccessibilityTree.frame(of:)), "no Checks title")
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let windowTop = primaryHeight - w.window.frame.maxY
        XCTAssertLessThan(title.minY - windowTop, 160, "the page's first title isn't at its top: \(title)")
        XCTAssertGreaterThan(title.minY, windowTop, "the page's first title is above the window: \(title)")
    }

    // MARK: The main window

    /// This test host's windows of the main window's scene
    /// (`GraftApp.mainWindowID`) on screen: its placeholder.
    private func mainSceneWindows() -> [NSWindow] {
        NSApp.windows.filter { $0.isVisible && ($0.identifier?.rawValue.hasPrefix(GraftApp.mainWindowID) ?? false) }
    }

    /// `commands`, chosen in turn from the menu bar with no main window
    /// registered, open one main window between them, the scene's one; then
    /// the window that registers next, on Builds. Any second window the
    /// scene made closes at the end, leaving one.
    private func chooseWithNoMainWindow(_ commands: [Command]) async throws -> Win {
        try AccessibilityTree.requireServed()
        await eventually({ !MainWindowCommands.shared.hasWindow }, "premise: no main window")
        // The window registers after the sleeps below and a whole
        // ContentView's first render, which on a loaded Mac can take longer
        // than `pendingLifetime`: a stopped clock keeps the command waiting.
        // `tearDown`'s `resetForTests` puts the real one back.
        let chosenAt = Date()
        MainWindowCommands.shared.now = { chosenAt }
        let before = Set(mainSceneWindows().map(ObjectIdentifier.init))
        addTeardownBlock {
            let all = self.mainSceneWindows()
            guard all.count > 1 else { return }
            all.filter { !before.contains(ObjectIdentifier($0)) }.forEach { $0.close() }
        }
        for command in commands {
            let ready = try await becomes(command, true)
            XCTAssertTrue(ready, "premise: \(command.title) with no main window")
            try choose(command)
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let open = mainSceneWindows()
        XCTAssertEqual(open.count, 1, "the main window's scene, after \(commands.map(\.title)): "
                       + "\(open.map { $0.identifier?.rawValue ?? "?" })")
        return try await window(on: .section(.builds), sheetExpected: true)
    }

    /// With no main window, New App… chosen twice opens one main window,
    /// and Add App once, in the window that registers next. The next window
    /// to register after that opens nothing.
    func test_with_no_main_window_new_app_twice_opens_one_window_and_add_app_once() async throws {
        let w = try await chooseWithNoMainWindow([.newApp, .newApp])
        await eventually({ w.window.attachedSheet != nil }, "Add App didn't open in the window")
        let sheet = try XCTUnwrap(w.window.attachedSheet)
        settle(w.hosted, seconds: 0.3)
        XCTAssertTrue(isAddApp(sheet), "not Add App")
        XCTAssertFalse(w.config.addAppRequest, "the sidebar took the request")

        w.window.endSheet(sheet)
        w.window.close()
        await eventually({ !MainWindowCommands.shared.hasWindow }, "the closed window is still the main window")
        let next = try await window(on: .section(.builds), sheetExpected: true)
        settle(next.hosted, seconds: 0.5)
        XCTAssertNil(next.window.attachedSheet, "New App… ran again, in the next window to register")
    }

    /// With no main window, New App… then Settings… open one main window,
    /// and only Settings…, the last, runs in it: the Settings page, with no
    /// Add App over it.
    func test_with_no_main_window_new_app_then_settings_opens_one_window_and_settings() async throws {
        let w = try await chooseWithNoMainWindow([.newApp, .settings])
        await eventually({ w.window.title == "Settings" }, "Settings didn't open in the window")
        settle(w.hosted, seconds: 0.5)
        XCTAssertNil(w.window.attachedSheet, "New App…, chosen before Settings…, ran too")
    }

    /// The main window is one window: it takes no tabs, so there's no tab
    /// bar to show and no tab's + to make a second, and File's one New…
    /// item is New App… (no New Window, nor New Graft Window).
    func test_the_main_window_takes_no_tabs_and_file_has_no_new_window() throws {
        let main = mainSceneWindows()
        XCTAssertEqual(main.count, 1, "premise: the test host's own window: \(main.map(\.title))")
        for window in main {
            XCTAssertEqual(window.tabbingMode, .disallowed, "the main window takes tabs")
        }
        try validate(.newApp)
        let file = try find(.newApp).menu.items
        XCTAssertEqual(file.filter { $0.title.hasPrefix("New") || $0.action == #selector(NSResponder.newWindowForTab(_:)) }
                           .map(\.title), ["New App…"], "File: \(file.map(\.title))")
    }

    /// Closing the main window leaves Graft running: AppKit asks the app's
    /// delegate as its last window closes, and the answer is no. SwiftUI
    /// gives `GraftAppDelegate`'s answer, whatever other scenes the app
    /// has: with the `Window` alone, its own would be yes.
    func test_closing_the_main_window_leaves_graft_running() {
        let quits = NSApp.delegate?.applicationShouldTerminateAfterLastWindowClosed?(NSApp) ?? false
        XCTAssertFalse(quits, "closing the main window, the last one open, quits Graft")
    }

    /// The main window, closed, stops being one the menu acts on; New App…
    /// then opens it again, the same one window, and runs in it once it's
    /// back. (This test host's window stands in, registered by hand.)
    func test_new_app_opens_the_closed_main_window_again_and_runs_in_it() async throws {
        try AccessibilityTree.requireServed()
        let scene = try XCTUnwrap(mainSceneWindows().first, "premise: the test host's own window is open")
        addTeardownBlock { if !scene.isVisible { scene.makeKeyAndOrderFront(nil) } }
        let commands = MainWindowCommands.shared
        let done = Done()
        commands.register(scene) { command, _ in done.commands.append(command) }
        XCTAssertTrue(commands.hasWindow, "premise: the main window")

        scene.performClose(nil)
        await eventually({ !scene.isVisible }, "premise: the main window didn't close")
        await eventually({ !commands.hasWindow }, "the closed window is still one the menu acts on")

        try choose(.newApp)

        await eventually({ scene.isVisible }, "New App… didn't open the main window again")
        XCTAssertEqual(mainSceneWindows().map(ObjectIdentifier.init), [ObjectIdentifier(scene)],
                       "the main window, open again, isn't the one window it was")
        await eventually({ done.commands == [.newApp] }, "New App… didn't run in the main window once it was back")
        XCTAssertTrue(commands.hasWindow, "the main window, back, isn't one the menu acts on")
    }

    /// The main window, closed, then opened again from the Window menu (its
    /// scene's own item, Graft), is one the menu acts on again once it's
    /// key. A test host in the background never makes it key, so the test
    /// says so, as AppKit does.
    func test_the_main_window_opened_again_from_the_window_menu_is_acted_on_once_key() async throws {
        try AccessibilityTree.requireServed()
        let scene = try XCTUnwrap(mainSceneWindows().first, "premise: the test host's own window is open")
        addTeardownBlock { if !scene.isVisible { scene.makeKeyAndOrderFront(nil) } }
        let commands = MainWindowCommands.shared
        commands.register(scene) { _, _ in }
        scene.performClose(nil)
        await eventually({ !scene.isVisible }, "premise: the main window didn't close")
        await eventually({ !commands.hasWindow }, "the closed window is still one the menu acts on")
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.first { $0.title == "Window" }?.submenu, "no Window menu")
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        let item = try XCTUnwrap(menu.items.firstIndex { $0.title == "Graft" },
                                 "no Graft in the Window menu: \(menu.items.map(\.title))")

        menu.performActionForItem(at: item)

        await eventually({ scene.isVisible }, "Window › Graft didn't open the main window again")
        XCTAssertEqual(mainSceneWindows().map(ObjectIdentifier.init), [ObjectIdentifier(scene)],
                       "the main window, open again, isn't the one window it was")
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: scene)
        await eventually({ commands.hasWindow }, "the main window, back and key, isn't one the menu acts on")
    }

    // MARK: Help's commands and the main window

    /// Check for Updates…, over a CLI that isn't there: its answer says it
    /// couldn't check. Its preferences are the test's, and nothing opens.
    private func inertUpdates() -> UpdateStore {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MainMenuTests-\(UUID().uuidString)")
        let updates = UpdateStore(
            runner: CLIRunner(executable: URL(fileURLWithPath: "/nonexistent/graft")),
            defaults: throwawayDefaults("MainMenuTests.updates"), now: Date.init, appVersion: "2.0",
            open: { _ in XCTFail("Check for Updates… opened a page") },
            updateLog: folder.appending(path: "update.log")
        )
        updates.announce = { _ in }
        return updates
    }

    /// Remove Graft's Data…, over a CLI that isn't there: it lists nothing
    /// and removes nothing.
    private func inertRemoveData() -> RemoveDataStore {
        RemoveDataStore(
            runner: CLIRunner(executable: URL(fileURLWithPath: "/nonexistent/graft")),
            hold: TerminationHold(control: InertControl()),
            removeAppSettings: { XCTFail("Remove Graft's Data… removed the app's settings") },
            quit: { XCTFail("Remove Graft's Data… quit") }
        )
    }

    /// The test host's own main window, closed, as the main window's scene
    /// closes it: open again when the test ends.
    private func closeTheMainScenesWindow() async throws -> NSWindow {
        let scene = try XCTUnwrap(mainSceneWindows().first, "premise: the test host's own window is open")
        addTeardownBlock { if !scene.isVisible { scene.makeKeyAndOrderFront(nil) } }
        scene.performClose(nil)
        await eventually({ !scene.isVisible }, "premise: the main window didn't close")
        return scene
    }

    /// Help › Check for Updates…, chosen with the main window closed, opens
    /// it again, as New App… does, so the answer's alert has a window on
    /// screen to show in; and it checks. (The item, hosted alone, opens
    /// this test host's own main window, its placeholder.)
    func test_check_for_updates_opens_the_closed_main_window() async throws {
        try AccessibilityTree.requireServed()
        let updates = inertUpdates()
        let item = hosted(CheckForUpdatesCommand(updates: updates, runsApp: true), size: NSSize(width: 260, height: 60))
        settle(item)
        let scene = try await closeTheMainScenesWindow()

        try clickButton(named: CheckForUpdatesCommand.title, in: item.window)

        await eventually({ scene.isVisible }, "Check for Updates… didn't open the main window")
        XCTAssertEqual(mainSceneWindows().map(ObjectIdentifier.init), [ObjectIdentifier(scene)],
                       "the main window, open again, isn't the one window it was")
        await eventually({ updates.answerAlert != nil }, "Check for Updates… didn't check")
    }

    /// Help › Remove Graft's Data…, chosen with the main window closed,
    /// opens it again, as New App… does, so its sheet has a window on screen
    /// to show over; and it asks for the sheet.
    func test_remove_grafts_data_opens_the_closed_main_window() async throws {
        try AccessibilityTree.requireServed()
        let removeData = inertRemoveData()
        let item = hosted(RemoveDataCommand(store: removeData, available: true), size: NSSize(width: 260, height: 60))
        settle(item)
        let scene = try await closeTheMainScenesWindow()

        try clickButton(named: RemoveDataSheet.menuTitle, in: item.window)

        await eventually({ scene.isVisible }, "Remove Graft's Data… didn't open the main window")
        XCTAssertEqual(mainSceneWindows().map(ObjectIdentifier.init), [ObjectIdentifier(scene)],
                       "the main window, open again, isn't the one window it was")
        XCTAssertTrue(removeData.isPresented, "Remove Graft's Data… didn't ask for its sheet")
    }

    /// `w`'s window closed, `raise` puts up `what` (an alert or a sheet over
    /// it): New App… and Settings… still run, as they open the window. Once
    /// the window is back (as Window › Graft brings it), `what` is over it,
    /// on screen, and every command waits.
    private func assertRaisedWhileClosedShowsOnceBack(_ w: Win, _ what: String, raise: () async -> Void,
                                                       file: StaticString = #filePath, line: UInt = #line)
        async throws {
        w.window.close()
        await eventually({ !MainWindowCommands.shared.hasWindow }, "premise: the main window didn't close",
                         file: file, line: line)

        await raise()
        settle(w.hosted, seconds: 0.5)
        for command in [Command.newApp, .settings] {
            let ready = try await becomes(command, true)
            XCTAssertTrue(ready, "\(command.title) waits on \(what), raised with the main window closed",
                          file: file, line: line)
        }

        w.window.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: w.window)
        await eventually({ MainWindowCommands.shared.hasWindow }, "premise: the main window isn't back",
                         file: file, line: line)
        await eventually({ w.window.attachedSheet?.isVisible == true },
                         "\(what) isn't over the main window once it's back", file: file, line: line)
        try await assertAllWait("with \(what) up", file: file, line: line)
    }

    /// Check for Updates…'s answer, come in while the main window is
    /// closed: its alert shows over the window once it's back.
    func test_check_for_updates_answer_shows_over_the_main_window_once_back() async throws {
        let updates = inertUpdates()
        let w = try await window(on: .section(.builds), updates: updates)
        try await assertRaisedWhileClosedShowsOnceBack(w, "Check for Updates…'s answer") {
            await updates.checkNow()
            XCTAssertNotNil(updates.answerAlert, "premise: Check for Updates… answered")
        }
    }

    /// Check for Updates…, over a CLI that answers with no newer release:
    /// "You're up to date".
    private func upToDateUpdates() throws -> UpdateStore {
        let line = #"{"type":"update-check","ok":true,"current":"2.0","latest":"2.0","#
            + #""url":"https://github.com/GreenglassT/Graft/releases/tag/v2.0","update_available":false,"#
            + #""reason":null,"status":null,"message":null}"#
        let cli = try ScriptCLI("""
            case " $* " in
              *" --check-update "*) printf '%s\\n' '\(line)' ;;
            esac
            exit 0
            """, test: self)
        let folder = FileManager.default.temporaryDirectory.appending(path: "MainMenuTests-\(UUID().uuidString)")
        let updates = UpdateStore(
            runner: cli.runner, defaults: throwawayDefaults("MainMenuTests.upToDate"), now: Date.init,
            appVersion: "2.0", open: { _ in XCTFail("Check for Updates… opened a page") },
            updateLog: folder.appending(path: "update.log")
        )
        updates.announce = { _ in }
        return updates
    }

    /// Check for Updates…'s answers with OK alone, "You're up to date" and
    /// "Couldn't check for updates": OK is the default button, so Return
    /// closes the answer. Read off the alert's own button, over the main
    /// window, then clicked.
    func test_an_update_answer_with_ok_alone_closes_on_return() async throws {
        let cases = [("You're up to date", try upToDateUpdates()), ("Couldn't check for updates", inertUpdates())]
        for (title, updates) in cases {
            let w = try await window(on: .section(.builds), updates: updates)
            await updates.checkNow()
            await eventually({ w.window.attachedSheet != nil }, "no answer over the window: \(title)")
            let alert = try XCTUnwrap(w.window.attachedSheet)
            func buttons(in view: NSView?) -> [NSButton] {
                guard let view else { return [] }
                return ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
            }
            let texts = alert.contentView.map { fields(in: $0) }?.map(\.stringValue) ?? []
            let shown = buttons(in: alert.contentView).filter { !$0.isHidden }
            let ok = try XCTUnwrap(shown.first { $0.title == "OK" }, "no OK on \(title): \(shown.map(\.title))")
            let key = ok.keyEquivalent
            ok.performClick(nil)
            await eventually({ w.window.attachedSheet == nil }, "OK didn't close \(title)")
            takeDown(w.hosted)

            XCTAssertTrue(texts.contains(title), "premise: the answer is \(title): \(texts)")
            XCTAssertEqual(shown.map(\.title), ["OK"], "OK alone on \(title)")
            XCTAssertEqual(key, "\r", "OK is \(title)'s default button, which Return presses: its key is "
                           + "\(key.debugDescription)")
            XCTAssertNil(updates.answerAlert, "OK dismissed \(title)")
        }
    }

    /// Remove Graft's Data…'s sheet, asked for while the main window is
    /// closed: it shows over the window once it's back.
    func test_remove_grafts_datas_sheet_shows_over_the_main_window_once_back() async throws {
        let removeData = inertRemoveData()
        addTeardownBlock { removeData.close() }
        let w = try await window(on: .section(.builds), removeData: removeData)
        try await assertRaisedWhileClosedShowsOnceBack(w, "Remove Graft's Data…'s sheet") {
            removeData.open()
        }
    }

    /// A sheet that begins on the main window while it's closed doesn't
    /// count as over it until the window is back as the main window: New
    /// App… and Settings…, which bring it back, still run. (AppKit orders
    /// the window in to show the sheet, without making it key.) Once it's
    /// back, the sheet is over it, and every command waits.
    func test_a_sheet_beginning_on_the_closed_main_window_leaves_new_app_and_settings_running() async throws {
        try AccessibilityTree.requireServed()
        let commands = MainWindowCommands.shared
        let window = standInWindow()
        window.isReleasedWhenClosed = false
        commands.register(window) { _, _ in }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled],
                             backing: .buffered, defer: false)
        addTeardownBlock { if window.attachedSheet != nil { window.endSheet(sheet) } }
        window.close()
        await eventually({ !commands.hasWindow }, "premise: the closed window is still one the menu acts on")

        window.beginSheet(sheet, completionHandler: nil)
        XCTAssertTrue(window.attachedSheet === sheet, "premise: the sheet began on the closed window")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(commands.hasWindow, "premise: the window isn't back as the main window")

        XCTAssertFalse(commands.sheetUp, "a sheet over the closed window counts as over the main window")
        for command in [Command.newApp, .settings] {
            let ready = try await becomes(command, true)
            XCTAssertTrue(ready, "\(command.title) waits on a sheet over the closed main window")
        }

        window.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        await eventually({ commands.hasWindow }, "premise: the main window isn't back")
        try await assertAllWait("with the sheet over the main window, back")
    }

    // MARK: A command waiting for the main window

    /// What a window registered as the main window was asked to do.
    private final class Done {
        var commands: [Command] = []
    }

    /// A window to register as the main window, with nothing over it.
    private func standInWindow() -> NSWindow {
        hosted(Text("Example"), size: NSSize(width: 480, height: 320)).window
    }

    /// New App…, chosen with no main window, doesn't run in a window that
    /// registers with an alert already over it, and isn't kept: the next
    /// window to register doesn't run it either.
    func test_a_command_waiting_for_the_window_doesnt_run_under_an_alert_and_is_dropped() throws {
        try AccessibilityTree.requireServed()
        let commands = MainWindowCommands()
        var opens = 0
        commands.perform(.newApp, openWindow: { opens += 1 })
        XCTAssertEqual(opens, 1, "premise: New App… opened the main window")
        let first = standInWindow()
        let alert = NSAlert()
        alert.messageText = "Example failure."
        alert.beginSheetModal(for: first, completionHandler: nil)
        addTeardownBlock { if first.attachedSheet != nil { first.endSheet(alert.window) } }
        XCTAssertNotNil(first.attachedSheet, "premise: the alert is over the window")
        let done = Done()

        let registered = commands.register(first) { command, _ in done.commands.append(command) }

        XCTAssertEqual(done.commands, [], "New App… ran under the alert")
        first.endSheet(alert.window)
        commands.unregister(registered)
        let second = standInWindow()
        let next = commands.register(second) { command, _ in done.commands.append(command) }
        XCTAssertEqual(done.commands, [], "New App… was kept, and ran in the next window to register")
        commands.unregister(next)
    }

    /// New App…, chosen with no main window, runs in a window that
    /// registers within `pendingLifetime`, and not in one that registers
    /// after it.
    func test_a_command_waiting_for_the_window_expires() throws {
        try AccessibilityTree.requireServed()
        let commands = MainWindowCommands()
        var clock = Date()
        commands.now = { clock }
        let done = Done()

        commands.perform(.newApp)
        clock += MainWindowCommands.pendingLifetime + 1
        let late = standInWindow()
        let lateRegistration = commands.register(late) { command, _ in done.commands.append(command) }
        XCTAssertEqual(done.commands, [], "New App… ran in a window that registered after it expired")
        commands.unregister(lateRegistration)

        commands.perform(.newApp)
        clock += MainWindowCommands.pendingLifetime - 1
        let soon = standInWindow()
        let soonRegistration = commands.register(soon) { command, _ in done.commands.append(command) }
        XCTAssertEqual(done.commands, [.newApp], "New App… didn't run in a window that registered in time")
        commands.unregister(soonRegistration)
    }

    /// What's over the main window is what's attached to it, whatever
    /// AppKit's word on it: after a begin with no sheet behind it, a real
    /// sheet's begin and end leave every command able to run.
    func test_whats_over_the_window_is_its_attached_sheet() async throws {
        try AccessibilityTree.requireServed()
        let commands = MainWindowCommands()
        let window = standInWindow()
        let registered = commands.register(window) { _, _ in }
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled],
                             backing: .buffered, defer: false)
        addTeardownBlock {
            if window.attachedSheet != nil { window.endSheet(sheet) }
            commands.unregister(registered)
        }
        // A begin whose sheet never came, as AppKit's word out of step with
        // what's there (a missed end leaves the same).
        NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: window)
        try await Task.sleep(nanoseconds: 200_000_000)

        window.beginSheet(sheet, completionHandler: nil)
        await eventually({ commands.sheetUp }, "premise: the sheet wasn't counted")
        XCTAssertFalse(commands.isEnabled(.newApp), "premise: New App… runs with a sheet up")
        window.endSheet(sheet)
        await eventually({ window.attachedSheet == nil }, "premise: the sheet didn't end")

        await eventually({ !commands.sheetUp }, "a sheet still counted after the only one ended")
        XCTAssertTrue(commands.isEnabled(.newApp), "New App… waits with nothing over the window")
    }

    /// The main window registered twice, as a fresh view in the same
    /// window registers again, then the first registration taken back late,
    /// as that view's task ends: the window stays the main window, and the
    /// App menu stays live and runs in it.
    func test_a_late_unregister_of_an_earlier_registration_leaves_the_window_registered() async throws {
        try AccessibilityTree.requireServed()
        let commands = MainWindowCommands.shared
        let window = standInWindow()
        let done = Done()
        let first = commands.register(window) { command, _ in done.commands.append(command) }
        let second = commands.register(window) { command, _ in done.commands.append(command) }
        commands.show(AppPageCommands(app: "example", canBuild: true, canUpdate: true))
        let live = try await becomes(.editApp, true)
        XCTAssertTrue(live, "premise: the App menu is live")

        commands.unregister(first)

        XCTAssertTrue(commands.hasWindow, "a late unregister took the main window away")
        XCTAssertEqual(commands.appPage?.app, "example", "a late unregister took the page's word away")
        try choose(.editApp)
        XCTAssertEqual(done.commands, [.editApp], "Edit App… didn't run in the main window")
        commands.unregister(second)
        XCTAssertFalse(commands.hasWindow, "premise: the second registration, taken back, ends it")
    }

    // MARK: The App menu

    /// On Example+'s page, each App menu item follows the page's own
    /// button: ready, while Bravo builds, while an update runs, and while
    /// Example+ builds. Build & Install from the menu runs the build the
    /// page's button runs; a waiting one runs nothing.
    func test_the_app_items_follow_the_pages_buttons_and_build_as_its_button_does() async throws {
        let w = try await window(on: .app("example"))
        await eventually({ w.appUpdates.plans["example"] != nil }, "Example+'s plan")
        try await assertAgree(w, "Example+'s page", build: true, update: true)

        final class Release { var done = false }
        let release = Release()
        addTeardownBlock { release.done = true }
        XCTAssertTrue(w.config.launchBuild(appName: "bravo", delivery: .unknown) {
            let deadline = Date().addingTimeInterval(15)
            while !release.done, Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
            w.config.endBuild(appName: "bravo")
        }, "premise: Bravo's build started")
        try await assertAgree(w, "while Bravo builds", build: false)
        release.done = true
        await eventually({ w.config.buildingApp == nil }, "Bravo's build ended")

        XCTAssertTrue(w.config.beginUpdate(apps: ["bravo"]), "premise: the update started")
        try await assertAgree(w, "while an update runs", build: false, update: false)
        w.config.endUpdate()
        try await assertAgree(w, "once the update ends", build: true, update: true)

        try choose(.build)
        await eventually({ w.builds().count == 1 }, "the menu's Build & Install ran no build")
        await eventually({ w.config.buildingApp == "example" }, "Example+ isn't building")
        try await assertAgree(w, "while Example+ builds", build: false)
        w.releaseBuild()
        await eventually({ w.config.buildingApp == nil }, timeout: 10, "Example+'s build didn't end")
        try await assertAgree(w, "once Example+'s build ends", build: true)

        // The page's own button, for the argv to compare.
        try FileManager.default.removeItem(at: w.cli.log.deletingLastPathComponent().appending(path: "release"))
        let nodes = try AccessibilityTree.nodes(in: w.window)
        let button = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == AppDetailView.buildLabel })
        AccessibilityTree.press(button)
        await eventually({ w.builds().count == 2 }, "the page's Build & Install ran no build")
        let builds = w.builds()
        XCTAssertEqual(builds.first, builds.last, "the menu's build and the button's: \(builds)")
        w.releaseBuild()
        await eventually({ w.config.buildingApp == nil }, timeout: 10, "the second build didn't end")
    }

    /// Update… from the menu opens Example+'s update, as the page's Update…
    /// does; with its sheet up, every command waits, and each is back once
    /// it closes.
    func test_update_opens_the_apps_update_and_every_command_waits_while_it_is_up() async throws {
        let w = try await window(on: .app("example"))
        await eventually({ w.appUpdates.plans["example"] != nil }, "Example+'s plan")
        let ready = try await becomes(.update, true)
        XCTAssertTrue(ready, "premise: Update… doesn't wait")

        try choose(.update)

        await eventually({ w.appUpdates.sheet == .confirm }, "the update's confirmation")
        XCTAssertEqual(w.appUpdates.confirmation?.apps, ["example"], "Example+'s update, and only it")
        XCTAssertNil(w.config.updateRequest, "the page took the request")
        await eventually({ w.window.attachedSheet != nil }, "no sheet over the window")
        try await assertAllWait("with the update's sheet up")

        w.appUpdates.closeSheet()
        await eventually({ w.window.attachedSheet == nil }, "the update's sheet didn't close")
        for command in [Command.newApp, .settings, .editApp, .update] {
            let back = try await becomes(command, true)
            XCTAssertTrue(back, "\(command.title) once the sheet closed")
        }
    }

    /// Edit App… from the menu opens Example+'s Edit App, as the header's
    /// button does. In its name field, none of the four shortcuts is the
    /// field's, and each does nothing while the sheet is up: no second
    /// sheet, no build, no page change, and the name as it was.
    func test_edit_app_opens_the_sheet_and_in_its_field_the_shortcuts_do_nothing() async throws {
        let w = try await window(on: .app("example"))
        let ready = try await becomes(.editApp, true)
        XCTAssertTrue(ready, "premise: Edit App… doesn't wait")

        try choose(.editApp)

        await eventually({ w.window.attachedSheet != nil }, "Edit App didn't open")
        let sheet = try XCTUnwrap(w.window.attachedSheet)
        settle(w.hosted, seconds: 0.3)
        XCTAssertTrue(isEditApp(sheet), "not Edit App: \(fields(in: sheet).map(\.stringValue))")
        XCTAssertNil(w.config.editAppRequest, "the page took the request")
        try await assertAllWait("with Edit App up")

        let field = try XCTUnwrap(fields(in: sheet).first { $0.isEditable && $0.stringValue == "Example+" })
        XCTAssertTrue(sheet.makeFirstResponder(field), "premise: the name field takes focus")
        try assertShortcutsDoNothing(in: sheet, over: w, field: field)
    }

    /// While an alert is over the window, every command waits; each is back
    /// once it closes.
    func test_every_command_waits_while_an_alert_is_up() async throws {
        let w = try await window(on: .app("example"))
        let ready = try await becomes(.editApp, true)
        XCTAssertTrue(ready, "premise: Edit App… doesn't wait")

        w.config.lastError = "Example failure."

        await eventually({ w.window.attachedSheet != nil }, "no alert over the window")
        let alert = try XCTUnwrap(w.window.attachedSheet)
        try await assertAllWait("with an alert up")
        // Its OK, as a person closes it.
        func buttons(in view: NSView?) -> [NSButton] {
            guard let view else { return [] }
            return ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
        }
        let ok = try XCTUnwrap(buttons(in: alert.contentView).first { $0.title == "OK" && !$0.isHidden },
                               "no OK on the alert")
        ok.performClick(nil)
        await eventually({ w.window.attachedSheet == nil }, "the alert didn't close")
        XCTAssertNil(w.config.lastError, "premise: OK cleared the error")
        for command in [Command.newApp, .settings, .editApp] {
            let back = try await becomes(command, true)
            XCTAssertTrue(back, "\(command.title) once the alert closed")
        }
    }

    /// Bravo's page, which has no update: Update… isn't on it, and waits in
    /// the menu.
    func test_on_a_page_without_an_update_update_waits() async throws {
        let w = try await window(on: .app("bravo"))
        try await assertAgree(w, "Bravo's page", build: true, update: false)
    }

    /// Example+ without its IPA: Build & Install waits on the page and in
    /// the menu. Asked for anyway, by the menu's command or by a request
    /// that reaches the page, it runs nothing.
    func test_without_an_ipa_build_waits_and_runs_nothing() async throws {
        let w = try await window(on: .app("example"), Fixture(exampleHasIPA: false))
        try await assertAgree(w, "Example+ without its IPA", build: false)

        try choose(.build)
        MainWindowCommands.shared.perform(.build)
        XCTAssertNil(w.config.buildRequest, "the command asked the page to build while it waits")
        settle(w.hosted, seconds: 0.5)
        w.config.buildRequest = "example"
        await eventually({ w.config.buildRequest == nil }, "the page didn't take the request")

        settle(w.hosted, seconds: 0.8)
        XCTAssertEqual(w.builds(), [], "a waiting Build & Install ran a build")
        XCTAssertNil(w.config.buildingApp, "a waiting Build & Install started a build")
    }

    /// Build & Install for an app whose page isn't showing (its page said
    /// what it may do, then went, before the command came) starts nothing:
    /// not then, and not when that page next shows.
    func test_a_build_for_an_app_whose_page_isnt_showing_starts_nothing() async throws {
        let w = try await window(on: .section(.builds))
        // Example+'s page, as it says what it may do just before it goes.
        MainWindowCommands.shared.show(AppPageCommands(app: "example", canBuild: true, canUpdate: true))
        let ready = try await becomes(.build, true)
        XCTAssertTrue(ready, "premise: Build & Install follows Example+'s page")

        try choose(.build)

        XCTAssertNil(w.config.buildRequest, "a build was asked for Example+ while the Builds pane shows")
        // Example+'s page, from its row's Edit App….
        let example = try XCTUnwrap(w.config.apps.first { $0.name == "example" })
        let table = try XCTUnwrap(backingTableView(in: w.window.contentView), "no sidebar list")
        let menus = (0..<table.numberOfRows).compactMap {
            AppPageLayoutBTests.contextMenu(row: $0, of: table, in: w.window)
        }
        let menu = try XCTUnwrap(menus.first { $0.items.contains { $0.title == SidebarView.removeTitle(for: example) } },
                                 "no row's menu removes Example+")
        let edit = try XCTUnwrap(menu.items.firstIndex { $0.title == EditAppButton.label }, "no Edit App…")
        menu.performActionForItem(at: edit)
        await eventually({ w.window.attachedSheet != nil && w.config.editAppRequest == nil },
                         "premise: Example+'s page didn't show")
        settle(w.hosted, seconds: 1.0)
        XCTAssertNil(w.config.buildingApp, "Example+'s page started the build asked for while it wasn't showing")
    }

    /// A free Apple ID with Example+ a Sideload app: both wait.
    func test_on_a_free_account_a_sideload_apps_build_and_update_wait() async throws {
        let w = try await window(on: .app("example"), Fixture(account: "free", exampleDelivery: "sideload"))
        XCTAssertEqual(w.config.account, .free, "premise: a free Apple ID")
        await eventually({ w.appUpdates.plans["example"] != nil }, "Example+'s plan")
        try await assertAgree(w, "a free Apple ID's Sideload app", build: false, update: false)
    }

    /// Example TV's page: the menu follows it.
    func test_on_an_apple_tv_apps_page_the_items_follow_it() async throws {
        let w = try await window(on: .app("example-tv"))
        try await assertAgree(w, "Example TV's page", update: false)
    }

    /// On another pane, or with no app, the App menu's items wait and New
    /// App… and Settings… don't.
    func test_on_another_pane_or_with_no_apps_the_app_items_wait() async throws {
        let builds = try await window(on: .section(.builds))
        try await assertAgree(builds, "the Builds pane", build: false, update: false)
        let edit = try pageButtons(builds)[.editApp]
        XCTAssertEqual(edit, false, "premise: no Edit App… on the Builds pane")
        for command in [Command.newApp, .settings] {
            let ready = try await becomes(command, true)
            XCTAssertTrue(ready, "\(command.title) on the Builds pane")
        }
        builds.window.close()
        await eventually({ !MainWindowCommands.shared.hasWindow }, "the closed window is still the main window")

        let none = try await window(on: nil, Fixture(apps: false))
        try await assertAgree(none, "no apps", build: false, update: false)
        for command in Self.appItems {
            let waits = try await becomes(command, false)
            XCTAssertTrue(waits, "\(command.title) with no apps")
        }
    }

    // MARK: Text fields

    /// The four shortcuts sent as AppKit sends a key equivalent, to `window`
    /// (the focused `field`'s), then to the menu bar: no field claims one,
    /// and none changes anything while a sheet is up over `w`'s window.
    private func assertShortcutsDoNothing(in window: NSWindow, over w: Win, field: NSTextField,
                                          file: StaticString = #filePath, line: UInt = #line) throws {
        let text = field.stringValue
        let shown = w.window.title
        let sheet = w.window.attachedSheet
        let builds = w.builds()
        for command in Command.allCases {
            guard let key = command.key else { continue }
            let claimed = try send(key, to: window)
            XCTAssertFalse(claimed.view, "the field claimed ⌘\(key)", file: file, line: line)
            settle(w.hosted, seconds: 0.2)
        }
        XCTAssertEqual(field.stringValue, text, "the field's text changed", file: file, line: line)
        XCTAssertTrue(w.window.attachedSheet === sheet, "another sheet took its place", file: file, line: line)
        XCTAssertNil(sheet?.attachedSheet, "a sheet opened over it", file: file, line: line)
        XCTAssertEqual(w.window.title, shown, "the page changed", file: file, line: line)
        XCTAssertEqual(w.builds(), builds, "a build ran", file: file, line: line)
    }

    /// ⌘`key` as AppKit routes a key equivalent: to `window`'s views
    /// first, and to the menu bar only if none claimed it.
    private func send(_ key: Character, to window: NSWindow) throws -> (view: Bool, menu: Bool) {
        let codes: [Character: UInt16] = ["n": 45, ",": 43, "e": 14, "b": 11]
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: String(key), charactersIgnoringModifiers: String(key), isARepeat: false,
            keyCode: codes[key] ?? 0
        ))
        if window.performKeyEquivalent(with: event) { return (true, false) }
        return (false, try mainMenu().performKeyEquivalent(with: event))
    }

    /// In a Settings field, nothing over the window: no shortcut is the
    /// field's, ⌘E and ⌘B do nothing (no app page shows), and ⌘N opens Add
    /// App. In Add App's search field, then, none does anything.
    func test_in_a_settings_field_new_app_fires_and_in_add_apps_search_nothing_does() async throws {
        let w = try await window(on: .section(.settings))
        await eventually({ self.fields(in: w.window).contains { $0.isEditable && $0.stringValue == "ABCDE12345" } },
                         "no Team ID field")
        let field = try XCTUnwrap(fields(in: w.window).first { $0.isEditable && $0.stringValue == "ABCDE12345" })
        XCTAssertTrue(w.window.makeFirstResponder(field), "premise: the Team ID field takes focus")
        let builds = w.builds()

        for key: Character in ["e", "b", ","] {
            let claimed = try send(key, to: w.window)
            XCTAssertFalse(claimed.view, "the Settings field claimed ⌘\(key)")
            settle(w.hosted, seconds: 0.2)
        }
        XCTAssertEqual(field.stringValue, "ABCDE12345", "the field's text changed")
        XCTAssertNil(w.window.attachedSheet, "a sheet opened")
        XCTAssertEqual(w.window.title, "Settings", "the page changed")
        XCTAssertEqual(w.builds(), builds, "a build ran")

        let ready = try await becomes(.newApp, true)
        XCTAssertTrue(ready, "premise: New App… doesn't wait")
        let claimed = try send("n", to: w.window)
        XCTAssertFalse(claimed.view, "the Settings field claimed ⌘N")
        XCTAssertTrue(claimed.menu, "⌘N didn't reach New App…")
        await eventually({ w.window.attachedSheet != nil }, "Add App didn't open")
        let sheet = try XCTUnwrap(w.window.attachedSheet)
        settle(w.hosted, seconds: 0.3)
        XCTAssertTrue(isAddApp(sheet), "not Add App")
        XCTAssertEqual(field.stringValue, "ABCDE12345", "the field's text changed")

        let search = try XCTUnwrap(fields(in: sheet).first { placeholder($0) == AppStoreSearchForm.placeholder })
        XCTAssertTrue(sheet.makeFirstResponder(search), "premise: the search field takes focus")
        try await assertAllWait("with Add App up")
        try assertShortcutsDoNothing(in: sheet, over: w, field: search)
    }
}
