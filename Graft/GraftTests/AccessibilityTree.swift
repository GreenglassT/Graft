import ApplicationServices
import AppKit
import XCTest

/// A hosted window's accessibility tree, read the way VoiceOver reads it.
///
/// `NSHostingView.accessibilityChildren()` comes back empty in-process, so
/// asking AppKit sees nothing. The Accessibility API sees it: an
/// `AXUIElement` for this very process. It needs no Accessibility permission
/// for one's own process (measured with `AXIsProcessTrusted()` false).
///
/// **Every query runs on the main thread, synchronously, as a real assistive
/// app is answered.** For this process's own pid, `AXUIElementCopyAttributeValue`
/// calls AppKit's accessibility code directly, on the thread that asks; no
/// message goes anywhere. Measured 2026-12-08: a view's `accessibilityRole()`,
/// `accessibilityValue()` and `accessibilityChildren()` ran on the main
/// thread for a query made there, with no run loop turning, and came back in
/// milliseconds; asked from a GCD worker, they ran on that worker. Reads from
/// a background thread run SwiftUI and AppKit off the main thread: 888
/// "Updating ObservedObject from background threads" warnings in one full
/// run, the autolayout engine changed off the main thread, and a sidebar
/// `List` that stopped making row views (2.6's C9, whose first "fix" came
/// from that). `AccessibilityMainThreadTests` keeps them on the main thread.
///
/// `press(_:)` runs the control's action inside the call, on the main
/// thread, for an AppKit `NSButton` and a SwiftUI `Button` alike (measured),
/// as a click does. An action that starts a modal session (`runModal`, a
/// modal `NSAlert`, an open or save panel run modally) would not return
/// until that session ends, and nothing in a test ends it: don't press one.
///
/// A query that doesn't come back can't be timed out from the main thread
/// it holds, and `AXUIElementSetMessagingTimeout` doesn't reach it: with
/// 0.5 s set on the element, the application and the system-wide element, a
/// value that took 2 s to answer came back, successfully, after 2 s. So each
/// query runs under `watchdog`: past `watchdogLimit` it stops the test host
/// with a "Fatal error" naming the query. Measured with a value that took
/// 90 s: xcodebuild listed that test under "Failing tests:", ended the run
/// as failed and ran the rest in a new host, but its "Executed …" lines
/// don't count the crash, so read the list.
///
/// Shared by `AccessibilityTests` (every control has a name) and by tests that
/// need to know a line of text is on screen, which a hosted SwiftUI view offers
/// no other way to ask.
@MainActor
enum AccessibilityTree {
    struct Node {
        let role: String
        let subrole: String?
        let title: String?
        let description: String?
        let value: Any?
        /// `AXEnabled`, nil for an element that does not report it.
        let enabled: Bool?
        /// `AXHelp`: what AppKit shows as the tooltip, set by `.help(_:)`.
        let help: String?
        /// `AXIdentifier`. A SwiftUI control labeled with an image alone
        /// carries its SF Symbol's name here ("trash"), whatever its label.
        let identifier: String?
        let element: AXUIElement

        var name: String {
            [description, title].compactMap { $0 }
                .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        }
    }

    /// One attribute of `element`, or nil. Asked only inside `watchdog`.
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    /// `node`'s frame on screen, as the Accessibility API gives it: top-left
    /// based, on the primary screen. Nil when it reports no position or size.
    static func frame(of node: Node) -> CGRect? {
        watchdog("the frame of \(node.role) \(node.name)") {
            guard let position = attribute(node.element, kAXPositionAttribute),
                  let size = attribute(node.element, kAXSizeAttribute),
                  CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
            else { return nil }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return CGRect(origin: origin, size: extent)
        }
    }

    /// `node`'s `AXPlaceholderValue`: a text field's placeholder.
    static func placeholder(of node: Node) -> String? {
        watchdog("the placeholder of \(node.role) \(node.name)") {
            attribute(node.element, kAXPlaceholderValueAttribute) as? String
        }
    }

    /// The actions `node` offers (`AXPress`, `AXShowMenu`, …).
    static func actionNames(of node: Node) -> [String] {
        watchdog("the actions of \(node.role) \(node.name)") {
            var names: CFArray?
            guard AXUIElementCopyActionNames(node.element, &names) == .success else { return [] }
            return (names as? [String]) ?? []
        }
    }

    /// How long a query may hold the main thread before `watchdog` stops
    /// the test host. A window's walk takes milliseconds; the background
    /// reads this replaced allowed 10 s, and no run needed it.
    private static let watchdogLimit: TimeInterval = 60

    /// Run `body`, a query, on the main thread, and stop the test host if
    /// it hasn't come back within `watchdogLimit`.
    ///
    /// The main thread is the one stuck, so nothing on it can fail the
    /// test, and the only other end is XCTest's own allowance: 10 minutes,
    /// and only on a run with `-test-timeouts-enabled`. A GCD worker can't
    /// unstick the query either, but it can say which query it was and end
    /// the host.
    private static func watchdog<T>(_ what: String, _ body: () throws -> T) rethrows -> T {
        let limit = watchdogLimit
        let message = "AccessibilityTree: \(what) did not come back within \(Int(limit))s on the main "
            + "thread: an action that runs a modal session, or a tree that stopped answering"
        let alarm = DispatchWorkItem { fatalError(message) }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + limit, execute: alarm)
        defer { alarm.cancel() }
        return try body()
    }

    /// **Call first in every test that reads the tree, before hosting
    /// anything.** Throws `XCTSkip` when macOS is not serving this process's
    /// tree (see `nodes(in:)` for when it does), asked with a throwaway
    /// window (`served`).
    ///
    /// A skip is reported as one only when it leaves the test method itself.
    /// Thrown from inside an `XCTAssert…` or `XCTUnwrap` argument, XCTest
    /// catches it there and records "threw error" — a failure — and a test
    /// that skips only once it has hosted a window has already started that
    /// window's work, and paid for it. Asking here, up front, avoids both:
    /// the test skips in its first line, having built nothing.
    static func requireServed() throws {
        try requireServed(&served, probe: probe, wait: pumpRunLoop)
    }

    /// `requireServed()`, with what it remembers, how it asks and how it
    /// waits between asks passed in: `AccessibilityProbeTests` runs it with
    /// stand-ins, needing no tree.
    static func requireServed(
        _ memory: inout ServedMemory, probe: () -> Bool, wait: (TimeInterval) -> Void
    ) throws {
        guard memory.ask(probe: probe, wait: wait) else { throw notServed }
    }

    /// Whether macOS serves this process's tree, remembered only once it is.
    ///
    /// "Not served" is never remembered. In the 2.2 full-suite runs, one
    /// miss at the first on-screen test, remembered, skipped all 109 of
    /// them, though the tree was served a moment later. So a miss is asked
    /// again `tries` times in all, `pause` apart, and asked again at the
    /// next test. A Mac that never serves the tree costs about a second per
    /// on-screen test, which is the price of not losing a whole run to one
    /// miss.
    struct ServedMemory {
        let tries: Int
        let pause: TimeInterval
        private var served = false

        init(tries: Int, pause: TimeInterval) {
            self.tries = tries
            self.pause = pause
        }

        /// What `requireServed()` uses: three asks, half a second apart.
        static let standard = ServedMemory(tries: 3, pause: 0.5)

        /// The tree may have gone (`nodes(in:)` found its window missing):
        /// ask again next time.
        mutating func forget() { served = false }

        /// Whether the tree is served: remembered, or `probe` asked up to
        /// `tries` times with `wait(pause)` between asks.
        mutating func ask(probe: () -> Bool, wait: (TimeInterval) -> Void) -> Bool {
            if served { return true }
            for attempt in 0..<tries {
                if attempt > 0 { wait(pause) }
                if probe() {
                    served = true
                    return true
                }
            }
            return false
        }
    }

    private static var served = ServedMemory.standard

    /// Let the main run loop turn for `seconds`, between asks, so a window
    /// just ordered in has time to reach the screen.
    private static func pumpRunLoop(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private static var notServed: XCTSkip {
        XCTSkip(
            "macOS is not serving this process's accessibility tree (no assistive "
                + "client has talked to it), so there is nothing to measure"
        )
    }

    /// `GRAFT_TESTS_PRETEND_NO_AX` in the test host's environment —
    /// `TEST_RUNNER_GRAFT_TESTS_PRETEND_NO_AX=1` on the `xcodebuild test`
    /// line — makes every window read as missing from the tree, which is what
    /// macOS not serving it looks like. So the skip path can be run on a Mac
    /// whose tree *is* served: every test that reads it should skip, after
    /// `ServedMemory`'s brief asks, and none should fail.
    private static let pretendNotServed =
        ProcessInfo.processInfo.environment["GRAFT_TESTS_PRETEND_NO_AX"] != nil

    /// Whether a window of this process's, on screen, is in its tree.
    private static func probe() -> Bool {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 80, height: 40),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        return element(of: window) != nil
    }

    /// `window` as the Accessibility API sees it, or nil when it is not in
    /// the tree.
    private static func element(of window: NSWindow) -> AXUIElement? {
        if pretendNotServed { return nil }
        let identifier = "graft-a11y-\(UUID().uuidString)"
        window.setAccessibilityIdentifier(identifier)
        return watchdog("finding a window in the tree") {
            let app = AXUIElementCreateApplication(getpid())
            let windows = (attribute(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            return windows.first { (attribute($0, kAXIdentifierAttribute) as? String) == identifier }
        }
    }

    /// Every element in `window`'s tree, minus the scroll bars AppKit draws.
    ///
    /// **Throws `XCTSkip` when macOS is not serving this process's tree.** The
    /// Accessibility API answers for an app's own windows only once its
    /// accessibility server is running, and macOS starts that server when an
    /// assistive client — VoiceOver, Accessibility Inspector, System Events —
    /// has talked to the app. Until then every window comes back titled with
    /// the app's name, without its identifier and without its content.
    /// Measured 2026-11-18: these tests passed for half an hour after such a
    /// client had touched Graft, then saw only that stand-in; a trusted client
    /// polling the test host brought the real tree back. Nothing in-process
    /// was found that starts the server — `AXEnhancedUserInterface` and
    /// `AXManualAccessibility` are refused (-25208, -25205), and activating the
    /// app does not do it.
    ///
    /// So a run without that condition has nothing to measure, and says so as
    /// a skip rather than as a failure about the app. **Read the skip count:**
    /// a green suite with these skipped did not check a single label.
    ///
    /// Tests call `requireServed()` before hosting anything, and that is what
    /// a skip normally comes from. This one is for the server going away
    /// mid-run, which has been seen. When the window is missing it forgets
    /// that the tree was served and asks again with a fresh window
    /// (`requireServed()`), so a tree that has gone skips this test, and
    /// each later one asks again rather than skipping on a remembered miss;
    /// and when the tree is still served, the skip says it is this window
    /// that is missing — one not in front, which the tree is not served for
    /// (`SetupTests.frontWindow`).
    static func nodes(in window: NSWindow) throws -> [Node] {
        guard let target = element(of: window) else {
            served.forget()
            try requireServed()
            throw XCTSkip(
                "macOS is serving this process's accessibility tree, but not for this "
                    + "window — it is not in front"
            )
        }
        var nodes: [Node] = []
        func walk(_ element: AXUIElement, depth: Int) {
            guard depth < 60 else { return }
            let role = attribute(element, kAXRoleAttribute) as? String ?? ""
            if role == kAXScrollBarRole { return }
            nodes.append(Node(
                role: role,
                subrole: attribute(element, kAXSubroleAttribute) as? String,
                title: attribute(element, kAXTitleAttribute) as? String,
                description: attribute(element, kAXDescriptionAttribute) as? String,
                value: attribute(element, kAXValueAttribute),
                enabled: (attribute(element, kAXEnabledAttribute) as? NSNumber)?.boolValue,
                help: attribute(element, kAXHelpAttribute) as? String,
                identifier: attribute(element, kAXIdentifierAttribute) as? String,
                element: element
            ))
            for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                walk(child, depth: depth + 1)
            }
        }
        watchdog("reading a window's tree") { walk(target, depth: 0) }
        return nodes
    }

    /// `AXPress` on `node`, on the main thread: the control's action runs
    /// inside this call, as it would for a click. Never on a control whose
    /// action runs a modal session (see the type's comment).
    static func press(_ node: Node) {
        let status = watchdog("AXPress on \(node.role) \(node.name)") {
            AXUIElementPerformAction(node.element, kAXPressAction as CFString)
        }
        XCTAssertEqual(status.rawValue, AXError.success.rawValue, "AXPress on \(node.role) \(node.name)")
    }

    /// Every static text's value in `window`, for "is this line on screen".
    static func texts(in window: NSWindow) throws -> [String] {
        try nodes(in: window).filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
    }
}
