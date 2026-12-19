import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// Add App's Search mode: what picking a result sends, the Get offer, the
/// sentences for each state, and that Search is where the sheet opens.
@MainActor
final class AddAppSearchTests: XCTestCase {
    private static func result(price: Double? = 0, formatted: String? = "Free",
                               configuredAs: String? = nil,
                               bundleId: String = "com.example.app") -> AppStoreSearchResult {
        AppStoreSearchResult(
            trackId: 100000001, bundleId: bundleId, name: "Example Pro", developer: "Dev",
            version: "2.1", price: price, formattedPrice: formatted, currency: "USD",
            artworkUrl: nil, iconPath: nil, configuredAs: configuredAs
        )
    }

    private static func resultLine(_ n: Int, configuredAs: String? = nil) -> String {
        let added = configuredAs.map { #""\#($0)""# } ?? "null"
        return #"{"type":"appstore-search-result","track_id":10000000\#(n),"bundle_id":"com.example.app\#(n)","name":"Example \#(n)","developer":"Dev \#(n)","version":"\#(n).0","price":0,"formatted_price":"Free","currency":"USD","artwork_url":null,"icon_path":null,"configured_as":\#(added)}"#
    }

    private static func endLine(_ term: String, count: Int, country: String) -> String {
        #"{"type":"appstore-search-end","term":"\#(term)","country":"\#(country)","count":\#(count)}"#
    }

    /// A CLI that answers Add App (`app-added`), the reload after it (`--list`),
    /// and a get, which only logs its argv.
    private static let addScript = """
    case " $* " in
      *" --add-app-manual "*)
        printf '%s\\n' '{"type":"app-added","name":"example_pro","bundle_id":"com.example.app","display_name":"Example Pro","delivery":"livecontainer"}'
        exit 0 ;;
      *" --list "*) exit 0 ;;
      *" --appstore-get "*) exit 0 ;;
    esac
    """

    // MARK: the mode

    func test_search_is_the_first_mode_and_where_the_sheet_opens() {
        XCTAssertEqual(AddAppSheet.Mode.allCases.map(\.rawValue), ["Search", "From IPA", "From URL", "Manual"])
        XCTAssertEqual(AddAppSheet.defaultMode, .search)
    }

    func test_the_sheet_opens_with_search_selected() throws {
        try AccessibilityTree.requireServed()
        let config = ConfigStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/usr/bin/true")), notify: { _ in })
        let box = hosted(AddAppSheet(store: config, appStore: AppStoreStore(runner: config.runner, shell: NoAdminShell())), width: 480)
        settle(box)
        let modes = try AccessibilityTree.nodes(in: box.window).filter {
            $0.role == kAXRadioButtonRole && AddAppSheet.Mode.allCases.map(\.rawValue).contains($0.name)
        }
        XCTAssertEqual(modes.count, 4, "premise: the mode picker's four segments")
        let selected = modes.first { ($0.value as? NSNumber)?.boolValue == true }?.name
        XCTAssertEqual(selected, "Search")
    }

    // MARK: what picking sends

    /// The same add path a URL or a hand-filled form takes: the store's name as
    /// key and display name, its bundle id, the delivery picker's choice, and
    /// the store it was found in. The CLI side (tests/test_cli_appstore_search.py,
    /// tests/test_store_country.py) pins that this is the very entry `--add-app`
    /// writes from that store's URL.
    func test_picking_a_result_adds_it_by_bundle_id_with_its_store_name() async throws {
        let cli = try ScriptCLI(Self.addScript, test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())

        let added = try await AddAppSheet.add(
            .search(Self.result(), country: "GB", delivery: .livecontainer, getAfterAdd: false),
            store: config, appStore: appStore
        )

        XCTAssertEqual(added, "example_pro")
        XCTAssertEqual(cli.argv().first,
            "--json --add-app-manual --name Example Pro --bundle-id com.example.app --delivery livecontainer --display-name Example Pro --store-country GB")
    }

    /// No store known: nothing is sent, and the CLI asks the US store as before.
    func test_a_result_with_no_store_sends_no_store_country() async throws {
        let cli = try ScriptCLI(Self.addScript, test: self)

        _ = try await AddAppSheet.add(
            .search(Self.result(), country: nil, delivery: .livecontainer, getAfterAdd: false),
            store: ConfigStore(runner: cli.runner, notify: { _ in }), appStore: AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        )

        XCTAssertEqual(cli.argv().first,
            "--json --add-app-manual --name Example Pro --bundle-id com.example.app --delivery livecontainer --display-name Example Pro")
    }

    /// A row clicked in the old list while a newer search runs belongs to the
    /// store that list came from, whatever the newer search ends in (review
    /// part 5, findings 6 and 26). The store used to be read off the state on
    /// screen at Add, and a newer search ending in no results dropped it.
    func test_a_pick_made_while_a_new_search_runs_keeps_its_own_store() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI("""
        case "$*" in
          *"--appstore-search=example --country"*)
            printf '%s\\n' '\(Self.resultLine(1))' '\(Self.endLine("example", count: 1, country: "GB"))' ;;
          *) sleep 2; printf '%s\\n' '\(Self.endLine("examplexq", count: 0, country: "US"))' ;;
        esac
        """, test: self)
        // The picker on DE, and the list from GB: the pick is the list's store.
        let search = AppStoreSearchStore(runner: cli.runner, debounce: .milliseconds(50), region: { "DE" })
        let box = FormBox()
        let hosted = hosted(FormHarness(search: search, box: box), width: 440)
        search.update(term: "example")
        await eventually({ !search.isSearching && search.state != .idle }, timeout: 10, "the GB results")
        settle(hosted)

        search.update(term: "examplexq")
        await eventually({ cli.argv().count == 2 }, timeout: 10, "premise: the newer search's CLI is running")
        try clickButton(named: "Example 1, Dev 1, Free", in: hosted.window)
        await eventually({ !search.isSearching }, timeout: 10, "the newer search to end")

        XCTAssertEqual(search.state, .noResults(term: "examplexq", country: "US"), "premise")
        XCTAssertEqual(box.picked?.result.bundleId, "com.example.app1")
        XCTAssertEqual(box.picked?.country, "GB")
    }

    func test_get_after_add_starts_a_get_for_the_new_app() async throws {
        let cli = try ScriptCLI(Self.addScript, test: self)
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())

        _ = try await AddAppSheet.add(
            .search(Self.result(), country: "US", delivery: .livecontainer, getAfterAdd: true),
            store: ConfigStore(runner: cli.runner, notify: { _ in }), appStore: appStore
        )
        await eventually { cli.argv().contains { $0.contains("--appstore-get") } }

        XCTAssertTrue(cli.argv().contains("--json --appstore-get --app example_pro"), "\(cli.argv())")
    }

    func test_without_get_after_add_nothing_is_downloaded() async throws {
        let cli = try ScriptCLI(Self.addScript, test: self)
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())

        _ = try await AddAppSheet.add(
            .search(Self.result(), country: "US", delivery: .livecontainer, getAfterAdd: false),
            store: ConfigStore(runner: cli.runner, notify: { _ in }), appStore: appStore
        )
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertFalse(cli.argv().contains { $0.contains("--appstore-get") }, "\(cli.argv())")
        XCTAssertFalse(appStore.isBusy("example_pro"))
    }

    // MARK: the Get offer

    private func status(ready: Bool) -> AppStoreStatusRecord {
        AppStoreStatusRecord(
            ipatool: .init(path: "/i", present: true, version: "2.8.0", signedIn: ready, warning: nil),
            unfairplay: .init(path: "/u", present: true, version: "v0.4.0", enrolled: true, modelDir: "/m"),
            setupCommands: []
        )
    }

    func test_the_get_offer_needs_both_tools_ready() {
        XCTAssertEqual(AddAppSheet.getOffer(status: status(ready: true), hasLoaded: true), .ready)
        XCTAssertEqual(AddAppSheet.getOffer(status: status(ready: false), hasLoaded: true), .notReady)
        XCTAssertEqual(AddAppSheet.getOffer(status: nil, hasLoaded: true), .notReady, "a failed status load")
        XCTAssertEqual(AddAppSheet.getOffer(status: nil, hasLoaded: false), .checking)
        XCTAssertEqual(AddAppSheet.getOffer(status: nil, hasLoaded: false, timedOut: true), .timedOut)
        XCTAssertEqual(AddAppSheet.getOffer(status: status(ready: true), hasLoaded: true, timedOut: true), .ready)
    }

    func test_a_free_result_gets_by_default_and_a_paid_one_does_not() {
        XCTAssertTrue(AddAppSheet.getsAfterAddingByDefault(Self.result()))
        XCTAssertFalse(AddAppSheet.getsAfterAddingByDefault(Self.result(price: 4.99, formatted: "$4.99")))
    }

    // MARK: the status, asked only when a pick needs it

    /// Opening Add App and typing never runs `--appstore-status`, which runs
    /// `ipatool auth info` and reads the keychain. Only a pick that could be
    /// got asks it.
    func test_the_status_is_asked_only_once_a_pick_could_be_got() {
        XCTAssertFalse(AddAppSheet.wantsStatus(mode: .search, picked: nil), "the sheet opening, typing")
        XCTAssertTrue(AddAppSheet.wantsStatus(mode: .search, picked: Self.result()))
        XCTAssertFalse(AddAppSheet.wantsStatus(mode: .url, picked: Self.result()))
        XCTAssertFalse(AddAppSheet.wantsStatus(mode: .search, picked: Self.result(configuredAs: "example")))
        XCTAssertFalse(AddAppSheet.wantsStatus(mode: .search, picked: Self.result(bundleId: "com.apple.example")))
    }

    func test_opening_the_sheet_and_searching_runs_no_status_and_a_pick_does() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI("""
        case "$*" in
          *"--appstore-search="*)
            printf '%s\\n' '\(Self.resultLine(1))' '\(Self.endLine("example", count: 1, country: "US"))' ;;
          *) exit 0 ;;
        esac
        """, test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let hosted = hosted(AddAppSheet(store: config, appStore: appStore), width: 480)
        settle(hosted, seconds: 1)
        appStore.search.update(term: "example")
        await eventually({ !appStore.search.isSearching && appStore.search.state != .idle }, timeout: 10,
                         "the results")
        settle(hosted, seconds: 1)

        XCTAssertFalse(cli.argv().contains { $0.contains("--appstore-status") }, "\(cli.argv())")

        try clickButton(named: "Example 1, Dev 1, Free", in: hosted.window)
        await eventually({ cli.argv().contains { $0.contains("--appstore-status") } }, timeout: 10,
                         "the status, once a result that could be got is picked")
    }

    func test_a_status_that_doesnt_answer_in_time_is_given_up_and_records_nothing() async throws {
        let cli = try ScriptCLI("sleep 20", test: self)
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())

        let started = Date()
        let timedOut = await AddAppSheet.loadStatus(appStore, timeout: .milliseconds(300))

        XCTAssertTrue(timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertFalse(appStore.hasLoadedStatus, "Settings › App Store still loads it fresh")
        XCTAssertLessThanOrEqual(AddAppSheet.statusTimeout, .seconds(10))
    }

    func test_a_status_that_answers_is_not_a_timeout() async throws {
        let cli = try ScriptCLI("exit 0", test: self)
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())

        let timedOut = await AddAppSheet.loadStatus(appStore, timeout: .seconds(10))

        XCTAssertFalse(timedOut)
        XCTAssertTrue(appStore.hasLoadedStatus)
    }

    // MARK: Apple's own apps, and a price the store didn't give

    func test_apples_own_app_offers_no_get_and_says_why() {
        let apple = Self.result(bundleId: "com.apple.example")
        XCTAssertFalse(AddAppSheet.offersGet(apple))
        XCTAssertFalse(AddAppSheet.getsAfterAddingByDefault(apple))
        XCTAssertTrue(AddAppSheet.offersGet(Self.result(bundleId: "com.applesoft.example")))
        XCTAssertEqual(AppStoreSearchForm.applesOwn,
                       "Built-in Apple app: only Apple can sign it, so Graft can't download or build it.")
    }

    /// The CLI's table and the app agree: no number is "price unknown",
    /// never "Free", and a get of it is never pre-checked.
    func test_a_missing_price_is_price_unknown_never_free() throws {
        let unknown = Self.result(price: nil, formatted: "Free")
        XCTAssertEqual(unknown.acquisition, .unknown)
        XCTAssertEqual(AppStoreSearchForm.price(unknown), "Price unknown")
        XCTAssertFalse(AddAppSheet.getsAfterAddingByDefault(unknown))
        XCTAssertEqual(AppStoreSearchForm.ownershipNote(unknown),
                       "Price unknown. Graft downloads only apps your Apple ID owns.")
    }

    // MARK: VoiceOver and the keyboard

    /// A result already in Graft has the device page's Installed apps chip,
    /// by the one constant both draw (D§5.4), and says it to VoiceOver.
    func test_a_result_already_in_graft_has_the_device_pages_in_graft_chip() throws {
        XCTAssertEqual(AppStoreSearchForm.inGraftLabel, "In Graft")
        XCTAssertEqual(AppStoreSearchForm.inGraftLabel, DeviceAppTile.configuredChipLabel, "one text for both chips")
        let line = Self.resultLine(1, configuredAs: "example")
        guard case let .appStoreSearchResult(result)? = line.buildEvents().first else {
            return XCTFail("fixture did not decode: \(line)")
        }
        XCTAssertEqual(AppStoreSearchForm.rowLabel(result), "Example 1, Dev 1, Free, In Graft")
    }

    func test_a_rows_label_says_in_graft_and_the_picked_row_says_selected() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI(
            "printf '%s\\n' '\(Self.resultLine(1, configuredAs: "example"))' '\(Self.resultLine(2))' '\(Self.endLine("example", count: 2, country: "US"))'",
            test: self
        )
        let search = AppStoreSearchStore(runner: cli.runner, debounce: .milliseconds(50), region: { "US" })
        let box = FormBox()
        let hosted = hosted(FormHarness(search: search, box: box), width: 440)
        search.update(term: "example")
        await eventually({ !search.isSearching && search.state != .idle }, timeout: 10, "the results")
        settle(hosted)

        try clickButton(named: "Example 2, Dev 2, Free", in: hosted.window)
        settle(hosted)

        let rows = try AccessibilityTree.nodes(in: hosted.window).filter {
            $0.role == kAXButtonRole && $0.name.hasPrefix("Example ")
        }
        XCTAssertEqual(rows.map(\.name), ["Example 1, Dev 1, Free, In Graft", "Example 2, Dev 2, Free"])
        XCTAssertEqual(rows.map { $0.value as? String }, ["", AppStoreSearchForm.selectedValue])
    }

    /// The picked result has the app's selection fill, as a selected
    /// sidebar row has, where the others have none: a pick shows at a
    /// glance, beside its Selected value for VoiceOver.
    func test_the_picked_result_has_the_selection_fill() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI(
            "printf '%s\\n' '\(Self.resultLine(1))' '\(Self.resultLine(2))' '\(Self.endLine("example", count: 2, country: "US"))'",
            test: self
        )
        let search = AppStoreSearchStore(runner: cli.runner, debounce: .milliseconds(50), region: { "US" })
        let hosted = hosted(FormHarness(search: search, box: FormBox()), width: 440)
        search.update(term: "example")
        await eventually({ !search.isSearching && search.state != .idle }, timeout: 10, "the results")
        settle(hosted)
        try clickButton(named: "Example 2, Dev 2, Free", in: hosted.window)
        settle(hosted)

        let fill = try AppPageLayoutBTests.drawn(Palette.accentSelect)
        let nodes = try AccessibilityTree.nodes(in: hosted.window)
        func fillOf(_ name: String) throws -> NSColor {
            let row = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name }, name)
            let frame = try XCTUnwrap(AccessibilityTree.frame(of: row), "\(name) has no frame")
            let content = try XCTUnwrap(hosted.window.contentView)
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            // Inside the row's left padding, clear of its icon and words.
            let onScreen = NSRect(x: frame.minX + 3, y: screenHeight - frame.midY - 1, width: 2, height: 2)
            let rect = content.convert(hosted.window.convertFromScreen(onScreen), from: nil)
            let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: rect))
            content.cacheDisplay(in: rect, to: picture)
            return try XCTUnwrap(picture.colorAt(x: picture.pixelsWide / 2, y: picture.pixelsHigh / 2)?
                .usingColorSpace(.sRGB), "no pixel in \(name)")
        }
        let picked = try fillOf("Example 2, Dev 2, Free")
        let other = try fillOf("Example 1, Dev 1, Free")
        XCTAssertTrue(AppPageLayoutBTests.same(picked, fill), "the picked result's fill is the selection's: \(picked)")
        XCTAssertFalse(AppPageLayoutBTests.same(other, fill), "the other's isn't: \(other)")
        XCTAssertEqual(AppStoreSearchForm.rowFill(picked: true), Palette.accentSelect)
        XCTAssertEqual(AppStoreSearchForm.priceColor(Self.result(), picked: true), Palette.onAccentMuted,
                       "the price reads on the fill")
    }

    /// Holds a test window's toolbar delegate: one item, so the toolbar is
    /// as tall as Graft's window's. Remove Graft's Data's test uses it too.
    final class OneItemToolbar: NSObject, NSToolbarDelegate {
        let id = NSToolbarItem.Identifier("AddAppSearchTests.add")
        func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [id] }
        func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [id] }
        func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                     willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Add App"
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add App")
            return item
        }
    }

    /// Add App over a window as Graft's opens for a new user, 900 × 612,
    /// and over one at its smallest, 560 tall, its content under a toolbar:
    /// in Search's tallest state (five results showing and one picked, with
    /// its details and the Get offer) and in From IPA's tallest for a new
    /// app, the sheet's title and its footer's buttons are inside the
    /// window. Search's list between them scrolls.
    func test_add_app_fits_a_612_pt_and_a_560_pt_window_with_its_footer_inside() async throws {
        try AccessibilityTree.requireServed()
        for height in [612, Metrics.windowMinHeight] {
            try await assertSearchFits(height: height)
            try await assertFromIPAFits(height: height)
        }
    }

    /// `sheet` over a window `height` tall and 900 wide, as Graft's, its
    /// content under a one-item toolbar, then a second's settling unless
    /// `settles` is false. Taken down when the test ends.
    private func addAppInWindow<Sheet: View>(height: CGFloat, settles: Bool = true,
                                             _ sheet: @escaping () -> Sheet) async throws
        -> (box: Hosted, sheet: NSWindow) {
        let toolbar = OneItemToolbar()
        let size = NSSize(width: Metrics.windowMinWidth, height: height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        let bar = NSToolbar(identifier: "AddAppSearchTests.toolbar")
        bar.delegate = toolbar
        window.toolbar = bar
        window.toolbarStyle = .unified
        window.contentView = NSHostingView(rootView: Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            .sheet(isPresented: .constant(true), content: sheet))
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        HostedWindows.track(window)
        addTeardownBlock { withExtendedLifetime(toolbar) {} }
        let box = Hosted(window: window, size: size)
        await eventually({ window.attachedSheet != nil }, "Add App didn't open over the \(Int(height))-pt window")
        let attached = try XCTUnwrap(window.attachedSheet)
        if settles { settle(box, seconds: 1) }
        return (box, attached)
    }

    /// The sheet, its title and its footer's `buttons` inside `box`'s
    /// window, and the title and the buttons inside the sheet too: a sheet
    /// that didn't grow to its content draws them past its own edges. With
    /// `margin`, the sheet is as tall as what it shows: that much above the
    /// title and under each button, where a sheet sized for a shorter form
    /// has less and one sized for a taller form has more.
    private func assertInside(_ box: Hosted, sheet: NSWindow, title: String = "Add App", buttons: [String],
                              margin: CGFloat? = nil, _ what: String) throws {
        let window = box.window
        let height = Int(box.size.height)
        let nodes = try AccessibilityTree.nodes(in: window)
        XCTAssertGreaterThanOrEqual(window.frame.maxY - sheet.frame.maxY, 50,
                                    "premise: the sheet starts under a toolbar, as over Graft's window: "
                                    + "\(sheet.frame) in \(window.frame)")
        XCTAssertGreaterThanOrEqual(sheet.frame.minY, window.frame.minY - 0.5,
                                    "\(what): the sheet inside the \(height)-pt window: \(sheet.frame) in \(window.frame)")
        // The tree's frames are top-left based on the primary screen.
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let windowTop = screenHeight - window.frame.maxY
        let windowBottom = screenHeight - window.frame.minY
        let sheetTop = screenHeight - sheet.frame.maxY
        let sheetBottom = screenHeight - sheet.frame.minY
        for name in buttons {
            let button = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name },
                                       "\(what): no \(name): \(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
            let read = AccessibilityTree.frame(of: button)
            let frame = try XCTUnwrap(read, "\(what): \(name) has no frame")
            XCTAssertLessThanOrEqual(frame.maxY, windowBottom,
                                     "\(what): \(name) inside the \(height)-pt window: \(frame), bottom \(windowBottom)")
            XCTAssertLessThanOrEqual(frame.maxY, sheetBottom,
                                     "\(what): \(name) inside the sheet in the \(height)-pt window: \(frame), "
                                     + "the sheet's bottom \(sheetBottom)")
            if let margin {
                XCTAssertEqual(sheetBottom - frame.maxY, margin, accuracy: 3,
                               "\(what): the sheet's margin under \(name) in the \(height)-pt window, "
                               + "the sheet as tall as what it shows: \(frame), the sheet's bottom \(sheetBottom)")
            }
        }
        let titleNode = try XCTUnwrap(
            nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == title }, "\(what): no title"
        )
        let read = AccessibilityTree.frame(of: titleNode)
        let titleFrame = try XCTUnwrap(read, "\(what): the title has no frame")
        XCTAssertGreaterThanOrEqual(titleFrame.minY, windowTop,
                                    "\(what): the title inside the \(height)-pt window: \(titleFrame)")
        XCTAssertGreaterThanOrEqual(titleFrame.minY, sheetTop,
                                    "\(what): the title inside the sheet in the \(height)-pt window: \(titleFrame), "
                                    + "the sheet's top \(sheetTop)")
        if let margin {
            XCTAssertEqual(titleFrame.minY - sheetTop, margin, accuracy: 3,
                           "\(what): the sheet's margin above the title in the \(height)-pt window, "
                           + "the sheet as tall as what it shows: \(titleFrame), the sheet's top \(sheetTop)")
        }
    }

    /// The sheet's scroll views whose content is taller than they are.
    private func scrolling(in sheet: NSWindow) -> [NSScrollView] {
        (sheet.contentView.map { views(in: $0) } ?? []).compactMap { $0 as? NSScrollView }
            .filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1 }
    }

    /// `--appstore-status` for a signed-in, set-up App Store: Get is offered.
    private static let signedInStatus = #"{"type":"appstore-status","ipatool":{"path":"/ipatool","present":true,"version":"2.8.0","signed_in":true,"warning":null,"email":"someone@example.com","legacy_signin":false,"source":"bundled"},"unfairplay":{"path":"/unfairplay","present":true,"version":"v0.4.0","enrolled":true,"model_dir":"/model"},"setup_commands":[]}"#

    /// Add App's Search picture lists `ScreenshotTests.addAppSearchResultCount`
    /// results, and with the first picked the middle, which has Version,
    /// Delivery and the download toggle in it, is no taller than its cap: none
    /// of it scrolls out of the picture.
    func test_the_search_picture_keeps_version_delivery_and_download_under_the_cap() async throws {
        try AccessibilityTree.requireServed()
        let count = ScreenshotTests.addAppSearchResultCount
        let lines = (1...count).map { "'\(Self.resultLine($0))'" }.joined(separator: " ")
        let cli = try ScriptCLI("""
        case "$*" in
          *"--appstore-search="*) printf '%s\\n' \(lines) '\(Self.endLine("example", count: count, country: "US"))' ;;
          *"--appstore-status"*) printf '%s\\n' '\(Self.signedInStatus)' ;;
          *) exit 0 ;;
        esac
        """, test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let (box, sheet) = try await addAppInWindow(height: 612) { AddAppSheet(store: config, appStore: appStore) }
        appStore.search.update(term: "example")
        await eventually({ !appStore.search.isSearching && appStore.search.state != .idle }, timeout: 10, "the results")
        settle(box, seconds: 1)
        let pick = try XCTUnwrap(try AccessibilityTree.nodes(in: box.window).first {
            $0.role == kAXButtonRole && $0.name == "Example 1, Dev 1, Free"
        }, "no result to pick")
        AccessibilityTree.press(pick)
        await eventually({ appStore.hasLoadedStatus }, timeout: 10, "the App Store status for Get")
        settle(box, seconds: 1.5)

        let nodes = try AccessibilityTree.nodes(in: box.window)
        let texts = nodes.flatMap { [$0.name, $0.value as? String ?? ""] }
        XCTAssertTrue(texts.contains("Delivery"), "premise: Delivery is in the picked form")
        XCTAssertTrue(texts.contains { $0.hasPrefix("Version 1.0") }, "the Version line is there")
        XCTAssertTrue(texts.contains(AddAppSheet.getToggleLabel), "the download toggle is there")
        XCTAssertTrue(scrolling(in: sheet).isEmpty,
                      "the middle fits under its \(AddAppSheet.middleMaxHeight(withBanner: false)) pt cap with "
                      + "\(count) results, so nothing scrolls out of the picture: "
                      + "\(scrolling(in: sheet).map { $0.documentView?.frame.height ?? 0 })")
        box.window.endSheet(sheet)
    }

    private func assertSearchFits(height: CGFloat) async throws {
        let lines = (1...6).map { "'\(Self.resultLine($0))'" }.joined(separator: " ")
        let cli = try ScriptCLI("""
        case "$*" in
          *"--appstore-search="*) printf '%s\\n' \(lines) '\(Self.endLine("example", count: 6, country: "US"))' ;;
          *) exit 0 ;;
        esac
        """, test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let (box, sheet) = try await addAppInWindow(height: height) { AddAppSheet(store: config, appStore: appStore) }
        appStore.search.update(term: "example")
        await eventually({ !appStore.search.isSearching && appStore.search.state != .idle }, timeout: 10, "the results")
        settle(box, seconds: 1)
        let results = try AccessibilityTree.nodes(in: box.window)
        let pick = try XCTUnwrap(results.first { $0.role == kAXButtonRole && $0.name == "Example 2, Dev 2, Free" },
                                 "no result to pick")
        AccessibilityTree.press(pick)
        settle(box, seconds: 1.5)

        let nodes = try AccessibilityTree.nodes(in: box.window)
        let picked = nodes.first { $0.name == "Example 2, Dev 2, Free" }?.value as? String
        XCTAssertEqual(picked, AppStoreSearchForm.selectedValue,
                       "premise: a result is picked in the \(Int(height))-pt window")
        try assertInside(box, sheet: sheet, buttons: ["Cancel", "Add"], "Search with a pick")
        let scrolls = scrolling(in: sheet)
        XCTAssertFalse(scrolls.isEmpty, "Search's middle scrolls in the \(Int(height))-pt window, "
                       + "holding what's past the room")
        box.window.endSheet(sheet)
    }

    /// From IPA with a file read for an app not in Graft, its tallest: the
    /// file names no app, so a note says the bundle ID is the name, and it's
    /// encrypted on an Intel Mac, so a note says so and another that Graft
    /// adds the app without the file. Read as a dropped file is, once the
    /// sheet is up: the CLI answers after a second.
    private func assertFromIPAFits(height: CGFloat) async throws {
        let file = AddAppFromIPATests.file
        let info = #"{"type":"ipa-info","ok":true,"path":"\#(file.path)","filename":"\#(file.lastPathComponent)","size_bytes":312456789,"bundle_id":"com.example.app","version":"21.16.2","display_name":"com.example.app","name_source":"bundle_id","suggested_name":"com_example_app","minimum_ios":"16.0","device_family":["iphone","ipad"],"encrypted":true,"decrypt_ready":false}"#
        let cli = try ScriptCLI("""
        case "$*" in
          *--inspect-ipa*) sleep 1; printf '%s\\n' '\(info)' ;;
          *) exit 0 ;;
        esac
        """, test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let (box, sheet) = try await addAppInWindow(height: height) {
            AddAppSheet(store: config, appStore: appStore, initialFile: file)
                .environment(\.macSupport, .intel)
        }
        let lines = [FromIPAText.nameFromBundleID, FromIPAText.encryptedNeedsAppleSilicon, FromIPAText.withoutIPA]
        func shown() -> [String] {
            ((try? AccessibilityTree.nodes(in: box.window)) ?? []).compactMap { $0.value as? String }
        }
        await eventually({ shown().contains(FromIPAText.withoutIPA) }, timeout: 10, "From IPA read the file")
        settle(box, seconds: 1)
        let said = shown()
        for line in lines {
            XCTAssertTrue(said.contains(line), "premise: From IPA says \"\(line)\" in the \(Int(height))-pt window")
        }
        try assertInside(box, sheet: sheet, buttons: ["Cancel", FromIPAText.addWithoutIPA], "From IPA")
        box.window.endSheet(sheet)
    }

    /// The sheet's margin above its title and under its footer's buttons:
    /// the header's top padding and the footer's.
    private static let sheetMargin: CGFloat = 20

    /// Add App's first layout is the form it opens on, so the sheet is sized
    /// for that form: over a 612-pt window and a 560-pt one, with nothing
    /// changing what it shows once it's up, its title and its footer's
    /// buttons are inside the sheet and the window, at the sheet's margins.
    /// For a prefilled add (a device page's Add as app), on Manual; where no
    /// get can run, on From IPA (`openingMode`); and for a file already read
    /// (`initialOutcome`), on From IPA's form for it.
    func test_add_app_is_sized_for_the_form_it_opens_on_from_its_first_layout() async throws {
        try AccessibilityTree.requireServed()
        let defaults = throwawayDefaults("AddAppSearchTests.opening")
        let prefill = AddAppSheet.Prefill(
            staged: try stagedIPARecord(bundleId: "com.example.app", displayName: "Example",
                                        filename: "com.example.app_1.0.ipa"),
            installedVersion: "1.1"
        )
        let versionLine = try XCTUnwrap(prefill.versionLine, "premise: the device runs another version")
        let file = AddAppFromIPATests.file
        let read = IPAInfoRecord(
            ok: true, path: file.path, filename: file.lastPathComponent, sizeBytes: 312_456_789,
            bundleId: "com.example.app", version: "21.16.2", displayName: "com.example.app",
            nameSource: "bundle_id", suggestedName: "com_example_app", minimumIOS: "16.0",
            deviceFamily: ["iphone", "ipad"], encrypted: true, decryptReady: false
        )
        for height in [612, Metrics.windowMinHeight] {
            let cli = try ScriptCLI("exit 0", test: self)
            let config = ConfigStore(runner: cli.runner, notify: { _ in })
            let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
            try await assertSizedForItsForm(
                height: height, "a prefilled add, on Manual", title: "Add Example", buttons: ["Cancel", "Add"],
                showing: ["Bundle ID", prefill.stagedLine, versionLine]
            ) {
                AddAppSheet(store: config, appStore: appStore, prefill: prefill)
                    .defaultAppStorage(defaults)
            }
            try await assertSizedForItsForm(
                height: height, "no gets, on From IPA", title: "Add App", buttons: ["Cancel", "Add"],
                showing: [FromIPAText.dropHere]
            ) {
                AddAppSheet(store: config, appStore: appStore, macSupport: .intel)
                    .environment(\.macSupport, .intel)
                    .defaultAppStorage(defaults)
            }
            try await assertSizedForItsForm(
                height: height, "a read file, on From IPA's form", title: "Add App",
                buttons: ["Cancel", FromIPAText.addWithoutIPA],
                showing: [FromIPAText.nameFromBundleID, FromIPAText.encryptedNeedsAppleSilicon, FromIPAText.withoutIPA]
            ) {
                AddAppSheet(store: config, appStore: appStore, macSupport: .intel,
                            initialOutcome: .show(.read(read, file)))
                    .environment(\.macSupport, .intel)
                    .defaultAppStorage(defaults)
            }
        }
    }

    /// `sheet` over a window `height` tall, once it's up: attached, and its
    /// title, `buttons` and the `showing` lines in the tree. No later change
    /// is waited for, since a sheet SwiftUI sized for another form never
    /// gets one.
    private func assertSizedForItsForm<Sheet: View>(
        height: CGFloat, _ what: String, title: String, buttons: [String], showing lines: [String],
        _ sheet: @escaping () -> Sheet
    ) async throws {
        let (box, attached) = try await addAppInWindow(height: height, settles: false, sheet)
        func shown() -> (texts: [String], buttons: [String]) {
            let nodes = (try? AccessibilityTree.nodes(in: box.window)) ?? []
            return (nodes.compactMap { $0.value as? String }, nodes.filter { $0.role == kAXButtonRole }.map(\.name))
        }
        await eventually({
            let seen = shown()
            return attached.isVisible && ([title] + lines).allSatisfy(seen.texts.contains)
                && buttons.allSatisfy(seen.buttons.contains)
        }, timeout: 10, "\(what): the sheet never came up over the \(Int(height))-pt window")
        let said = shown().texts
        for line in lines {
            XCTAssertTrue(said.contains(line), "premise: \(what) says \"\(line)\" in the \(Int(height))-pt window")
        }
        try assertInside(box, sheet: attached, title: title, buttons: buttons, margin: Self.sheetMargin, what)
        box.window.endSheet(attached)
    }

    private func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap { views(in: $0) } }

    func test_the_arrow_keys_move_the_pick_and_return_picks_the_first() async throws {
        let cli = try ScriptCLI(
            "printf '%s\\n' '\(Self.resultLine(1))' '\(Self.resultLine(2))' '\(Self.endLine("example", count: 2, country: "DE"))'",
            test: self
        )
        let search = AppStoreSearchStore(runner: cli.runner, debounce: .milliseconds(50), region: { "DE" })
        let box = FormBox()
        let hosted = hosted(FormHarness(search: search, box: box), width: 440)
        search.update(term: "example")
        await eventually({ !search.isSearching && search.state != .idle }, timeout: 10, "the results")
        settle(hosted)
        let field = try XCTUnwrap(textField(in: hosted.window.contentView), "the search field")
        XCTAssertTrue(hosted.window.makeFirstResponder(field), "premise: the field takes focus")
        settle(hosted)

        press(key: 36, "\r", in: hosted.window)  // Return
        settle(hosted, seconds: 0.2)
        XCTAssertEqual(box.picked?.result.bundleId, "com.example.app1", "Return picks the first")
        press(key: 125, String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!), in: hosted.window)
        settle(hosted, seconds: 0.2)
        XCTAssertEqual(box.picked?.result.bundleId, "com.example.app2")
        press(key: 125, String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!), in: hosted.window)
        settle(hosted, seconds: 0.2)
        XCTAssertEqual(box.picked?.result.bundleId, "com.example.app2", "kept inside the list")
        press(key: 126, String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!), in: hosted.window)
        settle(hosted, seconds: 0.2)
        XCTAssertEqual(box.picked?.result.bundleId, "com.example.app1")
        XCTAssertEqual(box.picked?.country, "DE")
    }

    func test_an_arrow_key_moves_through_the_list_and_stays_inside_it() {
        let a = Self.result()
        let b = AppStoreSearchResult(
            trackId: 100000002, bundleId: "com.example.b", name: "B", developer: "Dev", version: "1",
            price: 0, formattedPrice: "Free", currency: "USD", artworkUrl: nil, iconPath: nil, configuredAs: nil
        )
        XCTAssertEqual(AppStoreSearchForm.moved(1, from: nil, in: [a, b]), a)
        XCTAssertEqual(AppStoreSearchForm.moved(-1, from: nil, in: [a, b]), b)
        XCTAssertEqual(AppStoreSearchForm.moved(1, from: a, in: [a, b]), b)
        XCTAssertEqual(AppStoreSearchForm.moved(1, from: b, in: [a, b]), b)
        XCTAssertEqual(AppStoreSearchForm.moved(-1, from: a, in: [a, b]), a)
        XCTAssertNil(AppStoreSearchForm.moved(1, from: nil, in: []))
    }

    private func textField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        for sub in view.subviews {
            if let found = textField(in: sub) { return found }
        }
        return nil
    }

    private func press(key code: UInt16, _ characters: String, in window: NSWindow) {
        for type: NSEvent.EventType in [.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ) else { continue }
            window.sendEvent(event)
        }
    }

    // MARK: paid apps

    func test_a_paid_result_shows_its_price_and_says_graft_downloads_only_what_the_apple_id_owns() throws {
        let paid = Self.result(price: 4.99, formatted: "$4.99")
        XCTAssertEqual(AppStoreSearchForm.price(paid), "$4.99")
        let note = try XCTUnwrap(AppStoreSearchForm.ownershipNote(paid))
        XCTAssertEqual(note, "$4.99. Graft downloads only apps your Apple ID owns: buy it in the App Store first.")
        // Where this Mac can't get apps from the App Store, buying it first
        // gets nothing: the note doesn't say to (2.4).
        XCTAssertEqual(AppStoreSearchForm.ownershipNote(paid, appStoreGets: false), "$4.99 on the App Store.")
    }

    func test_a_free_result_has_no_ownership_note() {
        XCTAssertEqual(AppStoreSearchForm.price(Self.result()), "Free")
        XCTAssertNil(AppStoreSearchForm.ownershipNote(Self.result()))
    }

    func test_a_result_already_added_says_under_which_name() {
        XCTAssertEqual(AppStoreSearchForm.alreadyAdded("example"), "Already added as “example”.")
    }

    // MARK: each state's sentence

    func test_add_sends_the_store_the_pick_carries_and_gets_only_what_it_can() {
        let pick = AppStoreSearchPick(result: Self.result(), country: "GB")
        XCTAssertEqual(
            AddAppSheet.searchRequest(pick, delivery: .livecontainer, getAfterAdd: true, offer: .ready),
            .search(pick.result, country: "GB", delivery: .livecontainer, getAfterAdd: true)
        )
        XCTAssertEqual(
            AddAppSheet.searchRequest(pick, delivery: .livecontainer, getAfterAdd: true, offer: .checking),
            .search(pick.result, country: "GB", delivery: .livecontainer, getAfterAdd: false)
        )
        let apple = AppStoreSearchPick(result: Self.result(bundleId: "com.apple.example"), country: "US")
        XCTAssertEqual(
            AddAppSheet.searchRequest(apple, delivery: .livecontainer, getAfterAdd: true, offer: .ready),
            .search(apple.result, country: "US", delivery: .livecontainer, getAfterAdd: false)
        )
    }

    func test_a_pick_sends_the_store_it_carries() async throws {
        let cli = try ScriptCLI(Self.addScript, test: self)
        let pick = AppStoreSearchPick(result: Self.result(), country: "JP")

        _ = try await AddAppSheet.add(
            .search(pick.result, country: pick.country, delivery: .livecontainer, getAfterAdd: false),
            store: ConfigStore(runner: cli.runner, notify: { _ in }), appStore: AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        )

        XCTAssertTrue(cli.argv().first?.hasSuffix("--store-country JP") == true, "\(cli.argv())")
    }

    func test_a_whitespace_only_edit_is_the_same_search() {
        XCTAssertTrue(AddAppSheet.sameSearch("notes", "notes "))
        XCTAssertTrue(AddAppSheet.sameSearch(" notes", "notes"))
        XCTAssertFalse(AddAppSheet.sameSearch("notes", "notes p"))
    }

    /// Combined fix check #25: `sameSearch` alone was tested, and the sheet's
    /// `onChange(of: searchTerm)` that uses it never ran in a test. Typed into
    /// the field, as a keyboard does: a trailing space keeps the pick (and its
    /// Get toggle); a letter is a new search and drops it.
    func test_typing_a_space_after_a_pick_keeps_it_and_a_letter_drops_it() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI("""
        case "$*" in
          *"--appstore-search="*)
            printf '%s\\n' '\(Self.resultLine(1))' '\(Self.endLine("example", count: 1, country: "US"))' ;;
          *) exit 0 ;;
        esac
        """, test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let box = hosted(AddAppSheet(store: config, appStore: appStore), width: 480)
        settle(box, seconds: 1)
        try typeSearch("example", in: box.window)
        await eventually({ !appStore.search.isSearching && appStore.search.state != .idle }, timeout: 10,
                         "the results")
        settle(box, seconds: 1)
        let row = "Example 1, Dev 1, Free"
        try clickButton(named: row, in: box.window)
        settle(box)
        let picked = try isPicked(row, in: box.window)
        XCTAssertTrue(picked, "premise: the click picked it")

        try typeSearch(" ", in: box.window)
        settle(box, seconds: 1)
        let pickedAfterSpace = try isPicked(row, in: box.window)
        XCTAssertTrue(pickedAfterSpace, "a trailing space dropped the pick")

        try typeSearch("x", in: box.window)
        settle(box, seconds: 1)
        let pickedAfterLetter = try isPicked(row, in: box.window)
        XCTAssertFalse(pickedAfterLetter, "a new term kept the old pick")
    }

    /// Types into the search field through its field editor, so SwiftUI's
    /// binding, and the sheet's onChange, see the edit.
    private func typeSearch(_ text: String, in window: NSWindow) throws {
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
        }
        let field = try XCTUnwrap(
            window.contentView.flatMap(fields(in:))?.first {
                $0.isEditable && $0.placeholderString == AppStoreSearchForm.placeholder
            },
            "no search field"
        )
        if field.currentEditor() == nil { XCTAssertTrue(window.makeFirstResponder(field)) }
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "no field editor")
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private func isPicked(_ row: String, in window: NSWindow) throws -> Bool {
        let node = try AccessibilityTree.nodes(in: window).first { $0.name == row }
        return (node?.value as? String) == AppStoreSearchForm.selectedValue
    }

    func test_the_get_offer_says_download_and_its_timeout_names_the_page() {
        XCTAssertEqual(AddAppSheet.getToggleLabel, "Download from the App Store after adding")
        XCTAssertEqual(AddAppSheet.getTimedOut,
                       "Couldn't check the App Store setup in time. After adding the app, use Get on its page.")
    }

    /// The Store picker names the store, so a list doesn't repeat it.
    func test_results_have_no_storefront_line() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI("""
        printf '%s\\n' '\(Self.resultLine(1))' '\(Self.endLine("example", count: 1, country: "US"))'
        """, test: self)
        let search = AppStoreSearchStore(runner: cli.runner, debounce: .milliseconds(50), region: { "US" })
        let hosted = hosted(FormHarness(search: search, box: FormBox()), width: 440)
        search.update(term: "example")
        await eventually({ !search.isSearching && search.state != .idle }, timeout: 10, "the results")
        settle(hosted)
        let texts = try AccessibilityTree.texts(in: hosted.window)
        XCTAssertFalse(texts.contains { $0.hasPrefix("From the ") }, "\(texts)")
    }

    /// The idle hint sits directly under the search field, above the Store
    /// row, as the field's own line.
    func test_the_idle_hint_sits_between_the_field_and_the_store_row() async throws {
        try AccessibilityTree.requireServed()
        let cli = try ScriptCLI(":", test: self)
        let search = AppStoreSearchStore(runner: cli.runner, debounce: .milliseconds(50), region: { "US" })
        let hosted = hosted(FormHarness(search: search, box: FormBox()), width: 440)
        settle(hosted)
        let nodes = try AccessibilityTree.nodes(in: hosted.window)
        func top(_ match: (AccessibilityTree.Node) -> Bool, _ what: String) throws -> CGFloat {
            let node = try XCTUnwrap(nodes.first(where: match), "\(what): \(nodes.map(\.name))")
            return try XCTUnwrap(AccessibilityTree.frame(of: node), "\(what) has no frame").minY
        }
        let field = try top({ $0.role == kAXTextFieldRole }, "the search field")
        let hint = try top({ ($0.value as? String) == AppStoreSearchForm.idle }, "the hint")
        let store = try top({ ($0.value as? String) == AppStoreSearchForm.storeLabel }, "the Store label")
        XCTAssertLessThan(field, hint, "the hint is under the field")
        XCTAssertLessThan(hint, store, "the hint is above the Store row")
    }

    func test_each_state_says_what_it_is() {
        XCTAssertEqual(AppStoreSearchForm.idle, "Type at least 2 letters of an app's name.")
        XCTAssertEqual(AppStoreSearchForm.noResults(term: "zzzz", country: "GB"),
                       "No iPhone apps on the GB App Store match “zzzz”.")
        XCTAssertEqual(AppStoreSearchForm.offline, AppStoreSearchOffline.message)
        XCTAssertEqual(AppStoreSearchForm.failed("HTTP 503"), "The search failed: HTTP 503")
    }
}


/// What the sheet holds for its Search form, for a test to host the form alone.
@MainActor
final class FormBox: ObservableObject {
    @Published var term = ""
    @Published var picked: AppStoreSearchPick?
}

/// `AppStoreSearchForm` bound to `@State`, as `AddAppSheet` binds it, and
/// copied to a `FormBox` for the test to read. Not bound to the box itself:
/// the form writes the pick from its arrow keys' handler, where `@State` may
/// change but an `ObservableObject` may not publish.
struct FormHarness: View {
    @ObservedObject var search: AppStoreSearchStore
    @ObservedObject var box: FormBox
    @State var term = ""
    @State var picked: AppStoreSearchPick?

    var body: some View {
        AppStoreSearchForm(search: search, term: $term, picked: $picked)
            .padding(20)
            .onChange(of: term) { box.term = $0 }
            .onChange(of: picked) { box.picked = $0 }
    }
}
