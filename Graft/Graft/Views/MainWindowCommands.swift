import AppKit
import SwiftUI

/// The menu bar's commands for the main window: File › New App… (⌘N),
/// Settings… (⌘,), and the App menu's Edit App… (⌘E), Build & Install (⌘B)
/// and Update…, for the app whose page is showing.
///
/// One for the app, as the menu bar is one (`shared`). The window registers
/// with it (`MainWindowRegistration`) and stays registered while it's
/// closed, as its scene keeps it to show again; an app's page says what its
/// own Build & Install and Update… may do while it shows
/// (`AppPageCommands`), so each item waits exactly when the page's button
/// does. A command does what the sidebar's + and Settings row, or the
/// page's own button, does, through the same request (`ContentView`).
///
/// Every command waits while a sheet or an alert is over the main window:
/// opening Settings or Add App over it would close it and drop what it
/// holds. With no main window, New App… and Settings… open it (the one
/// `Window` scene, which can't make a second) and act once it registers or
/// is back on screen. The scene keeps its window while it's closed: the
/// same window comes back.
@MainActor
final class MainWindowCommands: ObservableObject {
    /// The app's: `GraftApp`'s menu bar reads it and its window registers
    /// with it. A test hosts a window against it to check the menu bar.
    static let shared = MainWindowCommands()

    /// The menu bar's commands for the main window.
    enum Command: CaseIterable, Hashable {
        case newApp, settings, editApp, build, update

        /// The item's title: the on-page button's label for an App menu
        /// item.
        @MainActor var title: String {
            switch self {
            case .newApp: return "New App…"
            case .settings: return "Settings…"
            case .editApp: return EditAppButton.label
            case .build: return AppDetailView.buildLabel
            case .update: return AppUpdateText.buttonTitle
            }
        }

        /// The key that chooses it with ⌘, or nil for none. No other item
        /// of the menu bar has it.
        var key: Character? {
            switch self {
            case .newApp: return "n"
            case .settings: return ","
            case .editApp: return "e"
            case .build: return "b"
            case .update: return nil
            }
        }
    }

    /// The App menu's title. It sits between View and Window.
    static let appMenuTitle = "App"

    /// How long New App… or Settings…, chosen with no main window, waits
    /// for the window to register: an open that fails can't fire it much
    /// later.
    static let pendingLifetime: TimeInterval = 5

    /// What the main window does for a command, with the name of the app
    /// whose page shows for an App menu item (`ContentView`).
    typealias Perform = @MainActor (Command, String?) -> Void

    /// A main window is registered (`register`) and open: not closed since,
    /// or back on screen.
    @Published private(set) var hasWindow = false
    /// A sheet or an alert is over the main window: its `attachedSheet`,
    /// read again each time AppKit begins or ends one on it, so it can't
    /// drift from what's there. One over another is on the first one.
    @Published private(set) var sheetUp = false
    /// The page showing in the main window, while it's an app's.
    @Published private(set) var appPage: AppPageCommands?

    /// Unpublished: the window, held weakly, kept while it's closed;
    /// `hasWindow` says whether it's open.
    private weak var window: NSWindow?
    /// Unpublished: what the window does for a command, set with `window`.
    private var actions: Perform?
    /// Unpublished: New App… or Settings…, chosen with no main window, and
    /// when. Taken as a window registers, which does it if it can run then
    /// and `pendingLifetime` hasn't passed.
    private var pending: (command: Command, at: Date)?
    /// Unpublished: the clock `pending` is timed by. A test's moves on.
    var now: () -> Date = Date.init
    /// Unpublished: the window's sheet and close notifications.
    private var observers: [NSObjectProtocol] = []
    /// Unpublished: how many times a page has said what its buttons may do
    /// (`show`), so a page that takes it back late leaves a later one's.
    private var shows = 0
    /// Unpublished: how many times a window has registered (`register`),
    /// so a view that takes its registration back late leaves a later
    /// one's, of the same window too.
    private var registrations = 0

    /// Whether `command` can run. New App… and Settings… can with no main
    /// window, which they open.
    ///
    /// What's over the window is its sheets and alerts (`sheetUp`), not its
    /// popovers: Build options, the only one, holds no draft. A popover
    /// that held one would need counting here, as a sheet is.
    func isEnabled(_ command: Command) -> Bool {
        guard !sheetUp else { return false }
        switch command {
        case .newApp, .settings: return true
        case .editApp: return hasWindow && appPage != nil
        case .build: return hasWindow && appPage?.canBuild == true
        case .update: return hasWindow && appPage?.canUpdate == true
        }
    }

    /// The menu bar's item, chosen: the main window, brought forward, does
    /// it. With no main window, or with it closed, New App… and Settings…
    /// call `openWindow` and run once the window registers or is back on
    /// screen. Nothing while it can't run.
    func perform(_ command: Command, openWindow: () -> Void = {}) {
        guard isEnabled(command) else { return }
        guard hasWindow, window != nil, actions != nil else {
            guard command == .newApp || command == .settings else { return }
            pending = (command, now())
            openWindow()
            watchForReturn()
            return
        }
        act(command)
    }

    /// After `openWindow`: the closed main window back on screen, within
    /// `pendingLifetime`, even where it isn't made key (an app in the
    /// background). Nothing while no window is registered: registering runs
    /// the command.
    private func watchForReturn() {
        guard let window else { return }
        let id = ObjectIdentifier(window)
        Task { @MainActor [weak self] in
            let deadline = Date().addingTimeInterval(MainWindowCommands.pendingLifetime)
            while Date() < deadline {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.pending != nil else { return }
                self.reopened(id)
            }
        }
    }

    /// `window` is the main window, and `perform` what it does for each
    /// command. A command chosen while there was none runs at once
    /// (`onScreen`). Returns what `unregister` takes it back by.
    @discardableResult
    func register(_ window: NSWindow, perform: @escaping Perform) -> Int {
        registrations += 1
        if self.window !== window { stopObserving() }
        self.window = window
        actions = perform
        if observers.isEmpty { observe(window) }
        onScreen(window)
        return registrations
    }

    /// The main window is open: what's over it, and a command chosen while
    /// it wasn't, which runs if it can and was chosen within
    /// `pendingLifetime`, and is dropped otherwise.
    private func onScreen(_ window: NSWindow) {
        sheetUp = window.attachedSheet != nil
        if !hasWindow { hasWindow = true }
        if let waiting = pending {
            pending = nil
            if now().timeIntervalSince(waiting.at) < Self.pendingLifetime, isEnabled(waiting.command) {
                act(waiting.command)
            }
        }
    }

    /// The main window `id` names closed. It stays registered, with what its
    /// page said, as its scene keeps the window to show again; nothing acts
    /// on it until it's back (`reopened`).
    private func closed(_ id: ObjectIdentifier) {
        guard let window, ObjectIdentifier(window) == id else { return }
        if hasWindow { hasWindow = false }
        if sheetUp { sheetUp = false }
    }

    /// The main window `id` names is back on screen, as its scene opens it
    /// again: made key (Window › Graft, the Dock), or shown for a command
    /// (`watchForReturn`).
    private func reopened(_ id: ObjectIdentifier) {
        guard !hasWindow, let window, ObjectIdentifier(window) == id, window.isVisible, actions != nil else { return }
        onScreen(window)
    }

    /// The registration `registered` names ends: its view is gone, whether
    /// or not its window is gone too by then. Nothing if a window has
    /// registered since, another or the same one (a fresh view in it):
    /// that registration stands.
    func unregister(_ registered: Int) {
        guard registered == registrations else { return }
        stopObserving()
        self.window = nil
        actions = nil
        hasWindow = false
        sheetUp = false
        appPage = nil
    }

    /// As at launch, for the next test: no main window, no page, no command
    /// waiting, and the real clock. `MainMenuTests`' tearDown.
    func resetForTests() {
        stopObserving()
        window = nil
        actions = nil
        pending = nil
        now = Date.init
        if hasWindow { hasWindow = false }
        if sheetUp { sheetUp = false }
        if appPage != nil { appPage = nil }
    }

    /// An app's page shows, and says what its buttons may do. Returns what
    /// `hide` takes it back by.
    @discardableResult
    func show(_ page: AppPageCommands) -> Int {
        shows += 1
        if appPage != page { appPage = page }
        return shows
    }

    /// The page that said `shown` went, or says something else. Nothing if
    /// a page has said something since.
    func hide(_ shown: Int) {
        if shown == shows, appPage != nil { appPage = nil }
    }

    private func act(_ command: Command) {
        guard let window, let perform = actions else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        switch command {
        case .newApp, .settings:
            perform(command, nil)
        case .editApp, .build, .update:
            if let app = appPage?.app { perform(command, app) }
        }
    }

    /// AppKit's word on `window`'s sheets: as one begins or ends, whether
    /// one is attached, read on the next turn of the run loop (a sheet can
    /// begin while SwiftUI draws, which mustn't publish). Its closing and
    /// its coming back, on the next turn too.
    private func observe(_ window: NSWindow) {
        let center = NotificationCenter.default
        let later: (@escaping @MainActor () -> Void) -> Void = { block in
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(block) }
        }
        let id = ObjectIdentifier(window)
        observers = [
            center.addObserver(forName: NSWindow.willBeginSheetNotification, object: window, queue: nil) { [weak self] _ in
                later { self?.rereadSheet(of: id) }
            },
            center.addObserver(forName: NSWindow.didEndSheetNotification, object: window, queue: nil) { [weak self] _ in
                later { self?.rereadSheet(of: id) }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
                later { self?.closed(id) }
            },
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: nil) { [weak self] _ in
                later { self?.reopened(id) }
            },
        ]
    }

    /// Whether a sheet is attached to the main window, if it's still the
    /// one `id` names and it's open. A sheet that begins on it while it's
    /// closed (Help's commands raise theirs as they open it) leaves New
    /// App… and Settings… running, as they open the window; `onScreen` reads
    /// it once the window is back.
    private func rereadSheet(of id: ObjectIdentifier) {
        guard hasWindow, let window, ObjectIdentifier(window) == id else { return }
        let up = window.attachedSheet != nil
        if sheetUp != up { sheetUp = up }
    }

    private func stopObserving() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }
}

/// What the app page showing in the main window says the App menu's items
/// may do (`MainWindowCommands`): its Build & Install and Update…, each
/// enabled exactly when the page's own button is, and shown for Update….
/// Edit App… runs whenever an app's page shows, as the header's button
/// always does.
struct AppPageCommands: Equatable {
    /// The app, by name.
    let app: String
    let canBuild: Bool
    let canUpdate: Bool
}

/// Registers the window it's drawn in as the main window with `commands`
/// (`MainWindowCommands.register`), with what that window does for each
/// command, for as long as it's drawn there. Nil `commands`, as in a test
/// of something else, registers nothing.
struct MainWindowRegistration: View {
    @PassedThrough var commands: MainWindowCommands?
    let perform: MainWindowCommands.Perform

    /// The window this is drawn in, held weakly, and its identity, which a
    /// change of window registers again by.
    @State private var found = FoundWindow()
    @State private var windowID: ObjectIdentifier?

    init(commands: MainWindowCommands?, perform: @escaping MainWindowCommands.Perform) {
        _commands = PassedThrough(wrappedValue: commands)
        self.perform = perform
    }

    var body: some View {
        WindowReader { window in
            found.window = window
            windowID = window.map(ObjectIdentifier.init)
        }
        .frame(width: 0, height: 0)
        .task(id: windowID) {
            guard let commands, let id = windowID else { return }
            let registered: Int
            do {
                guard let window = found.window, ObjectIdentifier(window) == id else { return }
                registered = commands.register(window, perform: perform)
            }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
            commands.unregister(registered)
        }
    }

    private final class FoundWindow {
        weak var window: NSWindow?
    }
}

/// Says which window it's drawn in as it moves into one, and nil as it
/// leaves it, on the next turn of the run loop: it moves while SwiftUI
/// draws, and the answer sets state.
private struct WindowReader: NSViewRepresentable {
    let changed: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> ReaderView {
        ReaderView(changed: changed)
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.changed = changed
    }

    final class ReaderView: NSView {
        var changed: @MainActor (NSWindow?) -> Void

        init(changed: @escaping @MainActor (NSWindow?) -> Void) {
            self.changed = changed
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { return nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = self.window
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.changed(window) }
            }
        }
    }
}

/// File › New App… or Settings…: in the main window, brought forward or
/// opened first, what the sidebar's + or its Settings row does.
struct MainWindowCommand: View {
    let command: MainWindowCommands.Command
    @ObservedObject var commands: MainWindowCommands
    /// Not where this copy can't run, nor while a rebuild replaces the app:
    /// no main window acts on it then.
    let available: Bool

    @Environment(\.openWindow) private var openWindow

    init(_ command: MainWindowCommands.Command, commands: MainWindowCommands, available: Bool) {
        self.command = command
        _commands = ObservedObject(wrappedValue: commands)
        self.available = available
    }

    var body: some View {
        Button(command.title) {
            guard available else { return }
            commands.perform(command, openWindow: { openWindow(id: GraftApp.mainWindowID) })
        }
        .menuShortcut(command)
        .disabled(!available || !commands.isEnabled(command))
    }
}

/// The App menu: Edit App…, Build & Install and Update… for the app whose
/// page is showing in the main window, each as the page's own button.
struct AppMenuItems: View {
    @ObservedObject var commands: MainWindowCommands

    var body: some View {
        ForEach([MainWindowCommands.Command.editApp, .build, .update], id: \.self) { command in
            Button(command.title) { commands.perform(command) }
                .menuShortcut(command)
                .disabled(!commands.isEnabled(command))
        }
    }
}

private extension View {
    /// `command`'s shortcut, with ⌘, where it has one.
    @ViewBuilder
    func menuShortcut(_ command: MainWindowCommands.Command) -> some View {
        if let key = command.key {
            keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        } else {
            self
        }
    }
}
