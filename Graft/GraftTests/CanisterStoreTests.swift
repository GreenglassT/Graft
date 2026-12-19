import ApplicationServices
import SwiftUI
import XCTest
@testable import Graft

final class CanisterStoreTests: XCTestCase {
    private static let fetchEnd = #"{"type":"canister-fetch-end","ok":true,"filename":"com.example.ctweak_1.0.deb","path":"/x/com.example.ctweak_1.0.deb","size_bytes":2048,"error":null}"#

    /// A package's button, its column and its progress say Download. A
    /// Download that lands keeps the facts the pane words: the package's
    /// name as the result listed it, the file and its size.
    @MainActor
    func test_the_download_words() async throws {
        XCTAssertEqual(CanisterView.downloadLabel, "Download")
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = CanisterStore(runner: runner)
        try await store.fetch("com.example.ctweak", name: "C Tweak",
                              argsOverride: ["-c", "printf '%s\\n' '\(Self.fetchEnd)'"])
        XCTAssertEqual(store.fetchResult, .downloaded(DownloadedTweak(
            name: "C Tweak", filename: "com.example.ctweak_1.0.deb", sizeBytes: 2048
        )))
    }

    /// The line after a Download, worded once for Canister and Repos: the
    /// package's name, and the file's only when the package has none; the
    /// file and its size in the tooltip, after the whole sentence, in the
    /// size format every other file in Graft is shown in (`fileSize`,
    /// 1000-based).
    @MainActor
    func test_the_downloaded_line_in_words() {
        let named = DownloadedTweak(
            name: "example-tweak", filename: "example-tweak_1.0.0_iphoneos-arm64.deb", sizeBytes: 19_000
        )
        XCTAssertEqual(DownloadedTweakLine.text(named), "Downloaded example-tweak. Attach it from an app's page.")
        XCTAssertEqual(DownloadedTweakLine.fileDetails(named), "example-tweak_1.0.0_iphoneos-arm64.deb, 19 KB")
        XCTAssertEqual(DownloadedTweakLine.help(named),
                       "Downloaded example-tweak. Attach it from an app's page.\n"
                       + "example-tweak_1.0.0_iphoneos-arm64.deb, 19 KB")
        for missing in [nil, "", "  "] as [String?] {
            let unnamed = DownloadedTweak(name: missing, filename: "com.example.ctweak_1.0.deb", sizeBytes: 2048)
            XCTAssertEqual(DownloadedTweakLine.text(unnamed),
                           "Downloaded com.example.ctweak_1.0.deb. Attach it from an app's page.",
                           "name \(String(describing: missing))")
        }
        let large = DownloadedTweak(name: "example-tweak", filename: "example-tweak.deb", sizeBytes: 1_500_000)
        XCTAssertEqual(DownloadedTweakLine.fileDetails(large), "example-tweak.deb, 1.5 MB")
    }

    /// The pane's next Download or search drops the line: any search, an
    /// empty one too.
    @MainActor
    func test_a_search_drops_the_downloaded_line() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = CanisterStore(runner: runner)
        for query in ["example", "  "] {
            try await store.fetch("com.example.ctweak", name: "C Tweak",
                                  argsOverride: ["-c", "printf '%s\\n' '\(Self.fetchEnd)'"])
            guard case .downloaded? = store.fetchResult else {
                return XCTFail("premise: the download landed: \(String(describing: store.fetchResult))")
            }
            _ = try await store.search(query: query, argsOverride: ["-c", "true"])
            XCTAssertNil(store.fetchResult, "after a search for \"\(query)\"")
        }
    }

    // MARK: The pane after a Download

    /// Canister in the narrowest window: the window's minimum width less the
    /// sidebar's usual width.
    static let paneSize = NSSize(width: Metrics.windowMinWidth - 260, height: 500)
    static let sentence = "Downloaded example-tweak. Attach it from an app's page."
    static let tooltip = sentence + "\nexample-tweak_1.0.0_iphoneos-arm64.deb, 19 KB"

    /// A stand-in `graft` for the pane: a search lists one package,
    /// example-tweak, from `repository`; a Download lands as
    /// example-tweak_1.0.0_iphoneos-arm64.deb, 19,000 bytes. With
    /// `failAfterFirst`, every Download after the first fails as the CLI
    /// does, on stderr with exit 9. Nothing leaves this Mac.
    @MainActor
    static func paneCLI(test: XCTestCase, failAfterFirst: Bool = false,
                        repository: String = "example-repo") throws -> ScriptCLI {
        let result = #"{"type":"canister-result","package_id":"com.example.exampletweak","name":"example-tweak","version":"1.0.0","description":"x","author":"a","section":"Tweaks","repository_id":"\#(repository)","price":"Free","size_bytes":19000,"depiction":null}"#
        let searchEnd = #"{"type":"canister-search-end","count":1}"#
        return try ScriptCLI("""
        case " $* " in
          *" --search "*) printf '%s\\n' '\(result)' '\(searchEnd)' ;;
          *" --fetch "*)
            if [ \(failAfterFirst ? 1 : 0) = 1 ] && [ -e "$0.fetched" ]; then
              echo 'error: not a .deb of com.example.exampletweak' >&2; exit 9
            fi
            : > "$0.fetched"
            printf '%s\\n' '\(DownloadedLineProbe.fetchEnd)' ;;
        esac
        exit 0
        """, test: test)
    }

    @MainActor
    private static func landed(_ store: CanisterStore) -> Bool {
        if case .downloaded? = store.fetchResult { return true }
        return false
    }

    /// After a Download, a line under the toolbar names the tweak by the
    /// result's name and says where to attach it, at body size in the text
    /// color; its tooltip is the sentence, then the file and its size. The
    /// toolbar keeps its count.
    @MainActor
    func test_after_a_download_the_pane_says_which_tweak_and_where_to_attach_it() async throws {
        try AccessibilityTree.requireServed()
        let cli = try Self.paneCLI(test: self)
        let store = CanisterStore(runner: cli.runner)
        _ = try await store.search(query: "example")
        let box = hosted(CanisterView(store: store), size: Self.paneSize)
        settle(box)
        try DownloadedLineProbe.clickDownload(in: box)
        await eventually({ Self.landed(store) }, timeout: 10, "the download lands")
        settle(box)
        let line = try DownloadedLineProbe.assertLine(Self.sentence, help: Self.tooltip, in: box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains("1 result"), "the toolbar keeps its count: \(texts)")
        let search = nodes.first { $0.role == kAXButtonRole && $0.name == "Search" }
        let searchFrame = search.flatMap(AccessibilityTree.frame(of:))
        let below = try XCTUnwrap(searchFrame, "the Search button's frame")
        XCTAssertGreaterThan(line.minY, below.maxY, "under the toolbar: \(line) against \(below)")
    }

    /// A Download that fails keeps its banner, in the CLI's words, and leaves
    /// no line: each Download clears the last one's line as it starts.
    @MainActor
    func test_a_download_that_fails_keeps_its_banner_and_leaves_no_line() async throws {
        try AccessibilityTree.requireServed()
        let cli = try Self.paneCLI(test: self, failAfterFirst: true)
        let store = CanisterStore(runner: cli.runner)
        _ = try await store.search(query: "example")
        let box = hosted(CanisterView(store: store), size: Self.paneSize)
        settle(box)
        try DownloadedLineProbe.clickDownload(in: box)
        await eventually({ Self.landed(store) }, timeout: 10, "the first download lands")
        settle(box)
        try DownloadedLineProbe.clickDownload(in: box)
        await eventually({ store.lastError != nil }, timeout: 10, "the second download fails")
        settle(box)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains(Self.sentence), "no line after a failure: \(texts)")
        XCTAssertTrue(texts.contains("Couldn't finish that"), "the banner's title: \(texts)")
        XCTAssertTrue(texts.contains { $0.contains("Not a .deb of com.example.exampletweak") },
                      "the CLI's words: \(texts)")
        XCTAssertTrue(texts.contains("1 result"), "the toolbar's count: \(texts)")
    }

    /// A repository's chip, hosted alone at its own size, as the Repo
    /// column draws it: its width, read off the tree.
    @MainActor
    private func wholeChipWidth(_ id: String) throws -> CGFloat {
        let box = hosted(TagChip(label: id).lineLimit(1).help(id).fixedSize().padding(8), width: 600)
        settle(box, seconds: 0.2)
        defer { takeDown(box) }
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let chip = nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String ?? $0.name) == id }
        let read = chip.flatMap(AccessibilityTree.frame(of:))
        return try XCTUnwrap(read, "the chip alone has no frame").width
    }

    /// Canister `width` wide, searched, listing one result from `repository`:
    /// its chip's words in the Repo column, their frame and tooltip.
    @MainActor
    private func repoChip(_ repository: String, width: CGFloat) async throws -> (frame: CGRect, help: String?) {
        let cli = try Self.paneCLI(test: self, repository: repository)
        let store = CanisterStore(runner: cli.runner)
        _ = try await store.search(query: "example")
        let box = hosted(CanisterView(store: store), size: NSSize(width: width, height: Metrics.windowMinHeight))
        settle(box)
        defer { takeDown(box) }
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let chip = nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String ?? $0.name) == repository }
        let found = try XCTUnwrap(chip, "no chip for \(repository) at \(width) pt: \(nodes.compactMap { $0.value as? String })")
        let read = AccessibilityTree.frame(of: found)
        return (try XCTUnwrap(read, "the chip has no frame"), found.help)
    }

    /// The Repo column shows a result's chip whole where the pane has room,
    /// as in a 1200-point window (a 940-point pane, Package keeping its
    /// width in the default window); where it hasn't, as for a long
    /// repository in the narrowest pane, the chip is cut, whole in its
    /// tooltip. In the default window the table is as it was.
    @MainActor
    func test_the_repo_chip_is_whole_where_there_is_room_and_whole_in_its_tooltip() async throws {
        try AccessibilityTree.requireServed()
        XCTAssertEqual(CanisterView.repoWidth(for: ["example-repo"], paneWidth: PaneFit.defaultWidths[0]),
                       CanisterView.repoLeast, "the default window's Repo")
        let short = "example-repo"
        let whole = try wholeChipWidth(short)
        let roomy = try await repoChip(short, width: 940)
        XCTAssertEqual(roomy.frame.width, whole, accuracy: 0.5, "\(short) whole at 940 pt")
        XCTAssertEqual(roomy.help, short, "its tooltip")

        let long = "example-repository-with-a-much-longer-identifier"
        let wholeLong = try wholeChipWidth(long)
        let narrow = try await repoChip(long, width: PaneFit.widestSidebarWidth)
        XCTAssertLessThan(narrow.frame.width, wholeLong - 1, "premise: cut at 540 pt: \(narrow.frame.width) of \(wholeLong)")
        XCTAssertEqual(narrow.help, long, "the cut chip is whole in its tooltip")
    }

    /// A failed download keeps its failure in the CLI's words, headed by the
    /// action, so the banner the page shows names what failed.
    @MainActor
    func test_a_failed_download_is_reported_as_a_download() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = CanisterStore(runner: runner)
        do {
            try await store.fetch("com.example.ctweak", argsOverride: ["-c", "exit 9"])
            XCTFail("expected a failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.hasPrefix("Download"), error.localizedDescription)
            XCTAssertNil(store.fetchResult)
        }
    }

    @MainActor
    func test_search_parses_canister_result_events() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let script = #"""
        printf '{"type":"canister-result","package_id":"com.example.ctweak","name":"C Tweak","version":"1.0","description":"x","author":"a","section":"Tweaks","repository_id":"havoc","price":"Free","size_bytes":100,"depiction":null}\n{"type":"canister-result","package_id":"com.example.second","name":"Two","version":"2.0","description":"y","author":"b","section":"Tweaks","repository_id":"chariz","price":"Free","size_bytes":200,"depiction":null}\n{"type":"canister-search-end","count":2}\n'
        """#
        let store = CanisterStore(runner: runner)
        let results = try await store.search(query: "x", argsOverride: ["-c", script])
        XCTAssertEqual(results.count, 2)
        XCTAssertEqual(results[0].packageId, "com.example.ctweak")
        XCTAssertEqual(results[1].repositoryId, "chariz")
        XCTAssertTrue(store.hasSearched)
    }

    /// A fetch from a search result takes that result's repository only, so
    /// another repository listing the same id at a higher version can't win
    /// it (2.3.1 A1). A fetch with no repository says none.
    @MainActor
    func test_a_fetch_from_a_result_names_its_repository() {
        XCTAssertEqual(CanisterStore.fetchArguments("com.example.ctweak", repository: "examplerepo"),
                       ["--json", "--fetch", "com.example.ctweak", "--fetch-repository", "examplerepo"])
        XCTAssertEqual(CanisterStore.fetchArguments("com.example.ctweak", repository: nil),
                       ["--json", "--fetch", "com.example.ctweak"])
        XCTAssertEqual(CanisterStore.fetchArguments("com.example.ctweak", repository: ""),
                       ["--json", "--fetch", "com.example.ctweak"])
    }

    // MARK: The Downloaded mark

    /// A row is downloaded when the library holds its file: the id and
    /// version exactly, then an architecture or the extension. Another
    /// version, another package, and an id or version that only shares the
    /// start are not.
    func test_a_row_is_downloaded_only_when_its_file_is_in_the_library() {
        let files: Set<String> = [
            "com.a.b_1.0_iphoneos-arm64.deb", "com.a.bc_2.0.deb", "com.a.d_1.0.1.deb", "com.a.e_1.0_a.deb",
            "com.a.e_1.0_b.deb",
        ]
        XCTAssertEqual(DownloadedMark.filename(packageId: "com.a.b", version: "1.0", in: files),
                       "com.a.b_1.0_iphoneos-arm64.deb", "arch suffix")
        XCTAssertEqual(DownloadedMark.filename(packageId: "com.a.bc", version: "2.0", in: files),
                       "com.a.bc_2.0.deb", "no arch")
        XCTAssertNil(DownloadedMark.filename(packageId: "com.a.b", version: "2.0", in: files), "other version")
        XCTAssertNil(DownloadedMark.filename(packageId: "com.a.bc", version: "1.0", in: files), "other package")
        XCTAssertNil(DownloadedMark.filename(packageId: "com.a.c", version: "2.0", in: files), "other package")
        XCTAssertNil(DownloadedMark.filename(packageId: "com.a", version: "b_1.0", in: files), "id prefix")
        XCTAssertNil(DownloadedMark.filename(packageId: "com.a.d", version: "1.0", in: files), "version prefix")
        XCTAssertEqual(DownloadedMark.filename(packageId: "com.a.e", version: "1.0", in: files),
                       "com.a.e_1.0_a.deb", "several arches: the first by name")
        XCTAssertNil(DownloadedMark.filename(packageId: "com.a.b", version: "1.0", in: []), "empty library")
        XCTAssertEqual(DownloadedMark.label, "Downloaded")
        XCTAssertEqual(DownloadedMark.help("x_1.deb"),
                       "In your tweaks: x_1.deb. Delete it there to download it again.")
        // The CLI's name for a file: anything but letters, digits and .+~- is _.
        let odd: Set<String> = ["com.a.f_1_2.0_iphoneos-arm64.deb", "com.a.g_1_0_beta.deb", "h_1.0.deb"]
        XCTAssertEqual(DownloadedMark.filename(packageId: "com.a.f", version: "1:2.0", in: odd),
                       "com.a.f_1_2.0_iphoneos-arm64.deb", "epoch")
        XCTAssertEqual(DownloadedMark.filename(packageId: "com.a.g", version: "1 0_beta", in: odd),
                       "com.a.g_1_0_beta.deb", "unsafe character")
        XCTAssertEqual(DownloadedMark.filename(packageId: ".h", version: "1.0", in: odd),
                       "h_1.0.deb", "leading dot dropped")
    }

    /// A Download in Canister or Repos leads to a library reload, which is
    /// what makes the row say Downloaded without a visit to Tweaks.
    @MainActor
    func test_a_download_reloads_the_library() async throws {
        final class Count { var n = 0 }
        let cli = try Self.paneCLI(test: self)
        let store = CanisterStore(runner: cli.runner)
        let repos = RepoStore(runner: cli.runner)
        let count = Count()
        _ = hosted(Color.clear.modifier(ReloadsLibraryOnDownload(canister: store, repos: repos) { count.n += 1 }),
                   size: Self.paneSize)
        _ = try await store.search(query: "example")
        try await store.fetch("com.example.exampletweak", repository: "example-repo", name: "example-tweak")
        await eventually({ count.n == 1 }, timeout: 10, "the reload after a Canister download")
        repos.fetchResult = .downloaded(DownloadedTweak(name: "x", filename: "x_1.deb", sizeBytes: 1))
        await eventually({ count.n == 2 }, timeout: 10, "the reload after a Repos download")
        repos.fetchResult = .status("Downloading x…")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(count.n, 2, "a status reloads nothing")
    }

    /// Canister and Repos read the library when they open, and ContentView's
    /// section load goes through that rule.
    func test_canister_and_repos_read_the_library_when_they_open() throws {
        XCTAssertTrue(DownloadedMark.readsLibrary(.canister))
        XCTAssertTrue(DownloadedMark.readsLibrary(.repos))
        XCTAssertFalse(DownloadedMark.readsLibrary(.builds))
        let url = try SourceScan.appSources().appendingPathComponent("Views/ContentView.swift")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("DownloadedMark.readsLibrary(section)"), "the section load asks the rule")
        XCTAssertTrue(text.contains("ReloadsLibraryOnDownload(canister: canisterStore, repos: repoStore)"),
                      "ContentView reloads the library after a download")
    }

    /// In the pane: the row whose file is in the library says Downloaded and
    /// has no Download button; otherwise it has the button.
    @MainActor
    func test_the_row_says_downloaded_only_when_its_file_is_in_the_library() async throws {
        try AccessibilityTree.requireServed()
        let cli = try Self.paneCLI(test: self)
        let store = CanisterStore(runner: cli.runner)
        _ = try await store.search(query: "example")
        func state(_ files: Set<String>) throws -> (marked: Bool, buttons: Int) {
            let box = hosted(CanisterView(store: store, downloadedFilenames: files), size: Self.paneSize)
            settle(box)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            return (nodes.contains { ($0.value as? String) == "Downloaded" },
                    nodes.filter { $0.role == kAXButtonRole && $0.name == "Download" }.count)
        }
        let held = try state(["com.example.exampletweak_1.0.0_iphoneos-arm64.deb"])
        XCTAssertTrue(held.marked, "marked when held")
        XCTAssertEqual(held.buttons, 1, "only the column header when held")
        let other = try state(["com.example.exampletweak_2.0.0.deb"])
        XCTAssertFalse(other.marked, "other version unmarked")
        XCTAssertEqual(other.buttons, 2, "header and the row's button")
    }
}

/// The line after a Download, read off a hosted Canister or Repos pane: both
/// panes' tests check the same line.
@MainActor
enum DownloadedLineProbe {
    /// The fetch's end as the CLI writes it: example-tweak_1.0.0_iphoneos-arm64.deb,
    /// 19,000 bytes.
    static let fetchEnd = #"{"type":"canister-fetch-end","ok":true,"filename":"example-tweak_1.0.0_iphoneos-arm64.deb","path":"/x/example-tweak_1.0.0_iphoneos-arm64.deb","size_bytes":19000,"error":null}"#

    /// Click the Download button in the pane's one row, through the window
    /// as a click goes: the row's, the lowest, not the column header's, which
    /// has the same name.
    static func clickDownload(in box: Hosted) throws {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let framed = nodes.filter { $0.role == kAXButtonRole && $0.name == "Download" }
            .compactMap { node in AccessibilityTree.frame(of: node) }
        let row = try XCTUnwrap(framed.max { $0.minY < $1.minY }, "no Download button")
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        click(at: NSPoint(x: row.midX - box.window.frame.minX,
                          y: (primaryHeight - row.midY) - box.window.frame.minY),
              in: box.window)
    }

    /// The height `sentence` takes at `width` in `font`, bounded as the line
    /// bounds it.
    static func height(of sentence: String, font: Font, width: CGFloat) -> CGFloat {
        NSHostingView(rootView: Text(sentence).font(font).lineLimit(DownloadedTweakLine.lines)
            .fixedSize(horizontal: false, vertical: true).frame(width: width)).fittingSize.height
    }

    /// The brightest pixel AppKit draws inside `frame`, an accessibility
    /// frame in `window`, on the pane's dark background: 0.99 for text in
    /// `Palette.text`, 0.65 in `Palette.textDim`.
    static func brightest(in frame: CGRect, of window: NSWindow) throws -> CGFloat {
        let content = try XCTUnwrap(window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        let onScreen = window.convertToScreen(content.convert(content.bounds, to: nil))
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let top = primaryHeight - onScreen.maxY
        let scale = CGFloat(picture.pixelsWide) / content.bounds.width
        let xs = max(0, Int(((frame.minX - onScreen.minX) * scale).rounded(.down)))
            ..< min(picture.pixelsWide, Int(((frame.maxX - onScreen.minX) * scale).rounded(.up)))
        let ys = max(0, Int(((frame.minY - top) * scale).rounded(.down)))
            ..< min(picture.pixelsHigh, Int(((frame.maxY - top) * scale).rounded(.up)))
        var lightest: CGFloat = 0
        for x in xs {
            for y in ys {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                lightest = max(lightest, color.brightnessComponent)
            }
        }
        return lightest
    }

    /// The line reads `sentence`, once, with `help` as its tooltip, at body
    /// size (a measured height, not a small one's) and in the text color (its
    /// brightest pixel near white, not the dim gray). Returns its frame.
    @discardableResult
    static func assertLine(_ sentence: String, help: String, in box: Hosted,
                           file: StaticString = #filePath, line: UInt = #line) throws -> CGRect {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }
        let matching = texts.filter { ($0.value as? String) == sentence }
        let shown = texts.compactMap { $0.value as? String }
        XCTAssertEqual(matching.count, 1, "the line, once: \(shown)", file: file, line: line)
        let node = try XCTUnwrap(matching.first, "no line", file: file, line: line)
        XCTAssertEqual(node.help, help, "its tooltip", file: file, line: line)
        let read = AccessibilityTree.frame(of: node)
        let frame = try XCTUnwrap(read, "the line's frame", file: file, line: line)
        let bodyLine = height(of: "Downloaded", font: AppFont.bodyMedium, width: 1000)
        let smallLine = height(of: "Downloaded", font: AppFont.monoSmall, width: 1000)
        XCTAssertGreaterThan(bodyLine, smallLine + 1,
                             "premise: a body line is taller than a small one: \(bodyLine) vs \(smallLine)",
                             file: file, line: line)
        let whole = height(of: sentence, font: AppFont.bodyMedium, width: frame.width + 1)
        XCTAssertEqual(frame.height, whole, accuracy: 1,
                       "body size, every line whole (\(whole) pt, a body line \(bodyLine) pt): \(frame)",
                       file: file, line: line)
        let drawn = try brightest(in: frame, of: box.window)
        XCTAssertGreaterThan(drawn, 0.9, "the text color, not dim: \(drawn)", file: file, line: line)
        return frame
    }
}
