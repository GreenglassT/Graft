import ApplicationServices
import SwiftUI
import XCTest
@testable import Graft

/// The window a `hosted(_:width:)` render lives in, and the size it settled
/// on — handed back together because a caller needs both: the window to send
/// `click(at:in:)` into, the size to aim a coordinate at.
struct Hosted {
    let window: NSWindow
    let size: NSSize
}

/// A window-based click, dispatched through `window`'s own event pipeline
/// rather than simulated at the SwiftUI level — the only way to prove a
/// `Button` actually receives what a real click sends it. SwiftUI has no API
/// for "is this pixel inside some view's hit region"; AppKit's own
/// `sendEvent(_:)` does the real hit-testing a click depends on, the same
/// path a physical mouse takes.
///
/// `NSEvent.mouseEvent(location:)` is in the window's *base* coordinate
/// system, which is unflipped (origin bottom-left) — `NSHostingView`'s own
/// view coordinate space is flipped (origin top-left), and those are two
/// different things. A caller aiming at a control's flipped-space frame
/// without converting it will click nowhere and get no error saying why (see
/// `DeviceDecryptSectionTests` for where this was measured, not assumed,
/// after a first attempt did exactly that).
///
/// **It leaves no mouse-down as the app's current event.** A click into a
/// SwiftUI `List` row makes its mouse-down `NSApp.currentEvent` (the very
/// event sent here), and the mouse-up, sent the same way past the app's
/// event queue, never takes its place; a click outside a `List` leaves the
/// current event as it was. Measured 2026-12-09. SwiftUI's hit test of
/// a `List` row follows the current mouse-down's location: while it names
/// another point, a button under the click isn't hit, and the click falls
/// to the list, which takes it as a row click. The button's action never
/// runs. So one test's click in a sidebar stopped the next test's click on
/// a button in its own sidebar
/// (`AppUpdateViewsTests.test_with_the_switch_off_the_sidebar_offers_check_for_updates_now`
/// after `test_while_update_waits_the_chip_opens_the_page_only`): nothing
/// took a real event off the app's queue between the two. In the app a
/// real mouse-up goes through that queue and replaces it. So when the
/// current event is one sent here, an application-defined event is made
/// current in its place (`clearCurrentEvent`).
@MainActor
func click(at point: NSPoint, in window: NSWindow) {
    var sent: [NSEvent] = []
    for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
        guard let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
        ) else { continue }
        sent.append(event)
        window.sendEvent(event)
    }
    if let current = NSApp.currentEvent, sent.contains(where: { $0 === current }) {
        clearCurrentEvent()
    }
}

/// Make an application-defined event `NSApp.currentEvent`, as the app's
/// event loop would: posted to the front of its queue, then taken off it
/// unsent. No hit test reads one as a click.
@MainActor
private func clearCurrentEvent() {
    guard let event = NSEvent.otherEvent(
        with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0
    ) else { return }
    NSApp.postEvent(event, atStart: true)
    _ = NSApp.nextEvent(matching: .applicationDefined, until: Date(timeIntervalSinceNow: 1),
                        inMode: .default, dequeue: true)
}

/// Click the button the accessibility tree names `name`, through the
/// window's own event pipeline: the hit-testing a real click goes through,
/// which `AccessibilityTree.press` skips.
///
/// Here rather than in `SetupTests`, where it was written, once a second test
/// (`StoppedBuildPaneTests`) needed it — the fate of `click(at:in:)` above is
/// what a second private copy turns into.
///
/// `role` widens it to another control a click presses: `kAXCheckBoxRole`
/// for a checkbox `Toggle` (Set Up LiveContainer's "I imported the
/// certificate").
@MainActor
func clickButton(named name: String, in window: NSWindow, role: String = kAXButtonRole) throws {
    let nodes = try AccessibilityTree.nodes(in: window)
    let button = try XCTUnwrap(
        nodes.first { $0.role == role && $0.name == name }, "no \(name) (\(role))"
    )
    let onScreen = try XCTUnwrap(AccessibilityTree.frame(of: button), "\(name) has no frame")
    // The accessibility frame is top-left based on the primary screen;
    // the window's frame and its base coordinates are bottom-left based.
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    let point = NSPoint(
        x: onScreen.midX - window.frame.minX,
        y: (primaryHeight - onScreen.midY) - window.frame.minY
    )
    click(at: point, in: window)
}

/// Scroll the button the accessibility tree names `name` into view in the
/// scroll view that holds it, as a person would before clicking it: Edit
/// App's form scrolls (`EditAppSheet.formMaxHeight`), so a row's button can
/// sit below its fold, where a click lands on nothing. (SwiftUI's form
/// answers AXScrollToVisible without scrolling.)
@MainActor
func scrollIntoView(button name: String, in box: Hosted) throws {
    func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }
    let nodes = try AccessibilityTree.nodes(in: box.window)
    let node = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name }, "no \(name)")
    let onScreen = try XCTUnwrap(AccessibilityTree.frame(of: node), "\(name) has no frame")
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    let inWindow = NSPoint(x: onScreen.midX - box.window.frame.minX,
                           y: (primaryHeight - onScreen.midY) - box.window.frame.minY)
    var scrolled = false
    for scrollView in views(in: box.window.contentView).compactMap({ $0 as? NSScrollView }) {
        guard let document = scrollView.documentView else { continue }
        let point = document.convert(inWindow, from: nil)
        guard document.bounds.contains(point) else { continue }
        scrolled = document.scrollToVisible(NSRect(x: point.x, y: point.y - 40, width: 1, height: 80)) || scrolled
    }
    XCTAssertTrue(scrolled, "no scroll view held \(name)")
    settle(box, seconds: 0.2)
}

/// Renders `view` at a fixed width and its own natural height — sized
/// exactly to its content (`fittingSize`, not a size picked by hand), so
/// there is no slack left for SwiftUI's default placement rules to hide a
/// click target inside. A window taller or wider than its content leaves a
/// real, unanswered question — does the row's content top-align or center in
/// the extra space? — that a hand-picked coordinate could get wrong
/// silently; sizing to the content removes the question rather than guessing
/// the answer.
///
/// Retains the window for the caller's use of it: an `NSWindow` released
/// mid-test takes its view tree, and any click sent to it, along.
///
/// `makeKeyAndOrderFront` is not cosmetic here — it is the difference
/// between a click that reaches a `Button` and one that reaches nothing.
/// Measured directly: with `window.sendEvent(_:)` alone (no key window), a
/// sweep of every point across a `.configured` tile's full bounds registered
/// zero taps; ordering the window key first, the identical sweep hit on
/// every single point. AppKit's own event routing evidently declines to
/// dispatch to a view whose window has never been made key, headless or not.
///
/// **Ordered in with no window animation** (`animationBehavior = .none`), for
/// all three helpers here. The default open animation is an
/// `_NSWindowTransformAnimation` that AppKit runs threaded: half a second of
/// `-[NSAnimation _runBlocking]` on a GCD worker, per window, every time one
/// is ordered front. On a run where those never finished (2026-11-18, macOS
/// not serving the accessibility tree) each one kept its worker for good, and
/// the suite orders ~70 windows in: a sample of the hung test host showed 65
/// workers parked there, which is the pool. From then on nothing that needs a
/// worker ran — `CLIRunner`'s pipe readers never started, so the next test
/// awaiting a subprocess (`SetupTests.test_checks_that_could_not_run_do_not_
/// hold_up_setup`) hung for 40+ minutes, and the test before it waited 30s on
/// an accessibility query that could not be scheduled. A test window has no
/// reason to animate, so it doesn't.
///
/// One shared copy, after four independent files arrived at a byte-identical
/// `click(at:in:)` and three of four arrived at this same `hosted(_:width:)`
/// — the fourth (`AddAppSheetPrefillTests`) had already dropped the `width`
/// parameter in favour of a hardcoded 480, a real drift after one file's
/// worth of independent maintenance, and the predicted cost of four copies
/// realized. `internal`, not `private`: every test file that calls this is
/// in the same `GraftTests` target, so no import is needed.
@MainActor
func hosted<V: View>(_ view: V, width: CGFloat) -> Hosted {
    let host = NSHostingView(rootView: view.frame(width: width))
    // A generous first proposal purely to measure: `fittingSize` asks
    // SwiftUI for its own ideal size, and a height too small to begin with
    // would have this reporting its own constraint back.
    host.frame = NSRect(x: 0, y: 0, width: width, height: 2000)
    host.layoutSubtreeIfNeeded()
    let size = host.fittingSize
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: size.width, height: size.height),
        styleMask: [.titled], backing: .buffered, defer: false
    )
    window.animationBehavior = .none
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: size.width, height: size.height)
    host.layoutSubtreeIfNeeded()
    window.makeKeyAndOrderFront(nil)
    HostedWindows.track(window)
    window.displayIfNeeded()
    return Hosted(window: window, size: size)
}

/// The third hosting mode: a render at a **size you name**, for a view that
/// has no height of its own to report.
///
/// `hosted(_:width:)` above asks SwiftUI for `fittingSize`, which is the right
/// question for a card or a row and the wrong one for a pane built around a
/// `List` — a `List` reports no intrinsic height, so that helper would hand
/// back a window with no room to realize a row in and every row-count
/// assertion would read zero. Sized to the window minimum by default, which is
/// the smallest shape the app can actually be in.
///
/// Does not settle: an observation-driven render (a store loaded *after* the
/// pane is on screen, which is the order production runs in) needs `settle`
/// below afterward, and a static one does not.
@MainActor
func hosted<V: View>(
    _ view: V,
    size: NSSize = NSSize(width: Metrics.windowMinWidth, height: Metrics.windowMinHeight)
) -> Hosted {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(
        contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false
    )
    // No open animation: see `hosted(_:width:)`.
    window.animationBehavior = .none
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    HostedWindows.track(window)
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    return Hosted(window: window, size: size)
}

// MARK: - A table pane in the default window

/// A pane of rows with an action on each, read in a hosted window as wide
/// as the pane would be in the app's default window: every row's action
/// whole inside it, no sideways scrolling, and a name too long for its
/// column cut at its end on one line, whole in its tooltip. Repos' and
/// Builds' tables are both read this way.
@MainActor
enum PaneFit {
    /// The pane's width in the window's minimum width (900), beside the
    /// sidebar at its usual 260 and at its narrowest 220.
    static let defaultWidths: [CGFloat] = [Metrics.windowMinWidth - 260, Metrics.windowMinWidth - 220]

    /// The pane's width in the window's minimum width beside the sidebar at
    /// its widest, 360 (`ContentView`): the narrowest a pane gets.
    static let widestSidebarWidth: CGFloat = Metrics.windowMinWidth - 360

    /// `box` resized live to `width`, at the window's minimum height, and
    /// settled: as a dragged sidebar or window edge resizes a pane.
    static func resized(_ box: Hosted, to width: CGFloat) -> Hosted {
        let size = NSSize(width: width, height: Metrics.windowMinHeight)
        box.window.setContentSize(size)
        let resized = Hosted(window: box.window, size: size)
        settle(resized)
        return resized
    }

    /// The pane's left and right edges on screen, as the accessibility tree
    /// gives frames: the hosted window's content is the pane.
    static func edges(of box: Hosted) -> ClosedRange<CGFloat> {
        let left = box.window.frame.minX
        return left...(left + box.size.width)
    }

    /// Every button or menu named `name` lies inside the pane, from edge to
    /// edge. Returns their frames.
    @discardableResult
    static func assertInside(_ name: String, in nodes: [AccessibilityTree.Node], of box: Hosted,
                             file: StaticString = #filePath, line: UInt = #line) -> [CGRect] {
        let pane = edges(of: box)
        let controls = [kAXButtonRole, kAXMenuButtonRole, kAXPopUpButtonRole] as [String]
        let frames = nodes.filter { controls.contains($0.role) && $0.name == name }
            .compactMap { AccessibilityTree.frame(of: $0) }
        for frame in frames {
            XCTAssertGreaterThanOrEqual(frame.minX, pane.lowerBound - 0.5,
                                        "\(name) starts left of the pane: \(frame) in \(pane)", file: file, line: line)
            XCTAssertLessThanOrEqual(frame.maxX, pane.upperBound + 0.5,
                                     "\(name) runs past the pane's right edge: \(frame) in \(pane)",
                                     file: file, line: line)
        }
        return frames
    }

    /// The `NSTableView` behind the pane's `Table` with a column titled
    /// `column`: in Repos the repo list, a `List`, is a table too, and the
    /// first one a walk finds.
    static func table(withColumn column: String, in box: Hosted) -> NSTableView? {
        func all(_ view: NSView) -> [NSTableView] {
            ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(all)
        }
        return box.window.contentView.flatMap { all($0).first { $0.tableColumns.contains { $0.title == column } } }
    }

    /// The table with a column titled `column` scrolls up and down only:
    /// its rows are no wider than the room the pane gives them.
    static func assertNoSidewaysScrolling(in box: Hosted, column: String,
                                          file: StaticString = #filePath, line: UInt = #line) throws {
        let found = try XCTUnwrap(table(withColumn: column, in: box), "no table with \(column)", file: file, line: line)
        let scroll = try XCTUnwrap(found.enclosingScrollView, "the table isn't in a scroll view", file: file, line: line)
        let rows = scroll.documentView?.frame.width ?? .infinity
        let room = scroll.contentView.bounds.width
        XCTAssertLessThanOrEqual(rows, room + 0.5,
                                 "the rows are \(rows) pt wide in \(room) pt: they scroll sideways",
                                 file: file, line: line)
    }

    /// The static text reading `name` is one line, cut short of its whole
    /// width in `font`, inside the pane, with `name` as its tooltip.
    static func assertCut(_ name: String, font: NSFont, in nodes: [AccessibilityTree.Node], of box: Hosted,
                          file: StaticString = #filePath, line: UInt = #line) throws {
        let matching = nodes.filter { $0.role == kAXStaticTextRole && ($0.value as? String) == name }
        let node = try XCTUnwrap(matching.first, "no \(name)", file: file, line: line)
        XCTAssertEqual(node.help, name, "its tooltip", file: file, line: line)
        let read = AccessibilityTree.frame(of: node)
        let frame = try XCTUnwrap(read, "\(name) has no frame", file: file, line: line)
        let whole = (name as NSString).size(withAttributes: [.font: font]).width
        XCTAssertLessThan(frame.width, whole - 1, "cut short: \(frame.width) of \(whole) pt", file: file, line: line)
        let oneLine = NSLayoutManager().defaultLineHeight(for: font)
        XCTAssertLessThan(frame.height, oneLine * 1.5, "one line (\(oneLine) pt): \(frame)", file: file, line: line)
        let pane = edges(of: box)
        XCTAssertLessThanOrEqual(frame.maxX, pane.upperBound + 0.5, "inside the pane: \(frame) in \(pane)",
                                 file: file, line: line)
    }
}

/// Every window `hosted(...)` put on screen, taken down when the test that
/// made it ends: its sheets and alerts ended, ordered out, and its view
/// dropped so whatever the view started (a hosted `ContentView`'s `.task`s,
/// a store's polling) ends too. Then every other window the test left: a
/// sheet or an alert no window holds any more, and any window still on
/// screen (`putAway`).
///
/// `hosted` has to order its window front, since the accessibility tree is
/// served only for a window in front and a synthetic click needs a key
/// window, and nothing took one down: the suite left some 70 open on the
/// screen, and on 2026-11-24 its new Intel gating tests took the test host
/// to 99 windows on the owner's screen mid-run. No test uses a window made by
/// another test, so each goes when its own test does. A test that takes its
/// windows down sooner (`takeDown`) loses nothing.
@MainActor
enum HostedWindows {
    private static var open: [NSWindow] = []
    /// The app's windows, by number, as the running test started: any other
    /// window when it ends is one the test left. Taken as the test starts,
    /// or for the run's first test as it tracks its first window, when the
    /// observer is registered. Nil between tests.
    private static var atStart: Set<Int>?

    /// Registered once, on the first window: XCTest calls it on the main
    /// thread as each test case starts, and as each finishes, after its
    /// teardown.
    private static let observer: Observer = {
        let observer = Observer()
        XCTestObservationCenter.shared.addTestObserver(observer)
        return observer
    }()

    static func track(_ window: NSWindow) {
        _ = observer
        if atStart == nil {
            atStart = Set(NSApp.windows.map(\.windowNumber)).subtracting([window.windowNumber])
        }
        open.append(window)
    }

    /// Each window's sheets and alerts end first, the one over a sheet
    /// before the sheet: ordered out with its window, a sheet stays
    /// attached, and the window, the sheet and any alert over either
    /// outlive the test, out of sight. A test ends its own as it goes;
    /// these are what one leaves when it stops before its `endSheet` (a
    /// failed assertion), or never ends a sheet its view opened. Then what
    /// the test left beside them (`putAway`).
    static func takeDownAll() {
        for window in open {
            endSheets(over: window)
            window.orderOut(nil)
            window.contentView = nil
        }
        open.removeAll()
        if let atStart { putAway(windowsBut: atStart) }
        atStart = nil
    }

    /// Ends every sheet over `window`, and every sheet over each of those,
    /// the topmost first. Each sheet once: one AppKit hasn't let go of by
    /// the time it's asked again is left.
    private static func endSheets(over window: NSWindow) {
        var ended: Set<ObjectIdentifier> = []
        while let sheet = window.attachedSheet, ended.insert(ObjectIdentifier(sheet)).inserted {
            endSheets(over: sheet)
            window.endSheet(sheet)
            sheet.orderOut(nil)
        }
    }

    /// The windows a test left that aren't in `kept`, the app's windows as
    /// it started. A sheet, and a panel (an alert) still on screen, is ended
    /// if a window still holds it, ordered out and closed: SwiftUI keeps a
    /// sheet's window, its view and what that view holds, once the window it
    /// was over is taken down. Measured 2026-12-10: Edit App's sheet from the
    /// sidebar (`AppPageLayoutBTests`) and Re-install's question
    /// (`ReinstallConfirmationTests`) each left one, with no parent, to the
    /// next test. Any other window still on screen is ordered out. One the
    /// system made and keeps out of sight, such as a text field's input
    /// window or the menus' own, is left as it is. The run loop then turns,
    /// half a second at most, until the closed ones are gone.
    private static func putAway(windowsBut kept: Set<Int>) {
        final class Gone { weak var window: NSWindow? }
        var closed: [Gone] = []
        for window in NSApp.windows where !kept.contains(window.windowNumber) {
            if window.isSheet || (window is NSPanel && window.isVisible) {
                window.sheetParent?.endSheet(window)
                window.orderOut(nil)
                // Its owners release it: AppKit releasing it as well, on
                // close, is a release too many.
                window.isReleasedWhenClosed = false
                window.close()
                let gone = Gone()
                gone.window = window
                closed.append(gone)
            } else if window.parent == nil, window.isVisible {
                window.orderOut(nil)
            }
        }
        let deadline = Date().addingTimeInterval(0.5)
        while closed.contains(where: { $0.window != nil }), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    final class Observer: NSObject, XCTestObservation {
        func testCaseWillStart(_ testCase: XCTestCase) {
            MainActor.assumeIsolated {
                HostedWindows.atStart = Set(NSApp.windows.map(\.windowNumber))
            }
        }

        func testCaseDidFinish(_ testCase: XCTestCase) {
            MainActor.assumeIsolated { HostedWindows.takeDownAll() }
        }
    }
}

/// `box`'s window made key again, for a pixel read of a filled button,
/// once a probe has shown a prominent button draws its tint (the test host
/// is the active app). A prominent button draws its tint only in the key
/// window, and hosting the probe took key from `box`'s. Skips the test,
/// saying so, when the window can't be made key.
@MainActor
func makeKeyForDrawing(_ box: Hosted, _ what: String) throws {
    box.window.makeKeyAndOrderFront(nil)
    settle(box, seconds: 0.2)
    guard box.window.isKeyWindow else {
        throw XCTSkip("\(what)'s window couldn't be made key again after the probe "
                      + "(key: \(NSApp.keyWindow?.title ?? "none")), so its fill can't be seen")
    }
}

/// Give SwiftUI a chance to apply an observation and lay the result out.
///
/// A store written to while a view is on screen publishes on the next
/// main-queue turn, so a synchronous `layoutSubtreeIfNeeded` alone measures
/// the view as it was *before* the change — the trap this exists to avoid.
/// Pumping the run loop, rather than sleeping, is what lets that turn happen
/// at all on the main actor.
@MainActor
func settle(_ hosted: Hosted, seconds: TimeInterval = 0.4) {
    let root = hosted.window.contentView
    root?.layoutSubtreeIfNeeded()
    hosted.window.displayIfNeeded()
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    root?.layoutSubtreeIfNeeded()
    hosted.window.displayIfNeeded()
}

/// The `NSTableView` a SwiftUI `List` is drawn by, found by walking the view
/// tree.
///
/// `numberOfRows` on it counts a rendered `List`'s rows without the
/// accessibility tree. A `List` cell is a single `NSView` whose SwiftUI
/// contents create no child views to walk, and its `accessibilityChildren()`
/// comes back nil, so a cell's text is read through the Accessibility API
/// (`AccessibilityTree`), on the main thread: measured 2026-12-08, that read
/// both cells of a two-row `List`. An earlier note here had the same query
/// from the main thread return -25208; with the tree served, it doesn't.
///
/// One definition, after four independent copies of this same six-line walk
/// arrived in this target. `SidebarDeviceLayoutTests.listTable` is now a
/// one-line forwarder — it takes that file's own private `Hosted` type, which
/// is not this one — and the two other copies are gone.
///
/// Named `backingTableView` rather than `tableView`: an `XCTestCase` is an
/// `NSObject`, and a bare `tableView(in:)` at file scope loses to an AppKit
/// instance method of that name inside a test class ("use of 'tableView'
/// refers to instance method rather than global function"). Measured, not
/// guessed — it is what the first version of this compiled to.
@MainActor
func backingTableView(in view: NSView?) -> NSTableView? {
    guard let view else { return nil }
    if let table = view as? NSTableView { return table }
    for sub in view.subviews {
        if let found = backingTableView(in: sub) { return found }
    }
    return nil
}

@MainActor
func backingTableView(in hosted: Hosted) -> NSTableView? {
    backingTableView(in: hosted.window.contentView)
}

/// A view hosted at a fixed content size for **measurement**, not for clicking.
///
/// Distinct from `Hosted` above, and the difference is not cosmetic. That one
/// calls `makeKeyAndOrderFront` because a synthetic click is ignored by a
/// non-key window; this one deliberately does not, because a layout
/// measurement has no reason to steal focus from whatever is running the
/// suite. It is also `.resizable`, since some of these cases resize the window
/// to probe a breakpoint.
struct HostedLayout {
    let root: NSView
    /// The window's content size, captured **before** layout. Never
    /// `root.bounds`: `NSHostingView` grows to fit content that demands more
    /// than it was given, so measuring against the host moves the reference
    /// edge along with the defect, and a view that overflows its column
    /// measures as fitting perfectly.
    let contentWidth: CGFloat
    let contentHeight: CGFloat
    /// Retains the window for the lifetime of the measurement; an NSWindow
    /// released mid-test takes its view tree with it.
    let window: NSWindow
}

/// Host `view` at exactly `width` × `height`, lay it out, and hand back the
/// pieces a layout assertion needs.
///
/// Three test files built this identically — `SidebarDeviceLayoutTests`,
/// `DeviceDetailLayoutTests` and `WindowLayoutTests` — each with its own
/// private `Hosted` struct and the same eleven lines after
/// `NSHostingView(rootView:)`. Only the view being hosted ever differed. The
/// duplicated part includes the comment above about not measuring against
/// `root.bounds`, which is the one thing here that is easy to get wrong and
/// was therefore the worst thing to keep three copies of.
@MainActor
func laidOutForMeasurement<V: View>(
    _ view: V, width: CGFloat, height: CGFloat
) -> HostedLayout {
    let host = NSHostingView(rootView: view)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: width, height: height),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false
    )
    // Not ordered in here, but a caller may (`AccessibilityTests`); no open
    // animation if it does — see `hosted(_:width:)`.
    window.animationBehavior = .none
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    return HostedLayout(
        root: host, contentWidth: width, contentHeight: height, window: window
    )
}

/// What `click(at:in:)` leaves behind.
@MainActor
final class ClickHarnessTests: XCTestCase {
    /// Counts a button's presses.
    private final class Presses {
        var count = 0
    }

    /// A click on a button in a `List` row runs it and leaves no mouse-down
    /// as the app's current event, so a click on a button in another
    /// window's `List`, at another point, runs too.
    func test_a_click_in_a_list_leaves_no_mouse_down_to_stop_the_next_click() throws {
        try AccessibilityTree.requireServed()
        let first = Presses()
        let second = Presses()
        let size = NSSize(width: 300, height: 240)
        let one = hosted(List { Button("First") { first.count += 1 }; Text("Below") }, size: size)
        settle(one)

        try clickButton(named: "First", in: one.window)

        XCTAssertEqual(first.count, 1, "premise: the click ran the button")
        let current = NSApp.currentEvent
        let said = current.map(String.init(describing:)) ?? "none"
        XCTAssertNotEqual(current?.type.rawValue, NSEvent.EventType.leftMouseDown.rawValue,
                          "the click left its mouse-down as the app's current event: \(said)")
        takeDown(one)

        let two = hosted(List { Text("Above"); Text("Above"); Text("Above"); Button("Second") { second.count += 1 } },
                         size: size)
        settle(two)
        try clickButton(named: "Second", in: two.window)

        XCTAssertEqual(second.count, 1, "the next window's click fell to its list")
    }

    /// Holds a window until it hears it close, as SwiftUI holds a sheet's
    /// window, its view and what that view holds. Unchecked: the close, and
    /// so the notification, comes on the main thread, where it's made.
    private final class HeldUntilClosed: @unchecked Sendable {
        var window: NSWindow?
        private var token: NSObjectProtocol?

        init(_ window: NSWindow) {
            self.window = window
            token = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: nil
            ) { [weak self] _ in self?.window = nil }
        }

        deinit { token.map(NotificationCenter.default.removeObserver) }
    }

    /// A test that stops before its own `endSheet` (a failed assertion,
    /// say) leaves a sheet, an alert over that sheet, and an alert over
    /// another window; and one whose sheet ended leaves the sheet's window,
    /// with no parent, held until it closes, as SwiftUI leaves one. Taking
    /// its windows down ends all three and closes the fourth, so no window
    /// of its outlives it.
    func test_taking_the_windows_down_ends_their_sheets_and_alerts() {
        func described(_ windows: [NSWindow]) -> [String] {
            windows.map { "\(type(of: $0)) '\($0.title)' visible \($0.isVisible) sheet \($0.isSheet)" }
        }
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        var held: HeldUntilClosed?
        autoreleasepool {
            let size = NSSize(width: 360, height: 240)
            let one = hosted(Text("Example"), size: size)
            let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled],
                                 backing: .buffered, defer: false)
            one.window.beginSheet(sheet, completionHandler: nil)
            let overSheet = NSAlert()
            overSheet.messageText = "Example failure."
            overSheet.beginSheetModal(for: sheet, completionHandler: nil)
            let two = hosted(Text("Example"), size: size)
            let alert = NSAlert()
            alert.messageText = "Example failure."
            alert.beginSheetModal(for: two.window, completionHandler: nil)
            let three = hosted(Text("Example"), size: size)
            let detached = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled],
                                    backing: .buffered, defer: false)
            detached.isReleasedWhenClosed = false
            detached.contentView = NSHostingView(rootView: Text("Example sheet"))
            three.window.beginSheet(detached, completionHandler: nil)
            three.window.endSheet(detached)
            held = HeldUntilClosed(detached)
            XCTAssertTrue(one.window.attachedSheet === sheet, "premise: the sheet is up")
            XCTAssertNotNil(sheet.attachedSheet, "premise: the alert is up over the sheet")
            XCTAssertNotNil(two.window.attachedSheet, "premise: the alert is up")
            XCTAssertTrue(detached.isSheet && detached.sheetParent == nil && three.window.attachedSheet == nil,
                          "premise: the ended sheet's window is held with no parent")
            // Here the test stops: it ends none of the first three.
        }

        autoreleasepool { HostedWindows.takeDownAll() }
        XCTAssertNil(held?.window, "the ended sheet's window wasn't closed")

        func left() -> [NSWindow] { NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) } }
        let deadline = Date().addingTimeInterval(2)
        while !left().isEmpty, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(described(left()), [], "windows the test made outlived it")
    }
}
