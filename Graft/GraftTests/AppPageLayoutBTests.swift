import SwiftUI
import XCTest
@testable import Graft

/// The app page, set 2 (D§6.1 set 2): B's layout, as the 2.7 hands-on
/// settled it. One build card under the header: its first row holds the
/// device line with Change and, at the row's right end, Build & Install with
/// ⌄ (under the line when the two don't fit side by side); the status line
/// sits under that row, plain, then the option pills and the links. The
/// update line and the problem cards sit under the card, then the IPA card,
/// then the Tweaks card under it, each the column's full width, then the
/// build log.
///
/// Texts, button names and tooltips are read off the accessibility tree, and
/// so are the frames of what the page lays out. The card's slots and the two
/// input cards are also hosted alone with probes, whose frames SwiftUI
/// reports, and the page's column is a value (`AppDetailView.column`).
@MainActor
final class AppPageLayoutBTests: XCTestCase {
    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    // MARK: The page, over one stand-in CLI

    /// What the stand-in CLI prints, verb by verb. Nil prints nothing.
    struct Fixture {
        var app = AppPageLayoutBTests.appLine()
        var account: String? = "paid"
        var delivery: String? = nil
        var cached: String? = nil
        var appStoreCheck: String? = nil
        var builds = ""
        /// `--devices`' events; nil leaves the device list unloaded.
        var devices: String? = nil
        /// `--jit-check`'s event; nil answers nothing.
        var jitCheck: String? = nil
        /// What a build prints.
        var build = ""
        var playCover: PlayCover = .inert
        /// More `app` events, beside `example`'s, whose page is the one shown.
        var otherApps: [String] = []
        /// What `--appstore-get` runs.
        var get = ""
        /// What `--jit` runs.
        var jitRun = ""
        /// What `--set-app-options` runs (`savesSwitch()` saves).
        var setAppOptions = ""
        /// `example`'s `app` event once a file `switched` is beside the
        /// stand-in (`savesSwitch()` makes it); nil keeps `app`.
        var switchedApp: String? = nil
        /// What this copy of Graft can do on this Mac: a Mac with Apple
        /// silicon, or `IntelGatingTests.intelMac`.
        var mac = MacSupport.appleSilicon
        /// Draw the page's controls as the front window's, whichever app is
        /// in front, so a filled button shows its fill (`filled(_:)`).
        var drawsActive = false
    }

    /// A `--set-app-options` that saves: `example`'s `switchedApp` from then
    /// on, and the CLI's `app-updated` for `changed`.
    static func savesSwitch(changed: [String] = ["delivery"]) -> String {
        let fields = changed.map { "\"\($0)\"" }.joined(separator: ",")
        return #"touch "$(dirname "$0")/switched"; "#
            + AppDetailLayoutTests.printing([#"{"type":"app-updated","name":"example","changed":[\#(fields)]}"#])
    }

    struct Page {
        let hosted: Hosted
        let config: ConfigStore
        let cli: ScriptCLI
        let jit: JITStore
        let appStore: AppStoreStore
    }

    /// `example`'s `app` event.
    nonisolated static func appLine(tweaks: [String] = [], delivery: String = "livecontainer",
                                    platform: String = "ios", name: String = "example",
                                    displayName: String = "Example+",
                                    bundleId: String = "com.example.app") -> String {
        let attached = tweaks.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"type":"app","name":"\#(name)","bundle_id":"\#(bundleId)","preferred_version":"latest","#
            + #""tweaks":[\#(attached)],"display_name":"\#(displayName)","delivery":"\#(delivery)","#
            + #""platform":"\#(platform)","auto_profile":false,"keep_bundle_id":true,"#
            + #""strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
    }

    /// An out-of-date delivery of `example`, with `reasons`.
    static func staleDelivery(reasons: [String]) -> String {
        let joined = reasons.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"type":"delivery-state","app":"example","kind":"stale","#
            + #""summary":"Changed since the last delivery.","reasons":[\#(joined)],"#
            + #""pushed_at":"2026-05-13T16:20:00+00:00"}"#
    }

    /// The default iPhone, connected. Its udid is the one Open with JIT's
    /// check is about (`JITStoreTests.checkLine`).
    static func phone(name: String = "iPhone 15 Pro", udid: String = JITStoreTests.udid) -> String {
        [AppDetailLayoutTests.deviceEvent(name: name, udid: udid), AppDetailLayoutTests.devicesEnd]
            .joined(separator: "\n")
    }

    static let noDevices = #"{"type":"devices-end","count":0,"failed":0}"#

    /// PlayCover, installed: LaunchServices has an app for its bundle id.
    static let playCoverInstalled = PlayCover(lookup: { _ in URL(fileURLWithPath: "/nonexistent/PlayCover.app") },
                                              openURL: { _ in })

    /// The page for `example`, in a window of `size`, over a stand-in CLI
    /// that answers from `f`. `split` hosts it as it ships, in a split
    /// view's detail column beside a sidebar, and `fullSize` in a window
    /// like Graft's, its content under the title bar. `readsTree` false is
    /// for a test that reads no accessibility tree, which runs whether macOS
    /// serves it or not.
    func page(_ f: Fixture, size: NSSize = NSSize(width: 1100, height: 1000), split: Bool = false,
              fullSize: Bool = false, readsTree: Bool = true, live: Bool = false) async throws -> Page {
        if readsTree { try AccessibilityTree.requireServed() }
        let account = f.account.map { #"{"type":"account","account":"\#($0)"}"# }
        let p = AppDetailLayoutTests.printing
        let list = p([account, f.app] + f.otherApps.map(Optional.some) + [f.delivery])
        let listed = f.switchedApp.map { after in
            #"if [ -e "$(dirname "$0")/switched" ]; then "#
                + p([account, after] + f.otherApps.map(Optional.some) + [f.delivery]) + "; else \(list); fi"
        } ?? list
        let cli = try ScriptCLI("""
            case " $* " in
              *" --list "*) \(listed); exit 0 ;;
              *" --set-app-options "*) \(f.setAppOptions.isEmpty ? ":" : f.setAppOptions); exit 0 ;;
              *" --cached-ipa "*) \(p([f.cached])); exit 0 ;;
              *" --appstore-check "*) \(p([f.appStoreCheck])); exit 0 ;;
              *" --builds "*) \(p([f.builds.isEmpty ? nil : f.builds])); exit 0 ;;
              *" --devices "*) \(p([f.devices])); exit 0 ;;
              *" --jit-check "*) \(p([f.jitCheck])); exit 0 ;;
              *" --jit "*) \(f.jitRun.isEmpty ? ":" : f.jitRun); exit 0 ;;
              *" --appstore-get "*) \(f.get.isEmpty ? ":" : f.get); exit 0 ;;
              *" --appstore-status "*|*" --reconcile "*|*" --tweaks "*|*" --settings "*|*" --plan "*) exit 0 ;;
              *" example ") \(f.build.isEmpty ? ":" : f.build); exit 0 ;;
            esac
            exit 0
            """, test: self)
        let runner = cli.runner
        let config = ConfigStore(runner: runner, notify: { _ in })
        config.postNote = { _ in }
        let apps = try await config.loadApps()
        let app = try XCTUnwrap(apps.first { $0.name == "example" }, "premise: the fixture's app")
        let devices = DevicesStore(runner: runner)
        if f.devices != nil { _ = try? await devices.load() }
        let jit = JITStore(runner: runner, hold: TerminationHold(control: InertControl()))
        let appStore = AppStoreStore(runner: runner, shell: NoAdminShell())
        let (artwork, tweaks, staged) = (ArtworkStore(runner: runner), TweaksStore(runner: runner),
                                         StagedIPAStore(runner: runner))
        let (liveContainer, settings) = (LiveContainerStore(runner: runner), SettingsStore(runner: runner))
        let make = { (app: AppRecord) in
            AppDetailView(
                app: app, runner: runner, store: config, artwork: artwork,
                devices: devices, tweaksStore: tweaks, staged: staged,
                appStore: appStore,
                liveContainer: liveContainer,
                settings: settings, showSettings: { _ in }, playCover: f.playCover,
                jit: jit
            )
        }
        // `live`: the page for `example` as the list reads it each time, as
        // the window shows it, so a change to its config redraws the page.
        let made = (live ? AnyView(LivePage(config: config, make: make)) : AnyView(make(app)))
            .environment(\.macSupport, f.mac)
        let pane = f.drawsActive ? AnyView(made.environment(\.controlActiveState, .key)) : AnyView(made)
        let box: Hosted
        if split {
            box = Self.hostedResizable(
                NavigationSplitView {
                    List { Text("Bravo"); Text("Delta"); Text("Example+") }
                        .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
                } detail: { pane },
                size: size, fullSize: fullSize)
        } else {
            box = hosted(pane, size: size)
        }
        // Awaited, so the page's own tasks (`--cached-ipa`, `--builds`,
        // `--jit-check`) run.
        try await Task.sleep(nanoseconds: 800_000_000)
        if f.jitCheck != nil, let udid = devices.devices.first?.udid {
            let deadline = Date().addingTimeInterval(5)
            while jit.check(app: "example", udid: udid) == nil, Date() < deadline {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertNotNil(jit.check(app: "example", udid: udid), "premise: the page asked --jit-check")
        }
        settle(box, seconds: 0.3)
        return Page(hosted: box, config: config, cli: cli, jit: jit, appStore: appStore)
    }

    /// The pane in a resizable window, as `AppDetailLayoutTests.hosted`
    /// lays one out for a fit check: `NSHostingView` grows past the window
    /// it was framed to when its content demands more, so its bounds are
    /// the overflow. Tracked, so it goes when the test does.
    static func hostedResizable<V: View>(_ view: V, size: NSSize, fullSize: Bool = false) -> Hosted {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: fullSize ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                                  : [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        window.makeKeyAndOrderFront(nil)
        HostedWindows.track(window)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return Hosted(window: window, size: size)
    }

    func texts(_ page: Page) throws -> [String] { try AccessibilityTree.texts(in: page.hosted.window) }

    /// Buttons' names, and menus' (⋯ and Change are menu buttons).
    func buttonNames(_ page: Page) throws -> [String] {
        try AccessibilityTree.nodes(in: page.hosted.window)
            .filter { [kAXButtonRole, kAXMenuButtonRole].contains($0.role) }.map(\.name)
    }

    func button(_ page: Page, _ name: String) throws -> AccessibilityTree.Node? {
        try AccessibilityTree.nodes(in: page.hosted.window).first { $0.role == kAXButtonRole && $0.name == name }
    }

    func text(_ page: Page, _ value: String) throws -> AccessibilityTree.Node? {
        try AccessibilityTree.nodes(in: page.hosted.window)
            .first { $0.role == kAXStaticTextRole && ($0.value as? String) == value }
    }

    /// For a failure's message, which can't throw.
    func shown(_ page: Page) -> [String] { (try? texts(page)) ?? [] }
    func shownButtons(_ page: Page) -> [String] { (try? buttonNames(page)) ?? [] }

    /// The device line: the bar's sentence, one element for VoiceOver.
    func deviceLine(_ page: Page, naming name: String = "iPhone 15 Pro") throws -> AccessibilityTree.Node? {
        try AccessibilityTree.nodes(in: page.hosted.window).first {
            $0.role == kAXStaticTextRole && (($0.value as? String)?.contains(name) == true)
                && (($0.value as? String)?.contains("Delivers to LiveContainer on") == true)
        }
    }

    /// Change, a menu button.
    func change(_ page: Page) throws -> AccessibilityTree.Node? {
        try AccessibilityTree.nodes(in: page.hosted.window).first {
            $0.role == kAXMenuButtonRole && $0.name == "Change the device for Build & Install"
        }
    }

    /// The first text that starts with `prefix`.
    func text(_ page: Page, startingWith prefix: String) throws -> AccessibilityTree.Node? {
        try AccessibilityTree.nodes(in: page.hosted.window)
            .first { $0.role == kAXStaticTextRole && (($0.value as? String)?.hasPrefix(prefix) == true) }
    }

    /// Where `node` sits, from the accessibility API: in screen points, from
    /// the top left. Its x is the window's own x on screen.
    func frame(_ node: AccessibilityTree.Node?, _ what: String,
               file: StaticString = #filePath, line: UInt = #line) throws -> CGRect {
        let found = try XCTUnwrap(node, "no \(what) on the page", file: file, line: line)
        return try XCTUnwrap(AccessibilityTree.frame(of: found), "\(what) has no frame", file: file, line: line)
    }

    /// A device name nobody types, and nothing stops: it wraps in the card.
    static let longName = "Owners-iPhone-15-Pro-the-one-on-the-bench-by-the-window-do-not-"
        + "wipe-this-one-it-has-the-good-jailbreak-on-it-and-the-cable-is-fine"

    /// Build & Install's buttons as the page draws them: Build & Install,
    /// Stop while it builds, and ⌄. A stand-in of the page's own size, for
    /// the card hosted alone.
    static func buildButtons(building: Bool) -> some View {
        HStack(spacing: Metrics.controlGap) {
            BuildButton(title: "Build & Install", state: building ? .running(stage: "Adding tweaks") : .idle) {}
            if building {
                Button("Stop") {}.controlSize(.small)
            }
            Button {} label: { Symbols.buildOptions.image(size: 10) }
                .controlSize(.small)
                .accessibilityLabel("Build options")
        }
    }

    /// What a build of `example` prints: its start, then its end once the
    /// test makes a file `go` beside the stand-in CLI (`releaseBuild`), 15 s
    /// at most.
    static func heldBuild() -> String {
        let start = #"{"type":"build-start","app":"example","bundle_id":"com.example.app","delivery":"livecontainer"}"#
        let end = #"{"type":"build-end","app":"example","ok":true,"error":null,"elapsed_seconds":1.0}"#
        let wait = #"n=0; while [ ! -e "$(dirname "$0")/go" ] && [ $n -lt 300 ]; do sleep 0.05; n=$((n + 1)); done"#
        return AppDetailLayoutTests.printing([start]) + "; " + wait + "; " + AppDetailLayoutTests.printing([end])
    }

    /// Lets the page's `heldBuild()` end.
    static func releaseBuild(_ page: Page) {
        let go = page.cli.log.deletingLastPathComponent().appending(path: "go")
        FileManager.default.createFile(atPath: go.path, contents: nil)
    }

    /// `later` where `earlier` was, to half a point on each edge.
    func assertSameFrame(_ later: CGRect, _ earlier: CGRect, _ what: String,
                         file: StaticString = #filePath, line: UInt = #line) {
        for (a, b, part) in [(later.minX, earlier.minX, "x"), (later.minY, earlier.minY, "y"),
                             (later.width, earlier.width, "width"), (later.height, earlier.height, "height")] {
            XCTAssertEqual(a, b, accuracy: 0.5, "\(what) (\(part)): \(earlier), then \(later)", file: file, line: line)
        }
    }

    /// `frame`'s edges in `window`, in points from its top left, for a
    /// test's printout.
    static func inWindow(_ frame: CGRect?, _ window: NSWindow) -> String {
        guard let frame else { return "none" }
        let top = (NSScreen.screens.first?.frame.height ?? 0) - window.frame.maxY
        func pt(_ v: CGFloat) -> String { String(format: "%.1f", v) }
        return "x\(pt(frame.minX - window.frame.minX))–\(pt(frame.maxX - window.frame.minX)) "
            + "y\(pt(frame.minY - top))–\(pt(frame.maxY - top))"
    }

    /// Open Build options (⌄): its popover is the window's child in the
    /// accessibility tree, so its buttons are read with the page's.
    func openBuildOptions(_ page: Page) async throws {
        try clickButton(named: "Build options", in: page.hosted.window)
        let deadline = Date().addingTimeInterval(5)
        var popover: NSWindow?
        while popover == nil, Date() < deadline {
            popover = NSApp.windows.first {
                $0 !== page.hosted.window && $0.isVisible && $0.className.contains("Popover")
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNotNil(popover, "Build options never opened")
        settle(page.hosted, seconds: 0.5)
    }

    // MARK: Probes: where each slot sat

    /// A stand-in for one slot of a layout under test: a bar of `height`,
    /// as wide as it's given, that reports its frame by `name`.
    static func probe(_ name: String, height: CGFloat = 24) -> some View {
        Color.gray.frame(height: height).frame(maxWidth: .infinity).probed(name)
    }

    /// Where each probe in `view` sat, by name, with `view` laid out at
    /// `width`, in `view`'s own coordinates. Through `NSHostingView`'s
    /// layout: no accessibility tree.
    func frames<V: View>(of view: V, width: CGFloat) -> [String: CGRect] {
        let log = ProbeLog()
        let laid = laidOutForMeasurement(ProbeHost(log: log, content: view.frame(width: width)),
                                         width: width, height: 1600)
        let deadline = Date().addingTimeInterval(0.2)
        while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        laid.root.layoutSubtreeIfNeeded()
        _ = laid.window
        return log.frames
    }

    // MARK: The header's Edit App…

    /// The share of `view`'s pixels, rendered alone in a key window, that are
    /// strongly colored: an accent fill or a default button's, where a plain
    /// bordered button draws gray.
    func coloredShare<V: View>(_ view: V) throws -> Double {
        let box = hosted(view.padding(8), width: 220)
        settle(box, seconds: 0.2)
        let content = try XCTUnwrap(box.window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        var colored = 0
        for x in 0..<picture.pixelsWide {
            for y in 0..<picture.pixelsHigh {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.saturationComponent > 0.45, color.brightnessComponent > 0.3 { colored += 1 }
            }
        }
        return Double(colored) / Double(picture.pixelsWide * picture.pixelsHigh)
    }

    /// The share of strongly colored pixels (an accent fill's) inside
    /// `node`'s frame, as `window` draws it.
    static func coloredShare(of node: AccessibilityTree.Node, in window: NSWindow) throws -> Double {
        let content = try XCTUnwrap(window.contentView)
        let onScreen = try XCTUnwrap(AccessibilityTree.frame(of: node), "\(node.name) has no frame")
        // The tree's frame is top-left based on the primary screen; AppKit's
        // is bottom-left based.
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let bottomLeft = NSRect(x: onScreen.minX, y: screenHeight - onScreen.maxY,
                                width: onScreen.width, height: onScreen.height)
        let inWindow = window.convertFromScreen(bottomLeft)
        let rect = content.convert(inWindow, from: nil).insetBy(dx: 1, dy: 1)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: rect))
        content.cacheDisplay(in: rect, to: picture)
        var colored = 0
        for x in 0..<picture.pixelsWide {
            for y in 0..<picture.pixelsHigh {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.saturationComponent > 0.45, color.brightnessComponent > 0.3 { colored += 1 }
            }
        }
        return Double(colored) / Double(max(1, picture.pixelsWide * picture.pixelsHigh))
    }

    /// The color drawn at the middle of the status line's dot, which sits
    /// 10 pt before the line's words, 8 pt wide and level with them
    /// (`AppStatusRow`): `line` is the line's words.
    static func statusDot(before line: AccessibilityTree.Node, in window: NSWindow) throws -> NSColor {
        let content = try XCTUnwrap(window.contentView)
        let words = try XCTUnwrap(AccessibilityTree.frame(of: line), "the status line has no frame")
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let middle = NSPoint(x: words.minX - 10 - 4, y: screenHeight - words.midY)
        let onScreen = NSRect(x: middle.x - 1, y: middle.y - 1, width: 2, height: 2)
        let rect = content.convert(window.convertFromScreen(onScreen), from: nil)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: rect))
        content.cacheDisplay(in: rect, to: picture)
        return try XCTUnwrap(picture.colorAt(x: picture.pixelsWide / 2, y: picture.pixelsHigh / 2)?
            .usingColorSpace(.sRGB), "no pixel at the dot")
    }

    /// `color` as AppKit draws it, in sRGB: a square of it hosted alone, as
    /// `DeviceAppsSectionCopyTests` reads `Palette.hover`, since a drawn
    /// color isn't the palette's numbers.
    static func drawn(_ color: Color) throws -> NSColor {
        let box = hosted(color.frame(width: 40, height: 40), width: 40)
        settle(box, seconds: 0.1)
        defer { takeDown(box) }
        let content = try XCTUnwrap(box.window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        return try XCTUnwrap(picture.colorAt(x: 20, y: 20)?.usingColorSpace(.sRGB), "no pixel")
    }

    /// Whether two drawn colors are the same, give or take rounding.
    static func same(_ a: NSColor, _ b: NSColor) -> Bool {
        abs(a.redComponent - b.redComponent) < 0.04 && abs(a.greenComponent - b.greenComponent) < 0.04
            && abs(a.blueComponent - b.blueComponent) < 0.04
    }

    /// The height of the one button in `view`, hosted alone, off the
    /// accessibility tree.
    func buttonHeight<V: View>(_ view: V, named name: String) throws -> CGFloat {
        let box = hosted(view, width: 220)
        settle(box, seconds: 0.2)
        let node = try AccessibilityTree.nodes(in: box.window).first { $0.role == kAXButtonRole && $0.name == name }
        return try frame(node, "\(name) alone").height
    }

    /// The header's Edit App…: named for the sheet, once, at the header's
    /// right end, and as tall as a regular bordered button. Edit… is gone.
    func test_the_header_offers_edit_app_at_its_right_end() async throws {
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone()))
        let names = try buttonNames(page)
        XCTAssertEqual(names.filter { $0 == "Edit App…" }.count, 1, "\(names)")
        XCTAssertFalse(names.contains("Edit…"), "\(names)")
        let edit = try frame(try button(page, "Edit App…"), "Edit App…")
        let window = page.hosted.window.frame
        XCTAssertEqual(edit.maxX, window.maxX - Metrics.paneGutter, accuracy: 2, "at the header's right end: \(edit)")
        let regular = try buttonHeight(Button("Edit App…") {}.buttonStyle(.bordered), named: "Edit App…")
        let small = try buttonHeight(Button("Edit App…") {}.buttonStyle(.bordered).controlSize(.small),
                                     named: "Edit App…")
        XCTAssertGreaterThan(regular, small + 1, "premise: a small button is shorter: \(regular) vs \(small)")
        XCTAssertEqual(edit.height, regular, accuracy: 1, "a regular button's height, not a small one's: \(edit)")
    }

    /// Edit App… is a regular-size bordered button, with the pencil: as tall
    /// as one, and taller than a small one. Plain, too: it draws no accent
    /// fill, where a prominent button draws the accent. No tree read.
    func test_edit_app_is_a_regular_plain_button() throws {
        XCTAssertEqual(EditAppButton.label, "Edit App…")
        XCTAssertEqual(Symbols.edit.name, "pencil")
        func height<V: View>(_ view: V) -> CGFloat { NSHostingView(rootView: view).fittingSize.height }
        let bordered = Button {} label: { Symbols.edit.label(EditAppButton.label) }
            .buttonStyle(.bordered).labelStyle(.titleAndIcon)
        let regular = height(bordered)
        let small = height(bordered.controlSize(.small))
        XCTAssertGreaterThan(regular, small + 1, "premise: a small button is shorter: \(regular) vs \(small)")
        XCTAssertEqual(height(EditAppButton {}), regular, accuracy: 0.5, "a regular button's height")
        XCTAssertTrue(type(of: EditAppButton.style) == BorderedButtonStyle.self, "bordered, not prominent")

        let plain = try coloredShare(EditAppButton {})
        let prominent = try coloredShare(Button {} label: { Symbols.edit.label(EditAppButton.label) }
            .buttonStyle(.borderedProminent))
        guard prominent > 0.1 else {
            throw XCTSkip("this run draws a prominent button without the accent (\(prominent) colored): "
                          + "the test host isn't the active app, so a fill can't be seen")
        }
        XCTAssertLessThan(plain, 0.02, "Edit App… draws no accent fill: \(plain) colored, a prominent one \(prominent)")
    }

    /// Return doesn't press Edit App…: it isn't the default action. No tree
    /// read.
    func test_return_does_not_open_edit_app() async throws {
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone()),
                                  readsTree: false)
        let window = page.hosted.window
        let enter = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        _ = window.performKeyEquivalent(with: enter)
        settle(page.hosted, seconds: 0.5)
        XCTAssertNil(window.attachedSheet, "Return opened the Edit App sheet: Edit App… is the default action")
    }

    /// At the narrowest width, a long bundle ID is what gives: cut short in
    /// the middle, while Edit App… keeps the width it has in a wide window.
    func test_at_the_narrowest_width_the_bundle_id_gives_way_and_edit_app_stays_whole() async throws {
        let bundleId = "com.example." + String(repeating: "deeply.nested.component.", count: 5) + "app"
        func header(width: CGFloat) async throws -> (edit: CGRect, id: CGRect) {
            let page = try await page(Fixture(app: Self.appLine(bundleId: bundleId),
                                              cached: AppDetailLayoutTests.cachedLine()),
                                      size: NSSize(width: width, height: Metrics.windowMinHeight), split: true)
            let nodes = try AccessibilityTree.nodes(in: page.hosted.window)
            let edit = try frame(nodes.first { $0.role == kAXButtonRole && $0.name == "Edit App…" }, "Edit App… at \(width)")
            let id = try frame(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == bundleId },
                               "the bundle ID at \(width)")
            return (edit, id)
        }
        let wide = try await header(width: 1600)
        let narrow = try await header(width: Metrics.windowMinWidth)
        XCTAssertEqual(narrow.edit.width, wide.edit.width, accuracy: 0.5,
                       "Edit App… whole at the narrowest width: \(narrow.edit), at 1600 \(wide.edit)")
        let full = NSHostingView(rootView: Text(bundleId).font(AppFont.mono).fixedSize()).fittingSize.width
        XCTAssertLessThan(narrow.id.width, full - 20, "the bundle ID cut short: \(narrow.id), whole \(full)")
        XCTAssertLessThanOrEqual(narrow.id.maxX, narrow.edit.minX, "beside Edit App…, not under it: \(narrow)")
    }

    /// The page for `example`, with a request for its Edit App sheet (the
    /// sidebar's Edit App…) made once the page is up: the sheet over the
    /// window, once it's there. Before it, a request for another app opens
    /// nothing and stays.
    func requestEditApp(readsTree: Bool) async throws -> (Page, NSWindow) {
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone()),
                                  readsTree: readsTree)
        let window = page.hosted.window
        page.config.editAppRequest = "other"
        settle(page.hosted, seconds: 0.5)
        XCTAssertNil(window.attachedSheet, "another app's request opened this page's sheet")
        XCTAssertEqual(page.config.editAppRequest, "other", "another app's request was taken")
        page.config.editAppRequest = "example"
        let deadline = Date().addingTimeInterval(5)
        while window.attachedSheet == nil, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        let sheet = try XCTUnwrap(window.attachedSheet, "no sheet for this app's request")
        settle(page.hosted, seconds: 0.3)
        return (page, sheet)
    }

    /// A request for an app's Edit App sheet opens it on that app's page,
    /// once, and a request for another app doesn't. No tree read.
    func test_the_page_opens_edit_app_for_a_request_naming_its_app() async throws {
        let (page, sheet) = try await requestEditApp(readsTree: false)
        defer { page.hosted.window.endSheet(sheet) }
        XCTAssertNil(page.config.editAppRequest, "the request was used up")
    }

    /// The sheet a request opens is this app's Edit App sheet.
    func test_the_sheet_a_request_opens_is_the_apps_edit_app() async throws {
        let (page, sheet) = try await requestEditApp(readsTree: true)
        defer { page.hosted.window.endSheet(sheet) }
        let shown = try texts(page)
        XCTAssertTrue(shown.contains("Edit Example+"), "the Edit App sheet for this app: \(shown)")
    }

    /// `ContentView` on Builds, with `example` and `other`: Other's row's
    /// menu in the sidebar, its titles, and the sheet its Edit App… opens,
    /// or nil when none opened within 10 s.
    func sidebarEditApp(readsTree: Bool) async throws
        -> (window: NSWindow, sheet: NSWindow?, store: ConfigStore, other: AppRecord, titles: [String]) {
        if readsTree { try AccessibilityTree.requireServed() }
        let p = AppDetailLayoutTests.printing
        let apps: [String?] = [Self.appLine(),
                               Self.appLine(name: "other", displayName: "Other", bundleId: "com.example.other")]
        let cli = try ScriptCLI("""
            case " $* " in
              *" --list "*) \(p(apps)); exit 0 ;;
              *" --devices "*) \(p([Self.noDevices])); exit 0 ;;
            esac
            exit 0
            """, test: self)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        store.postNote = { _ in }
        let window = Self.window(ContentView(store: store, selection: .section(.builds), adminShell: NoAdminShell()))
        var deadline = Date().addingTimeInterval(10)
        while store.apps.count < 2, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(store.apps.count, 2, "premise: both apps listed")
        try await Task.sleep(nanoseconds: 800_000_000)
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertNil(window.attachedSheet, "premise: nothing over the window before Edit App…")

        // Other's row: the one whose menu removes Other.
        let other = try XCTUnwrap(store.apps.first { $0.name == "other" })
        let table = try XCTUnwrap(backingTableView(in: window.contentView), "no sidebar list")
        var found: NSMenu?
        for row in 0..<table.numberOfRows {
            guard let menu = Self.contextMenu(row: row, of: table, in: window) else { continue }
            if menu.items.contains(where: { $0.title == SidebarView.removeTitle(for: other) }) {
                found = menu
                break
            }
        }
        let menu = try XCTUnwrap(found, "no row's menu removes Other, in \(table.numberOfRows) rows")
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == EditAppButton.label }, "no Edit App…: \(titles)")
        menu.performActionForItem(at: index)
        deadline = Date().addingTimeInterval(10)
        while window.attachedSheet == nil, Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
        try await Task.sleep(nanoseconds: 300_000_000)
        return (window, window.attachedSheet, store, other, titles)
    }

    /// An app row's menu in the sidebar has Edit App… above Remove…, and
    /// Edit App… opens a sheet from another page, on that app's page, which
    /// uses the request up. No tree read.
    func test_the_sidebar_rows_menu_has_edit_app_above_remove_and_opens_a_sheet() async throws {
        let (window, sheet, store, other, titles) = try await sidebarEditApp(readsTree: false)
        defer { sheet.map { window.endSheet($0) } }
        XCTAssertEqual(Array(titles.prefix(2)), [EditAppButton.label, SidebarView.removeTitle(for: other)],
                       "Edit App… above Remove…: \(titles)")
        XCTAssertNotNil(sheet, "Edit App… opened no sheet")
        XCTAssertNil(store.editAppRequest, "Other's page used the request up")
    }

    /// The sheet the sidebar's Edit App… opens is that row's app's.
    func test_the_sidebars_edit_app_opens_that_apps_sheet() async throws {
        let (window, sheet, _, other, _) = try await sidebarEditApp(readsTree: true)
        defer { sheet.map { window.endSheet($0) } }
        XCTAssertNotNil(sheet, "Edit App… opened no sheet")
        let shown = try AccessibilityTree.texts(in: window)
        XCTAssertTrue(shown.contains(EditAppSheet.title(for: other)), "Other's Edit App sheet: \(shown)")
        XCTAssertFalse(shown.contains("Edit Example+"), "\(shown)")
    }

    /// A window like `WindowGroup`'s, made key, for `ContentView`.
    static func window<V: View>(_ view: V) -> NSWindow {
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        if #available(macOS 14, *) { controller.sceneBridgingOptions = .all }
        let size = NSSize(width: 1100, height: 700)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.animationBehavior = .none
        window.contentViewController = controller
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        HostedWindows.track(window)
        return window
    }

    /// The context menu a right click on `row` of `table` would show,
    /// filled as it is before it opens, without opening it: a menu that
    /// opens tracks the mouse until it's closed, which nothing in a test
    /// does. Nil for a row with none.
    static func contextMenu(row: Int, of table: NSTableView, in window: NSWindow) -> NSMenu? {
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ), let content = window.contentView else { return nil }
        var view = content.hitTest(point)
        while let candidate = view {
            if let menu = candidate.menu(for: event) {
                if menu.items.isEmpty { menu.delegate?.menuNeedsUpdate?(menu) }
                if !menu.items.isEmpty { return menu }
            }
            if candidate === table { break }
            view = candidate.superview
        }
        return nil
    }

    // MARK: The build card

    /// The build card holds the device line with Change, Build & Install
    /// with ⌄, the status and the link row: each once on the page, since the
    /// header holds only Edit App…. Build & Install and ⌄ sit on the device row,
    /// at its right end; Change follows the device's name; the status line
    /// is under that row, and the links under the status.
    func test_the_build_card_holds_the_device_status_button_and_links_in_order() async throws {
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone()))
        let shown = try texts(page)
        let names = try buttonNames(page)
        XCTAssertTrue(shown.contains { $0.contains("Delivers to LiveContainer on") && $0.contains("iPhone 15 Pro") },
                      "the device line: \(shown)")
        XCTAssertEqual(names.filter { $0 == "Change the device for Build & Install" }.count, 1, "\(names)")
        // The fixture has no delivery state: Status unknown.
        XCTAssertTrue(shown.contains(DeliveryKind.unknown.statusLabel), "the status: \(shown)")
        XCTAssertEqual(names.filter { $0 == "Build & Install" }.count, 1, "\(names)")
        XCTAssertEqual(names.filter { $0 == "Build options" }.count, 1, "\(names)")
        XCTAssertEqual(names.filter { $0 == "Edit App…" }.count, 1, "\(names)")
        XCTAssertTrue(names.contains(NoDeviceLine.buildLabel), "a link, with a device connected too: \(names)")
        XCTAssertTrue(names.contains(MacBuildSection.buildLabel), "a link: \(names)")

        // Where each sits on the page.
        let line = try frame(try deviceLine(page), "the device line")
        let change = try frame(try change(page), "Change")
        let build = try frame(try button(page, "Build & Install"), "Build & Install")
        let options = try frame(try button(page, "Build options"), "Build options")
        let status = try frame(try text(page, DeliveryKind.unknown.statusLabel), "the status line")
        let link = try frame(try button(page, NoDeviceLine.buildLabel), "Build without installing")
        let window = page.hosted.window.frame
        XCTAssertTrue(build.minY < line.midY && line.midY < build.maxY,
                      "Build & Install on the device row, level with the line: \(build), \(line)")
        XCTAssertGreaterThanOrEqual(options.minX, build.maxX - 0.5, "⌄ after Build & Install: \(build), \(options)")
        XCTAssertEqual(options.maxX, window.maxX - Metrics.paneGutter - Metrics.cardPadding, accuracy: 20,
                       "at the row's right end: \(options) in \(window)")
        XCTAssertLessThanOrEqual(change.minX - line.maxX, 2 * Metrics.controlGap,
                                 "Change follows the device's name: \(line), \(change)")
        XCTAssertGreaterThan(build.minX - change.maxX, 100,
                             "the buttons at the row's end, not beside Change: \(change), \(build)")
        XCTAssertGreaterThanOrEqual(status.minY, max(build.maxY, line.maxY) - 0.5,
                                    "the status line under the row: \(status), \(build)")
        XCTAssertGreaterThanOrEqual(link.minY, status.maxY - 0.5, "the links under the status: \(link), \(status)")
        print("AppPageLayoutBTests: Build & Install and ⌄ take \(Int(options.maxX - build.minX)) pt; "
              + "the line \(Int(change.maxX - line.minX + 20)) pt with its glyph")

        // The order, from the card's own layout: the device row (its line,
        // then the buttons at its right end), then each slot below the last.
        let card = BuildCard {
            Self.probe("device")
        } build: {
            Color.gray.frame(width: 160, height: 28).probed("build")
        } status: {
            Self.probe("status", height: 20)
        } options: {
            Self.probe("options", height: 18)
        } links: {
            Self.probe("links")
        }
        let f = frames(of: card, width: 600)
        let device = try XCTUnwrap(f["device"], "\(f)")
        let buttons = try XCTUnwrap(f["build"], "\(f)")
        XCTAssertEqual(buttons.maxX, 600 - Metrics.cardPadding, accuracy: 0.5, "the buttons at the row's right end: \(f)")
        XCTAssertGreaterThanOrEqual(buttons.minX, device.maxX + DeviceRowLayout.gap - 0.5, "after the line: \(f)")
        XCTAssertLessThan(buttons.minY, device.maxY, "on the line's row: \(f)")
        XCTAssertGreaterThanOrEqual(device.minY, Metrics.cardPadding - 0.5, "inside the card: \(f)")
        let order = ["status", "options", "links"]
        let found = order.compactMap { f[$0] }
        XCTAssertEqual(found.count, 3, "every slot laid out: \(f)")
        XCTAssertGreaterThanOrEqual(found.first?.minY ?? 0, max(device.maxY, buttons.maxY) - 0.5,
                                    "the status under the device row: \(f)")
        for (upper, lower) in zip(found, found.dropFirst()) {
            XCTAssertLessThanOrEqual(upper.maxY, lower.minY + 0.5, "\(order) top to bottom: \(f)")
        }
    }

    /// The device row's break: the buttons stay beside the line while the
    /// line on one line, the gap and the buttons fit; otherwise they go
    /// under it, at its left, and the line has the row.
    func test_the_device_rows_buttons_go_under_a_line_that_cant_sit_beside_them() throws {
        XCTAssertTrue(DeviceRowLayout.sideBySide(line: 300, buttons: 180, width: 576))
        XCTAssertTrue(DeviceRowLayout.sideBySide(line: 576 - 180 - DeviceRowLayout.gap, buttons: 180, width: 576))
        XCTAssertFalse(DeviceRowLayout.sideBySide(line: 576 - 180 - DeviceRowLayout.gap + 1, buttons: 180, width: 576))

        let card = BuildCard {
            Text(Self.longName).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).probed("device")
        } build: {
            Color.gray.frame(width: 160, height: 28).probed("build")
        } status: {
            Self.probe("status", height: 20)
        } options: {
            EmptyView()
        } links: {
            Self.probe("links")
        }
        let f = frames(of: card, width: 600)
        let device = try XCTUnwrap(f["device"], "\(f)")
        let buttons = try XCTUnwrap(f["build"], "\(f)")
        let status = try XCTUnwrap(f["status"], "\(f)")
        XCTAssertEqual(device.width, 600 - 2 * Metrics.cardPadding, accuracy: 0.5, "the line has the row: \(f)")
        XCTAssertGreaterThanOrEqual(buttons.minY, device.maxY + DeviceRowLayout.wrapGap - 0.5, "under the line: \(f)")
        XCTAssertEqual(buttons.minX, Metrics.cardPadding, accuracy: 0.5, "at its left: \(f)")
        XCTAssertGreaterThanOrEqual(status.minY, buttons.maxY - 0.5, "the status under the buttons: \(f)")
    }

    /// A device line `width` wide on one line, 20 pt tall, and two lines,
    /// 40 pt, in any less: the device line's text, with no font's rounding
    /// to say where it wraps.
    private struct WrapsBelow: Layout {
        let width: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let offered = proposal.width ?? width
            return CGSize(width: min(offered, width), height: offered < width ? 40 : 20)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {}
    }

    /// The break keeps the buttons beside a line up to half a point short
    /// of its one-line width (`sideBySide`). In that half point the line
    /// still gets its one-line width, so it stays on one line beside them
    /// rather than wrap there. No tree read.
    func test_a_line_within_half_a_point_of_fitting_stays_on_one_line_beside_the_buttons() throws {
        let line: CGFloat = 300
        // The row: the line, the gap and 160 pt of buttons, a quarter point
        // short; the card's padding around it.
        let row = line + DeviceRowLayout.gap + 160 - 0.25
        XCTAssertTrue(DeviceRowLayout.sideBySide(line: line, buttons: 160, width: row),
                      "premise: the buttons stay beside the line, a quarter point short")
        let card = BuildCard {
            WrapsBelow(width: line) { EmptyView() }.probed("device")
        } build: {
            Color.gray.frame(width: 160, height: 28).probed("build")
        } status: {
            Self.probe("status", height: 20)
        } options: {
            EmptyView()
        } links: {
            Self.probe("links")
        }
        let f = frames(of: card, width: row + 2 * Metrics.cardPadding)
        let device = try XCTUnwrap(f["device"], "\(f)")
        let buttons = try XCTUnwrap(f["build"], "\(f)")
        XCTAssertEqual(device.height, 20, accuracy: 0.5, "the line on one line, not wrapped beside the buttons: \(f)")
        XCTAssertEqual(device.width, line, accuracy: 0.01, "its whole one-line width: \(f)")
        XCTAssertLessThan(buttons.minY, device.maxY, "the buttons beside it, on its row: \(f)")
    }

    /// The room the device row keeps for Stop (`deviceRowReserve()`) counts
    /// in the break and isn't left as a gap: buttons that would fit beside
    /// the line only without it go under the line, at its left; with room
    /// for both, they sit at the row's right end, with nothing after them.
    /// No tree read.
    func test_the_device_row_counts_the_room_it_keeps_for_stop() throws {
        func laid(line: CGFloat) throws -> (device: CGRect, buttons: CGRect) {
            let card = BuildCard {
                Color.gray.frame(width: line, height: 20).probed("device")
            } build: {
                Color.gray.frame(width: 160, height: 28).probed("build")
                Color.gray.frame(width: 60, height: 28).deviceRowReserve()
            } status: {
                Self.probe("status", height: 20)
            } options: {
                EmptyView()
            } links: {
                Self.probe("links")
            }
            let f = frames(of: card, width: 600)
            return (try XCTUnwrap(f["device"], "\(f)"), try XCTUnwrap(f["build"], "\(f)"))
        }
        // 576 inside the card: a 360 line, the gap and 160 fit; with Stop's
        // 60 and a gap between the buttons more, they don't.
        let under = try laid(line: 360)
        XCTAssertGreaterThanOrEqual(under.buttons.minY, under.device.maxY + DeviceRowLayout.wrapGap - 0.5,
                                    "under the line, Stop's room counted: \(under)")
        XCTAssertEqual(under.buttons.minX, Metrics.cardPadding, accuracy: 0.5, "at its left: \(under)")
        let beside = try laid(line: 300)
        XCTAssertLessThan(beside.buttons.minY, beside.device.maxY, "beside a line with room for both: \(beside)")
        XCTAssertEqual(beside.buttons.maxX, 600 - Metrics.cardPadding, accuracy: 0.5,
                       "at the row's right end, with no room left after them: \(beside)")
    }

    /// Stop shows in the room the device row keeps for it. Beside the line,
    /// the room is at the buttons' left end: Build & Install and ⌄ sit where
    /// they sat with no build, and Stop sits left of Build & Install. Under
    /// the line, Stop follows Build & Install, which stays at the line's left
    /// edge, and ⌄ makes way. With no build, the room leaves no gap between
    /// the buttons. No tree read.
    func test_stop_shows_in_the_room_the_device_row_keeps_for_it() throws {
        struct Laid {
            let build: CGRect
            let options: CGRect
            let stop: CGRect?
        }
        func laid(line: CGFloat, building: Bool) throws -> Laid {
            let card = BuildCard {
                Color.gray.frame(width: line, height: 20).probed("device")
            } build: {
                Color.gray.frame(width: 120, height: 28).probed("build")
                if building {
                    Color.gray.frame(width: 44, height: 22).probed("stop").deviceRowStop()
                } else {
                    Color.gray.frame(width: 44, height: 22).deviceRowReserve()
                }
                Color.gray.frame(width: 30, height: 22).probed("options")
            } status: {
                Self.probe("status", height: 20)
            } options: {
                EmptyView()
            } links: {
                Self.probe("links")
            }
            let f = frames(of: card, width: 600)
            return Laid(build: try XCTUnwrap(f["build"], "\(f)"), options: try XCTUnwrap(f["options"], "\(f)"),
                        stop: f["stop"])
        }
        let gap = DeviceRowLayout.buttonGap
        // 576 inside the card. The buttons at their widest: 120, 44 and 30,
        // and the gaps between them. A 300 line fits beside them; 400 doesn't.
        let idle = try laid(line: 300, building: false)
        let building = try laid(line: 300, building: true)
        XCTAssertEqual(idle.options.maxX, 600 - Metrics.cardPadding, accuracy: 0.5,
                       "beside: ⌄ at the row's right end: \(idle)")
        XCTAssertEqual(idle.options.minX - idle.build.maxX, gap, accuracy: 0.5,
                       "beside: ⌄ right after Build & Install: \(idle)")
        let stop = try XCTUnwrap(building.stop, "beside: Stop on the row: \(building)")
        assertSameFrame(building.build, idle.build, "beside: Build & Install moved when Stop showed")
        assertSameFrame(building.options, idle.options, "beside: ⌄ moved when Stop showed")
        XCTAssertEqual(building.build.minX - stop.maxX, gap, accuracy: 0.5,
                       "beside: Stop left of Build & Install: \(stop), \(building)")
        XCTAssertEqual(stop.midY, building.build.midY, accuracy: 0.5, "beside: on the buttons' row: \(stop), \(building)")

        let underIdle = try laid(line: 400, building: false)
        let underBuilding = try laid(line: 400, building: true)
        XCTAssertEqual(underIdle.build.minX, Metrics.cardPadding, accuracy: 0.5,
                       "under: at the line's left edge: \(underIdle)")
        XCTAssertEqual(underIdle.options.minX - underIdle.build.maxX, gap, accuracy: 0.5,
                       "under: no room left for Stop with no build: \(underIdle)")
        let after = try XCTUnwrap(underBuilding.stop, "under: Stop on the row: \(underBuilding)")
        assertSameFrame(underBuilding.build, underIdle.build, "under: Build & Install moved when Stop showed")
        XCTAssertEqual(after.minX - underBuilding.build.maxX, gap, accuracy: 0.5,
                       "under: Stop right after Build & Install: \(after), \(underBuilding)")
        XCTAssertEqual(underBuilding.options.minX - after.maxX, gap, accuracy: 0.5,
                       "under: ⌄ after Stop: \(after), \(underBuilding)")
        XCTAssertEqual(after.midY, underBuilding.build.midY, accuracy: 0.5,
                       "under: on the buttons' row: \(after), \(underBuilding)")
    }

    /// The status line has no card of its own: alone, it's as tall as its
    /// line and drawn on whatever is under it, with no fill or border, even
    /// past its words. No tree read.
    func test_the_status_line_has_no_card_of_its_own() throws {
        let row = AppStatusRow(moment: .idle(.current, deliveredAt: Date().addingTimeInterval(-3 * 86_400)),
                               profile: "manual")
        let marker = Color(nsColor: NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
        /// `view` drawn as AppKit draws it, and its points' scale.
        func drawn<V: View>(_ view: V, width: CGFloat) throws -> (NSBitmapImageRep, CGSize) {
            let box = hosted(view, width: width)
            settle(box, seconds: 0.2)
            let content = try XCTUnwrap(box.window.contentView)
            let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: picture)
            return (picture, content.bounds.size)
        }
        func color(_ picture: NSBitmapImageRep, _ size: CGSize, at point: CGPoint) throws -> NSColor {
            let scale = CGFloat(picture.pixelsWide) / size.width
            return try XCTUnwrap(picture.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?
                .usingColorSpace(.sRGB), "no pixel at \(point)")
        }
        let (picture, size) = try drawn(row.background(marker), width: 400)
        XCTAssertLessThan(size.height, 24, "as tall as its line, with no card's padding: \(size)")
        // The marker alone, drawn the same way: what the row's empty part
        // is when nothing of the row's own is drawn there.
        let (plain, plainSize) = try drawn(marker.frame(height: size.height), width: 400)
        // Past the profile, at the row's top, middle and bottom: where a
        // card would draw its fill and its border.
        for y in [1, size.height / 2, size.height - 1] {
            let point = CGPoint(x: size.width - 20, y: y)
            let got = try color(picture, size, at: point)
            let want = try color(plain, plainSize, at: point)
            for (a, b, part) in [(got.redComponent, want.redComponent, "red"),
                                 (got.greenComponent, want.greenComponent, "green"),
                                 (got.blueComponent, want.blueComponent, "blue")] {
                XCTAssertEqual(a, b, accuracy: 0.02, "\(part) at \(point): \(got), the marker alone \(want)")
            }
        }
    }

    /// On the page, a Sideload app's profile sits beside the status line, on
    /// its row.
    func test_a_sideload_apps_profile_sits_beside_the_status_line() async throws {
        let page = try await page(Fixture(app: Self.appLine(delivery: "sideload"),
                                          cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone()))
        let profile = try frame(try text(page, AppStatusRow.profileLabel("manual")), "the profile")
        let status = try frame(try text(page, DeliveryKind.unknown.statusLabel), "the status line")
        XCTAssertEqual(profile.midY, status.midY, accuracy: 3, "on the status line's row: \(status), \(profile)")
        XCTAssertGreaterThan(profile.minX, status.maxX, "after the status: \(status), \(profile)")
    }

    /// While this app builds, Stop sits beside Build & Install on the device
    /// row. Beside the line, it's left of Build & Install, in the room the
    /// row keeps for it, and ⌄ follows Build & Install.
    func test_stop_sits_beside_build_and_install_on_the_device_row_while_this_app_builds() async throws {
        let page = try await page(Fixture(
            cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(), build: Self.heldBuild()
        ))
        func release() { Self.releaseBuild(page) }
        addTeardownBlock { release() }
        let before = try button(page, "Stop")
        XCTAssertNil(before, "premise: no Stop before a build")
        try clickButton(named: "Build & Install", in: page.hosted.window)
        XCTAssertEqual(page.config.buildingApp, "example", "premise: the click started a build")
        settle(page.hosted, seconds: 0.6)

        let line = try frame(try deviceLine(page), "the device line")
        let build = try frame(try button(page, "Build & Install"), "Build & Install")
        let stop = try frame(try button(page, "Stop"), "Stop")
        let options = try frame(try button(page, "Build options"), "Build options")
        XCTAssertTrue(build.minY < line.midY && line.midY < build.maxY,
                      "Build & Install still on the device row, beside the line: \(build), \(line)")
        XCTAssertLessThanOrEqual(stop.maxX, build.minX + 0.5, "Stop left of Build & Install: \(stop), \(build)")
        XCTAssertLessThanOrEqual(build.minX - stop.maxX, Metrics.controlGap + 1, "beside it: \(stop), \(build)")
        XCTAssertGreaterThanOrEqual(options.minX, build.maxX - 0.5, "⌄ after Build & Install: \(build), \(options)")
        XCTAssertEqual(stop.midY, build.midY, accuracy: 3, "on Build & Install's row: \(build), \(stop)")

        release()
        let deadline = Date().addingTimeInterval(10)
        while page.config.buildingApp != nil, Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertNil(page.config.buildingApp, "the build ended")
    }

    /// The device row holds still when a build starts and when it ends, and
    /// Stop shows in the room it keeps. The row decides beside or under with
    /// Stop's width counted, shown or not. Beside the line, Stop sits left of
    /// Build & Install, in that room, and Build & Install and ⌄ keep their
    /// frames while this app builds and after. Under it, Stop sits right
    /// after Build & Install, which keeps its frame, and ⌄ makes way while
    /// it builds. In the narrowest window with a short device line and the
    /// usual one (beside) and a long one (under), and in the wiki's
    /// 1200 pt window with the usual one (beside). With no build, ⌄ follows
    /// Build & Install with no room left between them for Stop.
    func test_the_device_row_holds_still_when_a_build_starts_and_ends() async throws {
        struct Case {
            let name: String
            let width: CGFloat
            /// Beside the line with no build.
            let beside: Bool
        }
        /// Where the row's parts sit, and whether Build & Install sits
        /// beside the device line, level with it. `stop` is nil while Stop
        /// doesn't show.
        struct Row {
            let beside: Bool
            let build: CGRect
            let options: CGRect
            let stop: CGRect?
        }
        let narrowest = Metrics.windowMinWidth
        let cases = [
            Case(name: "iPad mini", width: narrowest, beside: true),
            Case(name: "iPhone 15 Pro", width: narrowest, beside: true),
            Case(name: Self.longName, width: narrowest, beside: false),
            Case(name: "iPhone 15 Pro", width: 1200, beside: true),
        ]
        for c in cases {
            let what = "\(c.name.prefix(20)) at \(Int(c.width)) wide"
            let page = try await page(Fixture(
                cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(name: c.name), build: Self.heldBuild()
            ), size: NSSize(width: c.width, height: 1000), split: true)
            func release() { Self.releaseBuild(page) }
            addTeardownBlock { release() }
            func row() throws -> Row {
                let line = try frame(try deviceLine(page, naming: c.name), "the device line, \(what)")
                let build = try frame(try button(page, "Build & Install"), "Build & Install, \(what)")
                let options = try frame(try button(page, "Build options"), "Build options, \(what)")
                let stop = try button(page, "Stop").map { try frame($0, "Stop, \(what)") }
                let beside = build.minY < line.midY && line.midY < build.maxY
                if !beside {
                    XCTAssertGreaterThanOrEqual(build.minY, line.maxY - 0.5, "\(what): neither beside nor under: \(line), \(build)")
                }
                return Row(beside: beside, build: build, options: options, stop: stop)
            }
            func arrangement(_ beside: Bool) -> String { beside ? "beside the line" : "under it" }

            let idle = try row()
            XCTAssertNil(idle.stop, "premise: no Stop before a build, \(what)")
            XCTAssertEqual(idle.beside, c.beside, "\(what): \(arrangement(idle.beside)) with no build")
            XCTAssertLessThanOrEqual(idle.options.minX - idle.build.maxX, Metrics.controlGap + 1,
                                     "\(what): ⌄ right after Build & Install with no build: \(idle.build), \(idle.options)")

            try clickButton(named: "Build & Install", in: page.hosted.window)
            XCTAssertEqual(page.config.buildingApp, "example", "premise: the click started a build, \(what)")
            settle(page.hosted, seconds: 0.6)
            let building = try row()
            let stop = try XCTUnwrap(building.stop, "premise: Stop shows while it builds, \(what)")
            XCTAssertEqual(building.beside, idle.beside,
                           "\(what): \(arrangement(idle.beside)) with no build, \(arrangement(building.beside)) while it builds")
            assertSameFrame(building.build, idle.build, "\(what): Build & Install moved when the build started")
            XCTAssertEqual(stop.midY, building.build.midY, accuracy: 3,
                           "\(what): Stop on Build & Install's row: \(stop), \(building.build)")
            if idle.beside {
                assertSameFrame(building.options, idle.options, "\(what): ⌄ moved when the build started")
                XCTAssertLessThanOrEqual(stop.maxX, building.build.minX + 0.5,
                                         "\(what): Stop left of Build & Install, in its room: \(stop), \(building.build)")
                XCTAssertLessThanOrEqual(building.build.minX - stop.maxX, Metrics.controlGap + 1,
                                         "\(what): Stop beside Build & Install: \(stop), \(building.build)")
            } else {
                XCTAssertGreaterThanOrEqual(stop.minX, building.build.maxX - 0.5,
                                            "\(what): Stop after Build & Install, under the line: \(building.build), \(stop)")
                XCTAssertLessThanOrEqual(stop.minX - building.build.maxX, Metrics.controlGap + 1,
                                         "\(what): Stop beside Build & Install: \(building.build), \(stop)")
                XCTAssertLessThanOrEqual(stop.maxX, building.options.minX + 0.5,
                                         "\(what): Stop before ⌄: \(stop), \(building.options)")
            }

            release()
            let deadline = Date().addingTimeInterval(10)
            while page.config.buildingApp != nil, Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
            XCTAssertNil(page.config.buildingApp, "the build ended, \(what)")
            settle(page.hosted, seconds: 0.6)
            let after = try row()
            XCTAssertNil(after.stop, "no Stop once the build ended, \(what)")
            XCTAssertEqual(after.beside, idle.beside,
                           "\(what): \(arrangement(idle.beside)) before the build, \(arrangement(after.beside)) after it")
            assertSameFrame(after.build, idle.build, "\(what): Build & Install moved when the build ended")
            assertSameFrame(after.options, idle.options, "\(what): ⌄ moved when the build ended")

            let window = page.hosted.window
            print("AppPageLayoutBTests: the device row, \(what), \(arrangement(idle.beside)): "
                  + "idle Build & Install \(Self.inWindow(idle.build, window)), ⌄ \(Self.inWindow(idle.options, window)); "
                  + "building Stop \(Self.inWindow(building.stop, window)), "
                  + "Build & Install \(Self.inWindow(building.build, window)), ⌄ \(Self.inWindow(building.options, window))")
        }
    }

    /// What the usual LiveContainer row has to spare in Graft's default
    /// window, its narrowest: enough that a point of rounding doesn't send
    /// the buttons under the line.
    static let narrowestRowMargin: CGFloat = 4

    /// In Graft's default window, 900 × 612 and also its narrowest, the usual
    /// LiveContainer line, "Delivers to LiveContainer on iPhone 15 Pro" with
    /// Change, sits beside Build & Install's buttons with Stop's room
    /// counted, with no build and while this app builds, with at least
    /// `narrowestRowMargin` to spare, and the window keeps its size. A longer
    /// name still goes under the line
    /// (`test_the_device_row_holds_still_when_a_build_starts_and_ends`).
    func test_the_livecontainer_row_fits_beside_its_buttons_in_the_default_window() async throws {
        let size = NSSize(width: Metrics.windowMinWidth, height: 612)
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(),
                                          build: Self.heldBuild()),
                                  size: size, split: true, fullSize: true)
        func release() { Self.releaseBuild(page) }
        addTeardownBlock { release() }
        /// Whether Build & Install sits beside the device line, level with it.
        func beside() throws -> Bool {
            let line = try frame(try deviceLine(page), "the device line")
            let build = try frame(try button(page, "Build & Install"), "Build & Install")
            return build.minY < line.midY && line.midY < build.maxY
        }
        let oneLine = NSHostingView(rootView: BuildTargetBar(
            target: .device(name: "iPhone 15 Pro", mode: "LiveContainer"), onChange: {}, inCard: true
        )).fittingSize.width
        let idle = try beside()
        XCTAssertTrue(idle, "with no build, the buttons beside the line (\(oneLine) pt on one line)")

        try clickButton(named: "Build & Install", in: page.hosted.window)
        XCTAssertEqual(page.config.buildingApp, "example", "premise: the click started a build")
        settle(page.hosted, seconds: 0.6)
        let building = try beside()
        XCTAssertTrue(building, "while it builds, the buttons beside the line")
        // Beside the line, Stop leads the buttons, in the room kept for it:
        // what's between Change and Stop past the row's gap is to spare.
        let change = try frame(try change(page), "Change")
        let stop = try frame(try button(page, "Stop"), "Stop")
        let margin = stop.minX - change.maxX - DeviceRowLayout.gap
        print("AppPageLayoutBTests: the LiveContainer row at \(Int(size.width)) wide: the line and Change "
              + "\(oneLine) pt on one line, \(margin) pt to spare")
        XCTAssertGreaterThanOrEqual(margin, Self.narrowestRowMargin - 0.5,
                                    "the room to spare: Change \(change), Stop \(stop)")
        let content = try XCTUnwrap(page.hosted.window.contentView)
        XCTAssertEqual(content.bounds.width, size.width, accuracy: 0.5, "the window widened for the device row")
        XCTAssertEqual(content.bounds.height, size.height, accuracy: 0.5, "the window grew for the device row")

        release()
        let deadline = Date().addingTimeInterval(10)
        while page.config.buildingApp != nil, Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertNil(page.config.buildingApp, "the build ended")
    }

    /// Five option pills and a long device name, in the narrowest window's
    /// card: every pill on screen inside the card, on a row of its own
    /// between the status and the links, the four short ones whole. Only
    /// the device's pill may be cut short; its tooltip names it whole.
    func test_the_option_pills_stay_visible_with_five_options_and_a_long_device_name() throws {
        try AccessibilityTree.requireServed()
        let udid = "0000XXXX-XXXXXXXXXXXXXX01"
        let short: [BuildOptions.Option] = [.dryRun, .forPlaycover, .skipInstall, .skipDecryptCheck]
        let pills = short.map { BuildOptionPills.Pill(option: $0, label: $0.defaultLabel) }
            + [BuildOptionPills.Pill(option: .device(udid: udid), label: "device: \(Self.longName)")]
        let helps = Set(pills.map { "Clear \($0.label)" })
        func pillFrames(in window: NSWindow) throws -> [String: CGRect] {
            var found: [String: CGRect] = [:]
            for node in try AccessibilityTree.nodes(in: window) where node.role == kAXButtonRole {
                guard let help = node.help, helps.contains(help) else { continue }
                found[help] = try frame(node, help)
            }
            return found
        }

        // Each short pill's own width, on a row with room for it.
        let alone = hosted(BuildOptionPills(pills: Array(pills.prefix(4)), isDisabled: false, onClear: { _ in }),
                           width: 800)
        settle(alone, seconds: 0.2)
        let whole = try pillFrames(in: alone.window)
        XCTAssertEqual(whole.count, 4, "premise: the four short pills: \(whole)")

        let width = Self.narrowestInputsWidth
        let card = BuildCard {
            BuildTargetBar(target: .thisBuild(name: Self.longName, mode: "LiveContainer", then: "iPhone 15 Pro"),
                           pick: udid, onChange: {}, inCard: true)
        } build: {
            Self.buildButtons(building: true)
        } status: {
            AppStatusRow(moment: .building(stage: "Adding tweaks"))
        } options: {
            BuildOptionPills(pills: pills, isDisabled: true, onClear: { _ in })
        } links: {
            BuildLinks(withoutInstalling: BuildLinks.Entry(isDisabled: true, help: NoDeviceLine.buildHelp, action: {}))
        }
        let box = hosted(card, width: width)
        settle(box, seconds: 0.3)
        let shown = try pillFrames(in: box.window)
        XCTAssertEqual(shown.count, 5, "every pill on screen: \(shown)")
        let left = box.window.frame.minX + Metrics.cardPadding
        let right = box.window.frame.maxX - Metrics.cardPadding
        for (help, pill) in shown {
            XCTAssertGreaterThanOrEqual(pill.minX, left - 0.5, "\(help) inside the card: \(pill)")
            XCTAssertLessThanOrEqual(pill.maxX, right + 0.5, "\(help) inside the card: \(pill)")
            XCTAssertGreaterThan(pill.width, 40, "\(help) on screen: \(pill)")
            if let own = whole[help] {
                XCTAssertGreaterThanOrEqual(pill.width, own.width - 0.5, "\(help) whole: \(pill), its own \(own)")
            }
        }
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let status = try frame(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == "Adding tweaks…" },
                               "the status line")
        let link = try frame(nodes.first { $0.role == kAXButtonRole && $0.name == NoDeviceLine.buildLabel },
                             "Build without installing")
        let build = try frame(nodes.first { $0.role == kAXButtonRole && $0.name == "Build & Install" },
                              "Build & Install")
        let rows = Set(shown.values.map { ($0.midY * 2).rounded() / 2 })
        XCTAssertEqual(rows.count, 1, "the pills on one row: \(shown)")
        for (help, pill) in shown {
            XCTAssertGreaterThanOrEqual(pill.minY, max(status.maxY, build.maxY) - 0.5,
                                        "\(help) under the status and the buttons: \(pill), \(status)")
            XCTAssertLessThanOrEqual(pill.maxY, link.minY + 0.5, "\(help) over the links: \(pill), \(link)")
        }
    }

    /// The device row with Build & Install on it, a long name wrapped over
    /// its buttons, in the narrowest window at the height the owner's is
    /// (as `BottomNoteWindowLayoutTests` measures one): the window keeps its
    /// size, and no scroll view is taller or wider than it or starts above
    /// it, so nothing pushes the sidebar or the header out of place. No tree
    /// read: `test_build_card_wraps_long_device_names_and_reasons` sees the
    /// buttons go under the line.
    func test_the_device_row_keeps_the_window_put_at_the_narrowest_width() async throws {
        let size = NSSize(width: Metrics.windowMinWidth, height: 612)
        let reason = "/Users/someone/Library/Application Support/"
            + String(repeating: "nested/", count: 30) + "payload.deb replaced"
        let page = try await page(Fixture(delivery: Self.staleDelivery(reasons: [reason]),
                                          cached: AppDetailLayoutTests.cachedLine(),
                                          devices: Self.phone(name: Self.longName)),
                                  size: size, split: true, fullSize: true, readsTree: false)
        // The line, on one line, is wider than the whole card: whatever the
        // buttons' width, they go under it.
        let oneLine = NSHostingView(rootView: BuildTargetBar(
            target: .device(name: Self.longName, mode: "LiveContainer"), onChange: {}, inCard: true
        )).fittingSize.width
        XCTAssertGreaterThan(oneLine, Self.narrowestInputsWidth, "premise: the line can't sit beside the buttons")
        let content = try XCTUnwrap(page.hosted.window.contentView)
        XCTAssertEqual(content.bounds.height, size.height, accuracy: 0.5, "the window grew to fit the device row")
        XCTAssertLessThanOrEqual(content.bounds.width, size.width + 0.5, "the window widened for the device row")
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let scrolls = all(content).compactMap { $0 as? NSScrollView }.map { $0.convert($0.bounds, to: content) }
        XCTAssertFalse(scrolls.isEmpty, "no scroll view to measure")
        for frame in scrolls {
            XCTAssertLessThanOrEqual(frame.height, content.bounds.height + 0.5, "a column taller than the window: \(frame)")
            XCTAssertGreaterThanOrEqual(frame.minY, -0.5, "a column starting outside the window: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, content.bounds.width + 0.5, "a column wider than the window: \(frame)")
        }
    }

    // MARK: Why Build & Install waits

    /// `example`, delivered and up to date at `deliveredAt`.
    static let currentDelivery = #"{"type":"delivery-state","app":"example","kind":"current","#
        + #""summary":"Up to date.","reasons":[],"pushed_at":"2026-05-13T16:20:00+00:00"}"#
    /// 2026-05-13T16:20:00Z, `currentDelivery`'s `pushed_at`.
    static let deliveredAt = Date(timeIntervalSince1970: 1_778_689_200)

    /// Build & Install's tooltip with no IPA (`AppDetailView.missingIPA`),
    /// as it was before the status line said why.
    static let missingIPAHelp = "Add a decrypted IPA first: drop one on the IPA section below, "
        + "or use Get latest from App Store."

    /// Build & Install's height on its own, filled (`BuildButton`) and
    /// bordered, as it's drawn while Get latest from App Store is filled.
    /// Hosted before the page, so the page's window is the one in front.
    func buildAndInstallHeights() throws -> (filled: CGFloat, bordered: CGFloat) {
        let filled = try buttonHeight(BuildButton(title: "Build & Install", state: .idle) {}, named: "Build & Install")
        let bordered = try buttonHeight(Button("Build & Install") {}.buttonStyle(.bordered), named: "Build & Install")
        XCTAssertGreaterThan(filled, bordered + 1, "premise: the filled one is taller: \(filled) vs \(bordered)")
        return (filled, bordered)
    }

    /// The status line says `words` in place of `status`, which is its
    /// tooltip; Build & Install waits, with its tooltip `buttonHelp` as it
    /// was, drawn filled when `filled` and bordered otherwise.
    func assertWait(_ page: Page, _ words: String, replacing status: String, buttonHelp: String,
                    filled: Bool, heights: (filled: CGFloat, bordered: CGFloat),
                    file: StaticString = #filePath, line: UInt = #line) throws {
        let said = try text(page, words)
        let replaced = try text(page, status)
        let build = try button(page, "Build & Install")
        let texts = shown(page)
        XCTAssertNotNil(said, "the status line says why: \(texts)", file: file, line: line)
        XCTAssertEqual(said?.help, status, "the status it replaces is its tooltip", file: file, line: line)
        XCTAssertNil(replaced, "the status isn't said as well: \(texts)", file: file, line: line)
        XCTAssertEqual(build?.enabled, false, "Build & Install waits", file: file, line: line)
        XCTAssertEqual(build?.help, buttonHelp, "its tooltip, whole, as it was", file: file, line: line)
        let drawn = try frame(build, "Build & Install", file: file, line: line)
        XCTAssertEqual(drawn.height, filled ? heights.filled : heights.bordered, accuracy: 1,
                       filled ? "the filled button: \(drawn)" : "bordered: \(drawn)", file: file, line: line)
    }

    /// The status line says `status` again, with no tooltip, and not
    /// `words`; Build & Install doesn't wait.
    func assertStatus(_ page: Page, _ status: String, notSaying words: String,
                      file: StaticString = #filePath, line: UInt = #line) throws {
        let said = try text(page, status)
        let gone = try text(page, words)
        let build = try button(page, "Build & Install")
        let texts = shown(page)
        XCTAssertNotNil(said, "the status again: \(texts)", file: file, line: line)
        XCTAssertNil(said?.help, "no tooltip, with nothing replaced", file: file, line: line)
        XCTAssertNil(gone, "the wait's words are gone: \(texts)", file: file, line: line)
        XCTAssertEqual(build?.enabled, true, "Build & Install doesn't wait", file: file, line: line)
    }

    /// The App Store row's buttons for getting the app.
    static let rowButtons = [AppStoreSourceRow.getLatestButton, AppStoreSourceRow.getFreeButton,
                             AppStoreSourceRow.openInStoreButton]

    /// Which of the App Store row's buttons `page` draws filled: an accent
    /// fill in the button's own frame. Read on a page drawn as the front
    /// window's (`Fixture.drawsActive`), where a prominent button shows its
    /// fill and a bordered one none, enabled or not (measured: 0.88 of a
    /// prominent button's frame colored, 0 of a bordered one's). Build &
    /// Install isn't one of these: its fill is its height
    /// (`buildAndInstallHeights`).
    func filled(_ page: Page) throws -> [String] {
        let nodes = try AccessibilityTree.nodes(in: page.hosted.window)
        var filled: [String] = []
        for name in Self.rowButtons {
            guard let node = nodes.first(where: { $0.role == kAXButtonRole && $0.name == name }) else { continue }
            if try Self.coloredShare(of: node, in: page.hosted.window) > 0.3 { filled.append(name) }
        }
        return filled
    }

    /// No IPA: the status line says so in place of the status, which is its
    /// tooltip, with Profile still beside it. Build & Install still waits,
    /// with its whole tooltip, drawn bordered; Get latest from App Store is
    /// the filled button.
    func test_with_no_ipa_the_status_line_says_so_and_get_latest_is_the_filled_button() async throws {
        try AccessibilityTree.requireServed()
        let heights = try buildAndInstallHeights()
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "sideload"), delivery: Self.currentDelivery,
            cached: AppDetailLayoutTests.noIPA,
            appStoreCheck: AppDetailLayoutTests.storeCheck(store: "4.1.0", cached: nil, update: true),
            devices: Self.phone(), drawsActive: true
        ))
        let status = AppStatusLine.text(.idle(.current, deliveredAt: Self.deliveredAt), now: Date())
        let words = "Needs an IPA: drop one below or use Get latest from App Store."
        let names = try buttonNames(page)
        XCTAssertTrue(names.contains(AppStoreSourceRow.getLatestButton), "Get latest is a button here: \(names)")
        // Profile stays beside the line, on its row, after it.
        let said = try text(page, words)
        let profile = try text(page, AppStatusRow.profileLabel("manual"))
        if let said, let profile, let line = AccessibilityTree.frame(of: said),
           let beside = AccessibilityTree.frame(of: profile) {
            XCTAssertEqual(beside.midY, line.midY, accuracy: 3, "Profile on the line's row: \(line), \(beside)")
            XCTAssertGreaterThan(beside.minX, line.maxX, "Profile after the line: \(line), \(beside)")
        } else {
            XCTFail("the line and Profile beside it: \(shown(page))")
        }
        try assertWait(page, words, replacing: status, buttonHelp: Self.missingIPAHelp, filled: false, heights: heights)
        let filled = try filled(page)
        XCTAssertEqual(filled, [AppStoreSourceRow.getLatestButton], "Get latest is the filled button")
    }

    /// A get the App Store refused for want of a license, at `price`: the
    /// App Store row then shows Get (free) (price 0) or Open in App Store.
    static func refusedGet(price: String) -> String {
        "printf '%s\\n' '" + #"{"type":"appstore-refused","app":"example","reason":"needs-license","#
            + #""price":\#(price),"formatted_price":"Example price","track_id":100000001}"# + "'; exit 20"
    }

    /// No IPA, after a Get latest the Apple ID wasn't licensed for: the page
    /// with Build for this Mac in its links, and the row's button
    /// `shows`, the one every wait names, or none.
    func noIPAAfterARefusedGet(price: String, shows: String) async throws -> Page {
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "sideload"), delivery: Self.currentDelivery,
            cached: AppDetailLayoutTests.noIPA,
            appStoreCheck: AppDetailLayoutTests.storeCheck(store: "4.1.0", cached: nil, update: true),
            devices: Self.phone(), playCover: Self.playCoverInstalled, get: Self.refusedGet(price: price),
            drawsActive: true
        ))
        XCTAssertTrue(page.appStore.startGet(app: "example"), "premise: the get started")
        await eventually({ !page.appStore.isBusy("example") }, timeout: 10, "the get ended")
        XCTAssertNotNil(page.appStore.licenseNeeded["example"], "premise: refused for want of a license")
        settle(page.hosted, seconds: 0.5)
        let names = try buttonNames(page)
        XCTAssertTrue(names.contains(shows), "premise: the row shows \(shows): \(names)")
        XCTAssertFalse(names.contains(AppStoreSourceRow.getLatestButton), "premise: and not Get latest: \(names)")
        return page
    }

    /// The no-IPA waits on `page`: the status line says `words` in place of
    /// the status, and Build & Install's tooltip and Build for this Mac's
    /// (a popover wait) both say `help`, the same button named.
    func assertNoIPAWaits(_ page: Page, _ words: String, help: String, heights: (filled: CGFloat, bordered: CGFloat),
                          file: StaticString = #filePath, line: UInt = #line) throws {
        let status = AppStatusLine.text(.idle(.current, deliveredAt: Self.deliveredAt), now: Date())
        try assertWait(page, words, replacing: status, buttonHelp: help, filled: false, heights: heights,
                       file: file, line: line)
        let mac = try button(page, MacBuildSection.buildLabel)
        XCTAssertEqual(mac?.enabled, false, "Build for this Mac waits: \(shownButtons(page))", file: file, line: line)
        XCTAssertEqual(mac?.help, help, "Build for this Mac's wait names the same button", file: file, line: line)
    }

    /// No IPA, and the Apple ID doesn't have the app, which is free: the row
    /// shows Get (free), and every wait names it. Get (free) is the filled
    /// button, the next step, as Get latest is; Build & Install is
    /// bordered.
    func test_with_no_ipa_and_get_free_showing_the_waits_name_get_free() async throws {
        let heights = try buildAndInstallHeights()
        let page = try await noIPAAfterARefusedGet(price: "0", shows: AppStoreSourceRow.getFreeButton)
        try assertNoIPAWaits(page, "Needs an IPA: drop one below or use Get (free).",
                             help: "Add a decrypted IPA first: drop one on the IPA section below, or use Get (free).",
                             heights: heights)
        let filled = try filled(page)
        XCTAssertEqual(filled, [AppStoreSourceRow.getFreeButton], "Get (free) is the filled button")
    }

    /// No IPA, and the Apple ID doesn't have the free app: "Needs an IPA:
    /// …" has the attention dot, the color Out of date's has, where it had
    /// Up to date's green; and "It's free: …" is plain text under Get
    /// (free), not a red banner with Dismiss.
    func test_with_no_ipa_the_line_has_the_attention_dot_and_the_free_offer_is_plain_text() async throws {
        let page = try await noIPAAfterARefusedGet(price: "0", shows: AppStoreSourceRow.getFreeButton)
        let attention = try Self.drawn(Palette.warn)
        let green = try Self.drawn(Palette.success)
        let onPage = try texts(page)
        let said = try text(page, "Needs an IPA: drop one below or use Get (free).")
        let line = try XCTUnwrap(said, "the no-IPA line: \(onPage)")
        let dot = try Self.statusDot(before: line, in: page.hosted.window)
        XCTAssertTrue(Self.same(dot, attention), "the attention dot: \(dot), the attention color \(attention)")
        XCTAssertFalse(Self.same(dot, green), "not Up to date's green: \(dot)")

        let offered = try text(page, NeedsLicense.freeMessage)
        let free = try XCTUnwrap(offered, "the free offer's words: \(onPage)")
        let buttons = try buttonNames(page)
        XCTAssertFalse(buttons.contains("Dismiss"), "no banner to dismiss: \(buttons)")
        let red = try Self.drawn(Palette.dangerSurface)
        let redShare = try Self.share(of: red, under: free, in: page.hosted.window)
        XCTAssertLessThan(redShare, 0.01, "no red banner behind the words")
    }

    /// The share of the pixels in `node`'s frame drawn in `color`.
    static func share(of color: NSColor, under node: AccessibilityTree.Node, in window: NSWindow) throws -> Double {
        let content = try XCTUnwrap(window.contentView)
        let onScreen = try XCTUnwrap(AccessibilityTree.frame(of: node), "\(node.name) has no frame")
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let bottomLeft = NSRect(x: onScreen.minX, y: screenHeight - onScreen.maxY,
                                width: onScreen.width, height: onScreen.height)
        let rect = content.convert(window.convertFromScreen(bottomLeft), from: nil)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: rect))
        content.cacheDisplay(in: rect, to: picture)
        var hits = 0
        for x in 0..<picture.pixelsWide {
            for y in 0..<picture.pixelsHigh {
                guard let drawn = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if same(drawn, color) { hits += 1 }
            }
        }
        return Double(hits) / Double(max(1, picture.pixelsWide * picture.pixelsHigh))
    }

    /// No IPA, and the Apple ID doesn't have the app, which is paid: the row
    /// shows Open in App Store, and the waits name only the drop. Graft
    /// never buys; Open in App Store says the rest, and isn't filled. No
    /// button is: Build & Install is bordered.
    func test_with_no_ipa_and_open_in_app_store_showing_the_waits_name_only_the_drop() async throws {
        let heights = try buildAndInstallHeights()
        let page = try await noIPAAfterARefusedGet(price: "2.99", shows: AppStoreSourceRow.openInStoreButton)
        try assertNoIPAWaits(page, "Needs an IPA: drop one below.",
                             help: "Add a decrypted IPA first: drop one on the IPA section below.", heights: heights)
        let filled = try filled(page)
        XCTAssertEqual(filled, [], "Open in App Store isn't filled")
    }

    /// No IPA, with Get latest from App Store showing: every wait names it,
    /// Build for this Mac's included.
    func test_with_no_ipa_and_get_latest_showing_every_wait_names_get_latest() async throws {
        let heights = try buildAndInstallHeights()
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "sideload"), delivery: Self.currentDelivery,
            cached: AppDetailLayoutTests.noIPA,
            appStoreCheck: AppDetailLayoutTests.storeCheck(store: "4.1.0", cached: nil, update: true),
            devices: Self.phone(), playCover: Self.playCoverInstalled
        ))
        let status = AppStatusLine.text(.idle(.current, deliveredAt: Self.deliveredAt), now: Date())
        let words = "Needs an IPA: drop one below or use Get latest from App Store."
        try assertWait(page, words, replacing: status, buttonHelp: Self.missingIPAHelp, filled: false,
                       heights: heights)
        let mac = try button(page, MacBuildSection.buildLabel)
        XCTAssertEqual(mac?.help, Self.missingIPAHelp, "Build for this Mac's wait names Get latest too")
    }

    /// No IPA on an Apple TV app's page, which has no App Store: the status
    /// line and Build & Install's tooltip name only the drop. No button is
    /// filled: Build & Install is bordered.
    func test_with_no_ipa_and_no_app_store_the_waits_name_only_the_drop() async throws {
        let heights = try buildAndInstallHeights()
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "sideload", platform: "tvos"), delivery: Self.currentDelivery,
            cached: AppDetailLayoutTests.noIPA, devices: Self.phone(), drawsActive: true
        ))
        let names = try buttonNames(page)
        XCTAssertTrue(Set(names).isDisjoint(with: Self.rowButtons), "premise: no App Store: \(names)")
        let words = "Needs an IPA: drop one below."
        let said = try text(page, words)
        XCTAssertNotNil(said, "the status line names only the drop: \(shown(page))")
        let build = try button(page, "Build & Install")
        XCTAssertEqual(build?.help, "Add a decrypted IPA first: drop one on the IPA section below.")
        XCTAssertEqual(build?.enabled, false, "Build & Install waits")
        let drawn = try frame(build, "Build & Install")
        XCTAssertEqual(drawn.height, heights.bordered, accuracy: 1, "Build & Install isn't filled: \(drawn)")
    }

    /// No IPA on a Mac without Apple silicon: the row still draws Get
    /// latest from App Store, disabled and filled, as it was. The waits name
    /// only the drop: a get can't run here. Build & Install is bordered.
    func test_with_no_ipa_without_apple_silicon_get_latest_stays_filled_and_disabled() async throws {
        let heights = try buildAndInstallHeights()
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "sideload"), delivery: Self.currentDelivery,
            cached: AppDetailLayoutTests.noIPA,
            appStoreCheck: AppDetailLayoutTests.storeCheck(store: "4.1.0", cached: nil, update: true),
            devices: Self.phone(), mac: IntelGatingTests.intelMac, drawsActive: true
        ))
        let get = try button(page, AppStoreSourceRow.getLatestButton)
        XCTAssertNotNil(get, "premise: the row draws Get latest: \(shownButtons(page))")
        XCTAssertEqual(get?.enabled, false, "premise: Get latest waits for Apple silicon")
        let status = AppStatusLine.text(.idle(.current, deliveredAt: Self.deliveredAt), now: Date())
        try assertWait(page, "Needs an IPA: drop one below.", replacing: status,
                       buttonHelp: "Add a decrypted IPA first: drop one on the IPA section below.",
                       filled: false, heights: heights)
        let filled = try filled(page)
        XCTAssertEqual(filled, [AppStoreSourceRow.getLatestButton], "Get latest stays filled, and disabled")
    }

    /// While another app builds, then while an update of other apps runs, the
    /// status line says so, with the status as its tooltip, and says the
    /// status again once each ends. Build & Install waits with its own
    /// tooltip, still the filled button: the app has its IPA. While the
    /// app's own update runs, the line says that, as it did.
    func test_while_another_app_builds_or_an_update_runs_the_status_line_says_so() async throws {
        try AccessibilityTree.requireServed()
        let heights = try buildAndInstallHeights()
        let page = try await page(Fixture(
            cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(),
            otherApps: [Self.appLine(name: "bravo", displayName: "Bravo", bundleId: "com.example.bravo")]
        ))
        let status = DeliveryKind.unknown.statusLabel
        let building = "Bravo is building: wait for it to finish."
        let updating = "An update is running: wait for it to finish."
        let before = try text(page, status)
        let enabled = try button(page, "Build & Install")?.enabled
        XCTAssertNotNil(before, "premise: the status: \(shown(page))")
        XCTAssertNotEqual(enabled, false, "premise: Build & Install doesn't wait")

        // Bravo's build holds the slot until released, 15 s at most.
        final class Hold { var released = false }
        let hold = Hold()
        XCTAssertTrue(page.config.launchBuild(appName: "bravo", delivery: .unknown) {
            let deadline = Date().addingTimeInterval(15)
            while !hold.released, Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
            page.config.endBuild(appName: "bravo")
        }, "premise: Bravo's build started")
        settle(page.hosted, seconds: 0.5)
        try assertWait(page, building, replacing: status, buttonHelp: "Bravo is building — wait for it to finish",
                       filled: true, heights: heights)
        hold.released = true
        await eventually({ page.config.buildingApp == nil }, "Bravo's build ended")
        settle(page.hosted, seconds: 0.5)
        try assertStatus(page, status, notSaying: building)

        XCTAssertTrue(page.config.beginUpdate(apps: ["bravo"]), "premise: the update started")
        settle(page.hosted, seconds: 0.5)
        try assertWait(page, updating, replacing: status, buttonHelp: "Updating apps — wait for it to finish",
                       filled: true, heights: heights)
        page.config.endUpdate()
        settle(page.hosted, seconds: 0.5)
        try assertStatus(page, status, notSaying: updating)

        XCTAssertTrue(page.config.beginUpdate(apps: ["bravo", "example"]), "premise: its own update started")
        settle(page.hosted, seconds: 0.5)
        let own = try text(page, "Updating…")
        let wait = try text(page, updating)
        XCTAssertNotNil(own, "its own update, as the line says it: \(shown(page))")
        XCTAssertNil(wait, "no wait for its own update: \(shown(page))")
        page.config.endUpdate()
    }

    /// While a device check holds the busy slot, Build & Install, Build
    /// without installing and Build for this Mac wait, each with the check
    /// as its tooltip: `launchBuild` refuses a press then, so none looks
    /// ready. All three open again once the check ends.
    func test_while_a_device_check_runs_the_build_buttons_wait_and_say_why() async throws {
        try AccessibilityTree.requireServed()
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(),
                                          playCover: Self.playCoverInstalled))
        let labels = ["Build & Install", NoDeviceLine.buildLabel, MacBuildSection.buildLabel]
        func buttons() throws -> [AccessibilityTree.Node?] { try labels.map { try button(page, $0) } }
        for (label, found) in zip(labels, try buttons()) {
            XCTAssertNotNil(found, "premise: the page draws \(label): \(shownButtons(page))")
            XCTAssertNotEqual(found?.enabled, false, "premise: \(label) doesn't wait")
        }

        XCTAssertTrue(page.config.beginDeviceCheck(appName: "example"), "premise: the check started")
        XCTAssertFalse(page.config.launchBuild(appName: "example", delivery: .unknown) {},
                       "premise: a press would do nothing")
        settle(page.hosted, seconds: 0.5)
        for (label, found) in zip(labels, try buttons()) {
            XCTAssertEqual(found?.enabled, false, "\(label) waits for the check")
            XCTAssertEqual(found?.help, "Checking the device — wait for it to finish", "\(label) says why")
        }

        page.config.endDeviceCheck(appName: "example")
        settle(page.hosted, seconds: 0.5)
        for (label, found) in zip(labels, try buttons()) {
            XCTAssertNotEqual(found?.enabled, false, "\(label) opens again once the check ends")
        }
    }

    /// While the app is open with JIT, the status line says so, with the
    /// status as its tooltip; Build & Install waits with its own tooltip.
    /// Once the session ends, the line says the status again.
    func test_while_the_app_is_open_with_jit_the_status_line_says_so() async throws {
        try AccessibilityTree.requireServed()
        let heights = try buildAndInstallHeights()
        let session = """
            trap 'kill $! 2>/dev/null; exit 143' TERM
            echo '{"type":"jit-waiting","for":"request"}'
            /bin/sleep 30 & wait $!
            """
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(),
                                          jitRun: session))
        let status = DeliveryKind.unknown.statusLabel
        let words = "Open with JIT is running: stop it first; an install would close Example+."
        let before = try text(page, status)
        XCTAssertNotNil(before, "premise: the status: \(shown(page))")

        XCTAssertTrue(page.jit.start(app: "example", appName: "Example+", device: try JITStoreTests.device(),
                                     livecontainer: true), "premise: the session started")
        page.jit.hide()
        await eventually({ page.jit.session?.phase == .waiting }, "the session waits for a request")
        settle(page.hosted, seconds: 0.5)
        try assertWait(page, words, replacing: status,
                       buttonHelp: "Graft is opening Example+ with JIT. Stop it first; an install would close it.",
                       filled: true, heights: heights)

        page.jit.quitStop()
        await page.jit.waitForEnd()
        settle(page.hosted, seconds: 0.5)
        try assertStatus(page, status, notSaying: words)
    }

    /// While a get is writing the app's IPA, the status line says so, with
    /// the status as its tooltip; Build & Install waits, its tooltip the
    /// line's words. Once the get ends, the line says the status again.
    func test_while_an_ipa_is_being_added_the_status_line_says_so() async throws {
        try AccessibilityTree.requireServed()
        let heights = try buildAndInstallHeights()
        // The get waits for a file beside the stand-in CLI, 15 s at most.
        let get = #"n=0; while [ ! -e "$(dirname "$0")/go-get" ] && [ $n -lt 300 ]; do sleep 0.05; n=$((n + 1)); done"#
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(), get: get))
        let go = page.cli.log.deletingLastPathComponent().appending(path: "go-get")
        func release() { FileManager.default.createFile(atPath: go.path, contents: nil) }
        addTeardownBlock { release() }
        let status = DeliveryKind.unknown.statusLabel
        let words = "An IPA is being added: wait for it to finish."
        let before = try text(page, status)
        XCTAssertNotNil(before, "premise: the status: \(shown(page))")

        XCTAssertTrue(page.appStore.startGet(app: "example"), "premise: the get started")
        settle(page.hosted, seconds: 0.5)
        try assertWait(page, words, replacing: status, buttonHelp: words, filled: true, heights: heights)

        release()
        await eventually({ !page.appStore.isBusy("example") }, timeout: 10, "the get ended")
        settle(page.hosted, seconds: 0.5)
        try assertStatus(page, status, notSaying: words)
    }

    /// While a get runs on an app that has an IPA, the disabled Build &
    /// Install's tooltip and the status line say the same words: "An IPA is
    /// being added: wait for it to finish."
    func test_while_a_get_runs_build_and_installs_tooltip_says_what_the_status_line_says() async throws {
        try AccessibilityTree.requireServed()
        let get = #"n=0; while [ ! -e "$(dirname "$0")/go-get" ] && [ $n -lt 300 ]; do sleep 0.05; n=$((n + 1)); done"#
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(), get: get))
        let go = page.cli.log.deletingLastPathComponent().appending(path: "go-get")
        addTeardownBlock { FileManager.default.createFile(atPath: go.path, contents: nil) }
        XCTAssertTrue(page.appStore.startGet(app: "example"), "premise: the get started")
        settle(page.hosted, seconds: 0.5)
        let words = AppStatusLine.text(.addingIPA)
        let onPage = try texts(page)
        let names = try buttonNames(page)
        let line = try text(page, words)
        XCTAssertNotNil(line, "premise: the status line says it: \(onPage)")
        let found = try button(page, AppDetailView.buildLabel)
        let build = try XCTUnwrap(found, "no Build & Install: \(names)")
        XCTAssertEqual(build.enabled, false, "premise: Build & Install waits")
        XCTAssertEqual(build.help, words, "its tooltip says what the status line says")
    }

    /// Build & Install's wait for an IPA, naming `use` (`missingIPA`).
    static func noIPAWait(use: String?) -> String? {
        AppDetailView.missingIPA(CachedIPARecord(
            exists: false, app: "example", bundleId: "", version: "", filename: "", path: "", sizeBytes: 0),
            use: use)
    }

    /// One filled button at a time, or none (`filledButton`): Build & Install
    /// while the app has an IPA, whatever the App Store row draws. The cases
    /// without one are each a test below. The row fills the one named
    /// (`rowButton`). Filled is prominent, and Build & Install, waiting,
    /// bordered. No tree read.
    func test_with_an_ipa_build_and_install_is_the_filled_button() {
        for drawn in [AppStoreSourceRow.GetButton.getLatest, .getFree, .openInStore, nil] {
            XCTAssertEqual(AppDetailView.filledButton(missingIPA: nil, rowButton: drawn), .buildAndInstall,
                           "with an IPA, \(String(describing: drawn)) beside it")
        }
        XCTAssertEqual(AppDetailView.FilledButton.getLatest.rowButton, .getLatest)
        XCTAssertEqual(AppDetailView.FilledButton.getFree.rowButton, .getFree)
        XCTAssertNil(AppDetailView.FilledButton.buildAndInstall.rowButton)
        XCTAssertNil(AppDetailView.FilledButton.none.rowButton)
        XCTAssertTrue(type(of: AppStoreSourceRow.filledStyle) == FilledButtonStyle.self, "prominent")
        XCTAssertTrue(type(of: AppDetailView.waitingBuildStyle) == BorderedButtonStyle.self, "bordered, not prominent")
    }

    /// Get latest from App Store, filled, draws the accent where the plain
    /// one draws none, when the test host is the active app; otherwise a
    /// prominent button draws gray, and the test skips. No tree read.
    func test_get_latest_filled_draws_the_accent_and_plain_draws_none() throws {
        func row(filled: Bool) -> AppStoreSourceRow {
            AppStoreSourceRow(version: nil, isGetting: false, stage: nil, isBlocked: false,
                              onGet: {}, onStop: {}, filled: filled ? .getLatest : nil)
        }
        let prominent = try coloredShare(Button(AppStoreSourceRow.getLatestButton) {}.buttonStyle(.borderedProminent))
        guard prominent > 0.1 else {
            throw XCTSkip("this run draws a prominent button without the accent (\(prominent) colored): "
                          + "the test host isn't the active app, so a fill can't be seen")
        }
        let filled = try coloredShare(row(filled: true))
        let plain = try coloredShare(row(filled: false))
        XCTAssertGreaterThan(filled, 0.05, "Get latest, filled, draws the accent: \(filled) colored")
        XCTAssertLessThan(plain, 0.02, "Get latest, plain, draws none: \(plain) colored")
    }

    // MARK: A line's switch

    /// The stand-in's `--set-app-options` calls, in order.
    func setAppOptionsCalls(_ page: Page) -> [String] {
        page.cli.argv().filter { $0.contains(CLIContract.Flag.setAppOptions) }
    }

    /// The node showing `value`, in any role: a failure's banner is
    /// selectable text.
    func showing(_ page: Page, _ value: String) throws -> AccessibilityTree.Node? {
        try AccessibilityTree.nodes(in: page.hosted.window).first { ($0.value as? String) == value }
    }

    /// A `--set-app-options` that waits for a file `go` beside the stand-in
    /// (`releaseBuild`), 15 s at most, then saves (`savesSwitch`).
    static func heldSwitch() -> String {
        #"n=0; while [ ! -e "$(dirname "$0")/go" ] && [ $n -lt 300 ]; do sleep 0.05; n=$((n + 1)); done; "#
            + savesSwitch()
    }

    /// What Edit App's Save sends for `example` with only Delivery changed
    /// to `delivery`, over the page's own stand-in: the sheet the page opens,
    /// hosted on its own with that edit made (a grouped Form's picker has no
    /// control a test can click reliably, `EditAppSheet.init`'s `edit`), and
    /// its Save clicked. The save is then taken back in the stand-in and the
    /// list read again, so the page is as it was.
    func editAppSaves(_ delivery: DeliveryMode, over page: Page) async throws -> String {
        let app = try XCTUnwrap(page.config.apps.first { $0.name == "example" }, "premise: the app")
        var edit = AppOptionsDraft(app: app)
        edit.edited.delivery = delivery
        final class Closed { var yes = false }
        let closed = Closed()
        let before = setAppOptionsCalls(page).count
        let runner = page.cli.runner
        let sheet = hosted(EditAppSheet(
            app: app, store: page.config, liveContainer: LiveContainerStore(runner: runner),
            devices: DevicesStore(runner: runner), settings: SettingsStore(runner: runner),
            onClose: { closed.yes = true }, edit: edit
        ), width: 460)
        settle(sheet)
        try clickButton(named: "Save", in: sheet.window)
        await eventually({ closed.yes }, timeout: 10, "Edit App's Save never closed the sheet: \(page.cli.argv())")
        sheet.window.orderOut(nil)
        let calls = setAppOptionsCalls(page)
        XCTAssertEqual(calls.count, before + 1, "Edit App's Save sent one change: \(calls)")
        try FileManager.default.removeItem(at: page.cli.log.deletingLastPathComponent().appending(path: "switched"))
        try await page.config.reload()
        page.hosted.window.makeKeyAndOrderFront(nil)
        settle(page.hosted)
        return try XCTUnwrap(calls.last)
    }

    /// A free Apple ID's Sideload app, in Graft's default window: Switch to
    /// LiveContainer on the device line's sentence, after it. Clicking it
    /// saves exactly what Edit App's Save saves for the same change; the
    /// page then reads the app as LiveContainer, and the refusal, its button
    /// and Build & Install's refusal go.
    func test_switch_to_livecontainer_on_a_free_accounts_line_saves_what_edit_app_saves() async throws {
        let size = NSSize(width: Metrics.windowMinWidth, height: 612)
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "sideload"), account: "free", devices: Self.phone(),
            setAppOptions: Self.savesSwitch(), switchedApp: Self.appLine(delivery: "livecontainer")
        ), size: size, split: true, fullSize: true, live: true)
        let label = BuildTargetBar.switchLabel(to: .livecontainer)
        let line = try frame(try text(page, BuildTarget.needsPaidAccountLine), "the refusal's line")
        let switching = try button(page, label)
        let drawn = try frame(switching, label)
        XCTAssertNotEqual(switching?.enabled, false, "it can be clicked")
        XCTAssertTrue(line.minY < drawn.midY && drawn.midY < line.maxY, "on the line: \(line), \(drawn)")
        XCTAssertGreaterThanOrEqual(drawn.minX, line.maxX - 0.5, "after the sentence: \(line), \(drawn)")
        let content = try XCTUnwrap(page.hosted.window.contentView)
        XCTAssertEqual(content.bounds.width, size.width, accuracy: 0.5, "the line widened the window")
        XCTAssertEqual(content.bounds.height, size.height, accuracy: 0.5, "the line grew the window")
        let refused = try button(page, "Build & Install")
        XCTAssertEqual(refused?.help, PaidOnly.sideloadApp, "premise: refused")

        let editApp = try await editAppSaves(.livecontainer, over: page)
        let again = try text(page, BuildTarget.needsPaidAccountLine)
        XCTAssertNotNil(again, "premise: the page reads Sideload again")

        try clickButton(named: label, in: page.hosted.window)
        await eventually({ self.setAppOptionsCalls(page).count == 2 }, timeout: 10, "nothing sent: \(page.cli.argv())")
        XCTAssertEqual(setAppOptionsCalls(page).last, editApp, "the change Edit App's Save sends")
        await eventually({ page.config.apps.first { $0.name == "example" }?.delivery == .livecontainer }, timeout: 10,
                         "the list never read the switch")
        settle(page.hosted)
        let refusal = try text(page, BuildTarget.needsPaidAccountLine)
        let gone = try button(page, label)
        let build = try button(page, "Build & Install")
        XCTAssertNil(refusal, "the refusal is gone: \(shown(page))")
        XCTAssertNil(gone, "and its button: \(shownButtons(page))")
        XCTAssertNotEqual(build?.help, PaidOnly.sideloadApp, "Build & Install isn't refused")
    }

    /// A paid account's LiveContainer app, its device without LiveContainer,
    /// in Graft's default window: Switch to Sideload at the end of the
    /// offer's line, under the fact. Clicking it saves exactly what Edit
    /// App's Save saves for the same change; the line then says where the
    /// Sideload build installs, and the offer and its button go.
    func test_switch_to_sideload_on_the_missing_livecontainers_offer_saves_what_edit_app_saves() async throws {
        let size = NSSize(width: Metrics.windowMinWidth, height: 612)
        let bare = AppDetailLayoutTests.deviceEvent().replacingOccurrences(
            of: #""livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345""#,
            with: #""livecontainer_bundle_id":null"#)
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "livecontainer"), account: "paid",
            devices: [bare, AppDetailLayoutTests.devicesEnd].joined(separator: "\n"),
            setAppOptions: Self.savesSwitch(), switchedApp: Self.appLine(delivery: "sideload")
        ), size: size, split: true, fullSize: true, live: true)
        let label = BuildTargetBar.switchLabel(to: .sideload)
        let fact = try frame(try text(page, BuildTargetBar.liveContainerMissingLine(name: "iPhone 15 Pro")), "the fact")
        let offerNode = try text(page, BuildTargetBar.sideloadOffer)
        let offer = try frame(offerNode, "the offer")
        let switching = try button(page, label)
        let drawn = try frame(switching, label)
        XCTAssertNotEqual(switching?.enabled, false, "it can be clicked")
        XCTAssertTrue(offer.minY < drawn.midY && drawn.midY < offer.maxY, "on the offer's line: \(offer), \(drawn)")
        XCTAssertFalse(fact.minY < drawn.midY && drawn.midY < fact.maxY, "not on the fact's line: \(fact), \(drawn)")
        XCTAssertGreaterThanOrEqual(drawn.minX, offer.maxX - 0.5, "after the offer: \(offer), \(drawn)")
        // Whole, or wrapped: never cut.
        let needed = (BuildTargetBar.sideloadOffer as NSString)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
        XCTAssertTrue(offer.width + 0.5 >= needed.width || offer.height > needed.height * 1.5,
                      "the offer was cut: \(offer) for \(needed)")
        let content = try XCTUnwrap(page.hosted.window.contentView)
        XCTAssertEqual(content.bounds.width, size.width, accuracy: 0.5, "the offer widened the window")
        XCTAssertEqual(content.bounds.height, size.height, accuracy: 0.5, "the offer grew the window")

        let editApp = try await editAppSaves(.sideload, over: page)
        let again = try text(page, BuildTargetBar.sideloadOffer)
        XCTAssertNotNil(again, "premise: the page reads LiveContainer again")

        try clickButton(named: label, in: page.hosted.window)
        await eventually({ self.setAppOptionsCalls(page).count == 2 }, timeout: 10, "nothing sent: \(page.cli.argv())")
        XCTAssertEqual(setAppOptionsCalls(page).last, editApp, "the change Edit App's Save sends")
        await eventually({ page.config.apps.first { $0.name == "example" }?.delivery == .sideload }, timeout: 10,
                         "the list never read the switch")
        settle(page.hosted)
        let offerAfter = try text(page, BuildTargetBar.sideloadOffer)
        let gone = try button(page, label)
        let installs = try text(page, "Installs on iPhone 15 Pro")
        XCTAssertNil(offerAfter, "the offer is gone: \(shown(page))")
        XCTAssertNil(gone, "and its button: \(shownButtons(page))")
        XCTAssertNotNil(installs, "the line says where it installs: \(shown(page))")
    }

    /// A free Apple ID's LiveContainer app, its device without
    /// LiveContainer: Build & Install's tooltip is the bar's words as the
    /// page asks for them, with the account, so it names the LiveContainer
    /// button the bar shows, Set up LiveContainer….
    func test_on_a_free_account_build_and_installs_tooltip_names_set_up_livecontainer() async throws {
        let bare = AppDetailLayoutTests.deviceEvent().replacingOccurrences(
            of: #""livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345""#,
            with: #""livecontainer_bundle_id":null"#)
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "livecontainer"), account: "free", cached: AppDetailLayoutTests.cachedLine(),
            devices: [bare, AppDetailLayoutTests.devicesEnd].joined(separator: "\n")
        ))
        XCTAssertEqual(page.config.account, .free, "premise: a free Apple ID")
        let fact = try text(page, BuildTargetBar.liveContainerMissingLine(name: "iPhone 15 Pro"))
        XCTAssertNotNil(fact, "premise: the bar says LiveContainer isn't there: \(shown(page))")
        let found = try button(page, AppDetailView.buildLabel)
        let build = try XCTUnwrap(found, "no Build & Install: \(shownButtons(page))")
        let help = try XCTUnwrap(build.help, "Build & Install has no tooltip")
        XCTAssertTrue(help.contains("Set up LiveContainer… sets it up on this iPhone"),
                      "Build & Install's tooltip, on a free Apple ID: \(help)")
        XCTAssertFalse(help.contains("Install LiveContainer…"), "a paid account's button: \(help)")
    }

    /// A LiveContainer app up to date with its last delivery, on a device
    /// without LiveContainer: under "LiveContainer isn't on …", the status
    /// line says when it was delivered, never Up to date, and its dot isn't
    /// green. Graft's record is of the delivery; the device has nothing to
    /// run it in.
    func test_with_livecontainer_missing_the_status_line_never_says_up_to_date() async throws {
        try AccessibilityTree.requireServed()
        let green = try Self.drawn(Palette.success)
        let bare = AppDetailLayoutTests.deviceEvent().replacingOccurrences(
            of: #""livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345""#,
            with: #""livecontainer_bundle_id":null"#)
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "livecontainer"), delivery: Self.currentDelivery,
            cached: AppDetailLayoutTests.cachedLine(),
            devices: [bare, AppDetailLayoutTests.devicesEnd].joined(separator: "\n")
        ))
        let onPage = try texts(page)
        let fact = try text(page, BuildTargetBar.liveContainerMissingLine(name: "iPhone 15 Pro"))
        XCTAssertNotNil(fact, "premise: the bar says LiveContainer isn't there: \(onPage)")
        let said = try text(page, AppStatusLine.delivered(at: Self.deliveredAt, now: Date()))
        let line = try XCTUnwrap(said, "the status line says when it was delivered: \(onPage)")
        XCTAssertFalse(onPage.contains { $0.hasPrefix(DeliveryKind.current.statusLabel) },
                       "never Up to date under it: \(onPage)")
        let dot = try Self.statusDot(before: line, in: page.hosted.window)
        XCTAssertFalse(Self.same(dot, green), "its dot isn't green: \(dot)")
    }

    /// The switch waits, with the reason as its tooltip, while a build of
    /// the app runs, as the account buttons in Settings do. While it runs
    /// it waits too: a second click sends nothing.
    func test_the_switch_waits_while_the_app_builds_and_while_it_runs() async throws {
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "sideload"), account: "free",
            setAppOptions: Self.heldSwitch(), switchedApp: Self.appLine(delivery: "livecontainer")
        ), live: true)
        addTeardownBlock { Self.releaseBuild(page) }
        let label = BuildTargetBar.switchLabel(to: .livecontainer)
        final class Gate { var open = false }
        let gate = Gate()
        XCTAssertTrue(page.config.launchBuild(appName: "example", delivery: .sideload) {
            while !gate.open { try? await Task.sleep(nanoseconds: 20_000_000) }
            page.config.endBuild(appName: "example")
        }, "premise: a build of the app")
        settle(page.hosted)
        let building = try button(page, label)
        XCTAssertEqual(building?.enabled, false, "the switch waits while the app builds")
        XCTAssertEqual(building?.help, AccountMode.waitForBuild, "and says why")
        gate.open = true
        await eventually({ page.config.buildingApp == nil }, timeout: 10, "the build never ended")
        settle(page.hosted)
        let over = try button(page, label)
        XCTAssertNotEqual(over?.enabled, false, "the build over, it can be clicked")

        try clickButton(named: label, in: page.hosted.window)
        await eventually({ self.setAppOptionsCalls(page).count == 1 }, timeout: 10, "nothing sent")
        settle(page.hosted, seconds: 0.2)
        let running = try button(page, label)
        XCTAssertEqual(running?.enabled, false, "the switch waits while it runs")
        try clickButton(named: label, in: page.hosted.window)
        Self.releaseBuild(page)
        await eventually({ page.config.apps.first { $0.name == "example" }?.delivery == .livecontainer }, timeout: 10,
                         "the switch never ended")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(setAppOptionsCalls(page).count, 1, "a second click sent nothing")
    }

    /// A failed switch says so under its line, in Edit App's words for a
    /// failed save, and nothing reads as done: one change sent, the app
    /// still Sideload, its line and Build & Install's refusal still there,
    /// and the switch can be tried again. The next switch, which saves,
    /// takes the failure away.
    func test_a_failed_switch_says_so_under_its_line_and_leaves_the_app_as_it_was() async throws {
        let failOnce = #"if [ ! -e "$(dirname "$0")/failed" ]; then touch "$(dirname "$0")/failed"; "#
            + #"echo "error: config.yaml is locked" >&2; exit 1; fi; "# + Self.savesSwitch()
        let page = try await page(Fixture(
            app: Self.appLine(delivery: "sideload"), account: "free",
            setAppOptions: failOnce, switchedApp: Self.appLine(delivery: "livecontainer")
        ), live: true)
        let label = BuildTargetBar.switchLabel(to: .livecontainer)
        try clickButton(named: label, in: page.hosted.window)
        await eventually({ !self.setAppOptionsCalls(page).isEmpty && page.config.switchingDelivery.isEmpty },
                         timeout: 10, "the switch never ended: \(page.cli.argv())")
        // Long enough for anything that would follow the failure to have run.
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(page.hosted)
        XCTAssertEqual(setAppOptionsCalls(page).count, 1, "one change sent, once")
        XCTAssertEqual(page.config.apps.first { $0.name == "example" }?.delivery, .sideload, "the app as it was")
        let build = try button(page, "Build & Install")
        let retry = try button(page, label)
        XCTAssertEqual(build?.help, PaidOnly.sideloadApp, "still refused")
        XCTAssertNotEqual(retry?.enabled, false, "it can be tried again")
        let failure = page.config.deliverySwitchFailures["example"]?.message
        XCTAssertNotNil(failure, "the failure is kept for its line")
        XCTAssertTrue(failure?.hasPrefix("Couldn't save changes to Example+: ") == true, "\(failure ?? "nil")")
        XCTAssertTrue(failure?.contains("config.yaml is locked") == true, "\(failure ?? "nil")")
        let line = try text(page, BuildTarget.needsPaidAccountLine).flatMap(AccessibilityTree.frame(of:))
        let said = try failure.flatMap { try showing(page, $0) }.flatMap(AccessibilityTree.frame(of:))
        XCTAssertNotNil(line, "the line, still there: \(shown(page))")
        XCTAssertNotNil(said, "the failure, on the page: \(shown(page))")
        if let line, let said {
            XCTAssertGreaterThanOrEqual(said.minY, line.maxY - 0.5, "under the line: \(line), \(said)")
        }

        try clickButton(named: label, in: page.hosted.window)
        await eventually({ page.config.apps.first { $0.name == "example" }?.delivery == .livecontainer }, timeout: 10,
                         "the second switch never saved: \(page.cli.argv())")
        await eventually({ page.config.switchingDelivery.isEmpty }, timeout: 10, "the switch never ended")
        settle(page.hosted)
        XCTAssertNil(page.config.deliverySwitchFailures["example"], "the failure went with the switch that saved")
        if let failure {
            let said = try showing(page, failure)
            XCTAssertNil(said, "and isn't said: \(shown(page))")
        }
    }

    /// An Apple TV app on a free Apple ID: the refusal, and no Switch to
    /// LiveContainer, which runs on iPhone and iPad only. Build & Install's
    /// tooltip names no switch either.
    func test_an_apple_tv_apps_refusal_offers_no_switch() async throws {
        let page = try await page(Fixture(app: Self.appLine(delivery: "sideload", platform: "tvos"), account: "free"))
        let refusal = try text(page, BuildTarget.needsPaidAccountLine)
        let names = try buttonNames(page)
        let build = try button(page, "Build & Install")
        XCTAssertNotNil(refusal, "premise: refused: \(shown(page))")
        XCTAssertFalse(names.contains(BuildTargetBar.switchLabel(to: .livecontainer)), "\(names)")
        XCTAssertEqual(build?.help, PaidOnly.sideloadTVApp)
    }

    // MARK: The link row

    /// Build without installing and Build for this Mac are links at the
    /// foot of the card. Without PlayCover, the row offers Get PlayCover;
    /// with it, Get PlayCover doesn't show.
    func test_the_link_row_builds_without_installing_and_for_this_mac() async throws {
        let missing = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone()))
        let names = try buttonNames(missing)
        for link in [NoDeviceLine.buildLabel, MacBuildSection.buildLabel, MacBuildSection.getLabel] {
            XCTAssertEqual(names.filter { $0 == link }.count, 1, "\(link): \(names)")
        }
        let withoutInstalling = try button(missing, NoDeviceLine.buildLabel)
        let macBuild = try button(missing, MacBuildSection.buildLabel)
        let getPlayCover = try button(missing, MacBuildSection.getLabel)
        XCTAssertEqual(withoutInstalling?.help, NoDeviceLine.buildHelp)
        XCTAssertEqual(macBuild?.help, AppDetailView.macBuildHelp)
        XCTAssertEqual(getPlayCover?.help, MacBuildSection.getHelp)

        let installed = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(),
                                               playCover: Self.playCoverInstalled))
        let withIt = try buttonNames(installed)
        XCTAssertTrue(withIt.contains(MacBuildSection.buildLabel), "\(withIt)")
        XCTAssertFalse(withIt.contains(MacBuildSection.getLabel), "\(withIt)")
        let installedTexts = try texts(installed)
        XCTAssertFalse(installedTexts.contains(MacBuildSection.missingMessage), "\(shown(installed))")

        // No IPA yet: Build for this Mac waits for one, saying so, as in
        // Build options.
        let none = try await page(Fixture(cached: AppDetailLayoutTests.noIPA, devices: Self.phone(),
                                          playCover: Self.playCoverInstalled))
        let found = try button(none, MacBuildSection.buildLabel)
        let waits = try XCTUnwrap(found, "\(shownButtons(none))")
        XCTAssertEqual(waits.enabled, false)
        XCTAssertEqual(waits.help, AppDetailView.missingIPA(CachedIPARecord(
            exists: false, app: "example", bundleId: "", version: "", filename: "", path: "", sizeBytes: 0),
            use: AppStoreSourceRow.getLatestButton))
    }

    /// Without PlayCover, the page's link row offers Get PlayCover, its
    /// label, tooltip and press as Build options has them, and says nothing
    /// more about it: Build options' amber sentence stays in Build options.
    func test_without_playcover_the_link_row_offers_get_playcover_and_no_amber_note() async throws {
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone()))
        XCTAssertFalse(PlayCover.inert.isInstalled, "premise: the fixture's PlayCover isn't installed")
        let found = try button(page, MacBuildSection.getLabel)
        let get = try XCTUnwrap(found, "Get PlayCover: \(shownButtons(page))")
        XCTAssertEqual(get.help, MacBuildSection.getHelp)
        XCTAssertNotEqual(get.enabled, false, "Get PlayCover waits for nothing on Apple silicon")
        let onPage = try texts(page)
        XCTAssertFalse(onPage.contains(MacBuildSection.missingMessage), "no amber note on the page: \(onPage)")
        XCTAssertFalse(onPage.contains { $0.contains("PlayCover isn't installed") }, "\(onPage)")
        // Build options still says it, beside its own Build for this Mac.
        try await openBuildOptions(page)
        let inOptions = try texts(page)
        XCTAssertTrue(inOptions.contains(MacBuildSection.missingMessage), "Build options' sentence: \(shown(page))")
    }

    /// Without Apple silicon, the dim line says why Build for this Mac and
    /// Get PlayCover wait, as Build options says it, and both links wait
    /// with it as their tooltip. No amber note.
    func test_without_apple_silicon_the_link_row_keeps_its_dim_line() throws {
        try AccessibilityTree.requireServed()
        let support = IntelGatingTests.intelMac
        let line = try XCTUnwrap(support.unavailableLine)
        let links = BuildLinks(
            withoutInstalling: BuildLinks.Entry(isDisabled: false, help: NoDeviceLine.buildHelp, action: {}),
            macBuild: BuildLinks.Entry(isDisabled: false, help: AppDetailView.macBuildHelp, action: {}),
            playCover: .inert
        )
        let box = hosted(links.environment(\.macSupport, support), width: 600)
        settle(box, seconds: 0.2)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains(line), "the dim line: \(shown)")
        XCTAssertFalse(shown.contains(MacBuildSection.missingMessage), "\(shown)")
        for name in [MacBuildSection.buildLabel, MacBuildSection.getLabel] {
            let link = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name }, name)
            XCTAssertEqual(link.enabled, false, name)
            XCTAssertEqual(link.help, line, name)
        }
    }

    /// Build without installing, with a device connected: one build with
    /// Skip install on.
    func test_build_without_installing_runs_one_build_with_skip_install_with_a_device_connected() async throws {
        let page = try await page(Fixture(
            cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(),
            build: AppDetailLayoutTests.printing([
                #"{"type":"build-start","app":"example","bundle_id":"com.example.app","delivery":"livecontainer"}"#,
                #"{"type":"build-end","app":"example","ok":true,"error":null,"elapsed_seconds":1.0}"#,
            ])
        ))
        try clickButton(named: NoDeviceLine.buildLabel, in: page.hosted.window)
        XCTAssertEqual(page.config.buildingApp, "example", "premise: the click started a build")
        let deadline = Date().addingTimeInterval(5)
        while page.config.buildingApp != nil, Date() < deadline { try await Task.sleep(nanoseconds: 100_000_000) }
        // A build's argv is its flags and the app's name; the page's reads
        // (`--cached-ipa example`, `--appstore-check --app example`) aren't.
        let reads = [CLIContract.Flag.builds, "--cached-ipa", "--appstore-check"]
        let builds = page.cli.argv().filter { line in
            line.hasSuffix(" example") && !reads.contains { line.contains($0) }
        }
        XCTAssertEqual(builds, ["\(CLIContract.Flag.json) --skip-install example"], "one build, with Skip install")
    }

    /// Open with JIT… is in the link row exactly when the header showed it
    /// (`JITStore.placement` is `.header`): on a device without TXM, for
    /// any app; on a TXM device, for an app known to request JIT. An app
    /// not known to, on a TXM device, has it in ⌄ only.
    func test_open_with_jit_in_the_link_row_follows_the_headers_rule() async throws {
        let udid = JITStoreTests.udid
        let cases: [(label: String, check: String, shows: Bool)] = [
            ("a device without TXM, an app not known to request JIT", JITStoreTests.checkLine(txm: "false"), true),
            ("a TXM device, an app known to request JIT",
             JITStoreTests.checkLine(seen: #""legacy""#, tested: "true"), true),
            ("a TXM device, an app not known to request JIT", JITStoreTests.checkLine(), false),
        ]
        for c in cases {
            let page = try await page(Fixture(devices: Self.phone(), jitCheck: c.check))
            let check = try XCTUnwrap(page.jit.check(app: "example", udid: udid), c.label)
            XCTAssertEqual(JITStore.placement(check: check) == .header, c.shows, "premise: \(c.label)")
            XCTAssertEqual(BuildLinks.offersOpenWithJIT(check), c.shows, c.label)
            let names = try buttonNames(page)
            XCTAssertEqual(names.filter { $0 == JITStore.buttonLabel }.count, c.shows ? 1 : 0, "\(c.label): \(names)")
        }
        XCTAssertFalse(BuildLinks.offersOpenWithJIT(nil), "no check, no Open with JIT…")
    }

    /// Build for this Mac and Open with JIT… stay in ⌄: with Build options
    /// open, Build for this Mac is there beside the link, and an app not
    /// known to request JIT on a TXM device has Open with JIT… there.
    func test_build_for_this_mac_and_open_with_jit_stay_in_build_options() async throws {
        let page = try await page(Fixture(cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(),
                                          jitCheck: JITStoreTests.checkLine()))
        let linkRowButtons = try buttonNames(page)
        XCTAssertFalse(linkRowButtons.contains(JITStore.buttonLabel), "premise: not in the link row")
        try await openBuildOptions(page)
        let names = try buttonNames(page)
        XCTAssertEqual(names.filter { $0 == MacBuildSection.buildLabel }.count, 2, "the link and ⌄'s: \(names)")
        XCTAssertEqual(names.filter { $0 == JITStore.menuLabel }.count, 1, "⌄'s: \(names)")
    }

    // MARK: Under the card

    /// A failed build's card sits under the build card, with the status
    /// above it saying the build failed.
    func test_the_update_line_and_problem_cards_sit_directly_under_the_card() async throws {
        XCTAssertEqual(AppDetailView.column, [.buildCard, .updateLine, .cards, .ipa, .tweaks, .log])
        let when = Date().addingTimeInterval(-3 * 86_400)
        let page = try await page(Fixture(builds: AppDetailLayoutTests.buildRow(at: when, success: false,
                                                                                 error: "the build failed")))
        let shown = try texts(page)
        XCTAssertTrue(shown.contains(AppStatusLine.text(.failed(at: when), now: Date())), "\(shown)")
        XCTAssertTrue(shown.contains("Last build failed"), "\(shown)")
    }

    // MARK: IPA and Tweaks

    /// The inputs' width with the window at its default (the wiki's 1200 pt,
    /// the sidebar at its ideal 260) and at its narrowest (900 pt): the
    /// detail column less the page's gutters.
    static let defaultInputsWidth: CGFloat = 1200 - 260 - 2 * Metrics.paneGutter
    static let narrowestInputsWidth: CGFloat = Metrics.windowMinWidth - 260 - 2 * Metrics.paneGutter

    /// The IPA card, then the Tweaks card under it, at the default width and
    /// at the narrowest: each the column's full width, the two lined up on
    /// both edges, and the Tweaks card under the IPA card's last line.
    func test_ipa_and_tweaks_stack_full_width_the_ipa_first_at_the_default_width_and_the_narrowest() async throws {
        let column = AppDetailView.column
        let ipaIndex = try XCTUnwrap(column.firstIndex(of: .ipa), "\(column)")
        XCTAssertEqual(column.firstIndex(of: .tweaks), ipaIndex + 1, "Tweaks right under the IPA card: \(column)")
        // Tall enough that the Tweaks card is in view at either width.
        for size in [NSSize(width: 1200, height: 1000), NSSize(width: Metrics.windowMinWidth, height: 1000)] {
            let page = try await page(Fixture(app: Self.appLine(tweaks: ["a.deb", "b.deb", "c.deb"]),
                                              cached: AppDetailLayoutTests.cachedLine()),
                                      size: size, split: true)
            let window = page.hosted.window
            let nodes = try AccessibilityTree.nodes(in: window)
            func title(_ text: String) -> AccessibilityTree.Node? {
                nodes.first { $0.role == kAXStaticTextRole
                    && (($0.value as? String)?.caseInsensitiveCompare(text) == .orderedSame) }
            }
            let ipaTitle = try frame(title(AppDetailView.ipaTitle), "the IPA card's title at \(size)")
            let warning = try frame(try text(page, IPALine.warning), "the IPA card's warning at \(size)")
            let tweaksTitle = try frame(title(TweaksSection.title(count: 3)), "the Tweaks card's title at \(size)")
            let attach = try frame(try button(page, TweaksSection.attachLabel), "Attach… at \(size)")
            let card = try XCTUnwrap(Self.dropTargets(in: window).first, "the IPA card at \(size)")
            let right = window.frame.width - Metrics.paneGutter
            XCTAssertEqual(card.maxX, right, accuracy: 1, "the IPA card to the column's right edge at \(size): \(card)")
            XCTAssertGreaterThanOrEqual(card.width, window.frame.width - 360 - 2 * Metrics.paneGutter - 1,
                                        "the IPA card the column's width, whatever the sidebar's, at \(size): \(card)")
            XCTAssertEqual(tweaksTitle.minX, ipaTitle.minX, accuracy: 1, "one left edge at \(size)")
            XCTAssertEqual(attach.maxX - window.frame.minX, right - Metrics.cardPadding, accuracy: 2,
                           "the Tweaks card to the same right edge at \(size): \(attach)")
            XCTAssertGreaterThan(tweaksTitle.minY, warning.maxY, "Tweaks under the IPA card at \(size)")
        }
    }

    /// The real cards, as the page wraps them, one under the other at the
    /// default width and the narrowest: the IPA card first, each the full
    /// width, and the IPA card as tall as its own content, however long the
    /// Tweaks list under it runs.
    func test_the_real_ipa_card_keeps_its_own_height_over_a_long_tweaks_list() throws {
        let cached = CachedIPARecord(exists: true, app: "example", bundleId: "com.example.app", version: "4.1.0",
                                     filename: "com.example.app_4.1.0.ipa", path: "/nonexistent/x.ipa",
                                     sizeBytes: 86_200_000)
        let more = AppStoreMoreMenu(
            items: [.olderVersions, .getAgain, .checkAppStore], isDisabled: false, getBlocked: nil, appName: "Example+",
            storeVersion: "4.1.0", held: nil, onGetLatest: {}, onOlderVersions: {}, onGetAgain: {}, onCheck: {},
            confirmingGetAgain: .constant(false))
        let line = IPALine(cached: cached, storePart: "App Store: up to date", heldChip: "Held at 4.1.0",
                           onPick: { _ in }, onExport: {}, onSave: {}, more: more)
        let tweaks = TweaksSection(tweaks: TweaksSection.attachedTweaks((0..<12).map { "t\($0).deb" }, from: []),
                                   onAttach: {}, onDetach: { _ in })
        let ipa = VStack(alignment: .leading) { SectionTitle(text: AppDetailView.ipaTitle); IPACard(line: line) }
        for width in [Self.defaultInputsWidth, Self.narrowestInputsWidth] {
            let alone = try XCTUnwrap(frames(of: ipa.inputCard().probed("ipa"), width: width)["ipa"], "\(width)")
            let f = frames(of: VStack(alignment: .leading, spacing: Metrics.sectionGap) {
                ipa.droppableInputCard(isTargeted: .constant(false)) { _ in false }.probed("ipa")
                tweaks.inputCard().probed("tweaks")
            }, width: width)
            let card = try XCTUnwrap(f["ipa"], "\(width): \(f)")
            let tw = try XCTUnwrap(f["tweaks"], "\(width): \(f)")
            XCTAssertLessThanOrEqual(card.maxY + Metrics.sectionGap, tw.minY + 0.5, "the IPA first at \(width): \(f)")
            XCTAssertEqual(card.minX, 0, accuracy: 0.5, "\(width): \(f)")
            XCTAssertEqual(card.width, width, accuracy: 0.5, "the IPA card the full width at \(width): \(f)")
            XCTAssertEqual(tw.minX, 0, accuracy: 0.5, "\(width): \(f)")
            XCTAssertEqual(tw.width, width, accuracy: 0.5, "the Tweaks card the full width at \(width): \(f)")
            XCTAssertGreaterThan(tw.height, card.height, "premise: the list is the taller card at \(width): \(f)")
            XCTAssertEqual(card.height, alone.height, accuracy: 0.5,
                           "the IPA card as tall as its own content at \(width): \(card) alone \(alone)")
        }
    }

    // MARK: Review focus 1

    /// A long device name and a pathological reason, at the app's minimum
    /// window: the page fits, the whole reason is on it, and the header and
    /// Build & Install are still there. The name wraps, never cut short, and
    /// Build & Install's buttons go under it, above the status line.
    func test_build_card_wraps_long_device_names_and_reasons() async throws {
        let name = Self.longName
        let reason = "/Users/someone/Library/Application Support/"
            + String(repeating: "nested/", count: 30) + "payload.deb replaced"
        let size = NSSize(width: Metrics.windowMinWidth, height: Metrics.windowMinHeight)
        let page = try await page(Fixture(delivery: Self.staleDelivery(reasons: [reason]),
                                          cached: AppDetailLayoutTests.cachedLine(), devices: Self.phone(name: name)),
                                  size: size, split: true)
        XCTAssertEqual(page.config.deliveryStates["example"]?.kind, .stale, "premise: the reason reached the store")
        let host = try XCTUnwrap(page.hosted.window.contentView)
        XCTAssertLessThanOrEqual(host.bounds.height, size.height + 40,
                                 "the page demanded \(Int(host.bounds.height))pt of height: the header goes off the top")
        XCTAssertLessThanOrEqual(host.bounds.width, size.width + 2,
                                 "the page demanded \(Int(host.bounds.width))pt of width")
        let shown = try texts(page)
        XCTAssertTrue(shown.contains(reason), "the whole reason is on the page: \(shown)")
        XCTAssertTrue(shown.contains { $0.contains(name) }, "the whole name is on the page: \(shown)")
        let names = try buttonNames(page)
        XCTAssertTrue(names.contains("Build & Install"), "\(names)")
        XCTAssertTrue(names.contains("Edit App…"), "the header is still there: \(names)")

        // On the page: the line on more than one line, inside the window,
        // and the buttons under it, at the row's left, above the status.
        let line = try frame(try deviceLine(page, naming: name), "the device line")
        let status = try frame(try text(page, startingWith: DeliveryKind.stale.statusLabel), "the status line")
        let build = try frame(try button(page, "Build & Install"), "Build & Install")
        let window = page.hosted.window.frame
        XCTAssertGreaterThan(line.height, 1.8 * status.height, "the long name wraps: \(line), one line \(status)")
        XCTAssertLessThanOrEqual(line.maxX, window.maxX - Metrics.paneGutter - Metrics.cardPadding + 0.5,
                                 "the line inside the card: \(line) in \(window)")
        XCTAssertGreaterThanOrEqual(build.minY, line.maxY - 0.5, "the buttons under the line: \(line), \(build)")
        XCTAssertLessThan(build.minX, line.minX, "at the row's left, under the glyph: \(line), \(build)")
        XCTAssertLessThanOrEqual(build.maxY, status.minY + 0.5, "above the status line: \(build), \(status)")

        // The device line wraps in the card: at the card's width in the
        // narrowest window, a long name takes more lines than a short one.
        // The band (option A's bar) stays one line, its name cut short.
        let cardWidth = Self.narrowestInputsWidth - 2 * Metrics.cardPadding
        func height(_ name: String, inCard: Bool) -> CGFloat {
            let bar = BuildTargetBar(target: .device(name: name, mode: "LiveContainer"), onChange: {}, inCard: inCard)
            return laidOutForMeasurement(bar.frame(width: cardWidth), width: cardWidth, height: 600).root.fittingSize.height
        }
        XCTAssertGreaterThan(height(name, inCard: true), height("iPhone 15 Pro", inCard: true) + 10,
                             "the long name wraps onto more lines in the card")
        XCTAssertEqual(height(name, inCard: false), height("iPhone 15 Pro", inCard: false), accuracy: 0.5,
                       "the band keeps one line")
    }

    // MARK: Review focus 3

    /// An Apple TV app's link row: Build without installing, and no Build for
    /// this Mac, Get PlayCover or Open with JIT…. Replace IPA… stays, and no
    /// App Store part shows.
    func test_an_apple_tv_apps_link_row_has_no_build_for_this_mac() async throws {
        let page = try await page(Fixture(app: Self.appLine(delivery: "sideload", platform: "tvos"),
                                          cached: AppDetailLayoutTests.cachedLine(version: "1.0"),
                                          devices: Self.noDevices))
        let names = try buttonNames(page)
        XCTAssertTrue(names.contains(NoDeviceLine.buildLabel), "\(names)")
        XCTAssertTrue(names.contains(IPALine.replaceLabel), "\(names)")
        for gone in [MacBuildSection.buildLabel, MacBuildSection.getLabel, JITStore.buttonLabel,
                     AppStoreMoreMenu.name, AppStoreSourceRow.getLatestButton] {
            XCTAssertFalse(names.contains(gone), "\(gone) on an Apple TV app's page: \(names)")
        }
        let shown = try texts(page)
        XCTAssertTrue(shown.contains(NoDeviceLine.text(.tvos)), "\(shown)")
        XCTAssertFalse(shown.contains(MacBuildSection.missingMessage), "\(shown)")
        XCTAssertFalse(shown.contains { $0.contains("App Store:") }, "\(shown)")
    }

    // MARK: The IPA card takes a drop

    /// Where a view takes a dropped file, from its window's top left: the
    /// frame of each view AppKit hands drags to (SwiftUI gives every
    /// `.onDrop` one, registered for the dragged types).
    static func dropTargets(in window: NSWindow) -> [CGRect] {
        guard let root = window.contentView else { return [] }
        var found: [CGRect] = []
        func walk(_ view: NSView) {
            if !view.registeredDraggedTypes.isEmpty, view !== root {
                let frame = view.convert(view.bounds, to: root)
                found.append(root.isFlipped ? frame
                             : CGRect(x: frame.minX, y: root.bounds.height - frame.maxY,
                                      width: frame.width, height: frame.height))
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// The whole IPA card takes a dropped IPA (D§6.1 item 2: "the whole
    /// section accepts a dropped IPA"): the page's one drop target spans the
    /// column's full width, its padding included, and is as tall as the
    /// card's own content: a long Tweaks list under it changes nothing.
    func test_the_whole_ipa_card_takes_a_dropped_ipa() async throws {
        let width: CGFloat = 1100
        func target(tweaks: Int) async throws -> CGRect {
            let page = try await page(Fixture(app: Self.appLine(tweaks: (0..<tweaks).map { "t\($0).deb" }),
                                              cached: AppDetailLayoutTests.cachedLine()),
                                      size: NSSize(width: width, height: 1000), readsTree: false)
            let targets = Self.dropTargets(in: page.hosted.window)
            XCTAssertEqual(targets.count, 1, "one drop target on the page: \(targets)")
            return try XCTUnwrap(targets.first, "no drop target on the page")
        }
        let short = try await target(tweaks: 0)
        XCTAssertEqual(short.minX, Metrics.paneGutter, accuracy: 1,
                       "from the card's left edge, its padding included: \(short)")
        XCTAssertEqual(short.maxX, width - Metrics.paneGutter, accuracy: 1, "to the column's right edge: \(short)")
        let tall = try await target(tweaks: 6)
        XCTAssertEqual(tall.height, short.height, accuracy: 0.5,
                       "as tall as the card's content, six tweaks under it or none: \(short) then \(tall)")
        XCTAssertEqual(tall.width, short.width, accuracy: 0.5, "\(short) then \(tall)")
    }

    /// The card's drop target is the card: its frame, padding included, over
    /// a taller card under it.
    func test_an_input_card_that_takes_drops_takes_them_on_all_of_it() throws {
        let width = Self.defaultInputsWidth
        let height: CGFloat = 600
        let column = VStack(spacing: Metrics.sectionGap) {
            Text("4.1.0").droppableInputCard(isTargeted: .constant(false)) { _ in false }.probed("ipa")
            Self.probe("tweaks", height: 300)
        }
        let log = ProbeLog()
        let laid = laidOutForMeasurement(
            ProbeHost(log: log, content: column.frame(width: width, height: height, alignment: .top)),
            width: width, height: height)
        let deadline = Date().addingTimeInterval(0.2)
        while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        laid.root.layoutSubtreeIfNeeded()
        let card = try XCTUnwrap(log.frames["ipa"], "\(log.frames)")
        XCTAssertEqual(card.width, width, accuracy: 0.5, "premise: the card is the column's width")
        XCTAssertLessThan(card.height, 60, "the card is as tall as what it holds: \(card)")
        let targets = Self.dropTargets(in: laid.window)
        XCTAssertEqual(targets.count, 1, "\(targets)")
        let target = try XCTUnwrap(targets.first)
        for (got, want, edge) in [(target.minX, card.minX, "left"), (target.maxX, card.maxX, "right"),
                                  (target.minY, card.minY, "top"), (target.maxY, card.maxY, "bottom")] {
            XCTAssertEqual(got, want, accuracy: 0.5, "the drop target's \(edge) edge is the card's: \(target) vs \(card)")
        }
    }

    // MARK: The IPA card

    /// B's IPA card: the version on its own, "86.2 MB · App Store: up to
    /// date" under it with the file in its tooltip, the four buttons, then
    /// the warning.
    func test_the_ipa_card_shows_the_version_then_the_size_and_app_store() async throws {
        let page = try await page(Fixture(
            cached: AppDetailLayoutTests.cachedLine(),
            appStoreCheck: AppDetailLayoutTests.storeCheck(store: "4.1.0", cached: "4.1.0", update: false)
        ))
        let shown = try texts(page)
        XCTAssertTrue(shown.contains("4.1.0"), "the version, on its own: \(shown)")
        let found = try text(page, "86.2 MB · App Store: up to date")
        let detail = try XCTUnwrap(found, "under it: \(shown)")
        XCTAssertTrue(detail.help?.contains("com.example.app_4.1.0.ipa") == true, "\(detail.help ?? "")")
        let names = try buttonNames(page)
        for button in [IPALine.replaceLabel, AppDetailView.exportLabel, SaveIPA.label, AppStoreMoreMenu.name] {
            XCTAssertTrue(names.contains(button), "\(button): \(names)")
        }
        XCTAssertTrue(shown.contains(IPALine.warning), "\(shown)")
        XCTAssertTrue(shown.contains { $0.caseInsensitiveCompare(AppDetailView.ipaTitle) == .orderedSame },
                      "the card's title is IPA: \(shown)")
        XCTAssertFalse(shown.contains { $0.localizedCaseInsensitiveContains("Source IPA") }, "\(shown)")

        // The words under the version are the IPA line's, after it.
        let cached = CachedIPARecord(exists: true, app: "example", bundleId: "com.example.app", version: "4.1.0",
                                     filename: "com.example.app_4.1.0.ipa", path: "/x.ipa", sizeBytes: 86_200_000)
        XCTAssertEqual(IPACard.detail(cached, storePart: "App Store: up to date"), "86.2 MB · App Store: up to date")
        XCTAssertEqual(IPACard.detail(cached, storePart: nil), "86.2 MB", "an Apple TV app's: no App Store part")
        XCTAssertEqual(IPALine.summary(cached, storePart: "App Store: up to date"),
                       "4.1.0 · " + IPACard.detail(cached, storePart: "App Store: up to date"))
    }
}

// MARK: - Probes

/// The frames probes report, by name.
private struct ProbeFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// What `ProbeHost` heard last.
private final class ProbeLog {
    var frames: [String: CGRect] = [:]
}

private let probeSpace = "AppPageLayoutBTests.probes"

/// The root of a probed layout: the coordinates probes report in, and
/// where their reports land.
private struct ProbeHost<Content: View>: View {
    let log: ProbeLog
    let content: Content
    var body: some View {
        content
            .coordinateSpace(name: probeSpace)
            .onPreferenceChange(ProbeFrames.self) { log.frames = $0 }
    }
}

private extension View {
    /// Report this view's frame, by `name`, to the `ProbeHost` above it.
    func probed(_ name: String) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: ProbeFrames.self, value: [name: geometry.frame(in: .named(probeSpace))])
        })
    }
}

/// An app page that reads `example`'s record from the list each time it's
/// drawn, as `ContentView` does: a change to its config redraws the page.
private struct LivePage: View {
    @ObservedObject var config: ConfigStore
    let make: (AppRecord) -> AppDetailView

    var body: some View {
        if let app = config.apps.first(where: { $0.name == "example" }) { make(app) }
    }
}
