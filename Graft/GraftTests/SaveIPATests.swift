import AppKit
import SwiftUI
import XCTest
@testable import Graft

/// Save IPA… on an app's page (2.5.1): the staged IPA builds would use, saved
/// as it is, where the user chooses (`SaveIPA`).
///
/// The Save panel is AppKit's and isn't hosted: a test passes its own
/// `StagedIPAFiles`, whose panel answers with a path in a scratch folder and
/// records what it was asked, and whose Show in Finder records the file. The
/// CLI is a script that answers `--list`, `--cached-ipa`, `--settings` and
/// `--save-ipa` from files this test writes.
@MainActor
final class SaveIPATests: XCTestCase {
    /// The CLI's words for an encrypted staged IPA (`cli.SAVE_ENCRYPTED`).
    private static let encrypted = "This IPA is still encrypted, so it would only run signed by Apple. "
        + "Get it from the App Store on this Mac, or dump it from a jailbroken device."

    // MARK: - The contract

    private let savedLine = #"{"type":"ipa-saved","app":"example","path":"/tmp/Example 1.0.ipa","version":"1.0","bundle_id":"com.example.app","size":4096,"sha256":"00ff","source":"/c/com.example.app_1.0.ipa","replaced":false,"dry_run":false}"#

    func test_ipa_saved_decodes() throws {
        guard case let .ipaSaved(record) = try BuildEvent.decode(line: savedLine) else {
            return XCTFail("expected .ipaSaved")
        }
        XCTAssertEqual(record.app, "example")
        XCTAssertEqual(record.path, "/tmp/Example 1.0.ipa")
        XCTAssertEqual(record.filename, "Example 1.0.ipa")
        XCTAssertEqual(record.version, "1.0")
        XCTAssertEqual(record.bundleId, "com.example.app")
        XCTAssertEqual(record.size, 4096)
        XCTAssertEqual(record.sha256, "00ff")
        XCTAssertEqual(record.source, "/c/com.example.app_1.0.ipa")
        XCTAssertFalse(record.replaced)
        XCTAssertFalse(record.dryRun)
    }

    func test_a_dry_runs_has_no_checksum() throws {
        let line = #"{"type":"ipa-saved","app":"example","path":"/tmp/x.ipa","version":"1.0","bundle_id":"com.example.app","size":10,"sha256":null,"source":"/c/a.ipa","replaced":false,"dry_run":true}"#
        guard case let .ipaSaved(record) = try BuildEvent.decode(line: line) else {
            return XCTFail("expected .ipaSaved")
        }
        XCTAssertNil(record.sha256)
        XCTAssertTrue(record.dryRun)
    }

    func test_a_save_is_not_part_of_a_build_stream() throws {
        XCTAssertNil(try BuildEvent.decode(line: savedLine).progress)
    }

    func test_cached_ipa_says_whether_this_cli_can_save_the_file() throws {
        func decoded(_ line: String) throws -> CachedIPARecord {
            guard case let .cachedIPA(record) = try BuildEvent.decode(line: line) else {
                XCTFail("expected .cachedIPA")
                return CachedIPARecord(exists: false, app: "", bundleId: "", version: "", filename: "",
                                       path: "", sizeBytes: 0)
            }
            return record
        }
        let base = #""type":"cached-ipa","app":"example","bundle_id":"com.example.app","version":"1.0","filename":"a.ipa","path":"/c/a.ipa","size_bytes":1"#
        XCTAssertTrue(try decoded("{\(base),\"exists\":true,\"save_ipa\":true}").savesIPA)
        XCTAssertFalse(try decoded("{\(base),\"exists\":true}").savesIPA, "an older CLI says nothing")
        XCTAssertFalse(try decoded("{\(base),\"exists\":false,\"save_ipa\":true}").savesIPA)
    }

    func test_the_flag_and_the_event_are_in_the_contract() {
        XCTAssertEqual(CLIContract.Flag.saveIPA, "--save-ipa")
        XCTAssertTrue(CLIContract.flagsUsed.contains("--save-ipa"))
        XCTAssertTrue(CLIContract.eventsHandled.contains("ipa-saved"))
    }

    // MARK: - When the page offers it

    private func cached(exists: Bool = true, saves: Bool = true, version: String = "21.16.2") -> CachedIPARecord {
        CachedIPARecord(
            exists: exists, app: "example", bundleId: exists ? "com.example.app" : "",
            version: exists ? version : "", filename: exists ? "com.example.app_\(version).ipa" : "",
            path: exists ? "/c/com.example.app_\(version).ipa" : "", sizeBytes: exists ? 1 : 0,
            savesIPA: exists && saves
        )
    }

    func test_it_is_offered_only_for_a_file_builds_would_use_from_a_cli_that_can_save_it() {
        XCTAssertFalse(SaveIPA.offers(nil), "nothing read yet")
        XCTAssertFalse(SaveIPA.offers(cached(exists: false)), "nothing staged")
        XCTAssertFalse(SaveIPA.offers(cached(saves: false)), "an older CLI")
        XCTAssertTrue(SaveIPA.offers(cached()))
    }

    // MARK: - The Save panel

    func test_the_suggested_name_is_the_sidebar_name_and_the_version() {
        XCTAssertEqual(StagedIPAFiles.suggestedName(appName: "Example", version: "21.16.2"), "Example 21.16.2.ipa")
        XCTAssertEqual(StagedIPAFiles.suggestedName(appName: "Ex/ample: Two", version: "1.0"), "Ex-ample- Two 1.0.ipa")
    }

    func test_the_panel_opens_on_the_desktop_first_then_in_the_last_folder() {
        let desktop = URL(fileURLWithPath: "/Users/someone/Desktop", isDirectory: true)
        XCTAssertEqual(SaveIPA.startFolder(last: "", desktop: desktop, isFolder: { _ in true }), desktop)
        XCTAssertEqual(
            SaveIPA.startFolder(last: "/Volumes/Spare/IPAs", desktop: desktop, isFolder: { _ in true }),
            URL(fileURLWithPath: "/Volumes/Spare/IPAs", isDirectory: true)
        )
        XCTAssertEqual(
            SaveIPA.startFolder(last: "/Volumes/Gone", desktop: desktop, isFolder: { _ in false }), desktop,
            "a folder that's gone opens on the desktop"
        )
    }

    func test_the_line_under_says_how_export_and_save_differ() {
        XCTAssertEqual(
            SaveIPA.differs,
            "Export IPA… adds your tweaks and Edit App options, ready to sign on your device. "
                + "Save IPA… is the app as Graft holds it: no tweaks, none of your account data. "
                + "Both are for your own use: don't share them."
        )
        XCTAssertEqual(SaveIPA.savedLine("Example 21.16.2.ipa"), "Saved Example 21.16.2.ipa")
        XCTAssertEqual(SaveIPA.label, "Save IPA…")
    }

    func test_the_tooltip_and_the_panel_say_what_the_file_is() {
        XCTAssertEqual(SaveIPA.help, "Save the IPA builds use, as Graft holds it: decrypted, unsigned, no tweaks.")
        XCTAssertEqual(
            SaveIPA.panelMessage, "The decrypted app as Graft holds it: unsigned, no tweaks. For your own use."
        )
    }

    /// A staged IPA came from the App Store, a drop or a dump, and nothing
    /// the page reads says which: `cached-ipa` names no source, and
    /// `ipa-saved`'s `source` is the staged file's path. So what Save IPA…
    /// says is what the file is, never where it came from.
    func test_its_words_name_no_source() {
        for text in [SaveIPA.help, SaveIPA.differs, SaveIPA.panelMessage] {
            for claim in ["App Store", "downloaded", "as it came"] {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(claim), "\"\(text)\" says \"\(claim)\"")
            }
        }
    }

    // MARK: - Graft's own folders

    private func scratch(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("graft-save-ipa-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func test_grafts_own_folders_are_refused() throws {
        let root = try scratch("own")
        let cache = root.appendingPathComponent("ipas", isDirectory: true)
        let built = root.appendingPathComponent("built", isDirectory: true)
        let mine = root.appendingPathComponent("Mine", isDirectory: true)
        for dir in [cache, built, mine] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let paths = SettingsPaths(
            configDir: root.path, cacheDir: cache.path, builtDir: built.path, stateDir: root.path,
            tweaksDir: root.path
        )

        let inCache = try XCTUnwrap(SaveIPA.refusal(for: cache.appendingPathComponent("Example.ipa"), paths: paths))
        XCTAssertTrue(inCache.contains("Graft's own folder for staged IPAs"), inCache)
        let inBuilt = try XCTUnwrap(SaveIPA.refusal(for: built.appendingPathComponent("Example.ipa"), paths: paths))
        XCTAssertTrue(inBuilt.contains("Graft's own folder for archived builds"), inBuilt)
        XCTAssertNil(SaveIPA.refusal(for: mine.appendingPathComponent("Example.ipa"), paths: paths))
        XCTAssertEqual(
            SaveIPA.refusal(for: mine.appendingPathComponent("Example.ipa"), paths: nil), SaveIPA.noSettings,
            "without Graft's paths it can't tell, so it refuses"
        )
    }

    // MARK: - The store

    /// A staged IPA's stand-in: bytes this test can recognize.
    private func stagedFile(in dir: URL) throws -> (url: URL, bytes: Data) {
        let url = dir.appendingPathComponent("com.example.app_1.0.ipa")
        let bytes = Data("PK staged IPA of com.example.app 1.0".utf8)
        try bytes.write(to: url)
        return (url, bytes)
    }

    /// The `--save-ipa` half of the stand-in CLI: copy `staged` to the path
    /// after the flag and say so, or refuse in the CLI's words.
    ///
    /// `logs` are `log` events (source, line) the CLI prints first; with
    /// `failAfterLogs` it then exits 1 without saying where it wrote.
    private static func saveBody(staged: URL, size: Int, refuse: Bool,
                                 logs: [(source: String, line: String)] = [],
                                 failAfterLogs: Bool = false) -> String {
        let logLines = logs.map { log in
            "printf '%s\\n' '{\"type\":\"log\",\"source\":\"\(log.source)\",\"line\":\"\(log.line.replacingOccurrences(of: "'", with: #"'\''"#))\"}'"
        }.joined(separator: "\n")
        if failAfterLogs {
            return """
            \(logLines)
            echo "error: the save failed" >&2
            exit 1
            """
        }
        if refuse {
            return """
            echo "error: \(encrypted)" >&2
            exit 5
            """
        }
        return """
        dest=""; prev=""
        for a in "$@"; do [ "$prev" = "--save-ipa" ] && dest="$a"; prev="$a"; done
        \(logLines)
        cp '\(staged.path)' "$dest" || exit 1
        printf '{"type":"ipa-saved","app":"example","path":"%s","version":"1.0","bundle_id":"com.example.app","size":\(size),"sha256":"00ff","source":"\(staged.path)","replaced":false,"dry_run":false}\\n' "$dest"
        """
    }

    func test_the_store_saves_through_a_staging_folder_and_places_the_file() async throws {
        let dir = try scratch("store")
        let (staged, bytes) = try stagedFile(in: dir)
        let out = dir.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let cli = try ScriptCLI(Self.saveBody(staged: staged, size: bytes.count, refuse: false), test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let destination = out.appendingPathComponent("Example 1.0.ipa")

        let saved = try await config.saveIPA(appName: "example", to: destination, replacing: false).record

        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        XCTAssertEqual(saved.path, destination.path, "the record names the file where the user chose")
        XCTAssertEqual(saved.filename, "Example 1.0.ipa")
        XCTAssertFalse(saved.replaced)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), ["Example 1.0.ipa"])
        let argv = try XCTUnwrap(cli.argv().first)
        XCTAssertTrue(argv.hasPrefix("--json example --save-ipa "), argv)
        XCTAssertFalse(argv.contains(destination.path), "the CLI writes into the staging folder: \(argv)")
        XCTAssertFalse(argv.contains(CLIContract.Flag.overwrite), "the placing replaces, not the CLI")
        let stagingFile = String(argv.dropFirst("--json example --save-ipa ".count))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: URL(fileURLWithPath: stagingFile).deletingLastPathComponent().path),
            "the staging folder is gone"
        )
    }

    func test_a_replace_the_panel_asked_for_replaces_the_file() async throws {
        let dir = try scratch("replace")
        let (staged, bytes) = try stagedFile(in: dir)
        let destination = dir.appendingPathComponent("Example 1.0.ipa")
        try Data("theirs".utf8).write(to: destination)
        let cli = try ScriptCLI(Self.saveBody(staged: staged, size: bytes.count, refuse: false), test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })

        let saved = try await config.saveIPA(appName: "example", to: destination, replacing: true).record

        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        XCTAssertTrue(saved.replaced)
    }

    func test_the_store_says_the_clis_refusal_in_its_words_and_saves_nothing() async throws {
        let dir = try scratch("refused")
        let (staged, bytes) = try stagedFile(in: dir)
        let out = dir.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let cli = try ScriptCLI(Self.saveBody(staged: staged, size: bytes.count, refuse: true), test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })

        do {
            _ = try await config.saveIPA(
                appName: "example", to: out.appendingPathComponent("Example.ipa"), replacing: false
            )
            XCTFail("an encrypted IPA was saved")
        } catch {
            XCTAssertEqual(error.localizedDescription, Self.encrypted)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [])
    }

    /// What the CLI says about the folder it was given is said in Save
    /// IPA…'s words, not Export IPA…'s (review of 2.5.1).
    func test_the_stores_errors_name_the_saves_temporary_folder() async throws {
        let dir = try scratch("folder-words")
        let out = dir.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let cli = try ScriptCLI("""
            dest=""; prev=""
            for a in "$@"; do [ "$prev" = "--save-ipa" ] && dest="$a"; prev="$a"; done
            echo "error: no space on the disk $(dirname "$dest") is on" >&2
            exit 5
            """, test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })

        do {
            _ = try await config.saveIPA(
                appName: "example", to: out.appendingPathComponent("Example.ipa"), replacing: false
            )
            XCTFail("a failed save was reported as saved")
        } catch {
            XCTAssertEqual(error.localizedDescription, "no space on the disk the save's temporary folder is on")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), [])
    }

    // MARK: - The page

    /// What the test's Save panel was asked, and what Show in Finder showed.
    private final class PanelLog {
        var asked: [(name: String, folder: URL?)] = []
        var revealed: [URL] = []
    }

    private struct Page {
        let hosted: Hosted
        let config: ConfigStore
        let log: PanelLog
        let defaults: UserDefaults
        let destination: URL
        let staged: URL
        let stagedBytes: Data
    }

    /// The page for `example` ("Example" in the sidebar), its IPA staged at
    /// 1.0 unless `staged` is false, from a CLI that can save it unless
    /// `older`; `--save-ipa` saves or, with `refuse`, says the IPA is still
    /// encrypted. The Save panel answers `Out/<the name it suggested>`.
    /// `advanced`, when set, is the app's advanced options and platform
    /// (`AdvancedOptionsTests.appLine`), as a 2.6 CLI lists them.
    private func page(staged isStaged: Bool = true, older: Bool = false, refuse: Bool = false,
                      logs: [(source: String, line: String)] = [], failAfterLogs: Bool = false,
                      advanced: [String: Any]? = nil) async throws -> Page {
        try AccessibilityTree.requireServed()
        let dir = try scratch("page")
        let (staged, bytes) = try stagedFile(in: dir)
        let out = dir.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let cache = dir.appendingPathComponent("ipas", isDirectory: true)
        let built = dir.appendingPathComponent("built", isDirectory: true)
        for folder in [cache, built] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let appLine = advanced.map { AdvancedOptionsTests.appLine(advanced: $0) }
            ?? #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"Example","delivery":"livecontainer","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
        let cachedLine = isStaged
            ? #"{"type":"cached-ipa","app":"example","exists":true,"bundle_id":"com.example.app","version":"1.0","filename":"com.example.app_1.0.ipa","path":"\#(staged.path)","size_bytes":\#(bytes.count)\#(older ? "" : #","save_ipa":true"#)}"#
            : #"{"type":"cached-ipa","app":"example","exists":false}"#
        let settingsLine = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":null,"signing_profile":null,"signing_team_id":null,"paths_are_defaults":true,"paths":{"config_dir":"\#(dir.path)","cache_dir":"\#(cache.path)","built_dir":"\#(built.path)","state_dir":"\#(dir.path)","tweaks_dir":"\#(dir.path)"}}"#
        // The App Store has the version staged, so the row under the IPA
        // line offers Get Again.
        let cachedVersion = isStaged ? "\"1.0\"" : "null"
        let checkLine = #"{"type":"appstore-version","app":"example","bundle_id":"com.example.app","store_version":"1.0","cached_version":\#(cachedVersion),"update_available":\#(!isStaged),"error":null}"#
        let cli = try ScriptCLI("""
            case " $* " in
              *" --list "*) printf '%s\\n' '\(appLine)'; exit 0 ;;
              *" --cached-ipa "*) printf '%s\\n' '\(cachedLine)'; exit 0 ;;
              *" --settings "*) printf '%s\\n' '\(settingsLine)'; exit 0 ;;
              *" --appstore-check "*) printf '%s\\n' '\(checkLine)'; exit 0 ;;
              *" --save-ipa "*)
            \(Self.saveBody(staged: staged, size: bytes.count, refuse: refuse, logs: logs, failAfterLogs: failAfterLogs))
                exit 0 ;;
            esac
            exit 0
            """, test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let apps = try await config.loadApps()
        let app = try XCTUnwrap(apps.first)
        let log = PanelLog()
        let files = StagedIPAFiles(
            reveal: { log.revealed.append($0) },
            chooseSaveURL: { _ in nil },
            copy: { _, _ in XCTFail("the page's save copies through the CLI") },
            chooseAppIPASaveURL: { name, folder in
                log.asked.append((name, folder))
                return out.appendingPathComponent(name)
            }
        )
        let suite = "graft-save-ipa-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let runner = cli.runner
        let pane = AppDetailView(
            app: app, runner: runner, store: config, artwork: ArtworkStore(runner: runner),
            devices: DevicesStore(runner: runner), tweaksStore: TweaksStore(runner: runner),
            staged: StagedIPAStore(runner: runner),
            appStore: AppStoreStore(runner: runner, shell: NoAdminShell()),
            liveContainer: LiveContainerStore(runner: runner),
            settings: SettingsStore(runner: runner), showSettings: {}, playCover: .inert,
            files: files
        )
        .defaultAppStorage(defaults)
        let hosted = hosted(pane, size: NSSize(width: 900, height: 1000))
        // The page has read the staged IPA once it has asked `--cached-ipa`
        // and the "IPA:" line names the answer ("none yet" is also what it
        // says before it asks).
        let named = isStaged ? "com.example.app_1.0.ipa" : "none yet"
        let deadline = Date().addingTimeInterval(5)
        func read() throws -> Bool {
            guard cli.argv().contains(where: { $0.contains(CLIContract.Flag.cachedIPA) }) else { return false }
            return try AccessibilityTree.texts(in: hosted.window).contains(named)
        }
        while !(try read()) {
            guard Date() < deadline else {
                throw NotShown(what: named, shown: try AccessibilityTree.texts(in: hosted.window), argv: cli.argv())
            }
            // Awaited, so the page's own tasks (its `--cached-ipa`) run.
            try await Task.sleep(nanoseconds: 100_000_000)
            settle(hosted, seconds: 0.05)
        }
        // The answer's own redraw, for a page that read "nothing staged".
        try await Task.sleep(nanoseconds: 200_000_000)
        settle(hosted, seconds: 0.05)
        return Page(
            hosted: hosted, config: config, log: log, defaults: defaults,
            destination: out.appendingPathComponent("Example 1.0.ipa"), staged: staged, stagedBytes: bytes
        )
    }

    private struct NotShown: Error, CustomStringConvertible {
        let what: String
        let shown: [String]
        let argv: [String]
        var description: String { "the page never showed \(what): \(shown); the CLI ran \(argv)" }
    }

    private func buttons(_ page: Page) throws -> [String] {
        try AccessibilityTree.nodes(in: page.hosted.window).filter { $0.role == kAXButtonRole }.map(\.name)
    }

    /// Wait until the page shows `text`, failing the test if it doesn't.
    private func waitToShow(_ text: String, on page: Page, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !(try AccessibilityTree.texts(in: page.hosted.window)).contains(text) {
            guard Date() < deadline else {
                let shown = try AccessibilityTree.texts(in: page.hosted.window)
                return XCTFail("never showed \(text): \(shown)", file: file, line: line)
            }
            try await Task.sleep(nanoseconds: 100_000_000)
            settle(page.hosted, seconds: 0.05)
        }
    }

    func test_the_page_offers_save_ipa_and_saves_the_file_builds_use() async throws {
        let page = try await page()
        let shown = try buttons(page)
        XCTAssertTrue(shown.contains(SaveIPA.label), "\(shown)")
        XCTAssertTrue(shown.contains(AppDetailView.exportLabel), "Export IPA… is on the page: \(shown)")
        XCTAssertTrue(try AccessibilityTree.texts(in: page.hosted.window).contains(SaveIPA.differs),
                      "the line under says how the two differ")

        try clickButton(named: SaveIPA.label, in: page.hosted.window)
        try await waitToShow(SaveIPA.savedLine("Example 1.0.ipa"), on: page)

        // The Save panel: the sidebar name and the version, on the Desktop.
        let asked = try XCTUnwrap(page.log.asked.first)
        XCTAssertEqual(asked.name, "Example 1.0.ipa")
        XCTAssertEqual(asked.folder?.lastPathComponent, "Desktop", "the first panel opens on the Desktop")
        // The file builds use, byte for byte, where the panel said.
        XCTAssertEqual(try Data(contentsOf: page.destination), page.stagedBytes)
        // The next panel opens where this one saved, and the line saying how
        // the two differ stays.
        XCTAssertEqual(
            page.defaults.string(forKey: SaveIPA.folderKey),
            page.destination.deletingLastPathComponent().path
        )
        XCTAssertTrue(try AccessibilityTree.texts(in: page.hosted.window).contains(SaveIPA.differs))

        // Show in Finder shows the saved file, not the staged one.
        try clickButton(named: AppDetailView.showInFinderLabel, in: page.hosted.window)
        try await Task.sleep(nanoseconds: 100_000_000)
        settle(page.hosted)
        XCTAssertEqual(page.log.revealed, [page.destination])

        try clickButton(named: SaveIPA.label, in: page.hosted.window)
        let deadline = Date().addingTimeInterval(5)
        while page.log.asked.count < 2, Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            settle(page.hosted, seconds: 0.05)
        }
        XCTAssertEqual(page.log.asked.count, 2)
        XCTAssertEqual(page.log.asked.last?.folder?.path, page.destination.deletingLastPathComponent().path,
                       "the next panel opens in the folder last used")
    }

    // MARK: - Where it sits

    /// An element's frame, from the accessibility tree: top-left based on
    /// the primary screen, as `clickButton` reads it.
    private static func frame(of node: AccessibilityTree.Node) -> CGRect? {
        let element = node.element
        return AccessibilityTree.offMain { () -> CGRect? in
            guard let position = AccessibilityTree.attribute(element, kAXPositionAttribute),
                  let size = AccessibilityTree.attribute(element, kAXSizeAttribute)
            else { return nil }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return CGRect(origin: origin, size: extent)
        } ?? nil
    }

    /// Export IPA… and Save IPA… are the first things to press once an IPA
    /// is staged, so they have Get Again's weight: the same button style at
    /// the same size, so the same height, with Save IPA… ending in the
    /// right-hand column Get Again ends in and Export IPA… left of it. Both
    /// sit on the IPA line, beside the file, above the App Store row.
    func test_export_and_save_have_get_agains_weight_on_the_ipa_line() async throws {
        let page = try await page()
        let deadline = Date().addingTimeInterval(5)
        var shown = try buttons(page)
        while !shown.contains(AppStoreSourceRow.getAgainButton) {
            guard Date() < deadline else { return XCTFail("never offered Get Again: \(shown)") }
            try await Task.sleep(nanoseconds: 100_000_000)
            settle(page.hosted, seconds: 0.05)
            shown = try buttons(page)
        }
        let nodes = try AccessibilityTree.nodes(in: page.hosted.window)
        func frame(_ name: String, role: String = kAXButtonRole) throws -> CGRect {
            let node = try XCTUnwrap(nodes.first {
                $0.role == role && (role == kAXStaticTextRole ? ($0.value as? String) == name : $0.name == name)
            }, "no \(name) on the page")
            return try XCTUnwrap(Self.frame(of: node), "\(name) has no frame")
        }
        let save = try frame(SaveIPA.label)
        let export = try frame(AppDetailView.exportLabel)
        let again = try frame(AppStoreSourceRow.getAgainButton)
        let file = try frame("com.example.app_1.0.ipa", role: kAXStaticTextRole)

        XCTAssertEqual(export.height, again.height, accuracy: 0.5,
                       "Export IPA… is \(export.height)pt tall and Get Again \(again.height)pt: not the same size")
        XCTAssertLessThanOrEqual(export.maxX, save.minX, "Export IPA… sits left of Save IPA…")
        XCTAssertEqual(export.midY, file.midY, accuracy: export.height / 2,
                       "Export IPA… is on the IPA line, beside the file")

        XCTAssertEqual(save.height, again.height, accuracy: 0.5,
                       "Save IPA… is \(save.height)pt tall and Get Again \(again.height)pt: not the same size")
        XCTAssertEqual(save.maxX, again.maxX, accuracy: 0.5,
                       "Save IPA… ends at x \(save.maxX) and Get Again at \(again.maxX): not the same column")
        XCTAssertLessThan(save.maxY, again.minY, "Save IPA… sits above the App Store row")
        XCTAssertEqual(save.midY, file.midY, accuracy: save.height / 2,
                       "Save IPA… is on the IPA line, beside the file it saves")
    }

    func test_an_older_cli_hides_the_button() async throws {
        let page = try await page(older: true)
        let shown = try buttons(page)
        XCTAssertFalse(shown.contains(SaveIPA.label), "\(shown)")
        XCTAssertTrue(shown.contains(AppDetailView.exportLabel), "a staged file still exports: \(shown)")
        XCTAssertFalse(try AccessibilityTree.texts(in: page.hosted.window).contains(SaveIPA.differs))
    }

    func test_with_nothing_staged_there_is_no_button() async throws {
        let page = try await page(staged: false)
        let shown = try buttons(page)
        XCTAssertFalse(shown.contains(SaveIPA.label), "\(shown)")
        XCTAssertFalse(shown.contains(AppDetailView.exportLabel), "\(shown)")
        XCTAssertFalse(try AccessibilityTree.texts(in: page.hosted.window).contains(SaveIPA.differs))
    }

    func test_the_encrypted_refusal_is_shown_on_the_page() async throws {
        let page = try await page(refuse: true)

        try clickButton(named: SaveIPA.label, in: page.hosted.window)
        try await waitToShow(Self.encrypted, on: page)

        XCTAssertFalse(FileManager.default.fileExists(atPath: page.destination.path))
        XCTAssertFalse(
            try AccessibilityTree.texts(in: page.hosted.window).contains { $0.hasPrefix("Saved ") }
        )
        // Nothing was saved, so the next panel doesn't open there (review
        // of 2.5.1).
        XCTAssertNil(page.defaults.string(forKey: SaveIPA.folderKey))
    }

    // MARK: - The save's warnings (2.6)

    private static let notChecked = "Graft couldn't check whether x.ipa is still encrypted, so it's saved as it is. "
        + "If it is, it only runs signed by Apple."

    func test_the_store_returns_the_clis_warnings() async throws {
        let dir = try scratch("warnings")
        let (staged, bytes) = try stagedFile(in: dir)
        let out = dir.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let cli = try ScriptCLI(Self.saveBody(
            staged: staged, size: bytes.count, refuse: false,
            logs: [(CLIContract.warningLogSource, Self.notChecked), ("graft", "Saving to the default place.")]
        ), test: self)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })

        let saved = try await config.saveIPA(
            appName: "example", to: out.appendingPathComponent("Example 1.0.ipa"), replacing: false
        )

        XCTAssertEqual(saved.warnings, [Self.notChecked], "only a warning, not another source's log")
        XCTAssertEqual(saved.record.filename, "Example 1.0.ipa")
    }

    private func savedText(_ page: Page) throws -> [String] {
        try AccessibilityTree.texts(in: page.hosted.window)
    }

    func test_the_saved_line_shows_each_warning_under_it() async throws {
        let second = "A second thing Graft noticed."
        let page = try await page(logs: [
            (CLIContract.warningLogSource, Self.notChecked), (CLIContract.warningLogSource, second),
        ])

        try clickButton(named: SaveIPA.label, in: page.hosted.window)
        try await waitToShow(SaveIPA.savedLine("Example 1.0.ipa"), on: page)
        try await waitToShow(second, on: page)

        let texts = try savedText(page)
        let saved = try XCTUnwrap(texts.firstIndex(of: SaveIPA.savedLine("Example 1.0.ipa")))
        // A selectable Text reads twice in the accessibility tree.
        var seen = Set<String>()
        let after = texts[(saved + 1)...].filter { [Self.notChecked, second].contains($0) && seen.insert($0).inserted }
        XCTAssertEqual(after, [Self.notChecked, second], "each warning its own line, in order, after Saved")

        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Graft/Views/Apps/AppDetailView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "private var saveIPALines: some View {"))
        let body = String(source[start.lowerBound...].prefix(2500))
        let warn = try XCTUnwrap(body.range(of: "ForEach(saved.warnings"))
        let styled = String(body[warn.lowerBound...].prefix(400))
        XCTAssertTrue(styled.contains(".font(AppFont.monoSmall)"), styled)
        XCTAssertTrue(styled.contains(".foregroundStyle(Palette.warn)"), "the build bar's warning color: \(styled)")
    }

    func test_a_warning_then_a_failure_shows_only_the_failure() async throws {
        let page = try await page(logs: [(CLIContract.warningLogSource, Self.notChecked)], failAfterLogs: true)

        try clickButton(named: SaveIPA.label, in: page.hosted.window)
        try await waitToShow("the save failed", on: page)

        XCTAssertFalse(try savedText(page).contains(Self.notChecked))
        XCTAssertFalse(try savedText(page).contains { $0.hasPrefix("Saved ") })
    }

    // MARK: - Export IPA… on the IPA line, not in Build options

    /// Export IPA… is beside Save IPA… on the IPA line, and nowhere in the
    /// Build options popover: one place, the one the user looks at once an
    /// IPA is staged. The page tests show it on the line; this checks the
    /// popover's code doesn't offer it too. Source-scanned, code only (the
    /// file's comments quote the code they explain): no test opens the
    /// popover.
    func test_export_ipa_is_on_the_ipa_line_and_not_in_build_options() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Graft/Views/Apps/AppDetailView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let code = source.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        func body(of declaration: String) throws -> String {
            let start = try XCTUnwrap(code.firstIndex { $0.contains(declaration) }, "no \(declaration)")
            let end = try XCTUnwrap(code[(start + 1)...].firstIndex { $0 == "    }" }, "\(declaration) never ends")
            return code[start...end].joined(separator: "\n")
        }
        let popover = try body(of: "private var buildOptionsPopover: some View {")
        for export in ["exportLabel", "chooseExportDestination", "popoverWait(.export)"] {
            XCTAssertFalse(popover.contains(export), "Build options offers Export IPA… (\(export))")
        }
        let ipaLine = try body(of: "private var ipaSection: some View {")
        XCTAssertTrue(ipaLine.contains("onExport: cachedIPA?.exists == true ? { chooseExportDestination() } : nil"),
                      "Export IPA… isn't on the IPA line for a staged file")
    }

    // MARK: - An Apple TV app's page (2.6)

    /// Fakesign on in config.yaml, for an app of `platform`, as Sideload.
    private static func fakesignOn(_ platform: String) -> [String: Any] {
        ["platform": platform, "delivery": "sideload", "export_fakesign": true]
    }

    /// The help on the page's button named `name`.
    private func help(of name: String, on page: Page) throws -> String? {
        let nodes = try AccessibilityTree.nodes(in: page.hosted.window)
        let button = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name },
                                   "no \(name): \(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
        return button.help
    }

    /// The CLI never fakesigns an Apple TV app's export
    /// (`app_options.for_platform`), so Export IPA…'s help says "unsigned"
    /// for one, whatever config.yaml's Fakesign says.
    func test_an_apple_tv_app_s_export_ipa_says_unsigned_with_fakesign_on() async throws {
        let page = try await page(advanced: Self.fakesignOn("tvos"))
        XCTAssertEqual(try help(of: AppDetailView.exportLabel, on: page), AppDetailView.exportHelp)
    }

    /// The premise of the one above: an iPhone app's Fakesign reaches
    /// Export IPA…'s help.
    func test_an_iphone_app_s_export_ipa_says_fakesigned_with_fakesign_on() async throws {
        let page = try await page(advanced: Self.fakesignOn("ios"))
        XCTAssertEqual(try help(of: AppDetailView.exportLabel, on: page),
                       AppDetailView.exportHelp(fakesigned: true, withEntitlements: false))
    }

    /// An Apple TV app's page has no Get latest from App Store, so its wait
    /// for an IPA doesn't name it.
    func test_an_apple_tv_app_s_missing_ipa_wait_never_names_the_app_store() async throws {
        let page = try await page(staged: false, advanced: ["platform": "tvos", "delivery": "sideload"])
        XCTAssertEqual(try help(of: "Build & Install", on: page),
                       "Add a decrypted IPA first: drop one on Source IPA below.")
    }

    /// The premise of the one above: an iPhone app's wait names it.
    func test_an_iphone_app_s_missing_ipa_wait_names_the_app_store() async throws {
        let page = try await page(staged: false, advanced: ["platform": "ios", "delivery": "sideload"])
        XCTAssertEqual(try help(of: "Build & Install", on: page),
                       "Add a decrypted IPA first: drop one on Source IPA below, or use Get latest from App Store.")
    }

    // MARK: - One save at a time, and a line that stays true (review of 2.5.1)

    /// A save under way, on this app's page or another's, from the press
    /// (the Save panel is part of it): the button is off, so a press is never
    /// dropped without a word, and two quick presses can't start two saves.
    func test_save_ipa_is_off_while_any_save_is_under_way() {
        XCTAssertFalse(SaveIPA.isDisabled(appBusy: false, saving: false))
        XCTAssertTrue(SaveIPA.isDisabled(appBusy: true, saving: false), "a get or a drop")
        XCTAssertTrue(SaveIPA.isDisabled(appBusy: false, saving: true),
                      "a save under way, this app's or another's, its Save panel included")
    }

    /// "Saved …" names the staged file it copied: once a get or a drop stages
    /// another, the line goes. A failure, and a line from a record without a
    /// source, stay for their app; nothing shows on another app's page.
    func test_the_saved_line_goes_once_another_file_is_staged() throws {
        guard case let .ipaSaved(record) = try BuildEvent.decode(line: savedLine) else {
            return XCTFail("the fixture decodes")
        }
        let saved = SaveIPA.Outcome.saved(app: "example", SavedIPA(record: record, warnings: []))
        let same = CachedIPARecord(
            exists: true, app: "example", bundleId: "com.example.app", version: "1.0",
            filename: "com.example.app_1.0.ipa", path: "/c/com.example.app_1.0.ipa", sizeBytes: 1,
            savesIPA: true
        )
        XCTAssertTrue(SaveIPA.shows(saved, for: "example", cached: same))
        XCTAssertFalse(SaveIPA.shows(saved, for: "example", cached: cached(version: "1.1")),
                       "a newer file is staged")
        XCTAssertTrue(SaveIPA.shows(saved, for: "example", cached: nil), "while the page re-reads")
        XCTAssertFalse(SaveIPA.shows(saved, for: "other", cached: same))
        let failed = SaveIPA.Outcome.failed(app: "example", "no")
        XCTAssertTrue(SaveIPA.shows(failed, for: "example", cached: cached(version: "1.1")))
        XCTAssertFalse(SaveIPA.shows(failed, for: "other", cached: nil))
    }

    /// Save IPA…'s errors name its own temporary folder, not the export's.
    func test_a_saves_errors_name_the_saves_temporary_folder() {
        func staging(folderWords: String?) -> ExportStaging {
            var made = ExportStaging(
                destination: URL(fileURLWithPath: "/Users/someone/Desktop/Example 1.0.ipa"),
                folder: URL(fileURLWithPath: "/var/folders/ab/xyz/T/NSIRD_Graft_1234", isDirectory: true),
                copies: false, replacing: false, ops: .live
            )
            if let folderWords { made.folderWords = folderWords }
            return made
        }
        let said = "no space on the disk /private/var/folders/ab/xyz/T/NSIRD_Graft_1234 is on"
        XCTAssertEqual(staging(folderWords: "the save's temporary folder").userFacing(said),
                       "no space on the disk the save's temporary folder is on")
        XCTAssertEqual(staging(folderWords: nil).userFacing(said),
                       "no space on the disk the export's temporary folder is on")
    }
}
