import SwiftUI
import XCTest
@testable import Graft

/// Show in Finder and Save IPA… for the IPA a dump staged (2.4): on the
/// Decrypt card's success line, and on the installed-apps row whose Add
/// offers the same file.
///
/// Nothing here opens Finder or a Save panel. Every store gets a
/// `StagedIPAFiles` of the test's own: `reveal` and `chooseSaveURL` only
/// record what they were asked, and `copy` is the app's own
/// `placeCopy(of:at:)` into a temporary folder, or one that fails. The real
/// panel and Finder are named only in `GraftApp`, and refuse in a test host
/// besides.
@MainActor
final class DumpedIPAFileTests: XCTestCase {
    private static let udid = "0000XXXX-XXXXXXXXXXXXXX05"
    private static let bundleId = "com.example.player"
    private static let version = "2.1"
    private static let appName = "ExamplePlayer"

    // MARK: Fixtures

    /// A folder of the test's own, removed when it ends.
    private func folder(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "dumped_ipa_\(name)_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    /// The staged IPA: a file in a "cache" folder, with bytes worth comparing.
    private func stagedIPA() throws -> (file: URL, bytes: Data) {
        let file = try folder("cache").appending(path: "\(Self.bundleId)_\(Self.version).ipa")
        var generator = SystemRandomNumberGenerator()
        let bytes = Data((0..<300_000).map { _ in UInt8.random(in: 0...255, using: &generator) })
        try bytes.write(to: file)
        return (file, bytes)
    }

    /// What each file action was asked, in order.
    private final class Recorder {
        var revealed: [URL] = []
        var suggested: [String] = []
        var copies: [(from: URL, to: URL)] = []
    }

    /// The store's file actions: `chooseSaveURL` answers `choose` (nil is
    /// Cancel), and `copy` is the app's own unless `failing` is set.
    private func files(_ recorder: Recorder, choose: URL?, failing: Error? = nil) -> StagedIPAFiles {
        StagedIPAFiles(
            reveal: { recorder.revealed.append($0) },
            chooseSaveURL: { name in
                recorder.suggested.append(name)
                return choose
            },
            copy: { from, to in
                recorder.copies.append((from, to))
                if let failing { throw failing }
                try await StagedIPAFiles.placeCopy(of: from, at: to)
            }
        )
    }

    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    private static func decryptEnd(path: String) -> String {
        #"{"type":"decrypt-end","bundle_id":"\#(bundleId)","version":"\#(version)","path":"\#(path)","binaries":3}"#
    }

    /// A store whose last dump staged `path`: a stubbed `/bin/sh` standing in
    /// for the CLI, decoded by the real event decoder (`DeviceDecryptSectionTests`'
    /// idiom). `exitCode` other than 0 is a dump that failed.
    private func dumpedStore(
        path: String, files: StagedIPAFiles = .inert, exitCode: Int = 0
    ) async throws -> DeviceAppsStore {
        let store = DeviceAppsStore(
            runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")),
            hold: TerminationHold(control: InertControl()), files: files
        )
        let script = exitCode == 0
            ? "printf '\(Self.decryptEnd(path: path))\\n'"
            : "printf 'decrypt failed\\n' >&2; exit \(exitCode)"
        _ = await store.decryptFrontmost(argsOverride: ["-c", script])
        if exitCode == 0 {
            XCTAssertEqual(store.lastDecrypt?.path, path, "premise: the fixture dump landed on the store")
        } else {
            XCTAssertNil(store.lastDecrypt, "premise: the fixture dump failed")
            XCTAssertNotNil(store.lastError, "premise: and said so")
        }
        return store
    }

    private static func record(path: String) throws -> DecryptEndRecord {
        try JSONDecoder().decode(DecryptEndRecord.self, from: Data(decryptEnd(path: path).utf8))
    }

    private static func device() throws -> DeviceRecord {
        let json = #"{"udid":"\#(udid)","name":"Test iPhone","model":"iPhone14,2","ios_version":"17.0","connection_type":"USB","is_default":false}"#
        return try JSONDecoder().decode(DeviceRecord.self, from: Data(json.utf8))
    }

    /// The staged IPA as the cache listing names it: its plist's name.
    private static func stagedRecord(path: String? = nil) throws -> StagedIPARecord {
        let filename = "\(bundleId)_\(version).ipa"
        let record = try stagedIPARecord(
            bundleId: bundleId, displayName: appName, version: version, filename: filename
        )
        guard let path else { return record }
        // The fixture's path is /c/<filename>; this one is where the file is.
        let line = #"{"bundle_id":"\#(bundleId)","version":"\#(version)","display_name":"\#(appName)","filename":"\#(filename)","path":"\#(path)","size_bytes":300000,"preferred":true,"stripped":[]}"#
        return try JSONDecoder().decode(StagedIPARecord.self, from: Data(line.utf8))
    }

    /// The card, hosted, after `store`'s dump, with the cache listing naming
    /// the app. `configured` claims it, so no Add is drawn.
    private func card(_ store: DeviceAppsStore, configured: Bool = false) throws -> Hosted {
        let section = DeviceDecryptSection(
            device: try Self.device(), deviceApps: store,
            staged: [Self.bundleId: try Self.stagedRecord()],
            configuredByBundleId: configured ? [Self.bundleId: ["player"]] : [:],
            onAdd: { _ in }
        )
        let box = hosted(section, width: 560)
        // Past the card's own readiness check, which `/bin/sh` fails at once.
        settle(box, seconds: 1)
        return box
    }

    private func buttonNames(_ box: Hosted) throws -> Set<String> {
        Set(try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXButtonRole }.map(\.name))
    }

    private static let fileButtons: Set<String> = [StagedIPAFiles.showInFinderLabel, StagedIPAFiles.saveLabel]

    // MARK: - Offered only after a dump whose file is there

    /// The rule the card and the row both read: no dump, nothing; a dump
    /// whose file is gone, nothing; a dump whose file is there, that file.
    func test_the_file_is_offered_only_for_a_dump_whose_staged_ipa_is_there() throws {
        let (file, _) = try stagedIPA()
        XCTAssertNil(DeviceDecryptSection.dumpedFile(nil), "no dump has finished")
        XCTAssertEqual(DeviceDecryptSection.dumpedFile(try Self.record(path: file.path)), file)
        let gone = file.deletingLastPathComponent().appending(path: "gone.ipa").path
        XCTAssertNil(
            DeviceDecryptSection.dumpedFile(try Self.record(path: gone)),
            "a file deleted since the dump (from the Cache pane, say) is not offered"
        )
    }

    /// On the card: both buttons after a dump whose file is there, for an app
    /// already added too (no Add); neither before a dump, after a failed one,
    /// or once the file has gone.
    func test_the_card_shows_both_only_after_a_successful_dump_with_its_file_on_disk() async throws {
        try AccessibilityTree.requireServed()
        let (file, _) = try stagedIPA()

        let dumped = try await dumpedStore(path: file.path)
        let dumpedButtons = try buttonNames(card(dumped, configured: true))
        XCTAssertTrue(
            Self.fileButtons.isSubset(of: dumpedButtons),
            "a finished dump whose IPA is staged offers Show in Finder and Save IPA…"
        )

        let fresh = DeviceAppsStore(
            runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")),
            hold: TerminationHold(control: InertControl())
        )
        let freshButtons = try buttonNames(card(fresh))
        XCTAssertTrue(freshButtons.isDisjoint(with: Self.fileButtons), "no dump yet, nothing to show")

        let failed = try await dumpedStore(path: file.path, exitCode: 1)
        let failedButtons = try buttonNames(card(failed))
        XCTAssertTrue(failedButtons.isDisjoint(with: Self.fileButtons), "a failed dump staged nothing")

        let gone = try await dumpedStore(path: file.deletingLastPathComponent().appending(path: "gone.ipa").path)
        let goneButtons = try buttonNames(card(gone))
        XCTAssertTrue(goneButtons.isDisjoint(with: Self.fileButtons),
                      "a dump whose staged IPA has gone since offers neither")
    }

    // MARK: - Show in Finder

    func test_show_in_finder_reveals_exactly_the_staged_ipa() async throws {
        try AccessibilityTree.requireServed()
        let (file, _) = try stagedIPA()
        let recorder = Recorder()
        let store = try await dumpedStore(path: file.path, files: files(recorder, choose: nil))
        let box = try card(store)

        try clickButton(named: StagedIPAFiles.showInFinderLabel, in: box.window)

        XCTAssertEqual(recorder.revealed, [file], "Finder is shown the staged IPA itself, and only it")
        XCTAssertEqual(recorder.suggested, [], "and no Save panel is asked for")
    }

    // MARK: - Save IPA…

    /// Pressed on the card: the panel is asked with "<App name> <version>.ipa",
    /// and the copy at the chosen URL is the staged IPA byte for byte.
    func test_save_ipa_suggests_the_name_and_copies_byte_identical() async throws {
        try AccessibilityTree.requireServed()
        let (file, bytes) = try stagedIPA()
        let chosen = try folder("chosen").appending(path: "Chosen Name.ipa")
        let recorder = Recorder()
        let store = try await dumpedStore(path: file.path, files: files(recorder, choose: chosen))
        let box = try card(store)

        try clickButton(named: StagedIPAFiles.saveLabel, in: box.window)
        await eventually({ !recorder.suggested.isEmpty && !store.isSavingCopy }, timeout: 10, "the save to finish")

        XCTAssertEqual(recorder.suggested, ["\(Self.appName) \(Self.version).ipa"])
        XCTAssertNil(store.saveError)
        XCTAssertEqual(try Data(contentsOf: chosen), bytes, "the copy is the staged IPA, byte for byte")
    }

    /// The name, made safe for a file, and before the cache listing has the
    /// app's own name: its bundle id.
    func test_the_suggested_name_is_safe_and_falls_back_to_the_bundle_id() throws {
        let last = try Self.record(path: "/c/x.ipa")
        XCTAssertEqual(
            DeviceDecryptSection.suggestedName(last, staged: [Self.bundleId: try Self.stagedRecord()]),
            "ExamplePlayer 2.1.ipa"
        )
        XCTAssertEqual(DeviceDecryptSection.suggestedName(last, staged: [:]), "com.example.player 2.1.ipa")
        XCTAssertEqual(
            StagedIPAFiles.suggestedName(appName: "  .Example: Player/Pro ", version: "2.1"),
            "Example- Player-Pro 2.1.ipa"
        )
    }

    /// A file at the chosen URL, which the panel's Replace prompt already
    /// asked about, is replaced by the copy.
    func test_save_ipa_replaces_the_file_the_panel_said_to_replace() async throws {
        let (file, bytes) = try stagedIPA()
        let chosen = try folder("chosen").appending(path: "Old.ipa")
        try Data("an older save".utf8).write(to: chosen)
        let store = try await dumpedStore(path: file.path, files: files(Recorder(), choose: chosen))

        await store.saveCopy(of: file, suggestedName: "Old.ipa")

        XCTAssertNil(store.saveError)
        XCTAssertEqual(try Data(contentsOf: chosen), bytes)
    }

    func test_a_cancelled_panel_copies_nothing() async throws {
        let (file, _) = try stagedIPA()
        let recorder = Recorder()
        let store = try await dumpedStore(path: file.path, files: files(recorder, choose: nil))

        await store.saveCopy(of: file, suggestedName: "ExamplePlayer 2.1.ipa")

        XCTAssertEqual(recorder.suggested, ["ExamplePlayer 2.1.ipa"], "premise: the panel was asked")
        XCTAssertTrue(recorder.copies.isEmpty, "Cancel copies nothing")
        XCTAssertNil(store.saveError, "and isn't an error")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path),
            [file.lastPathComponent], "nothing new beside the staged IPA either"
        )
    }

    /// A copy that fails (a folder that can't be written in) says so in the
    /// card's error line, in plain words.
    func test_a_failed_copy_shows_the_error_line() async throws {
        try AccessibilityTree.requireServed()
        let (file, _) = try stagedIPA()
        let locked = try folder("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let chosen = locked.appending(path: "Player.ipa")
        let store = try await dumpedStore(path: file.path, files: files(Recorder(), choose: chosen))

        await store.saveCopy(of: file, suggestedName: "Player.ipa")

        let error = try XCTUnwrap(store.saveError, "a copy into a read-only folder failed, and said so")
        XCTAssertTrue(error.hasPrefix("Graft couldn't save a copy of the IPA as \(chosen.path)."), error)
        XCTAssertFalse(FileManager.default.fileExists(atPath: chosen.path))
        XCTAssertNil(store.lastError, "a failed save isn't a failed dump")

        let box = try card(store)
        let shown = try AccessibilityTree.nodes(in: box.window).compactMap { node in
            [node.value as? String, node.title, node.description].compactMap { $0 }
                .first { $0.contains("Graft couldn't save a copy of the IPA") }
        }
        XCTAssertFalse(shown.isEmpty, "the card's error line shows the failure")
    }

    // MARK: - The cached file is never touched

    func test_the_cached_ipa_is_untouched_by_a_save() async throws {
        let (file, bytes) = try stagedIPA()
        let before = try FileManager.default.attributesOfItem(atPath: file.path)
        let chosen = try folder("chosen").appending(path: "Copy.ipa")
        let store = try await dumpedStore(path: file.path, files: files(Recorder(), choose: chosen))

        await store.saveCopy(of: file, suggestedName: "Copy.ipa")

        XCTAssertNil(store.saveError, "premise: the save worked")
        XCTAssertTrue(FileManager.default.fileExists(atPath: chosen.path), "premise: a copy was made")
        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(try Data(contentsOf: file), bytes, "the cached IPA's bytes are as they were")
        XCTAssertEqual(after[.systemFileNumber] as? Int, before[.systemFileNumber] as? Int,
                       "the cached IPA is the same file, not one put back in its place")
        XCTAssertEqual(after[.modificationDate] as? Date, before[.modificationDate] as? Date)
    }

    /// Saving into the cache's own folder, the cached file itself included,
    /// is refused: the copy never runs, and the folder is as it was.
    func test_save_ipa_refuses_the_folder_the_cached_ipa_is_in() async throws {
        let (file, bytes) = try stagedIPA()
        for chosen in [file, file.deletingLastPathComponent().appending(path: "ExamplePlayer 2.1.ipa")] {
            let recorder = Recorder()
            let store = try await dumpedStore(path: file.path, files: files(recorder, choose: chosen))

            await store.saveCopy(of: file, suggestedName: "ExamplePlayer 2.1.ipa")

            XCTAssertEqual(store.saveError, StagedIPAFiles.refusedInCache, "\(chosen.lastPathComponent)")
            XCTAssertTrue(recorder.copies.isEmpty, "nothing is copied into the cache")
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            XCTAssertEqual(
                try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path),
                [file.lastPathComponent]
            )
        }
    }

    // MARK: - The installed-apps row

    /// The row offers them only where its Add offers the very file the dump
    /// staged, while it's there, with the card on the page.
    func test_the_row_offers_them_only_for_the_file_the_dump_staged() throws {
        let path = "/c/\(Self.bundleId)_\(Self.version).ipa"
        let last = try Self.record(path: path)
        let addable = InstalledAppsSection.RowState.addable(try Self.stagedRecord())
        let there: (String) -> Bool = { _ in true }

        XCTAssertEqual(
            InstalledAppsSection.dumpedFile(for: addable, last: last, cardShown: true, exists: there),
            URL(fileURLWithPath: path)
        )
        XCTAssertNil(
            InstalledAppsSection.dumpedFile(
                for: .addable(try Self.stagedRecord(path: "/c/\(Self.bundleId)_2.0.ipa")),
                last: last, cardShown: true, exists: there
            ),
            "the row's Add offers another staged file than the one the dump staged"
        )
        XCTAssertNil(
            InstalledAppsSection.dumpedFile(for: addable, last: nil, cardShown: true, exists: there),
            "no dump has finished"
        )
        XCTAssertNil(
            InstalledAppsSection.dumpedFile(for: addable, last: last, cardShown: false, exists: there),
            "without the card there's no error line to say a save failed"
        )
        XCTAssertNil(
            InstalledAppsSection.dumpedFile(for: addable, last: last, cardShown: true, exists: { _ in false }),
            "the file has gone"
        )
        for state: InstalledAppsSection.RowState in [.configured("player", siblings: []), .dumpable, .inert] {
            XCTAssertNil(
                InstalledAppsSection.dumpedFile(for: state, last: last, cardShown: true, exists: there),
                "\(state) shows no staged IPA"
            )
        }
    }

    /// The row's buttons reach its closures with the file, and the name.
    func test_the_rows_buttons_reveal_and_save_the_dumped_file() throws {
        try AccessibilityTree.requireServed()
        let (file, _) = try stagedIPA()
        let app = try JSONDecoder().decode(DeviceAppRecord.self, from: Data(
            #"{"type":"device-app","bundle_id":"\#(Self.bundleId)","name":"Player","version":"2.1","encrypted":true,"frontmost":false}"#.utf8
        ))
        var revealed: [URL] = []
        var saved: [(URL, String)] = []
        let tile = DeviceAppTile(
            app: app, state: .addable(try Self.stagedRecord(path: file.path)),
            dumpedFile: file,
            onReveal: { revealed.append($0) },
            onSave: { saved.append(($0, $1)) }
        )
        let box = hosted(tile, width: 640)
        settle(box)

        try clickButton(named: StagedIPAFiles.showInFinderLabel, in: box.window)
        try clickButton(named: StagedIPAFiles.saveLabel, in: box.window)

        XCTAssertEqual(revealed, [file])
        XCTAssertEqual(saved.map(\.0), [file])
        XCTAssertEqual(saved.map(\.1), ["\(Self.appName) \(Self.version).ipa"])
    }
}
