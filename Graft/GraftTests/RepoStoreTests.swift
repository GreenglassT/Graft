import AppKit
import ApplicationServices
import XCTest
@testable import Graft

final class RepoStoreTests: XCTestCase {
    /// The packages toolbar has a Remove… button, which asks first.
    @MainActor
    func test_the_repos_words() {
        XCTAssertEqual(ReposView.noRepos, "No repos. Paste an APT repo URL above.")
        XCTAssertEqual(ReposView.removeLabel, "Remove…")
        XCTAssertEqual(ReposView.removeTitle("Example Repo"), "Remove Example Repo?")
        XCTAssertEqual(ReposView.removeMessage,
                       "This removes the repo from Graft. Downloaded tweaks are kept in the tweaks folder.")
    }

    /// Selected repo, listed packages: the toolbar shows Remove… beside
    /// Refresh, and it stays on the page.
    @MainActor
    func test_the_packages_toolbar_has_a_remove_button() async throws {
        try AccessibilityTree.requireServed()
        let repoLine = #"{"type":"repo","url":"https://repo.example.com","name":"Example Repo","origin":null,"package_count":1,"last_refreshed":null}"#
        let endLine = #"{"type":"repos-end","count":1}"#
        let pkgEnd = #"{"type":"repo-packages-end","url":"https://repo.example.com","count":0}"#
        let cli = try ScriptCLI("""
        case " $* " in
          *" --repo-packages "*) printf '%s\\n' '\(pkgEnd)' ;;
          *) printf '%s\\n' '\(repoLine)' '\(endLine)' ;;
        esac
        exit 0
        """, test: self)
        let store = RepoStore(runner: cli.runner)
        _ = try await store.loadRepos()
        let view = ReposView(store: store, selectedRepo: "https://repo.example.com")
        let box = hosted(view, size: NSSize(width: 900, height: 400))
        addTeardownBlock { takeDown(box) }
        settle(box, seconds: 0.5)
        let names = try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(names.contains("Remove…"), "\(names)")
        XCTAssertTrue(names.contains("Refresh"), "\(names)")
    }

    // MARK: The packages pane after a Download

    private static let repoURL = "https://repo.example.com"

    /// A stand-in `graft` with one repo listing one package, example-tweak
    /// unless `name` says: its record counts 3, so "1 package" is the
    /// packages toolbar's count and not the repo row's. A Download lands as
    /// example-tweak_1.0.0_iphoneos-arm64.deb, 19,000 bytes; with
    /// `failAfterFirst`, every Download after the first fails as the CLI
    /// does, on stderr with exit 9. Nothing leaves this Mac.
    @MainActor
    private func paneCLI(failAfterFirst: Bool = false, name: String = "example-tweak") throws -> ScriptCLI {
        let repoLine = #"{"type":"repo","url":"https://repo.example.com","name":"Example Repo","origin":null,"package_count":3,"last_refreshed":null}"#
        let endLine = #"{"type":"repos-end","count":1}"#
        let pkgLine = #"{"type":"repo-package","package_id":"com.example.exampletweak","name":"\#(name)","version":"1.0.0","description":"d","author":"a","section":"Tweaks","filename":"debs/example-tweak.deb","size_bytes":19000,"sha256":null,"depiction":null,"download_url":"https://repo.example.com/debs/example-tweak.deb"}"#
        let pkgEnd = #"{"type":"repo-packages-end","url":"https://repo.example.com","count":1}"#
        return try ScriptCLI("""
        case " $* " in
          *" --repo-packages "*) printf '%s\\n' '\(pkgLine)' '\(pkgEnd)' ;;
          *" --fetch "*)
            if [ \(failAfterFirst ? 1 : 0) = 1 ] && [ -e "$0.fetched" ]; then
              echo 'error: not a .deb of com.example.exampletweak' >&2; exit 9
            fi
            : > "$0.fetched"
            printf '%s\\n' '\(DownloadedLineProbe.fetchEnd)' ;;
          *) printf '%s\\n' '\(repoLine)' '\(endLine)' ;;
        esac
        exit 0
        """, test: self)
    }

    /// Repos in the narrowest window, where the row's Download is clicked
    /// (`test_in_the_default_window_every_rows_download_is_inside_the_pane`).
    /// The selected repo's packages are listed.
    @MainActor
    private func pane(_ cli: ScriptCLI) async throws -> (RepoStore, Hosted) {
        let store = RepoStore(runner: cli.runner)
        _ = try await store.loadRepos()
        let box = hosted(ReposView(store: store, selectedRepo: Self.repoURL), size: CanisterStoreTests.paneSize)
        await eventually({ !store.packages.isEmpty }, timeout: 10, "the repo's packages")
        settle(box)
        return (store, box)
    }

    @MainActor
    private static func landed(_ store: RepoStore) -> Bool {
        if case .downloaded? = store.fetchResult { return true }
        return false
    }

    /// After a Download, the packages pane says it as Canister does, in the
    /// same words: a line under its toolbar names the tweak by the package's
    /// name and says where to attach it, at body size in the text color, and
    /// wraps whole in the narrowest window; its tooltip is the sentence, then
    /// the file and its size. The toolbar keeps its count.
    @MainActor
    func test_after_a_download_the_pane_says_which_tweak_and_where_to_attach_it() async throws {
        try AccessibilityTree.requireServed()
        let (store, box) = try await pane(try paneCLI())
        try DownloadedLineProbe.clickDownload(in: box)
        await eventually({ Self.landed(store) }, timeout: 10, "the download lands")
        settle(box)
        let line = try DownloadedLineProbe.assertLine(
            CanisterStoreTests.sentence, help: CanisterStoreTests.tooltip, in: box
        )
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("1 package"), "the toolbar keeps its count: \(texts)")
        let refresh = nodes.first { $0.role == kAXButtonRole && $0.name == "Refresh" }
        let refreshFrame = refresh.flatMap(AccessibilityTree.frame(of:))
        let below = try XCTUnwrap(refreshFrame, "Refresh's frame")
        XCTAssertGreaterThan(line.minY, below.maxY, "under the toolbar: \(line) against \(below)")
    }

    /// A Download that fails keeps its banner, in the CLI's words, and leaves
    /// no line: each Download clears the last one's line as it starts.
    @MainActor
    func test_a_download_that_fails_keeps_its_banner_and_leaves_no_line() async throws {
        try AccessibilityTree.requireServed()
        let (store, box) = try await pane(try paneCLI(failAfterFirst: true))
        try DownloadedLineProbe.clickDownload(in: box)
        await eventually({ Self.landed(store) }, timeout: 10, "the first download lands")
        settle(box)
        try DownloadedLineProbe.clickDownload(in: box)
        await eventually({ store.lastError != nil }, timeout: 10, "the second download fails")
        settle(box)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains(CanisterStoreTests.sentence), "no line after a failure: \(texts)")
        XCTAssertTrue(texts.contains("Couldn't apply that change"), "the banner's title: \(texts)")
        XCTAssertTrue(texts.contains { $0.contains("Not a .deb of com.example.exampletweak") },
                      "the CLI's words: \(texts)")
        XCTAssertTrue(texts.contains("1 package"), "the toolbar's count: \(texts)")
    }

    // MARK: The package table in the default window

    /// One of the two packages' names: longer than Package is wide in the
    /// default window.
    static let longName = "Example Tweak With A Much Longer Name"

    /// A stand-in `graft` with one repo listing two packages, example-tweak
    /// and one named `longName`. Nothing leaves this Mac.
    @MainActor
    private func tableCLI() throws -> ScriptCLI {
        let repoLine = #"{"type":"repo","url":"https://repo.example.com","name":"Example Repo","origin":null,"package_count":2,"last_refreshed":null}"#
        let endLine = #"{"type":"repos-end","count":1}"#
        let shortLine = #"{"type":"repo-package","package_id":"com.example.exampletweak","name":"example-tweak","version":"1.0.0","description":"d","author":"a","section":"Tweaks","filename":"debs/example-tweak.deb","size_bytes":19000,"sha256":null,"depiction":null,"download_url":"https://repo.example.com/debs/example-tweak.deb"}"#
        let longLine = #"{"type":"repo-package","package_id":"com.example.examplewithalongername","name":"\#(Self.longName)","version":"1.2.3-1","description":"d","author":"a","section":"Utilities","filename":"debs/example-long.deb","size_bytes":19000,"sha256":null,"depiction":null,"download_url":"https://repo.example.com/debs/example-long.deb"}"#
        let pkgEnd = #"{"type":"repo-packages-end","url":"https://repo.example.com","count":2}"#
        return try ScriptCLI("""
        case " $* " in
          *" --repo-packages "*) printf '%s\\n' '\(shortLine)' '\(longLine)' '\(pkgEnd)' ;;
          *) printf '%s\\n' '\(repoLine)' '\(endLine)' ;;
        esac
        exit 0
        """, test: self)
    }

    /// Repos `width` wide, the repo selected and its two packages listed.
    @MainActor
    private func tablePane(width: CGFloat) async throws -> Hosted {
        let store = RepoStore(runner: try tableCLI().runner)
        _ = try await store.loadRepos()
        let box = hosted(ReposView(store: store, selectedRepo: Self.repoURL),
                         size: NSSize(width: width, height: Metrics.windowMinHeight))
        await eventually({ store.packages.count == 2 }, timeout: 10, "the repo's packages")
        settle(box)
        return box
    }

    /// The widths each of `texts` takes, read off the accessibility tree.
    @MainActor
    private func widths(of texts: [String], in box: Hosted) throws -> [String: CGFloat] {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        var found: [String: CGFloat] = [:]
        for node in nodes where node.role == kAXStaticTextRole {
            guard let value = node.value as? String, texts.contains(value) else { continue }
            found[value] = AccessibilityTree.frame(of: node)?.width
        }
        return found
    }

    /// A version and a section the default window keeps whole (`Layout.narrowest`).
    static let wholeWords = ["1.2.3-1", "Utilities"]

    /// In the default window, with the sidebar at its usual width and at its
    /// narrowest, every row's Download is whole inside the pane and the
    /// table doesn't scroll sideways (in a 640-point pane the row's Download
    /// measured x 638 to 710). A name longer than Package is cut at its end,
    /// on one line, and is whole in its tooltip; a version like 1.2.3-1 and
    /// a section like Utilities are as wide as in a wide window, whole.
    @MainActor
    func test_in_the_default_window_every_rows_download_is_inside_the_pane() async throws {
        try AccessibilityTree.requireServed()
        let wide = try await tablePane(width: 1210)
        let whole = try widths(of: Self.wholeWords, in: wide)
        XCTAssertEqual(Set(whole.keys), Set(Self.wholeWords), "premise: both read in a wide window")
        takeDown(wide)
        for width in PaneFit.defaultWidths {
            let box = try await tablePane(width: width)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            // The column's header and the two rows' buttons.
            let downloads = PaneFit.assertInside("Download", in: nodes, of: box)
            XCTAssertEqual(downloads.count, 3, "the header and two rows' Download, at \(width) pt")
            try PaneFit.assertNoSidewaysScrolling(in: box, column: "Package")
            try PaneFit.assertCut(Self.longName, font: .systemFont(ofSize: 13, weight: .medium), in: nodes, of: box)
            let shown = try widths(of: Self.wholeWords, in: box)
            for word in Self.wholeWords {
                let read = try XCTUnwrap(shown[word], "\(word) at \(width) pt")
                let full = try XCTUnwrap(whole[word])
                XCTAssertEqual(read, full, accuracy: 0.5, "\(word) whole at \(width) pt")
            }
            try assertAddFieldPlaceholderFits(in: box)
            try assertSectionShown(in: box, nodes: nodes)
            try assertShownWidths(in: box)
            takeDown(box)
        }
    }

    /// The repo list gives width to the table in the default window; its
    /// add field's placeholder stays whole. Any field's, by its placeholder.
    @MainActor
    private func assertAddFieldPlaceholderFits(in box: Hosted, placeholder: String = "https://apt.repo.url",
                                               file: StaticString = #filePath, line: UInt = #line) throws {
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields(in:))
        }
        let all = fields(in: try XCTUnwrap(box.window.contentView, file: file, line: line))
        let field = try XCTUnwrap(
            all.first { ($0.placeholderString ?? $0.placeholderAttributedString?.string) == placeholder },
            "no field showing \(placeholder)", file: file, line: line
        )
        let font = try XCTUnwrap(field.font, file: file, line: line)
        let needs = (placeholder as NSString).size(withAttributes: [.font: font]).width
        let room = field.cell?.drawingRect(forBounds: field.bounds).width ?? field.bounds.width
        XCTAssertLessThanOrEqual(needs, room, "the placeholder needs \(needs) pt and the field has \(room) pt",
                                 file: file, line: line)
    }

    // MARK: The packages toolbar and the Downloaded line in narrow panes

    /// Refresh's, Remove…'s and the count's frames, read off the tree: the
    /// packages toolbar's, right of the repo row that also counts "2
    /// packages".
    @MainActor
    private func toolbarFrames(in box: Hosted) throws -> [String: CGRect] {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        var found: [String: CGRect] = [:]
        for node in nodes {
            let name = node.role == kAXStaticTextRole ? (node.value as? String ?? "") : node.name
            guard ["Refresh", ReposView.removeLabel, "2 packages"].contains(name),
                  [kAXButtonRole, kAXStaticTextRole].contains(node.role),
                  let frame = AccessibilityTree.frame(of: node) else { continue }
            if let kept = found[name], kept.minX > frame.minX { continue }
            found[name] = frame
        }
        return found
    }

    /// With the sidebar at its widest and at its usual width (540- and
    /// 640-point panes), the packages toolbar keeps its parts whole:
    /// Refresh and Remove… as wide as in a wide pane, the filter field its
    /// whole placeholder, and the count on one line, at its whole width,
    /// each inside the pane. Where they don't fit on one line, the filter
    /// field takes a line of its own, over the rest.
    @MainActor
    func test_in_narrow_panes_the_packages_toolbar_keeps_remove_the_filter_and_the_count_whole() async throws {
        try AccessibilityTree.requireServed()
        let wide = try await tablePane(width: 1210)
        let whole = try toolbarFrames(in: wide).mapValues(\.width)
        XCTAssertEqual(Set(whole.keys), ["Refresh", ReposView.removeLabel, "2 packages"], "premise: each read wide")
        takeDown(wide)
        let oneLine = NSLayoutManager().defaultLineHeight(for: AppFont.monoSmallNSFont)
        for width in [PaneFit.widestSidebarWidth, PaneFit.defaultWidths[0]] {
            let box = try await tablePane(width: width)
            let frames = try toolbarFrames(in: box)
            let pane = PaneFit.edges(of: box)
            for (name, size) in whole {
                let frame = try XCTUnwrap(frames[name], "no \(name) at \(width) pt")
                XCTAssertGreaterThanOrEqual(frame.width, size - 0.5, "\(name) cut at \(width) pt: \(frame.width) of \(size)")
                XCTAssertGreaterThanOrEqual(frame.minX, pane.lowerBound - 0.5, "\(name) inside the pane: \(frame)")
                XCTAssertLessThanOrEqual(frame.maxX, pane.upperBound + 0.5,
                                         "\(name) runs past the pane at \(width) pt: \(frame) in \(pane)")
            }
            let count = try XCTUnwrap(frames["2 packages"])
            XCTAssertLessThan(count.height, oneLine * 1.5, "the count on one line at \(width) pt: \(count)")
            try assertAddFieldPlaceholderFits(in: box, placeholder: ReposView.filterPlaceholder)
            takeDown(box)
        }
    }

    /// `tableCLI`'s repo and packages, with a Refresh that waits until the
    /// test creates `go` beside the script.
    @MainActor
    private func heldRefreshCLI() throws -> ScriptCLI {
        let repoLine = #"{"type":"repo","url":"https://repo.example.com","name":"Example Repo","origin":null,"package_count":2,"last_refreshed":null}"#
        let endLine = #"{"type":"repos-end","count":1}"#
        let shortLine = #"{"type":"repo-package","package_id":"com.example.exampletweak","name":"example-tweak","version":"1.0.0","description":"d","author":"a","section":"Tweaks","filename":"debs/example-tweak.deb","size_bytes":19000,"sha256":null,"depiction":null,"download_url":"https://repo.example.com/debs/example-tweak.deb"}"#
        let longLine = #"{"type":"repo-package","package_id":"com.example.examplewithalongername","name":"\#(Self.longName)","version":"1.2.3-1","description":"d","author":"a","section":"Utilities","filename":"debs/example-long.deb","size_bytes":19000,"sha256":null,"depiction":null,"download_url":"https://repo.example.com/debs/example-long.deb"}"#
        let pkgEnd = #"{"type":"repo-packages-end","url":"https://repo.example.com","count":2}"#
        return try ScriptCLI("""
        d=$(dirname "$0")
        case " $* " in
          *" --refresh "*)
            while [ ! -e "$d/go" ]; do sleep 0.05; done
            printf '%s\\n' '\(shortLine)' '\(longLine)' '\(pkgEnd)' ;;
          *" --repo-packages "*) printf '%s\\n' '\(shortLine)' '\(longLine)' '\(pkgEnd)' ;;
          *) printf '%s\\n' '\(repoLine)' '\(endLine)' ;;
        esac
        exit 0
        """, test: self)
    }

    /// The filter field, as AppKit draws it.
    @MainActor
    private func filterField(in box: Hosted) -> NSTextField? {
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields(in:))
        }
        return box.window.contentView.flatMap(fields(in:))?.first {
            ($0.placeholderString ?? $0.placeholderAttributedString?.string) == ReposView.filterPlaceholder
        }
    }

    /// The filter field's frame in its window, and whether the toolbar is
    /// on one line: the field level with Refresh, read off the tree.
    @MainActor
    private func toolbar(in box: Hosted) throws -> (field: CGRect, oneLine: Bool) {
        let field = try XCTUnwrap(filterField(in: box), "no filter field")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let filter = nodes.first { $0.role == kAXTextFieldRole && AccessibilityTree.placeholder(of: $0) == ReposView.filterPlaceholder }
        let filterFrame = filter.flatMap(AccessibilityTree.frame(of:))
        let refresh = nodes.first { $0.role == kAXButtonRole && $0.name == "Refresh" }.flatMap(AccessibilityTree.frame(of:))
        let onScreen = try XCTUnwrap(filterFrame, "the filter field has no frame")
        let button = try XCTUnwrap(refresh, "Refresh has no frame")
        return (field.convert(field.bounds, to: nil), abs(onScreen.midY - button.midY) < 8)
    }

    /// The packages toolbar takes its layout from the pane's width alone. In
    /// the narrowest pane where it's on one line, a long status and the
    /// spinner, as during a Download and a Refresh, keep it on one line with
    /// the filter field where it was; typing into the filter, which shrinks
    /// the count, keeps the field where it was and keeps the typing in it.
    @MainActor
    func test_the_packages_toolbar_keeps_its_layout_whatever_it_says() async throws {
        try AccessibilityTree.requireServed()
        let cli = try heldRefreshCLI()
        let go = cli.log.deletingLastPathComponent().appending(path: "go")
        addTeardownBlock { FileManager.default.createFile(atPath: go.path, contents: nil) }
        let store = RepoStore(runner: cli.runner)
        _ = try await store.loadRepos()
        var box = hosted(ReposView(store: store, selectedRepo: Self.repoURL),
                         size: NSSize(width: PaneFit.defaultWidths[0], height: Metrics.windowMinHeight))
        await eventually({ store.packages.count == 2 }, timeout: 10, "the repo's packages")
        settle(box)
        var width = PaneFit.defaultWidths[0]
        while try !toolbar(in: box).oneLine, width < 1200 {
            width += 10
            box = PaneFit.resized(box, to: width)
        }
        XCTAssertLessThan(width, 1200, "premise: a pane with the toolbar on one line")
        let before = try toolbar(in: box)

        store.fetchResult = .status("Downloading \(Self.longName)…")
        let refresh = Task { _ = try? await store.loadPackages(repoURL: Self.repoURL, refresh: true) }
        await eventually({ store.isRefreshing }, "the refresh starts")
        settle(box)
        let busy = try toolbar(in: box)
        XCTAssertTrue(busy.oneLine, "a status and the spinner took the toolbar off one line at \(width) pt")
        XCTAssertEqual(busy.field.minX, before.field.minX, accuracy: 0.5, "the filter field moved: \(busy.field)")
        XCTAssertEqual(busy.field.minY, before.field.minY, accuracy: 0.5, "the filter field moved: \(busy.field)")
        XCTAssertEqual(busy.field.width, before.field.width, accuracy: 0.5, "the filter field moved: \(busy.field)")
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await refresh.value
        store.fetchResult = nil
        settle(box)

        let field = try XCTUnwrap(filterField(in: box), "no filter field")
        XCTAssertTrue(box.window.makeFirstResponder(field), "premise: the filter field takes focus")
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "no field editor")
        editor.insertText("long", replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(box)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains("1 package"), "premise: the count shrank to the one match: \(texts)")
        let typed = try toolbar(in: box)
        XCTAssertTrue(typed.oneLine, "the filter took the toolbar off one line at \(width) pt")
        XCTAssertEqual(typed.field.minY, before.field.minY, accuracy: 0.5, "the filter field moved: \(typed.field)")
        XCTAssertTrue(field.window === box.window, "the field the typing went into was taken down")
        XCTAssertTrue(box.window.firstResponder === field.currentEditor(), "the filter field lost the typing")
    }

    /// With the sidebar at its widest (a 540-point pane), a long name's
    /// Downloaded line wraps to two lines and no more, and its tooltip is
    /// the whole sentence, then the file. Cut, it keeps its last words
    /// (`truncationMode(.middle)`), which the tree, reading the whole
    /// sentence, can't show.
    @MainActor
    func test_in_the_narrowest_pane_a_long_downloaded_line_is_two_lines_and_whole_in_its_tooltip() async throws {
        try AccessibilityTree.requireServed()
        let store = RepoStore(runner: try paneCLI(name: Self.longName).runner)
        _ = try await store.loadRepos()
        let box = hosted(ReposView(store: store, selectedRepo: Self.repoURL),
                         size: NSSize(width: PaneFit.widestSidebarWidth, height: Metrics.windowMinHeight))
        await eventually({ !store.packages.isEmpty }, timeout: 10, "the repo's packages")
        settle(box)
        try DownloadedLineProbe.clickDownload(in: box)
        await eventually({ Self.landed(store) }, timeout: 10, "the download lands")
        settle(box)
        let sentence = "Downloaded \(Self.longName). Attach it from an app's page."
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let line = try XCTUnwrap(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == sentence },
                                 "no line: \(nodes.compactMap { $0.value as? String })")
        let read = AccessibilityTree.frame(of: line)
        let frame = try XCTUnwrap(read, "the line's frame")
        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        let needs = (sentence as NSString).boundingRect(
            with: CGSize(width: frame.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]
        ).height
        XCTAssertGreaterThan(needs, lineHeight * 2.5, "premise: the sentence needs three lines at \(frame.width) pt")
        XCTAssertEqual(line.help, sentence + "\nexample-tweak_1.0.0_iphoneos-arm64.deb, 19 KB", "its tooltip")
        XCTAssertGreaterThan(frame.height, lineHeight * 1.5, "it wraps to a second line: \(frame)")
        XCTAssertLessThan(frame.height, lineHeight * 2.5, "two lines at most: \(frame)")
    }

    /// The package table's widths at a2d712ab in a 1210-point pane (a
    /// 1470-point window beside the usual sidebar): Package, Version,
    /// Section, Download, and the repo list's 280 and the divider before it.
    static let wideWidths: [CGFloat] = [560, 80, 110, 96]

    @MainActor
    private func assertWideWidths(in box: Hosted, file: StaticString = #filePath, line: UInt = #line) throws {
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Package", in: box), "no package table", file: file, line: line)
        XCTAssertEqual(table.tableColumns.map(\.title), ["Package", "Version", "Section", "Download"], file: file, line: line)
        for (column, width) in zip(table.tableColumns, Self.wideWidths) {
            XCTAssertGreaterThanOrEqual(column.width, width - 0.5, "\(column.title) narrower than it was",
                                        file: file, line: line)
        }
        let scroll = try XCTUnwrap(table.enclosingScrollView, file: file, line: line)
        XCTAssertEqual(scroll.convert(scroll.bounds, to: nil).minX, 281, accuracy: 0.5,
                       "the repo list's 280 and the divider", file: file, line: line)
    }

    /// A wide window opened at its width keeps the widths it had, Section
    /// among them.
    @MainActor
    func test_a_wider_window_keeps_the_widths_it_had() async throws {
        let box = try await tablePane(width: 1210)
        try assertWideWidths(in: box)
        try assertShownWidths(in: box)
        takeDown(box)
        let narrower = try await tablePane(width: 1000)
        try assertShownWidths(in: narrower)
    }

    /// Opened at the default width and then widened, the table keeps every
    /// width it had at a2d712ab: the same widths as a window opened wide.
    @MainActor
    func test_widened_from_the_default_window_it_keeps_the_widths_it_had() async throws {
        let box = try await tablePane(width: PaneFit.defaultWidths[0])
        let wide = NSSize(width: 1210, height: Metrics.windowMinHeight)
        box.window.setContentSize(wide)
        let widened = Hosted(window: box.window, size: wide)
        settle(widened)
        try assertWideWidths(in: widened)
    }

    /// Opened wide and then narrowed to the default width, every row's
    /// Download is whole inside the pane and the table doesn't scroll
    /// sideways, as in a window opened at that width.
    @MainActor
    func test_narrowed_to_the_default_window_every_rows_download_is_inside_the_pane() async throws {
        try AccessibilityTree.requireServed()
        let box = try await tablePane(width: 1210)
        let narrow = NSSize(width: PaneFit.defaultWidths[0], height: Metrics.windowMinHeight)
        box.window.setContentSize(narrow)
        let narrowed = Hosted(window: box.window, size: narrow)
        settle(narrowed)
        let nodes = try AccessibilityTree.nodes(in: narrowed.window)
        let downloads = PaneFit.assertInside("Download", in: nodes, of: narrowed)
        XCTAssertEqual(downloads.count, 3, "the header and two rows' Download")
        try PaneFit.assertNoSidewaysScrolling(in: narrowed, column: "Package")
    }

    /// Everything at its usual width while Package keeps 110 beside it;
    /// short of that the repo list gives first, then the room beside
    /// Download's button, then Section, then Version, each down to its
    /// least.
    @MainActor
    func test_the_widths_give_way_in_order() {
        typealias L = ReposView.Layout
        XCTAssertEqual(ReposView.layout(paneWidth: 1210), .roomy)
        XCTAssertEqual(ReposView.layout(paneWidth: 760), .roomy, "280 + 1 + 83 + 286 + 110")
        XCTAssertEqual(ReposView.layout(paneWidth: 740), L(repoList: 260, version: 80, section: 110, download: 96))
        XCTAssertEqual(ReposView.layout(paneWidth: 680), L(repoList: 240, version: 80, section: 86, download: 80))
        XCTAssertEqual(ReposView.layout(paneWidth: 640), .narrowest)
        XCTAssertEqual(ReposView.layout(paneWidth: 540),
                       L(repoList: 240, version: 56, section: 70, download: 80, showsSection: false))
    }

    // MARK: The package table with the sidebar at its widest

    /// Each pane's repo list and its Package, Version, Section and Download,
    /// measured 2026-12-10 before Section could hide: the default window's
    /// two panes, and two wide ones (1210 is a 1470-point window beside the
    /// usual sidebar).
    static let shownWidths: [CGFloat: (list: CGFloat, columns: [CGFloat])] = [
        640: (240, [110, 56, 70, 80]),
        680: (240, [110, 80, 86, 80]),
        1000: (280, [350, 80, 110, 96]),
        1210: (280, [560, 80, 110, 96]),
    ]

    /// Every column shows, Section among them, at exactly the widths it had
    /// in a pane as wide as `box` (`shownWidths`), beside the repo list's.
    @MainActor
    private func assertShownWidths(in box: Hosted, file: StaticString = #filePath, line: UInt = #line) throws {
        let width = box.size.width
        let expected = try XCTUnwrap(Self.shownWidths[width], "no widths for \(width) pt", file: file, line: line)
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Package", in: box), "no package table", file: file, line: line)
        XCTAssertEqual(table.tableColumns.map(\.title), ["Package", "Version", "Section", "Download"],
                       "Section shows at \(width) pt", file: file, line: line)
        for (column, wanted) in zip(table.tableColumns, expected.columns) {
            XCTAssertEqual(column.width, wanted, accuracy: 0.5, "\(column.title) at \(width) pt", file: file, line: line)
        }
        let scroll = try XCTUnwrap(table.enclosingScrollView, file: file, line: line)
        XCTAssertEqual(scroll.convert(scroll.bounds, to: nil).minX, expected.list + 1, accuracy: 0.5,
                       "the repo list's \(expected.list) and the divider, at \(width) pt", file: file, line: line)
    }

    /// The fixture's two sections, each a row's Section.
    static let sections = ["Tweaks", "Utilities"]

    /// Section's header and both rows' sections are in the tree.
    @MainActor
    private func assertSectionShown(in box: Hosted, nodes: [AccessibilityTree.Node],
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        let header = nodes.filter { $0.name == "Section" }
        XCTAssertEqual(header.count, 1, "Section's header at \(box.size.width) pt", file: file, line: line)
        let shown = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
            .filter(Self.sections.contains)
        XCTAssertEqual(Set(shown), Set(Self.sections), "each row's section at \(box.size.width) pt", file: file, line: line)
    }

    /// Section is gone from the table and from the tree: no header, no
    /// row's section. Package, Version and Download stay.
    @MainActor
    private func assertSectionHidden(in box: Hosted, nodes: [AccessibilityTree.Node],
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Package", in: box), "no package table", file: file, line: line)
        XCTAssertEqual(table.tableColumns.map(\.title), ["Package", "Version", "Download"],
                       "Section hides at \(box.size.width) pt", file: file, line: line)
        let left = nodes.filter {
            $0.name == "Section" || ($0.role == kAXStaticTextRole && Self.sections.contains($0.value as? String ?? ""))
        }
        XCTAssertEqual(left.map { "\($0.role) \($0.name) \($0.value as? String ?? "")" }, [],
                       "Section in the tree at \(box.size.width) pt", file: file, line: line)
    }

    /// The header's and both rows' Download lie inside the pane, and the
    /// table doesn't scroll sideways.
    @MainActor
    private func assertDownloadsInside(_ box: Hosted, file: StaticString = #filePath, line: UInt = #line) throws {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let downloads = PaneFit.assertInside("Download", in: nodes, of: box, file: file, line: line)
        XCTAssertEqual(downloads.count, 3, "the header and two rows' Download, at \(box.size.width) pt",
                       file: file, line: line)
        try PaneFit.assertNoSidewaysScrolling(in: box, column: "Package", file: file, line: line)
    }

    /// With the sidebar at its widest, 360 (a 540-point pane in the narrowest
    /// window), every row's Download is whole inside the pane and the table
    /// doesn't scroll sideways: with Section, the rows were 389 points wide
    /// in 299 and Download sat at x 534 to 606. Section hides, from the
    /// table and the tree, and nothing else does: the repo list keeps 240
    /// and its placeholder, Version 56 and Download 80, and Package takes
    /// the rest, the long name cut with its tooltip.
    @MainActor
    func test_with_the_sidebar_at_its_widest_every_rows_download_is_inside_the_pane() async throws {
        try AccessibilityTree.requireServed()
        let box = try await tablePane(width: PaneFit.widestSidebarWidth)
        try assertDownloadsInside(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        try assertSectionHidden(in: box, nodes: nodes)
        try PaneFit.assertCut(Self.longName, font: .systemFont(ofSize: 13, weight: .medium), in: nodes, of: box)
        try assertAddFieldPlaceholderFits(in: box)
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Package", in: box), "no package table")
        // Package takes the rest: 540 - 241 - 66 (the table's spacing) - 56 - 80.
        for (column, wanted) in zip(table.tableColumns, [97, 56, 80] as [CGFloat]) {
            XCTAssertEqual(column.width, wanted, accuracy: 0.5, column.title)
        }
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        XCTAssertEqual(scroll.convert(scroll.bounds, to: nil).minX, 241, accuracy: 0.5, "the repo list's 240 and the divider")
    }

    /// On one live pane, narrowed from the default window's 640 to the
    /// widest sidebar's 540 and widened back: Section hides and comes back,
    /// the widths at 640 are a fresh 640's, and every row's Download is
    /// inside the pane at each step. A pane opened at 1210 and narrowed to
    /// 540 hides Section too.
    @MainActor
    func test_resized_to_the_widest_sidebar_and_back_section_hides_and_comes_back() async throws {
        try AccessibilityTree.requireServed()
        let fresh = try await tablePane(width: PaneFit.defaultWidths[0])
        try assertDownloadsInside(fresh)
        try assertShownWidths(in: fresh)
        let narrowed = PaneFit.resized(fresh, to: PaneFit.widestSidebarWidth)
        try assertDownloadsInside(narrowed)
        let narrowNodes = try AccessibilityTree.nodes(in: narrowed.window)
        try assertSectionHidden(in: narrowed, nodes: narrowNodes)
        let back = PaneFit.resized(narrowed, to: PaneFit.defaultWidths[0])
        try assertDownloadsInside(back)
        let backNodes = try AccessibilityTree.nodes(in: back.window)
        try assertSectionShown(in: back, nodes: backNodes)
        try assertShownWidths(in: back)
        takeDown(back)

        let wide = try await tablePane(width: 1210)
        let fromWide = PaneFit.resized(wide, to: PaneFit.widestSidebarWidth)
        try assertDownloadsInside(fromWide)
        let fromWideNodes = try AccessibilityTree.nodes(in: fromWide.window)
        try assertSectionHidden(in: fromWide, nodes: fromWideNodes)
    }

    /// Section shows in a 630-point pane, where the repo list, Version,
    /// Section and Download are at their least and Package at its floor of
    /// 100, and hides a point narrower, where nothing else changes; the
    /// default window's 640 keeps it.
    @MainActor
    func test_section_hides_below_630() {
        typealias L = ReposView.Layout
        XCTAssertEqual(ReposView.sectionHidesBelow, 630)
        XCTAssertEqual(ReposView.layout(paneWidth: 630), .narrowest)
        XCTAssertTrue(ReposView.layout(paneWidth: 630).showsSection)
        let hidden = L(repoList: 240, version: 56, section: 70, download: 80, showsSection: false)
        XCTAssertEqual(ReposView.layout(paneWidth: 629), hidden)
        XCTAssertEqual(ReposView.layout(paneWidth: PaneFit.widestSidebarWidth), hidden)
        for width: CGFloat in [639, 640, 680, 760, 1000, 1210] {
            XCTAssertTrue(ReposView.layout(paneWidth: width).showsSection, "\(width)")
        }
    }

    /// In a 630-point pane Section shows, Package at its floor of 100, and
    /// every row's Download is inside the pane with no sideways scrolling;
    /// in a 629-point pane Section is gone and the same holds.
    @MainActor
    func test_section_shows_at_630_with_package_at_100_and_hides_at_629() async throws {
        try AccessibilityTree.requireServed()
        let shown = try await tablePane(width: 630)
        try assertDownloadsInside(shown)
        let shownNodes = try AccessibilityTree.nodes(in: shown.window)
        try assertSectionShown(in: shown, nodes: shownNodes)
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Package", in: shown), "no package table")
        XCTAssertEqual(table.tableColumns.map(\.title), ["Package", "Version", "Section", "Download"], "Section shows at 630")
        let package = try XCTUnwrap(table.tableColumns.first, "no Package")
        XCTAssertGreaterThanOrEqual(package.width, ReposView.packageFloor - 0.5, "Package at 630")
        takeDown(shown)

        let hidden = try await tablePane(width: 629)
        try assertDownloadsInside(hidden)
        let hiddenNodes = try AccessibilityTree.nodes(in: hidden.window)
        try assertSectionHidden(in: hidden, nodes: hiddenNodes)
    }

    @MainActor
    func test_loadRepos_parses_repo_events() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let script = #"""
        printf '{"type":"repo","url":"https://a.example.com","name":"A","origin":null,"package_count":3,"last_refreshed":"2026-05-22T10:00:00"}\n{"type":"repo","url":"https://b.example.com","name":"B","origin":null,"package_count":5,"last_refreshed":null}\n{"type":"repos-end","count":2}\n'
        """#
        let store = RepoStore(runner: runner)
        let repos = try await store.loadRepos(argsOverride: ["-c", script])
        XCTAssertEqual(repos.count, 2)
        XCTAssertEqual(repos[0].name, "A")
        XCTAssertEqual(repos[1].packageCount, 5)
    }

    @MainActor
    func test_loadRepos_throws_when_stream_truncated() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        // a repo event but NO repos-end terminator => truncated stream
        let script = #"""
        printf '{"type":"repo","url":"https://a.example.com","name":"A","origin":null,"package_count":3,"last_refreshed":null}\n'
        """#
        let store = RepoStore(runner: runner)
        do {
            _ = try await store.loadRepos(argsOverride: ["-c", script])
            XCTFail("expected loadRepos to throw on a truncated stream")
        } catch {
            // expected
        }
    }

    /// The rule every other mutating store already follows: the write landed
    /// in config.yaml, so a refresh that fails afterward is "it worked, the
    /// list is stale" — `lastError`, not a throw. This used to rethrow, which
    /// made ReposView clear nothing, keep the URL in the field, and tell the
    /// user the repo wasn't added, about a repo that was.
    @MainActor
    func test_addRepo_reports_reload_failure_without_throwing() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let addScript = #"""
        printf '{"type":"repo-added","url":"https://a.example.com","name":"A","origin":null,"package_count":3,"last_refreshed":null}\n'
        """#
        let store = RepoStore(runner: runner, cliArgs: ["-c", "printf 'boom\n' >&2; exit 1"])

        try await store.addRepo(
            url: "https://a.example.com", argsOverride: ["-c", addScript]
        )

        XCTAssertEqual(
            store.fetchResult, .status("Added A — 3 packages"), "the add itself succeeded"
        )
        XCTAssertTrue(
            store.lastError?.contains("couldn't refresh") == true,
            "got: \(store.lastError ?? "nil")"
        )
    }

    @MainActor
    func test_removeRepo_reports_reload_failure_without_throwing() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let listScript = #"""
        printf '{"type":"repo","url":"https://a.example.com","name":"A","origin":null,"package_count":1,"last_refreshed":null}\n{"type":"repos-end","count":1}\n'
        """#
        let pkgScript = #"""
        printf '{"type":"repo-package","package_id":"com.example.alpha","name":"Alpha","version":"1.0","description":"d","author":"a","section":"Tweaks","filename":"debs/alpha.deb","size_bytes":100,"sha256":null,"depiction":null,"download_url":"https://a.example.com/debs/alpha.deb"}\n{"type":"repo-packages-end","url":"https://a.example.com","count":1}\n'
        """#
        // The reload command is the one that fails; the remove itself succeeds.
        let store = RepoStore(runner: runner, cliArgs: ["-c", "printf 'boom\n' >&2; exit 1"])
        _ = try await store.loadRepos(argsOverride: ["-c", listScript])
        _ = try await store.loadPackages(
            repoURL: "https://a.example.com", refresh: false, argsOverride: ["-c", pkgScript]
        )
        XCTAssertFalse(store.packages.isEmpty, "precondition: a repo is open")

        let removeScript = #"printf '{"type":"repo-removed","url":"https://a.example.com"}\n'"#
        try await store.removeRepo(
            url: "https://a.example.com", argsOverride: ["-c", removeScript]
        )

        XCTAssertTrue(
            store.lastError?.contains("couldn't refresh") == true,
            "got: \(store.lastError ?? "nil")"
        )
        // The pane for the removed repo still has to close: a stale reload is
        // no reason to keep showing packages from a repo that is gone.
        XCTAssertTrue(store.packages.isEmpty)
        XCTAssertNil(store.packagesRepoURL)
    }

    /// The other half: a mutation that genuinely fails must still throw, or
    /// the view has nothing to report.
    @MainActor
    func test_addRepo_throws_when_the_cli_fails() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = RepoStore(runner: runner)
        do {
            try await store.addRepo(
                url: "https://a.example.com",
                argsOverride: ["-c", "printf 'not a repo\n' >&2; exit 1"]
            )
            XCTFail("expected addRepo to throw when the CLI exits non-zero")
        } catch {
            XCTAssertNil(store.lastError, "a failed add is the thrown error, not a stale note")
        }
    }

    @MainActor
    func test_loadPackages_parses_repo_package_events() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let script = #"""
        printf '{"type":"repo-package","package_id":"com.example.alpha","name":"Alpha","version":"1.0","description":"d","author":"a","section":"Tweaks","filename":"debs/alpha.deb","size_bytes":100,"sha256":"abc","depiction":null,"download_url":"https://a.example.com/debs/alpha.deb"}\n{"type":"repo-packages-end","url":"https://a.example.com","count":1}\n'
        """#
        let store = RepoStore(runner: runner)
        let pkgs = try await store.loadPackages(
            repoURL: "https://a.example.com", refresh: false, argsOverride: ["-c", script]
        )
        XCTAssertEqual(pkgs.count, 1)
        XCTAssertEqual(pkgs[0].downloadURL, "https://a.example.com/debs/alpha.deb")
    }

    @MainActor
    func test_loadPackages_throws_when_stream_truncated() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        // a repo-package event but NO repo-packages-end terminator
        let script = #"""
        printf '{"type":"repo-package","package_id":"com.example.alpha","name":"Alpha","version":"1.0","description":"d","author":"a","section":"Tweaks","filename":"debs/alpha.deb","size_bytes":100,"sha256":"abc","depiction":null,"download_url":"https://a.example.com/debs/alpha.deb"}\n'
        """#
        let store = RepoStore(runner: runner)
        do {
            _ = try await store.loadPackages(
                repoURL: "https://a.example.com", refresh: false, argsOverride: ["-c", script]
            )
            XCTFail("expected loadPackages to throw on a truncated stream")
        } catch {
            // expected
        }
    }

    // MARK: Selection look and the Downloaded mark

    /// The repo list takes the inset style the Library's other lists use, not
    /// the sidebar style, which draws an unfocused selection near-black on the
    /// pane's plain background. A list's style can't be read back from a
    /// hosted window, so this reads the source.
    func test_the_repo_list_uses_the_inset_style() throws {
        let url = try SourceScan.appSources().appendingPathComponent("Views/Repos/ReposView.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains(".listStyle(.inset)"), "inset list")
        XCTAssertFalse(text.contains(".listStyle(.sidebar)"), "no sidebar list")
    }

    /// A package row whose file is in the library says Downloaded in place of
    /// its Download button.
    @MainActor
    func test_a_package_row_says_downloaded_only_when_its_file_is_in_the_library() async throws {
        try AccessibilityTree.requireServed()
        let (store, _) = try await pane(try paneCLI())
        func state(_ files: Set<String>) throws -> (marked: Bool, buttons: Int) {
            let box = hosted(ReposView(store: store, selectedRepo: Self.repoURL, downloadedFilenames: files),
                             size: CanisterStoreTests.paneSize)
            settle(box)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            return (nodes.contains { ($0.value as? String) == "Downloaded" },
                    nodes.filter { $0.role == kAXButtonRole && $0.name == "Download" }.count)
        }
        let held = try state(["com.example.exampletweak_1.0.0.deb"])
        XCTAssertTrue(held.marked, "marked when held")
        XCTAssertEqual(held.buttons, 1, "only the column header when held")
        let empty = try state([])
        XCTAssertFalse(empty.marked, "unmarked when not held")
        XCTAssertEqual(empty.buttons, 2, "header and the row's button")
    }
}
