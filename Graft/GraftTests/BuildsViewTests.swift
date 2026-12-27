import ApplicationServices
import SwiftUI
import XCTest
@testable import Graft

/// Which action a build row offers.
///
/// The polarity is the feature. A Mac build has a tweak dylib retargeted at a
/// bundled stub `Preferences.framework`; iOS has the real one, so offering
/// `Re-install…` on one pushes a stub-linked IPA to a phone and breaks the
/// tweak silently. Both directions are asserted for that reason — a case that
/// only feeds a Mac row passes against code that offers `Install to Mac…`
/// always, which would withhold the phone action from every ordinary build.
@MainActor
final class BuildsViewTests: XCTestCase {
    func test_a_mac_build_offers_the_mac_action() throws {
        XCTAssertEqual(BuildsView.action(for: try record(target: "mac")), .installToMac)
    }

    /// Install to Mac…'s tooltip says what to expect of any app under
    /// PlayCover (spec 5d item 4); Re-install…'s doesn't.
    func test_install_to_mac_says_what_to_expect() throws {
        XCTAssertEqual(BuildsView.installHelp(for: try record(target: "mac")), PlayCover.expectations)
        XCTAssertNil(BuildsView.installHelp(for: try record(target: "device")))
    }

    func test_a_device_build_offers_the_phone_action() throws {
        XCTAssertEqual(BuildsView.action(for: try record(target: "device")), .reinstall)
    }

    func test_a_failed_build_offers_neither() throws {
        XCTAssertEqual(
            BuildsView.action(for: try record(target: "mac", success: false)), .none,
            "a build that failed produced no artifact to install"
        )
    }

    func test_a_build_that_kept_no_archive_offers_neither() throws {
        XCTAssertEqual(
            BuildsView.action(for: try record(target: "device", ipaPath: nil)), .none,
            "the row survives retention; the file it names may not"
        )
    }

    /// A row whose target the CLI could not state reads as a phone build.
    ///
    /// Not a hypothetical: every row in a build log written before this column
    /// existed is one, and `_target_of` normalizes those to `device` on the
    /// Python side. Offering the phone action there is correct — that is what
    /// they are — and the failure this pins is the opposite one, where an
    /// unrecognized value fell to `mac` and withheld the action that worked.
    func test_an_unrecognised_target_offers_the_phone_action() throws {
        XCTAssertEqual(BuildsView.action(for: try record(target: "wat")), .reinstall)
    }

    /// The tag is gated the same way the action is.
    ///
    /// Pinned on `isForThisMac` rather than by rendering, because a `Table`
    /// cell's contents are invisible to an NSView walk in this app
    /// (`ClickHarness.backingTableView`) — so this is the honest level to
    /// assert at, and the view reads the same property one line away.
    func test_only_a_mac_build_is_tagged() throws {
        XCTAssertTrue(try record(target: "mac").isForThisMac)
        XCTAssertFalse(try record(target: "device").isForThisMac)
        XCTAssertFalse(try record(target: "wat").isForThisMac,
                       "an unrecognized target is not a Mac build")
    }

    // MARK: - 2.7: the main action is on the row

    /// Each row draws its main action as a text button: Reinstall…, or Install
    /// on Mac… for a Mac build.
    func test_each_row_has_a_visible_button_for_its_main_action() throws {
        XCTAssertEqual(BuildsView.rowButton(for: try record(target: "device"), refusal: nil),
                       .init(title: "Reinstall…", enabled: true, help: ""))
        let mac = try XCTUnwrap(BuildsView.rowButton(for: try record(target: "mac"), refusal: nil))
        XCTAssertEqual(mac.title, "Install on Mac…")
        XCTAssertTrue(mac.enabled)
        XCTAssertEqual(mac.help, PlayCover.expectations, "what to expect under PlayCover")
    }

    /// A refused action stays on the row, disabled, with the reason as its
    /// tooltip; a build with nothing to install has no button.
    func test_a_refused_row_button_is_disabled_with_its_reason() throws {
        let refused = try XCTUnwrap(BuildsView.rowButton(
            for: try record(target: "device"), refusal: PaidOnly.sideloadAppInBuilds))
        XCTAssertEqual(refused, .init(title: "Reinstall…", enabled: false, help: PaidOnly.sideloadAppInBuilds))
        let notHere = try XCTUnwrap(BuildsView.rowButton(
            for: try record(target: "mac"), refusal: nil, unavailable: "Needs a Mac with Apple silicon."))
        XCTAssertFalse(notHere.enabled)
        XCTAssertEqual(notHere.help, "Needs a Mac with Apple silicon.")
        XCTAssertNil(BuildsView.rowButton(for: try record(target: "device", success: false), refusal: nil))
        XCTAssertNil(BuildsView.rowButton(for: try record(target: "mac", ipaPath: nil), refusal: nil))
    }

    func test_the_empty_state_and_the_reinstall_sheets_words() {
        XCTAssertEqual(BuildsView.emptyText, "No builds.")
        XCTAssertEqual(BuildsView.reinstallButton, "Reinstall")
        XCTAssertEqual(ReinstallSheet.title(appName: "Example"), "Reinstall Example")
        XCTAssertEqual(ReinstallSheet.runningLabel, "Running…")
        // The close button is disabled while the run goes, and keeps its name.
        XCTAssertEqual(ReinstallSheet.closeLabel(for: .running(stage: "sign")), "Close")
        XCTAssertEqual(ReinstallSheet.closeLabel(for: .idle), "Close")
        XCTAssertEqual(ReinstallSheet.closeLabel(for: .failed(message: "x")), "Close")
        XCTAssertEqual(ReinstallSheet.closeLabel(for: .ok), "Done")
    }

    /// The device that isn't connected, in the words of the tone sweep (#131).
    func test_the_confirmations_say_which_device_to_connect() throws {
        let build = try BuildFixtures.build()
        let none = BuildsView.reinstallConfirmation(for: build, appName: "Example", target: .noneConnected)
        XCTAssertTrue(none.message.hasPrefix("Connect the device to install "), none.message)
        XCTAssertTrue(none.message.hasSuffix("choose Reinstall… again."), none.message)
    }

    // MARK: - F15: the menus

    /// The context menu read `success && ipaPath != nil` for itself and so
    /// offered Re-install… on a Mac build. Both menus read `installItem` now,
    /// which reads `action(for:)`.
    func test_a_mac_build_is_never_offered_a_reinstall() throws {
        let item = BuildsView.installItem(for: try record(target: "mac"), refusal: nil)
        XCTAssertEqual(item, .init(title: "Install on Mac…", enabled: true))
        let failed = BuildsView.installItem(for: try record(target: "mac", success: false), refusal: nil)
        XCTAssertFalse(failed.title.hasPrefix("Reinstall"), failed.title)
    }

    /// A disabled item says why in its title: a menu draws no tooltip, so the
    /// `.help` reason never reached anyone.
    func test_a_refused_reinstall_says_why_in_its_title() throws {
        let item = BuildsView.installItem(
            for: try record(target: "device"), refusal: PaidOnly.sideloadAppInBuilds
        )
        XCTAssertEqual(item, .init(title: "Reinstall… (needs a paid account)", enabled: false))
        XCTAssertEqual(
            BuildsView.installItem(for: try record(target: "device"), refusal: nil),
            .init(title: "Reinstall…", enabled: true)
        )
    }

    /// A re-install of an app open with JIT waits (S7), and its title says
    /// why, not the paid account's reason.
    func test_a_reinstall_waiting_for_open_with_jit_says_so_in_its_title() throws {
        let refusal = try XCTUnwrap(JITStore.buildWait(appName: "Example", running: true))
        XCTAssertEqual(BuildsView.installItem(for: try record(target: "device"), refusal: refusal),
                       .init(title: "Reinstall… (stop Open with JIT first)", enabled: false))
    }

    /// While a re-sign (or a build, an update) holds Graft's busy slot, Reinstall…
    /// is off, on the row and in the menus, with the busy reason as its tooltip
    /// and in its title; free again once the slot is.
    /// A refusal that starts with the app's name keeps the name as shown.
    func test_a_reinstall_refused_while_an_app_builds_keeps_the_apps_name() throws {
        let build = try record(target: "device")
        let refusal = try XCTUnwrap(BuildsView.reinstallRefusal(
            for: build, apps: [], account: nil, busy: ConfigStore.Busy.building("Example App")))
        XCTAssertEqual(BuildsView.refusalNote(refusal), "Example App is building — wait for it to finish")
        XCTAssertEqual(BuildsView.installItem(for: build, refusal: refusal),
                       .init(title: "Reinstall… (Example App is building — wait for it to finish)", enabled: false))
    }

    func test_a_reinstall_waits_while_the_busy_slot_is_held_and_says_why() throws {
        let build = try record(target: "device")
        let busy = ConfigStore.Busy.resigning("Example")
        let refusal = try XCTUnwrap(BuildsView.reinstallRefusal(for: build, apps: [], account: nil, busy: busy))
        XCTAssertEqual(refusal, "Re-signing Example — wait for it to finish")
        XCTAssertEqual(BuildsView.rowButton(for: build, refusal: refusal),
                       .init(title: "Reinstall…", enabled: false, help: busy.explanation))
        XCTAssertEqual(BuildsView.installItem(for: build, refusal: refusal),
                       .init(title: "Reinstall… (re-signing Example — wait for it to finish)", enabled: false))
        XCTAssertNil(BuildsView.reinstallRefusal(for: build, apps: [], account: nil, busy: nil))
    }

    func test_an_item_with_nothing_to_act_on_says_why() throws {
        XCTAssertEqual(
            BuildsView.installItem(for: try record(target: "device", success: false), refusal: nil),
            .init(title: "Reinstall… (build failed)", enabled: false)
        )
        XCTAssertEqual(
            BuildsView.installItem(for: try record(target: "device", ipaPath: nil), refusal: nil),
            .init(title: "Reinstall… (archive not kept)", enabled: false)
        )
        XCTAssertEqual(
            BuildsView.revealItem(for: try record(target: "device", ipaPath: nil)),
            .init(title: "Reveal in Finder (no archive)", enabled: false)
        )
        XCTAssertEqual(
            BuildsView.logItem(for: try record(target: "device")),
            .init(title: "View log… (not saved)", enabled: false),
            "the fixture's log_path is null: a build run from Terminal"
        )
    }

    /// A build that stopped because Developer Mode was off (`stoppedAtNextStep`,
    /// 2.3.2 D1) is the person's step, not a failure: the row menu said
    /// "Reinstall… (build failed)" beside a Status of "Needs Developer
    /// Mode". Nothing was built, so there's still nothing to re-install. Any
    /// other failure keeps its words, and its first line in the Status column.
    func test_a_developer_mode_stop_is_not_called_a_failed_build() throws {
        let stopped = try record(target: "device", success: false, ipaPath: nil,
                                 error: "Developer Mode is off on Example iPhone\n  hint: Turn it on",
                                 nextStep: CLIContract.NextStep.developerMode)
        let failed = try record(target: "device", success: false, ipaPath: nil,
                                error: "cyan failed\n  hint: check the tweak")

        XCTAssertTrue(stopped.stoppedAtNextStep, "premise")
        XCTAssertEqual(BuildsView.installItem(for: stopped, refusal: nil),
                       .init(title: "Reinstall… (not built: needs Developer Mode)", enabled: false))
        XCTAssertEqual(BuildsView.installItem(for: failed, refusal: nil),
                       .init(title: "Reinstall… (build failed)", enabled: false))
        XCTAssertEqual(BuildsView.status(for: stopped), .nextStep, "neutral, not the red row")
        XCTAssertEqual(BuildsView.status(for: failed), .failed("cyan failed"))
        XCTAssertEqual(BuildsView.status(for: try record(target: "device")), .built)
    }

    // MARK: -

    /// A `BuildRecord` as `--builds --json` actually emits one.
    ///
    /// Decoded from JSON rather than constructed, because `BuildRecord` has an
    /// explicit `CodingKeys` enum and no memberwise init — and because a
    /// fixture that skipped the decode would not notice a key the CLI stopped
    /// sending. Note this does *not* set `convertFromSnakeCase`: nothing in
    /// this app does, and setting it would stop those explicit raw values
    /// matching.
    private func record(
        target: String, success: Bool = true, ipaPath: String? = "/cache/built/y.ipa",
        error: String? = nil, nextStep: String? = nil
    ) throws -> BuildRecord {
        func literal(_ value: String?) throws -> String {
            guard let value else { return "null" }
            return String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        }
        let json = """
        {"type":"build-record","id":1,"timestamp":"2026-08-18T12:00:00Z",\
        "app":"example","bundle_id":"com.example.app","version":"21.16.2",\
        "tweaks":[],"ipa_path":\(try literal(ipaPath)),"ipa_sha256":null,"log_path":null,\
        "signing_team":null,"udid":null,"target":"\(target)",\
        "success":\(success),"error":\(try literal(error)),"next_step":\(try literal(nextStep))}
        """
        return try XCTUnwrap(
            json.buildEvents().compactMap { event -> BuildRecord? in
                if case let .buildRecord(record) = event { return record }
                return nil
            }.first,
            "the fixture did not decode — a key the CLI sends is missing from it"
        )
    }
}

/// A title or sentence that names an app uses the name the sidebar shows:
/// its display name, and its short name (config.yaml's key, which commands
/// take) only when it has none.
@MainActor
final class AppDisplayNameTests: XCTestCase {
    private func app(_ name: String, displayName: String?) throws -> AppRecord {
        let shown = displayName.map { "\"\($0)\"" } ?? "null"
        let line = #"{"type":"app","name":"\#(name)","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":\#(shown),"delivery":"livecontainer","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
        guard case let .app(record)? = line.buildEvents().first else {
            XCTFail("fixture did not decode: \(line)")
            throw FixtureError()
        }
        return record
    }

    private func build(app: String) throws -> BuildRecord {
        let line = #"{"type":"build-record","id":3,"timestamp":"2026-08-18T12:00:00Z","app":"\#(app)","bundle_id":"com.example.app","version":"1.0","tweaks":[],"ipa_path":"/cache/built/y.ipa","ipa_sha256":null,"log_path":null,"signing_team":null,"udid":null,"target":"device","success":true,"error":null}"#
        guard case let .buildRecord(record)? = line.buildEvents().first else {
            XCTFail("fixture did not decode: \(line)")
            throw FixtureError()
        }
        return record
    }

    func test_the_shown_name_is_the_display_name_and_else_the_short_name() throws {
        XCTAssertEqual(try app("example_music_app", displayName: "Example").shownName, "Example")
        XCTAssertEqual(try app("example_music_app", displayName: nil).shownName, "example_music_app")
        XCTAssertEqual(try app("example_music_app", displayName: " ").shownName, "example_music_app",
                       "a blank display name is none")
    }

    func test_missing_app_placeholder() {
        XCTAssertEqual(ContentView.missingApp, "This app isn't in Graft.")
    }

    func test_edit_and_remove_name_the_app_by_its_display_name() throws {
        let named = try app("example_music_app", displayName: "Example")
        XCTAssertEqual(EditAppSheet.title(for: named), "Edit Example")
        XCTAssertEqual(SidebarView.removeTitle(for: named), "Remove Example…")
        XCTAssertEqual(
            SidebarView.removeMessage(for: named),
            "Its IPAs, builds and build history are kept."
        )
        XCTAssertEqual(SidebarView.removeAlertTitle(for: named), "Remove Example from Graft?")
        let unnamed = try app("example_music_app", displayName: nil)
        XCTAssertEqual(EditAppSheet.title(for: unnamed), "Edit example_music_app")
        XCTAssertEqual(SidebarView.removeTitle(for: unnamed), "Remove example_music_app…")
    }

    /// The rest of the places a short name showed: the sidebar's Stop
    /// building… and its confirmation's title (the app pane's too, through
    /// the same `name`), Remove's answer once a build has started, a save
    /// that failed after the Edit sheet closed.
    func test_stop_remove_and_save_errors_name_the_app_by_its_display_name() throws {
        let named = try app("example_music_app", displayName: "Example")
        XCTAssertEqual(SidebarView.stopTitle(for: named), "Stop building Example…")
        XCTAssertEqual(named[keyPath: \AppRecord.shownName], "Example", "the Stop confirmations' name")
        XCTAssertEqual(SidebarView.stillBuilding(named),
                       "Example is building. Wait for the build to finish, then remove Example.")
        XCTAssertEqual(EditAppSheet.saveFailed(named, "No."), "Couldn't save changes to Example: No.")
    }

    /// What the store says about the build it's running: the busy line under
    /// every build control, "Clean up old builds…"'s, and a Stop that came
    /// too late.
    func test_the_store_names_the_running_build_by_its_display_name() async throws {
        let line = #"{"type":"app","name":"example_music_app","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"Example","delivery":"livecontainer","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
        let store = ConfigStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")),
                                cliArgs: ["-c", "printf '%s\\n' '\(line)'"], notify: { _ in },
                                hold: TerminationHold(control: TerminationHoldTests.FakeControl()))
        _ = try await store.loadApps()
        XCTAssertEqual(store.shownName(of: "example_music_app"), "Example")
        XCTAssertEqual(store.shownName(of: "gone"), "gone")

        XCTAssertTrue(store.launchBuild(appName: "example_music_app", delivery: .unknown) {})
        XCTAssertEqual(store.busy?.explanation, "Example is building — wait for it to finish")
        store.cancelBuild(appName: "other")
        XCTAssertEqual(store.lastError, "other isn't building. Example is building and wasn't stopped.")
        store.endBuild(appName: "example_music_app")
    }

    /// The app pane's title and header: a blank display name reads as none,
    /// as the sidebar's row does, rather than as a blank title.
    func test_the_app_pane_title_uses_the_short_name_for_a_blank_display_name() async throws {
        let line = #"{"type":"app","name":"example_music_app","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":" ","delivery":"livecontainer","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
        let store = ConfigStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")),
                                cliArgs: ["-c", "printf '%s\\n' '\(line)'"], notify: { _ in })
        let layout = laidOutForMeasurement(
            ContentView(store: store, selection: .app("example_music_app"), adminShell: NoAdminShell()),
            width: 1100, height: 760
        )
        await eventually({ !store.apps.isEmpty }, "premise: the app was listed")
        settle(Hosted(window: layout.window, size: NSSize(width: 1100, height: 760)), seconds: 0.4)
        XCTAssertEqual(layout.window.title, "example_music_app")
        withExtendedLifetime(layout) {}
    }

    /// No view spells out `displayName ?? name` itself: that fallback is
    /// `shownName`'s, which also takes a blank display name for none.
    func test_no_view_falls_back_from_a_display_name_by_hand() throws {
        let fallback = try NSRegularExpression(pattern: #"\b(\w+)\.displayName\s*\?\?\s*\1\.name\b"#)
        var found: [String] = []
        for (path, source) in try ObservableStoresTests.appSources() {
            let code = NoRealDefaultsTests.blankCommentsAndStrings(source)
            let lines = code.components(separatedBy: "\n")
            for (index, line) in lines.enumerated()
            where fallback.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                found.append("\(path):\(index + 1)")
            }
        }
        XCTAssertEqual(found, [], "use AppRecord.shownName")
    }

    /// The Builds pane's App column and Re-install's title: a build carries
    /// the short name, so the name comes from the config's app by that name.
    func test_a_build_is_named_by_its_apps_display_name() throws {
        let apps = [try app("example_music_app", displayName: "Example"), try app("other", displayName: nil)]
        XCTAssertEqual(BuildsView.appName(for: try build(app: "example_music_app"), apps: apps), "Example")
        XCTAssertEqual(BuildsView.appName(for: try build(app: "other"), apps: apps), "other")
        XCTAssertEqual(BuildsView.appName(for: try build(app: "removed_app"), apps: apps), "removed_app",
                       "an app gone from the config has only the short name its build kept")
    }
}

/// A fixture that didn't decode: the test fails (`XCTFail`) rather than
/// skipping, since a key the CLI sends gone missing is a defect.
struct FixtureError: Error {}

/// One `--json` line of each kind these tests feed, decoded as the app
/// decodes the CLI's.
@MainActor
enum BuildFixtures {
    static func buildLine(id: Int = 3, udid: String? = nil, logPath: String? = nil, target: String = "device") -> String {
        let device = udid.map { "\"\($0)\"" } ?? "null"
        let log = logPath.map { "\"\($0)\"" } ?? "null"
        return #"{"type":"build-record","id":\#(id),"timestamp":"2026-08-18T12:00:00Z","app":"example","bundle_id":"com.example.app","version":"2.4.1","tweaks":[],"ipa_path":"/cache/built/y.ipa","ipa_sha256":null,"log_path":\#(log),"signing_team":null,"udid":\#(device),"target":"\#(target)","success":true,"error":null}"#
    }

    static func deviceLine(_ udid: String, _ name: String) -> String {
        #"{"type":"device","udid":"\#(udid)","name":"\#(name)","model":"iPhone14,2","ios_version":"17.0","connection_type":"USB","livecontainer_bundle_id":null,"is_default":false}"#
    }

    static func build(udid: String? = nil) throws -> BuildRecord {
        let line = buildLine(udid: udid)
        guard case let .buildRecord(record)? = line.buildEvents().first else {
            XCTFail("fixture did not decode: \(line)")
            throw FixtureError()
        }
        return record
    }

    static func device(_ udid: String, _ name: String) throws -> DeviceRecord {
        let line = deviceLine(udid, name)
        guard case let .device(record)? = line.buildEvents().first else {
            XCTFail("fixture did not decode: \(line)")
            throw FixtureError()
        }
        return record
    }
}

/// Re-install… pushes to a phone, so it asks first, naming the app, the
/// build and the device the CLI will install on. Its ellipsis promised a
/// dialog, and it installed at once.
@MainActor
final class ReinstallConfirmationTests: XCTestCase {
    private typealias Target = BuildsView.ReinstallTarget

    private func target(
        udid: String? = nil, defaultDevice: String? = nil, defaultKnown: Bool = true,
        devices: [DeviceRecord], unreadable: [String] = []
    ) throws -> Target {
        BuildsView.reinstallTarget(
            for: try BuildFixtures.build(udid: udid), defaultDevice: defaultDevice,
            defaultKnown: defaultKnown, devices: devices, unreadable: unreadable
        )
    }

    /// F3: a locked phone on Wi-Fi is listed by its service name; `seen_as`
    /// says which phone that is, and it is the one that counts as unreadable.
    func test_a_locked_wifi_phone_listed_by_its_service_name_is_connected_but_locked() throws {
        let line = #"{"type":"device-error","udid":"02:00:00:00:00:01@fe80::ff:fe00:1","error":"locked","seen_as":"0000XXXX-XXXXXXXXXXXXXX01"}"#
        guard case let .deviceError(record)? = line.buildEvents().first else {
            return XCTFail("fixture did not decode")
        }
        let unreadable = BuildsView.unreadableUDIDs([record])

        XCTAssertEqual(try target(udid: "0000XXXX-XXXXXXXXXXXXXX01", devices: [], unreadable: unreadable),
                       .unnamed("the device this build was delivered to"))
    }

    /// The confirmation asks for the phones it couldn't read through
    /// `unreadableUDIDs`, so a service name counts as the phone it was seen
    /// as: never `deviceErrors`' listed udids, which the helper's own test
    /// can't see.
    func test_the_confirmation_reads_the_unreadable_phones_through_the_helper() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Graft/Views/Builds/BuildsView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        func count(_ pattern: String) throws -> Int {
            try NSRegularExpression(pattern: pattern)
                .numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source))
        }
        XCTAssertEqual(try count(#"unreadable\s*:[^\n]*Self\s*\.\s*unreadableUDIDs\s*\(\s*devices\s*\.\s*deviceErrors\s*\)"#), 1)
        XCTAssertEqual(try count(#"deviceErrors\s*\.\s*map\s*\(\s*\\\s*\.\s*udid\s*\)"#), 0)
    }

    /// The CLI's rule (`_do_reinstall_build`): `row["udid"] or
    /// cfg.default_device_udid`, and then that phone must be connected
    /// (`select_device`); only with neither does it take the first connected.
    /// `--devices` marks no default that isn't plugged in, so a default
    /// can't be read off the phones that are.
    func test_the_target_is_the_phone_the_cli_requires() throws {
        let phone = try BuildFixtures.device("UDID-1", "Example iPhone")
        let pad = try BuildFixtures.device("UDID-2", "Example iPad")

        // The build's own phone, over the default.
        XCTAssertEqual(try target(udid: "UDID-1", defaultDevice: "UDID-2", devices: [phone, pad]),
                       .phone("Example iPhone"))
        XCTAssertEqual(try target(udid: "UDID-9", defaultDevice: "UDID-1", devices: [phone]),
                       .notConnected("the device this build was delivered to"),
                       "the build's phone is required, not the default nor the one connected")
        XCTAssertEqual(try target(udid: "UDID-9", devices: [phone], unreadable: ["UDID-9"]),
                       .unnamed("the device this build was delivered to"), "connected, but locked")

        // No phone of its own: the default.
        XCTAssertEqual(try target(defaultDevice: "UDID-2", devices: [phone, pad]), .phone("Example iPad"))
        XCTAssertEqual(try target(defaultDevice: "UDID-DEF", devices: [phone]),
                       .notConnected("the default device"),
                       "the default is unplugged and another phone is connected: not that phone")
        XCTAssertEqual(try target(defaultDevice: "UDID-DEF", devices: []), .notConnected("the default device"))

        // Neither: the first connected.
        XCTAssertEqual(try target(devices: [phone]), .phone("Example iPhone"))
        XCTAssertEqual(try target(devices: [phone, pad]), .firstConnected)
        XCTAssertEqual(try target(devices: [phone], unreadable: ["UDID-3"]), .firstConnected)
        XCTAssertEqual(try target(devices: []), .noneConnected)
        XCTAssertEqual(try target(defaultDevice: "", devices: [phone]), .phone("Example iPhone"),
                       "a blank default is none")

        // config.yaml unread: the default is unknown, so no phone is named.
        XCTAssertEqual(try target(defaultKnown: false, devices: [phone]), .defaultOrFirst)
        XCTAssertEqual(try target(defaultKnown: false, devices: []), .noneConnected)
        XCTAssertEqual(try target(udid: "UDID-1", defaultKnown: false, devices: [phone]), .phone("Example iPhone"),
                       "a build's own phone needs no default")
    }

    func test_the_words_name_the_app_the_build_and_the_device() throws {
        let build = try BuildFixtures.build()
        let when = DateHelpers.readable("2026-08-18T12:00:00Z")
        let what = "the Example 2.4.1 build from \(when)"
        func words(_ target: Target) -> BuildsView.ReinstallWords {
            BuildsView.reinstallConfirmation(for: build, appName: "Example", target: target)
        }
        XCTAssertEqual(words(.phone("Example iPhone")), .init(
            title: "Reinstall Example?", message: "This installs \(what) on “Example iPhone”.", canConfirm: true))
        XCTAssertEqual(words(.firstConnected).message, "This installs \(what) on the first connected iPhone or iPad.")
        XCTAssertEqual(words(.unnamed("the device this build was delivered to")).message,
                       "This installs \(what) on the device this build was delivered to.")
        // An iPad is a device too: "phone" named only half of them.
        XCTAssertEqual(words(.notConnected("the device this build was delivered to")).title,
                       "The device this build was delivered to isn't connected")
        XCTAssertTrue(words(.defaultOrFirst).canConfirm)
        XCTAssertEqual(words(.notConnected("the default device")), .init(
            title: "The default device isn't connected",
            message: "Reinstalling \(what) needs the default device. Connect the device, then choose Reinstall… again.",
            canConfirm: false))
        XCTAssertEqual(words(.noneConnected).title, "No iPhone or iPad is connected")
        XCTAssertFalse(words(.noneConnected).canConfirm)
    }

    // MARK: - The Builds pane itself

    /// The Builds pane with one build, behind a `graft` that logs each run:
    /// its devices, config.yaml's default device, the app, and
    /// `--reinstall-build`.
    private struct Pane {
        let box: Hosted
        let cli: ScriptCLI
        /// What the hold over the quit was asked (`TerminationHold`).
        let control: TerminationHoldTests.FakeControl
        /// There once the stand-in has said it handed the Mac build over.
        let handed: URL

        var reinstalls: [String] { cli.argv().filter { $0.contains("--reinstall-build") } }
    }

    /// `PlayCover`'s handoff of the Mac build, said at once; then the wait,
    /// which only a Stop ends (30 s at most).
    private static let handedLine = #"{"type":"handed-to-playcover","filename":"y.ipa","path":"/cache/built/y.ipa","bundle_id":"com.example.app","display_name":"Example"}"#

    private func pane(defaultDevice: String?, logPath: String? = nil, target: String = "device") async throws -> Pane {
        let settings = #"{"type":"settings","default_device_udid":\#(defaultDevice.map { "\"\($0)\"" } ?? "null"),"archive_keep":2,"signing_cert":null,"signing_profile":null,"signing_team_id":null}"#
        let app = #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"Example","delivery":"livecontainer","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
        let handed = FileManager.default.temporaryDirectory.appending(path: "builds-handed-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: handed) }
        let cli = try ScriptCLI("""
        case " $* " in
          *" --list "*) printf '%s\\n' '\(app)' ;;
          *" --settings "*) printf '%s\\n' '\(settings)' ;;
          *" --devices "*) printf '%s\\n' '\(BuildFixtures.deviceLine("UDID-1", "Example iPhone"))' '{"type":"devices-end","count":1,"failed":0}' ;;
          *" --builds "*) printf '%s\\n' '\(BuildFixtures.buildLine(logPath: logPath, target: target))' ;;
          *" --install-to-mac "*)
            printf '%s\\n' '\(Self.handedLine)'
            touch '\(handed.path)'
            i=0; while [ $i -lt 600 ]; do /bin/sleep 0.05; i=$((i+1)); done ;;
        esac
        exit 0
        """, test: self)
        let builds = BuildsStore(runner: cli.runner)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let devices = DevicesStore(runner: cli.runner)
        _ = try await builds.load()
        _ = try await config.loadApps()
        _ = try await devices.load()
        XCTAssertEqual(builds.builds.count, 1, "premise: the build is listed")
        XCTAssertEqual(devices.devices.map(\.name), ["Example iPhone"], "premise: one phone is connected")
        let control = TerminationHoldTests.FakeControl()
        let hold = TerminationHold(control: control)
        let defaults = throwawayDefaults("ReinstallConfirmationTests")
        let updates = AppUpdatesStore(runner: cli.runner, config: config, defaults: defaults,
                                      now: { Date() }, hold: hold)
        let view = BuildsView(store: builds, config: config, artwork: ArtworkStore(runner: cli.runner),
                              staged: StagedIPAStore(runner: cli.runner, hold: hold), devices: devices,
                              settings: SettingsStore(runner: cli.runner), appUpdates: updates)
        let box = hosted(view, size: NSSize(width: 900, height: 500))
        addTeardownBlock { takeDown(box) }
        settle(box, seconds: 0.3)
        return Pane(box: box, cli: cli, control: control, handed: handed)
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// Choose `title` in the build row's own menu, as a click does.
    ///
    /// SwiftUI fills a `Menu`'s `NSMenu` only as it opens, from its popup
    /// cell's `popUpButtonCell:willShowMenu:`; a test can't open it (menu
    /// tracking never sees a synthetic mouse-up), so it asks for the same
    /// fill, then performs the item, which runs the row's own Button.
    private func chooseReinstall(in pane: Pane) async throws {
        try await press("Reinstall…", in: pane)
    }

    /// Press a row's own button, which the Accessibility tree names: a
    /// `Table` cell is invisible to an NSView walk, but not to it.
    private func press(_ name: String, in pane: Pane) async throws {
        try AccessibilityTree.requireServed()
        try await CachePaneTests.press(name, whenShownIn: pane.box)
    }

    /// The titles in the row's ⋯ menu.
    private func menuTitles(in pane: Pane) throws -> [String] {
        let popup = try XCTUnwrap(views(NSPopUpButton.self, in: pane.box.window.contentView).first,
                                  "no row menu in the Builds table")
        let menu = try XCTUnwrap(popup.menu)
        let fill = NSSelectorFromString("popUpButtonCell:willShowMenu:")
        let coordinator = try XCTUnwrap(menu.delegate as AnyObject?, "the row menu has no SwiftUI coordinator")
        _ = coordinator.perform(fill, with: popup.cell, with: menu)
        return menu.items.map(\.title).filter { !$0.isEmpty }
    }

    private func choose(_ title: String, in pane: Pane) throws {
        let popup = try XCTUnwrap(views(NSPopUpButton.self, in: pane.box.window.contentView).first,
                                  "no row menu in the Builds table")
        let menu = try XCTUnwrap(popup.menu)
        let fill = NSSelectorFromString("popUpButtonCell:willShowMenu:")
        let coordinator = try XCTUnwrap(menu.delegate as AnyObject?, "the row menu has no SwiftUI coordinator")
        guard coordinator.responds(to: fill) else {
            return XCTFail("SwiftUI no longer fills a Menu through \(fill): this test needs another way in")
        }
        _ = coordinator.perform(fill, with: popup.cell, with: menu)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title },
                                  "no \(title) in \(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
    }

    private func alert(of pane: Pane) async throws -> NSWindow {
        await eventually({ pane.box.window.attachedSheet != nil }, "the confirmation never came up")
        return try XCTUnwrap(pane.box.window.attachedSheet)
    }

    private func button(_ title: String, in sheet: NSWindow) -> NSButton? {
        views(NSButton.self, in: sheet.contentView).first { $0.title == title }
    }

    private func texts(in sheet: NSWindow) -> [String] {
        views(NSTextField.self, in: sheet.contentView).map(\.stringValue)
    }

    /// The row's Re-install… asks first, naming the phone, and installs
    /// nothing until Re-install is pressed; then the re-install sheet runs
    /// `--reinstall-build` as before. Return is Re-install and Escape is
    /// Cancel, as in any macOS confirmation.
    func test_re_install_asks_first_then_runs_the_re_install() async throws {
        let pane = try await pane(defaultDevice: nil)
        try await chooseReinstall(in: pane)
        let sheet = try await alert(of: pane)
        let when = DateHelpers.readable("2026-08-18T12:00:00Z")
        XCTAssertTrue(texts(in: sheet).contains("Reinstall Example?"), "\(texts(in: sheet))")
        XCTAssertTrue(texts(in: sheet).contains("This installs the Example 2.4.1 build from \(when) on “Example iPhone”."),
                      "\(texts(in: sheet))")
        let cancel = try XCTUnwrap(button("Cancel", in: sheet))
        let reinstall = try XCTUnwrap(button(BuildsView.reinstallButton, in: sheet))
        XCTAssertEqual(cancel.keyEquivalent, "\u{1b}", "Escape cancels")
        XCTAssertEqual(reinstall.keyEquivalent, "\r", "Return confirms")
        XCTAssertEqual(pane.reinstalls, [], "nothing runs before it's confirmed")

        reinstall.performClick(nil)
        await eventually({ pane.reinstalls == ["--json --reinstall-build 3"] },
                         "the confirmed re-install never ran: \(pane.cli.argv())")
    }

    /// The ⋯ menu keeps View log…, Reveal in Finder and Copy build command;
    /// the main action is the row's own button, which the Accessibility tree
    /// names.
    func test_the_row_menu_holds_the_three_and_the_row_has_its_button() async throws {
        let device = try await pane(defaultDevice: nil)
        XCTAssertEqual(try menuTitles(in: device),
                       ["View log… (not saved)", "Reveal in Finder", "Copy build command"])
        try AccessibilityTree.requireServed()
        var names = try AccessibilityTree.nodes(in: device.box.window).filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(names.contains("Reinstall…"), "\(names)")
        XCTAssertFalse(names.contains("Install on Mac…"), "\(names)")

        let mac = try await pane(defaultDevice: nil, target: "mac")
        names = try AccessibilityTree.nodes(in: mac.box.window).filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(names.contains("Install on Mac…"), "\(names)")
        XCTAssertFalse(names.contains("Reinstall…"), "\(names)")
    }

    /// A re-install may be the install an update was offering, or an older
    /// build the update then offers to replace: the app's update plan is read
    /// again once it ends, so its Update badge follows (review 23-2, item 7).
    func test_a_re_install_reads_the_apps_update_plan_again() async throws {
        let pane = try await pane(defaultDevice: nil)
        let quick = AppUpdatesStore.quickArguments(apps: ["example"]).joined(separator: " ")
        try await chooseReinstall(in: pane)
        let sheet = try await alert(of: pane)
        try XCTUnwrap(button(BuildsView.reinstallButton, in: sheet)).performClick(nil)
        await eventually({ pane.reinstalls == ["--json --reinstall-build 3"] }, "the re-install never ran")
        await eventually({ pane.cli.argv().contains(quick) }, "the app's update plan wasn't read again")
    }

    /// Install to Mac… in Builds: after the handoff the CLI waits up to two
    /// minutes for PlayCover's install. The wait holds the quit, and the
    /// strip's Stop ends it, never the handoff (review 23-2, §11).
    func test_install_to_mac_holds_the_quit_and_its_stop_ends_the_wait() async throws {
        try AccessibilityTree.requireServed()
        let pane = try await pane(defaultDevice: nil, target: "mac")
        try await press("Install on Mac…", in: pane)
        await eventually({ pane.cli.argv().contains { $0.contains(CLIContract.Flag.installToMac) } },
                         "Install on Mac never ran")
        await eventually({ pane.control.isHeld(TerminationHold.waitingForPlayCover) },
                         "nothing held the quit while Builds waited for PlayCover")
        await eventually({ FileManager.default.fileExists(atPath: pane.handed.path) },
                         "premise: the stand-in handed it over")

        try await CachePaneTests.press("Stop", whenShownIn: pane.box)
        await eventually({ pane.control.isLetGo(TerminationHold.waitingForPlayCover) && pane.control.isBalanced },
                         "the Stop didn't end the wait")
        let line = MacInstall(handed: nil, ending: .stopped).endingLines(app: "Example", retry: .buildsRow)[0].text
        try await CachePaneTests.waitForText(line, in: pane.box)
    }

    /// Escape and Command-period close the confirmation, as Cancel, and
    /// nothing is installed.
    ///
    /// Escape goes in through `NSApp.sendEvent`, as a key press does: the
    /// alert's button whose key equivalent is Escape takes it. Command-period
    /// can't: AppKit routes it only for the key window of the active app, and
    /// a test host is never the active app (it would take the screen from
    /// whoever is using it). So it takes the route AppKit documents for it
    /// (`NSResponder.cancelOperation(_:)`): the window asks its views for
    /// the key equivalent, and with none taking it, sends `cancelOperation:`
    /// to its first responder, which the alert answers with its
    /// Escape button. Re-install, which has Return, mustn't take it.
    func test_escape_and_command_period_cancel_the_confirmation() async throws {
        let pane = try await pane(defaultDevice: nil)
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags, _ code: UInt16, in sheet: NSWindow) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: sheet.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            ))
        }

        try await chooseReinstall(in: pane)
        var sheet = try await alert(of: pane)
        NSApp.sendEvent(try key("\u{1b}", [], 53, in: sheet))
        await eventually({ pane.box.window.attachedSheet == nil }, "Escape didn't close the confirmation")
        settle(pane.box, seconds: 0.3)
        XCTAssertEqual(pane.reinstalls, [], "Escape installed it")

        try await chooseReinstall(in: pane)
        sheet = try await alert(of: pane)
        XCTAssertFalse(sheet.performKeyEquivalent(with: try key(".", .command, 47, in: sheet)),
                       "a button took Command-period as its own key equivalent")
        let responder = try XCTUnwrap(sheet.firstResponder)
        XCTAssertTrue(responder.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil),
                      "nothing in the alert answers cancelOperation:")
        await eventually({ pane.box.window.attachedSheet == nil }, "Command-period didn't close the confirmation")
        settle(pane.box, seconds: 0.3)
        XCTAssertEqual(pane.reinstalls, [], "Command-period installed it")
    }

    /// The row's View log… opens the build's log by its app's display name,
    /// as the row does, not its config key.
    func test_view_log_names_the_app_by_its_display_name() async throws {
        try AccessibilityTree.requireServed()
        let pane = try await pane(defaultDevice: nil, logPath: "/logs/build-3.jsonl")
        try choose("View log…", in: pane)
        await eventually({ pane.box.window.attachedSheet != nil }, "the log never opened")
        settle(pane.box, seconds: 0.3)
        // Read through the pane's window: the Accessibility API lists a
        // sheet as its window's child, not as a window of its own.
        let texts = try AccessibilityTree.texts(in: pane.box.window)
        XCTAssertTrue(texts.contains(BuildLogView.title("Example")), "\(texts)")
        XCTAssertFalse(texts.contains(BuildLogView.title("example")), "\(texts)")
    }

    /// A build with no phone of its own goes to config.yaml's default device.
    /// With that one unplugged and another connected, the CLI refuses
    /// rather than use the other, so the confirmation says it isn't
    /// connected and offers no Re-install.
    func test_an_unplugged_default_is_named_and_nothing_is_offered() async throws {
        let pane = try await pane(defaultDevice: "UDID-DEF")
        try await chooseReinstall(in: pane)
        let sheet = try await alert(of: pane)
        XCTAssertTrue(texts(in: sheet).contains("The default device isn't connected"), "\(texts(in: sheet))")
        XCTAssertFalse(texts(in: sheet).joined().contains("Example iPhone"), "\(texts(in: sheet))")
        XCTAssertNil(button(BuildsView.reinstallButton, in: sheet), "nothing to confirm")
        let ok = try XCTUnwrap(button("OK", in: sheet))
        ok.performClick(nil)
        await eventually({ pane.box.window.attachedSheet == nil }, "OK didn't close it")
        settle(pane.box, seconds: 0.3)
        XCTAssertEqual(pane.reinstalls, [])
    }
}

/// The re-install sheet's pill, event by event and at the end of the run.
///
/// Its switch ended in `default: break`, which dropped `.nextStep`: a
/// re-install that stopped at the person's step (Developer Mode off) would
/// have stayed "Running…" until the CLI exited 1, then turned red as an
/// unexplained failure. No `--reinstall-build` stops there today; every case
/// is named now, so the next one added is a compile error, not ignored.
@MainActor
final class ReinstallSheetStateTests: XCTestCase {
    private let running = BuildState.running(stage: CLIContract.Stage.sideloadInstall)

    func test_a_step_for_the_person_ends_the_run_neutral() throws {
        let step = try XCTUnwrap(BuildNextStep(kind: CLIContract.NextStep.developerMode,
                                               said: "Developer Mode is off on Example iPhone"))
        XCTAssertEqual(ReinstallSheet.state(after: .nextStep(step, elapsed: 1.0), from: running), .idle,
                       "not running any more, and not a failure")

        let end = try BuildEvent.decode(line: #"{"type":"build-end","app":"example","ok":false,"stopped":false,"elapsed_seconds":1.0,"error":"Developer Mode is off on Example iPhone","next_step":"developer-mode"}"#)
        XCTAssertEqual(ReinstallSheet.ending(events: [end], exitCode: 1), .nextStep,
                       "the CLI exits 1 for it: not the unexplained failure")
    }

    func test_every_other_event_moves_the_pill_as_before() {
        XCTAssertEqual(ReinstallSheet.state(after: .stage(name: "sign", status: "start"), from: .idle),
                       .running(stage: "sign"))
        XCTAssertEqual(ReinstallSheet.state(after: .stage(name: "sign", status: "end"), from: running), running)
        XCTAssertEqual(ReinstallSheet.state(after: .finished(ok: true, error: nil, elapsed: 1.0), from: running), .ok)
        XCTAssertEqual(ReinstallSheet.state(after: .finished(ok: false, error: "no device", elapsed: 1.0), from: running),
                       .failed(message: "no device"))
        XCTAssertEqual(ReinstallSheet.state(after: .finished(ok: false, error: nil, elapsed: nil), from: running),
                       .failed(message: "failed"))
        XCTAssertEqual(ReinstallSheet.state(after: .stopped(elapsed: 1.0), from: running), .cancelled)
        XCTAssertEqual(ReinstallSheet.state(after: .log(source: "graft", line: "pushing"), from: running), running,
                       "transcript only")
        XCTAssertEqual(ReinstallSheet.state(after: .start(app: "example", delivery: .sideload), from: running), running)
    }

    func test_the_end_of_the_run_reads_the_exit_after_the_events() throws {
        let stopped = try BuildEvent.decode(line: #"{"type":"build-end","app":"example","ok":false,"stopped":true,"error":null}"#)
        let failed = try BuildEvent.decode(line: #"{"type":"build-end","app":"example","ok":false,"stopped":false,"error":"no device"}"#)
        XCTAssertEqual(ReinstallSheet.ending(events: [stopped], exitCode: 143), .stopped)
        XCTAssertEqual(ReinstallSheet.ending(events: [failed], exitCode: 1), .unexplained,
                       "`report(unexplained:)` keeps a `build-end`'s own failure")
        XCTAssertEqual(ReinstallSheet.ending(events: [], exitCode: 8), .unexplained, "raised before build-start")
        XCTAssertEqual(ReinstallSheet.ending(events: [], exitCode: 0), .asStreamed)
    }
}

/// The Builds table in the default window: each row's button and ⋯ menu
/// inside the pane, a status whole on two lines, no row taller, and wider
/// windows as they were however the window got there.
@MainActor
final class BuildsTableWidthTests: XCTestCase {
    /// The app's name, longer than App is wide in the default window.
    static let longName = "Example App With A Much Longer Name"
    static let failure = "error: the example build failed with a fairly long first line of text"

    /// A `build-record` line for app example, version 2.4.1.
    static func record(id: Int, target: String = "device", success: Bool = true, error: String? = nil,
                       nextStep: String? = nil, tweaks: String = "[]", logPath: String? = nil) -> String {
        let err = error.map { "\"\($0)\"" } ?? "null"
        let next = nextStep.map { "\"\($0)\"" } ?? "null"
        let log = logPath.map { "\"\($0)\"" } ?? "null"
        let ipa = success ? "\"/cache/built/y.ipa\"" : "null"
        return #"{"type":"build-record","id":\#(id),"timestamp":"2026-08-18T12:00:00Z","app":"example","bundle_id":"com.example.app","version":"2.4.1","tweaks":\#(tweaks),"ipa_path":\#(ipa),"ipa_sha256":null,"log_path":\#(log),"signing_team":null,"udid":null,"target":"\#(target)","success":\#(success),"error":\#(err),"next_step":\#(next)}"#
    }

    /// One row in each state, top to bottom: a device build with two tweaks
    /// (Built, Reinstall…), a Mac build (Built, the MAC chip, Install on
    /// Mac…, the wider button), a build stopped for Developer Mode ("Needs
    /// Developer Mode", the longest status) and a failed build (its error's
    /// first line).
    static let rows = [
        record(id: 4, tweaks: #"["example-tweak.deb","another-tweak.dylib"]"#),
        record(id: 3, target: "mac"),
        record(id: 2, success: false, error: "Developer Mode is off on iPhone 15 Pro",
               nextStep: CLIContract.NextStep.developerMode),
        record(id: 1, success: false, error: failure),
    ]

    /// Each row's height with a one-line status, in `rows`' order, the same
    /// at 640, 680 and 1210 points (measured 2026-12-10): the MAC chip makes
    /// its row 2 points taller.
    static let rowHeights: [CGFloat] = [40, 42, 40, 40]

    /// The Builds pane `width` wide, listing `rows`, all of app example
    /// named `longName`, behind a stand-in `graft`. Nothing leaves this Mac.
    private func pane(width: CGFloat, rows: [String]? = nil) async throws -> Hosted {
        let rows = rows ?? Self.rows
        let settings = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":null,"signing_profile":null,"signing_team_id":null}"#
        let app = #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"\#(Self.longName)","delivery":"livecontainer","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
        let builds = rows.map { "'\($0)'" }.joined(separator: " ")
        let cli = try ScriptCLI("""
        case " $* " in
          *" --list "*) printf '%s\\n' '\(app)' ;;
          *" --settings "*) printf '%s\\n' '\(settings)' ;;
          *" --devices "*) printf '%s\\n' '\(BuildFixtures.deviceLine("UDID-1", "iPhone 15 Pro"))' '{"type":"devices-end","count":1,"failed":0}' ;;
          *" --builds "*) printf '%s\\n' \(builds) ;;
        esac
        exit 0
        """, test: self)
        let store = BuildsStore(runner: cli.runner)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let devices = DevicesStore(runner: cli.runner)
        _ = try await store.load()
        _ = try await config.loadApps()
        _ = try await devices.load()
        XCTAssertEqual(store.builds.count, rows.count, "premise: every build is listed")
        let hold = TerminationHold(control: TerminationHoldTests.FakeControl())
        let updates = AppUpdatesStore(runner: cli.runner, config: config,
                                      defaults: throwawayDefaults("BuildsTableWidthTests"),
                                      now: { Date() }, hold: hold)
        let view = BuildsView(store: store, config: config, artwork: ArtworkStore(runner: cli.runner),
                              staged: StagedIPAStore(runner: cli.runner, hold: hold), devices: devices,
                              settings: SettingsStore(runner: cli.runner), appUpdates: updates)
        let box = hosted(view, size: NSSize(width: width, height: Metrics.windowMinHeight))
        settle(box)
        return box
    }

    /// The row's buttons and its ⋯ menu.
    static let controls = [BuildsView.reinstallTitle, BuildsView.installOnMacTitle, "Build actions"]

    /// Each of `controls`' width, read off the tree: in a wide window, its
    /// whole size.
    private func controlWidths(in box: Hosted) throws -> [String: CGFloat] {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        var widths: [String: CGFloat] = [:]
        for node in nodes where [kAXButtonRole, kAXMenuButtonRole].contains(node.role) && Self.controls.contains(node.name) {
            widths[node.name] = AccessibilityTree.frame(of: node)?.width
        }
        return widths
    }

    /// Each row's Reinstall… or Install on Mac… and every row's ⋯ menu lie
    /// inside the pane and inside the Actions column at their whole size
    /// (`whole`, read in a wide window), the table doesn't scroll sideways,
    /// and App keeps its 100 points.
    private func assertButtonsInside(_ box: Hosted, whole: [String: CGFloat],
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        // Each read off the tree first, then asserted.
        let reinstall = PaneFit.assertInside(BuildsView.reinstallTitle, in: nodes, of: box, file: file, line: line)
        let installOnMac = PaneFit.assertInside(BuildsView.installOnMacTitle, in: nodes, of: box, file: file, line: line)
        let menus = PaneFit.assertInside("Build actions", in: nodes, of: box, file: file, line: line)
        XCTAssertEqual(reinstall.count, 1, "the device build's Reinstall…, at \(box.size.width) pt", file: file, line: line)
        XCTAssertEqual(installOnMac.count, 1, "the Mac build's Install on Mac…, at \(box.size.width) pt",
                       file: file, line: line)
        XCTAssertEqual(menus.count, Self.rows.count, "each row's menu, at \(box.size.width) pt", file: file, line: line)
        try PaneFit.assertNoSidewaysScrolling(in: box, column: "Actions", file: file, line: line)

        // App keeps its 100 points (`BuildsView.appWidth`): the others give
        // way, App doesn't.
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table", file: file, line: line)
        let app = try XCTUnwrap(table.tableColumns.first { $0.title == "App" }, "no App column", file: file, line: line)
        XCTAssertGreaterThanOrEqual(app.width, BuildsView.appWidth - 0.5, "App's width at \(box.size.width) pt",
                                    file: file, line: line)

        // Every row's button and ⋯ menu lie inside the Actions column itself,
        // not only inside the pane: inside its cell, which is the column's
        // width (`rect(ofColumn:)` adds the spacing around the column).
        let actions = try XCTUnwrap(table.tableColumns.firstIndex { $0.title == "Actions" }, file: file, line: line)
        let cell = try XCTUnwrap(table.view(atColumn: actions, row: 0, makeIfNecessary: false), "no Actions cell",
                                 file: file, line: line)
        let window = try XCTUnwrap(cell.window, file: file, line: line)
        let column = window.convertToScreen(cell.convert(cell.bounds, to: nil))
        XCTAssertEqual(column.width, table.tableColumns[actions].width, accuracy: 0.5,
                       "premise: the cell is the column's width", file: file, line: line)
        for (name, frames) in [(BuildsView.reinstallTitle, reinstall), (BuildsView.installOnMacTitle, installOnMac),
                               ("Build actions", menus)] {
            let size = try XCTUnwrap(whole[name], "\(name) in a wide window", file: file, line: line)
            for frame in frames {
                XCTAssertEqual(frame.width, size, accuracy: 0.5, "\(name) keeps its size at \(box.size.width) pt",
                               file: file, line: line)
                XCTAssertGreaterThanOrEqual(frame.minX, column.minX - 0.5,
                                            "\(name) starts left of Actions (\(column.minX)...\(column.maxX)): \(frame)",
                                            file: file, line: line)
                XCTAssertLessThanOrEqual(frame.maxX, column.maxX + 0.5,
                                         "\(name) runs past Actions (\(column.minX)...\(column.maxX)): \(frame)",
                                         file: file, line: line)
            }
        }
    }

    /// In the default window, with the sidebar at its usual width and at its
    /// narrowest, each row's Reinstall… or Install on Mac… and its ⋯ menu
    /// are whole inside the pane and inside the Actions column at the size
    /// they have in a wide window, the table doesn't scroll sideways, and
    /// App keeps its 100 points. The app's name is cut at its end, on one
    /// line, and whole in its tooltip.
    func test_in_the_default_window_each_rows_buttons_are_inside_the_pane() async throws {
        try AccessibilityTree.requireServed()
        let wide = try await pane(width: 1210)
        let whole = try controlWidths(in: wide)
        XCTAssertEqual(Set(whole.keys), Set(Self.controls), "premise: each read in a wide window")
        takeDown(wide)
        for width in PaneFit.defaultWidths {
            let box = try await pane(width: width)
            try assertButtonsInside(box, whole: whole)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            try PaneFit.assertCut(Self.longName, font: .systemFont(ofSize: 13, weight: .medium), in: nodes, of: box)
            try assertTweaksShown(in: box, nodes: nodes)
            try assertShownWidths(in: box)
            takeDown(box)
        }
    }

    /// A status wraps to a second line before it's cut: in the default
    /// window "Needs Developer Mode" is whole ("Needs Developer / Mode" at
    /// 640 points), and a failure's first line keeps its whole text in the
    /// tooltip. Every status centers in its row, as the row's other columns
    /// do (the menu, and the app's name over its version), and no row is
    /// taller than with a one-line status (`rowHeights`). The version under
    /// the name has its tooltip.
    func test_in_the_default_window_a_status_wraps_and_no_row_is_taller() async throws {
        try AccessibilityTree.requireServed()
        let font = NSFont.systemFont(ofSize: 13)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        for width in PaneFit.defaultWidths {
            let box = try await pane(width: width)
            let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table")
            let heights = (0..<table.numberOfRows).map { table.rect(ofRow: $0).height }
            XCTAssertEqual(heights.count, Self.rowHeights.count, "every row, at \(width) pt")
            for (row, (height, before)) in zip(heights, Self.rowHeights).enumerated() {
                XCTAssertLessThanOrEqual(height, before, "row \(row) taller than with a one-line status, at \(width) pt")
            }

            let nodes = try AccessibilityTree.nodes(in: box.window)
            var frames: [String: [CGRect]] = [:]
            for node in nodes where node.role == kAXStaticTextRole || node.name == "Build actions" {
                let key = node.role == kAXStaticTextRole ? (node.value as? String ?? "") : node.name
                if let frame = AccessibilityTree.frame(of: node) { frames[key, default: []].append(frame) }
            }
            let status = BuildNextStep.historyStatus
            let stopped = try XCTUnwrap(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == status },
                                        "no \(status)")
            XCTAssertEqual(stopped.help, status, "its tooltip, at \(width) pt")
            let shown = try XCTUnwrap(frames[status]?.first, "\(status) has no frame")
            let needs = (status as NSString).boundingRect(
                with: CGSize(width: shown.width, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]
            ).height
            XCTAssertLessThanOrEqual(needs, 2 * lineHeight + 1, "premise: two lines hold it at \(shown.width) pt")
            XCTAssertGreaterThanOrEqual(shown.height + 1, needs,
                                        "\(status) cut to \(shown.height) of the \(needs) pt it needs, at \(width) pt")
            let failed = nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == Self.failure }
            XCTAssertEqual(failed?.help, Self.failure, "the failure's whole line in its tooltip, at \(width) pt")
            let version = nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == "2.4.1" }
            XCTAssertEqual(version?.help, "2.4.1", "the version's tooltip, at \(width) pt")

            // Centered: each status's middle is its row's, the menu's and
            // the app's name-over-version's.
            let menus = try XCTUnwrap(frames["Build actions"], "no menus")
            let names = try XCTUnwrap(frames[Self.longName], "no names")
            let versions = try XCTUnwrap(frames["2.4.1"], "no versions")
            for text in ["Built", status, Self.failure] {
                for frame in frames[text] ?? [] {
                    let menu = try XCTUnwrap(menus.first { abs($0.midY - frame.midY) < 20 }, "\(text)'s row's menu")
                    XCTAssertEqual(frame.midY, menu.midY, accuracy: 1, "\(text) centered with its row's menu, at \(width) pt")
                    // The name nearest above, and the version right under it.
                    let name = try XCTUnwrap(names.filter { $0.minY <= frame.midY }.max { $0.minY < $1.minY },
                                             "\(text)'s row's name")
                    let under = try XCTUnwrap(versions.filter { $0.minY >= name.maxY - 1 }.min { $0.minY < $1.minY },
                                              "\(text)'s row's version")
                    XCTAssertEqual(frame.midY, (name.minY + under.maxY) / 2, accuracy: 1,
                                   "\(text) centered with the app's name over its version, at \(width) pt")
                }
            }
            takeDown(box)
        }
    }

    /// The widths at a2d712ab in a 1210-point pane (a 1470-point window
    /// beside the usual sidebar): When 160, App and Tweaks 233.5 each,
    /// Status 180, Actions 303.
    static let wideWidths: [CGFloat] = [160, 233.5, 233.5, 180, 303]

    private func assertWideWidths(in box: Hosted, file: StaticString = #filePath, line: UInt = #line) throws {
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table", file: file, line: line)
        XCTAssertEqual(table.tableColumns.map(\.title), ["When", "App", "Tweaks", "Status", "Actions"],
                       file: file, line: line)
        for (column, width) in zip(table.tableColumns, Self.wideWidths) {
            XCTAssertEqual(column.width, width, accuracy: 0.5, column.title, file: file, line: line)
        }
    }

    /// A wide window opened at its width keeps the widths it had, Tweaks
    /// among them.
    func test_a_wider_window_keeps_the_widths_it_had() async throws {
        let box = try await pane(width: 1210)
        try assertWideWidths(in: box)
        try assertShownWidths(in: box)
        takeDown(box)
        let narrower = try await pane(width: 1000)
        try assertShownWidths(in: narrower)
    }

    /// Opened at the default width and then widened, the table has the
    /// widths it had at a2d712ab, the same as a window opened wide.
    func test_widened_from_the_default_window_it_keeps_the_widths_it_had() async throws {
        let box = try await pane(width: PaneFit.defaultWidths[0])
        try assertWideWidths(in: PaneFit.resized(box, to: 1210))
    }

    /// Opened wide and then narrowed to the default width, each row's
    /// buttons are inside the pane and the table doesn't scroll sideways.
    func test_narrowed_to_the_default_window_each_rows_buttons_are_inside_the_pane() async throws {
        try AccessibilityTree.requireServed()
        let box = try await pane(width: 1210)
        let whole = try controlWidths(in: box)
        try assertButtonsInside(PaneFit.resized(box, to: PaneFit.defaultWidths[0]), whole: whole)
    }

    /// Where all five fit at their starting widths, App, Tweaks and Actions
    /// share the rest equally; short of that the room beside the row's
    /// buttons gives first, then Tweaks, then Status, each down to its least.
    func test_the_widths_give_way_in_order() {
        typealias C = BuildsView.Columns
        XCTAssertEqual(BuildsView.columns(tableWidth: 1210), C(tweaks: 233.5, status: 180, actions: 303))
        XCTAssertEqual(BuildsView.columns(tableWidth: 1000), C(tweaks: 163.5, status: 180, actions: 233))
        XCTAssertEqual(BuildsView.columns(tableWidth: 810), .start, "100 + 160 + 100 + 100 + 180 + 170")
        XCTAssertEqual(BuildsView.columns(tableWidth: 790), C(tweaks: 100, status: 180, actions: 150))
        XCTAssertEqual(BuildsView.columns(tableWidth: 680), C(tweaks: 40, status: 162, actions: 118))
        XCTAssertEqual(BuildsView.columns(tableWidth: 640), C(tweaks: 40, status: 122, actions: 118))
        XCTAssertEqual(BuildsView.columns(tableWidth: 500), C(tweaks: 40, status: 70, actions: 118, showsTweaks: false))
    }

    // MARK: The table with the sidebar at its widest

    /// Each table's When, App, Tweaks, Status and Actions, measured
    /// 2026-12-10 before Tweaks could hide: the default window's two panes,
    /// and two wide ones.
    static let shownWidths: [CGFloat: [CGFloat]] = [
        640: [160, 100, 40, 122, 118],
        680: [160, 100, 40, 162, 118],
        1000: [160, 163.5, 163.5, 180, 233],
        1210: [160, 233.5, 233.5, 180, 303],
    ]

    /// Every column shows, Tweaks among them, at exactly the widths it had in
    /// a table as wide as `box` (`shownWidths`).
    private func assertShownWidths(in box: Hosted, file: StaticString = #filePath, line: UInt = #line) throws {
        let width = box.size.width
        let expected = try XCTUnwrap(Self.shownWidths[width], "no widths for \(width) pt", file: file, line: line)
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table", file: file, line: line)
        XCTAssertEqual(table.tableColumns.map(\.title), ["When", "App", "Tweaks", "Status", "Actions"],
                       "Tweaks shows at \(width) pt", file: file, line: line)
        for (column, wanted) in zip(table.tableColumns, expected) {
            XCTAssertEqual(column.width, wanted, accuracy: 0.5, "\(column.title) at \(width) pt", file: file, line: line)
        }
    }

    /// The first row's tweaks, as its Tweaks cell reads and its tooltip says.
    static let firstRowsTweaks = "example-tweak.deb, another-tweak.dylib"

    /// Tweaks' header and the first row's tweaks are in the tree.
    private func assertTweaksShown(in box: Hosted, nodes: [AccessibilityTree.Node],
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        let header = nodes.filter { $0.name == "Tweaks" }
        XCTAssertEqual(header.count, 1, "Tweaks' header at \(box.size.width) pt", file: file, line: line)
        let cell = nodes.filter { $0.role == kAXStaticTextRole && $0.help == Self.firstRowsTweaks }
        XCTAssertEqual(cell.count, 1, "the first row's tweaks at \(box.size.width) pt", file: file, line: line)
    }

    /// Tweaks is gone from the table and from the tree: no header, no row's
    /// tweaks. When, App, Status and Actions stay.
    private func assertTweaksHidden(in box: Hosted, nodes: [AccessibilityTree.Node],
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table", file: file, line: line)
        XCTAssertEqual(table.tableColumns.map(\.title), ["When", "App", "Status", "Actions"],
                       "Tweaks hides at \(box.size.width) pt", file: file, line: line)
        let left = nodes.filter {
            $0.name == "Tweaks" || $0.help == Self.firstRowsTweaks || ($0.value as? String) == Self.firstRowsTweaks
        }
        XCTAssertEqual(left.map { "\($0.role) \($0.name)" }, [], "Tweaks in the tree at \(box.size.width) pt",
                       file: file, line: line)
    }

    /// With the sidebar at its widest, 360 (a 540-point table in the
    /// narrowest window), each row's Reinstall… or Install on Mac… and its ⋯
    /// menu are whole inside the pane and the Actions column at the size
    /// they have in a wide window, the table doesn't scroll sideways, and
    /// App keeps its 100 points: with Tweaks, the rows were 578 points wide
    /// in 540 and the Mac row's menu sat at x 533.5 to 554.5. Tweaks hides,
    /// from the table and the tree, and nothing else does: When 160, Status
    /// 70 and Actions 118, and App takes the rest, the name cut with its
    /// tooltip.
    func test_with_the_sidebar_at_its_widest_each_rows_buttons_are_inside_the_pane() async throws {
        try AccessibilityTree.requireServed()
        let wide = try await pane(width: 1210)
        let whole = try controlWidths(in: wide)
        XCTAssertEqual(Set(whole.keys), Set(Self.controls), "premise: each read in a wide window")
        takeDown(wide)
        let box = try await pane(width: PaneFit.widestSidebarWidth)
        try assertButtonsInside(box, whole: whole)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        try assertTweaksHidden(in: box, nodes: nodes)
        try PaneFit.assertCut(Self.longName, font: .systemFont(ofSize: 13, weight: .medium), in: nodes, of: box)
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table")
        // App takes the rest: 540 - 83 (the table's spacing) - 160 - 70 - 118.
        for (column, wanted) in zip(table.tableColumns, [160, 109, 70, 118] as [CGFloat]) {
            XCTAssertEqual(column.width, wanted, accuracy: 0.5, column.title)
        }
    }

    /// In the narrowest panes (540 and 640 points), what's cut is whole in
    /// its tooltip: each column header has its title as its tooltip, Tweaks'
    /// "Twe…" at 640 among them, and each Status its whole text, Built
    /// included. Every row's ⋯ menu sits in one column, whichever button the
    /// row has, Reinstall… or Install on Mac…, or none.
    func test_in_narrow_panes_headers_and_statuses_are_whole_in_tooltips_and_the_menus_line_up() async throws {
        try AccessibilityTree.requireServed()
        for width in [PaneFit.widestSidebarWidth, PaneFit.defaultWidths[0]] {
            let box = try await pane(width: width)
            let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table at \(width) pt")
            // The header tooltips are set once the table has laid out: up to
            // 5 s for them, on a loaded machine.
            await eventually({ table.tableColumns.allSatisfy { $0.headerToolTip != nil } }, timeout: 5,
                             "the header tooltips at \(width) pt")
            settle(box, seconds: 0.1)
            let tips = table.tableColumns.map { "\($0.title): \($0.headerToolTip ?? "no tooltip")" }
            XCTAssertEqual(tips, table.tableColumns.map { "\($0.title): \($0.title)" },
                           "each header's tooltip at \(width) pt")
            let nodes = try AccessibilityTree.nodes(in: box.window)
            for status in [BuildsView.builtStatus, BuildNextStep.historyStatus, Self.failure] {
                let cells = nodes.filter { $0.role == kAXStaticTextRole && ($0.value as? String) == status }
                XCTAssertFalse(cells.isEmpty, "no \(status) at \(width) pt")
                for cell in cells {
                    XCTAssertEqual(cell.help, status, "\(status)'s tooltip at \(width) pt")
                }
            }
            let menus = nodes.filter { [kAXButtonRole, kAXMenuButtonRole].contains($0.role) && $0.name == "Build actions" }
                .compactMap(AccessibilityTree.frame(of:))
            XCTAssertEqual(menus.count, Self.rows.count, "each row's menu at \(width) pt")
            let xs = menus.map(\.minX)
            XCTAssertLessThanOrEqual((xs.max() ?? 0) - (xs.min() ?? 0), 0.5,
                                     "the menus aren't in one column at \(width) pt: x \(xs)")
            takeDown(box)
        }
    }

    /// On one live pane, narrowed from the default window's 640 to the
    /// widest sidebar's 540 and widened back: Tweaks hides and comes back,
    /// the widths at 640 are a fresh 640's, and each row's buttons are
    /// inside the pane at each step. A pane opened at 1210 and narrowed to
    /// 540 hides Tweaks too.
    func test_resized_to_the_widest_sidebar_and_back_tweaks_hides_and_comes_back() async throws {
        try AccessibilityTree.requireServed()
        let wide = try await pane(width: 1210)
        let whole = try controlWidths(in: wide)
        XCTAssertEqual(Set(whole.keys), Set(Self.controls), "premise: each read in a wide window")
        let fromWide = PaneFit.resized(wide, to: PaneFit.widestSidebarWidth)
        try assertButtonsInside(fromWide, whole: whole)
        let fromWideNodes = try AccessibilityTree.nodes(in: fromWide.window)
        try assertTweaksHidden(in: fromWide, nodes: fromWideNodes)
        takeDown(fromWide)

        let fresh = try await pane(width: PaneFit.defaultWidths[0])
        try assertButtonsInside(fresh, whole: whole)
        try assertShownWidths(in: fresh)
        let narrowed = PaneFit.resized(fresh, to: PaneFit.widestSidebarWidth)
        try assertButtonsInside(narrowed, whole: whole)
        let narrowNodes = try AccessibilityTree.nodes(in: narrowed.window)
        try assertTweaksHidden(in: narrowed, nodes: narrowNodes)
        let back = PaneFit.resized(narrowed, to: PaneFit.defaultWidths[0])
        try assertButtonsInside(back, whole: whole)
        let backNodes = try AccessibilityTree.nodes(in: back.window)
        try assertTweaksShown(in: back, nodes: backNodes)
        try assertShownWidths(in: back)
    }

    /// Tweaks shows in a 588-point table, where When, App 100, and Tweaks,
    /// Status and Actions at their least fill it, and hides a point
    /// narrower, where nothing else changes.
    func test_tweaks_hides_below_588() {
        typealias C = BuildsView.Columns
        XCTAssertEqual(BuildsView.tweaksHidesBelow, 588)
        XCTAssertEqual(BuildsView.columns(tableWidth: 588), .narrowest)
        XCTAssertTrue(BuildsView.columns(tableWidth: 588).showsTweaks)
        let hidden = C(tweaks: 40, status: 70, actions: 118, showsTweaks: false)
        XCTAssertEqual(BuildsView.columns(tableWidth: 587), hidden)
        XCTAssertEqual(BuildsView.columns(tableWidth: PaneFit.widestSidebarWidth), hidden)
        for width: CGFloat in [640, 680, 810, 1000, 1210] {
            XCTAssertTrue(BuildsView.columns(tableWidth: width).showsTweaks, "\(width)")
        }
    }

    // MARK: What the table keeps when Tweaks hides

    /// Two builds with a log: View log… is in their context menu, and their
    /// primary action.
    static let loggedRows = [
        record(id: 2, logPath: "/cache/logs/2.jsonl"),
        record(id: 1, target: "mac", logPath: "/cache/logs/1.jsonl"),
    ]

    /// A build selected at 640 is still selected in the table without Tweaks
    /// at 540, and again at 640: the selection is the view's, and each table
    /// shows it.
    func test_a_selected_build_stays_selected_when_tweaks_hides_and_comes_back() async throws {
        let box = try await pane(width: PaneFit.defaultWidths[0], rows: Self.loggedRows)
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table")
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        settle(box)
        let narrowed = PaneFit.resized(box, to: PaneFit.widestSidebarWidth)
        let without = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: narrowed), "no Builds table at 540")
        XCTAssertFalse(without === table, "premise: Tweaks hid, and the table is another")
        XCTAssertEqual(Array(without.selectedRowIndexes), [1], "the Mac build still selected at 540")
        let back = PaneFit.resized(narrowed, to: PaneFit.defaultWidths[0])
        let with = try XCTUnwrap(PaneFit.table(withColumn: "Tweaks", in: back), "no Builds table with Tweaks at 640")
        XCTAssertEqual(Array(with.selectedRowIndexes), [1], "the Mac build still selected at 640")
    }

    /// The context menu `table` gives a right-click on `row`, filled as it
    /// would be on opening, and its items' titles. Nothing opens: no menu
    /// tracking, no item performed.
    private func contextMenuTitles(of table: NSTableView, row: Int) throws -> [String] {
        let window = try XCTUnwrap(table.window, "the table has no window")
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.minX + 20, y: rect.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ), "no right-click")
        let menu = try XCTUnwrap(table.menu(for: event), "no context menu for row \(row)")
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items.map(\.title).filter { !$0.isEmpty }
    }

    /// Both tables, with Tweaks at 640 and without it at 540, keep the rows'
    /// context menu (View log… and the row's install item) and their primary
    /// action: Return on a selected build with a log opens its log.
    func test_both_tables_keep_the_context_menu_and_the_primary_action() async throws {
        try AccessibilityTree.requireServed()
        for width in [PaneFit.defaultWidths[0], PaneFit.widestSidebarWidth] {
            let box = try await pane(width: width, rows: Self.loggedRows)
            let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table")
            let titles = try contextMenuTitles(of: table, row: 0)
            XCTAssertEqual(titles, ["View log…", BuildsView.reinstallTitle], "row 0's context menu at \(width) pt")
            let macTitles = try contextMenuTitles(of: table, row: 1)
            XCTAssertEqual(macTitles, ["View log…", BuildsView.installOnMacTitle], "row 1's context menu at \(width) pt")

            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            box.window.makeFirstResponder(table)
            settle(box)
            let returnKey = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: box.window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ))
            box.window.sendEvent(returnKey)
            await eventually({ box.window.attachedSheet != nil }, timeout: 5, "the log at \(width) pt")
            let sheet = try XCTUnwrap(box.window.attachedSheet, "no log sheet at \(width) pt")
            // A sheet is its window's child in the tree, not a window of its own.
            let texts = try AccessibilityTree.texts(in: box.window)
            XCTAssertTrue(texts.contains(BuildLogView.title(Self.longName)), "the build's log at \(width) pt: \(texts)")
            box.window.endSheet(sheet)
            takeDown(box)
        }
    }

    // MARK: How many tweaks, in a narrow Tweaks column

    /// One tweak, three, none, and one whose name fits whole in 40 points.
    static let oneTweak = "example-tweak.deb"
    static let threeTweaks = ["example-tweak.deb", "another-tweak.dylib", "third-tweak.deb"]
    static let shortName = "a.deb"
    static let tweakRows = [
        record(id: 4, tweaks: #"["\#(oneTweak)"]"#),
        record(id: 3, tweaks: "[" + threeTweaks.map { "\"\($0)\"" }.joined(separator: ",") + "]"),
        record(id: 2, tweaks: "[]"),
        record(id: 1, tweaks: #"["\#(shortName)"]"#),
    ]

    /// The Tweaks column's left and right edges on screen, from its first
    /// cell, which is the column's width.
    private func tweaksColumn(in box: Hosted) throws -> ClosedRange<CGFloat> {
        let table = try XCTUnwrap(PaneFit.table(withColumn: "Actions", in: box), "no Builds table")
        let index = try XCTUnwrap(table.tableColumns.firstIndex { $0.title == "Tweaks" }, "no Tweaks column")
        let cell = try XCTUnwrap(table.view(atColumn: index, row: 0, makeIfNecessary: false), "no Tweaks cell")
        let window = try XCTUnwrap(cell.window)
        let frame = window.convertToScreen(cell.convert(cell.bounds, to: nil))
        XCTAssertEqual(frame.width, table.tableColumns[index].width, accuracy: 0.5, "premise: the cell is the column's width")
        return frame.minX...frame.maxX
    }

    /// The one static text in the Tweaks column with the tooltip `help` (or,
    /// for a row with no tweaks, which has none, reading "—"), and its frame.
    private func tweaksText(_ help: String, in nodes: [AccessibilityTree.Node], column: ClosedRange<CGFloat>,
                            file: StaticString = #filePath, line: UInt = #line) throws -> (AccessibilityTree.Node, CGRect) {
        var found: [(AccessibilityTree.Node, CGRect)] = []
        for node in nodes where node.role == kAXStaticTextRole {
            let matches = help.isEmpty ? (node.value as? String) == "—" : node.help == help
            if matches, let frame = AccessibilityTree.frame(of: node), column.contains(frame.midX) {
                found.append((node, frame))
            }
        }
        XCTAssertEqual(found.count, 1, "one Tweaks cell for \"\(help)\"", file: file, line: line)
        return try XCTUnwrap(found.first, "no Tweaks cell for \"\(help)\"", file: file, line: line)
    }

    /// In the default window Tweaks is 40 points, narrower than one short
    /// tweak name: a name there is cut to a letter or two. A one-tweak row
    /// shows "1" and a three-tweak row "3", each centered, with every tweak
    /// in its tooltip and as what VoiceOver reads before the number; a row
    /// with none shows "—", centered; a name that fits whole stays, at its
    /// left edge. In a wide window each row shows its names, at the
    /// column's left edge, as before.
    func test_a_narrow_tweaks_column_shows_how_many() async throws {
        try AccessibilityTree.requireServed()
        let three = Self.threeTweaks.joined(separator: ", ")
        let digit = BuildsView.monoSmallWidth("1").rounded(.up)
        for width in PaneFit.defaultWidths {
            let box = try await pane(width: width, rows: Self.tweakRows)
            let column = try tweaksColumn(in: box)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            for (help, count) in [(Self.oneTweak, "1"), (three, "3")] {
                let (node, frame) = try tweaksText(help, in: nodes, column: column)
                XCTAssertEqual(node.value as? String, count, "shows \(count), at \(width) pt")
                XCTAssertEqual(node.description, help, "VoiceOver reads the tweaks, then \(count), at \(width) pt")
                XCTAssertEqual(frame.width, digit, accuracy: 0.5, "\(count) is one digit wide, at \(width) pt: \(frame)")
                XCTAssertEqual(frame.midX, (column.lowerBound + column.upperBound) / 2, accuracy: 1,
                               "\(count) centered in Tweaks (\(column)), at \(width) pt: \(frame)")
            }
            let (none, noneFrame) = try tweaksText("", in: nodes, column: column)
            XCTAssertEqual(none.value as? String, "—", "no tweaks, at \(width) pt")
            XCTAssertEqual(noneFrame.midX, (column.lowerBound + column.upperBound) / 2, accuracy: 1,
                           "— centered in Tweaks (\(column)), at \(width) pt: \(noneFrame)")
            let (short, shortFrame) = try tweaksText(Self.shortName, in: nodes, column: column)
            XCTAssertEqual(short.value as? String, Self.shortName, "a name that fits whole stays, at \(width) pt")
            XCTAssertEqual(shortFrame.width, BuildsView.monoSmallWidth(Self.shortName).rounded(.up), accuracy: 0.5,
                           "\(Self.shortName) whole, at \(width) pt")
            XCTAssertEqual(shortFrame.minX, column.lowerBound, accuracy: 0.5, "\(Self.shortName) at the left edge")
            takeDown(box)
        }

        let wide = try await pane(width: 1210, rows: Self.tweakRows)
        let column = try tweaksColumn(in: wide)
        let nodes = try AccessibilityTree.nodes(in: wide.window)
        for (help, shown) in [(Self.oneTweak, Self.oneTweak), (three, "example-tweak.deb, another-tweak.dylib +1"),
                              ("", "—"), (Self.shortName, Self.shortName)] {
            let (node, frame) = try tweaksText(help, in: nodes, column: column)
            XCTAssertEqual(node.value as? String, shown, "the names at 1210 pt")
            XCTAssertEqual(frame.minX, column.lowerBound, accuracy: 0.5, "\(shown) at Tweaks' left edge, at 1210 pt")
        }
    }

    /// One short tweak name, "example.deb", needs 75 points at the column's
    /// font. A column that wide shows a row's names; a point narrower, how
    /// many, unless they fit whole. The default window's 40 points shows how
    /// many; a 1000-point window's 82 (beside the usual sidebar) and wider
    /// show the names.
    func test_the_tweaks_column_shows_how_many_below_one_short_name() {
        let short = BuildsView.monoSmallWidth("example.deb")
        XCTAssertEqual(BuildsView.tweaksNamesWidth, 75)
        XCTAssertGreaterThan(short, BuildsView.tweaksNamesWidth - 1, "example.deb, measured")
        XCTAssertLessThanOrEqual(short, BuildsView.tweaksNamesWidth, "example.deb, measured")

        let one = [Self.oneTweak]
        XCTAssertEqual(BuildsView.tweaksCell(one, columnWidth: 75), .names(Self.oneTweak))
        XCTAssertEqual(BuildsView.tweaksCell(one, columnWidth: 74), .count("1"))
        XCTAssertEqual(BuildsView.tweaksCell(Self.threeTweaks, columnWidth: 75),
                       .names("example-tweak.deb, another-tweak.dylib +1"))
        XCTAssertEqual(BuildsView.tweaksCell(Self.threeTweaks, columnWidth: 74), .count("3"))
        XCTAssertEqual(BuildsView.tweaksCell([], columnWidth: 75), .names("—"))
        XCTAssertEqual(BuildsView.tweaksCell([], columnWidth: 74), .count("—"))
        // Five characters fit whole in 40 points; six (40.8 points) don't.
        XCTAssertEqual(BuildsView.tweaksCell([Self.shortName], columnWidth: 40), .names(Self.shortName))
        XCTAssertEqual(BuildsView.tweaksCell(["ab.deb"], columnWidth: 40), .count("1"))

        XCTAssertLessThan(BuildsView.columns(tableWidth: 640).tweaks, BuildsView.tweaksNamesWidth)
        XCTAssertLessThan(BuildsView.columns(tableWidth: 680).tweaks, BuildsView.tweaksNamesWidth)
        for width: CGFloat in [740, 1000, 1210] {
            XCTAssertGreaterThanOrEqual(BuildsView.columns(tableWidth: width).tweaks, BuildsView.tweaksNamesWidth,
                                        "\(width)")
        }
    }
}
