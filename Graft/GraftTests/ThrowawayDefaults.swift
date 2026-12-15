import XCTest

/// A throwaway `UserDefaults` suite that leaves nothing in
/// `~/Library/Preferences`.
///
/// A suite named `"<Class>.<UUID>"` keeps its plist there, and
/// `removePersistentDomain(forName:)` empties the domain without deleting the
/// file, so every run added hundreds of `<Class>.<UUID>.plist` files. A suite
/// whose name is an absolute path keeps its plist at `<path>.plist` instead,
/// and nothing under `~/Library/Preferences` at all. So each suite gets a
/// folder of its own under the test process's temporary directory, and the
/// name is a path inside it: the label (the test class, as before) and a UUID.
///
/// Make one with `XCTestCase.throwawayDefaults(_:)`, which removes the domain
/// and the folder when the test ends, even when the test throws. Only this file
/// may call `UserDefaults(suiteName:)` (`ThrowawayDefaultsTests` scans for it).
struct ThrowawayDefaultsSuite {
    /// The folder this suite's plist lives in, one per suite.
    let folder: URL
    /// What `UserDefaults(suiteName:)` takes: the absolute path, without
    /// `.plist`. Hand this to anything that needs the suite's name.
    let name: String
    let defaults: UserDefaults

    /// Where the preferences are written.
    var plist: URL { URL(fileURLWithPath: name + ".plist") }

    init(label: String) {
        folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appending(path: "graft-test-defaults-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        name = folder.appending(path: "\(label).\(UUID().uuidString)").path
        guard let made = UserDefaults(suiteName: name) else {
            fatalError("could not create a throwaway UserDefaults suite at \(name)")
        }
        defaults = made
    }

    /// Empty the domain, then take its folder (and the plist in it) away.
    func remove() {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
}

extension XCTestCase {
    /// A suite of this test's own, removed, folder and all, when the test ends.
    func throwawayDefaults(_ label: String) -> UserDefaults {
        let suite = ThrowawayDefaultsSuite(label: label)
        addTeardownBlock { suite.remove() }
        return suite.defaults
    }
}

final class ThrowawayDefaultsTests: XCTestCase {
    /// Where the plist of a suite called `name` would sit if it weren't a
    /// path: one existence check by exact name, never a listing.
    private func preferencesPlist(named name: String) -> String {
        NSHomeDirectory() + "/Library/Preferences/" + name + ".plist"
    }

    /// The point of the helper: the plist is at the suite's own path, nothing
    /// by that name is in `~/Library/Preferences`, and cleanup takes the file
    /// away.
    func test_a_throwaway_suite_keeps_its_plist_at_its_own_path_and_removes_it() throws {
        let suite = ThrowawayDefaultsSuite(label: "ThrowawayDefaultsTests")
        var removed = false
        defer { if !removed { suite.remove() } }
        let label = URL(fileURLWithPath: suite.name).lastPathComponent
        XCTAssertTrue(suite.name.hasPrefix("/"), "premise: the name is an absolute path: \(suite.name)")
        XCTAssertTrue(label.hasPrefix("ThrowawayDefaultsTests."), "the label stays readable: \(label)")

        suite.defaults.set("kept", forKey: "probe")
        XCTAssertTrue(suite.defaults.synchronize())
        XCTAssertEqual(UserDefaults(suiteName: suite.name)?.string(forKey: "probe"), "kept",
                       "premise: the value is stored under the path")

        XCTAssertTrue(FileManager.default.fileExists(atPath: suite.plist.path),
                      "the plist is at \(suite.plist.path)")
        XCTAssertFalse(FileManager.default.fileExists(atPath: preferencesPlist(named: suite.name)),
                       "nothing of this suite's name in ~/Library/Preferences")
        XCTAssertFalse(FileManager.default.fileExists(atPath: preferencesPlist(named: label)),
                       "nor of its label alone")

        suite.remove()
        removed = true
        XCTAssertFalse(FileManager.default.fileExists(atPath: suite.plist.path), "the plist is gone")
        XCTAssertFalse(FileManager.default.fileExists(atPath: suite.folder.path), "so is its folder")
        XCTAssertNil(UserDefaults(suiteName: suite.name)?.string(forKey: "probe"), "and the value")
        XCTAssertFalse(FileManager.default.fileExists(atPath: preferencesPlist(named: suite.name)))
        // Reading it back made cfprefsd see the domain again; leave nothing.
        try? FileManager.default.removeItem(at: suite.folder)
    }

    /// The test-case helper cleans up after a test, too: what it hands out
    /// works, and its folder is registered for removal.
    func test_the_test_case_helper_hands_out_a_working_suite() {
        let defaults = throwawayDefaults("ThrowawayDefaultsTests.helper")
        defaults.set(3, forKey: "n")
        XCTAssertEqual(defaults.integer(forKey: "n"), 3)
    }

    /// No test makes a suite any other way: a bare name goes back to leaving a
    /// plist in `~/Library/Preferences` on every run.
    func test_no_test_makes_a_suite_outside_the_helper() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: tests, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50, "premise: the test sources were found under \(tests.path)")
        XCTAssertTrue(files.contains { $0.lastPathComponent == "ThrowawayDefaults.swift" })
        let needle = "UserDefaults(" + "suiteName:"
        var found: [String] = []
        for file in files where file.lastPathComponent != "ThrowawayDefaults.swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains(needle) {
                found.append("\(file.lastPathComponent):\(index + 1)")
            }
        }
        XCTAssertEqual(found, [], "make a suite with throwawayDefaults(_:), not by name: \(found)")
    }
}
