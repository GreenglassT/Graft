import AppKit
import SwiftUI
import XCTest
@testable import Graft

// Free Apple ID mode, on the app's side.
//
// A config with no `signing:` section is a free Apple ID: Graft builds unsigned
// IPAs and pushes them into a LiveContainer the user's store installed, and the
// CLI refuses everything that signs. The app learns the mode from `--list`'s
// `account` event and disables what the CLI would refuse, with the reason
// (`PaidOnly`). These tests hold each surface to that, in both modes, and hold
// nil (not known yet) to disabling nothing.
//
// Shared helpers are in `AccountEventTests.swift`.

// MARK: - Paid-only gates, as values

@MainActor
final class PaidOnlyGateTests: XCTestCase {
    func test_a_sideload_app_cannot_build_on_a_free_account() {
        XCTAssertEqual(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .ios),
                       PaidOnly.sideloadApp)
        XCTAssertNil(AppDetailView.buildRefusal(delivery: .livecontainer, account: .free, platform: .ios))
        XCTAssertNil(AppDetailView.buildRefusal(delivery: .sideload, account: .paid, platform: .ios))
        XCTAssertNil(AppDetailView.buildRefusal(delivery: .sideload, account: nil, platform: .ios))
        // An Apple TV app is Sideload only: its refusal names no switch.
        XCTAssertEqual(AppDetailView.buildRefusal(delivery: .sideload, account: .free, platform: .tvos),
                       PaidOnly.sideloadTVApp)
        XCTAssertNil(AppDetailView.buildRefusal(delivery: .sideload, account: .paid, platform: .tvos))
    }

    /// The refusal names where the switch is, not "with Edit App…": on the
    /// app's page, the button on its device line; in Builds, the app's page.
    /// An Apple TV app's names none, since LiveContainer is for iPhone and
    /// iPad.
    func test_the_sideload_refusal_names_the_page_and_an_apple_tv_apps_no_switch() {
        XCTAssertEqual(PaidOnly.sideloadApp, "This app is set to Sideload, which needs a paid Apple Developer "
            + "account. Switch to LiveContainer on the device line changes its delivery.")
        XCTAssertEqual(PaidOnly.sideloadAppInBuilds, "This app is set to Sideload, which needs a paid Apple "
            + "Developer account. Switch it to LiveContainer on the app's page.")
        XCTAssertEqual(PaidOnly.sideloadRefusalInBuilds(.ios), PaidOnly.sideloadAppInBuilds)
        XCTAssertEqual(PaidOnly.sideloadRefusalInBuilds(.tvos), PaidOnly.sideloadTVApp)
        XCTAssertEqual(PaidOnly.sideloadTVApp, "This Apple TV app installs by Sideload only, which needs a paid "
            + "Apple Developer account.")
        XCTAssertEqual(PaidOnly.sideloadRefusal(.ios), PaidOnly.sideloadApp)
        XCTAssertEqual(PaidOnly.sideloadRefusal(.tvos), PaidOnly.sideloadTVApp)
    }

    private func app(delivery: DeliveryMode, autoProfile: Bool) throws -> AppRecord {
        let line = accountTestAppLine(delivery: delivery)
            .replacingOccurrences(of: #""auto_profile":false"#, with: #""auto_profile":\#(autoProfile)"#)
        guard case let .app(record)? = line.buildEvents().first else {
            throw XCTSkip("app fixture did not decode")
        }
        return record
    }

    func test_a_free_account_has_no_profile_to_name() throws {
        let app = try app(delivery: .sideload, autoProfile: false)
        XCTAssertEqual(AppDetailView.profileValue(app, account: .free), "not used")
        XCTAssertEqual(AppDetailView.profileValue(app, account: .paid), "manual")
        XCTAssertEqual(AppDetailView.profileValue(app, account: nil), "manual")
        XCTAssertEqual(AppDetailView.profileValue(try self.app(delivery: .sideload, autoProfile: true),
                                                  account: .paid), "auto")
    }

    /// Review #22: a per-app `profile:` outranks auto_profile, so the cell
    /// said "auto" for a build that signed with the hand-set file.
    func test_a_profile_override_is_named_instead_of_auto() throws {
        let line = accountTestAppLine(delivery: .sideload)
            .replacingOccurrences(of: #""auto_profile":false"#,
                                  with: #""auto_profile":true,"profile_override":"/Users/x/old.mobileprovision""#)
        guard case let .app(app)? = line.buildEvents().first else {
            return XCTFail("app fixture did not decode")
        }
        XCTAssertEqual(AppDetailView.profileValue(app, account: .paid), "old.mobileprovision")
        XCTAssertEqual(AppDetailView.profileValue(app, account: .free), "not used")
    }

    func test_a_null_override_still_reads_auto() throws {
        let line = accountTestAppLine(delivery: .sideload)
            .replacingOccurrences(of: #""auto_profile":false"#,
                                  with: #""auto_profile":true,"profile_override":null"#)
        guard case let .app(app)? = line.buildEvents().first else {
            return XCTFail("app fixture did not decode")
        }
        XCTAssertEqual(AppDetailView.profileValue(app, account: .paid), "auto")
    }

    /// A LiveContainer build is never signed, so on any account, and whatever
    /// `auto_profile` says, there is no profile to name.
    func test_a_livecontainer_app_has_no_profile_to_name() throws {
        for autoProfile in [false, true] {
            let app = try app(delivery: .livecontainer, autoProfile: autoProfile)
            for account in [AccountMode.paid, .free, nil] {
                XCTAssertEqual(AppDetailView.profileValue(app, account: account), "not used",
                               "auto_profile \(autoProfile), account \(String(describing: account))")
            }
        }
    }

    private func phone() throws -> DeviceRecord {
        let line = #"{"type":"device","udid":"00008030-0000000000000001","name":"Example Phone","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345","is_default":true}"#
        guard case let .device(record)? = line.buildEvents().first else {
            throw XCTSkip("device fixture did not decode")
        }
        return record
    }

    /// The bar says so ahead of everything else, the build options included:
    /// a dry run of a sideload app is refused too.
    func test_the_build_target_bar_names_the_refusal_first() throws {
        let devices = [try phone()]
        XCTAssertEqual(
            BuildTargetBar.target(devices: devices, delivery: .sideload, account: .free),
            .needsPaidAccount
        )
        XCTAssertEqual(
            BuildTargetBar.target(devices: devices, delivery: .sideload,
                                  notDelivering: .dryRun, account: .free),
            .needsPaidAccount
        )
        XCTAssertEqual(
            BuildTargetBar.target(devices: [], delivery: .sideload, account: .free),
            .needsPaidAccount, "nor does an empty bench change it"
        )
        XCTAssertEqual(
            BuildTargetBar.target(devices: devices, delivery: .livecontainer, account: .free),
            .device(name: "Example Phone", mode: "LiveContainer")
        )
        XCTAssertEqual(
            BuildTargetBar.target(devices: devices, delivery: .sideload, account: .paid),
            .device(name: "Example Phone", mode: "Sideload")
        )
        XCTAssertEqual(
            BuildTargetBar.target(devices: devices, delivery: .sideload, account: nil),
            .device(name: "Example Phone", mode: "Sideload")
        )
        XCTAssertTrue(BuildTarget.needsPaidAccount.needsAttention)
    }

    func test_the_edit_pickers_lock_only_where_there_is_no_choice() {
        XCTAssertTrue(EditAppSheet.deliveryLocked(original: .livecontainer, account: .free))
        XCTAssertFalse(EditAppSheet.deliveryLocked(original: .sideload, account: .free),
                       "a sideload app in a free config needs the picker to get out")
        XCTAssertFalse(EditAppSheet.deliveryLocked(original: .livecontainer, account: .paid))
        XCTAssertFalse(EditAppSheet.deliveryLocked(original: .livecontainer, account: nil))
    }

    private func build(app: String) throws -> BuildRecord {
        let line = #"{"type":"build-record","id":7,"timestamp":"2026-11-17T10:00:00","app":"\#(app)","bundle_id":"com.example.app","version":"1.0","tweaks":[],"ipa_path":"/b/x.ipa","ipa_sha256":null,"log_path":null,"signing_team":null,"udid":null,"success":true,"error":null,"target":"device"}"#
        guard case let .buildRecord(record)? = line.buildEvents().first else {
            throw XCTSkip("build-record fixture did not decode")
        }
        return record
    }

    /// By the app's mode now, which is what `--reinstall-build` reads.
    func test_a_reinstall_is_refused_only_for_a_sideload_app_on_a_free_account() async throws {
        let store = try await accountTestStore([
            accountTestAppLine(name: "side", delivery: .sideload), accountTestAppLine(name: "lc", delivery: .livecontainer),
            AppPageLayoutBTests.appLine(delivery: "sideload", platform: "tvos", name: "tv", displayName: "Example TV",
                                        bundleId: "com.example.tv"),
        ])
        let apps = store.apps
        XCTAssertEqual(BuildsView.reinstallRefusal(for: try build(app: "side"), apps: apps, account: .free),
                       PaidOnly.sideloadAppInBuilds, "Builds names the app's page")
        XCTAssertEqual(BuildsView.reinstallRefusal(for: try build(app: "tv"), apps: apps, account: .free),
                       PaidOnly.sideloadTVApp, "an Apple TV app's names no switch")
        XCTAssertEqual(BuildsView.refusalNote(PaidOnly.sideloadTVApp), "needs a paid account")
        XCTAssertEqual(BuildsView.refusalNote(PaidOnly.sideloadAppInBuilds), "needs a paid account")
        XCTAssertNil(BuildsView.reinstallRefusal(for: try build(app: "lc"), apps: apps, account: .free))
        XCTAssertNil(BuildsView.reinstallRefusal(for: try build(app: "side"), apps: apps, account: .paid))
        XCTAssertNil(BuildsView.reinstallRefusal(for: try build(app: "gone"), apps: apps, account: .free),
                     "an app gone from config is the CLI's other refusal, not this one")
    }

    func test_the_livecontainer_guidance_names_who_to_update_it_with() throws {
        func status(_ managedBy: String, instances: Bool) throws -> LCStatusRecord {
            let list = instances
                ? #"[{"bundle_id":"com.kdt.livecontainer.ABCDE12345","version":"3.8.14","role":"primary","wildcard_signed":false}]"#
                : "[]"
            let line = #"{"type":"lc-status","udid":"U","reachable":true,"instances":\#(list),"managed_by":"\#(managedBy)","latest":null,"update_available":false,"sources":{}}"#
            guard case let .lcStatus(s)? = line.buildEvents().first else {
                throw XCTSkip("lc-status fixture did not decode")
            }
            return s
        }
        let none = DeviceLiveContainerSection.freeAccountNotes(for: try status("unknown", instances: false))
        XCTAssertEqual(none, ["Install LiveContainer with SideStore or iloader, using your free Apple ID, "
                              + "then click Refresh."], "Refresh: the card has no Re-check")

        // D§6.2's shortened warnings, word for word.
        XCTAssertEqual(DeviceLiveContainerSection.freeAccountNotes(for: try status("unknown", instances: true)),
                       ["Installed by another tool. Update it with that tool."])
        XCTAssertEqual(DeviceLiveContainerSection.freeAccountNotes(for: try status("graft", instances: true)),
                       ["Installed with a paid account, which Graft needs to update it. Alternatively, reinstall "
                        + "it with SideStore or iloader."])
    }

    // MARK: F1 — Remove certificate and IPAs… wherever there is a LiveContainer

    private func lcStatus(_ managedBy: String, roles: [String]) throws -> LCStatusRecord {
        let ids = ["primary": "com.kdt.livecontainer.ABCDE12345", "2": "com.kdt.livecontainer2.ABCDE12345",
                   "legacy": "com.kdt.livecontainer"]
        let list = roles.map { #"{"bundle_id":"\#(ids[$0]!)","version":"3.8.14","role":"\#($0)","wildcard_signed":false}"# }
            .joined(separator: ",")
        let line = #"{"type":"lc-status","udid":"U","reachable":true,"instances":[\#(list)],"managed_by":"\#(managedBy)","latest":null,"update_available":false,"sources":{}}"#
        guard case let .lcStatus(s)? = line.buildEvents().first else {
            throw XCTSkip("lc-status fixture did not decode")
        }
        return s
    }

    /// The usual free setup — SideStore installed LiveContainer — gets ⋯ (its
    /// Remove certificate and IPAs…) and Set up, never behind "not
    /// AltStore-managed".
    /// Its device steps are in the Set Up sheet now, which a free Apple ID is
    /// offered there: they're the steps a SideStore phone takes anyway.
    func test_a_free_account_on_a_sidestore_phone_gets_set_up_and_remove() throws {
        let blocks = DeviceLiveContainerSection.blocks(
            for: try lcStatus("altstore", roles: ["primary"]), account: .free
        )
        XCTAssertEqual(blocks, [.altStoreNotice, .setUp, .more])
    }

    /// Nor did a phone with only LiveContainer2, or only the bare upstream
    /// id (a jailbreak or TrollStore install): both sat behind "has a primary".
    func test_a_free_account_without_a_primary_still_gets_remove() throws {
        for roles in [["2"], ["legacy"]] {
            let blocks = DeviceLiveContainerSection.blocks(
                for: try lcStatus("unknown", roles: roles), account: .free
            )
            XCTAssertEqual(blocks, [.freeNotes, .setUp, .more], "\(roles)")
        }
    }

    /// `--lc-clean` works on either account, so a paid account's phone with a
    /// LiveContainer has ⋯, AltStore's included. Set Up isn't offered over
    /// AltStore's copies, which the CLI won't replace.
    func test_a_paid_account_gets_remove_wherever_a_livecontainer_is_installed() throws {
        XCTAssertEqual(
            DeviceLiveContainerSection.blocks(for: try lcStatus("altstore", roles: ["primary"]), account: .paid),
            [.altStoreNotice, .more]
        )
        XCTAssertEqual(
            DeviceLiveContainerSection.blocks(for: try lcStatus("unknown", roles: ["2"]), account: .paid),
            [.setUp, .more]
        )
        XCTAssertEqual(
            DeviceLiveContainerSection.blocks(for: try lcStatus("unknown", roles: ["primary"]), account: .paid),
            [.setUp, .more]
        )
    }

    /// Nothing to remove, so nothing but the way to set it up. A paid
    /// account's phone with SideStore and no LiveContainer gets no Set Up
    /// either: `--lc-install` refuses wherever SideStore or AltStore is.
    func test_no_livecontainer_offers_nothing_to_remove() throws {
        XCTAssertEqual(
            DeviceLiveContainerSection.blocks(for: try lcStatus("altstore", roles: []), account: .free),
            [.altStoreNotice, .setUp]
        )
        XCTAssertEqual(
            DeviceLiveContainerSection.blocks(for: try lcStatus("altstore", roles: []), account: .paid),
            [.altStoreNotice]
        )
        XCTAssertEqual(
            DeviceLiveContainerSection.blocks(for: try lcStatus("unknown", roles: []), account: .free),
            [.freeNotes, .setUp]
        )
        XCTAssertEqual(
            DeviceLiveContainerSection.blocks(for: try lcStatus("unknown", roles: []), account: .paid),
            [.setUp]
        )
    }
}

// MARK: - Rendered surfaces

/// Each affected pane, hosted, in both accounts, read off the accessibility
/// tree (which skips when macOS is not serving it).
@MainActor
final class FreeAccountViewTests: XCTestCase {
    private func button(_ title: String, in nodes: [AccessibilityTree.Node]) -> AccessibilityTree.Node? {
        nodes.first { $0.role == kAXButtonRole && $0.name == title }
    }

    private func texts(_ nodes: [AccessibilityTree.Node]) -> [String] {
        nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
    }

    /// The LiveContainer card's ⋯, a menu button named for what it holds.
    private func more(in nodes: [AccessibilityTree.Node]) -> AccessibilityTree.Node? {
        nodes.first { $0.role == kAXMenuButtonRole && $0.name == DeviceLiveContainerSection.moreLabel }
    }

    // MARK: App pane

    private func appPane(
        delivery: DeliveryMode, account: AccountMode
    ) async throws -> [AccessibilityTree.Node] {
        try AccessibilityTree.requireServed()
        let config = try await accountTestStore([accountEventLine(account.rawValue), accountTestAppLine(delivery: delivery)])
        let app = try XCTUnwrap(config.apps.first)
        let pane = AppDetailView(
            app: app, runner: accountTestShell, store: config, artwork: ArtworkStore(runner: accountTestShell),
            devices: DevicesStore(runner: accountTestShell), tweaksStore: TweaksStore(runner: accountTestShell),
            staged: StagedIPAStore(runner: accountTestShell), appStore: AppStoreStore(runner: accountTestShell, shell: NoAdminShell()),
            liveContainer: LiveContainerStore(runner: accountTestShell),
            settings: SettingsStore(runner: accountTestShell), showSettings: { _ in },
            playCover: .inert
        )
        let box = hosted(pane, size: NSSize(width: 1000, height: 900))
        try await Task.sleep(nanoseconds: 500_000_000)
        settle(box, seconds: 0.2)
        return try AccessibilityTree.nodes(in: box.window)
    }

    func test_a_sideload_app_on_a_free_account_has_no_live_build_button() async throws {
        let nodes = try await appPane(delivery: .sideload, account: .free)
        let build = try XCTUnwrap(button("Build & Install", in: nodes), "the button is still shown")
        XCTAssertEqual(build.enabled, false)
        XCTAssertEqual(build.help, PaidOnly.sideloadApp)
        XCTAssertTrue(texts(nodes).contains(BuildTarget.needsPaidAccountLine), "\(texts(nodes))")
        // The way on, on the line.
        let switching = button(BuildTargetBar.switchLabel(to: .livecontainer), in: nodes)
        XCTAssertNotNil(switching, "no Switch to LiveContainer: \(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
        XCTAssertNotEqual(switching?.enabled, false)
    }

    func test_a_livecontainer_app_on_a_free_account_still_builds() async throws {
        let nodes = try await appPane(delivery: .livecontainer, account: .free)
        let build = try XCTUnwrap(button("Build & Install", in: nodes))
        XCTAssertNotEqual(build.enabled, false)
        XCTAssertFalse(texts(nodes).contains(BuildTarget.needsPaidAccountLine))
        XCTAssertNil(button(BuildTargetBar.switchLabel(to: .livecontainer), in: nodes))
    }

    func test_a_sideload_app_on_a_paid_account_still_builds() async throws {
        let nodes = try await appPane(delivery: .sideload, account: .paid)
        let build = try XCTUnwrap(button("Build & Install", in: nodes))
        XCTAssertNotEqual(build.enabled, false)
        XCTAssertFalse(texts(nodes).contains(BuildTarget.needsPaidAccountLine))
        XCTAssertNil(button(BuildTargetBar.switchLabel(to: .livecontainer), in: nodes))
    }

    // MARK: Edit sheet

    /// `keyPart` is the `settings` event's `app_store_connect`, as JSON text,
    /// or nil for no settings read at all. `platform`: the app's.
    private func editSheet(
        delivery: DeliveryMode, account: AccountMode, keyPart: String? = nil, platform: AppPlatform = .ios
    ) async throws -> [AccessibilityTree.Node] {
        let box = try await hostedEditSheet(delivery: delivery, account: account, keyPart: keyPart,
                                            platform: platform)
        return try AccessibilityTree.nodes(in: box.window)
    }

    private func hostedEditSheet(
        delivery: DeliveryMode, account: AccountMode, keyPart: String? = nil, platform: AppPlatform = .ios,
        onOpenSettings: (() -> Void)? = nil
    ) async throws -> Hosted {
        try AccessibilityTree.requireServed()
        var appLine = accountTestAppLine(delivery: delivery)
        if platform == .tvos {
            appLine = appLine.replacingOccurrences(of: #""delivery":"#, with: #""platform":"tvos","delivery":"#)
        }
        let config = try await accountTestStore([accountEventLine(account.rawValue), appLine])
        let app = try XCTUnwrap(config.apps.first)
        let settings = SettingsStore(runner: accountTestShell)
        if let keyPart {
            let line = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c","signing_profile":"/p","signing_team_id":"T","app_store_connect":\#(keyPart)}"#
            _ = try await settings.loadSettings(argsOverride: ["-c", "printf '%s\\n' '\(line)'"])
        }
        let box = hosted(EditAppSheet(
            app: app, store: config, liveContainer: LiveContainerStore(runner: accountTestShell),
            devices: DevicesStore(runner: accountTestShell), settings: settings, onClose: {},
            onOpenSettings: onOpenSettings
        ), width: 460)
        settle(box)
        return box
    }

    /// The Form's picker is a pop-up button whose value is the selection.
    private func deliveryPicker(in nodes: [AccessibilityTree.Node]) -> AccessibilityTree.Node? {
        nodes.first {
            $0.role == kAXPopUpButtonRole
                && [DeliveryMode.sideload.displayName, DeliveryMode.livecontainer.displayName]
                    .contains(($0.value as? String) ?? "")
        }
    }

    private static let autoProfileToggle = "Create the provisioning profile automatically"

    /// The profile switch, by its name: shown only for a Sideload app (D§6.4).
    private func autoProfileToggle(in nodes: [AccessibilityTree.Node]) -> AccessibilityTree.Node? {
        nodes.first { $0.role == kAXCheckBoxRole && $0.name == Self.autoProfileToggle }
    }

    private static let key = #"{"key_id":"K","issuer_id":"I","key_file":"/k.p8","key_file_exists":true}"#

    /// Review focus 2: on a free Apple ID a Sideload app's profile switch is
    /// shown, grayed, with the paid reason.
    func test_auto_provisioning_is_locked_on_a_free_account() async throws {
        let nodes = try await editSheet(delivery: .sideload, account: .free, keyPart: "null")
        let toggle = try XCTUnwrap(autoProfileToggle(in: nodes), "shown, not hidden")
        XCTAssertEqual(toggle.enabled, false)
        XCTAssertEqual(toggle.help, PaidOnly.autoProfile)
    }

    /// An Apple TV app's profile switch on a free Apple ID: locked, with the
    /// reason that's true for it. The person's own Xcode makes its profile,
    /// and LiveContainer has nothing for a TV (final review M7).
    func test_an_apple_tv_apps_profile_switch_on_a_free_account_says_xcode_makes_its_profile() async throws {
        XCTAssertEqual(PaidOnly.autoProfileTV, "With a free Apple ID, Xcode makes an Apple TV app's profile.")
        XCTAssertEqual(EditAppSheet.autoProfileLock(account: .free, settings: nil, current: false, platform: .tvos),
                       PaidOnly.autoProfileTV)
        XCTAssertEqual(EditAppSheet.autoProfileLock(account: .free, settings: nil, current: false, platform: .ios),
                       PaidOnly.autoProfile)
        let nodes = try await editSheet(delivery: .sideload, account: .free, keyPart: "null", platform: .tvos)
        let toggle = try XCTUnwrap(autoProfileToggle(in: nodes), "shown, not hidden")
        XCTAssertEqual(toggle.enabled, false)
        XCTAssertEqual(toggle.help, PaidOnly.autoProfileTV, "the Apple TV app's reason, not LiveContainer's")
    }

    /// D§6.4's B decision: the profile switch is for Sideload only,
    /// so a LiveContainer app has none, even with a paid account and a key.
    func test_the_profile_switch_is_absent_for_a_livecontainer_app_on_a_paid_account() async throws {
        let nodes = try await editSheet(delivery: .livecontainer, account: .paid, keyPart: Self.key)
        XCTAssertNil(autoProfileToggle(in: nodes))
        XCTAssertFalse(texts(nodes).contains(Self.autoProfileToggle), "\(texts(nodes))")
    }

    func test_auto_provisioning_needs_a_key_to_turn_on() async throws {
        let nodes = try await editSheet(delivery: .sideload, account: .paid, keyPart: "null")
        let toggle = try XCTUnwrap(autoProfileToggle(in: nodes))
        XCTAssertEqual(toggle.enabled, false)
        XCTAssertTrue(texts(nodes).contains("Needs an App Store Connect key."), "\(texts(nodes))")
    }

    /// D§6.4: without a key, the line, and beside it the button named for
    /// the row it opens Settings at, whole: the closure the app page passes
    /// closes the sheet and lands on the key.
    func test_without_a_key_the_key_settings_button_is_beside_the_line() async throws {
        var opened = 0
        let box = try await hostedEditSheet(delivery: .sideload, account: .paid, keyPart: "null",
                                            onOpenSettings: { opened += 1 })
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertTrue(texts(nodes).contains("Needs an App Store Connect key."), "\(texts(nodes))")
        let open = try XCTUnwrap(button("Open App Store Connect key settings", in: nodes),
                                 "\(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
        XCTAssertNotEqual(open.enabled, false, "not locked with the toggle")
        let shown = try XCTUnwrap(AccessibilityTree.frame(of: open), "no frame")
        let words = ("Open App Store Connect key settings" as NSString)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]).width
        XCTAssertGreaterThan(shown.width, words, "the label is cut: the button is \(shown.width) pt, its words \(words)")
        XCTAssertLessThanOrEqual(shown.maxX, box.window.frame.maxX + 0.5, "past the sheet's edge")
        try clickButton(named: "Open App Store Connect key settings", in: box.window)
        XCTAssertEqual(opened, 1)
    }

    func test_auto_provisioning_turns_on_with_a_key() async throws {
        let nodes = try await editSheet(delivery: .sideload, account: .paid, keyPart: Self.key)
        let toggle = try XCTUnwrap(autoProfileToggle(in: nodes), "present for a Sideload app")
        XCTAssertNotEqual(toggle.enabled, false)
        XCTAssertFalse(texts(nodes).contains("Needs an App Store Connect key."))
        XCTAssertNil(button("Open App Store Connect key settings", in: nodes))
    }

    /// Review focus 2: on a free Apple ID, Delivery is on the sheet, grayed
    /// at LiveContainer, with D§6.4's tag; the longer reason is its tooltip.
    func test_the_edit_picker_is_locked_for_a_livecontainer_app_on_a_free_account() async throws {
        let nodes = try await editSheet(delivery: .livecontainer, account: .free)
        let picker = try XCTUnwrap(deliveryPicker(in: nodes), "the picker is still shown")
        XCTAssertEqual(picker.enabled, false)
        XCTAssertEqual(picker.value as? String, DeliveryMode.livecontainer.displayName)
        XCTAssertEqual(picker.help, PaidOnly.sideload)
        XCTAssertTrue(texts(nodes).contains("Sideload needs a paid Apple Developer account."), "\(texts(nodes))")
        XCTAssertNil(autoProfileToggle(in: nodes), "LiveContainer: no profile switch")
    }

    func test_the_edit_picker_stays_live_for_a_sideload_app_on_a_free_account() async throws {
        let nodes = try await editSheet(delivery: .sideload, account: .free)
        let picker = try XCTUnwrap(deliveryPicker(in: nodes))
        XCTAssertNotEqual(picker.enabled, false, "it is how the app gets to LiveContainer")
        XCTAssertTrue(texts(nodes).contains("Sideload needs a paid Apple Developer account."), "\(texts(nodes))")
    }

    func test_the_edit_picker_is_live_on_a_paid_account() async throws {
        let nodes = try await editSheet(delivery: .livecontainer, account: .paid)
        let picker = try XCTUnwrap(deliveryPicker(in: nodes))
        XCTAssertNotEqual(picker.enabled, false)
        XCTAssertFalse(texts(nodes).contains("Sideload needs a paid Apple Developer account."))
    }

    // MARK: Device pane's LiveContainer section

    private static let udid = "00008030-0000000000000001"

    private func lcSection(
        account: AccountMode?, managedBy: String = "unknown",
        instance: (id: String, role: String)? = ("com.kdt.livecontainer.ABCDE12345", "primary"),
        latest: String = "3.8.14"
    ) async throws -> [AccessibilityTree.Node] {
        let box = try await hostedLCSection(account: account, managedBy: managedBy, instance: instance, latest: latest)
        return try AccessibilityTree.nodes(in: box.window)
    }

    /// The section `lcSection` reads, hosted, for a test that looks at
    /// its pixels too.
    private func hostedLCSection(
        account: AccountMode?, managedBy: String = "unknown",
        instance: (id: String, role: String)? = ("com.kdt.livecontainer.ABCDE12345", "primary"),
        latest: String = "3.8.14", wildcard: Bool = false
    ) async throws -> Hosted {
        try AccessibilityTree.requireServed()
        let device = #"{"type":"device","udid":"\#(Self.udid)","name":"Example Phone","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345","is_default":true}"#
        guard case let .device(record)? = device.buildEvents().first else {
            throw XCTSkip("device fixture did not decode")
        }
        // By default installed outside Graft, no store on the device: the case
        // where a paid account gets Install / Update and the checklist. A nil
        // `instance` is a device with no LiveContainer on it.
        let instances = instance.map {
            #"[{"bundle_id":"\#($0.id)","version":"3.8.14","role":"\#($0.role)","wildcard_signed":\#(wildcard)}]"#
        } ?? "[]"
        let status = #"{"type":"lc-status","udid":"\#(Self.udid)","reachable":true,"instances":\#(instances),"managed_by":"\#(managedBy)","latest":{"version":"\#(latest)","channel":"nightly"},"update_available":\#(latest != "3.8.14"),"sources":{"nightly":"https://example.invalid/source.json"}}"#
        let script = NSTemporaryDirectory() + "free_lc_status_\(UUID().uuidString).sh"
        try "#!/bin/sh\nprintf '%s\\n' '\(status)'\n"
            .write(toFile: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: script) }
        let store = LiveContainerStore(runner: CLIRunner(executable: URL(fileURLWithPath: script)))
        await store.load(udid: Self.udid)
        let box = hosted(
            DeviceLiveContainerSection(device: record, store: store, account: account,
                                       confirmingRemove: .constant(false)), width: 700
        )
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box)
        return box
    }

    /// D§6.2: LiveContainer in one line, Set up LiveContainer… and ⋯ beside
    /// it, and no Re-check (the header's Refresh re-reads it).
    func test_the_livecontainer_card_says_it_in_one_line() async throws {
        let nodes = try await lcSection(account: .paid)
        let shown = texts(nodes)
        XCTAssertTrue(shown.contains("LiveContainer 3.8.14 · up to date"), "\(shown)")
        XCTAssertFalse(shown.contains { $0.hasPrefix("Latest:") || $0.hasPrefix("Ready:") || $0.hasPrefix("Runs ") },
                       "\(shown)")
        XCTAssertNil(button("Re-check", in: nodes), "\(nodes.map(\.name))")
        XCTAssertNil(button("Clean up", in: nodes), "it's in ⋯: \(nodes.map(\.name))")
        XCTAssertNotNil(button("Set up LiveContainer…", in: nodes), "\(nodes.map(\.name))")
        XCTAssertNotNil(more(in: nodes), "⋯: \(nodes.map { "\($0.role) \($0.name)" })")

        let behind = texts(try await lcSection(account: .paid, latest: "3.9.0"))
        XCTAssertTrue(behind.contains("LiveContainer 3.8.14 · 3.9.0 available"), "\(behind)")

        let none = texts(try await lcSection(account: .paid, instance: nil))
        XCTAssertTrue(none.contains("LiveContainer not installed"), "\(none)")
        XCTAssertFalse(none.contains("Not installed"), "the line names what isn't installed: \(none)")
    }

    // MARK: The LiveContainer button

    /// The card's LiveContainer buttons, by name, as the tree lists them.
    private func liveContainerButtons(_ nodes: [AccessibilityTree.Node]) -> [String] {
        let names = [DeviceLiveContainerSection.installLabel, DeviceLiveContainerSection.updateLabel,
                     DeviceLiveContainerSection.setUpLabel]
        return nodes.filter { $0.role == kAXButtonRole && names.contains($0.name) }.map(\.name)
    }

    /// The button is named for what the device needs: Install
    /// LiveContainer… with none there, Update LiveContainer… with a newer
    /// release out, Set up LiveContainer… otherwise. On a free Apple ID the
    /// sheet installs nothing (SideStore or iloader installs and updates
    /// LiveContainer, as the line under it says), so the button is Set up
    /// LiveContainer… in every state. One button, whichever it is, and each
    /// opens the sheet.
    func test_the_livecontainer_button_is_named_for_what_the_device_needs() async throws {
        let none = try await lcSection(account: .paid, instance: nil)
        XCTAssertEqual(liveContainerButtons(none), ["Install LiveContainer…"])
        let behind = try await lcSection(account: .paid, latest: "3.9.0")
        XCTAssertEqual(liveContainerButtons(behind), ["Update LiveContainer…"])
        let current = try await lcSection(account: .paid)
        XCTAssertEqual(liveContainerButtons(current), ["Set up LiveContainer…"])
        let freeNone = try await lcSection(account: .free, instance: nil)
        XCTAssertEqual(liveContainerButtons(freeNone), ["Set up LiveContainer…"])
        let freeBehind = try await lcSection(account: .free, latest: "3.9.0")
        XCTAssertEqual(liveContainerButtons(freeBehind), ["Set up LiveContainer…"])
    }

    /// The app page's build bar names its LiveContainer button by this
    /// card's rule (`DeviceLiveContainerSection.setUpButton`), in the one
    /// state the bar shows one: a device without LiveContainer. On each
    /// account, free, paid and not known yet, the bar's button reads what
    /// this card's reads for the same device, as each draws it, and its
    /// tooltip, the bar's, names it as it reads.
    func test_the_app_pages_bar_names_the_livecontainer_button_as_the_device_page_does() async throws {
        for account in [AccountMode.free, .paid, nil] {
            let said = String(describing: account)
            let page = liveContainerButtons(try await lcSection(account: account, instance: nil))
            XCTAssertEqual(page.count, 1, "\(said): the card's one LiveContainer button: \(page)")
            let box = hosted(BuildTargetBar(
                target: .liveContainerMissing(name: "Example Phone", udid: Self.udid, kind: "iPhone",
                                              sideload: account == .paid),
                onSetUpLiveContainer: { _ in }, onChange: {}, account: account
            ), width: 900)
            settle(box)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let bar = liveContainerButtons(nodes)
            XCTAssertEqual(bar, page, "\(said): the bar's button reads as the device page's")
            XCTAssertEqual(BuildTargetBar.setUpButton(account: account).label, page.first, said)
            let help = nodes.first { $0.role == kAXButtonRole && $0.name == bar.first }?.help
            let label = try XCTUnwrap(page.first, said)
            XCTAssertTrue(help?.contains("waits. \(label) sets it up on this iPhone,") == true,
                          "\(said): the tooltip names the button as it reads: \(String(describing: help))")
            box.window.orderOut(nil)
        }
    }

    /// The height of the one button `view` draws, hosted alone, off the
    /// accessibility tree, as the card's are measured.
    private func buttonHeight<V: View>(_ view: V, named name: String) throws -> CGFloat {
        let box = hosted(view, width: 260)
        settle(box, seconds: 0.2)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let node = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name }, "\(name) alone")
        let frame = AccessibilityTree.frame(of: node)
        return try XCTUnwrap(frame, "\(name) alone has no frame").height
    }

    /// The share of the window's pixels in a saturated, bright color: the
    /// app's fill in a button. Nothing else on the card draws one.
    private func coloredShare(_ box: Hosted) throws -> Double {
        let content = try XCTUnwrap(box.window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        var colored = 0
        for x in 0..<picture.pixelsWide {
            for y in 0..<picture.pixelsHigh {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.saturationComponent > 0.45, color.brightnessComponent > 0.3 { colored += 1 }
            }
        }
        return Double(colored) / Double(picture.pixelsWide * picture.pixelsHigh)
    }

    /// The button is the regular size in each state, not small, and only
    /// Update LiveContainer… is filled: as a value (`SetUpButton.filled`,
    /// `filledStyle`) and on screen, where it draws the app's fill and the
    /// other two draw none. The pixels skip when a prominent button draws
    /// gray (the test host isn't the active app), and each state's are read
    /// with its own window key (`makeKeyForDrawing`): hosting the next state,
    /// or the probe, takes key from it.
    func test_the_livecontainer_button_is_regular_size_and_only_update_is_filled() async throws {
        let label = DeviceLiveContainerSection.setUpLabel
        let regular = try buttonHeight(Button(label) {}.buttonStyle(.bordered), named: label)
        let small = try buttonHeight(Button(label) {}.buttonStyle(.bordered).controlSize(.small), named: label)
        let prominent = try buttonHeight(Button(label) {}.buttonStyle(.borderedProminent), named: label)
        XCTAssertGreaterThan(regular, small + 1, "premise: a small button is shorter: \(regular) vs \(small)")

        let none = try await hostedLCSection(account: .paid, instance: nil)
        let behind = try await hostedLCSection(account: .paid, latest: "3.9.0")
        let current = try await hostedLCSection(account: .paid)
        let states: [(String, Hosted, CGFloat)] = [
            (DeviceLiveContainerSection.installLabel, none, regular),
            (DeviceLiveContainerSection.updateLabel, behind, prominent),
            (DeviceLiveContainerSection.setUpLabel, current, regular),
        ]
        for (name, box, height) in states {
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let node = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name }, name)
            let found = AccessibilityTree.frame(of: node)
            let frame = try XCTUnwrap(found, "\(name) has no frame")
            XCTAssertEqual(frame.height, height, accuracy: 1, "\(name): a regular button's height, not \(small)")
        }
        XCTAssertEqual(DeviceLiveContainerSection.SetUpButton.update.filled, true)
        XCTAssertEqual(DeviceLiveContainerSection.SetUpButton.install.filled, false)
        XCTAssertEqual(DeviceLiveContainerSection.SetUpButton.setUp.filled, false)
        XCTAssertTrue(type(of: DeviceLiveContainerSection.filledStyle) == FilledButtonStyle.self,
                      "prominent")

        // A stock prominent button, not `FilledButtonStyle`: the probe only
        // checks that this run draws fills at all. Its color is checked in
        // `ButtonTintTests`.
        let probe = hosted(Button(label) {}.buttonStyle(.borderedProminent).padding(8), width: 260)
        settle(probe, seconds: 0.2)
        let tint = try coloredShare(probe)
        guard tint > 0.1 else {
            throw XCTSkip("this run draws a prominent button without the tint (\(tint) colored): "
                          + "the test host isn't the active app, so a fill can't be seen")
        }
        takeDown(probe)
        var shares: [String: Double] = [:]
        for (name, box, _) in states {
            try makeKeyForDrawing(box, name)
            shares[name] = try coloredShare(box)
        }
        let update = shares[DeviceLiveContainerSection.updateLabel] ?? 0
        XCTAssertGreaterThan(update, 0.02, "Update LiveContainer… draws the tint: \(update)")
        for name in [DeviceLiveContainerSection.installLabel, DeviceLiveContainerSection.setUpLabel] {
            let share = shares[name] ?? 1
            XCTAssertLessThan(share, 0.005, "\(name) draws no tint: \(share)")
        }
    }

    /// Each LiveContainer button's tooltip says what it does: Update
    /// LiveContainer…'s its own sentence, the latest release over the copy
    /// on the device, never Install's; Install and Set up, Install's as
    /// before.
    func test_update_livecontainers_tooltip_says_what_update_does() async throws {
        let states: [(String, Hosted)] = [
            (DeviceLiveContainerSection.installLabel, try await hostedLCSection(account: .paid, instance: nil)),
            (DeviceLiveContainerSection.updateLabel, try await hostedLCSection(account: .paid, latest: "3.9.0")),
            (DeviceLiveContainerSection.setUpLabel, try await hostedLCSection(account: .paid)),
        ]
        var helps: [String: String] = [:]
        for (name, box) in states {
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let node = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name }, name)
            helps[name] = node.help
        }
        let install = DeviceLiveContainerSection.setUpHelp(account: .paid, name: "Example Phone")
        XCTAssertEqual(helps[DeviceLiveContainerSection.updateLabel],
                       "Install the latest LiveContainer over the copy on Example Phone, which keeps its apps, "
                       + "and copy its certificate there, then the steps on the device")
        XCTAssertEqual(helps[DeviceLiveContainerSection.installLabel], install, "Install's, as before")
        XCTAssertEqual(helps[DeviceLiveContainerSection.setUpLabel], install, "Set up's, as before")
    }

    /// Over a wildcard-signed copy, which can't be updated in place,
    /// Update LiveContainer…'s tooltip says what the install notes say of
    /// it: delete it first, which erases its data. Never that the update
    /// keeps its apps. The line under the copy names the button shown,
    /// Update.
    func test_update_over_a_wildcard_copy_says_it_must_be_deleted_first() async throws {
        let box = try await hostedLCSection(account: .paid, latest: "3.9.0", wildcard: true)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let found = nodes.first { $0.role == kAXButtonRole && $0.name == DeviceLiveContainerSection.updateLabel }
        let update = try XCTUnwrap(found, "premise: Update LiveContainer…: \(nodes.map(\.name))")
        let help = update.help ?? ""
        let shown = nodes.compactMap { $0.value as? String }
        XCTAssertEqual(help, "LiveContainer can't be updated in place because of how it was signed. Delete it on "
                       + "the device first (this erases its data), then install.")
        XCTAssertEqual(help, DeviceLiveContainerSection.wildcardNote(["LiveContainer"]), "the install notes' words")
        XCTAssertFalse(help.contains("keeps its apps"), help)
        XCTAssertTrue(shown.contains(DeviceLiveContainerSection.wildcardLine(button: .update)),
                      "the line under the copy names Update: \(shown)")
    }

    /// The install and certificate buttons are in the Set Up sheet now,
    /// whose free variant has neither (`LiveContainerSetUpTests`).
    func test_the_livecontainer_section_on_a_free_account_lists_and_offers_set_up() async throws {
        let nodes = try await lcSection(account: .free)
        XCTAssertNil(button(SetUpLiveContainerSheet.installLabel, in: nodes), "it's in the Set Up sheet")
        XCTAssertNil(button(SetUpLiveContainerSheet.pushLabel, in: nodes))
        let setUp = try XCTUnwrap(button(DeviceLiveContainerSection.setUpLabel, in: nodes), "\(texts(nodes))")
        XCTAssertNotEqual(setUp.enabled, false, "a free Apple ID's sheet is its steps")
        XCTAssertNotEqual(more(in: nodes)?.enabled, false, "⋯ works on either account")
        let shown = texts(nodes)
        XCTAssertTrue(shown.contains("LiveContainer 3.8.14 · up to date"), "what is installed is listed: \(shown)")
        XCTAssertTrue(shown.contains("Installed by another tool. Update it with that tool."), "\(shown)")
    }

    /// F1, rendered: a free Apple ID on a SideStore phone — the usual free
    /// setup — has ⋯, live, and the step that says where the certificate
    /// comes from.
    func test_a_sidestore_phone_on_a_free_account_has_remove() async throws {
        let nodes = try await lcSection(account: .free, managedBy: "altstore")
        let menu = try XCTUnwrap(more(in: nodes), "\(texts(nodes))")
        XCTAssertNotEqual(menu.enabled, false)
        let shown = texts(nodes)
        XCTAssertTrue(shown.contains(Self.storeHeadline), "\(shown)")
        XCTAssertNotNil(button(DeviceLiveContainerSection.setUpLabel, in: nodes),
                        "its device steps, SideStore's certificate first, are in the sheet: \(shown)")
    }

    /// What the device section says where SideStore or AltStore is on the
    /// device: the Set Up sheet's meaning (`SetUpLiveContainerSheet.altStoreNote`).
    private static let storeHeadline =
        "SideStore or AltStore is on this device: install or update LiveContainer with it."

    /// `managed_by: altstore` means the store is on the device, LiveContainer
    /// or not. With none installed, the notice said "Managed by SideStore or
    /// AltStore — update it there": nothing was there to manage or update.
    func test_a_store_phone_without_livecontainer_says_to_install_it_with_the_store() async throws {
        for account in [AccountMode.paid, .free] {
            let nodes = try await lcSection(account: account, managedBy: "altstore", instance: nil)
            let shown = texts(nodes)
            XCTAssertTrue(shown.contains("LiveContainer not installed"), "\(account): \(shown)")
            XCTAssertTrue(shown.contains(Self.storeHeadline), "\(account): \(shown)")
            XCTAssertTrue(shown.contains("Add this source there, then install or update LiveContainer from it:"),
                          "\(account): \(shown)")
            XCTAssertFalse(shown.contains { $0.contains("Managed by") || $0.contains("update it there") },
                           "\(account): \(shown)")
        }
    }

    /// The source's Copy says what it copies, for VoiceOver and its tooltip
    /// (2.3.2): "Copy" alone didn't. Never pressed here: no test touches the
    /// pasteboard.
    func test_the_sources_copy_button_says_what_it_copies() async throws {
        let nodes = try await lcSection(account: .paid, managedBy: "altstore", instance: nil)
        let copy = try XCTUnwrap(button(DeviceLiveContainerSection.copySourceLabel, in: nodes), "\(nodes.map(\.name))")
        XCTAssertEqual(DeviceLiveContainerSection.copySourceLabel, "Copy the LiveContainer source URL")
        XCTAssertEqual(copy.help, DeviceLiveContainerSection.copySourceLabel)
    }

    /// And a phone whose only LiveContainer is LiveContainer2.
    func test_a_phone_with_only_livecontainer2_on_a_free_account_has_remove() async throws {
        let nodes = try await lcSection(
            account: .free, instance: ("com.kdt.livecontainer2.ABCDE12345", "2")
        )
        XCTAssertNotEqual(try XCTUnwrap(more(in: nodes)).enabled, false)
    }

    func test_the_livecontainer_section_sets_up_on_a_paid_account() async throws {
        let nodes = try await lcSection(account: .paid)
        let setUp = try XCTUnwrap(button(DeviceLiveContainerSection.setUpLabel, in: nodes), "\(texts(nodes))")
        XCTAssertNotEqual(setUp.enabled, false)
        XCTAssertNil(button(SetUpLiveContainerSheet.installLabel, in: nodes), "it's in the Set Up sheet")
        XCTAssertNil(button("Remove certificate", in: nodes), "the sheet's tick, or the reminder's")
        XCTAssertFalse(texts(nodes).contains { $0.contains("needs a paid Apple Developer account") })
    }

    // MARK: Settings

    /// `reportsKey` false is a CLI from before `--set-portal`: no
    /// `app_store_connect` on the event, so the key row says to update Graft.
    /// The key's form shows only while adding or replacing a key (D§6.3).
    private func settingsPane(
        account: AccountMode, reportsKey: Bool = false, storedKey: Bool = false
    ) async throws -> [AccessibilityTree.Node] {
        try AccessibilityTree.requireServed()
        let settings = SettingsStore(runner: accountTestShell)
        let stored = storedKey
            ? #"{"key_id":"ABCDE12345","issuer_id":"00000000-0000-0000-0000-000000000000","key_file":"/tmp/AuthKey_ABCDE12345.p8","key_file_exists":true}"#
            : "null"
        let key = reportsKey ? #","app_store_connect":\#(stored),"graft_version":"1.1.0""# : ""
        let line = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":null,"signing_profile":null,"signing_team_id":null\#(key)}"#
        _ = try await settings.loadSettings(argsOverride: ["-c", "printf '%s\\n' '\(line)'"])
        settings.reseedDraftIfIdle()
        let pane = SettingsView(
            store: settings, devicesStore: DevicesStore(runner: accountTestShell),
            appStore: AppStoreStore(runner: accountTestShell, shell: NoAdminShell()), account: account
        )
        let box = hosted(pane, size: NSSize(width: 900, height: 1400))
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box)
        return try AccessibilityTree.nodes(in: box.window)
    }

    func test_settings_shows_the_account_and_locks_signing_on_a_free_account() async throws {
        let nodes = try await settingsPane(account: .free)
        let shown = texts(nodes)
        XCTAssertTrue(shown.contains(AccountMode.free.summary), "\(shown)")
        XCTAssertEqual(shown.filter { $0 == PaidOnly.settings }.count, 1, "one shared line: \(shown)")
        let fields = nodes.filter { $0.role == kAXTextFieldRole }
        XCTAssertEqual(fields.count, 3, "the three signing fields are still shown; a free Apple ID has no tvOS profile")
        XCTAssertTrue(fields.allSatisfy { $0.enabled == false }, "\(fields.map(\.enabled))")
    }

    /// The App Store Connect key is paid-only like signing: its row shown,
    /// Add key… disabled with the reason, and no form, on a free Apple ID
    /// (D§6.3: the disabled form goes).
    func test_the_app_store_connect_key_is_locked_on_a_free_account() async throws {
        let nodes = try await settingsPane(account: .free, reportsKey: true)
        XCTAssertEqual(texts(nodes).filter { $0 == PaidOnly.settings }.count, 1, "\(texts(nodes))")
        XCTAssertTrue(texts(nodes).contains(AppStoreConnectSection.notSetLine), "\(texts(nodes))")
        let add = try XCTUnwrap(button(AppStoreConnectSection.addLabel, in: nodes), "\(nodes.map(\.name))")
        XCTAssertEqual(add.enabled, false)
        XCTAssertEqual(add.help, PaidOnly.settings)
        let fields = nodes.filter { $0.role == kAXTextFieldRole }
        XCTAssertEqual(fields.count, 3, "three signing fields; no tvOS profile, Key ID or Issuer ID")
        XCTAssertTrue(fields.allSatisfy { $0.enabled == false }, "\(fields.map(\.enabled))")
        XCTAssertNil(button("Choose…", in: nodes), "no form")
    }

    /// Setting a key is paid-only; removing one is not. The CLI deliberately
    /// allows `--clear-portal` on a free config — a key left over from a paid
    /// membership is the user's to take out — so Remove… stays enabled.
    func test_a_free_account_can_still_remove_a_stored_key() async throws {
        let nodes = try await settingsPane(account: .free, reportsKey: true, storedKey: true)
        XCTAssertEqual(button(AppStoreConnectSection.replaceLabel, in: nodes)?.enabled, false, "Replace… is paid only")
        XCTAssertNil(button("Save and test", in: nodes), "no form")
        let remove = try XCTUnwrap(button("Remove…", in: nodes), "\(nodes.map(\.name))")
        XCTAssertNotEqual(remove.enabled, false, "Remove… is locked on a free account")
    }

    func test_removing_is_offered_whatever_the_account() {
        XCTAssertTrue(AppStoreConnectSection.offersRemove(saving: false))
        XCTAssertFalse(AppStoreConnectSection.offersRemove(saving: true), "not mid-save")
        XCTAssertTrue(AppStoreConnectSection.removeMessage(account: .free).contains("free Apple ID"))
        XCTAssertEqual(AppStoreConnectSection.removeMessage(account: .paid), AppStoreConnectSection.removeMessage)
        XCTAssertEqual(AppStoreConnectSection.removeMessage(account: nil), AppStoreConnectSection.removeMessage)
    }

    func test_the_app_store_connect_key_is_editable_on_a_paid_account() async throws {
        let nodes = try await settingsPane(account: .paid, reportsKey: true)
        XCTAssertFalse(texts(nodes).contains(PaidOnly.settings))
        XCTAssertTrue(texts(nodes).contains(AppStoreConnectSection.notSetLine), "\(texts(nodes))")
        let add = try XCTUnwrap(button(AppStoreConnectSection.addLabel, in: nodes), "\(nodes.map(\.name))")
        XCTAssertNotEqual(add.enabled, false)
        let fields = nodes.filter { $0.role == kAXTextFieldRole }
        XCTAssertEqual(fields.count, 4, "the form waits for Add key…")
        XCTAssertTrue(fields.allSatisfy { $0.enabled != false })
    }

    /// The CLI's version, from the `--settings` read the pane already makes.
    func test_settings_shows_the_cli_version() async throws {
        let nodes = try await settingsPane(account: .paid, reportsKey: true)
        XCTAssertTrue(texts(nodes).contains { $0.hasSuffix("command-line tool 1.1.0") }, "\(texts(nodes))")
    }

    func test_settings_shows_the_account_and_edits_signing_on_a_paid_account() async throws {
        let nodes = try await settingsPane(account: .paid)
        let shown = texts(nodes)
        XCTAssertTrue(shown.contains(AccountMode.paid.summary), "\(shown)")
        XCTAssertFalse(shown.contains(PaidOnly.settings))
        let fields = nodes.filter { $0.role == kAXTextFieldRole }
        XCTAssertEqual(fields.count, 4, "certificate, profile, Team ID, and Settings › Apple TV's tvOS profile")
        XCTAssertTrue(fields.allSatisfy { $0.enabled != false })
    }
}

// MARK: - A refusal that is reached anyway

@MainActor
final class PaidAccountRefusalTests: XCTestCase {
    /// What the CLI prints when a paid-only verb reaches it on a free config,
    /// verbatim (Rich's 80-column wraps included, trailing spaces trimmed), and
    /// what a banner shows: the CLI's own sentence, not a terminal transcript.
    ///
    /// Regenerated from `config.paid_account_required` → `cli._fatal` at an
    /// 80-column `err_console`, for the default config of a user called
    /// `example`. The hint it replaced ("…answer yes, or add a signing:
    /// section (cert, cert_password_env, profile, team_id)…") was two CLI
    /// revisions old and nothing noticed, because the test checked only the
    /// message's opening words — hence the checks on the hint below.
    private static let stderr = """
    error: --delivery sideload needs a paid Apple Developer Program membership; this
    config is set up for a free Apple ID (it has no signing: section)
      hint: with a paid membership, run `graft --init` and answer yes: it asks for
    your .p12 and profile and adds a signing: section to
    /Users/example/.config/graft/config.yaml, keeping its apps, repos and settings.
    Apps with no delivery: key are given delivery: livecontainer, so they stay in
    LiveContainer. With a free Apple ID, deliver apps into LiveContainer (delivery:
    livecontainer)
    """

    func test_a_refusal_reaches_the_banner_as_the_clis_sentence() async throws {
        let escaped = Self.stderr.replacingOccurrences(of: "'", with: "'\\''")
        let store = ConfigStore(runner: accountTestShell, cliArgs: ["-c", "true"], notify: { _ in })
        do {
            try await store.addAppManual(
                name: "x", bundleId: "com.example.x", displayName: nil, delivery: .sideload,
                addArgsOverride: ["-c", "printf '%s' '\(escaped)' >&2; exit 2"]
            )
            XCTFail("the refusal did not throw")
        } catch {
            let message = error.localizedDescription
            XCTAssertTrue(
                message.hasPrefix("--delivery sideload needs a paid Apple Developer Program "
                                  + "membership; this config is set up for a free Apple ID"),
                message
            )
            XCTAssertFalse(message.contains("error:"), message)
            XCTAssertFalse(message.contains("\n"), "re-flowed, not 80-column: \(message)")
            XCTAssertTrue(message.contains("With a paid membership, run `graft --init` and "
                                           + "answer yes: it asks for your .p12 and profile"), message)
            XCTAssertTrue(message.contains("keeping its apps, repos and settings. Apps with no "
                                           + "delivery: key are given delivery: livecontainer"), message)
            XCTAssertTrue(message.hasSuffix("With a free Apple ID, deliver apps into LiveContainer "
                                            + "(delivery: livecontainer)"), message)
        }
    }
}

// MARK: - Edit App's Settings button and a draft not saved

/// The bug this guards: Edit App's Open App Store Connect key settings closed
/// the sheet and dropped what was typed. With changes not saved, it asks
/// "Save changes before opening Settings?", with Save (the default) and
/// Cancel and no more words. Save writes the draft as the sheet's Save does,
/// then opens Settings; Cancel leaves the sheet and the draft; a refused Save
/// keeps the sheet, the draft and the error, and Settings waits. With nothing
/// to save, it goes straight to Settings.
///
/// And another: after a save with warnings, Done closed the sheet over a
/// change typed since, and the Settings button opened Settings over it.
/// Each compares the draft against what was just saved, and asks first:
/// Done "Save changes before closing?", the Settings button its own
/// question.
@MainActor
final class EditAppSaveBeforeSettingsTests: XCTestCase {
    private typealias Node = AccessibilityTree.Node

    /// What the sheet's closures were called with.
    private final class Calls {
        var opened = 0
        var closed = 0
    }

    override func setUp() async throws {
        try AccessibilityTree.requireServed()
    }

    /// A stand-in `graft`: `example`, a Sideload app, on a paid account;
    /// `--set-app-options` logged, refused while `refuse` exists beside it,
    /// and warned about (`warning`) while `warn` does.
    /// `advanced`: from a CLI that reports the advanced options, so the form
    /// has Version number, Minimum iOS and the key lists.
    private func cli(advanced: Bool = false) throws -> ScriptCLI {
        let app = advanced
            ? AdvancedOptionsTests.appLine(advanced: [:])
                .replacingOccurrences(of: #""delivery":"livecontainer""#, with: #""delivery":"sideload""#)
            : accountTestAppLine(delivery: .sideload)
        return try ScriptCLI("""
            d=$(dirname "$0")
            case " $* " in
              *" --set-app-options "*)
                if [ -e "$d/refuse" ]; then printf 'error: config.yaml is read-only\\n' >&2; exit 2; fi
                if [ -e "$d/warn" ]; then
                  printf '%s\\n' '{"type":"log","source":"warning","line":"\(Self.warning)"}'
                fi
                printf '%s\\n' '{"type":"app-updated","name":"example","changed":["display_name","app_version","minimum_ios","info_plist"]}' ;;
              *" --list "*) printf '%s\\n' '\(accountEventLine("paid"))' '\(app)' ;;
            esac
            exit 0
            """, test: self)
    }

    private func refuse(_ cli: ScriptCLI) {
        FileManager.default.createFile(atPath: cli.log.deletingLastPathComponent().appending(path: "refuse").path,
                                       contents: nil)
    }

    /// What `--set-app-options` warns about while `warn` is on.
    private static let warning = "example will make its own provisioning profile once an App Store Connect "
        + "key is set"

    /// The same line as the sheet shows it: a sentence.
    private static let warningShown = EditAppSheet.warningLine(warning)

    /// `--set-app-options` warns while this is on.
    private func warn(_ cli: ScriptCLI, _ on: Bool) {
        let file = cli.log.deletingLastPathComponent().appending(path: "warn")
        if on {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func writes(_ cli: ScriptCLI) -> [String] {
        cli.argv().filter { $0.contains(CLIContract.Flag.setAppOptions) }
    }

    /// The sheet for `example`, with settings that have no App Store Connect
    /// key, so it draws the key's Settings button. `named`: a name already
    /// typed, a change not saved; `change`: any other. Any alert still up is
    /// ended before the window goes.
    private func sheet(_ cli: ScriptCLI, named: String? = nil,
                       change: ((inout AppOptionsDraft) -> Void)? = nil) async throws -> (box: Hosted, calls: Calls) {
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        store.postNote = { _ in }
        _ = try await store.loadApps()
        let app = try XCTUnwrap(store.apps.first)
        let settings = SettingsStore(runner: accountTestShell)
        let line = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c","signing_profile":"/p","signing_team_id":"T","app_store_connect":null}"#
        _ = try await settings.loadSettings(argsOverride: ["-c", "printf '%s\\n' '\(line)'"])
        var edit: AppOptionsDraft?
        if named != nil || change != nil {
            var draft = AppOptionsDraft(app: app)
            if let named { draft.edited.displayName = named }
            change?(&draft)
            edit = draft
        }
        let calls = Calls()
        let box = hosted(EditAppSheet(
            app: app, store: store, liveContainer: LiveContainerStore(runner: accountTestShell),
            devices: DevicesStore(runner: accountTestShell), settings: settings,
            onClose: { calls.closed += 1 }, onOpenSettings: { calls.opened += 1 }, edit: edit
        ), size: NSSize(width: 460, height: 900))
        let window = box.window
        addTeardownBlock { window.attachedSheet.map { window.endSheet($0) } }
        settle(box)
        return (box, calls)
    }

    private func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    /// The question, once it's up: its words and buttons, as AppKit draws
    /// them.
    private func question(over box: Hosted) async throws -> (window: NSWindow, words: [String], buttons: [NSButton]) {
        await eventually({ box.window.attachedSheet != nil }, "no question")
        let alert = try XCTUnwrap(box.window.attachedSheet)
        let words = views(in: alert.contentView).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
        let buttons = views(in: alert.contentView).compactMap { $0 as? NSButton }
            .filter { !$0.isHidden && !$0.title.isEmpty }
        return (alert, words, buttons)
    }

    /// The Name field's value and Save's state, off the tree.
    private func draftShown(in box: Hosted) throws -> (name: String?, saveEnabled: Bool?) {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let name = nodes.first { $0.role == kAXTextFieldRole && $0.name == EditAppSheet.nameLabel }
        let save = nodes.first { $0.role == kAXButtonRole && $0.name == "Save" }
        return (name?.value as? String, save?.enabled)
    }

    private static let open = "Open App Store Connect key settings"

    /// The question's words and buttons, exactly; Save is the default.
    /// Cancel closes it and leaves the sheet and what was typed, with
    /// nothing written and Settings not opened.
    func test_with_a_change_not_saved_it_asks_and_cancel_keeps_the_sheet_and_the_draft() async throws {
        let cli = try cli()
        let (box, calls) = try await sheet(cli, named: "Example Two")

        try clickButton(named: Self.open, in: box.window)
        let asked = try await question(over: box)
        XCTAssertEqual(asked.words, ["Save changes before opening Settings?"], "its words, and no more")
        XCTAssertEqual(asked.buttons.map(\.title).sorted(), ["Cancel", "Save"], "its buttons")
        let save = try XCTUnwrap(asked.buttons.first { $0.title == "Save" })
        XCTAssertEqual(save.keyEquivalent, "\r", "Save is the default")
        // Long enough for a write the button started to reach the stand-in.
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(calls.opened, 0, "Settings opened before the answer")
        XCTAssertEqual(writes(cli), [], "written before the answer")

        try XCTUnwrap(asked.buttons.first { $0.title == "Cancel" }).performClick(nil)
        await eventually({ box.window.attachedSheet == nil }, "Cancel didn't close the question")
        settle(box, seconds: 0.2)
        XCTAssertEqual(calls.opened, 0, "Cancel opened Settings")
        XCTAssertEqual(calls.closed, 0, "Cancel closed the sheet")
        XCTAssertEqual(writes(cli), [], "Cancel wrote the draft")
        let shown = try draftShown(in: box)
        XCTAssertEqual(shown.name, "Example Two", "the draft is gone")
        XCTAssertEqual(shown.saveEnabled, true, "the sheet's Save has nothing to save")
    }

    /// Save writes the draft as the sheet's own Save does, once, then opens
    /// Settings (which closes the sheet).
    func test_save_writes_the_draft_then_opens_settings() async throws {
        let cli = try cli()
        let (box, calls) = try await sheet(cli, named: "Example Two")

        try clickButton(named: Self.open, in: box.window)
        let asked = try await question(over: box)
        try XCTUnwrap(asked.buttons.first { $0.title == "Save" }).performClick(nil)
        await eventually({ calls.opened == 1 }, "Settings didn't open after the save")

        XCTAssertEqual(writes(cli), ["--json --set-app-options --app example --display-name Example Two"],
                       "the draft, as the sheet's Save writes it")
        XCTAssertEqual(calls.closed, 0, "closed as well as opening Settings")
        settle(box, seconds: 0.3)
        XCTAssertEqual(calls.opened, 1, "Settings opened twice")
    }

    /// A save the CLI refuses: the sheet stays, with what was typed and the
    /// refusal in its banner, and Settings doesn't open.
    func test_a_refused_save_keeps_the_sheet_the_draft_and_the_error() async throws {
        let cli = try cli()
        refuse(cli)
        let (box, calls) = try await sheet(cli, named: "Example Two")

        try clickButton(named: Self.open, in: box.window)
        let asked = try await question(over: box)
        try XCTUnwrap(asked.buttons.first { $0.title == "Save" }).performClick(nil)
        await eventually({ self.writes(cli).count == 1 }, "the save never ran")
        await eventually({
            ((try? AccessibilityTree.texts(in: box.window)) ?? []).contains { $0.contains("config.yaml is read-only") }
        }, "the refusal isn't on the sheet")
        settle(box, seconds: 0.3)

        XCTAssertEqual(calls.opened, 0, "Settings opened over a failed save")
        XCTAssertEqual(calls.closed, 0, "the sheet closed")
        let shown = try draftShown(in: box)
        XCTAssertEqual(shown.name, "Example Two", "the draft is gone")
        XCTAssertNil(box.window.attachedSheet, "a question is still up")
    }

    /// With nothing to save it goes straight to Settings, with no question.
    func test_with_nothing_to_save_it_goes_straight_to_settings() async throws {
        let cli = try cli()
        let (box, calls) = try await sheet(cli)

        try clickButton(named: Self.open, in: box.window)
        settle(box, seconds: 0.3)
        XCTAssertEqual(calls.opened, 1, "Settings didn't open")
        XCTAssertNil(box.window.attachedSheet, "it asked with nothing to save")
        XCTAssertEqual(writes(cli), [])
    }

    private static let fixFirst = "Fix this or cancel your changes before opening Settings."

    /// The key this class's change Save can't send is about: an Info.plist
    /// key with no value, whose row is far below the key button in the form.
    private static let blockedKey = "UIExampleKey"

    /// The sheet over that change, from a CLI that reports the advanced
    /// options.
    private func blockedSheet(_ cli: ScriptCLI) async throws -> (box: Hosted, calls: Calls) {
        try await sheet(cli) { draft in
            draft.edited.infoPlist = PlistList(rows: [PlistEntry(key: Self.blockedKey, kind: .text)])
        }
    }

    /// A node's frame on screen, top-left based.
    private func frame(_ node: Node?, _ what: String) throws -> CGRect {
        let found = node.flatMap(AccessibilityTree.frame(of:))
        return try XCTUnwrap(found, "\(what) has no frame")
    }

    /// The form's part in view: the sheet's tallest scroll area.
    private func formInView(_ nodes: [Node]) throws -> CGRect {
        let areas = nodes.filter { $0.role == kAXScrollAreaRole }.compactMap(AccessibilityTree.frame(of:))
        return try XCTUnwrap(areas.max { $0.height < $1.height }, "no scroll area")
    }

    private func text(_ value: String, in nodes: [Node]) -> Node? {
        nodes.first { $0.role == kAXStaticTextRole && ($0.value as? String) == value }
    }

    /// Whether `value` is a line on the sheet, for a wait: a read that
    /// fails is no line yet, and the wait goes on.
    private func shows(_ value: String, in box: Hosted) -> Bool {
        ((try? AccessibilityTree.texts(in: box.window)) ?? []).contains(value)
    }

    /// The sheet's lines, read once, outside any assert: a read that fails
    /// fails the test, so an assert that a line is gone can't pass on it.
    private func lines(in box: Hosted) throws -> [String] {
        try AccessibilityTree.texts(in: box.window)
    }

    /// Scroll the form to its top.
    private func scrollFormToTop(in box: Hosted) throws {
        let scrolls = views(in: box.window.contentView).compactMap { $0 as? NSScrollView }
        let scroll = try XCTUnwrap(scrolls.max { $0.frame.height < $1.frame.height }, "no scroll view")
        let document = try XCTUnwrap(scroll.documentView, "the form's document")
        let clip = scroll.contentView
        let top = document.isFlipped ? 0 : max(0, document.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        scroll.reflectScrolledClipView(clip)
        settle(box, seconds: 0.2)
    }

    /// Press the key button as a person would: the form scrolled from its
    /// top down to the button, which the advanced options' rows put under
    /// the form's fold. The key's problem, far below, is then out of view.
    private func pressKeyButton(in box: Hosted) async throws {
        try scrollFormToTop(in: box)
        try scrollIntoView(button: Self.open, in: box)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let form = try formInView(nodes)
        let open = try frame(nodes.first { $0.role == kAXButtonRole && $0.name == Self.open }, Self.open)
        XCTAssertTrue(form.contains(CGPoint(x: open.midX, y: open.midY)), "premise: the key button in view, \(open) in \(form)")
        // Out of view: drawn below the form's part in view, or not drawn.
        let before = text(AdvancedOptions.needsValue, in: nodes).flatMap(AccessibilityTree.frame(of:))
        let outOfView = before.map { !form.contains($0) } ?? true
        XCTAssertTrue(outOfView, "premise: the key's problem is out of view, \(String(describing: before)) in \(form)")
        try clickButton(named: Self.open, in: box.window)
        // An await, not only a settle: what the press starts on the main
        // actor (the scroll, 50 ms on) runs only while the test waits.
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(box, seconds: 0.2)
    }

    /// The line, once it shows, and the frames of the line, of the key's
    /// problem and of the form's part in view.
    private func line(in box: Hosted, _ why: String) async throws -> (node: Node?, said: CGRect, problem: CGRect, form: CGRect) {
        await eventually({ self.shows(Self.fixFirst, in: box) }, why)
        settle(box, seconds: 0.3)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let node = text(Self.fixFirst, in: nodes)
        let said = try frame(node, "the line")
        let problem = try frame(text(AdvancedOptions.needsValue, in: nodes), "the key's problem")
        return (node, said, problem, try formInView(nodes))
    }

    /// Type `text` over what `field` holds, then leave it.
    private func type(_ text: String, into field: NSTextField, in box: Hosted) throws {
        XCTAssertTrue(box.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "no field editor")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(box, seconds: 0.1)
        _ = box.window.makeFirstResponder(nil)
        settle(box, seconds: 0.2)
    }

    /// The editable field showing `value`, as AppKit holds it. Found with no
    /// click: a click into a field waits on a mouse-up a test never queues.
    private func field(showing value: String, in box: Hosted) throws -> NSTextField {
        let fields = views(in: box.window.contentView).compactMap { $0 as? NSTextField }.filter(\.isEditable)
        return try XCTUnwrap(fields.first { $0.stringValue == value }, "no field showing \(value)")
    }

    /// A key row's Value field: the editable field nearest under its Key
    /// field.
    private func valueField(under key: NSTextField, in box: Hosted) throws -> NSTextField {
        let keyFrame = key.convert(key.bounds, to: nil)
        // Window coordinates rise upward: under the key is lower.
        let under = views(in: box.window.contentView).compactMap { $0 as? NSTextField }
            .filter { $0.isEditable && $0 !== key }
            .map { (field: $0, frame: $0.convert($0.bounds, to: nil)) }
            .filter { $0.frame.maxY <= keyFrame.minY + 1 }
        let nearest = under.min { keyFrame.minY - $0.frame.maxY < keyFrame.minY - $1.frame.maxY }
        return try XCTUnwrap(nearest?.field, "no field under the key's")
    }

    /// A change Save can't send, far below the key button in the form: the
    /// button asks nothing, the sheet and the draft stay, Settings doesn't
    /// open, and the line right under the key's problem says why, scrolled
    /// into view with it. A second press scrolls to it again.
    func test_over_a_problem_save_waits_on_it_asks_nothing_and_says_why_under_the_problem() async throws {
        let cli = try cli(advanced: true)
        let (box, calls) = try await blockedSheet(cli)

        try await pressKeyButton(in: box)
        XCTAssertNil(box.window.attachedSheet, "it asked over changes Save can't send")
        XCTAssertEqual(calls.opened, 0, "Settings opened")
        XCTAssertEqual(calls.closed, 0, "the sheet closed")
        XCTAssertEqual(writes(cli), [], "something was written")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let key = nodes.first { $0.role == kAXTextFieldRole && ($0.value as? String) == Self.blockedKey }
        XCTAssertNotNil(key, "the draft's key is gone")
        let save = nodes.first { $0.role == kAXButtonRole && $0.name == "Save" }
        XCTAssertEqual(save?.enabled, false, "premise: Save waits on the problem")

        let shown = try await line(in: box, "no line saying why")
        XCTAssertEqual(shown.node?.help, Self.fixFirst, "its whole text in its tooltip")
        let (said, problem, form) = (shown.said, shown.problem, shown.form)
        XCTAssertGreaterThanOrEqual(said.minY, problem.maxY - 0.5, "the line isn't under the problem's")
        XCTAssertLessThan(said.minY - problem.maxY, 12, "the line isn't right under the problem's")
        XCTAssertEqual(said.minX, problem.minX, accuracy: 1, "the line doesn't start where the problem's does")
        XCTAssertTrue(form.contains(problem) && form.contains(said), "not scrolled into view: \(problem), \(said) in \(form)")

        try await pressKeyButton(in: box)
        let again = try await line(in: box, "a second press took the line away")
        XCTAssertTrue(again.form.contains(again.problem) && again.form.contains(again.said),
                      "a second press didn't scroll to it: \(again.problem), \(again.said) in \(again.form)")
        XCTAssertNil(box.window.attachedSheet, "a second press asked")
        XCTAssertEqual(calls.opened, 0, "a second press opened Settings")
        XCTAssertEqual(calls.closed, 0, "a second press closed the sheet")
    }

    /// The line is about the draft as it was: a change that leaves the
    /// problem takes it away, the next press brings it back, and fixing the
    /// problem takes it away with the problem's own line.
    func test_a_change_to_the_draft_takes_the_line_away_and_so_does_fixing_the_problem() async throws {
        let cli = try cli(advanced: true)
        let (box, calls) = try await blockedSheet(cli)
        try await pressKeyButton(in: box)
        _ = try await line(in: box, "no line saying why")

        try type("UIExampleOtherKey", into: try field(showing: Self.blockedKey, in: box), in: box)
        await eventually({ !self.shows(Self.fixFirst, in: box) }, "a change to the draft left the line")
        let renamed = try lines(in: box)
        XCTAssertTrue(renamed.contains(AdvancedOptions.needsValue), "premise: the renamed key still needs a value")

        try await pressKeyButton(in: box)
        _ = try await line(in: box, "a press after a change showed no line")

        let value = try valueField(under: try field(showing: "UIExampleOtherKey", in: box), in: box)
        XCTAssertEqual(value.stringValue, "", "premise: the key's empty Value field")
        try type("example", into: value, in: box)
        await eventually({ !self.shows(Self.fixFirst, in: box) }, "fixing the problem left the line")
        let fixed = try lines(in: box)
        XCTAssertFalse(fixed.contains(AdvancedOptions.needsValue), "premise: the value fixed the problem")
        XCTAssertEqual(calls.opened, 0, "Settings opened")
        XCTAssertEqual(calls.closed, 0, "the sheet closed")
        XCTAssertEqual(writes(cli), [], "something was written")
    }

    // MARK: Done, after a save with warnings

    /// The first save in these tests: the typed name.
    private static let namedSave = "--json --set-app-options --app example --display-name Example Two"

    /// The sheet over `cli` with "Example Two" typed as its name, saved by
    /// its Save, which the CLI warns about: the sheet stays, with the
    /// warning and Done.
    private func warnedSave(_ cli: ScriptCLI) async throws -> (box: Hosted, calls: Calls) {
        warn(cli, true)
        let (box, calls) = try await sheet(cli, named: "Example Two")
        try clickButton(named: "Save", in: box.window)
        await eventually({ self.shows(Self.warningShown, in: box) }, "the save's warning isn't on the sheet")
        settle(box, seconds: 0.2)
        XCTAssertEqual(writes(cli), [Self.namedSave], "premise: the warned save")
        XCTAssertEqual(calls.closed, 0, "premise: the sheet stays over the warning")
        return (box, calls)
    }

    /// The editable field VoiceOver names `label`, as AppKit holds it: the
    /// one drawn where the tree draws that field. Found with no click.
    private func field(named label: String, in box: Hosted) throws -> NSTextField {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let drawn = try frame(nodes.first { $0.role == kAXTextFieldRole && $0.name == label }, "the \(label) field")
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        let middle = CGPoint(x: drawn.midX, y: drawn.midY)
        let fields = views(in: box.window.contentView).compactMap { $0 as? NSTextField }.filter(\.isEditable)
        let found = fields.first { field in
            let r = box.window.convertToScreen(field.convert(field.bounds, to: nil))
            return CGRect(x: r.minX, y: screenHeight - r.maxY, width: r.width, height: r.height).contains(middle)
        }
        return try XCTUnwrap(found, "no field drawn where \(label) is, \(drawn)")
    }

    /// Done, once the sheet has had time to act on it: what it starts on
    /// the main actor runs only while the test waits.
    private func pressDone(in box: Hosted) async throws {
        try clickButton(named: EditAppSheet.doneLabel, in: box.window)
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(box, seconds: 0.2)
    }

    /// After a save with warnings, a name typed since: Done asks "Save
    /// changes before closing?", with Save (the default) and Cancel and no
    /// more words, and nothing is written or closed before the answer.
    /// Cancel goes back to the sheet with the name kept.
    func test_after_a_warned_save_done_asks_before_dropping_a_change_and_cancel_keeps_it() async throws {
        let cli = try cli()
        let (box, calls) = try await warnedSave(cli)
        try type("Example Three", into: try field(showing: "Example Two", in: box), in: box)

        try clickButton(named: EditAppSheet.doneLabel, in: box.window)
        let asked = try await question(over: box)
        XCTAssertEqual(asked.words, ["Save changes before closing?"], "its words, and no more")
        XCTAssertEqual(asked.buttons.map(\.title).sorted(), ["Cancel", "Save"], "its buttons")
        let save = try XCTUnwrap(asked.buttons.first { $0.title == "Save" })
        XCTAssertEqual(save.keyEquivalent, "\r", "Save is the default")
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(calls.closed, 0, "Done closed before the answer")
        XCTAssertEqual(writes(cli), [Self.namedSave], "written before the answer")

        try XCTUnwrap(asked.buttons.first { $0.title == "Cancel" }).performClick(nil)
        await eventually({ box.window.attachedSheet == nil }, "Cancel didn't close the question")
        settle(box, seconds: 0.2)
        XCTAssertEqual(calls.closed, 0, "Cancel closed the sheet")
        XCTAssertEqual(calls.opened, 0, "Cancel opened Settings")
        XCTAssertEqual(writes(cli), [Self.namedSave], "Cancel wrote the change")
        let shown = try draftShown(in: box)
        XCTAssertEqual(shown.name, "Example Three", "the change is gone")
    }

    /// Done's question's Save writes the change made since the warned save,
    /// and only that, as the sheet's Save does: here a Version number, with
    /// the name already saved. Then the sheet closes.
    func test_after_a_warned_save_dones_save_writes_only_the_change_since_then_closes() async throws {
        let cli = try cli(advanced: true)
        let (box, calls) = try await warnedSave(cli)
        try type("99.0", into: try field(named: AdvancedOptions.versionLabel, in: box), in: box)
        warn(cli, false)

        try clickButton(named: EditAppSheet.doneLabel, in: box.window)
        let asked = try await question(over: box)
        XCTAssertEqual(asked.words, ["Save changes before closing?"], "premise: Done's question")
        try XCTUnwrap(asked.buttons.first { $0.title == "Save" }).performClick(nil)
        await eventually({ calls.closed == 1 }, "Done's Save didn't close the sheet")

        XCTAssertEqual(writes(cli), [Self.namedSave, "--json --set-app-options --app example --app-version 99.0"],
                       "the change since the save, and only it")
        XCTAssertEqual(calls.opened, 0, "Settings opened")
    }

    /// When the warned save was the Settings button's question's, Done was
    /// to open Settings: after a change, its question's Save writes it,
    /// then opens Settings, not only closing the sheet.
    func test_after_the_settings_questions_warned_save_dones_save_goes_on_to_settings() async throws {
        let cli = try cli()
        warn(cli, true)
        let (box, calls) = try await sheet(cli, named: "Example Two")
        try clickButton(named: Self.open, in: box.window)
        let first = try await question(over: box)
        try XCTUnwrap(first.buttons.first { $0.title == "Save" }).performClick(nil)
        await eventually({ self.shows(Self.warningShown, in: box) }, "the save's warning isn't on the sheet")
        await eventually({ box.window.attachedSheet == nil }, "the question stayed up")
        settle(box, seconds: 0.2)
        XCTAssertEqual(calls.opened, 0, "premise: Settings waits for Done")
        try type("Example Three", into: try field(showing: "Example Two", in: box), in: box)
        warn(cli, false)

        try clickButton(named: EditAppSheet.doneLabel, in: box.window)
        let asked = try await question(over: box)
        XCTAssertEqual(asked.words, ["Save changes before closing?"], "premise: Done's question")
        try XCTUnwrap(asked.buttons.first { $0.title == "Save" }).performClick(nil)
        await eventually({ calls.opened == 1 }, "Done's Save didn't go on to Settings")

        XCTAssertEqual(calls.closed, 0, "the sheet closed, and Settings didn't open")
        XCTAssertEqual(writes(cli), [Self.namedSave, "--json --set-app-options --app example --display-name Example Three"])
    }

    /// After a save with warnings, the Settings button asks its own
    /// question over a change made since, and with that change taken back,
    /// goes straight to Settings.
    func test_after_a_warned_save_the_settings_button_asks_over_a_change_made_since() async throws {
        let cli = try cli()
        let (box, calls) = try await warnedSave(cli)
        try type("Example Three", into: try field(showing: "Example Two", in: box), in: box)

        try clickButton(named: Self.open, in: box.window)
        let asked = try await question(over: box)
        XCTAssertEqual(asked.words, ["Save changes before opening Settings?"], "the Settings button's question")
        try XCTUnwrap(asked.buttons.first { $0.title == "Cancel" }).performClick(nil)
        await eventually({ box.window.attachedSheet == nil }, "Cancel didn't close the question")
        settle(box, seconds: 0.2)
        XCTAssertEqual(calls.opened, 0, "Cancel opened Settings")

        try type("Example Two", into: try field(showing: "Example Three", in: box), in: box)
        try clickButton(named: Self.open, in: box.window)
        settle(box, seconds: 0.3)
        XCTAssertNil(box.window.attachedSheet, "it asked with nothing changed since the save")
        XCTAssertEqual(calls.opened, 1, "Settings didn't open")
        XCTAssertEqual(writes(cli), [Self.namedSave])
    }

    /// After a save with warnings, with nothing changed since, Done closes
    /// the sheet, with no question.
    func test_after_a_warned_save_with_nothing_changed_since_done_closes() async throws {
        let cli = try cli()
        let (box, calls) = try await warnedSave(cli)

        try await pressDone(in: box)
        XCTAssertNil(box.window.attachedSheet, "it asked with nothing to save")
        XCTAssertEqual(calls.closed, 1, "Done didn't close the sheet")
        XCTAssertEqual(calls.opened, 0)
        XCTAssertEqual(writes(cli), [Self.namedSave])
    }

    private static let fixBeforeClosing = "Fix this or change it back before closing."

    /// A frame's place, for a failure's message: its top and left edges.
    private func edges(_ rect: CGRect) -> String { "y \(rect.minY), x \(rect.minX)" }

    /// `line`, once it shows, under `problem`'s line: the frames of both and
    /// of the form's part in view.
    private func placed(_ line: String, under problem: String, in box: Hosted, _ why: String) async throws
        -> (node: Node?, said: CGRect, problem: CGRect, form: CGRect) {
        await eventually({ self.shows(line, in: box) }, why)
        settle(box, seconds: 0.3)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let node = text(line, in: nodes)
        let said = try frame(node, "the line")
        let above = try frame(text(problem, in: nodes), "the problem's line")
        return (node, said, above, try formInView(nodes))
    }

    /// The line sits right under the problem's, from its left edge, and
    /// both are in the form's part in view.
    private func assertUnder(_ shown: (node: Node?, said: CGRect, problem: CGRect, form: CGRect), _ line: String,
                             file: StaticString = #filePath, lineNumber: UInt = #line) {
        let (said, problem, form) = (shown.said, shown.problem, shown.form)
        XCTAssertEqual(shown.node?.help, line, "its whole text in its tooltip", file: file, line: lineNumber)
        XCTAssertGreaterThanOrEqual(said.minY, problem.maxY - 0.5, "the line isn't under the problem's: "
                                    + "\(edges(said)) vs \(edges(problem))", file: file, line: lineNumber)
        XCTAssertLessThan(said.minY - problem.maxY, 12, "the line isn't right under the problem's: "
                          + "\(edges(said)) vs \(edges(problem))", file: file, line: lineNumber)
        XCTAssertEqual(said.minX, problem.minX, accuracy: 1, "the line doesn't start where the problem's does",
                       file: file, line: lineNumber)
        XCTAssertTrue(form.contains(problem) && form.contains(said),
                      "not in view: \(problem), \(said) in \(form)", file: file, line: lineNumber)
    }

    /// After a save with warnings, a Version number typed since that Save
    /// can't send: Done asks nothing, closes nothing and writes nothing,
    /// and "Fix this or change it back before closing." shows right under
    /// the version's problem, in view, as the Settings button's line does.
    func test_after_a_warned_save_done_over_a_problem_says_why_under_it_and_closes_nothing() async throws {
        let cli = try cli(advanced: true)
        let (box, calls) = try await warnedSave(cli)
        try type("1.2.x", into: try field(named: AdvancedOptions.versionLabel, in: box), in: box)
        let typed = try lines(in: box)
        XCTAssertTrue(typed.contains(AdvancedOptions.versionProblem), "premise: the version is a problem")

        try await pressDone(in: box)
        XCTAssertNil(box.window.attachedSheet, "it asked over a change Save can't send")
        XCTAssertEqual(calls.closed, 0, "the sheet closed")
        XCTAssertEqual(calls.opened, 0, "Settings opened")
        XCTAssertEqual(writes(cli), [Self.namedSave], "something was written")
        let shown = try await placed(Self.fixBeforeClosing, under: AdvancedOptions.versionProblem, in: box,
                                     "no line saying why")
        assertUnder(shown, Self.fixBeforeClosing)
        let after = try lines(in: box)
        XCTAssertFalse(after.contains(Self.fixFirst), "the Settings button's line as well")
    }

    // MARK: The line under each kind of problem

    /// A key list's own problem: one Info.plist key whose value takes the
    /// list past 16 KB (`AdvancedOptions.tooLarge`), every row fine.
    private static let largeValue = String(repeating: "x", count: 17_000)
    private static let largeKey = "UIExampleKey"

    /// Scroll the form to its end.
    private func scrollFormToBottom(in box: Hosted) throws {
        let scrolls = views(in: box.window.contentView).compactMap { $0 as? NSScrollView }
        let scroll = try XCTUnwrap(scrolls.max { $0.frame.height < $1.frame.height }, "no scroll view")
        let document = try XCTUnwrap(scroll.documentView, "the form's document")
        let clip = scroll.contentView
        let end = document.isFlipped ? max(0, document.frame.height - clip.bounds.height) : 0
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: end))
        scroll.reflectScrolledClipView(clip)
        settle(box, seconds: 0.2)
    }

    /// Press the key button as a person would: the form scrolled from its
    /// top down to the button. What the press starts on the main actor runs
    /// only while the test waits.
    private func pressOpen(in box: Hosted) async throws {
        try scrollFormToTop(in: box)
        try scrollIntoView(button: Self.open, in: box)
        try clickButton(named: Self.open, in: box.window)
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(box, seconds: 0.2)
    }

    /// Over `change`, whose one problem Save waits on reads `problem`: the
    /// Settings button asks nothing, opens and closes nothing and writes
    /// nothing, and its line sits right under the problem's, both in view.
    private func assertSettingsLine(under problem: String, file: StaticString = #filePath, line: UInt = #line,
                                    change: @escaping (inout AppOptionsDraft) -> Void) async throws {
        let cli = try cli(advanced: true)
        let (box, calls) = try await sheet(cli, change: change)
        try await pressOpen(in: box)
        XCTAssertNil(box.window.attachedSheet, "it asked over changes Save can't send", file: file, line: line)
        XCTAssertEqual(calls.opened, 0, "Settings opened", file: file, line: line)
        XCTAssertEqual(calls.closed, 0, "the sheet closed", file: file, line: line)
        XCTAssertEqual(writes(cli), [], "something was written", file: file, line: line)
        let shown = try await placed(Self.fixFirst, under: problem, in: box, "no line saying why")
        assertUnder(shown, Self.fixFirst, file: file, lineNumber: line)
    }

    /// The Settings button over a Version number Save can't send: its line
    /// right under the version's problem, in view.
    func test_the_settings_buttons_line_sits_under_a_version_number_problem() async throws {
        try await assertSettingsLine(under: AdvancedOptions.versionProblem) { $0.edited.appVersion = "1.2.x" }
    }

    /// The same over a Minimum iOS Save can't send.
    func test_the_settings_buttons_line_sits_under_a_minimum_ios_problem() async throws {
        try await assertSettingsLine(under: AdvancedOptions.minimumIOSProblem) { $0.edited.minimumIOS = "99" }
    }

    /// The same over a key list's own problem, under the list's line.
    func test_the_settings_buttons_line_sits_under_a_key_lists_own_problem() async throws {
        try await assertSettingsLine(under: AdvancedOptions.tooLarge) { draft in
            draft.edited.infoPlist = PlistList(rows: [PlistEntry(key: Self.largeKey, value: .text(Self.largeValue))])
        }
    }

    /// After a save with warnings, a Minimum iOS typed since that Save can't
    /// send: Done asks nothing, closes nothing and writes nothing more, and
    /// its line sits right under the problem's, in view. (A Version number:
    /// `test_after_a_warned_save_done_over_a_problem_says_why_under_it_and_closes_nothing`.)
    func test_dones_line_sits_under_a_minimum_ios_problem() async throws {
        let cli = try cli(advanced: true)
        let (box, calls) = try await warnedSave(cli)
        try type("99", into: try field(named: AdvancedOptions.minimumOSLabel(.ios), in: box), in: box)

        try await pressDone(in: box)
        XCTAssertNil(box.window.attachedSheet, "it asked over a change Save can't send")
        XCTAssertEqual(calls.closed, 0, "the sheet closed")
        XCTAssertEqual(calls.opened, 0, "Settings opened")
        XCTAssertEqual(writes(cli), [Self.namedSave], "something was written")
        let shown = try await placed(Self.fixBeforeClosing, under: AdvancedOptions.minimumIOSProblem, in: box,
                                     "no line saying why")
        assertUnder(shown, Self.fixBeforeClosing)
    }

    /// After a save with warnings of a name and one Info.plist key, a value
    /// typed since that takes the list past 16 KB: Done asks nothing,
    /// closes nothing and writes nothing more, and its line sits right
    /// under the list's own problem, in view.
    func test_dones_line_sits_under_a_key_lists_own_problem() async throws {
        let cli = try cli(advanced: true)
        warn(cli, true)
        let (box, calls) = try await sheet(cli, named: "Example Two") { draft in
            draft.edited.infoPlist = PlistList(rows: [PlistEntry(key: Self.largeKey, value: .text("x"))])
        }
        try clickButton(named: "Save", in: box.window)
        await eventually({ self.shows(Self.warningShown, in: box) }, "the save's warning isn't on the sheet")
        settle(box, seconds: 0.2)
        XCTAssertEqual(writes(cli).count, 1, "premise: the warned save")
        try scrollFormToBottom(in: box)
        let value = try valueField(under: try field(showing: Self.largeKey, in: box), in: box)
        XCTAssertEqual(value.stringValue, "x", "premise: the key's Value field")
        try type(Self.largeValue, into: value, in: box)

        try await pressDone(in: box)
        XCTAssertNil(box.window.attachedSheet, "it asked over a change Save can't send")
        XCTAssertEqual(calls.closed, 0, "the sheet closed")
        XCTAssertEqual(calls.opened, 0, "Settings opened")
        XCTAssertEqual(writes(cli).count, 1, "something was written: \(writes(cli))")
        let shown = try await placed(Self.fixBeforeClosing, under: AdvancedOptions.tooLarge, in: box,
                                     "no line saying why")
        assertUnder(shown, Self.fixBeforeClosing)
    }
}
