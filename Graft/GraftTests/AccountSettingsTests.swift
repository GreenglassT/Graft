import ApplicationServices
import SwiftUI
import XCTest
@testable import Graft

/// Settings › Account: the account, and the way to the other one, in the app.
@MainActor
final class AccountSettingsTests: XCTestCase {
    private func buttons(account: AccountMode, setup: AccountSetupStore?) throws -> [String] {
        try AccessibilityTree.requireServed()
        let pane = SettingsView(
            store: SettingsStore(runner: accountTestShell),
            devicesStore: DevicesStore(runner: accountTestShell),
            appStore: AppStoreStore(runner: accountTestShell, shell: NoAdminShell()),
            account: account, accountSetup: setup
        )
        let box = hosted(pane, size: NSSize(width: 900, height: 1400))
        settle(box)
        return try AccessibilityTree.nodes(in: box.window)
            .filter { $0.role == kAXButtonRole }.map(\.name)
    }

    func test_a_free_account_offers_to_add_a_paid_one() throws {
        let names = try buttons(account: .free, setup: AccountSetupStore(runner: accountTestShell))
        XCTAssertTrue(names.contains(AccountMode.free.changeLabel), "\(names)")
        XCTAssertFalse(names.contains(AccountMode.paid.changeLabel), "\(names)")
    }

    func test_a_paid_account_offers_to_switch_to_a_free_apple_id() throws {
        let names = try buttons(account: .paid, setup: AccountSetupStore(runner: accountTestShell))
        XCTAssertTrue(names.contains(AccountMode.paid.changeLabel), "\(names)")
        XCTAssertFalse(names.contains(AccountMode.free.changeLabel), "\(names)")
    }

    /// The yearly renewal: a paid account replaces its certificate and profile
    /// here, and a free one has nothing to replace.
    func test_only_a_paid_account_offers_to_replace_its_certificate() throws {
        let paid = try buttons(account: .paid, setup: AccountSetupStore(runner: accountTestShell))
        XCTAssertTrue(paid.contains(AccountMode.replaceLabel), "\(paid)")
        let free = try buttons(account: .free, setup: AccountSetupStore(runner: accountTestShell))
        XCTAssertFalse(free.contains(AccountMode.replaceLabel), "\(free)")
    }

    func test_without_the_flows_there_is_no_button() throws {
        let names = try buttons(account: .free, setup: nil)
        XCTAssertFalse(names.contains(AccountMode.free.changeLabel), "\(names)")
    }

    func test_the_labels_are_the_two_flows() {
        XCTAssertEqual(AccountMode.free.changeLabel, "Add a paid account…")
        XCTAssertEqual(AccountMode.paid.changeLabel, "Switch to a free Apple ID…")
    }

    /// The account copy says nothing of "graft --init in Terminal".
    func test_nothing_about_the_account_sends_the_user_to_terminal() {
        for text in [AccountMode.free.detail ?? "", PaidOnly.settings, AccountMode.switchToFreeMessage] {
            XCTAssertFalse(text.contains("Terminal"), text)
            XCTAssertFalse(text.contains("graft --init"), text)
        }
    }

    /// After a switch: the list (which carries the account every pane gates
    /// on), the settings (the signing fields) and the checks are all re-read.
    func test_an_account_change_rereads_the_list_the_settings_and_the_checks() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("graft-account-change-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("graft")
        try """
        #!/bin/sh
        case " $* " in
          *" --list "*) printf '%s\\n' '{"type":"account","account":"paid"}' ;;
          *" --settings "*) printf '%s\\n' '{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/x/AppleDevelopment.p12","signing_profile":"/x/wildcard.mobileprovision","signing_team_id":"ABCDE12345"}' ;;
          *" --check "*) printf '%s\\n' '{"type":"preflight-end","ok_count":4,"fail_count":0,"account":"paid"}' ;;
        esac
        exit 0
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let runner = CLIRunner(executable: script)
        let config = ConfigStore(runner: runner, notify: { _ in })
        let settings = SettingsStore(runner: runner)

        await ContentView.afterAccountChange(config: config, settings: settings)

        XCTAssertEqual(config.account, .paid)
        XCTAssertEqual(settings.settings?.signingTeamId, "ABCDE12345")
        XCTAssertTrue(settings.hasChecked)
        XCTAssertEqual(settings.account, .paid)
    }

    // MARK: - One app's switch reruns Settings' checks

    /// The config the checks read: each app's delivery, pin and signing, and
    /// which apps there are. Not the tweaks, hold or name shown.
    func test_the_checks_rerun_for_each_config_field_they_read() {
        let was = [UpdatePlanFixture.appRecord("example")]
        let fields: [String: Any] = [
            "delivery": "sideload", "lc_bundle_id": "com.example.livecontainer", "auto_profile": true,
            "profile_override": "profiles/example.mobileprovision", "platform": "tvos",
            "bundle_id": "com.example.other", "needs_developer_mode": true,
        ]
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            let now = [UpdatePlanFixture.appRecord("example", with: [key: value])]
            XCTAssertTrue(ContentView.checksReadAppChange(from: was, to: now), "\(key) changed")
        }
        XCTAssertTrue(ContentView.checksReadAppChange(from: was, to: was + [UpdatePlanFixture.appRecord("sample")]))
        XCTAssertTrue(ContentView.checksReadAppChange(from: was, to: []))
    }

    func test_the_checks_do_not_rerun_for_config_they_do_not_read() {
        let was = [UpdatePlanFixture.appRecord("example")]
        let fields: [String: Any] = [
            "tweaks": ["example.deb"], "preferred_version": "1.2.0", "display_name": "Example+",
            "store_country": "gb", "compression_level": 9,
        ]
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            let now = [UpdatePlanFixture.appRecord("example", with: [key: value])]
            XCTAssertFalse(ContentView.checksReadAppChange(from: was, to: now), "\(key) changed")
        }
        XCTAssertFalse(ContentView.checksReadAppChange(from: was, to: was))
    }

    /// Switching one app to Sideload from its page, Edit App or Terminal
    /// changes the list the next read returns; the checks then run once.
    func test_one_apps_delivery_switch_reruns_the_checks() async throws {
        let cli = try ScriptCLI(#"""
        dir=$(dirname "$0")
        case " $* " in
          *" --list "*) cat "$dir/list.txt" ;;
          *" --check "*) printf '%s\n' '{"type":"preflight-end","ok_count":1,"fail_count":0,"account":"paid"}' ;;
        esac
        exit 0
        """#, test: self)
        let dir = cli.log.deletingLastPathComponent()
        let list = dir.appending(path: "list.txt")
        try UpdatePlanFixture.appLine("example", delivery: "livecontainer").write(to: list, atomically: true, encoding: .utf8)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let settings = SettingsStore(runner: cli.runner)
        try await config.reload()
        let before = config.apps
        try UpdatePlanFixture.appLine("example", delivery: "sideload").write(to: list, atomically: true, encoding: .utf8)
        try await config.reload()
        XCTAssertEqual(before.map(\.delivery), [.livecontainer])
        XCTAssertEqual(config.apps.map(\.delivery), [.sideload])

        await ContentView.rerunChecksAfterAppChange(settings: settings, from: before, to: config.apps)

        XCTAssertEqual(cli.argv().filter { $0.contains("--check") }.count, 1)
        XCTAssertTrue(settings.hasChecked)

        await ContentView.rerunChecksAfterAppChange(settings: settings, from: config.apps, to: config.apps)
        XCTAssertEqual(cli.argv().filter { $0.contains("--check") }.count, 1, "a read that changed nothing runs none")
    }

    /// A release with no hold before it leaves the count at zero, so a later
    /// config write still reruns the checks instead of waiting for a release.
    func test_an_unpaired_release_leaves_later_config_writes_running_the_checks() async throws {
        let cli = try ScriptCLI(#"""
        case " $* " in
          *" --check "*) printf '%s\n' '{"type":"preflight-end","ok_count":1,"fail_count":0,"account":"paid"}' ;;
        esac
        exit 0
        """#, test: self)
        let settings = SettingsStore(runner: cli.runner)
        settings.holdSettle = .milliseconds(1)

        await settings.releaseConfigWrites()
        await settings.configWriteLanded()

        XCTAssertEqual(cli.argv().filter { $0.contains("--check") }.count, 1)
    }

    // MARK: - While a setup writes, nothing offers to stop it (APP-1)

    private static let paidReview = #"{"type":"init-result","account":"paid","config":"/tmp/x/config.yaml","change":"replaced","dry_run":true,"summary":"Everything checks out.","team_id":"ABCDE12345","profile_name":"Test Wildcard","certificate":"Apple Development: Test Person (XYZ9876543)","device_count":1,"devices":["0000XXXX-XXXXXXXXXXXXXX01"],"expires":"2027-06-01T12:00:00Z","pinned":[],"sideloads":[],"steps":[],"warnings":["GRAFT_P12_PASS is set in your shell and overrides the Keychain."]}"#

    /// A graft that answers the review at once and takes `delay` seconds over
    /// the real run.
    private func graft(realDelay: Double, real: String = paidReview, review: String = paidReview) throws -> CLIRunner {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("graft-account-view-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("graft")
        try """
        #!/bin/sh
        IFS= read -r line
        case " $* " in
          *" --dry-run "*) printf '%s\\n' '\(review)'; exit 0 ;;
        esac
        sleep \(realDelay)
        printf '%s\\n' '\(real.replacingOccurrences(of: "\"dry_run\":true", with: "\"dry_run\":false"))'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return CLIRunner(executable: script)
    }

    private func reviewed(_ runner: CLIRunner) async -> AccountSetupStore {
        let store = AccountSetupStore(runner: runner)
        store.startReplace()
        store.form.p12Path = "/tmp/x/Certificates.p12"
        store.form.password = "correct horse battery"
        store.form.profilePath = "/tmp/x/Test.mobileprovision"
        await store.review()
        return store
    }

    private func sheetButtons(_ store: AccountSetupStore) throws -> [AccessibilityTree.Node] {
        let box = hosted(
            AccountSetupView(store: store, onFinished: {}, onCancel: {})
                .padding(Metrics.paneGutter).frame(width: 560),
            size: NSSize(width: 600, height: 700)
        )
        settle(box)
        return try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXButtonRole }
    }

    func test_while_a_replace_writes_cancel_is_a_disabled_setting_up_and_back_is_disabled() async throws {
        try AccessibilityTree.requireServed()
        let store = await reviewed(try graft(realDelay: 3))
        guard case .paidReview = store.step else { return XCTFail("\(store.step)") }

        let confirming = Task { await store.confirm() }
        let deadline = Date().addingTimeInterval(5)
        while !store.isWriting, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        let buttons = try sheetButtons(store)
        await confirming.value

        let byName = Dictionary(buttons.map { ($0.name, $0.enabled) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byName[AccountSetupView.settingUpLabel], false, "\(byName)")
        XCTAssertNil(byName["Cancel"], "\(byName)")
        XCTAssertEqual(byName["Back"], false, "\(byName)")
        XCTAssertEqual(byName[AccountSetupView.setUpLabel], false, "\(byName)")
    }

    func test_on_the_review_cancel_and_back_are_there_before_set_up_is_pressed() async throws {
        try AccessibilityTree.requireServed()
        let store = await reviewed(try graft(realDelay: 0))
        let byName = Dictionary(try sheetButtons(store).map { ($0.name, $0.enabled) },
                                uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byName["Cancel"], true, "\(byName)")
        XCTAssertEqual(byName["Back"], true, "\(byName)")
        XCTAssertNil(byName[AccountSetupView.settingUpLabel], "\(byName)")
    }

    func test_the_review_and_the_done_screen_show_the_clis_warnings() async throws {
        try AccessibilityTree.requireServed()
        let store = await reviewed(try graft(realDelay: 0))
        for _ in 0..<2 {
            let box = hosted(AccountSetupView(store: store, onFinished: {}, onCancel: {}),
                             size: NSSize(width: 600, height: 700))
            settle(box)
            let shown = try AccessibilityTree.texts(in: box.window)
            XCTAssertTrue(shown.contains("GRAFT_P12_PASS is set in your shell and overrides the Keychain."),
                          "\(store.step): \(shown)")
            await store.confirm()
        }
    }

    /// The review says whether each device connected now is in the profile
    /// (2.4), by name when Graft knows it, and how to make one that lists a
    /// device it doesn't.
    func test_the_review_says_whether_each_connected_device_is_in_the_profile() async throws {
        try AccessibilityTree.requireServed()
        let review = Self.paidReview.replacingOccurrences(
            of: #""warnings":["#,
            with: #""connected":[{"udid":"0000XXXX-XXXXXXXXXXXXXX01","name":null,"in_profile":true},"#
                + #"{"udid":"0000XXXX-XXXXXXXXXXXXXX02","name":"Example iPad","in_profile":false}],"warnings":["#
        )
        let store = await reviewed(try graft(realDelay: 0, review: review))
        guard case let .paidReview(result) = store.step else { return XCTFail("premise: on the review, \(store.step)") }
        XCTAssertEqual(AccountSetupView.connectedLines(result), [
            .init(text: "The device connected to this Mac is in this provisioning profile.", inProfile: true,
                  udid: "0000XXXX-XXXXXXXXXXXXXX01"),
            .init(text: "Example iPad isn't in this provisioning profile. Register the device at developer.apple.com › "
                + "Devices, create a profile, then click Back and choose it.", inProfile: false,
                  udid: "0000XXXX-XXXXXXXXXXXXXX02"),
        ])
        let box = hosted(AccountSetupView(store: store, onFinished: {}, onCancel: {}),
                         size: NSSize(width: 600, height: 760))
        settle(box)
        let shown = try AccessibilityTree.texts(in: box.window)
        for line in AccountSetupView.connectedLines(result) {
            XCTAssertTrue(shown.contains(line.text), "\(line.text) not in \(shown)")
        }
    }

    /// A CLI too old to say, or one that couldn't ask: no line at all.
    func test_a_review_without_connected_devices_says_nothing_of_them() async throws {
        let store = await reviewed(try graft(realDelay: 0))
        guard case let .paidReview(result) = store.step else { return XCTFail("premise: on the review, \(store.step)") }
        XCTAssertEqual(AccountSetupView.connectedLines(result), [])
    }

    // MARK: - Registering a device the profile doesn't list

    /// A paid review whose connected devices are `devices`, JSON objects.
    private static func reviewConnecting(_ devices: String) -> String {
        paidReview.replacingOccurrences(of: #""warnings":["#, with: #""connected":[\#(devices)],"warnings":["#)
    }

    /// iPad mini, which the profile doesn't list, then iPhone 15 Pro, which
    /// it does.
    private static let missingThenListed = #"{"udid":"0000XXXX-XXXXXXXXXXXXXX02","name":"iPad mini","in_profile":false},"#
        + #"{"udid":"0000XXXX-XXXXXXXXXXXXXX01","name":"iPhone 15 Pro","in_profile":true}"#

    /// The first run's paid review, as a person reaches it: Get started,
    /// Paid, the two files, Continue.
    private func firstRunReview(_ review: String) async throws -> AccountSetupStore {
        let store = AccountSetupStore(runner: try graft(realDelay: 0, review: review))
        store.begin()
        store.choosePaid()
        store.form.p12Path = "/tmp/x/Certificates.p12"
        store.form.password = "correct horse battery"
        store.form.profilePath = "/tmp/x/Test.mobileprovision"
        await store.review()
        return store
    }

    /// A pasteboard of the test's own: never the general one.
    private func ownPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("GraftTests.register.\(UUID().uuidString)"))
        addTeardownBlock { pasteboard.releaseGlobally() }
        return pasteboard
    }

    /// What the review's Open developer.apple.com was handed.
    private final class Opened { var urls: [URL] = [] }

    /// The first-run screen as `ContentView` puts it up, on the account
    /// step, with the test's pasteboard and opener.
    private func firstRunScreen(_ store: AccountSetupStore, pasteboard: NSPasteboard, opened: Opened,
                                size: NSSize) -> Hosted {
        hosted(
            SetupView(need: .config(path: nil), isChecking: false, onCheckAgain: {}, accountSetup: store,
                      isRelease: true, pasteboard: pasteboard, openPortal: { opened.urls.append($0) }),
            size: size
        )
    }

    /// A paid review: under the line of the device the profile doesn't
    /// list, and only there, Add Apple TV's Copy UDID and Open
    /// developer.apple.com. Copy UDID puts that device's UDID, alone, on
    /// the pasteboard the screen was given; Open developer.apple.com hands
    /// the devices page to the opener it was given. Neither moves the
    /// setup on.
    func test_a_device_the_profile_doesnt_list_has_copy_udid_and_open_developer_apple_com_under_its_line()
        async throws {
        try AccessibilityTree.requireServed()
        let store = try await firstRunReview(Self.reviewConnecting(Self.missingThenListed))
        guard case let .paidReview(result) = store.step else { return XCTFail("premise: on the review, \(store.step)") }
        let lines = AccountSetupView.connectedLines(result)
        XCTAssertEqual(lines.map(\.inProfile), [false, true], "premise: the unlisted device's line first")
        let pasteboard = ownPasteboard()
        pasteboard.clearContents()
        pasteboard.setString("example", forType: .string)
        let opened = Opened()
        let box = firstRunScreen(store, pasteboard: pasteboard, opened: opened, size: NSSize(width: 800, height: 900))
        settle(box)

        let nodes = try AccessibilityTree.nodes(in: box.window)
        let copies = nodes.filter { $0.role == kAXButtonRole && $0.name == AddAppleTVSheet.copyUDIDLabel }
        let portals = nodes.filter { $0.role == kAXButtonRole && $0.name == AddAppleTVSheet.openPortalLabel }
        XCTAssertEqual(copies.count, 1, "one Copy UDID, for the one device the profile doesn't list")
        XCTAssertEqual(portals.count, 1, "one Open developer.apple.com")
        let missing = nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == lines[0].text }
        let listed = nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == lines[1].text }
        let missingFrame = try XCTUnwrap(missing.flatMap(AccessibilityTree.frame(of:)), "the unlisted device's line")
        let listedFrame = try XCTUnwrap(listed.flatMap(AccessibilityTree.frame(of:)), "the listed device's line")
        for button in copies + portals {
            let frame = try XCTUnwrap(AccessibilityTree.frame(of: button), button.name)
            XCTAssertGreaterThanOrEqual(frame.minY, missingFrame.maxY - 0.5,
                                        "\(button.name) under the unlisted device's line: \(missingFrame), \(frame)")
            XCTAssertLessThanOrEqual(frame.maxY, listedFrame.minY + 0.5,
                                     "\(button.name) above the listed device's line, so not under it: "
                                     + "\(listedFrame), \(frame)")
        }

        try clickButton(named: AddAppleTVSheet.copyUDIDLabel, in: box.window)
        XCTAssertEqual(pasteboard.string(forType: .string), "0000XXXX-XXXXXXXXXXXXXX02", "that device's UDID")
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1, "the UDID alone")
        XCTAssertEqual(opened.urls, [], "Copy UDID opens nothing")

        try clickButton(named: AddAppleTVSheet.openPortalLabel, in: box.window)
        XCTAssertEqual(opened.urls, [DeveloperPortal.url], "the devices page, once")
        XCTAssertEqual(store.step, .paidReview(result), "neither button moves the setup on")
    }

    /// The two buttons start where the words of the line above them start,
    /// past its mark, however wide the mark is drawn.
    func test_the_register_buttons_line_up_with_the_words_of_their_line() async throws {
        try AccessibilityTree.requireServed()
        let store = try await firstRunReview(Self.reviewConnecting(Self.missingThenListed))
        guard case let .paidReview(result) = store.step else { return XCTFail("premise: on the review, \(store.step)") }
        let line = try XCTUnwrap(AccountSetupView.connectedLines(result).first { !$0.inProfile },
                                 "premise: a line for the device the profile doesn't list")
        let box = firstRunScreen(store, pasteboard: ownPasteboard(), opened: Opened(),
                                 size: NSSize(width: 800, height: 900))
        settle(box)

        let nodes = try AccessibilityTree.nodes(in: box.window)
        let words = nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == line.text }
        let copy = nodes.first { $0.role == kAXButtonRole && $0.name == AddAppleTVSheet.copyUDIDLabel }
        let text = try XCTUnwrap(words.flatMap(AccessibilityTree.frame(of:)), "the line's words")
        let buttons = try XCTUnwrap(copy.flatMap(AccessibilityTree.frame(of:)), "Copy UDID, the first button")
        XCTAssertEqual(buttons.minX, text.minX, accuracy: 0.5,
                       "the buttons' leading edge against the line's words: \(buttons), \(text)")
    }

    /// Return, as a key press in `window`: its key equivalent first, as
    /// AppKit sends it.
    private func pressReturn(in window: NSWindow) throws {
        func key(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ))
        }
        let down = try key(.keyDown)
        if window.performKeyEquivalent(with: down) { return }
        window.sendEvent(down)
        window.sendEvent(try key(.keyUp))
    }

    /// The colored share of a default button's frame, drawn alone as the
    /// front window's: what a filled button draws in this run, or about 0
    /// when this run draws none.
    private func defaultButtonFill(_ title: String) throws -> Double {
        let probe = hosted(Button(title) {}.defaultButton().padding(8)
            .environment(\.controlActiveState, .key), width: 220)
        settle(probe, seconds: 0.2)
        defer { takeDown(probe) }
        let nodes = try AccessibilityTree.nodes(in: probe.window)
        let node = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == title }, "the probe")
        return try AppPageLayoutBTests.coloredShare(of: node, in: probe.window)
    }

    /// The first run's account review where Check again is offered (a
    /// Debug build's): Set up, the step's action, is the one filled
    /// button, and Check again is secondary. Return presses Set up, never
    /// Check again; drawn as the front window's, Check again has no fill.
    /// Every other step keeps Check again the default, as before.
    func test_on_the_first_runs_review_check_again_is_secondary() async throws {
        XCTAssertFalse(SetupView.checkAgainIsDefault(for: .config(path: nil)), "the account step")
        XCTAssertTrue(SetupView.checkAgainIsDefault(for: .cli), "a step done in Terminal, as before")
        try AccessibilityTree.requireServed()
        let store = try await firstRunReview(Self.reviewConnecting(Self.missingThenListed))
        guard case .paidReview = store.step else { return XCTFail("premise: on the review, \(store.step)") }
        final class Checks { var count = 0 }
        let checks = Checks()
        let box = hosted(
            SetupView(need: .config(path: nil), isChecking: false, onCheckAgain: { checks.count += 1 },
                      accountSetup: store, isRelease: false, pasteboard: ownPasteboard(), openPortal: { _ in })
                .environment(\.controlActiveState, .key),
            size: NSSize(width: 800, height: 1000)
        )
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let check = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Check again" },
                                  "premise: Check again is offered: \(nodes.map(\.name))")
        let setUp = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == AccountSetupView.setUpLabel },
                                  "premise: Set up: \(nodes.map(\.name))")
        let checkFill = try AppPageLayoutBTests.coloredShare(of: check, in: box.window)
        let setUpFill = try AppPageLayoutBTests.coloredShare(of: setUp, in: box.window)
        let probe = try defaultButtonFill("Check again")
        box.window.makeKeyAndOrderFront(nil)
        settle(box, seconds: 0.2)

        try pressReturn(in: box.window)
        settle(box, seconds: 0.5)
        XCTAssertEqual(checks.count, 0, "Return pressed Check again")

        guard probe > 0.3 else {
            throw XCTSkip("this run draws a default button without the accent (\(probe)), so a fill can't be seen")
        }
        XCTAssertGreaterThan(setUpFill, 0.3, "premise: Set up is filled: \(setUpFill)")
        XCTAssertLessThan(checkFill, 0.05, "Check again isn't filled: \(checkFill)")
    }

    /// A sentence reads in the proportional font; a UDID or a path stays
    /// monospace.
    func test_setup_lines_are_proportional_sentences_and_monospace_identifiers() {
        let cases: [(String, Bool)] = [
            ("0000XXXX-XXXXXXXXXXXXXX01", true),
            ("/Users/example/signing/dev.p12", true),
            ("~/Library/Example/file.mobileprovision", true),
            ("Photos and Forum stay set to Sideload.", false),
            ("The profile covers 2 devices.", false),
            ("Photos", true),
            ("", false),
        ]
        for (line, identifier) in cases {
            XCTAssertEqual(AccountSetupView.isIdentifier(line), identifier, line)
            XCTAssertEqual(AccountSetupView.noteFont(line),
                           identifier ? AppFont.monoSmall : AppFont.body, line)
        }
    }

    /// The review's device list has a label, UDID, as the rows above it
    /// have theirs: beside the UDID, on its line, in the labels' column.
    /// UDIDs for more than one.
    func test_the_reviews_device_list_is_labeled_udid() async throws {
        XCTAssertEqual(AccountSetupView.udidLabel(count: 1), "UDID")
        XCTAssertEqual(AccountSetupView.udidLabel(count: 3), "UDIDs")
        try AccessibilityTree.requireServed()
        let store = try await firstRunReview(Self.paidReview)
        guard case .paidReview = store.step else { return XCTFail("premise: on the review, \(store.step)") }
        let box = firstRunScreen(store, pasteboard: ownPasteboard(), opened: Opened(),
                                 size: NSSize(width: 800, height: 900))
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }
        let shown = texts.compactMap { $0.value as? String }
        let label = try XCTUnwrap(texts.first { ($0.value as? String)?.uppercased() == "UDID" }, "no UDID label: \(shown)")
        let udid = try XCTUnwrap(texts.first { ($0.value as? String) == "0000XXXX-XXXXXXXXXXXXXX01" }, "\(shown)")
        let devices = try XCTUnwrap(texts.first { ($0.value as? String)?.uppercased() == "DEVICES" }, "\(shown)")
        let labelFrame = try XCTUnwrap(AccessibilityTree.frame(of: label), "the label has no frame")
        let udidFrame = try XCTUnwrap(AccessibilityTree.frame(of: udid), "the UDID has no frame")
        let devicesFrame = try XCTUnwrap(AccessibilityTree.frame(of: devices), "Devices has no frame")
        XCTAssertLessThan(labelFrame.maxX, udidFrame.minX, "beside the UDID, before it: \(labelFrame), \(udidFrame)")
        XCTAssertTrue(udidFrame.minY - 2 < labelFrame.midY && labelFrame.midY < udidFrame.maxY + 2,
                      "on the UDID's line: \(labelFrame), \(udidFrame)")
        XCTAssertEqual(labelFrame.minX, devicesFrame.minX, accuracy: 0.5,
                       "in the labels' column: \(labelFrame), \(devicesFrame)")
    }

    /// The buttons are Add Apple TV's, by its labels and page, so the two
    /// can't drift, and a free Apple ID's line never has them: it registers
    /// nothing at developer.apple.com.
    func test_only_a_paid_accounts_unlisted_device_offers_the_register_buttons() {
        XCTAssertEqual(AddAppleTVSheet.copyUDIDLabel, "Copy UDID")
        XCTAssertEqual(AddAppleTVSheet.openPortalLabel, "Open developer.apple.com")
        XCTAssertEqual(DeveloperPortal.url.absoluteString, "https://developer.apple.com/account/resources/devices/list")
        let unlisted = AccountSetupView.ConnectedLine(text: "iPad mini isn't in this provisioning profile.",
                                                      inProfile: false, udid: "0000XXXX-XXXXXXXXXXXXXX02")
        let listed = AccountSetupView.ConnectedLine(text: "iPhone 15 Pro is in this provisioning profile.",
                                                    inProfile: true, udid: "0000XXXX-XXXXXXXXXXXXXX01")
        XCTAssertTrue(AccountSetupView.offersRegisterButtons(unlisted, account: .paid))
        XCTAssertFalse(AccountSetupView.offersRegisterButtons(listed, account: .paid))
        XCTAssertFalse(AccountSetupView.offersRegisterButtons(unlisted, account: .free), "a free Apple ID's")
        XCTAssertFalse(AccountSetupView.offersRegisterButtons(listed, account: .free))
    }

    /// A free Apple ID's first-run screen has neither button, a result that
    /// names a device the profile doesn't list included: only a paid review
    /// shows the connected devices' lines, and a free Apple ID registers
    /// nothing at developer.apple.com.
    func test_a_free_accounts_first_run_screen_shows_neither_button() async throws {
        try AccessibilityTree.requireServed()
        let free = #"{"type":"init-result","account":"free","config":"/tmp/x/config.yaml","change":"created","#
            + #""dry_run":false,"summary":"Set up for a free Apple ID.","team_id":null,"profile_name":null,"#
            + #""certificate":null,"device_count":null,"devices":[],"expires":null,"pinned":[],"sideloads":[],"#
            + #""steps":["Install SideStore (https://sidestore.io)."],"connected":[\#(Self.missingThenListed)]}"#
        // Reads no stdin: a free setup sends none.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("graft-account-free-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("graft")
        try "#!/bin/sh\nprintf '%s\\n' '\(free)'\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let store = AccountSetupStore(runner: CLIRunner(executable: script))
        store.begin()
        await store.chooseFree()
        guard case let .done(result) = store.step else { return XCTFail("premise: on the done screen, \(store.step)") }
        XCTAssertEqual(result.account, .free, "premise")
        XCTAssertEqual(result.connectedNow.map(\.inProfile), [false, true],
                       "premise: the result names a device the profile doesn't list")
        let opened = Opened()
        let box = firstRunScreen(store, pasteboard: ownPasteboard(), opened: opened,
                                 size: NSSize(width: 800, height: 900))
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let names = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(names.contains(AccountSetupView.finishLabel), "premise: the free done screen: \(names)")
        XCTAssertFalse(names.contains(AddAppleTVSheet.copyUDIDLabel), "\(names)")
        XCTAssertFalse(names.contains(AddAppleTVSheet.openPortalLabel), "\(names)")
        for line in AccountSetupView.connectedLines(result) {
            XCTAssertFalse(AccountSetupView.offersRegisterButtons(line, account: result.account), line.text)
        }
    }

    /// At the first-run screen's narrowest, the pane beside the sidebar at
    /// its widest in the smallest window, a device name long enough to wrap:
    /// the line wraps, the two buttons are whole inside the pane, and
    /// nothing asks the window for more room.
    func test_the_register_line_and_its_buttons_fit_the_narrowest_first_run_screen() async throws {
        try AccessibilityTree.requireServed()
        let name = "iPad mini on the bench by the window, the one with the name that runs past the line"
        let store = try await firstRunReview(Self.reviewConnecting(
            #"{"udid":"0000XXXX-XXXXXXXXXXXXXX02","name":"\#(name)","in_profile":false}"#))
        guard case let .paidReview(result) = store.step else { return XCTFail("premise: on the review, \(store.step)") }
        let line = try XCTUnwrap(AccountSetupView.connectedLines(result).first)
        let size = NSSize(width: PaneFit.widestSidebarWidth, height: Metrics.windowMinHeight)
        let box = firstRunScreen(store, pasteboard: ownPasteboard(), opened: Opened(), size: size)
        settle(box)

        XCTAssertEqual(box.window.contentLayoutRect.size, size, "the window keeps its size")
        let host = try XCTUnwrap(box.window.contentView)
        XCTAssertEqual(host.frame.size, size, "the screen keeps the window's size")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        for label in [AddAppleTVSheet.copyUDIDLabel, AddAppleTVSheet.openPortalLabel] {
            let frames = PaneFit.assertInside(label, in: nodes, of: box)
            XCTAssertEqual(frames.count, 1, "\(label) is on the screen")
            for frame in frames {
                let whole = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
                XCTAssertGreaterThan(frame.width, whole, "\(label) whole, not cut: \(frame)")
            }
        }
        let text = nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == line.text }
        let frame = try XCTUnwrap(text.flatMap(AccessibilityTree.frame(of:)), "the line")
        let oneLine = NSLayoutManager().defaultLineHeight(for: NSFont.systemFont(ofSize: 13))
        XCTAssertGreaterThan(frame.height, oneLine * 1.5, "the line wraps: \(frame)")
        let pane = PaneFit.edges(of: box)
        XCTAssertLessThanOrEqual(frame.maxX, pane.upperBound + 0.5, "inside the pane: \(frame) in \(pane)")
    }

    /// In Settings' sheet, which has no scroll view, a name long enough to
    /// fill the sheet stops the line at four lines, its whole text in its
    /// tooltip, and Copy UDID and Open developer.apple.com stay under it.
    func test_in_settings_sheet_a_very_long_name_stops_at_four_lines_with_the_rest_in_its_tooltip() async throws {
        try AccessibilityTree.requireServed()
        let name = Array(repeating: "iPad mini on the bench by the window", count: 12).joined(separator: ", ")
        let store = await reviewed(try graft(realDelay: 0, review: Self.reviewConnecting(
            #"{"udid":"0000XXXX-XXXXXXXXXXXXXX02","name":"\#(name)","in_profile":false}"#)))
        guard case let .paidReview(result) = store.step else { return XCTFail("premise: on the review, \(store.step)") }
        let line = try XCTUnwrap(AccountSetupView.connectedLines(result).first)
        let box = hosted(
            AccountSetupView(store: store, onFinished: {}, onCancel: {}, pasteboard: ownPasteboard())
                .padding(Metrics.paneGutter).frame(width: 560),
            size: NSSize(width: 600, height: 900)
        )
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let text = try XCTUnwrap(nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == line.text },
                                 "the line")
        let frame = try XCTUnwrap(AccessibilityTree.frame(of: text), "the line's frame")
        let oneLine = NSLayoutManager().defaultLineHeight(for: NSFont.systemFont(ofSize: 13))
        XCTAssertLessThan(frame.height, oneLine * 4.5, "four lines at most: \(frame)")
        XCTAssertEqual(text.help, line.text, "the whole line in its tooltip")
        let copy = nodes.first { $0.role == kAXButtonRole && $0.name == AddAppleTVSheet.copyUDIDLabel }
        let button = try XCTUnwrap(copy.flatMap(AccessibilityTree.frame(of:)), "Copy UDID")
        XCTAssertGreaterThanOrEqual(button.minY, frame.maxY - 0.5, "under the line: \(frame), \(button)")
    }

    // MARK: - The first-run free screen (2.4)

    /// The links say what they open, not their host.
    func test_the_free_steps_links_say_what_they_open() throws {
        let label = { (url: String) in FreeSetupStep.linkLabel(for: try XCTUnwrap(URL(string: url))) }
        XCTAssertEqual(try label("https://sidestore.io"), "Open SideStore")
        XCTAssertEqual(try label("https://github.com/nab138/iloader"), "Open iloader")
        XCTAssertEqual(try label("https://livecontainer.github.io/docs/installation/lc_sidestore"),
                       "Open the LiveContainer guide")
        XCTAssertEqual(try label("https://example.com/page"), "Open example.com")
    }

    /// The question names the installer family, and the steps don't assume
    /// none was done.
    func test_the_free_screen_names_the_installers_and_assumes_nothing_done() {
        XCTAssertTrue(AccountSetupView.questionBody.contains("SideStore or a similar tool"),
                      AccountSetupView.questionBody)
        XCTAssertEqual(AccountSetupView.freeStepsIntro, "On your iPhone or iPad, if not already done:")
    }

    // MARK: - Where a free Apple ID's Apple TV setup is (spec §5.2's 2026-12-18 amendment)

    /// The free result's iPhone steps, the last of them, and the result,
    /// naming `sideloads`, the apps it left set to Sideload.
    private static let lastFreeStep = "In LiveContainer, open Settings and tap Import Certificate from SideStore."
    private static func freeResult(sideloads: [String] = []) -> String {
        #"{"type":"init-result","account":"free","config":"/tmp/x/config.yaml","#
            + #""change":"created","dry_run":false,"summary":"Set up for a free Apple ID.","team_id":null,"#
            + #""profile_name":null,"certificate":null,"device_count":null,"devices":[],"expires":null,"pinned":[],"#
            + #""sideloads":[\#(sideloads.map { "\"\($0)\"" }.joined(separator: ","))],"#
            + #""steps":["Install SideStore (https://sidestore.io).","\#(lastFreeStep)"]}"#
    }

    /// The free result's screen, as a person reaches it: Get started, Free
    /// Apple ID. The stand-in reads no stdin: a free setup sends none.
    private func freeDone(sideloads: [String] = []) async throws -> AccountSetupStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("graft-account-free-tv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("graft")
        try "#!/bin/sh\nprintf '%s\\n' '\(Self.freeResult(sideloads: sideloads))'\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let store = AccountSetupStore(runner: CLIRunner(executable: script))
        store.begin()
        await store.chooseFree()
        guard case let .done(result) = store.step else {
            XCTFail("premise: on the done screen, \(store.step)")
            throw CancellationError()
        }
        XCTAssertEqual(result.steps.count, 2, "premise: the iPhone steps")
        return store
    }

    /// How many times Open Apple TV settings was pressed.
    private final class Pressed { var count = 0 }

    func test_the_apple_tv_setup_words() {
        XCTAssertEqual(AccountSetupView.appleTVSetupLine,
                       "Apple TV: Graft builds Apple TV apps with a free Apple ID through Xcode. "
                       + "Settings › Apple TV walks you through it.")
        XCTAssertEqual(AccountSetupView.appleTVSettingsLabel, SettingsRow.appleTV.openLabel)
        XCTAssertEqual(AccountSetupView.appleTVSettingsLabel, "Open Apple TV settings")
    }

    /// The free result's screen says where Apple TV setup is, after the
    /// iPhone steps, with Open Apple TV settings beside it, which hands the
    /// press to the screen's owner; bounded, and whole in its tooltip. No
    /// line says a free Apple ID can't build Apple TV apps: the result
    /// leaves an Apple TV app set to Sideload, so its line is there to
    /// check, with the apps read and without them. With no way to Settings
    /// given, the line stays and the button doesn't show.
    func test_the_free_result_says_where_apple_tv_setup_is_after_the_iphone_steps() async throws {
        try AccessibilityTree.requireServed()
        let store = try await freeDone(sideloads: ["tvexample"])
        let apps = try switchCLI(apps: [("tvexample", "Example TV", "tvos", "sideload")])
        let config = ConfigStore(runner: apps.runner, notify: { _ in })
        _ = try await config.loadApps()
        let pressed = Pressed()
        let box = hosted(
            AccountSetupView(store: store, onFinished: {}, config: config,
                             onOpenAppleTVSettings: { pressed.count += 1 })
                .padding(Metrics.paneGutter).frame(width: 560),
            size: NSSize(width: 600, height: 800)
        )
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertTrue(shown.contains(AccountSetupView.appleTVSideloadsLine(["Example TV"])),
                      "premise: the Apple TV app's line, to check: \(shown)")
        let line = try XCTUnwrap(nodes.first { ($0.value as? String) == AccountSetupView.appleTVSetupLine },
                                 "no Apple TV line: \(shown)")
        XCTAssertEqual(line.help, AccountSetupView.appleTVSetupLine, "whole in its tooltip")
        let step = try XCTUnwrap(nodes.first { ($0.value as? String) == Self.lastFreeStep }, "\(shown)")
        let top = { (node: AccessibilityTree.Node) in AccessibilityTree.frame(of: node)?.minY ?? 0 }
        XCTAssertGreaterThan(top(line), top(step), "after the iPhone steps")
        let button = try XCTUnwrap(nodes.first {
            $0.role == kAXButtonRole && $0.name == AccountSetupView.appleTVSettingsLabel
        }, "no \(AccountSetupView.appleTVSettingsLabel)")
        XCTAssertNotEqual(button.enabled, false)
        let said = try XCTUnwrap(AccessibilityTree.frame(of: line))
        let drawn = try XCTUnwrap(AccessibilityTree.frame(of: button))
        XCTAssertTrue(said.minY < drawn.midY && drawn.midY < said.maxY, "beside the line: \(said), \(drawn)")
        XCTAssertFalse(shown.contains { $0.contains("can't build") }, "\(shown)")
        try clickButton(named: AccountSetupView.appleTVSettingsLabel, in: box.window)
        settle(box, seconds: 0.2)
        XCTAssertEqual(pressed.count, 1)

        let bare = hosted(AccountSetupView(store: store, onFinished: {}).padding(Metrics.paneGutter).frame(width: 560),
                          size: NSSize(width: 600, height: 800))
        settle(bare)
        let bareNodes = try AccessibilityTree.nodes(in: bare.window)
        let bareShown = bareNodes.compactMap { $0.value as? String }
        XCTAssertTrue(bareNodes.contains { ($0.value as? String) == AccountSetupView.appleTVSetupLine }, "the line stays")
        XCTAssertFalse(bareNodes.contains { $0.role == kAXButtonRole && $0.name == AccountSetupView.appleTVSettingsLabel })
        // Without the apps, the line names them as the result does, in
        // words true of an Apple TV app too.
        XCTAssertTrue(bareShown.contains(AccountSetupView.sideloadsByNameLine(["tvexample"])),
                      "premise: the apps' line, to check: \(bareShown)")
        XCTAssertFalse(bareShown.contains { $0.contains("can't build") }, "\(bareShown)")
    }

    /// The first run's free screen: Open Apple TV settings is there when the
    /// window gives it a way to Settings, and its press goes there.
    func test_the_first_run_free_screen_passes_open_apple_tv_settings_through() async throws {
        try AccessibilityTree.requireServed()
        let store = try await freeDone()
        let pressed = Pressed()
        let box = hosted(
            SetupView(need: .config(path: nil), isChecking: false, onCheckAgain: {}, accountSetup: store,
                      isRelease: true, onOpenAppleTVSettings: { pressed.count += 1 }),
            size: NSSize(width: 800, height: 900)
        )
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertTrue(nodes.contains { ($0.value as? String) == AccountSetupView.appleTVSetupLine })
        try clickButton(named: AccountSetupView.appleTVSettingsLabel, in: box.window)
        settle(box, seconds: 0.2)
        XCTAssertEqual(pressed.count, 1)
    }

    /// In Settings' sheet, Open Apple TV settings closes the sheet and lands
    /// on the page's Apple TV row, as a button elsewhere does.
    func test_in_settings_open_apple_tv_settings_closes_the_sheet_and_lands_on_apple_tv() async throws {
        try AccessibilityTree.requireServed()
        let setup = try await freeDone()
        let cli = try SettingsStandIn(test: self, tv: SettingsStandIn.tv)
        let settings = SettingsStore(runner: cli.runner)
        settings.announce = { _ in }
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        // A done setup opens its sheet as the page appears.
        let pane = SettingsView(store: settings, devicesStore: devices,
                                appStore: AppStoreStore(runner: cli.runner, shell: NoAdminShell()),
                                account: .free, accountSetup: setup, onAddAppleTV: {})
        let box = hosted(pane, size: NSSize(width: 900, height: 900))
        await eventually({ box.window.attachedSheet != nil }, "the result's sheet never opened")
        settle(box, seconds: 0.3)
        // Read off the window the sheet is over: the sheet's own window
        // isn't in the tree, and its controls are in that window's.
        let withSheet = try AccessibilityTree.nodes(in: box.window)
        let open = withSheet.first { $0.role == kAXButtonRole && $0.name == AccountSetupView.appleTVSettingsLabel }
        AccessibilityTree.press(try XCTUnwrap(open, "no \(AccountSetupView.appleTVSettingsLabel) in the sheet"))
        await eventually({ box.window.attachedSheet == nil }, "the sheet didn't close")
        await eventually({ settings.highlightedRow == .appleTV }, timeout: 8, "Settings › Apple TV wasn't landed on")
        XCTAssertNil(settings.requestedRow, "the request was taken")
    }

    /// Spec 7.12: the question is a noun heading with two named buttons, and
    /// the body says what each answer does.
    func test_the_account_question_is_a_noun_heading_with_two_named_buttons() throws {
        XCTAssertEqual(AccountSetupView.questionTitle, "Apple account type")
        XCTAssertEqual(AccountSetupView.freeLabel, "Free Apple ID")
        XCTAssertEqual(AccountSetupView.paidLabel, "Paid Apple Developer account")
        XCTAssertEqual(AccountSetupView.questionBody,
                       "Paid: Graft signs and installs apps itself. Free: Graft delivers apps to LiveContainer, "
                       + "which SideStore or a similar tool keeps installed.")
        XCTAssertEqual(AccountSetupView.welcomeBody,
                       "Graft adds tweaks to iOS apps and installs them on your iPhone or iPad. "
                       + "First, choose your Apple account type.")
        XCTAssertEqual(AccountSetupView.reviewTitle, "Review the signing details")
        XCTAssertEqual(AccountSetupView.warningsTitle, "Warnings")
        XCTAssertEqual(AccountSetupView.p12Note,
                       "Export your Apple Development certificate with its private key from Keychain Access as a "
                       + ".p12. Leave the password empty if none was set. Graft keeps it in your login keychain, "
                       + "never in a file.")
        XCTAssertEqual(AccountSetupView.pinnedLine(["Photos", "Clips"]),
                       "Unchanged (set to LiveContainer): Photos, Clips.")
        XCTAssertEqual(AccountSetupView.notInProfileFix,
                       "Register the device at developer.apple.com › Devices, create a profile, then click Back "
                       + "and choose it.")
    }

    /// Return doesn't answer the account question: neither button is the
    /// default, since a wrong answer here sets up the wrong kind of account.
    func test_neither_answer_to_the_account_question_is_the_default() throws {
        let store = AccountSetupStore(runner: accountTestShell)
        store.begin()
        let box = hosted(AccountSetupView(store: store, onFinished: {}), size: NSSize(width: 600, height: 500))
        settle(box)
        XCTAssertEqual(store.step, .question, "premise")
        // Return, as a person presses it.
        for type: NSEvent.EventType in [.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: box.window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ) else { return XCTFail("no key event") }
            box.window.sendEvent(event)
        }
        settle(box)
        XCTAssertEqual(store.step, .question, "Return answered the question")
    }

    // MARK: - No account change while a build runs (the critic's gap)

    func test_a_running_build_holds_the_account_buttons() throws {
        try AccessibilityTree.requireServed()
        let pane = SettingsView(
            store: SettingsStore(runner: accountTestShell),
            devicesStore: DevicesStore(runner: accountTestShell),
            appStore: AppStoreStore(runner: accountTestShell, shell: NoAdminShell()),
            account: .paid, accountSetup: AccountSetupStore(runner: accountTestShell),
            isBuilding: true
        )
        let box = hosted(pane, size: NSSize(width: 900, height: 1400))
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        for label in [AccountMode.paid.changeLabel, AccountMode.replaceLabel] {
            let button = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == label }, label)
            XCTAssertEqual(button.enabled, false, label)
        }
        let shown = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(shown.contains(AccountMode.waitForBuild))
    }

    func test_without_a_build_the_account_buttons_work() throws {
        try AccessibilityTree.requireServed()
        let pane = SettingsView(
            store: SettingsStore(runner: accountTestShell),
            devicesStore: DevicesStore(runner: accountTestShell),
            appStore: AppStoreStore(runner: accountTestShell, shell: NoAdminShell()),
            account: .paid, accountSetup: AccountSetupStore(runner: accountTestShell)
        )
        let box = hosted(pane, size: NSSize(width: 900, height: 1400))
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let button = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == AccountMode.replaceLabel })
        XCTAssertEqual(button.enabled, true)
        let shown = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(shown.contains(AccountMode.waitForBuild))
    }

    // MARK: - An unreadable config.yaml: the error, its file, and the way to it

    func test_a_config_that_does_not_parse_offers_its_file_in_finder() async throws {
        try AccessibilityTree.requireServed()
        let unparsed = #"{"type":"settings","default_device_udid":null,"archive_keep":null,"signing_cert":null,"signing_profile":null,"signing_team_id":null,"parse_error":"failed to parse /Users/x/.config/graft/config.yaml: mapping values are not allowed here","paths_are_defaults":true,"paths":{"config_dir":"/Users/x/.config/graft","cache_dir":"/c","built_dir":"/b","state_dir":"/s","tweaks_dir":"/t"}}"#
        let store = SettingsStore(runner: accountTestShell)
        _ = try await store.loadSettings(argsOverride: ["-c", "printf '%s\\n' '\(unparsed)'"])
        let pane = SettingsView(
            store: store, devicesStore: DevicesStore(runner: accountTestShell),
            appStore: AppStoreStore(runner: accountTestShell, shell: NoAdminShell()), account: nil
        )
        let box = hosted(pane, size: NSSize(width: 900, height: 1600))
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertTrue(nodes.contains { $0.role == kAXButtonRole && $0.name == SettingsView.showConfigLabel },
                      "\(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
        let shown = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(shown.contains {
            $0.contains("/Users/x/.config/graft/config.yaml")
        })
        XCTAssertEqual(SettingsView.configFile(store.paths)?.path, "/Users/x/.config/graft/config.yaml")
    }

    // MARK: - Accessibility (APP-9) and the hold over a tools step (APP-7)

    func test_the_paid_answer_says_what_it_answers() throws {
        try AccessibilityTree.requireServed()
        let store = AccountSetupStore(runner: accountTestShell)
        store.begin()
        let box = hosted(AccountSetupView(store: store, onFinished: {}), size: NSSize(width: 600, height: 500))
        settle(box)
        let names = try AccessibilityTree.nodes(in: box.window).filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(names.contains(AccountSetupView.paidLabel), "\(names)")
        XCTAssertTrue(names.contains(AccountSetupView.freeLabel), "\(names)")
    }

    /// Spec 7.11: the .p12 password sheet says where the password is saved and
    /// when Graft uses it; the keychain's service name is a tooltip.
    func test_the_p12_password_sheet_says_where_it_is_saved_and_keeps_the_service_in_a_tooltip() throws {
        try AccessibilityTree.requireServed()
        XCTAssertEqual(P12PasswordSheet.note, "Saved in your login keychain. Graft uses it each time it signs a build.")
        XCTAssertEqual(P12PasswordSheet.noteHelp, "Stored under the service name ‘graft’.")
        let box = hosted(P12PasswordSheet(isSaving: false, onSave: { _ in }), size: NSSize(width: 460, height: 260))
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let said = try AccessibilityTree.texts(in: box.window)
        let note = try XCTUnwrap(nodes.first { ($0.value as? String) == P12PasswordSheet.note }, "\(said)")
        XCTAssertEqual(note.help, P12PasswordSheet.noteHelp)
        XCTAssertFalse(said.contains { $0.contains("service name") }, "the service name is not on the page")
    }

    func test_a_missing_tool_waits_for_the_account_result_to_be_read() {
        let tools = SetupNeed.tools([MissingTool(name: "zsign", command: "brew install zsign")])
        XCTAssertEqual(ContentView.setupScreen(need: tools, holding: true), .config(path: nil))
        XCTAssertEqual(ContentView.setupScreen(need: tools, holding: false), tools)
    }

    // MARK: - Switch all to LiveContainer

    /// The apps the stand-in lists: two iPhone apps and an Apple TV app set
    /// to Sideload, and Charlie, already LiveContainer.
    private typealias StandInApp = (name: String, shown: String, platform: String, delivery: String)
    private static let switchApps: [StandInApp] = [
        ("example", "Example+", "ios", "sideload"), ("bravo", "Bravo", "ios", "sideload"),
        ("charlie", "Charlie", "ios", "livecontainer"), ("tvexample", "Example TV", "tvos", "sideload"),
    ]

    /// A switch to a free Apple ID that left `apps`' Sideload ones set to
    /// Sideload (by default example, bravo and tvexample). `--set-app-options`
    /// saves (a file `switched-<app>` beside the stand-in, which `--list`
    /// reads), waiting first for a file `go` when `held`, and refuses each
    /// app in `failing` with `refusal` on stderr. The result's `pinned` is
    /// `pinned`, by name in Graft, as the CLI gives it. `--check` reads the
    /// same files: a passing tool's row, then a row for each iPhone and iPad
    /// app set to Sideload, which fails while the app is on Sideload and
    /// passes once it's switched (exit 3 while one fails, as the CLI does).
    private func switchCLI(
        failing: [String] = [], held: Bool = false,
        apps: [StandInApp] = AccountSettingsTests.switchApps,
        refusal: String = "error: config.yaml is locked", pinned: [String] = []
    ) throws -> ScriptCLI {
        func line(_ app: StandInApp, _ delivery: String) -> String {
            AppPageLayoutBTests.appLine(delivery: delivery, platform: app.platform, name: app.name,
                                        displayName: app.shown, bundleId: "com.example.\(app.name)")
        }
        let list = apps.map { app in
            #"if [ -e "$D/switched-\#(app.name)" ]; then printf '%s\n' '\#(line(app, "livecontainer"))'; "#
                + #"else printf '%s\n' '\#(line(app, app.delivery))'; fi"#
        }.joined(separator: "; ")
        let result = #"{"type":"init-result","account":"free","config":"/tmp/x/config.yaml","change":"switched","#
            + #""dry_run":false,"summary":"Switched to a free Apple ID.","team_id":null,"profile_name":null,"#
            + #""certificate":null,"device_count":null,"devices":[],"expires":null,"#
            + #""pinned":[\#(pinned.map { "\"\($0)\"" }.joined(separator: ","))],"#
            + #""sideloads":[\#(apps.filter { $0.delivery == "sideload" }.map { "\"\($0.name)\"" }.joined(separator: ","))],"#
            + #""steps":[],"warnings":[]}"#
        let refusals = failing.map { #"*" --app \#($0) "*) echo "\#(refusal)" >&2; exit 1 ;;"# }
            .joined(separator: "\n")
        let checkRows = apps.filter { $0.platform == "ios" && $0.delivery == "sideload" }.map { app in
            let row = { (ok: Bool) in
                #"{"type":"preflight-check","name":"app \#(app.name)","ok":\#(ok),"detail":"delivery: "#
                    + (ok ? "livecontainer" : "sideload needs a paid Apple Developer Program membership") + #""}"#
            }
            return #"if [ -e "$D/switched-\#(app.name)" ]; then printf '%s\n' '\#(row(true))'; "#
                + #"else printf '%s\n' '\#(row(false))'; failed=1; fi"#
        }.joined(separator: "; ")
        let wait = held
            ? #"n=0; while [ ! -e "$D/go" ] && [ $n -lt 300 ]; do sleep 0.05; n=$((n + 1)); done"# : ":"
        return try ScriptCLI("""
            D="$(dirname "$0")"
            case " $* " in
              *" --init "*) printf '%s\\n' '\(result)' ;;
              *" --list "*) printf '%s\\n' '{"type":"account","account":"free"}'; \(list) ;;
              *" --check "*)
                failed=0
                printf '%s\\n' '{"type":"preflight-check","name":"cyan","ok":true,"detail":"/x/cyan"}'
                \(checkRows.isEmpty ? ":" : checkRows)
                [ "$failed" = 0 ] || exit 3 ;;
              *" --set-app-options "*)
                \(wait)
                case " $* " in
                  \(refusals.isEmpty ? "*\" --never \"*) : ;;" : refusals)
                esac
                app=$(printf '%s' "$*" | sed -n 's/.*--app \\([^ ]*\\).*/\\1/p')
                touch "$D/switched-$app"
                printf '{"type":"app-updated","name":"%s","changed":["delivery"]}\\n' "$app" ;;
            esac
            exit 0
            """, test: self)
    }

    /// The done screen of a switch to a free Apple ID over `cli`, in Settings'
    /// sheet, with the apps read, as Settings shows it.
    private func switchedToFree(
        _ cli: ScriptCLI, onSwitchingAll: @escaping (Bool) -> Void = { _ in }
    ) async throws -> (config: ConfigStore, box: Hosted) {
        try AccessibilityTree.requireServed()
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        _ = try await config.loadApps()
        let setup = AccountSetupStore(runner: cli.runner)
        await setup.switchToFree()
        guard case .done = setup.step else {
            throw XCTSkip("premise: the switch's result: \(setup.step), \(setup.error ?? "")")
        }
        let box = hosted(
            AccountSetupView(store: setup, onFinished: {}, onCancel: {}, config: config, onSwitchingAll: onSwitchingAll)
                .padding(Metrics.paneGutter).frame(width: 560),
            size: NSSize(width: 600, height: 700)
        )
        settle(box)
        return (config, box)
    }

    private func setAppOptionsCalls(_ cli: ScriptCLI) -> [String] {
        cli.argv().filter { $0.contains(CLIContract.Flag.setAppOptions) }
    }

    /// The question over `window`, once it's up.
    private func question(over window: NSWindow) async throws -> NSWindow {
        await eventually({ window.attachedSheet != nil }, "the question never came up")
        return try XCTUnwrap(window.attachedSheet)
    }

    private func allViews(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { allViews(in: $0) }
    }

    private func questionButton(_ title: String, in sheet: NSWindow) throws -> NSButton {
        try XCTUnwrap(allViews(in: sheet.contentView).compactMap { $0 as? NSButton }.first { $0.title == title },
                      "no \(title) in the question")
    }

    /// The node showing `value`, in any role: a failure's banner is
    /// selectable text.
    private func showing(_ value: String, in nodes: [AccessibilityTree.Node]) -> AccessibilityTree.Node? {
        nodes.first { ($0.value as? String) == value }
    }

    func test_switch_alls_words() {
        XCTAssertEqual(AccountSetupView.switchAllLabel, "Switch all to LiveContainer")
        XCTAssertEqual(AccountSetupView.sideloadsLine(["Example+", "Bravo"]),
                       "Still set to Sideload, which a free Apple ID can't build: Example+, Bravo.")
        XCTAssertEqual(AccountSetupView.appleTVSideloadsLine(["Example TV"]),
                       "Apple TV apps build through Xcode once Settings › Apple TV is set up: Example TV.")
        XCTAssertFalse(AccountSetupView.appleTVSideloadsLine(["Example TV"]).contains("can't"),
                       "a free Apple ID builds Apple TV apps through Xcode")
        // Without the apps read, which are Apple TV apps isn't known.
        XCTAssertEqual(AccountSetupView.sideloadsByNameLine(["Example+", "Example TV"]),
                       "Still set to Sideload: Example+, Example TV.")
        XCTAssertEqual(AccountSetupView.switchAllTitle(1), "Switch 1 app to LiveContainer?")
        XCTAssertEqual(AccountSetupView.switchAllTitle(2), "Switch 2 apps to LiveContainer?")
        XCTAssertEqual(AccountSetupView.switchAllMessage(["Example+", "Bravo"]), "Example+, Bravo")
        XCTAssertEqual(AccountSetupView.switchAllConfirm, "Switch")
        XCTAssertEqual(AccountSetupView.switchedLine(["Example+"]), "Switched to LiveContainer: Example+.")
        for text in [AccountSetupView.sideloadsLine(["Example+"]), AccountSetupView.appleTVSideloadsLine(["Example TV"])] {
            XCTAssertFalse(text.contains("Edit App"), text)
        }
    }

    /// While any app is still set to Sideload, Switch all is the prominent
    /// button and Done is plain: Return doesn't press Done. With one app
    /// left, it reads Switch to LiveContainer. With none left, Done is the
    /// default again.
    func test_switch_all_is_the_prominent_button_while_an_app_is_still_on_sideload() async throws {
        XCTAssertEqual(AccountSetupView.switchLabel(count: 2), "Switch all to LiveContainer")
        XCTAssertEqual(AccountSetupView.switchLabel(count: 1), "Switch to LiveContainer")
        XCTAssertTrue(type(of: AccountSetupView.switchAllStyle) == FilledButtonStyle.self, "prominent")
        XCTAssertFalse(AccountSetupView.doneIsDefault(sideloadsLeft: 1))
        XCTAssertTrue(AccountSetupView.doneIsDefault(sideloadsLeft: 0))
        try AccessibilityTree.requireServed()
        let cli = try switchCLI(apps: [("example", "Example+", "ios", "sideload"),
                                       ("charlie", "Charlie", "ios", "livecontainer")])
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        _ = try await config.loadApps()
        let setup = AccountSetupStore(runner: cli.runner)
        await setup.switchToFree()
        guard case .done = setup.step else { return XCTFail("premise: the switch's result: \(setup.step)") }
        final class Finished { var count = 0 }
        let finished = Finished()
        let box = hosted(
            AccountSetupView(store: setup, onFinished: { finished.count += 1 }, onCancel: {}, config: config)
                .padding(Metrics.paneGutter).frame(width: 560)
                .environment(\.controlActiveState, .key),
            size: NSSize(width: 600, height: 700)
        )
        settle(box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let names = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertTrue(names.contains("Switch to LiveContainer"), "one app left: \(names)")
        XCTAssertFalse(names.contains(AccountSetupView.switchAllLabel), "not Switch all: \(names)")
        let switchFill = try nodes.first { $0.role == kAXButtonRole && $0.name == "Switch to LiveContainer" }
            .map { try AppPageLayoutBTests.coloredShare(of: $0, in: box.window) } ?? 0

        try pressReturn(in: box.window)
        settle(box, seconds: 0.3)
        XCTAssertEqual(finished.count, 0, "Return pressed Done while an app is still set to Sideload")
        XCTAssertNil(box.window.attachedSheet, "and opened no question")
        XCTAssertGreaterThan(switchFill, 0.3, "Switch to LiveContainer is filled: \(switchFill)")
    }

    /// Of the apps the result named, those still set to Sideload, by
    /// platform, in the result's order: not one switched since, nor one
    /// gone from Graft.
    func test_the_lines_apps_are_those_still_set_to_sideload_by_platform() async throws {
        let cli = try switchCLI()
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let apps = try await config.loadApps()
        let found = AccountSetupView.sideloads(named: ["bravo", "charlie", "gone", "tvexample", "example"], in: apps)
        XCTAssertEqual(found.apps.map(\.name), ["bravo", "example"])
        XCTAssertEqual(found.appleTV.map(\.name), ["tvexample"])
    }

    /// The iPhone and iPad apps still set to Sideload, on one line with
    /// Switch all to LiveContainer; the Apple TV app on a line of its own,
    /// with no switch; each bounded, and whole in its tooltip. The button
    /// asks first, naming the apps, and Cancel changes nothing.
    func test_switch_all_is_on_the_iphone_and_ipad_apps_line_and_cancel_changes_nothing() async throws {
        let cli = try switchCLI()
        let (_, box) = try await switchedToFree(cli)
        let line = AccountSetupView.sideloadsLine(["Example+", "Bravo"])
        let tvLine = AccountSetupView.appleTVSideloadsLine(["Example TV"])
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertNotNil(showing(line, in: nodes), "\(shown)")
        XCTAssertNotNil(showing(tvLine, in: nodes), "\(shown)")
        XCTAssertFalse(shown.contains { $0.contains("Charlie") || $0.contains("Edit App") }, "\(shown)")
        XCTAssertEqual(showing(line, in: nodes)?.help, line, "whole in its tooltip")
        XCTAssertEqual(showing(tvLine, in: nodes)?.help, tvLine, "whole in its tooltip")
        let said = try XCTUnwrap(AccessibilityTree.frame(of: try XCTUnwrap(showing(line, in: nodes))))
        let tvSaid = try XCTUnwrap(AccessibilityTree.frame(of: try XCTUnwrap(showing(tvLine, in: nodes))))
        let button = nodes.first { $0.role == kAXButtonRole && $0.name == AccountSetupView.switchAllLabel }
        let drawn = try XCTUnwrap(button.flatMap(AccessibilityTree.frame(of:)), "no \(AccountSetupView.switchAllLabel)")
        XCTAssertNotEqual(button?.enabled, false)
        XCTAssertTrue(said.minY < drawn.midY && drawn.midY < said.maxY, "on the line: \(said), \(drawn)")
        XCTAssertFalse(tvSaid.minY < drawn.midY && drawn.midY < tvSaid.maxY, "not on the Apple TV app's line")
        XCTAssertEqual(nodes.filter { $0.role == kAXButtonRole && $0.name == AccountSetupView.switchAllLabel }.count, 1)

        try clickButton(named: AccountSetupView.switchAllLabel, in: box.window)
        let sheet = try await question(over: box.window)
        let words = allViews(in: sheet.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(words.contains(AccountSetupView.switchAllTitle(2)), "\(words)")
        XCTAssertTrue(words.contains(AccountSetupView.switchAllMessage(["Example+", "Bravo"])), "names the apps: \(words)")
        _ = try questionButton(AccountSetupView.switchAllConfirm, in: sheet)
        try questionButton("Cancel", in: sheet).performClick(nil)
        await eventually({ box.window.attachedSheet == nil }, "Cancel didn't close the question")
        settle(box)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(setAppOptionsCalls(cli), [], "Cancel changes nothing")
        let after = try AccessibilityTree.nodes(in: box.window)
        XCTAssertNotNil(showing(line, in: after), "the line as it was")
    }

    /// Switch switches exactly the apps the line lists, each with the change
    /// its page's switch makes (the Apple TV app and Charlie untouched). The
    /// first fails: it says so, in Edit App's words, and stays on the line;
    /// the rest still switch, stay switched, and are said on a line of
    /// their own.
    func test_switch_all_switches_exactly_the_listed_apps_and_says_how_each_went() async throws {
        let cli = try switchCLI(failing: ["example"])
        let (config, box) = try await switchedToFree(cli)
        try clickButton(named: AccountSetupView.switchAllLabel, in: box.window)
        let sheet = try await question(over: box.window)
        try questionButton(AccountSetupView.switchAllConfirm, in: sheet).performClick(nil)
        await eventually({ config.deliverySwitchFailures["example"] != nil && config.switchingDelivery.isEmpty },
                         timeout: 10, "the switch never ended: \(cli.argv())")
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box)
        XCTAssertEqual(setAppOptionsCalls(cli), [
            "--json --set-app-options --app example --delivery livecontainer",
            "--json --set-app-options --app bravo --delivery livecontainer",
        ], "exactly the listed apps, each as its page's switch sends it")
        XCTAssertEqual(config.apps.first { $0.name == "bravo" }?.delivery, .livecontainer, "the rest switch")
        XCTAssertEqual(config.apps.first { $0.name == "example" }?.delivery, .sideload, "the failed one doesn't")
        XCTAssertEqual(config.apps.first { $0.name == "tvexample" }?.delivery, .sideload, "the Apple TV app doesn't")
        let failure = try XCTUnwrap(config.deliverySwitchFailures["example"]?.message)
        XCTAssertTrue(failure.hasPrefix("Couldn't save changes to Example+: "), failure)
        XCTAssertTrue(failure.contains("config.yaml is locked"), failure)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertNotNil(showing(failure, in: nodes), "the failure, said: \(shown)")
        XCTAssertNotNil(showing(AccountSetupView.switchedLine(["Bravo"]), in: nodes), "what switched, said: \(shown)")
        XCTAssertNotNil(showing(AccountSetupView.sideloadsLine(["Example+"]), in: nodes),
                        "the failed one, still listed alone: \(shown)")
        XCTAssertNotNil(showing(AccountSetupView.appleTVSideloadsLine(["Example TV"]), in: nodes), "\(shown)")
    }

    /// Switch all waits while one of its apps builds or updates, with the
    /// reason as its tooltip, and while it runs: a second click asks
    /// nothing. While it runs, Done waits too, and Settings is told, so its
    /// sheet stays up against Escape and a click outside.
    func test_switch_all_waits_while_an_app_builds_and_while_it_runs() async throws {
        let cli = try switchCLI(held: true)
        final class Told { var running: [Bool] = [] }
        let told = Told()
        let (config, box) = try await switchedToFree(cli, onSwitchingAll: { told.running.append($0) })
        addTeardownBlock { FileManager.default.createFile(atPath: cli.log.deletingLastPathComponent()
            .appending(path: "go").path, contents: nil) }
        func button(_ name: String) throws -> AccessibilityTree.Node? {
            try AccessibilityTree.nodes(in: box.window).first { $0.role == kAXButtonRole && $0.name == name }
        }
        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]), "premise: an update of Bravo")
        settle(box)
        let updating = try button(AccountSetupView.switchAllLabel)
        XCTAssertEqual(updating?.enabled, false, "it waits while Bravo updates")
        XCTAssertEqual(updating?.help, AccountMode.waitForBuild, "and says why")
        config.endUpdate()
        settle(box)
        let idle = try button(AccountSetupView.switchAllLabel)
        let doneIdle = try button(AccountSetupView.doneLabel)
        XCTAssertNotEqual(idle?.enabled, false)
        XCTAssertNotEqual(doneIdle?.enabled, false, "premise: Done can be clicked")

        try clickButton(named: AccountSetupView.switchAllLabel, in: box.window)
        try questionButton(AccountSetupView.switchAllConfirm, in: try await question(over: box.window)).performClick(nil)
        await eventually({ self.setAppOptionsCalls(cli).count == 1 }, timeout: 10, "nothing sent")
        await eventually({ box.window.attachedSheet == nil }, "the question never closed")
        settle(box, seconds: 0.2)
        let running = try button(AccountSetupView.switchAllLabel)
        let doneRunning = try button(AccountSetupView.doneLabel)
        XCTAssertEqual(running?.enabled, false, "it waits while it runs")
        XCTAssertEqual(doneRunning?.enabled, false, "Done waits while it runs")
        XCTAssertEqual(told.running, [true], "Settings is told it runs")
        try clickButton(named: AccountSetupView.switchAllLabel, in: box.window)
        settle(box, seconds: 0.3)
        XCTAssertNil(box.window.attachedSheet, "a second click asks nothing")

        FileManager.default.createFile(atPath: cli.log.deletingLastPathComponent().appending(path: "go").path,
                                       contents: nil)
        await eventually({ self.setAppOptionsCalls(cli).count == 2 }, timeout: 10, "the second app never switched")
        await eventually({ told.running == [true, false] }, timeout: 10, "Settings never told it ended: \(told.running)")
        settle(box)
        let doneAfter = try button(AccountSetupView.doneLabel)
        XCTAssertNotEqual(doneAfter?.enabled, false, "Done, once it's over")
        XCTAssertEqual(setAppOptionsCalls(cli).count, 2, "the second click sent nothing either")
    }

    /// Settings' account sheet stays up against Escape and a click outside
    /// while a setup writes and while Switch all to LiveContainer runs.
    func test_the_account_sheet_is_held_while_a_setup_writes_or_switch_all_runs() {
        XCTAssertTrue(SettingsView.accountSheetHeld(writing: true, switchingAll: false))
        XCTAssertTrue(SettingsView.accountSheetHeld(writing: false, switchingAll: true))
        XCTAssertFalse(SettingsView.accountSheetHeld(writing: false, switchingAll: false))
    }

    /// The app records for `apps`, as `--list` reads them.
    private func records(_ apps: [(name: String, shown: String)]) throws -> [AppRecord] {
        try apps.map { app in
            let line = AppPageLayoutBTests.appLine(delivery: "sideload", name: app.name, displayName: app.shown,
                                                   bundleId: "com.example.\(app.name)")
            guard case let .app(record) = try BuildEvent.decode(line: line) else {
                throw XCTSkip("app fixture did not decode")
            }
            return record
        }
    }

    /// Switch all's failures are one text: once per reason, naming each app
    /// that failed for it in the line's order, two apps that show the same
    /// name both named; one app's is Edit App's own words.
    func test_switch_alls_failures_are_one_text_once_per_reason() throws {
        let apps = try records([("example", "Example+"), ("twin", "Example+"), ("bravo", "Bravo"), ("charlie", "Charlie")])
        typealias Failure = ConfigStore.DeliverySwitchFailure
        let failures: [String: Failure] = [
            "example": Failure(message: "", reason: "config.yaml is locked"),
            "twin": Failure(message: "", reason: "config.yaml is locked"),
            "charlie": Failure(message: "", reason: "Not for Apple TV apps"),
        ]
        XCTAssertEqual(AccountSetupView.switchAllFailure(apps, failures: failures),
                       "Couldn't save changes to Example+, Example+: config.yaml is locked\n"
                           + "Couldn't save changes to Charlie: Not for Apple TV apps")
        XCTAssertNil(AccountSetupView.switchAllFailure(apps, failures: [:]))
        XCTAssertEqual(AccountSetupView.switchAllFailure([apps[2]], failures: ["bravo": Failure(message: "", reason: "No.")]),
                       EditAppSheet.saveFailed(apps[2], "No."))
    }

    /// Switch all over `cli`, run to its end: the done screen, the switched
    /// apps read back, and the sheet's height as its content asks for it.
    private func switchedAll(_ cli: ScriptCLI, listed: Int) async throws -> (config: ConfigStore, box: Hosted, height: CGFloat) {
        let (config, box) = try await switchedToFree(cli)
        try clickButton(named: AccountSetupView.switchAllLabel, in: box.window)
        try questionButton(AccountSetupView.switchAllConfirm, in: try await question(over: box.window)).performClick(nil)
        await eventually({ self.setAppOptionsCalls(cli).count == listed && config.switchingDelivery.isEmpty },
                         timeout: 15, "Switch all never ended: \(cli.argv())")
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box)
        let height = try XCTUnwrap(box.window.contentView?.fittingSize.height, "no content")
        return (config, box, height)
    }

    /// A failure every app meets (config.yaml, the CLI) is one banner, four
    /// lines at most, naming each app once: three apps that fail make the
    /// sheet no taller than one that fails does, and Done stays in it.
    func test_a_failure_every_app_meets_is_one_banner_and_done_stays_in_the_sheet() async throws {
        let apps: [StandInApp] = Self.switchApps + [("delta", "Delta", "ios", "sideload")]
        let refusal = "error: config.yaml is locked by another copy of Graft, which is saving it; quit that copy, "
            + "then try again"
        let one = try await switchedAll(try switchCLI(failing: ["example"], apps: apps, refusal: refusal), listed: 3)
        let all = try await switchedAll(try switchCLI(failing: ["example", "bravo", "delta"], apps: apps,
                                                      refusal: refusal), listed: 3)
        let reason = try XCTUnwrap(all.config.deliverySwitchFailures["delta"]?.reason, "premise: Delta failed")
        let nodes = try AccessibilityTree.nodes(in: all.box.window)
        // Distinct texts: the banner's selectable text is in the tree twice.
        let banners = Set(nodes.compactMap { $0.value as? String }.filter { $0.hasPrefix("Couldn't save changes to") })
        XCTAssertEqual(banners, ["Couldn't save changes to Example+, Bravo, Delta: " + reason],
                       "one banner, each app named once")
        XCTAssertLessThanOrEqual(all.height, one.height + 20,
                                 "three failures as tall as one, give or take a line: \(all.height) vs \(one.height)")
        let done = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == AccountSetupView.doneLabel }
            .flatMap(AccessibilityTree.frame(of:)), "no Done")
        let window = all.box.window.frame
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let onScreen = CGRect(x: window.minX, y: screenHeight - window.maxY, width: window.width, height: window.height)
        XCTAssertTrue(onScreen.contains(done), "Done in the sheet: \(done) in \(onScreen)")
    }

    /// Two apps that show the same name both switch, and the line that says
    /// so names both.
    func test_switch_all_names_two_switched_apps_that_show_the_same_name() async throws {
        let apps: [StandInApp] = [("example", "Example+", "ios", "sideload"), ("twin", "Example+", "ios", "sideload")]
        let run = try await switchedAll(try switchCLI(apps: apps), listed: 2)
        let nodes = try AccessibilityTree.nodes(in: run.box.window)
        XCTAssertNotNil(showing(AccountSetupView.switchedLine(["Example+", "Example+"]), in: nodes),
                        "\(nodes.compactMap { $0.value as? String })")
    }

    /// The result's apps left on LiveContainer (the CLI's `pinned`, names in
    /// Graft) are named as the lines beside them name theirs, by the names
    /// the sidebar shows; a name Graft doesn't list is shown as given. The
    /// line stops at three lines, whole in its tooltip.
    func test_the_unchanged_line_names_the_apps_as_the_sidebar_does() async throws {
        let apps: [StandInApp] = [("example", "Example+", "ios", "livecontainer"),
                                  ("bravo", "Bravo", "ios", "livecontainer"), ("charlie", "Charlie", "ios", "sideload")]
        let cli = try switchCLI(apps: apps, pinned: ["example", "bravo", "gone"])
        let (_, box) = try await switchedToFree(cli)
        let line = AccountSetupView.pinnedLine(["Example+", "Bravo", "gone"])
        XCTAssertEqual(line, "Unchanged (set to LiveContainer): Example+, Bravo, gone.")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let shown = nodes.compactMap { $0.value as? String }
        let said = showing(line, in: nodes)
        XCTAssertNotNil(said, "by the names the sidebar shows: \(shown)")
        XCTAssertFalse(shown.contains { $0.hasPrefix("Unchanged") && $0.contains("example") },
                       "no name in Graft where a display name is: \(shown)")
        XCTAssertEqual(said?.help, line, "whole in its tooltip")
    }

    /// Once Switch all has switched to LiveContainer the apps whose checks
    /// failed, Settings › Checks runs again, with no Check again: the
    /// stand-in's `--check` answers from the switched apps, and the page
    /// shows every check passing, with none of the earlier failures.
    /// Settings opens its account sheet on the switch's result, as it does
    /// on the way back to the pane. The window is the app's: its hook on the
    /// app list reruns the checks after each switch, and Settings holds
    /// those, so the three apps' switches are one run.
    func test_switch_all_runs_the_checks_once_its_switches_land() async throws {
        try AccessibilityTree.requireServed()
        let apps: [StandInApp] = [("example", "Example+", "ios", "sideload"), ("bravo", "Bravo", "ios", "sideload"),
                                  ("delta", "Delta", "ios", "sideload"), ("charlie", "Charlie", "ios", "livecontainer")]
        let cli = try switchCLI(apps: apps)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        _ = try await config.loadApps()
        let settings = SettingsStore(runner: cli.runner)
        settings.announce = { _ in }
        try await settings.runChecks()
        let failing = ["app example", "app bravo", "app delta"]
        XCTAssertEqual(settings.checks.filter { !$0.ok }.map(\.name), failing, "premise: both apps fail their checks")
        let setup = AccountSetupStore(runner: cli.runner)
        await setup.switchToFree()
        guard case .done = setup.step else { return XCTFail("premise: the switch's result: \(setup.step)") }
        let box = hosted(
            ContentView(store: config, selection: .section(.settings), adminShell: NoAdminShell(),
                        settings: settings, settingsAccount: setup)
                .defaultAppStorage(throwawayDefaults("SwitchAllChecks")),
            size: NSSize(width: 1000, height: 1400)
        )
        settle(box)
        await eventually({ box.window.attachedSheet != nil }, "the account sheet didn't open on the result")
        let sheet = try XCTUnwrap(box.window.attachedSheet)
        settle(box)
        let before = try AccessibilityTree.texts(in: box.window)
        let beforeLine = SettingsView.checksLine(ok: 1, fail: 3, waiting: 0)
        XCTAssertEqual(beforeLine, "1 of 4 checks pass")
        XCTAssertTrue(before.contains(beforeLine), "premise: the failures, behind the sheet: \(before)")

        // Read off the window the sheet is over: the sheet's own window
        // isn't in the tree, and its controls are in that window's.
        let withSheet = try AccessibilityTree.nodes(in: box.window)
        let switchAll = withSheet.first { $0.role == kAXButtonRole && $0.name == AccountSetupView.switchAllLabel }
        AccessibilityTree.press(try XCTUnwrap(switchAll, "no \(AccountSetupView.switchAllLabel) in the sheet"))
        try questionButton(AccountSetupView.switchAllConfirm, in: try await question(over: sheet)).performClick(nil)
        await eventually({ self.setAppOptionsCalls(cli).count == 3 && config.switchingDelivery.isEmpty },
                         timeout: 15, "Switch all never ended: \(cli.argv())")
        // The checks' run, for up to 10 s: the page says whether it came.
        let deadline = Date().addingTimeInterval(10)
        while settings.isRunning || settings.checks.contains(where: { !$0.ok }), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        settle(box)
        let after = try AccessibilityTree.texts(in: box.window)
        XCTAssertEqual(config.apps.filter { $0.delivery == .livecontainer }.map(\.name).sorted(),
                       ["bravo", "charlie", "delta", "example"], "premise: the apps switched")
        XCTAssertFalse(after.contains(beforeLine), "the checks from before Switch all: \(after)")
        XCTAssertFalse(after.contains { failing.contains($0) }, "a switched app's failing row: \(after)")
        XCTAssertTrue(after.contains(SettingsView.checksLine(ok: 4, fail: 0, waiting: 0)),
                      "the checks of the switched apps: \(after)")
        try await Task.sleep(for: settings.holdSettle + .milliseconds(500))
        XCTAssertEqual(cli.argv().filter { $0 == "--json --check" }.count, 2,
                       "one run before Switch all, one after it, not one per app: \(cli.argv())")
    }
}


// MARK: - Settings A (D§6.3)

/// Settings as one page, regrouped and shortened (D§6.3), hosted over a
/// stand-in graft and read off the accessibility tree: the groups and their
/// order, Checks in one line, Revert and Save only with an edit, the App
/// Store Connect key's row and form, the App Store rows, Builds' note,
/// Updates' captions and tooltips, Other's rows, and a free Apple ID's
/// grayed rows under one line.
@MainActor
final class SettingsPageTests: XCTestCase {
    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    static let passingChecks = (1...8).map {
        #"{"type":"preflight-check","name":"check \#($0)","ok":true,"detail":"fine"}"#
    }
    static let failingCheck = #"{"type":"preflight-check","name":"signing.team_id","ok":false,"detail":"not set","hint":"set signing.team_id in Settings"}"#

    /// A stand-in graft for the whole page. `--settings`: a signing block,
    /// three archived builds, the folders, and the App Store Connect key when
    /// `key`, its Key ID `keyId`. `--check`: `checks` (exit 3 when one fails,
    /// as the CLI does). `--appstore-status`: signed in, decryption set up.
    /// `--devices`: none.
    private func cli(checks: [String], key: Bool, keyId: String = "ABC123") throws -> ScriptCLI {
        let keyJSON = key
            ? #"{"key_id":"\#(keyId)","issuer_id":"69a6de7a-0000-4000-8000-000000000000","key_file":"/x/cfg/graft/AuthKey_\#(keyId).p8","key_file_exists":true}"#
            : "null"
        let settings = #"{"type":"settings","default_device_udid":null,"archive_keep":3,"signing_cert":"/signing/dev.p12","signing_profile":"/signing/dev.mobileprovision","signing_team_id":"ABCDE12345","app_store_connect":\#(keyJSON),"graft_version":"2.7","paths":{"config_dir":"/x/cfg/graft","cache_dir":"/x/ipas","built_dir":"/x/built","state_dir":"/x/state/graft","tweaks_dir":"/x/debs"}}"#
        let status = #"{"type":"appstore-status","ipatool":{"path":"/x/ipatool","present":true,"version":"2.8.0","signed_in":true,"email":"name@example.com","legacy_signin":false,"warning":null,"source":"bundled"},"unfairplay":{"path":"/x/unfairplay","present":true,"version":"v0.4.0","enrolled":true,"model_dir":"/x/model"},"setup_commands":[]}"#
        let failing = checks.contains { $0.contains(#""ok":false"#) }
        let checkLines = checks.map { "printf '%s\\n' '\($0)'" }.joined(separator: "; ")
        return try ScriptCLI("""
            case " $* " in
              *" --settings "*) printf '%s\\n' '\(settings)' ;;
              *" --check "*) \(checkLines.isEmpty ? ":" : checkLines); exit \(failing ? 3 : 0) ;;
              *" --appstore-status "*) printf '%s\\n' '\(status)' ;;
              *" --devices "*) printf '%s\\n' '{"type":"devices-end","count":0,"failed":0}' ;;
            esac
            """, test: self)
    }

    /// The page, as `ContentView` shows it, over stores that have each read
    /// once, in a window taller than every group unless `size` says.
    private func page(
        account: AccountMode, checks: [String] = SettingsPageTests.passingChecks, key: Bool = false,
        size: NSSize = NSSize(width: 1000, height: 2600), building: Bool = false, keyId: String = "ABC123"
    ) async throws -> (box: Hosted, settings: SettingsStore) {
        try AccessibilityTree.requireServed()
        let cli = try cli(checks: checks, key: key, keyId: keyId)
        let settings = SettingsStore(runner: cli.runner)
        settings.announce = { _ in }
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        try await settings.runChecks()
        XCTAssertEqual(settings.checks.count, checks.count, "premise: the checks landed")
        XCTAssertEqual(settings.settings?.archiveKeep, 3, "premise: the settings landed")
        let devices = DevicesStore(runner: cli.runner)
        _ = try await devices.load()
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        await appStore.loadStatus()
        XCTAssertNotNil(appStore.status, "premise: the App Store status landed")
        let defaults = throwawayDefaults("SettingsPageTests")
        let log = FileManager.default.temporaryDirectory.appending(path: "settings-update-\(UUID().uuidString).log")
        let hold = TerminationHold(control: InertControl())
        // A copy that can replace itself (`UpdateStore.canUpdate`), so
        // Updates shows the automatic install's caption and tooltip. Nothing
        // is offered: the stand-in graft reports no release.
        let updates = UpdateStore(
            runner: cli.runner, defaults: defaults, now: Date.init, appVersion: "2.7", open: { _ in },
            updateLog: log,
            host: SelfUpdateHost(appPath: "/nonexistent/Graft.app", pid: 4242, hold: hold, terminate: {},
                                 termination: InertControl())
        )
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: hold)
        let appUpdates = AppUpdatesStore(runner: cli.runner, config: config, defaults: defaults, now: Date.init,
                                         hold: hold)
        let view = SettingsView(
            store: settings, devicesStore: devices, appStore: appStore, account: account,
            accountSetup: AccountSetupStore(runner: cli.runner), isBuilding: building,
            updates: updates, appUpdates: appUpdates, onAddAppleTV: {}
        )
        .defaultAppStorage(defaults)
        let box = hosted(view, size: size)
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box, seconds: 0.6)
        return (box, settings)
    }

    private func nodes(_ box: Hosted) throws -> [AccessibilityTree.Node] {
        try AccessibilityTree.nodes(in: box.window)
    }

    private func texts(_ nodes: [AccessibilityTree.Node]) -> [String] {
        nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
    }

    private func buttons(_ nodes: [AccessibilityTree.Node]) -> [AccessibilityTree.Node] {
        nodes.filter { $0.role == kAXButtonRole }
    }

    /// The groups' titles as the page shows them (`SectionTitle` draws in
    /// capitals, and the accessibility tree reads them that way).
    private static let groups = ["Checks", "Account and signing", "App Store", "Builds", "Updates", "Other"]

    func test_the_groups_come_in_d63s_order_with_no_settings_card() async throws {
        let (box, _) = try await page(account: .paid)
        let shown = texts(try nodes(box))
        let order = shown.filter { text in Self.groups.contains { $0.uppercased() == text } }
        XCTAssertEqual(order, Self.groups.map { $0.uppercased() }, "\(shown)")
        XCTAssertFalse(shown.contains("SETTINGS"), "no Settings card inside Settings: \(shown)")
        for gone in ["PREFLIGHT", "PATHS", "VERSION", "JAILBREAK", "APP STORE CONNECT"] {
            XCTAssertFalse(shown.contains(gone), "\(gone): \(shown)")
        }
    }

    /// All passing: one line, with Show and Check again. Show lists the rows.
    func test_checks_that_all_pass_are_one_line() async throws {
        let (box, _) = try await page(account: .paid)
        var all = try nodes(box)
        XCTAssertTrue(texts(all).contains("✓ All 8 checks pass"), "\(texts(all))")
        XCTAssertFalse(texts(all).contains("check 1"), "the rows wait for Show: \(texts(all))")
        let names = buttons(all).map(\.name)
        XCTAssertTrue(names.contains("Show") && names.contains("Check again"), "\(names)")
        XCTAssertFalse(names.contains("Re-run"), "\(names)")
        try clickButton(named: "Show", in: box.window)
        settle(box)
        all = try nodes(box)
        XCTAssertTrue(texts(all).contains("check 1"), "Show lists the rows: \(texts(all))")
        XCTAssertTrue(buttons(all).map(\.name).contains("Hide"))
    }

    /// With a failing check: Show lists the passing rows and reads Hide;
    /// Hide leaves the failing row alone and reads Show.
    func test_show_and_hide_toggle_the_passing_rows_beside_a_failing_check() async throws {
        let (box, _) = try await page(account: .paid, checks: Array(Self.passingChecks.prefix(7)) + [Self.failingCheck])
        var all = try nodes(box)
        XCTAssertTrue(buttons(all).map(\.name).contains("Show"), "\(buttons(all).map(\.name))")
        try clickButton(named: "Show", in: box.window)
        settle(box)
        all = try nodes(box)
        XCTAssertTrue(texts(all).contains("check 1"), "Show lists the passing rows: \(texts(all))")
        XCTAssertTrue(texts(all).contains("signing.team_id"), "\(texts(all))")
        XCTAssertTrue(buttons(all).map(\.name).contains("Hide"), "\(buttons(all).map(\.name))")
        XCTAssertFalse(buttons(all).map(\.name).contains("Show"))
        try clickButton(named: "Hide", in: box.window)
        settle(box)
        all = try nodes(box)
        XCTAssertFalse(texts(all).contains("check 1"), "Hide takes them away: \(texts(all))")
        XCTAssertTrue(texts(all).contains("signing.team_id"), "the failing row stays: \(texts(all))")
        XCTAssertTrue(buttons(all).map(\.name).contains("Show"), "\(buttons(all).map(\.name))")
        XCTAssertFalse(buttons(all).map(\.name).contains("Hide"))
    }

    /// A failing check shows up front, with its fix and Copy hint, as before.
    func test_a_failing_check_is_up_front_with_its_fix() async throws {
        let (box, _) = try await page(account: .paid, checks: Array(Self.passingChecks.prefix(7)) + [Self.failingCheck])
        let all = try nodes(box)
        let shown = texts(all)
        XCTAssertTrue(shown.contains("7 of 8 checks pass"), "\(shown)")
        XCTAssertTrue(shown.contains("signing.team_id"), "the failing row: \(shown)")
        XCTAssertTrue(shown.contains("set signing.team_id in Settings"), "its fix: \(shown)")
        XCTAssertTrue(buttons(all).map(\.name).contains("Copy hint"))
        XCTAssertFalse(shown.contains("check 1"), "the passing rows wait for Show: \(shown)")
    }

    /// Revert and Save show under the typed fields, Account and signing's
    /// and the Apple TV row's, disabled until a field of their own changes.
    /// The pickers and the stepper have none.
    func test_revert_and_save_are_enabled_once_a_typed_field_changes() async throws {
        let (box, settings) = try await page(account: .paid)
        var all = try nodes(box)
        var saves = buttons(all).filter { $0.name == "Save" }
        var reverts = buttons(all).filter { $0.name == "Revert" }
        XCTAssertEqual(saves.count, 2, "\(buttons(all).map(\.name))")
        XCTAssertEqual(reverts.count, 2, "\(buttons(all).map(\.name))")
        XCTAssertTrue((saves + reverts).allSatisfy { $0.enabled == false }, "nothing to save: \((saves + reverts).map(\.enabled))")
        settings.draft.edited.signingTeamId = "TEAM2"
        settle(box)
        all = try nodes(box)
        saves = buttons(all).filter { $0.name == "Save" }
        reverts = buttons(all).filter { $0.name == "Revert" }
        XCTAssertEqual(saves.filter { $0.enabled != false }.count, 1, "Account and signing's Save: \(saves.map(\.enabled))")
        XCTAssertEqual(reverts.filter { $0.enabled != false }.count, 1, "\(reverts.map(\.enabled))")
    }

    /// The key, when set: one line with Replace… and Remove…, and no form;
    /// Replace… reveals it.
    func test_a_set_key_is_one_row_and_replace_reveals_the_form() async throws {
        let (box, _) = try await page(account: .paid, key: true)
        var all = try nodes(box)
        XCTAssertTrue(texts(all).contains("ABC123 · issuer 69a6…"), "\(texts(all))")
        XCTAssertTrue(texts(all).contains("APP STORE CONNECT KEY"), "\(texts(all))")
        let names = buttons(all).map(\.name)
        XCTAssertTrue(names.contains("Replace…") && names.contains("Remove…"), "\(names)")
        XCTAssertFalse(texts(all).contains("KEY ID"), "no form: \(texts(all))")
        XCTAssertFalse(names.contains("Save and test"), "\(names)")
        try clickButton(named: "Replace…", in: box.window)
        settle(box)
        all = try nodes(box)
        XCTAssertTrue(texts(all).contains("KEY ID") && texts(all).contains("ISSUER ID"), "\(texts(all))")
        XCTAssertTrue(buttons(all).map(\.name).contains("Save and test"))
    }

    /// Not set: the sentence and Add key…, and no form until Add key….
    func test_no_key_offers_add_key_and_no_form() async throws {
        let (box, _) = try await page(account: .paid)
        let all = try nodes(box)
        XCTAssertTrue(texts(all).contains("Not set up. With a key, Graft can make an app's provisioning profile."),
                      "\(texts(all))")
        XCTAssertTrue(buttons(all).map(\.name).contains("Add key…"))
        XCTAssertFalse(texts(all).contains("KEY ID"), "no form: \(texts(all))")
    }

    /// The Account row's buttons on a paid account.
    private static let accountButtons = [AccountMode.replaceLabel, AccountMode.paid.changeLabel]

    /// In Graft's window at the size a new user's opens, 900 × 612, the page
    /// beside the sidebar at its usual width, its narrowest and its widest:
    /// the Account row's two buttons are as wide as in a wide page, their
    /// whole labels, and inside the window. The key line, which may be cut
    /// in its middle there, is whole in its tooltip, before the Issuer ID
    /// and the .p8's place.
    func test_in_the_default_window_the_account_buttons_are_whole_and_the_key_line_in_its_tooltip()
        async throws {
        let (wide, _) = try await page(account: .paid, key: true)
        let wideNodes = try nodes(wide)
        var whole: [String: CGFloat] = [:]
        for label in Self.accountButtons {
            whole[label] = buttons(wideNodes).first { $0.name == label }.flatMap(AccessibilityTree.frame(of:))?.width
        }
        XCTAssertEqual(Set(whole.keys), Set(Self.accountButtons), "premise: both read in a wide page")
        takeDown(wide)
        let key = AppStoreConnectSummary(keyId: "ABC123", issuerId: "69a6de7a-0000-4000-8000-000000000000",
                                         keyFile: "/x/cfg/graft/AuthKey_ABC123.p8", keyFileExists: true)
        let line = AppStoreConnectSection.keyLine(key)
        XCTAssertEqual(AppStoreConnectSection.keyHelp(key),
                       "ABC123 · issuer 69a6…\nIssuer ID 69a6de7a-0000-4000-8000-000000000000\n"
                       + "/x/cfg/graft/AuthKey_ABC123.p8")

        for width in PaneFit.defaultWidths + [PaneFit.widestSidebarWidth] {
            let (box, _) = try await page(account: .paid, key: true, size: NSSize(width: width, height: 612))
            let all = try nodes(box)
            let content = try XCTUnwrap(box.window.contentView)
            let onScreen = box.window.convertToScreen(content.convert(content.bounds, to: nil))
            let screenHeight = NSScreen.screens.first?.frame.height ?? 0
            let top = screenHeight - onScreen.maxY
            let bottom = screenHeight - onScreen.minY
            for label in Self.accountButtons {
                let button = try XCTUnwrap(buttons(all).first { $0.name == label }, "no \(label) at \(width) pt")
                let read = AccessibilityTree.frame(of: button)
                let frame = try XCTUnwrap(read, "\(label) has no frame at \(width) pt")
                let size = try XCTUnwrap(whole[label])
                XCTAssertGreaterThanOrEqual(frame.width, size - 0.5,
                                            "\(label) cut at \(width) pt: \(frame.width) of \(size)")
                XCTAssertGreaterThanOrEqual(frame.minX, onScreen.minX - 0.5, "\(label) inside the window: \(frame)")
                XCTAssertLessThanOrEqual(frame.maxX, onScreen.maxX + 0.5,
                                         "\(label) runs past the window's right edge at \(width) pt: \(frame)")
                XCTAssertGreaterThanOrEqual(frame.minY, top - 0.5, "\(label) above the window: \(frame)")
                XCTAssertLessThanOrEqual(frame.maxY, bottom + 0.5, "\(label) below the window: \(frame)")
            }
            let helps = all.filter { $0.role == kAXStaticTextRole && ($0.value as? String) == line }.map(\.help)
            XCTAssertTrue(helps.contains(AppStoreConnectSection.keyHelp(key)),
                          "the key line's tooltip at \(width) pt: \(helps)")
            takeDown(box)
        }
    }

    /// A Key ID as long as App Store Connect's, ten characters, for the key
    /// line's width.
    private static let longKeyId = "EXAMPLEKEY"

    /// In Graft's window at its smallest height, the page beside the sidebar
    /// at its widest (540) and its usual width (640), and a wide page: the
    /// App Store Connect key line is whole, the key's name with it. Where
    /// the row has room for the whole line it sits beside Replace…, Remove…
    /// and App Store Connect, else alone on its line with them under it.
    /// They're as wide as in a wide page, inside the window, and the line's
    /// tooltip is the whole line, then the Issuer ID and the .p8's place.
    func test_at_every_pane_width_the_key_line_shows_the_keys_name_whole() async throws {
        let key = AppStoreConnectSummary(keyId: Self.longKeyId, issuerId: "69a6de7a-0000-4000-8000-000000000000",
                                         keyFile: "/x/cfg/graft/AuthKey_\(Self.longKeyId).p8", keyFileExists: true)
        let line = AppStoreConnectSection.keyLine(key)
        XCTAssertEqual(line, "EXAMPLEKEY · issuer 69a6…")
        XCTAssertEqual(AppStoreConnectSection.keyHelp(key),
                       "EXAMPLEKEY · issuer 69a6…\nIssuer ID 69a6de7a-0000-4000-8000-000000000000\n"
                       + "/x/cfg/graft/AuthKey_EXAMPLEKEY.p8")
        let controls = [AppStoreConnectSection.replaceLabel, AppStoreConnectSection.removeLabel,
                        AppStoreConnectSection.linkLabel]
        let roles = [kAXButtonRole, NSAccessibility.Role.link.rawValue]
        func read(_ box: Hosted) throws -> (line: CGRect, help: String?, controls: [String: CGRect]) {
            let all = try nodes(box)
            let text = all.first { $0.role == kAXStaticTextRole && ($0.value as? String) == line }
            let node = try XCTUnwrap(text, "no key line: \(texts(all))")
            let frame = AccessibilityTree.frame(of: node)
            var found: [String: CGRect] = [:]
            for label in controls {
                let control = all.first { roles.contains($0.role) && $0.name == label }
                found[label] = control.flatMap(AccessibilityTree.frame(of:))
            }
            return (try XCTUnwrap(frame, "the key line has no frame"), node.help, found)
        }
        let (wideBox, _) = try await page(account: .paid, key: true, keyId: Self.longKeyId)
        let wide = try read(wideBox)
        takeDown(wideBox)
        XCTAssertEqual(Set(wide.controls.keys), Set(controls), "premise: each control read in a wide page")

        let wideWidth: CGFloat = 1000
        for width in [PaneFit.widestSidebarWidth, PaneFit.defaultWidths[0], wideWidth] {
            let (box, _) = try await page(account: .paid, key: true, size: NSSize(width: width, height: 612),
                                          keyId: Self.longKeyId)
            let shown = try read(box)
            let content = try XCTUnwrap(box.window.contentView)
            let onScreen = box.window.convertToScreen(content.convert(content.bounds, to: nil))
            takeDown(box)
            XCTAssertGreaterThanOrEqual(shown.line.width, wide.line.width - 0.5,
                                        "the key line cut at \(width) pt: \(shown.line.width) of \(wide.line.width)")
            XCTAssertEqual(shown.help, AppStoreConnectSection.keyHelp(key), "the key line's tooltip at \(width) pt")
            for label in controls {
                let frame = try XCTUnwrap(shown.controls[label], "no \(label) at \(width) pt")
                let whole = try XCTUnwrap(wide.controls[label])
                XCTAssertGreaterThanOrEqual(frame.width, whole.width - 0.5,
                                            "\(label) cut at \(width) pt: \(frame.width) of \(whole.width)")
                XCTAssertGreaterThanOrEqual(frame.minX, onScreen.minX - 0.5, "\(label) inside the window: \(frame)")
                XCTAssertLessThanOrEqual(frame.maxX, onScreen.maxX + 0.5,
                                         "\(label) runs past the window's right edge at \(width) pt: \(frame)")
            }
            let replace = try XCTUnwrap(shown.controls[AppStoreConnectSection.replaceLabel])
            let beside = abs(replace.midY - shown.line.midY) < 6 && replace.minX > shown.line.maxX
            let under = replace.minY >= shown.line.maxY - 0.5
            switch width {
            case PaneFit.widestSidebarWidth:
                XCTAssertTrue(under, "no room beside the line at \(width) pt: \(replace) under \(shown.line)")
            case wideWidth:
                XCTAssertTrue(beside, "room beside the line at \(width) pt: \(replace) by \(shown.line)")
            default:
                XCTAssertTrue(beside || under, "beside the line or under it at \(width) pt: \(replace), \(shown.line)")
            }
        }
    }

    /// On a free Apple ID the Account row's button sits beside the account
    /// wherever the row has room for the account's line and the button side
    /// by side, the line under it wrapping in what's left: in a wide page and
    /// in the default window's 640. While a build runs, "Wait for the build to
    /// finish." sits beside it too. In the narrowest pane, 540, there's no
    /// room, and the group goes under the value. The button is whole each
    /// time.
    func test_a_free_accounts_button_sits_beside_the_account_where_there_is_room() async throws {
        let label = AccountMode.free.changeLabel
        let summary = AccountMode.free.summary
        let detail = try XCTUnwrap(AccountMode.free.detail)
        func read(_ box: Hosted) throws -> (summary: CGRect, detail: CGRect, button: CGRect, wait: CGRect?) {
            let all = try nodes(box)
            func text(_ value: String) -> CGRect? {
                all.first { $0.role == kAXStaticTextRole && ($0.value as? String) == value }
                    .flatMap(AccessibilityTree.frame(of:))
            }
            let button = buttons(all).first { $0.name == label }.flatMap(AccessibilityTree.frame(of:))
            let account = text(summary), under = text(detail), wait = text(AccountMode.waitForBuild)
            return (try XCTUnwrap(account, "no account line"), try XCTUnwrap(under, "no line under it"),
                    try XCTUnwrap(button, "no \(label)"), wait)
        }
        let (wide, _) = try await page(account: .free, building: true)
        let whole = try read(wide)
        let wait = try XCTUnwrap(whole.wait, "premise: the build's wait line")
        takeDown(wide)

        for building in [false, true] {
            // The group beside the account: the wait line while a build runs,
            // then the button, `cardPadding` apart.
            let group = whole.button.width + (building ? wait.width + Metrics.cardPadding : 0)
            for width: CGFloat in [1000, PaneFit.defaultWidths[0], PaneFit.widestSidebarWidth] {
                let (box, _) = try await page(account: .free, size: NSSize(width: width, height: 612),
                                              building: building)
                let shown = try read(box)
                // The value column: the page's gutters, the card's padding and
                // the label's 150 and its gap.
                let room = width - 2 * Metrics.paneGutter - 3 * Metrics.cardPadding - 150
                let fits = whole.summary.width + Metrics.cardPadding + group <= room
                let at = "at \(width) pt\(building ? ", building" : "")"
                if width == PaneFit.defaultWidths[0] && !building {
                    XCTAssertTrue(fits, "premise: the default window has room for both, \(room) pt")
                }
                if fits {
                    XCTAssertEqual(shown.button.midY, shown.summary.midY, accuracy: 6,
                                   "beside the account's line \(at): \(shown.button) by \(shown.summary)")
                    XCTAssertGreaterThan(shown.button.minX, shown.summary.maxX, "after the account's line \(at)")
                    if building, let waitShown = shown.wait {
                        XCTAssertEqual(waitShown.midY, shown.summary.midY, accuracy: 6, "the wait beside it too \(at)")
                    }
                } else {
                    XCTAssertGreaterThanOrEqual(shown.button.minY, shown.detail.maxY - 0.5,
                                                "under the value \(at): \(shown.button) under \(shown.detail)")
                }
                XCTAssertGreaterThanOrEqual(shown.button.width, whole.button.width - 0.5, "\(label) whole \(at)")
                takeDown(box)
            }
        }
    }

    /// App Store: "Signed in · name@example.com" with Sign in again… and Sign
    /// out, and "Decrypt downloads · set up" with Set up again…; versions on
    /// the tooltips.
    func test_the_app_store_rows_say_signed_in_and_decrypt_downloads() async throws {
        let (box, _) = try await page(account: .paid)
        let all = try nodes(box)
        let shown = texts(all)
        // D§6.3's lines, the dot included.
        for text in ["Signed in · name@example.com", "Decrypt downloads · set up"] {
            XCTAssertTrue(shown.contains(text), "\(text): \(shown)")
        }
        let names = buttons(all).map(\.name)
        for name in ["Sign in again…", "Sign out", "Set up again…"] {
            XCTAssertTrue(names.contains(name), "\(name): \(names)")
        }
        XCTAssertFalse(shown.contains { $0.contains("2.8.0") }, "the version is on the tooltip: \(shown)")
    }

    /// Builds: the default device, and "3 per app version; older builds move
    /// to the Trash" (the stepper's number, then the note).
    func test_builds_says_how_many_archived_builds_are_kept_per_app_version() async throws {
        let (box, _) = try await page(account: .paid)
        let shown = texts(try nodes(box))
        XCTAssertTrue(shown.contains("DEFAULT DEVICE") && shown.contains("ARCHIVED BUILDS KEPT"), "\(shown)")
        XCTAssertTrue(shown.contains("3") && shown.contains("per app version; older builds move to the Trash"),
                      "\(shown)")
    }

    /// Updates: D§6.3's captions on the page, its tooltips on the switches,
    /// word for word.
    func test_updates_say_d63s_captions_and_tooltips() async throws {
        let (box, _) = try await page(account: .paid)
        let all = try nodes(box)
        let shown = texts(all)
        for caption in [
            "Daily, from GitHub. Sends nothing that identifies you or this Mac.",
            "Graft verifies the update's signature and notarization, then installs it when you quit. "
                + "The previous version moves to the Trash.",
            "Daily and after changes. Sends bundle IDs to Apple and tweak IDs to canister.me, never "
                + "your Apple ID or a Mac ID.",
        ] {
            XCTAssertTrue(shown.contains(caption), "\(caption): \(shown)")
        }
        let switches = all.filter { $0.role == kAXCheckBoxRole }
        func help(_ title: String) -> String? { switches.first { $0.name == title }?.help }
        XCTAssertEqual(help("Check for Graft updates automatically"),
                       "Help › Check for Updates… checks immediately, whether this is on or off.")
        XCTAssertEqual(help("Download and install updates automatically"),
                       "Or immediately with Restart to Update. When this is off, Update Graft in the banner "
                       + "does this on request.")
        XCTAssertTrue(help("Check apps for updates automatically")?.hasSuffix("at most every 10 minutes.") == true,
                      "\(switches.map(\.name))")
        XCTAssertTrue(buttons(all).map(\.name).contains("Check for updates now"))
    }

    /// Other: Apple TV, Jailbreak dumping and Folders (the command-line
    /// tool's row is a release build's, `CommandLineToolTests`), and Show
    /// paths lists the folders, IPAs by the sidebar's name.
    func test_other_holds_the_rare_rows_and_show_paths() async throws {
        let (box, _) = try await page(account: .paid)
        var all = try nodes(box)
        let shown = texts(all)
        guard let other = shown.firstIndex(of: "OTHER") else { return XCTFail("no Other: \(shown)") }
        let rest = Array(shown[other...])
        for label in ["APPLE TV", "JAILBREAK DUMPING", "FOLDERS"] {
            XCTAssertTrue(rest.contains(label), "\(label) isn't under Other: \(rest)")
        }
        XCTAssertTrue(rest.contains(AppleTVSettingsSection.note) && rest.contains(JailbreakDumpingSection.note),
                      "\(rest)")
        XCTAssertFalse(shown.contains("/x/ipas"), "the paths wait for Show paths: \(shown)")
        try clickButton(named: "Show paths", in: box.window)
        settle(box)
        all = try nodes(box)
        let paths = texts(all)
        XCTAssertTrue(paths.contains("/x/ipas") && paths.contains(SidebarView.IPAsName.uppercased()), "\(paths)")
        XCTAssertEqual(SettingsView.entries(SettingsPaths(
            configDir: "C", cacheDir: "I", builtDir: "B", stateDir: "S", tweaksDir: "T"
        )).map(\.label), ["Config", "Tweaks", SidebarView.IPAsName, "Built IPAs", "State"])
        // The footer: the versions, and the links, with no Version title.
        XCTAssertTrue(paths.contains { $0.hasSuffix("command-line tool 2.7") }, "\(paths)")
    }

    func test_checks_never_run_say_what_to_click() {
        XCTAssertEqual(SettingsView.checksLine(ok: 0, fail: 0, waiting: 0),
                       "Click Check again to check this Mac and your devices.")
        XCTAssertEqual(SettingsView.checksLine(ok: 8, fail: 0, waiting: 0), "✓ All 8 checks pass")
        XCTAssertEqual(SettingsView.checksLine(ok: 1, fail: 0, waiting: 0), "✓ 1 check passes")
        XCTAssertEqual(SettingsView.checksLine(ok: 6, fail: 1, waiting: 1), "6 of 8 checks pass",
                       "a row waiting for the person isn't a pass")
    }

    /// D§6.3's Updates copy, word for word, and Builds' note after the
    /// stepper's number.
    func test_the_copy_is_d63s() {
        XCTAssertEqual(UpdatesSection.note, "Daily, from GitHub. Sends nothing that identifies you or this Mac.")
        XCTAssertEqual(UpdatesSection.toggleHelp,
                       "Help › Check for Updates… checks immediately, whether this is on or off.")
        XCTAssertEqual(UpdatesSection.installNote,
                       "Graft verifies the update's signature and notarization, then installs it when you quit. "
                       + "The previous version moves to the Trash.")
        XCTAssertEqual(UpdatesSection.installHelp,
                       "Or immediately with Restart to Update. When this is off, Update Graft in the banner "
                       + "does this on request.")
        XCTAssertEqual(AppUpdatesToggle.title, "Check apps for updates automatically")
        XCTAssertEqual(AppUpdatesToggle.note,
                       "Daily and after changes. Sends bundle IDs to Apple and tweak IDs to canister.me, never "
                       + "your Apple ID or a Mac ID.")
        XCTAssertEqual(AppUpdatesToggle.help,
                       "Once a day; after each download, build, tweak update, update or change to an app's "
                       + "options or tweaks; and when Graft finds a device that an update waits for, at most "
                       + "every 10 minutes.")
        XCTAssertEqual(SettingsView.keepCount(3) + " "
                       + SettingsView.archiveKeepNote(parseError: nil, archiveKeep: 3).text,
                       "3 per app version; older builds move to the Trash")
        XCTAssertEqual(PaidOnly.settings, "Needs a paid Apple Developer account.")
        XCTAssertEqual(AccountMode.free.summary, "Free Apple ID")
        XCTAssertEqual(AccountMode.free.detail,
                       "iPhone and iPad apps run in LiveContainer, which signs each one as you import it. "
                       + "Apple TV apps sign through your own Xcode.")
        XCTAssertNil(AccountMode.paid.detail)
        XCTAssertEqual(AppStoreConnectSection.keyLine(AppStoreConnectSummary(
            keyId: "ABC123", issuerId: "69a6de7a-0000", keyFile: nil, keyFileExists: true)), "ABC123 · issuer 69a6…")
        XCTAssertEqual(AppStoreConnectSection.resultLine(.connected(devices: 3))?.text,
                       "✓ Connected. 3 iOS devices in App Store Connect.")
        XCTAssertEqual(AppStoreConnectSection.removeMessage(account: .free),
                       "A free Apple ID doesn't use the key, so builds don't change. The .p8 file stays in your "
                       + "config folder.")
        XCTAssertEqual(SettingsView.parseErrorLines("x").detail,
                       "Correct config.yaml in a text editor, then reopen Settings. Until it parses, nothing here "
                       + "can be saved, the settings below show as unset, and Folders shows the defaults.")
        XCTAssertEqual(SettingsView.versionLine(app: "2.7", cli: nil, hasSettings: true),
                       "Graft 2.7 · command-line tool: version not reported")
    }

    /// Review focus 2: on a free Apple ID the paid-only rows — certificate,
    /// profile, Team ID, App Store Connect key and Apple TV — are present
    /// and disabled, "Needs a paid Apple Developer account." says why once,
    /// and there's no App Store Connect form. The tvOS profile isn't shown:
    /// Xcode makes a free Apple ID's Apple TV profiles (spec §5.2's
    /// 2026-12-18 amendment).
    func test_free_account_shows_paid_rows_greyed_with_one_reason() async throws {
        let (box, _) = try await page(account: .free)
        let all = try nodes(box)
        let shown = texts(all)
        XCTAssertEqual(shown.filter { $0 == "Needs a paid Apple Developer account." }.count, 1, "\(shown)")
        XCTAssertTrue(shown.contains(AccountMode.free.summary), "\(shown)")
        XCTAssertTrue(shown.contains(try XCTUnwrap(AccountMode.free.detail)), "\(shown)")
        XCTAssertTrue(buttons(all).map(\.name).contains("Add a paid account…"))
        for label in ["CERTIFICATE (.P12)", "PROFILE", "TEAM ID", "APP STORE CONNECT KEY", "APPLE TV"] {
            XCTAssertTrue(shown.contains(label), "\(label) is hidden: \(shown)")
        }
        XCTAssertFalse(shown.contains { $0.caseInsensitiveCompare("tvOS profile") == .orderedSame },
                       "a free Apple ID's tvOS profile: \(shown)")
        let fields = all.filter { $0.role == kAXTextFieldRole }
        XCTAssertTrue(Set(fields.compactMap { $0.value as? String })
            .isSuperset(of: ["/signing/dev.p12", "/signing/dev.mobileprovision", "ABCDE12345"]), "\(fields.map(\.value))")
        XCTAssertEqual(fields.count, 3, "the three signing fields, and no tvOS profile, Key ID or Issuer ID")
        XCTAssertTrue(fields.allSatisfy { $0.enabled == false }, "\(fields.map(\.enabled))")
        for name in ["Add key…", AppleTVSettingsSection.addLabel] {
            let button = try XCTUnwrap(buttons(all).first { $0.name == name }, "\(name) is hidden")
            XCTAssertEqual(button.enabled, false, "\(name) is live on a free Apple ID")
            XCTAssertEqual(button.help, PaidOnly.settings)
        }
        XCTAssertFalse(shown.contains("KEY ID"), "no App Store Connect form: \(shown)")
        XCTAssertFalse(buttons(all).map(\.name).contains("Save and test"))
        // Account and signing's Revert and Save, disabled with the reason as
        // its own tooltip. The Apple TV row's go with its tvOS profile.
        let pairs = buttons(all).filter { ["Revert", "Save"].contains($0.name) }
        XCTAssertEqual(pairs.map(\.name).sorted(), ["Revert", "Save"], "\(buttons(all).map(\.name))")
        for button in pairs {
            XCTAssertEqual(button.enabled, false, "\(button.name) is live on a free Apple ID")
            XCTAssertEqual(button.help, PaidOnly.settings, "\(button.name)'s tooltip")
        }
        XCTAssertFalse(shown.contains { $0.hasPrefix("Signing is only used") || $0.hasPrefix("An App Store Connect key is only used") || $0 == "Not needed with a free Apple ID." },
                       "the separate refusals: \(shown)")
    }
}

// MARK: - Settings that apply at once, and Save and Revert under the typed fields

/// Change a Settings picker or the stepper as its selection does, through
/// `SettingsView.appliedAtOnce`, without opening a menu. One test per
/// picker opens the real menu (`chooseInPicker`); the rest change it this
/// way.
@MainActor
func pickAtOnce(_ settings: SettingsStore, _ devices: DevicesStore, _ value: SettingsStore.AtOnce) {
    switch value {
    case let .defaultDevice(udid):
        SettingsView.appliedAtOnce(settings, devices, shown: { settings.shownDefaultDevice },
                                   as: { .defaultDevice($0) }).wrappedValue = udid
    case let .archiveKeep(keep):
        SettingsView.appliedAtOnce(settings, devices, shown: { settings.shownArchiveKeep },
                                   as: { .archiveKeep($0) }).wrappedValue = keep
    case let .defaultTV(udid):
        SettingsView.appliedAtOnce(settings, devices, shown: { settings.shownDefaultTV },
                                   as: { .defaultTV($0) }).wrappedValue = udid
    }
}

/// Choose `title` in the one SwiftUI picker `isIt` picks out, as a person
/// does: open its menu, choose the item. `landed` says the picker took it.
/// `roles` widens it to another control that opens a menu, such as the app
/// page's Change menu (`kAXMenuButtonRole`): its item is chosen the same way.
///
/// On macOS 27 SwiftUI draws a menu picker itself, with no `NSPopUpButton`
/// under it and no menu items among its accessibility children (measured
/// 2026-12-10). So the picker is opened as VoiceOver opens it, with `AXPress`
/// on its pop-up button node: its menu's `didBeginTrackingNotification`
/// comes on the main thread, with the items, before the tracking loop runs.
/// There the item is performed, as a click on it does, and an Escape posted
/// to this app's own event queue ends the tracking (measured: the choice
/// holds). Where SwiftUI uses an `NSPopUpButton`, its item is performed
/// directly.
///
/// One menu, closed within seconds whenever it opens, until the test ends.
/// The observer, the timer and the guard thread stay armed until the test's
/// teardown block runs, not only while the press settles: a menu that begins
/// tracking after that is escaped too, with nothing chosen, and the teardown
/// fails the test. A timer on the main run loop, in its common and tracking
/// modes, cancels a menu still tracking 2 s after it began, and fails the
/// test; the teardown cancels one too; and, last, a thread that touches
/// nothing of AppKit's stops the test host once a menu has tracked for 10 s.
/// A menu counts as closed once its `didEndTrackingNotification` comes, or
/// the main run loop is out of its tracking mode. So no menu the helper
/// opens, however late it begins tracking, stays on screen for more than a
/// few seconds or holds a test to XCTest's own time limit.
@MainActor
func chooseInPicker(_ title: String, in box: Hosted, test: XCTestCase,
                    roles: Set<String> = [kAXPopUpButtonRole],
                    picker isIt: (AccessibilityTree.Node) -> Bool,
                    file: StaticString = #filePath, line: UInt = #line, landed: () -> Bool) {
    func all(_ view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { all($0) }
    }
    func titles(_ menu: NSMenu?) -> [String] {
        (menu?.items ?? []).map { item in
            (item.title.isEmpty ? item.attributedTitle?.string ?? "" : item.title).trimmingCharacters(in: .whitespaces)
        }
    }
    // An AppKit pop-up button, where SwiftUI uses one.
    for popup in all(box.window.contentView).compactMap({ $0 as? NSPopUpButton }) {
        if let menu = popup.menu, titles(menu).firstIndex(of: title) == nil {
            menu.delegate?.menuNeedsUpdate?(menu)
        }
        guard let at = titles(popup.menu).firstIndex(of: title) else { continue }
        popup.menu?.performActionForItem(at: at)
        settle(box, seconds: 0.2)
        if !landed() {
            popup.selectItem(at: at)
            _ = popup.sendAction(popup.action, to: popup.target)
            settle(box, seconds: 0.2)
        }
        return
    }
    let nodes = (try? AccessibilityTree.nodes(in: box.window)) ?? []
    let pickers = nodes.filter { roles.contains($0.role) }
    let matching = pickers.filter(isIt)
    guard matching.count == 1, let picker = matching.first else {
        XCTFail("\(matching.count) pickers match, of \(pickers.map { $0.value as? String ?? $0.name })",
                file: file, line: line)
        return
    }
    /// What the guards share, read on the guard thread too.
    final class Opened: @unchecked Sendable {
        var menu: NSMenu?
        var offered: [String]?
        var chose: (menu: NSMenu, index: Int)?
        /// When the menu began tracking, and whether it has ended.
        var began: Date?
        var ended = false
        /// The press has settled: a menu that begins after it is late.
        var settled = false
        var late = false
        /// The teardown has run: the guards stand down.
        var done = false
        var canceled = false
        var observers: [NSObjectProtocol] = []
        var timer: Timer?
    }
    func escape() {
        for type: NSEvent.EventType in [.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                            windowNumber: 0, context: nil, characters: "\u{1b}",
                                            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }
    let opened = Opened()
    /// Whether the main run loop is in the mode a menu tracks in. Safe off
    /// the main thread: a CFRunLoop call.
    @Sendable func mainLoopTracks() -> Bool {
        let mode = CFRunLoopCopyCurrentMode(CFRunLoopGetMain()).map { $0.rawValue as String }
        return mode == RunLoop.Mode.eventTracking.rawValue
    }
    /// The menu began tracking and hasn't ended.
    @Sendable func stillOpen() -> Bool {
        opened.began != nil && !opened.ended && mainLoopTracks()
    }
    test.addTeardownBlock {
        await MainActor.run {
            opened.done = true
            opened.timer?.invalidate()
            opened.observers.forEach { NotificationCenter.default.removeObserver($0) }
            if stillOpen() { opened.menu?.cancelTrackingWithoutAnimation() }
            if opened.late {
                XCTFail("a menu began tracking after chooseInPicker's press had settled, offering "
                        + "\(opened.offered ?? []): it was escaped, with nothing chosen"
                        + (opened.canceled ? ", and the guard canceled it after 2 s" : ""), file: file, line: line)
            }
        }
    }
    opened.observers.append(NotificationCenter.default.addObserver(
        forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
    ) { note in
        guard opened.offered == nil, let menu = note.object as? NSMenu else { return }
        MainActor.assumeIsolated {
            opened.menu = menu
            opened.began = Date()
            let offered = titles(menu)
            opened.offered = offered
            if opened.settled {
                opened.late = true
                print("chooseInPicker: a menu began tracking after the press had settled, offering \(offered): "
                      + "escaping it, with nothing chosen")
            } else {
                print("chooseInPicker: a menu began tracking, offering \(offered)")
                if let at = offered.firstIndex(of: title) {
                    opened.chose = (menu, at)
                    menu.performActionForItem(at: at)
                }
            }
            escape()
        }
    })
    opened.observers.append(NotificationCenter.default.addObserver(
        forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil
    ) { note in
        MainActor.assumeIsolated {
            guard let menu = note.object as? NSMenu, menu === opened.menu else { return }
            opened.ended = true
        }
    })
    let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
        MainActor.assumeIsolated {
            guard !opened.done, let menu = opened.menu, let began = opened.began, stillOpen(),
                  Date().timeIntervalSince(began) >= 2 else { return }
            opened.canceled = true
            menu.cancelTrackingWithoutAnimation()
        }
    }
    opened.timer = timer
    for mode: RunLoop.Mode in [.common, .eventTracking, .modalPanel, .default] {
        RunLoop.main.add(timer, forMode: mode)
    }
    // The last resort, off the main thread a stuck menu holds.
    let guardThread = Thread {
        while !opened.done {
            Thread.sleep(forTimeInterval: 0.5)
            if !opened.done, let began = opened.began, stillOpen(), Date().timeIntervalSince(began) > 10 {
                fatalError("chooseInPicker: a menu opened for \(title) stayed open for 10 s "
                           + "(offered: \(opened.offered.map { "\($0)" } ?? "?"))")
            }
        }
    }
    guardThread.start()
    func activity() -> String {
        "active \(NSApp.isActive), frontmost app is the test host "
            + "\(NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid())"
    }
    print("chooseInPicker: opening \(picker.value as? String ?? picker.name) for \(title); before: \(activity())")
    _ = AXUIElementPerformAction(picker.element, kAXPressAction as CFString)
    settle(box, seconds: 0.5)
    opened.settled = true
    print("chooseInPicker: after: \(activity())")
    if opened.canceled {
        XCTFail("the menu didn't close on Escape: the guard canceled its tracking after 2 s", file: file, line: line)
    }
    guard let (menu, at) = opened.chose else {
        XCTFail("the picker's menu doesn't offer \(title): \(opened.offered.map { "\($0)" } ?? "no menu began tracking")",
                file: file, line: line)
        return
    }
    if !landed() {
        // Chosen while it tracked and not taken: once more, closed.
        menu.performActionForItem(at: at)
        settle(box, seconds: 0.2)
    }
}

/// Settings that apply at once (D§6.3), on the page: Default device, Archived
/// builds kept and Default Apple TV write the moment they change, with no
/// Save; a refused write says why under its control and the control shows
/// what's saved; a newer pick lands after one in flight. The typed fields
/// keep Revert and Save, right under them. Against `SettingsStandIn`, which
/// keeps what each write wrote, so a fresh read says what's saved.
@MainActor
final class SettingsAppliesAtOnceTests: XCTestCase {
    private typealias Node = AccessibilityTree.Node
    private static let pad = SettingsStandIn.pad
    private static let phone = SettingsStandIn.phone

    /// Every group title and row label the page draws here, so a part ends
    /// where the next one begins.
    private static let sectionTitles = [
        SettingsView.checksTitle, SettingsView.accountTitle, "App Store", SettingsView.buildsTitle,
        SettingsView.otherTitle, AppleTVSettingsSection.sectionTitle, JailbreakDumpingSection.sectionTitle,
        SettingsView.foldersLabel,
    ]

    /// The page's device list, for `pick(_:_:in:)`.
    private var devices: DevicesStore?

    override func setUp() async throws {
        try AccessibilityTree.requireServed()
    }

    /// Change a picker as its selection does, with no menu
    /// (`pickAtOnce`), and let the page take it.
    private func pick(_ settings: SettingsStore, _ value: SettingsStore.AtOnce, in box: Hosted) throws {
        let devices = try XCTUnwrap(self.devices, "no device list")
        pickAtOnce(settings, devices, value)
        settle(box, seconds: 0.2)
    }

    /// The page as `ContentView` shows it on a paid account, over stores
    /// that have each read once, in a window taller than every section.
    private func page(_ cli: SettingsStandIn) async throws -> (box: Hosted, settings: SettingsStore) {
        let settings = SettingsStore(runner: cli.runner)
        settings.announce = { _ in }
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        self.devices = devices
        let view = SettingsView(
            store: settings, devicesStore: devices,
            appStore: AppStoreStore(runner: cli.runner, shell: NoAdminShell()), account: .paid,
            onAddAppleTV: {}
        )
        .defaultAppStorage(throwawayDefaults("SettingsAppliesAtOnceTests"))
        let box = hosted(view, size: NSSize(width: 1000, height: 2600))
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box)
        return (box, settings)
    }

    /// Pump the page until `condition` holds, or 8 s pass.
    private func eventually(_ box: Hosted, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            settle(box, seconds: 0.05)
        }
        settle(box, seconds: 0.1)
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// One step up on the page's one stepper: VoiceOver's increment, else
    /// the stepper's own action. `landed` says it stepped.
    private func stepUp(in box: Hosted, landed: () -> Bool) throws {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        if let stepper = nodes.first(where: { $0.role == kAXIncrementorRole }) {
            _ = AXUIElementPerformAction(stepper.element, kAXIncrementAction as CFString)
            settle(box, seconds: 0.2)
            if landed() { return }
        }
        let found = views(NSStepper.self, in: box.window.contentView).first
        let stepper = try XCTUnwrap(found, "no stepper on the page")
        stepper.integerValue += 1
        _ = stepper.sendAction(stepper.action, to: stepper.target)
        settle(box, seconds: 0.2)
    }

    /// Type `text` over what the field showing `value` holds, then leave it.
    private func type(_ text: String, intoFieldShowing value: String, in box: Hosted) throws {
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
        }
        let found = box.window.contentView.flatMap(fields(in:))?.first { $0.isEditable && $0.stringValue == value }
        let field = try XCTUnwrap(found, "no field showing \(value)")
        XCTAssertTrue(box.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "no field editor")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(box, seconds: 0.1)
        _ = box.window.makeFirstResponder(nil)
        settle(box, seconds: 0.1)
    }

    /// Click `node` through the window's own event pipeline.
    private func press(_ node: Node, in box: Hosted) throws {
        let onScreen = try frame(node)
        let window = box.window
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        click(at: NSPoint(x: onScreen.midX - window.frame.minX,
                          y: (primaryHeight - onScreen.midY) - window.frame.minY), in: window)
    }

    /// A node's frame on screen, top-left based.
    private func frame(_ node: Node) throws -> CGRect {
        let found = AccessibilityTree.frame(of: node)
        return try XCTUnwrap(found, "\(node.role) \(node.name) has no frame")
    }

    /// The static text reading `text`, in any case (labels draw in capitals).
    private func label(_ text: String, in nodes: [Node]) throws -> Node {
        let found = nodes.first {
            $0.role == kAXStaticTextRole && (($0.value as? String) ?? "").caseInsensitiveCompare(text) == .orderedSame
        }
        return try XCTUnwrap(found, "no \(text)")
    }

    /// The text field showing `value`.
    private func field(showing value: String, in nodes: [Node]) throws -> Node {
        let found = nodes.first { $0.role == kAXTextFieldRole && ($0.value as? String) == value }
        return try XCTUnwrap(found, "no field showing \(value)")
    }

    /// The stretch of the page the section titled `title` takes, top to
    /// bottom: from half a group gap above its title to as far above the
    /// next one's.
    private func section(_ title: String, in nodes: [Node]) throws -> Range<CGFloat> {
        let titles: [(title: String, top: CGFloat)] = try nodes.filter { $0.role == kAXStaticTextRole }
            .compactMap { node -> (title: String, top: CGFloat)? in
                guard let text = node.value as? String,
                      let title = Self.sectionTitles.first(where: { $0.caseInsensitiveCompare(text) == .orderedSame })
                else { return nil }
                return (title, try frame(node).minY)
            }
        let found = titles.first { $0.title == title }?.top
        let top = try XCTUnwrap(found, "no section titled \(title) among \(titles.map(\.title))")
        let next = titles.map(\.top).filter { $0 > top }.min() ?? .infinity
        let slack = Metrics.groupGap / 2
        return (top - slack)..<(next - slack)
    }

    /// Each place a static text reading `text` is drawn, once: a selectable
    /// text can come up as two nodes over one another. A node there with a
    /// tooltip stands for the place when one has it.
    private func placed(_ text: String, in nodes: [Node]) throws -> [(node: Node, frame: CGRect)] {
        var seen: [(node: Node, frame: CGRect)] = []
        for node in nodes where node.role == kAXStaticTextRole && (node.value as? String) == text {
            let here = try frame(node)
            if let at = seen.firstIndex(where: { $0.frame.intersects(here) }) {
                if seen[at].node.help == nil, node.help != nil { seen[at] = (node, here) }
            } else {
                seen.append((node, here))
            }
        }
        return seen
    }

    /// The pickers whose middle lies in `range`, with their frames.
    private func popUps(in range: Range<CGFloat>, _ nodes: [Node]) throws -> [(node: Node, frame: CGRect)] {
        try nodes.filter { $0.role == kAXPopUpButtonRole }
            .map { (node: $0, frame: try frame($0)) }
            .filter { range.contains($0.frame.midY) }
    }

    /// The buttons named Save or Revert whose middle lies between `top` and
    /// `bottom`, with their frames.
    private func pair(between top: CGFloat, and bottom: CGFloat,
                      in nodes: [Node]) throws -> [(node: Node, frame: CGRect)] {
        try nodes.filter { $0.role == kAXButtonRole && ["Save", "Revert"].contains($0.name) }
            .map { (node: $0, frame: try frame($0)) }
            .filter { $0.frame.midY > top && $0.frame.midY < bottom }
    }

    /// The numbers drawn in `range`: the stepper's count, as text or as the
    /// stepper's own value.
    private func numbers(in range: Range<CGFloat>, _ nodes: [Node]) throws -> [String] {
        func number(_ node: Node) -> String? {
            let text = (node.value as? String) ?? (node.value as? NSNumber)?.stringValue ?? ""
            return !text.isEmpty && text.allSatisfy(\.isNumber) ? text : nil
        }
        return try nodes.filter { [kAXStaticTextRole, kAXIncrementorRole].contains($0.role) && number($0) != nil }
            .filter { range.contains(try frame($0).midY) }
            .compactMap(number)
    }

    // MARK: Applied at once

    func test_the_default_device_applies_when_picked_with_no_save() async throws {
        let cli = try SettingsStandIn(test: self)
        let (box, settings) = try await page(cli)
        XCTAssertEqual(cli.scans, 1, "premise: the page's own listing")

        // The Default device picker's one real menu.
        let buildsArea = try section(SettingsView.buildsTitle, in: try AccessibilityTree.nodes(in: box.window))
        chooseInPicker("iPad mini", in: box, test: self, picker: { node in
            AccessibilityTree.frame(of: node).map { buildsArea.contains($0.midY) } ?? false
        }) {
            !cli.writes().isEmpty || settings.wanted[.defaultDevice] != nil
        }
        try await eventually(box) { !settings.isApplying && cli.scans == 2 }

        XCTAssertEqual(cli.writes(), ["--json --set-settings --default-device \(Self.pad)"],
                       "the write Save made for it, with no Save")
        XCTAssertEqual(settings.settings?.defaultDeviceUDID, Self.pad)
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.defaultDeviceUDID, Self.pad, "a fresh read doesn't have it: it isn't saved")
        XCTAssertEqual(cli.scans, 2, "the device list isn't read again for the new default")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let builds = try section(SettingsView.buildsTitle, in: nodes)
        let pickers = try popUps(in: builds, nodes)
        XCTAssertEqual(pickers.map { $0.node.value as? String }, ["iPad mini"], "the picker shows what's saved")
        let saves = nodes.filter { $0.role == kAXButtonRole && $0.name == "Save" }
        XCTAssertTrue(saves.allSatisfy { $0.enabled == false }, "a Save lit up for the pick: \(saves.map(\.enabled))")
    }

    func test_archived_builds_kept_applies_when_stepped_with_no_save() async throws {
        let cli = try SettingsStandIn(test: self)
        let (box, settings) = try await page(cli)
        XCTAssertEqual(settings.shownArchiveKeep, 3, "premise")

        try stepUp(in: box) { settings.shownArchiveKeep == 4 }
        try await eventually(box) { !settings.isApplying && settings.settings?.archiveKeep == 4 }

        XCTAssertEqual(cli.writes(), ["--json --set-settings --archive-keep 4"], "the write Save made for it")
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.archiveKeep, 4, "a fresh read doesn't have it: it isn't saved")
        XCTAssertEqual(cli.scans, 1, "a step spent a device scan")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let builds = try section(SettingsView.buildsTitle, in: nodes)
        let shown = try numbers(in: builds, nodes)
        XCTAssertTrue(shown.contains("4"), "the stepper doesn't say 4: \(shown)")
        XCTAssertFalse(shown.contains("3"), "the stepper still says 3: \(shown)")
    }

    /// Steps that come while a write is held are written once, at their
    /// last: no debounce, and the last value lands.
    func test_steps_during_a_held_write_land_their_last_value() async throws {
        let cli = try SettingsStandIn(test: self)
        let (box, settings) = try await page(cli)
        cli.hold(true)
        try stepUp(in: box) { settings.shownArchiveKeep == 4 }
        try await eventually(box) { cli.writes().count == 1 }
        for keep in 5...7 {
            try stepUp(in: box) { settings.shownArchiveKeep == keep }
        }
        XCTAssertEqual(settings.shownArchiveKeep, 7, "the stepper stopped taking steps while its write ran")
        cli.hold(false)
        try await eventually(box) { !settings.isApplying }

        XCTAssertEqual(cli.writes(), ["--json --set-settings --archive-keep 4", "--json --set-settings --archive-keep 7"])
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.archiveKeep, 7, "the last step isn't what's saved")
    }

    /// A refused pick says why, in Save's words, on a line under the
    /// picker, and the picker goes back to the saved device. The next pick
    /// clears the line.
    func test_a_refused_pick_says_why_under_the_picker_and_shows_the_saved_device() async throws {
        let cli = try SettingsStandIn(test: self, device: Self.phone)
        let (box, settings) = try await page(cli)
        cli.refuse(true)

        try pick(settings, .defaultDevice(Self.pad), in: box)
        try await eventually(box) { !settings.isApplying && settings.atOnceFailure[.defaultDevice] != nil }

        let words = CLIError.exited(doing: "Save settings", code: 2,
                                    stderr: "error: \(SettingsStandIn.refusal)\n").localizedDescription
        XCTAssertEqual(words, SettingsStandIn.shownRefusal, "premise: Save's words for this refusal")
        var nodes = try AccessibilityTree.nodes(in: box.window)
        let lines = try placed(words, in: nodes)
        XCTAssertEqual(lines.count, 1, "no line says why, or more than one: \(lines.map { $0.frame })")
        let line = try XCTUnwrap(lines.first?.node)
        XCTAssertEqual(line.help, words, "its tooltip is the whole line")
        let lineFrame = try XCTUnwrap(lines.first?.frame)
        let builds = try section(SettingsView.buildsTitle, in: nodes)
        let pickers = try popUps(in: builds, nodes)
        let picker = try XCTUnwrap(pickers.first, "no Default device picker")
        let nextRow = try frame(label("Archived builds kept", in: nodes))
        XCTAssertGreaterThanOrEqual(lineFrame.minY, picker.frame.maxY - 1, "the line isn't under the picker")
        XCTAssertLessThanOrEqual(lineFrame.maxY, nextRow.minY + 1, "the line isn't above the next row")
        XCTAssertGreaterThanOrEqual(lineFrame.minX, picker.frame.minX - 1, "the line isn't in the picker's column")
        XCTAssertEqual(picker.node.value as? String, "iPhone 15 Pro", "the picker pretends the pick was saved")
        XCTAssertNil(settings.lastError, "an alert over the page as well as the line")
        XCTAssertNil(box.window.attachedSheet)
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.defaultDeviceUDID, Self.phone, "premise: nothing was written")

        cli.refuse(false)
        try pick(settings, .defaultDevice(Self.pad), in: box)
        try await eventually(box) { !settings.isApplying && settings.settings?.defaultDeviceUDID == Self.pad }
        nodes = try AccessibilityTree.nodes(in: box.window)
        let left = try placed(words, in: nodes)
        XCTAssertTrue(left.isEmpty, "the line outlived the pick that worked")
    }

    /// The same line under the stepper, which goes back to the saved count.
    func test_a_refused_step_says_why_under_the_stepper_and_shows_the_saved_count() async throws {
        let cli = try SettingsStandIn(test: self)
        let (box, settings) = try await page(cli)
        cli.refuse(true)

        try stepUp(in: box) { settings.shownArchiveKeep == 4 || !cli.writes().isEmpty }
        try await eventually(box) { !settings.isApplying && settings.atOnceFailure[.archiveKeep] != nil }

        let nodes = try AccessibilityTree.nodes(in: box.window)
        let lines = try placed(SettingsStandIn.shownRefusal, in: nodes)
        XCTAssertEqual(lines.count, 1, "no line says why, or more than one: \(lines.map { $0.frame })")
        let lineFrame = try XCTUnwrap(lines.first?.frame)
        XCTAssertEqual(lines.first?.node.help, SettingsStandIn.shownRefusal, "its tooltip is the whole line")
        let row = try frame(label("Archived builds kept", in: nodes))
        let builds = try section(SettingsView.buildsTitle, in: nodes)
        XCTAssertGreaterThan(lineFrame.minY, row.maxY - 1, "the line isn't under the stepper's row")
        XCTAssertTrue(builds.contains(lineFrame.midY), "the line isn't in Builds")
        let counts = try numbers(in: builds, nodes)
        XCTAssertTrue(counts.contains("3"), "the stepper doesn't show the saved 3: \(counts)")
        XCTAssertFalse(counts.contains("4"), "the stepper pretends the step was saved: \(counts)")
        XCTAssertEqual(settings.shownArchiveKeep, 3)
    }

    /// The stand-in holds the first write. The picker stays usable and
    /// shows the pick while it's written; a newer pick shows at once and
    /// lands after it, so the newer one is what's saved.
    func test_a_newer_pick_supersedes_one_in_flight() async throws {
        let cli = try SettingsStandIn(test: self)
        let (box, settings) = try await page(cli)
        cli.hold(true)
        try pick(settings, .defaultDevice(Self.pad), in: box)
        try await eventually(box) { cli.writes().count == 1 }

        var nodes = try AccessibilityTree.nodes(in: box.window)
        var pickers = try popUps(in: try section(SettingsView.buildsTitle, in: nodes), nodes)
        XCTAssertEqual(pickers.map { $0.node.value as? String }, ["iPad mini"], "the pick doesn't show while it's written")
        XCTAssertNotEqual(pickers.first?.node.enabled, false, "the picker isn't usable while its write runs")
        try pick(settings, .defaultDevice(Self.phone), in: box)
        XCTAssertEqual(cli.writes().count, 1, "a second write ran beside the held one")
        cli.hold(false)
        try await eventually(box) { !settings.isApplying && cli.writes().count == 2 }

        XCTAssertEqual(cli.writes(), ["--json --set-settings --default-device \(Self.pad)",
                                      "--json --set-settings --default-device \(Self.phone)"])
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.defaultDeviceUDID, Self.phone, "the older pick is what's saved")
        nodes = try AccessibilityTree.nodes(in: box.window)
        pickers = try popUps(in: try section(SettingsView.buildsTitle, in: nodes), nodes)
        XCTAssertEqual(pickers.map { $0.node.value as? String }, ["iPhone 15 Pro"])
        XCTAssertNil(settings.atOnceFailure[.defaultDevice])
    }

    // MARK: Revert and Save under the typed fields

    /// Account and signing's pair sits under Team ID, above the App Store
    /// Connect key row; the Apple TV row's under the tvOS profile, above
    /// Jailbreak dumping. Each at the trailing edge, disabled with nothing
    /// to save. No other Save or Revert on the page.
    func test_save_and_revert_sit_under_the_typed_fields() async throws {
        let cli = try SettingsStandIn(test: self)
        let (box, _) = try await page(cli)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let all = nodes.filter { $0.role == kAXButtonRole && ["Save", "Revert"].contains($0.name) }
        XCTAssertEqual(all.count, 4, "a Save and a Revert for each of two groups: \(all.map(\.name))")
        XCTAssertTrue(all.allSatisfy { $0.enabled == false }, "nothing to save: \(all.map(\.enabled))")

        let team = try frame(field(showing: SettingsStandIn.team, in: nodes))
        let key = try frame(label("App Store Connect key", in: nodes))
        let tvos = try frame(field(showing: SettingsStandIn.tvosProfile, in: nodes))
        let jailbreak = try frame(label(JailbreakDumpingSection.sectionTitle, in: nodes))
        let account = try section(SettingsView.accountTitle, in: nodes)
        let appleTVRow = try section(AppleTVSettingsSection.sectionTitle, in: nodes)
        for (name, above, below, part, title) in [
            ("Account and signing", team, key, account, SettingsView.accountTitle),
            ("the Apple TV row", tvos, jailbreak, appleTVRow, AppleTVSettingsSection.sectionTitle),
        ] {
            let found = try pair(between: above.maxY - 1, and: below.minY + 1, in: nodes)
            XCTAssertEqual(found.map { $0.node.name }.sorted(), ["Revert", "Save"], "\(name): not under its last field")
            for (button, frame) in found {
                XCTAssertGreaterThanOrEqual(frame.minY, above.maxY - 1, "\(name)'s \(button.name) overlaps its field")
                XCTAssertLessThanOrEqual(frame.maxY, below.minY + 1, "\(name)'s \(button.name) runs into the next row")
                XCTAssertTrue(part.contains(frame.midY), "\(name)'s \(button.name) isn't in \(title)")
                XCTAssertGreaterThan(frame.minX, above.midX, "\(name)'s \(button.name) isn't at the trailing edge")
                XCTAssertLessThanOrEqual(frame.maxX, above.maxX + 4, "\(name)'s \(button.name) is past the field's edge")
            }
            let save = found.first { $0.node.name == "Save" }?.frame
            let revert = found.first { $0.node.name == "Revert" }?.frame
            XCTAssertLessThan(revert?.minX ?? .infinity, save?.minX ?? -.infinity, "\(name): Revert, then Save")
        }
    }

    /// The colored share of a small prominent button's frame, drawn alone as
    /// the front window's: what a filled button draws in this run, or about
    /// 0 when this run draws none.
    private func prominentFill() throws -> Double {
        let probe = hosted(Button("Save") {}.buttonStyle(.borderedProminent).controlSize(.small).padding(8)
            .environment(\.controlActiveState, .key), width: 220)
        settle(probe, seconds: 0.2)
        defer { takeDown(probe) }
        let nodes = try AccessibilityTree.nodes(in: probe.window)
        let node = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Save" }, "the probe")
        return try AppPageLayoutBTests.coloredShare(of: node, in: probe.window)
    }

    /// Save is the pair's main action: with an edit to save it's the
    /// prominent button, filled, and Revert stays plain; with nothing to
    /// save, Save is plain too, as neither can be clicked. Drawn as the
    /// front window's.
    func test_an_enabled_save_is_the_prominent_button_and_revert_stays_plain() async throws {
        XCTAssertTrue(Swift.type(of: SettingsDraftButtons.saveStyle) == FilledButtonStyle.self, "prominent")
        let cli = try SettingsStandIn(test: self)
        let settings = SettingsStore(runner: cli.runner)
        settings.announce = { _ in }
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        let box = hosted(SettingsDraftButtons(store: settings, group: .signing).padding(8)
            .environment(\.controlActiveState, .key), width: 300)
        settle(box)
        func read() throws -> (save: Double, revert: Double, saveEnabled: Bool?) {
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let save = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Save" }, "no Save")
            let revert = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == "Revert" }, "no Revert")
            let saveFill = try AppPageLayoutBTests.coloredShare(of: save, in: box.window)
            let revertFill = try AppPageLayoutBTests.coloredShare(of: revert, in: box.window)
            return (saveFill, revertFill, save.enabled)
        }
        let before = try read()
        settings.draft.edited.signingTeamId = "TEAM2"
        settle(box)
        let after = try read()
        let probe = try prominentFill()

        XCTAssertEqual(before.saveEnabled, false, "premise: nothing to save")
        XCTAssertEqual(after.saveEnabled, true, "premise: an edit to save")
        guard probe > 0.3 else {
            throw XCTSkip("this run draws a prominent button without the accent (\(probe)), so a fill can't be seen")
        }
        XCTAssertGreaterThan(after.save, 0.3, "an enabled Save is filled: \(after.save)")
        XCTAssertLessThan(after.revert, 0.1, "Revert stays plain: \(after.revert)")
        XCTAssertLessThan(before.save, 0.1, "a Save that can't be clicked is plain: \(before.save)")
    }

    /// An edit lights its own pair only. Revert puts back the saved value;
    /// Save writes the group's edit once, and only it.
    func test_account_and_signings_pair_reverts_and_saves_its_field_once() async throws {
        let cli = try SettingsStandIn(test: self)
        let (box, settings) = try await page(cli)
        try type("TEAM2", intoFieldShowing: SettingsStandIn.team, in: box)

        var nodes = try AccessibilityTree.nodes(in: box.window)
        var team = try frame(field(showing: "TEAM2", in: nodes))
        var key = try frame(label("App Store Connect key", in: nodes))
        var signing = try pair(between: team.maxY - 1, and: key.minY + 1, in: nodes)
        let tvos = try frame(field(showing: SettingsStandIn.tvosProfile, in: nodes))
        let jailbreak = try frame(label(JailbreakDumpingSection.sectionTitle, in: nodes))
        let appleTV = try pair(between: tvos.maxY - 1, and: jailbreak.minY + 1, in: nodes)
        XCTAssertEqual(signing.count, 2, "premise: the pair under Team ID")
        XCTAssertTrue(signing.allSatisfy { $0.node.enabled != false }, "the edit didn't enable its pair")
        XCTAssertEqual(appleTV.count, 2, "premise: the pair under the tvOS profile")
        XCTAssertTrue(appleTV.allSatisfy { $0.node.enabled == false }, "another group's edit enabled the Apple TV row's pair")

        let revert = try XCTUnwrap(signing.first { $0.node.name == "Revert" }?.node)
        try press(revert, in: box)
        settle(box, seconds: 0.2)
        XCTAssertEqual(settings.draft.edited.signingTeamId, SettingsStandIn.team, "Revert didn't put back the saved Team ID")
        nodes = try AccessibilityTree.nodes(in: box.window)
        team = try frame(field(showing: SettingsStandIn.team, in: nodes))
        key = try frame(label("App Store Connect key", in: nodes))
        signing = try pair(between: team.maxY - 1, and: key.minY + 1, in: nodes)
        XCTAssertEqual(signing.count, 2)
        XCTAssertTrue(signing.allSatisfy { $0.node.enabled == false }, "nothing to save after Revert")
        XCTAssertTrue(cli.writes().isEmpty, "Revert wrote something: \(cli.writes())")

        try type("TEAM2", intoFieldShowing: SettingsStandIn.team, in: box)
        nodes = try AccessibilityTree.nodes(in: box.window)
        team = try frame(field(showing: "TEAM2", in: nodes))
        key = try frame(label("App Store Connect key", in: nodes))
        signing = try pair(between: team.maxY - 1, and: key.minY + 1, in: nodes)
        let save = try XCTUnwrap(signing.first { $0.node.name == "Save" }?.node)
        // Held, so the page can be read mid-save: only this group's Save
        // says Saving….
        cli.hold(true)
        try press(save, in: box)
        try await eventually(box) { cli.writes().count == 1 }
        nodes = try AccessibilityTree.nodes(in: box.window)
        let saving = try nodes.filter { $0.role == kAXButtonRole && $0.name == "Saving…" }.map { try frame($0) }
        let stillSave = try nodes.filter { $0.role == kAXButtonRole && $0.name == "Save" }.map { try frame($0) }
        XCTAssertEqual(saving.count, 1, "one Saving…, the group being saved")
        XCTAssertTrue(saving.allSatisfy { $0.minY > team.maxY - 1 && $0.maxY < key.minY + 1 }, "Saving… isn't under Team ID")
        XCTAssertEqual(stillSave.count, 1, "the Apple TV row's Save says Saving… too")
        XCTAssertTrue(stillSave.allSatisfy { $0.minY > tvos.maxY - 1 }, "the Save left isn't the Apple TV row's")
        cli.hold(false)
        try await eventually(box) { !settings.isSaving && settings.settings?.signingTeamId == "TEAM2" }

        XCTAssertEqual(cli.writes(), ["--json --set-settings --signing-team-id TEAM2"], "Save wrote more, or more than once")
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.signingTeamId, "TEAM2")
        nodes = try AccessibilityTree.nodes(in: box.window)
        team = try frame(field(showing: "TEAM2", in: nodes))
        key = try frame(label("App Store Connect key", in: nodes))
        signing = try pair(between: team.maxY - 1, and: key.minY + 1, in: nodes)
        XCTAssertTrue(signing.allSatisfy { $0.node.enabled == false }, "Save stayed enabled after saving")
    }

    /// A refused Save says why on a line under its own pair, in the field
    /// column and above the next row, in the CLI's words, whole in its
    /// tooltip, with no alert. The field keeps what was typed and Save stays
    /// enabled; the next edit clears the line.
    func test_a_refused_save_says_why_under_its_pair() async throws {
        let cli = try SettingsStandIn(test: self)
        let (box, settings) = try await page(cli)
        cli.refuse(true)
        try type("TEAM2", intoFieldShowing: SettingsStandIn.team, in: box)
        var nodes = try AccessibilityTree.nodes(in: box.window)
        let team = try frame(field(showing: "TEAM2", in: nodes))
        var key = try frame(label("App Store Connect key", in: nodes))
        let before = try pair(between: team.maxY - 1, and: key.minY + 1, in: nodes)
        let save = try XCTUnwrap(before.first { $0.node.name == "Save" }?.node)
        try press(save, in: box)
        try await eventually(box) { !settings.isSaving && settings.saveFailure[.signing] != nil }

        nodes = try AccessibilityTree.nodes(in: box.window)
        let lines = try placed(SettingsStandIn.shownRefusal, in: nodes)
        XCTAssertEqual(lines.count, 1, "no line says why, or more than one: \(lines.map { $0.frame })")
        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.node.help, SettingsStandIn.shownRefusal, "its tooltip is the whole line")
        let field = try frame(field(showing: "TEAM2", in: nodes))
        key = try frame(label("App Store Connect key", in: nodes))
        let after = try pair(between: field.maxY - 1, and: key.minY + 1, in: nodes)
        let pairBottom = after.map { $0.frame.maxY }.max() ?? .infinity
        XCTAssertGreaterThanOrEqual(line.frame.minY, pairBottom - 1, "the line isn't under the pair")
        XCTAssertLessThanOrEqual(line.frame.maxY, key.minY + 1, "the line isn't above the next row")
        XCTAssertGreaterThanOrEqual(line.frame.minX, field.minX - 1, "the line isn't in the field column")
        XCTAssertNil(settings.lastError, "the Settings alert came up as well")
        XCTAssertNil(box.window.attachedSheet, "the Settings alert came up as well")
        if let sheet = box.window.attachedSheet {
            box.window.endSheet(sheet)
            settings.lastError = nil
            settle(box)
        }
        XCTAssertTrue(after.contains { $0.node.name == "Save" && $0.node.enabled != false }, "Save isn't enabled to try again")
        XCTAssertEqual(settings.draft.edited.signingTeamId, "TEAM2", "the typed Team ID wasn't kept")

        try type("TEAM3", intoFieldShowing: "TEAM2", in: box)
        nodes = try AccessibilityTree.nodes(in: box.window)
        let left = try placed(SettingsStandIn.shownRefusal, in: nodes)
        XCTAssertTrue(left.isEmpty, "the line outlived the next edit")
        XCTAssertNil(settings.saveFailure[.signing])
    }

    /// An Archived builds kept config.yaml holds and the CLI can't read:
    /// the stepper shows 2 and the caption says a change replaces it; a
    /// step writes.
    func test_an_unreadable_count_says_changing_it_replaces_it() async throws {
        let cli = try SettingsStandIn(test: self, keep: nil)
        let (box, settings) = try await page(cli)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let builds = try section(SettingsView.buildsTitle, in: nodes)
        let caption = "config.yaml's value can't be read — changing the number replaces it"
        XCTAssertEqual(SettingsView.unreadableCountNote, caption)
        let said = try placed(caption, in: nodes)
        XCTAssertEqual(said.count, 1, "the caption isn't on the page")
        XCTAssertTrue(said.allSatisfy { builds.contains($0.frame.midY) }, "the caption isn't in Builds")
        let shown = try numbers(in: builds, nodes)
        XCTAssertTrue(shown.contains("2"), "the stepper doesn't show the default: \(shown)")

        try stepUp(in: box) { settings.shownArchiveKeep == 3 }
        try await eventually(box) { !settings.isApplying && settings.settings?.archiveKeep == 3 }
        XCTAssertEqual(cli.writes(), ["--json --set-settings --archive-keep 3"])
    }

    // MARK: Nothing stopped saving

    /// Every setting Settings wrote to config.yaml before still lands there,
    /// each through the call it went through before: Default device,
    /// Archived builds kept and Default Apple TV at once; the certificate,
    /// the profile and the Team ID with Account and signing's Save; the
    /// tvOS profile with the Apple TV row's Save. A fresh read has all seven.
    func test_every_setting_that_saved_still_saves() async throws {
        let cli = try SettingsStandIn(test: self)
        let (box, settings) = try await page(cli)

        try pick(settings, .defaultDevice(Self.pad), in: box)
        try await eventually(box) { !settings.isApplying && settings.settings?.defaultDeviceUDID == Self.pad }
        try stepUp(in: box) { settings.shownArchiveKeep == 4 }
        try await eventually(box) { !settings.isApplying && settings.settings?.archiveKeep == 4 }
        try pick(settings, .defaultTV(SettingsStandIn.tv), in: box)
        try await eventually(box) { !settings.isApplying && settings.settings?.defaultTVUDID == SettingsStandIn.tv }

        try type("/signing/new.p12", intoFieldShowing: SettingsStandIn.cert, in: box)
        try type("/signing/new.mobileprovision", intoFieldShowing: SettingsStandIn.profile, in: box)
        try type("TEAM2", intoFieldShowing: SettingsStandIn.team, in: box)
        var nodes = try AccessibilityTree.nodes(in: box.window)
        let team = try frame(field(showing: "TEAM2", in: nodes))
        let key = try frame(label("App Store Connect key", in: nodes))
        let signing = try pair(between: team.maxY - 1, and: key.minY + 1, in: nodes)
        let signingSave = try XCTUnwrap(signing.first { $0.node.name == "Save" }?.node, "no Save under Team ID")
        try press(signingSave, in: box)
        try await eventually(box) { !settings.isSaving && settings.settings?.signingTeamId == "TEAM2" }

        try type("/profiles/new-tvos.mobileprovision", intoFieldShowing: SettingsStandIn.tvosProfile, in: box)
        nodes = try AccessibilityTree.nodes(in: box.window)
        let tvos = try frame(field(showing: "/profiles/new-tvos.mobileprovision", in: nodes))
        let jailbreak = try frame(label(JailbreakDumpingSection.sectionTitle, in: nodes))
        let appleTV = try pair(between: tvos.maxY - 1, and: jailbreak.minY + 1, in: nodes)
        let tvSave = try XCTUnwrap(appleTV.first { $0.node.name == "Save" }?.node, "no Save under the tvOS profile")
        try press(tvSave, in: box)
        try await eventually(box) {
            !settings.isSaving && settings.settings?.signingTvosProfile == "/profiles/new-tvos.mobileprovision"
        }

        let saved = try await cli.reread()
        XCTAssertEqual(saved?.defaultDeviceUDID, Self.pad, "Default device")
        XCTAssertEqual(saved?.archiveKeep, 4, "Archived builds kept")
        XCTAssertEqual(saved?.defaultTVUDID, SettingsStandIn.tv, "Default Apple TV")
        XCTAssertEqual(saved?.signingCert, "/signing/new.p12", "Certificate (.p12)")
        XCTAssertEqual(saved?.signingProfile, "/signing/new.mobileprovision", "Profile")
        XCTAssertEqual(saved?.signingTeamId, "TEAM2", "Team ID")
        XCTAssertEqual(saved?.signingTvosProfile, "/profiles/new-tvos.mobileprovision", "tvOS profile")
        XCTAssertEqual(cli.writes(), [
            "--json --set-settings --default-device \(Self.pad)",
            "--json --set-settings --archive-keep 4",
            "--json --set-settings --default-tv \(SettingsStandIn.tv)",
            "--json --set-settings --signing-cert /signing/new.p12 --signing-profile /signing/new.mobileprovision "
                + "--signing-team-id TEAM2",
            "--json --set-settings --signing-tvos-profile /profiles/new-tvos.mobileprovision",
        ])
        XCTAssertNil(settings.lastError)
        XCTAssertTrue(settings.atOnceFailure.isEmpty)
    }
}

// MARK: - Buttons that open Settings at a row

/// The buttons that open Settings at a row, without a window: each
/// Settings row a button lands on has one label, the highlight's color,
/// time and fade.
@MainActor
final class SettingsRowLabelTests: XCTestCase {
    /// Every label, verbatim, by the row it opens: two buttons that go to one
    /// row say the same thing, since the label is the row's.
    func test_each_row_has_its_label() {
        XCTAssertEqual(SettingsRow.allCases.map(\.openLabel), [
            "Open checks in Settings",
            "Open App Store Connect key settings",
            "Open App Store settings",
            "Open default device settings",
            "Open Apple TV settings",
        ])
        XCTAssertEqual(EditAppSheet.openSettingsLabel, "Open App Store Connect key settings")
        XCTAssertEqual(SetUpLiveContainerSheet.openSettingsLabel, "Open App Store Connect key settings")
        XCTAssertEqual(BuildTargetBar.settingsRow(platform: .ios), .defaultDevice)
        XCTAssertEqual(BuildTargetBar.settingsRow(platform: .tvos), .appleTV)
    }

    /// An existing color, on for about 1.5 s, with a fade that Reduce Motion
    /// takes away.
    func test_the_highlight_is_the_accent_for_about_a_second_and_a_half_with_no_fade_under_reduce_motion() {
        XCTAssertEqual(SettingsRowHighlight.color, Palette.accent)
        XCTAssertEqual(SettingsStore(runner: accountTestShell).highlightDuration, .milliseconds(1500))
        XCTAssertNotNil(SettingsRowHighlight.animation(reduceMotion: false), "it fades")
        XCTAssertNil(SettingsRowHighlight.animation(reduceMotion: true), "Reduce Motion: no animation")
    }
}

/// The buttons that open Settings at a row, on screen: a button that opens
/// Settings lands on its row. The page scrolls the row into view and
/// highlights it for a moment (`SettingsStore.requestedRow`), whether
/// Settings was showing or not, from a pane or a sheet, on a grayed-out row
/// too. The sidebar's Settings lands at the top, with no highlight. The
/// highlight's time is shortened here (`highlightDuration`).
@MainActor
final class SettingsLandingTests: XCTestCase {
    private typealias Node = AccessibilityTree.Node

    /// The highlight's time in these tests: long enough to read the page
    /// while it's on, short enough not to wait 1.5 s each time.
    private static let shortHighlight: Duration = .milliseconds(800)

    override func setUp() async throws {
        try AccessibilityTree.requireServed()
    }

    // MARK: Reading the page

    private func frame(_ node: Node?, _ what: String) throws -> CGRect {
        let found = node.flatMap(AccessibilityTree.frame(of:))
        return try XCTUnwrap(found, "\(what) has no frame")
    }

    /// The static texts reading `text`, in any case (labels draw in capitals).
    private func texts(_ text: String, in nodes: [Node]) -> [Node] {
        nodes.filter {
            $0.role == kAXStaticTextRole && (($0.value as? String) ?? "").caseInsensitiveCompare(text) == .orderedSame
        }
    }

    /// Where each row starts, and where the row after it starts: the texts
    /// that mark them on the page.
    private static func marks(_ row: SettingsRow) -> (top: String, next: String) {
        switch row {
        case .checks: return (SettingsView.checksTitle, SettingsView.accountTitle)
        case .appStoreConnectKey: return (AppStoreConnectSection.rowLabel, "App Store")
        case .appStoreGroup: return ("App Store", SettingsView.buildsTitle)
        case .defaultDevice: return ("Default device", "Archived builds kept")
        case .appleTV: return (AppleTVSettingsSection.sectionTitle, JailbreakDumpingSection.sectionTitle)
        }
    }

    /// `row` on the page, and the part of the page in view: the frame of
    /// everything from the row's mark down to the next row's (a control
    /// beside the mark, centered on its line, starts a little above it),
    /// and the Settings scroll view's frame, the tallest scroll area under
    /// the row (the sidebar's is beside it).
    private func placed(_ row: SettingsRow, in window: NSWindow) throws -> (row: CGRect, visible: CGRect) {
        let nodes = try AccessibilityTree.nodes(in: window)
        let marks = Self.marks(row)
        // The page's, right of the sidebar's when there is one.
        func rightmost(_ text: String) throws -> CGRect {
            let frames = texts(text, in: nodes).compactMap(AccessibilityTree.frame(of:))
            return try XCTUnwrap(frames.max { $0.minX < $1.minX }, "no \(text) on the page")
        }
        let top = try rightmost(marks.top)
        let next = try rightmost(marks.next)
        let areas = nodes.filter { $0.role == kAXScrollAreaRole }.compactMap(AccessibilityTree.frame(of:))
            .filter { $0.minX <= top.midX && top.midX <= $0.maxX && $0.height >= 100 }
        let visible = try XCTUnwrap(areas.max { $0.height < $1.height }, "no scroll area under \(marks.top)")
        var rowFrame = top
        for node in nodes {
            guard let here = AccessibilityTree.frame(of: node), here.width > 0, here.height > 0,
                  here.minX >= visible.minX - 1, here.maxX <= visible.maxX + 1,
                  here.midY >= top.minY - 1, here.maxY <= next.minY + 1 else { continue }
            rowFrame = rowFrame.union(here)
        }
        return (rowFrame, visible)
    }

    /// Whether all of `row` is in view.
    private func isInView(_ row: SettingsRow, in window: NSWindow) throws -> Bool {
        let (rowFrame, visible) = try placed(row, in: window)
        print("SettingsLandingTests: \(row) at \(rowFrame), in view \(visible)")
        return rowFrame.minY >= visible.minY - 0.5 && rowFrame.maxY <= visible.maxY + 0.5
    }

    // MARK: The page alone

    /// What a sidebar click does to the page, without a sidebar: Settings
    /// shown, or another page.
    private final class Shown: ObservableObject {
        @Published var showsSettings = true
    }

    private struct Pane: View {
        @ObservedObject var shown: Shown
        @PassedThrough var settings: SettingsStore
        @PassedThrough var devices: DevicesStore
        @PassedThrough var appStore: AppStoreStore
        let account: AccountMode
        var focus: Focus? = nil

        var body: some View {
            if shown.showsSettings {
                SettingsView(store: settings, devicesStore: devices, appStore: appStore, account: account,
                             onAddAppleTV: {}, onVoiceOverFocus: { [focus] row in focus?.moves.append(row) })
            } else {
                Text("Another page")
            }
        }
    }

    /// Each row the page gave VoiceOver's focus to, in order
    /// (`SettingsView.onVoiceOverFocus`).
    private final class Focus {
        var moves: [SettingsRow] = []
    }

    /// The page over `SettingsStandIn` (an iPhone, an iPad and an Apple TV,
    /// the Apple TV the default), in a window as short as the app's, so the
    /// lower rows start out of view. `row`: asked for before the page opens.
    /// `readSettings` false: the settings are never read, as while the read
    /// is out. `focus` hears where VoiceOver's focus goes.
    private func page(account: AccountMode = .paid, asking row: SettingsRow? = nil, readSettings: Bool = true,
                      focus: Focus? = nil,
                      size: NSSize = NSSize(width: Metrics.windowMinWidth, height: Metrics.windowMinHeight))
        async throws -> (box: Hosted, settings: SettingsStore, shown: Shown) {
        let cli = try SettingsStandIn(test: self, tv: SettingsStandIn.tv)
        let settings = SettingsStore(runner: cli.runner)
        settings.announce = { _ in }
        settings.highlightDuration = Self.shortHighlight
        if readSettings {
            _ = try await settings.loadSettings()
            settings.reseedDraftIfIdle()
        }
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        settings.requestedRow = row
        let shown = Shown()
        let view = Pane(shown: shown, settings: settings, devices: devices,
                        appStore: AppStoreStore(runner: cli.runner, shell: NoAdminShell()), account: account,
                        focus: focus)
            .defaultAppStorage(throwawayDefaults("SettingsLandingTests"))
        let box = hosted(view, size: size)
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box)
        return (box, settings, shown)
    }

    /// Where the Checks title is drawn on screen, the page's first line.
    private func checksTitleTop(_ box: Hosted) -> CGFloat? {
        let nodes = (try? AccessibilityTree.nodes(in: box.window)) ?? []
        return texts(SettingsView.checksTitle, in: nodes).compactMap(AccessibilityTree.frame(of:)).first?.minY
    }

    /// The Checks title back where `opened` had it, once the page has laid
    /// out again (within 3 s), or where it is then.
    private func checksTitleReturns(to opened: CGFloat, _ box: Hosted) async throws -> CGFloat? {
        let deadline = Date().addingTimeInterval(3)
        var top = checksTitleTop(box)
        while top.map({ abs($0 - opened) > 1 }) ?? true, Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
            settle(box, seconds: 0.05)
            top = checksTitleTop(box)
        }
        return top
    }

    /// Ask for `row` on the page showing, and wait for it to land.
    private func land(_ row: SettingsRow, _ settings: SettingsStore, in box: Hosted) async {
        settings.requestedRow = row
        await eventually({ settings.highlightedRow == row }, "\(row) wasn't highlighted")
        settle(box, seconds: 0.2)
    }

    /// The lowest row a button opens Settings at, then each of the others,
    /// on the page already showing: in view, highlighted, the request taken.
    func test_each_row_asked_for_is_scrolled_into_view_and_highlighted() async throws {
        let (box, settings, _) = try await page()
        let premise = try isInView(.appleTV, in: box.window)
        XCTAssertFalse(premise, "premise: the Apple TV row starts out of view")

        for row in [SettingsRow.appleTV, .checks, .defaultDevice, .appStoreConnectKey, .appStoreGroup] {
            await land(row, settings, in: box)
            let inView = try isInView(row, in: box.window)
            XCTAssertTrue(inView, "\(row) isn't wholly in view")
            XCTAssertEqual(settings.highlightedRow, row)
            XCTAssertNil(settings.requestedRow, "the request for \(row) wasn't taken")
            await eventually({ settings.highlightedRow == nil }, timeout: 3, "\(row)'s highlight never went")
        }
    }

    /// Landing on a row moves VoiceOver's focus to it, as the highlight
    /// shows it, read through the page's report of the row it gave the
    /// focus to (`onVoiceOverFocus`). With VoiceOver off, as here, neither
    /// the row's element nor the page's focus state can say: SwiftUI keeps
    /// no accessibility focus, so the state stays nil after it's set, and
    /// AXFocused is true only for the window (measured 2026-12-10).
    func test_landing_on_a_row_moves_voiceover_focus_to_it() async throws {
        let focus = Focus()
        let (box, settings, _) = try await page(focus: focus)
        for row in [SettingsRow.appleTV, .defaultDevice, .checks] {
            await land(row, settings, in: box)
            XCTAssertEqual(focus.moves.last, row, "VoiceOver's focus isn't on \(row): \(focus.moves)")
            await eventually({ settings.highlightedRow == nil }, timeout: 3, "\(row)'s highlight never went")
        }
        XCTAssertEqual(focus.moves, [.appleTV, .defaultDevice, .checks], "VoiceOver's focus went elsewhere too")
    }

    /// `row`'s part of the page's accessibility tree, in VoiceOver's order:
    /// one line per element whose frame lies between the row's mark and the
    /// next row's, with its depth under the window, role, subrole, name and
    /// value; the frames of those that are groups; the shallowest of their
    /// depths; and the depth of the next row's mark, which no landing row
    /// holds. Read once, never inside an assert.
    private func rowTree(_ row: SettingsRow, in window: NSWindow) throws
        -> (lines: [String], groups: [CGRect], top: Int?, mark: Int?) {
        let nodes = try AccessibilityTree.nodes(in: window)
        let marks = Self.marks(row)
        func mark(_ text: String) throws -> CGRect {
            let frames = texts(text, in: nodes).compactMap(AccessibilityTree.frame(of:))
            return try XCTUnwrap(frames.max { $0.minX < $1.minX }, "no \(text) on the page")
        }
        let (top, next) = (try mark(marks.top), try mark(marks.next))
        let root = try XCTUnwrap(nodes.first?.element, "no window element")
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func frame(_ element: AXUIElement) -> CGRect? {
            guard let position = attribute(element, kAXPositionAttribute),
                  let size = attribute(element, kAXSizeAttribute) else { return nil }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            AXValueGetValue(position as! AXValue, .cgPoint, &origin)
            AXValueGetValue(size as! AXValue, .cgSize, &extent)
            return CGRect(origin: origin, size: extent)
        }
        var lines: [String] = []
        var groups: [CGRect] = []
        var shallowest: Int?
        var markDepth: Int?
        func walk(_ element: AXUIElement, depth: Int) {
            guard depth < 60 else { return }
            let role = attribute(element, kAXRoleAttribute) as? String ?? ""
            if role == kAXScrollBarRole { return }
            if role == kAXStaticTextRole, frame(element) == next,
               ((attribute(element, kAXValueAttribute) as? String) ?? "").caseInsensitiveCompare(marks.next) == .orderedSame {
                markDepth = depth
            }
            // A control beside the mark, centered on its line, starts a
            // little above it.
            if let here = frame(element), here.width > 0, here.height > 0,
               here.minY >= top.minY - 8, here.maxY <= next.minY + 1 {
                let subrole = (attribute(element, kAXSubroleAttribute) as? String).map { "/" + $0 } ?? ""
                let name = [kAXDescriptionAttribute, kAXTitleAttribute]
                    .compactMap { attribute(element, $0) as? String }.first { !$0.isEmpty } ?? ""
                let value = attribute(element, kAXValueAttribute).map { " = \($0)" } ?? ""
                lines.append("\(depth) \(role)\(subrole) \"\(name)\"\(value)")
                if role == kAXGroupRole { groups.append(here) }
                shallowest = min(shallowest ?? depth, depth)
            }
            for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return (lines, groups, shallowest, markDepth)
    }

    /// Each row a button lands on keeps the accessibility it had: its
    /// elements, in VoiceOver's order, start at the depth of the next row's
    /// title, which no landing row holds, with no group wrapping the row.
    /// VoiceOver's focus goes to an element the row already has
    /// (`settingsRowFocus`), which adds nothing to the tree. The tree is
    /// printed for comparison with the page as it was at 85843ee8.
    func test_the_landing_rows_add_no_accessibility_container() async throws {
        let (box, _, _) = try await page()
        for row in SettingsRow.allCases {
            let tree = try rowTree(row, in: box.window)
            for line in tree.lines { print("SettingsLandingTests tree \(row): \(line)") }
            XCTAssertFalse(tree.lines.isEmpty, "\(row): premise: the row's elements")
            XCTAssertNotNil(tree.mark, "\(row): premise: the next row's title")
            XCTAssertEqual(tree.groups, [], "\(row): a group wraps the row: \(tree.lines)")
            XCTAssertEqual(tree.top, tree.mark, "\(row): the row's elements sit deeper than the page's: \(tree.lines)")
        }
    }

    // MARK: The outline

    /// What bounds each landing's row on the page: the text above it, which
    /// is the row's own label when `inclusive` and else what the row sits
    /// under, and the next row's mark.
    private static func bounds(_ row: SettingsRow) -> (top: String, inclusive: Bool, next: String) {
        switch row {
        case .checks: return (SettingsView.checksTitle, false, SettingsView.accountTitle)
        case .appStoreConnectKey: return (AppStoreConnectSection.rowLabel, true, "App Store")
        case .appStoreGroup: return ("App Store", false, SettingsView.buildsTitle)
        case .defaultDevice: return ("Default device", true, "Archived builds kept")
        case .appleTV: return (AppleTVSettingsSection.sectionTitle, true, JailbreakDumpingSection.sectionTitle)
        }
    }

    /// The frames of `row`'s texts and controls: from its label down, or
    /// from under the text above it, to above the next row's mark.
    private func rowElements(_ row: SettingsRow, in nodes: [Node]) throws -> [CGRect] {
        let bounds = Self.bounds(row)
        let top = try frame(texts(bounds.top, in: nodes).first, bounds.top)
        let next = try frame(texts(bounds.next, in: nodes).first, bounds.next)
        let roles: Set<String> = [kAXStaticTextRole, kAXButtonRole, kAXPopUpButtonRole, kAXTextFieldRole,
                                  kAXCheckBoxRole, kAXMenuButtonRole, kAXIncrementorRole, "AXLink"]
        return nodes.filter { roles.contains($0.role) }.compactMap(AccessibilityTree.frame(of:)).filter {
            $0.width > 0 && $0.height > 0 && $0.maxY <= next.minY - 1
                && (bounds.inclusive ? $0.midY >= top.minY - 1 : $0.midY > top.maxY)
        }
    }

    /// Where the landing outline is drawn across the line at `y` (on screen,
    /// top-left based, as the tree's frames are): the outline's color, found
    /// going in from the page's left and right edges along `y`, then up and
    /// down from `y` just inside its left edge, past its corner. A pixel is
    /// the outline's when it has its hue and is bright and colored, as a
    /// pixel the line half covers is too; the page's navy shares the hue,
    /// dark.
    private func outline(at y: CGFloat, in window: NSWindow) throws -> CGRect {
        let stroke = try AppPageLayoutBTests.drawn(SettingsRowHighlight.color)
        let content = try XCTUnwrap(window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        let onScreen = window.convertToScreen(content.convert(content.bounds, to: nil))
        let top = (NSScreen.screens.first?.frame.height ?? 0) - onScreen.maxY
        let scale = CGFloat(picture.pixelsWide) / content.bounds.width
        func isStroke(_ x: Int, _ y: Int) -> Bool {
            guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return abs(color.hueComponent - stroke.hueComponent) < 0.05
                && color.saturationComponent > 0.3 && color.brightnessComponent > 0.45
        }
        let line = Int(((y - top) * scale).rounded(.down))
        let across = (0..<picture.pixelsWide).filter { isStroke($0, line) }
        // What the line holds, for a failure's message: its most colored
        // bright pixels.
        func seen() -> String {
            let colors = (0..<picture.pixelsWide).compactMap { picture.colorAt(x: $0, y: line)?.usingColorSpace(.sRGB) }
                .filter { $0.brightnessComponent > 0.3 }
                .sorted { $0.saturationComponent > $1.saturationComponent }
            return colors.prefix(3).map { "hue \($0.hueComponent) sat \($0.saturationComponent) bri \($0.brightnessComponent)" }
                .joined(separator: "; ")
        }
        let left = try XCTUnwrap(across.first, "no outline across y \(y) (pixel row \(line) of \(picture.pixelsHigh), "
                                 + "scale \(scale); stroke hue \(stroke.hueComponent); the row's most colored: \(seen()))")
        let right = try XCTUnwrap(across.last)
        let column = left + Int(((Metrics.radiusInner + 2) * scale).rounded())
        let above = (0..<line).reversed().first { isStroke(column, $0) }
        let below = (line..<picture.pixelsHigh).first { isStroke(column, $0) }
        let upper = try XCTUnwrap(above, "no outline above y \(y)")
        let lower = try XCTUnwrap(below, "no outline below y \(y)")
        func points(_ pixels: Int) -> CGFloat { CGFloat(pixels) / scale }
        return CGRect(x: onScreen.minX + points(left), y: top + points(upper),
                      width: points(right + 1 - left), height: points(lower + 1 - upper))
    }

    /// Every landing draws its outline one way: around its whole row, inset
    /// from the edges of the card it's on (`SettingsRowHighlight.inset`),
    /// read off the drawn page: the Checks and the App Store's rows inside
    /// their cards, Default device the card's whole width, the App Store
    /// Connect key and Apple TV rows as before.
    func test_each_landing_outlines_its_whole_row_inside_the_card() async throws {
        let (box, settings, _) = try await page(size: NSSize(width: Metrics.windowMinWidth, height: 2000))
        settings.highlightDuration = .seconds(30)
        let page = try XCTUnwrap(box.window.contentView)
        let onScreen = box.window.convertToScreen(page.convert(page.bounds, to: nil))
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let cert = nodes.first { $0.role == kAXTextFieldRole && ($0.value as? String) == SettingsStandIn.cert }
        let certFrame = try frame(cert, "the certificate's field")
        // A card's edges: the page's gutter on the left, and the card's
        // padding past a field that fills its row on the right.
        let cardLeft = onScreen.minX + Metrics.paneGutter
        let cardRight = certFrame.maxX + Metrics.cardPadding
        let inset = SettingsRowHighlight.inset

        for row in SettingsRow.allCases {
            settings.requestedRow = row
            await eventually({ settings.highlightedRow == row }, "\(row) wasn't highlighted")
            settle(box, seconds: 0.6)
            let shown = try AccessibilityTree.nodes(in: box.window)
            let elements = try rowElements(row, in: shown)
            let first = try XCTUnwrap(elements.min { $0.minY < $1.minY }, "\(row): no elements")
            let whole = elements.reduce(first) { $0.union($1) }
            let drawn = try outline(at: first.midY, in: box.window)

            XCTAssertLessThanOrEqual(drawn.minX, whole.minX + 0.5, "\(row): the outline cuts the row's left: \(drawn)")
            XCTAssertGreaterThanOrEqual(drawn.maxX, whole.maxX - 0.5, "\(row): the outline cuts its right: \(drawn)")
            XCTAssertLessThan(drawn.minY, whole.minY, "\(row): the outline cuts its top: \(drawn) around \(whole)")
            XCTAssertGreaterThan(drawn.maxY, whole.maxY, "\(row): the outline cuts its bottom: \(drawn) around \(whole)")
            XCTAssertEqual(drawn.minX, cardLeft + inset, accuracy: 1.5,
                           "\(row): the outline's left isn't inset in the card: \(drawn)")
            XCTAssertEqual(drawn.maxX, cardRight - inset, accuracy: 1.5,
                           "\(row): the outline's right isn't inset in the card, around the whole row: \(drawn)")
            XCTAssertGreaterThan(drawn.minY, whole.minY - Metrics.cardPadding,
                                 "\(row): the outline's top is outside the card: \(drawn) around \(whole)")
            XCTAssertLessThan(drawn.maxY, whole.maxY + Metrics.cardPadding,
                              "\(row): the outline's bottom is outside the card: \(drawn) around \(whole)")
        }
    }

    /// The sidebar's Settings moves VoiceOver's focus nowhere.
    func test_plain_settings_moves_no_voiceover_focus() async throws {
        let focus = Focus()
        let (box, settings, _) = try await page(focus: focus)
        try await Task.sleep(nanoseconds: 600_000_000)
        settle(box, seconds: 0.2)
        XCTAssertNil(settings.highlightedRow, "premise: nothing landed")
        XCTAssertTrue(focus.moves.isEmpty, "a plain navigation gave VoiceOver's focus to a row: \(focus.moves)")
    }

    /// A row asked for as Settings opens: the page opens on it.
    func test_a_row_asked_for_as_settings_opens_lands_as_it_opens() async throws {
        let (box, settings, _) = try await page(asking: .appleTV)
        await eventually({ settings.highlightedRow == .appleTV }, "the Apple TV row wasn't highlighted")
        settle(box, seconds: 0.2)
        let inView = try isInView(.appleTV, in: box.window)
        XCTAssertTrue(inView, "the Apple TV row isn't wholly in view")
        XCTAssertNil(settings.requestedRow)
    }

    /// The highlight stays on for its time, then goes, once.
    func test_the_highlight_stays_for_its_time_then_goes() async throws {
        let (box, settings, _) = try await page()
        settings.requestedRow = .defaultDevice
        await eventually({ settings.highlightedRow == .defaultDevice }, "never highlighted")
        let on = Date()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(settings.highlightedRow, .defaultDevice, "gone before its time")
        await eventually({ settings.highlightedRow == nil }, timeout: 3, "never went")
        let held = Date().timeIntervalSince(on)
        XCTAssertGreaterThanOrEqual(held, 0.7, "held \(held) s of 0.8")
        XCTAssertLessThan(held, 2, "held \(held) s of 0.8")
        settle(box, seconds: 0.3)
        XCTAssertNil(settings.highlightedRow, "it came back")
    }

    /// The sidebar's Settings: the top of the page, nothing highlighted, and
    /// the same on a return after a landing.
    func test_plain_settings_lands_at_the_top_with_no_highlight() async throws {
        let (box, settings, shown) = try await page()
        func atTheTop() throws -> Bool {
            try isInView(.checks, in: box.window) && !isInView(.appleTV, in: box.window)
        }
        for _ in 0..<4 {
            XCTAssertNil(settings.highlightedRow, "a row highlighted with none asked for")
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        let top = try atTheTop()
        XCTAssertTrue(top, "the page didn't open at its top")
        let opened = try XCTUnwrap(checksTitleTop(box), "no Checks title")

        await land(.appleTV, settings, in: box)
        shown.showsSettings = false
        settle(box, seconds: 0.2)
        XCTAssertNil(settings.highlightedRow, "leaving Settings left the highlight on")
        shown.showsSettings = true
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box, seconds: 0.2)
        XCTAssertNil(settings.highlightedRow, "a return lit the last row again")
        // The Checks title where the first opening drew it.
        let again = try await checksTitleReturns(to: opened, box)
        XCTAssertEqual(again ?? -1, opened, accuracy: 1, "a return didn't open at the top")
    }

    /// Leaving Settings while a landing waits (here on a settings read that
    /// never comes) drops the request: the way back by the sidebar opens at
    /// the top, and nothing lands there later.
    func test_leaving_mid_landing_and_coming_back_opens_at_the_top_with_no_highlight() async throws {
        let (box, settings, shown) = try await page(readSettings: false)
        let opened = try XCTUnwrap(checksTitleTop(box), "no Checks title")
        settings.requestedRow = .appleTV
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(settings.highlightedRow, "premise: the landing still waits for the settings read")

        shown.showsSettings = false
        settle(box, seconds: 0.2)
        XCTAssertNil(settings.requestedRow, "leaving Settings kept the request")
        shown.showsSettings = true
        // Past the landing's wait for the read (1 s) and its layout's.
        for _ in 0..<8 {
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertNil(settings.highlightedRow, "the way back landed on the request made before leaving")
        }
        let again = try await checksTitleReturns(to: opened, box)
        XCTAssertEqual(again ?? -1, opened, accuracy: 1, "the way back didn't open at the top")
    }

    /// On a free Apple ID the Apple TV row and the App Store Connect key are
    /// grayed out, and still land: scrolled into view and highlighted, with
    /// their gates and tooltips as they were.
    func test_a_grayed_out_row_on_a_free_account_still_lands() async throws {
        let (box, settings, _) = try await page(account: .free)
        for row in [SettingsRow.appleTV, .appStoreConnectKey] {
            await land(row, settings, in: box)
            let inView = try isInView(row, in: box.window)
            XCTAssertTrue(inView, "\(row) isn't wholly in view")
            XCTAssertEqual(settings.highlightedRow, row)
        }
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let add = nodes.first { $0.role == kAXButtonRole && $0.name == AppleTVSettingsSection.addLabel }
        XCTAssertEqual(add?.enabled, false, "Add Apple TV… is live on a free Apple ID")
        XCTAssertEqual(add?.help, PaidOnly.settings, "Add Apple TV…'s tooltip")
        let profile = nodes.first { $0.role == kAXTextFieldRole && ($0.value as? String) == SettingsStandIn.tvosProfile }
        XCTAssertNil(profile, "a free Apple ID's Settings shows the tvOS profile")
    }

    // MARK: The window

    /// A stand-in `graft` for the window: a paid account with `example`
    /// (Example+, an iPhone app, Sideload) and `example-tv` (Example TV, an
    /// Apple TV app), the iPhone 15 Pro (the default) and the Apple TV Living
    /// Room, settings with no App Store Connect key, the App Store set up,
    /// and checks that pass, or with `missingTool` one that fails with its
    /// install command. `--set-app-options` is logged, and refused while
    /// `refuse(true)`.
    private struct WindowStandIn {
        let cli: ScriptCLI

        init(test: XCTestCase, missingTool: Bool = false) throws {
            let phone = SettingsStandIn.phone, tv = SettingsStandIn.tv
            let lines: (String...) -> String = { $0.map { "'\($0)'" }.joined(separator: " ") }
            let apps = lines(
                #"{"type":"account","account":"paid"}"#,
                #"{"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest","tweaks":[],"display_name":"Example+","delivery":"sideload","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#,
                #"{"type":"app","name":"example-tv","bundle_id":"com.example.tv","preferred_version":"latest","tweaks":[],"display_name":"Example TV","delivery":"sideload","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6,"platform":"tvos"}"#
            )
            let settings = lines(#"{"type":"settings","default_device_udid":"\#(phone)","archive_keep":3,"signing_cert":"/signing/dev.p12","signing_profile":"/signing/dev.mobileprovision","signing_team_id":"ABCDE12345","default_tv_udid":"\#(tv)","signing_tvos_profile":"/profiles/example-tvos.mobileprovision","app_store_connect":null}"#)
            let phoneLine = #"{"type":"device","udid":"\#(phone)","name":"iPhone 15 Pro","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","device_class":"iphone","reachable":true,"developer_mode":true,"is_default":true,"livecontainer_bundle_id":null}"#
            let tvLine = #"{"type":"device","udid":"\#(tv)","name":"Living Room","model":"AppleTV14,1","ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","reachable":true,"developer_mode":true}"#
            let end = #"{"type":"devices-end","count":2,"failed":0}"#
            let devices = lines(phoneLine, tvLine, end)
            let brief = lines(#"{"type":"device-brief","udid":"\#(phone)","connection_type":"USB"}"#,
                              #"{"type":"device-brief","udid":"\#(tv)","connection_type":"Network"}"#, end)
            let checks = missingTool
                ? lines(#"{"type":"preflight-check","name":"cyan","ok":false,"detail":null,"hint":"install with: pipx install --force https://example.com/cyan.zip","install":"pipx install --force https://example.com/cyan.zip"}"#,
                        #"{"type":"preflight-end","ok_count":0,"fail_count":1,"account":"paid"}"#)
                : lines(#"{"type":"preflight-check","name":"cyan","ok":true,"detail":"/x/cyan"}"#,
                        #"{"type":"preflight-end","ok_count":1,"fail_count":0,"account":"paid"}"#)
            let status = lines(#"{"type":"appstore-status","ipatool":{"path":"/x/ipatool","present":true,"version":"2.8.0","signed_in":true,"email":"name@example.com","legacy_signin":false,"warning":null,"source":"bundled"},"unfairplay":{"path":"/x/unfairplay","present":true,"version":"v0.4.0","enrolled":true,"model_dir":"/x/model"},"setup_commands":[]}"#)
            cli = try ScriptCLI("""
                d=$(dirname "$0")
                case " $* " in
                  *" --set-app-options "*)
                    if [ -e "$d/refuse" ]; then printf 'error: config.yaml is read-only\\n' >&2; exit 2; fi
                    printf '%s\\n' '{"type":"app-updated","name":"example","changed":["display_name"]}' ;;
                  *" --settings "*) printf '%s\\n' \(settings) ;;
                  *" --check "*) printf '%s\\n' \(checks); exit \(missingTool ? 3 : 0) ;;
                  *" --brief "*) printf '%s\\n' \(brief) ;;
                  *" --devices "*) printf '%s\\n' \(devices) ;;
                  *" --appstore-status "*) printf '%s\\n' \(status) ;;
                  *" --list "*) printf '%s\\n' \(apps) ;;
                esac
                exit 0
                """, test: test)
        }

        /// `--set-app-options` refuses while this is on.
        func refuse(_ on: Bool) {
            let flag = cli.log.deletingLastPathComponent().appending(path: "refuse")
            if on { FileManager.default.createFile(atPath: flag.path, contents: nil) }
            else { try? FileManager.default.removeItem(at: flag) }
        }

        /// The `--set-app-options` runs' argv, oldest first.
        func writes() -> [String] { cli.argv().filter { $0.contains(CLIContract.Flag.setAppOptions) } }
    }

    /// The window over `cli`, opened on `selection`, with its settings store
    /// given in and its highlight shortened. `size`: the app's smallest
    /// unless said. Any sheet still up is ended before the window goes.
    private func window(_ cli: WindowStandIn, on selection: SidebarItem,
                        size: NSSize = NSSize(width: Metrics.windowMinWidth, height: Metrics.windowMinHeight))
        async throws -> (box: Hosted, config: ConfigStore, settings: SettingsStore) {
        let config = ConfigStore(runner: cli.cli.runner, notify: { _ in })
        config.postNote = { _ in }
        config.announce = { _ in }
        let settings = SettingsStore(runner: cli.cli.runner)
        settings.announce = { _ in }
        settings.highlightDuration = Self.shortHighlight
        let box = hosted(ContentView(store: config, selection: selection, adminShell: NoAdminShell(), settings: settings)
                            .defaultAppStorage(throwawayDefaults("SettingsLandingTests")),
                         size: size)
        let window = box.window
        addTeardownBlock {
            if let sheet = window.attachedSheet {
                if let alert = sheet.attachedSheet { sheet.endSheet(alert) }
                window.endSheet(sheet)
            }
        }
        await eventually({ config.hasLoadedApps && config.apps.count == 2 }, timeout: 10, "the app list")
        try await Task.sleep(nanoseconds: 800_000_000)
        settle(box, seconds: 0.2)
        XCTAssertNil(window.attachedSheet, "premise: nothing over the window")
        XCTAssertNotEqual(window.title, "Settings", "premise: not on Settings")
        return (box, config, settings)
    }

    /// The button named `name`, off the tree of `box`'s window and whatever
    /// sheet is over it.
    private func button(_ name: String, in box: Hosted) throws -> Node {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        return try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name },
                             "no \(name) among \(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
    }

    /// Whether a button named `name` is on screen, for a wait.
    private func shows(_ name: String, in box: Hosted) -> Bool {
        ((try? AccessibilityTree.nodes(in: box.window)) ?? []).contains { $0.role == kAXButtonRole && $0.name == name }
    }

    /// Click `node` through `window`'s own events (`click(at:in:)`): the
    /// window it's drawn in, a sheet's when it's on one.
    private func clickOn(_ node: Node, in window: NSWindow) throws {
        let onScreen = try frame(node, node.name)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        click(at: NSPoint(x: onScreen.midX - window.frame.minX,
                          y: (primaryHeight - onScreen.midY) - window.frame.minY), in: window)
    }

    /// The window landed on `row`: Settings shows, the row's in view and
    /// highlighted, then the highlight goes.
    private func assertLanded(on row: SettingsRow, _ box: Hosted, _ settings: SettingsStore,
                              file: StaticString = #filePath, line: UInt = #line) async throws {
        await eventually({ box.window.title == "Settings" }, "Settings didn't open", file: file, line: line)
        await eventually({ settings.highlightedRow == row }, "\(row) wasn't highlighted", file: file, line: line)
        await eventually({ settings.settings != nil }, "the settings were never read", file: file, line: line)
        settle(box, seconds: 0.2)
        let inView = try isInView(row, in: box.window)
        XCTAssertTrue(inView, "\(row) isn't wholly in view", file: file, line: line)
        XCTAssertNil(settings.requestedRow, "the request wasn't taken", file: file, line: line)
        await eventually({ settings.highlightedRow == nil }, timeout: 3, "the highlight never went", file: file, line: line)
    }

    /// The missing-tools bar's button names the Checks, and lands there.
    func test_the_missing_tools_bar_lands_on_the_checks() async throws {
        let cli = try WindowStandIn(test: self, missingTool: true)
        let (box, _, settings) = try await window(cli, on: .app("example"))
        await eventually({ self.shows(SettingsRow.checks.openLabel, in: box) }, "no missing-tools bar")
        let open = try button("Open checks in Settings", in: box)
        try clickOn(open, in: box.window)
        try await assertLanded(on: .checks, box, settings)
    }

    /// From a sheet: Edit App's button beside "Needs an App Store Connect
    /// key." names the key, closes the sheet with nothing to save, and lands
    /// on the key's row.
    func test_edit_apps_key_button_closes_the_sheet_and_lands_on_the_key() async throws {
        let cli = try WindowStandIn(test: self)
        let (box, _, settings) = try await window(cli, on: .app("example"), size: NSSize(width: 1000, height: 800))
        try clickOn(try button(EditAppButton.label, in: box), in: box.window)
        await eventually({ box.window.attachedSheet != nil }, "Edit App didn't open")
        let sheet = try XCTUnwrap(box.window.attachedSheet)
        await eventually({ self.shows("Open App Store Connect key settings", in: box) }, "no key button on the sheet")
        settle(box, seconds: 0.3)
        let open = try button("Open App Store Connect key settings", in: box)
        try clickOn(open, in: sheet)
        await eventually({ box.window.attachedSheet == nil }, "the sheet didn't close")
        try await assertLanded(on: .appStoreConnectKey, box, settings)
        XCTAssertEqual(cli.writes(), [], "nothing to save, and nothing saved")
    }

    /// The regression, in the window: with a name typed into Edit App, the
    /// key button asks first; its Save writes the name as the sheet's Save
    /// does, closes the sheet, and lands on the key's row.
    func test_edit_apps_key_button_with_a_change_saves_it_then_lands() async throws {
        let cli = try WindowStandIn(test: self)
        let (box, _, settings) = try await window(cli, on: .app("example"), size: NSSize(width: 1000, height: 800))
        try clickOn(try button(EditAppButton.label, in: box), in: box.window)
        await eventually({ box.window.attachedSheet != nil }, "Edit App didn't open")
        let sheet = try XCTUnwrap(box.window.attachedSheet)
        await eventually({ self.shows("Open App Store Connect key settings", in: box) }, "no key button on the sheet")
        settle(box, seconds: 0.3)
        try type("Example Two", intoFieldShowing: "Example+", in: sheet)
        settle(box, seconds: 0.2)

        try clickOn(try button("Open App Store Connect key settings", in: box), in: sheet)
        await eventually({ sheet.attachedSheet != nil }, "no question")
        let question = try XCTUnwrap(sheet.attachedSheet)
        XCTAssertTrue(alertTexts(question).contains(EditAppSheet.saveFirstTitle), "\(alertTexts(question))")
        XCTAssertEqual(cli.writes(), [], "nothing written before the answer")
        try XCTUnwrap(alertButtons(question).first { $0.title == "Save" }, "no Save").performClick(nil)

        await eventually({ box.window.attachedSheet == nil }, "the sheet didn't close")
        XCTAssertEqual(cli.writes(), ["--json --set-app-options --app example --display-name Example Two"],
                       "the draft, as the sheet's own Save writes it")
        try await assertLanded(on: .appStoreConnectKey, box, settings)
    }

    /// The lowest row a button lands on, from the real Change menu of an
    /// Apple TV app: its last item names the Apple TV row, and lands there.
    func test_an_apple_tv_apps_change_menu_lands_on_the_apple_tv_row() async throws {
        let cli = try WindowStandIn(test: self)
        let (box, _, settings) = try await window(cli, on: .app("example-tv"))
        chooseInPicker("Open Apple TV settings", in: box, test: self,
                       roles: [kAXMenuButtonRole, kAXPopUpButtonRole],
                       picker: { $0.name == "Change the device for Build & Install" }) {
            settings.highlightedRow == .appleTV || box.window.title == "Settings"
        }
        try await assertLanded(on: .appleTV, box, settings)
    }

    /// An iPhone app's Change menu: its last item names Default device, and
    /// lands there.
    func test_an_iphone_apps_change_menu_lands_on_default_device() async throws {
        let cli = try WindowStandIn(test: self)
        let (box, _, settings) = try await window(cli, on: .app("example"))
        chooseInPicker("Open default device settings", in: box, test: self,
                       roles: [kAXMenuButtonRole, kAXPopUpButtonRole],
                       picker: { $0.name == "Change the device for Build & Install" }) {
            settings.highlightedRow == .defaultDevice || box.window.title == "Settings"
        }
        try await assertLanded(on: .defaultDevice, box, settings)
    }

    /// The sidebar's way in: the window opened on Settings has nothing
    /// highlighted, at the top of the page.
    func test_the_window_opened_on_settings_has_no_highlight() async throws {
        let cli = try WindowStandIn(test: self)
        let config = ConfigStore(runner: cli.cli.runner, notify: { _ in })
        config.postNote = { _ in }
        config.announce = { _ in }
        let settings = SettingsStore(runner: cli.cli.runner)
        settings.announce = { _ in }
        let box = hosted(ContentView(store: config, selection: .section(.settings), adminShell: NoAdminShell(),
                                     settings: settings)
                            .defaultAppStorage(throwawayDefaults("SettingsLandingTests")),
                         size: NSSize(width: Metrics.windowMinWidth, height: Metrics.windowMinHeight))
        await eventually({ config.hasLoadedApps && settings.settings != nil }, timeout: 10, "the window's reads")
        for _ in 0..<4 {
            XCTAssertNil(settings.highlightedRow, "a row highlighted with none asked for")
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        settle(box, seconds: 0.2)
        let top = try isInView(.checks, in: box.window)
        XCTAssertTrue(top, "Settings didn't open at its top")
        let low = try isInView(.appleTV, in: box.window)
        XCTAssertFalse(low, "Settings opened scrolled")
    }

    // MARK: Sheets and alerts

    /// Type `text` over what the field showing `value` holds, in `window`,
    /// then leave it.
    private func type(_ text: String, intoFieldShowing value: String, in window: NSWindow) throws {
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
        }
        let found = window.contentView.flatMap(fields(in:))?.first { $0.isEditable && $0.stringValue == value }
        let field = try XCTUnwrap(found, "no field showing \(value)")
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "no field editor")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = window.makeFirstResponder(nil)
    }

    private func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    /// An alert's words, as AppKit draws them.
    private func alertTexts(_ alert: NSWindow) -> [String] {
        views(in: alert.contentView).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
    }

    /// An alert's buttons, as AppKit draws them.
    private func alertButtons(_ alert: NSWindow) -> [NSButton] {
        views(in: alert.contentView).compactMap { $0 as? NSButton }.filter { !$0.isHidden && !$0.title.isEmpty }
    }
}
