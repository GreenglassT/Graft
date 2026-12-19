import SwiftUI
import XCTest
@testable import Graft

/// Apple TV (2.6): the records with and without the new fields, the build
/// bar's devices per platform, the Add Apple TV sheet's states, the device
/// row and page, and Edit App's locks.
final class AppleTVTests: XCTestCase {
    private static let tv = "0000XXXX-XXXXXXXXXXXXXX0A"
    private static let phone = "0000XXXX-XXXXXXXXXXXXXX01"

    private static let tvLine = """
    {"type":"device","udid":"\(tv)","name":"Example TV","model":"AppleTV14,1",\
    "model_name":"Apple TV 4K (3rd generation)","ios_version":null,"os_version":"27.0",\
    "connection_type":"Network","device_class":"appletv","reachable":false,\
    "livecontainer_bundle_id":null,"livecontainer_known":false,"is_default":false,\
    "developer_mode":true}
    """

    private static let phoneLine = """
    {"type":"device","udid":"\(phone)","name":"Example iPhone","model":"iPhone16,1",\
    "ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":null}
    """

    private func device(_ line: String) throws -> DeviceRecord {
        guard case let .device(record) = try BuildEvent.decode(line: line) else {
            XCTFail("not a device event"); throw CancellationError()
        }
        return record
    }

    /// Forget's token (`AppleTVStore.forgottenUDID`) against a listing
    /// (hands-on C9): nothing without a token, nothing while the TV is still
    /// listed, and the TV's UDID once a listing leaves it out, whether that
    /// listing is the reload after Forget or one that landed before it.
    func test_forgotten_and_gone_names_the_tv_only_once_a_listing_leaves_it_out() throws {
        let tv = try device(Self.tvLine)
        let phone = try device(Self.phoneLine)
        XCTAssertNil(ContentView.forgottenAndGone(nil, listed: [phone]), "no Forget is waiting")
        XCTAssertNil(ContentView.forgottenAndGone(nil, listed: [phone, tv]), "no Forget is waiting")
        XCTAssertNil(ContentView.forgottenAndGone(Self.tv, listed: [phone, tv]), "the TV is still listed")
        XCTAssertEqual(ContentView.forgottenAndGone(Self.tv, listed: [phone]), Self.tv, "the listing left the TV out")
        XCTAssertEqual(ContentView.forgottenAndGone(Self.tv, listed: []), Self.tv, "an empty listing leaves it out too")
    }

    // MARK: records

    func test_a_tv_decodes_with_its_tvos_version_and_reachability() throws {
        let tv = try device(Self.tvLine)
        XCTAssertTrue(tv.isAppleTV)
        XCTAssertEqual(tv.platform, .tvos)
        XCTAssertEqual(tv.osLabel, "tvOS 27.0")
        XCTAssertFalse(tv.isReachable)
        XCTAssertEqual(tv.modelName, "Apple TV 4K (3rd generation)")
        XCTAssertEqual(tv.kindName, "Apple TV")
    }

    func test_an_iphone_from_a_cli_before_2_6_still_decodes_as_ios() throws {
        let phone = try device(Self.phoneLine)
        XCTAssertFalse(phone.isAppleTV)
        XCTAssertEqual(phone.platform, .ios)
        XCTAssertTrue(phone.isReachable)
        XCTAssertEqual(phone.osLabel, "iOS 26.1")
    }

    func test_an_iphone_with_no_ios_version_is_still_refused() {
        let line = """
        {"type":"device","udid":"\(Self.phone)","name":"x","model":"iPhone16,1",\
        "ios_version":null,"connection_type":"USB"}
        """
        XCTAssertThrowsError(try BuildEvent.decode(line: line).deviceOrThrow())
    }

    func test_an_app_s_platform_defaults_to_ios() throws {
        let base = """
        {"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest",\
        "tweaks":[],"display_name":null,"delivery":"sideload","auto_profile":false,\
        "keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,\
        "compression_level":6
        """
        guard case let .app(old) = try BuildEvent.decode(line: base + "}"),
              case let .app(tv) = try BuildEvent.decode(line: base + #","platform":"tvos"}"#),
              case let .app(odd) = try BuildEvent.decode(line: base + #","platform":"watchos"}"#)
        else { return XCTFail("not app events") }
        XCTAssertEqual(old.platform, .ios)
        XCTAssertEqual(tv.platform, .tvos)
        XCTAssertEqual(odd.platform, .ios, "an unknown platform costs the platform, not the app")
    }

    func test_the_pairing_events_decode() throws {
        guard case let .appleTVFound(found) = try BuildEvent.decode(
            line: #"{"type":"appletv-found","name":"Example TV","identifier":"P-1"}"#),
              case let .appleTVPin(pin) = try BuildEvent.decode(
            line: #"{"type":"appletv-pin","name":"Example TV"}"#),
              case let .appleTVPaired(paired) = try BuildEvent.decode(
            line: #"{"type":"appletv-paired","udid":"U","replaced":true,"registered":false}"#),
              case let .appleTVPairFailed(failed) = try BuildEvent.decode(
            line: #"{"type":"appletv-pair-failed","kind":"appletv-pin-refused","message":"m"}"#),
              case let .deviceForgotten(forgotten) = try BuildEvent.decode(
            line: #"{"type":"device-forgotten","udid":"U","note":"n"}"#)
        else { return XCTFail("an Apple TV event didn't decode") }
        XCTAssertEqual(found.identifier, "P-1")
        XCTAssertEqual(pin.name, "Example TV")
        XCTAssertEqual(paired.replaced, true)
        XCTAssertEqual(failed.kind, "appletv-pin-refused")
        XCTAssertEqual(forgotten.note, "n")
        XCTAssertEqual(paired.registered, false)
    }

    /// Graft never registers a device (Decision 4 reversed, 2026-12-01): no
    /// flag to send, no event to read.
    func test_there_is_no_register_flag_or_event() {
        XCTAssertFalse(CLIContract.Flag.all.contains("--register-device"))
        XCTAssertFalse(CLIContract.Flag.all.contains("--yes"))
        XCTAssertFalse(CLIContract.eventsHandled.contains("device-registered"))
    }

    func test_a_tv_says_whether_the_account_has_it_and_an_older_cli_says_nothing() throws {
        XCTAssertNil(try device(Self.tvLine).registered)
        let yes = try device(Self.tvLine.replacingOccurrences(of: #""developer_mode":true}"#,
                                                             with: #""developer_mode":true,"registered":true}"#))
        XCTAssertEqual(yes.registered, true)
    }

    // MARK: the developer-portal steps, unless the account has the TV

    func test_the_steps_show_unless_the_account_has_the_tv() {
        XCTAssertTrue(AppleTVDetailView.showsPortalSteps(registered: nil))
        XCTAssertTrue(AppleTVDetailView.showsPortalSteps(registered: false))
        XCTAssertFalse(AppleTVDetailView.showsPortalSteps(registered: true))
    }

    /// Spec 7.10: a lead and three numbered steps; with a key, step 2 says
    /// Graft makes the profile. Graft never registers a device.
    func test_the_portal_steps_are_a_lead_and_three_numbered_steps() {
        XCTAssertEqual(AddAppleTVSheet.portalLead,
                       "Add this Apple TV to your developer account (Graft never registers devices):")
        let none = AddAppleTVSheet.portalSteps(hasKey: false)
        XCTAssertEqual(none, [
            "developer.apple.com › Devices › +: platform tvOS, this UDID.",
            "Profiles › +: tvOS App Development, your wildcard App ID, your Apple Development certificate, "
                + "this Apple TV. Generate and download it.",
            "Choose it in Settings › Apple TV › tvOS profile.",
        ])
        let keyed = AddAppleTVSheet.portalSteps(hasKey: true)
        XCTAssertEqual(keyed.count, 3)
        XCTAssertEqual(keyed[0], none[0])
        XCTAssertEqual(keyed[1], "Graft makes the profile with your App Store Connect key.")
        XCTAssertEqual(keyed[2], none[2])
        XCTAssertEqual(AddAppleTVSheet.openPortalLabel, "Open developer.apple.com")
        XCTAssertEqual(AddAppleTVSheet.copyUDIDLabel, "Copy UDID")
        for text in [AddAppleTVSheet.portalLead] + none + keyed {
            XCTAssertFalse(text.lowercased().contains("register this"), text)
        }
    }

    /// Spec 7.10: the Forget words, the note, and the Add Apple TV text.
    func test_the_forget_and_pairing_words_follow_the_spec() {
        XCTAssertEqual(AppleTVDetailView.forgetLabel, "Forget this Apple TV…")
        XCTAssertEqual(AppleTVDetailView.forgetQuestion,
                       "Graft removes this Mac's pairing with the Apple TV and its saved details. "
                       + "You can pair it again later.")
        XCTAssertEqual(AppleTVStore.forgottenTitle("Living Room"), "Living Room forgotten")
        XCTAssertEqual(AppleTVStore.forgetNote,
                       "Also remove this Mac on the TV: Settings › Remotes and Devices › Remote App and Devices.")
        XCTAssertEqual(AddAppleTVSheet.instructions,
                       "On the Apple TV, open Settings › Remotes and Devices › Remote App and Devices "
                       + "and leave it open. Keep this Mac on the same network.")
        XCTAssertEqual(AddAppleTVSheet.pinPrompt(tv: "Living Room"), "Type the PIN shown on Living Room.")
        XCTAssertEqual(AddAppleTVSheet.registeredLine, "This Apple TV is registered in your developer account.")
        XCTAssertEqual(AddAppleTVSheet.chooseProfileLabel, "Choose tvOS profile…")
        XCTAssertEqual(AddAppleTVSheet.tryAgainLabel, "Try again")
        XCTAssertEqual(DeviceSidebarRow.notReachableHelp,
                       "Check that the Apple TV is on the same network. An Apple TV in sleep may take a few "
                       + "seconds to respond.")
    }

    func test_the_tv_page_says_whether_the_account_has_it() throws {
        let yes = try device(Self.tvLine.replacingOccurrences(of: #""developer_mode":true}"#,
                                                             with: #""developer_mode":true,"registered":true}"#))
        XCTAssertEqual(AppleTVDetailView.facts(of: yes, account: .paid).first { $0.label == "Developer account" }?.value,
                       "Registered")
        let no = try device(Self.tvLine.replacingOccurrences(of: #""developer_mode":true}"#,
                                                            with: #""developer_mode":true,"registered":false}"#))
        XCTAssertEqual(AppleTVDetailView.facts(of: no, account: .paid).first { $0.label == "Developer account" }?.value,
                       "Not registered")
        XCTAssertNil(AppleTVDetailView.facts(of: try device(Self.tvLine), account: .paid).first { $0.label == "Developer account" },
                     "with no key, Graft can't tell")
    }

    /// "Developer account" is a paid account's idea. On a free Apple ID,
    /// Xcode registers the TV in the free team, and the checklist on the
    /// page says so, so the page has no such row, registered or not. A paid
    /// account's page keeps it, and so does one whose account isn't known
    /// yet, as before. The other rows are the same either way.
    func test_a_free_apple_ids_tv_page_has_no_developer_account_row() throws {
        for registered in ["true", "false"] {
            let tv = try device(Self.tvLine.replacingOccurrences(
                of: #""developer_mode":true}"#, with: #""developer_mode":true,"registered":\#(registered)}"#))
            let paid = AppleTVDetailView.facts(of: tv, account: .paid)
            XCTAssertEqual(paid.filter { $0.label == "Developer account" }.map(\.value),
                           [registered == "true" ? "Registered" : "Not registered"], "premise: paid shows it")
            let free = AppleTVDetailView.facts(of: tv, account: .free)
            XCTAssertFalse(free.contains { $0.label == "Developer account" }, "registered \(registered): \(free)")
            XCTAssertEqual(free, paid.filter { $0.label != "Developer account" }, "only that row goes")
            XCTAssertEqual(AppleTVDetailView.facts(of: tv, account: nil), paid, "not known yet: as before")
        }
    }

    // MARK: the build bar's devices

    func test_each_platform_sees_only_its_devices() throws {
        let all = [try device(Self.tvLine), try device(Self.phoneLine)]
        XCTAssertEqual(DevicePlatformFilter.devices(all, for: .tvos).map(\.udid), [Self.tv])
        XCTAssertEqual(DevicePlatformFilter.devices(all, for: .ios).map(\.udid), [Self.phone])
    }

    func test_a_tvos_app_s_bar_targets_its_only_tv() throws {
        let tvs = DevicePlatformFilter.devices([try device(Self.tvLine), try device(Self.phoneLine)],
                                               for: .tvos)
        let target = BuildTargetBar.target(
            devices: tvs, delivery: .sideload, overrideUDID: nil, deviceErrors: [],
            hasLoaded: true, notDelivering: nil, account: .paid, remembered: [], overrideName: nil
        )
        guard case let .fallback(name, _, _) = target else {
            return XCTFail("expected the only Apple TV, got \(target)")
        }
        XCTAssertEqual(name, "Example TV")
    }

    // MARK: the build bar speaks tvOS for an Apple TV app (review S5)

    func test_the_menu_row_for_a_tv_says_tvos_and_not_reachable() throws {
        XCTAssertEqual(BuildTargetBar.menuLabel(try device(Self.tvLine), delivery: .sideload),
                       "Example TV — tvOS 27.0 · Not reachable")
        XCTAssertEqual(BuildTargetBar.menuLabel(try device(Self.phoneLine), delivery: .sideload),
                       "Example iPhone — iOS 26.1")
    }

    /// Pairing is in Settings › Apple TV (2.6), not the sidebar: the bar
    /// sends someone there, word for word.
    func test_no_tv_paired_points_at_settings_apple_tv_not_at_a_cable() {
        let line = BuildTargetBar.line(for: .noDevice, platform: .tvos)
        XCTAssertEqual(BuildTargetBar.noTVLine, "Pair an Apple TV in Settings › Apple TV.")
        XCTAssertEqual(line, BuildTargetBar.noTVLine)
        XCTAssertFalse(line.contains("iPhone"), line)
        XCTAssertEqual(BuildTargetBar.explanation(for: .noDevice, platform: .tvos),
                       "No Apple TV is paired with this Mac. Pair one in Settings › Apple TV, or use "
                           + "Build without installing.")
        XCTAssertEqual(BuildTargetBar.line(for: .noDevice, platform: .ios), BuildTarget.noDeviceLine)
    }

    /// A TV picked, or the default, that isn't paired now is paired again in
    /// Settings › Apple TV, word for word.
    func test_a_missing_tv_is_paired_again_in_settings_apple_tv() {
        XCTAssertEqual(BuildTargetBar.explanation(for: .overrideMissing(udid: Self.tv, name: "Example TV"),
                                                  platform: .tvos),
                       "Build & Install is set to Example TV (\(Self.tv)), which isn't paired with this Mac, "
                           + "so it waits. Pair it again in Settings › Apple TV, or clear the selection with ✕.")
        XCTAssertEqual(BuildTargetBar.explanation(for: .defaultMissing(name: "Example TV"), platform: .tvos),
                       "Settings' default Apple TV, Example TV, isn't paired with this Mac, and more than "
                           + "one other Apple TV is, so Graft can't choose a target. Choose one with "
                           + "Change, or pair Example TV again in Settings › Apple TV.")
    }

    func test_a_missing_tv_is_paired_again_not_plugged_in() {
        for target in [BuildTarget.overrideMissing(udid: Self.tv, name: "Example TV"),
                       .defaultMissing(name: "Example TV")] {
            let line = BuildTargetBar.line(for: target, platform: .tvos)
            let help = BuildTargetBar.explanation(for: target, platform: .tvos)
            XCTAssertFalse(line.contains("plug"), line)
            XCTAssertFalse(help.lowercased().contains("plug"), help)
            XCTAssertFalse(help.contains("iPhone"), help)
        }
    }

    func test_installs_on_an_unreachable_tv_says_it_isn_t_reachable() throws {
        let tv = try device(Self.tvLine)
        let note = BuildTargetBar.unreachableNote(target: .fallback(name: "Example TV", mode: "Sideload", because: nil),
                                                  devices: [tv], pick: nil)
        XCTAssertEqual(note, "Example TV")
        XCTAssertTrue(BuildTargetBar.unreachableLine(name: "Example TV").contains("isn't reachable"))
        let reachable = try device(Self.tvLine.replacingOccurrences(of: #""reachable":false"#, with: #""reachable":true"#))
        XCTAssertNil(BuildTargetBar.unreachableNote(target: .fallback(name: "Example TV", mode: "Sideload", because: nil),
                                                    devices: [reachable], pick: nil))
    }

    func test_edit_app_says_minimum_tvos_for_an_apple_tv_app() {
        XCTAssertEqual(AdvancedOptions.minimumOSLabel(.tvos), "Minimum tvOS")
        XCTAssertEqual(AdvancedOptions.minimumOSLabel(.ios), AdvancedOptions.minimumIOSLabel)
    }

    // MARK: "Not reachable" clears on its own (review S7)

    private static func tvListing(reachable: Bool) -> String {
        let tv = #"{"type":"device","udid":"\#(tv)","name":"Example TV","model":"AppleTV14,1","ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","reachable":\#(reachable)}"#
        return "printf '%s\\n' '\(tv)' '{\"type\":\"devices-end\",\"count\":1,\"failed\":0}'"
    }

    private static func pollScript(reachableAfter: Bool) -> String {
        // The brief poll lists a paired TV as Network whether or not it
        // answers; a full listing, when the poll escalates, says it answers.
        let brief = #"{"type":"device-brief","udid":"\#(tv)","connection_type":"Network"}"#
        return "printf '%s\\n' '\(brief)'; " + tvListing(reachable: reachableAfter)
    }

    @MainActor
    func test_a_tv_shown_not_reachable_is_listed_again_on_the_poll() async throws {
        let store = DevicesStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        _ = try await store.load(argsOverride: ["-c", Self.tvListing(reachable: false)])
        XCTAssertEqual(store.devices.first?.isReachable, false, "premise")
        for _ in 0..<DevicesStore.unreachableEveryPoll {
            await store.pollAndEscalateIfChanged(argsOverride: ["-c", Self.pollScript(reachableAfter: true)])
            if store.devices.first?.isReachable == true { break }
        }
        XCTAssertEqual(store.devices.first?.isReachable, true, "Not reachable stayed after the TV came back")
    }

    @MainActor
    func test_a_reachable_tv_costs_no_listing_on_the_poll() async throws {
        let store = DevicesStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        _ = try await store.load(argsOverride: ["-c", Self.tvListing(reachable: true)])
        for _ in 0..<(DevicesStore.unreachableEveryPoll * 2) {
            // Were the poll to escalate, this listing would make it Not reachable.
            await store.pollAndEscalateIfChanged(argsOverride: ["-c", Self.pollScript(reachableAfter: false)])
        }
        XCTAssertEqual(store.devices.first?.isReachable, true)
    }

    func test_unreachable_tvs_are_rechecked_every_few_polls() {
        XCTAssertFalse(DevicesStore.rechecksUnreachable(poll: 1))
        XCTAssertTrue(DevicesStore.rechecksUnreachable(poll: DevicesStore.unreachableEveryPoll))
        XCTAssertTrue(DevicesStore.rechecksUnreachable(poll: DevicesStore.unreachableEveryPoll * 3))
    }

    // MARK: what the window asks of a TV

    func test_the_connect_time_jailbreak_probe_asks_no_apple_tv() throws {
        let all = [try device(Self.tvLine), try device(Self.phoneLine)]
        XCTAssertEqual(ContentView.jailbreakProbeTargets(new: [Self.tv, Self.phone], devices: all), [Self.phone])
    }

    func test_the_searching_line_names_the_tv_found() {
        XCTAssertEqual(AddAppleTVSheet.searchLine(found: []), AddAppleTVSheet.searchingLine)
        XCTAssertEqual(AddAppleTVSheet.searchLine(found: [AppleTVStore.FoundTV(name: "Living Room", identifier: "P-1")]),
                       "Found Living Room. Requesting a PIN…")
    }

    // MARK: what an Apple TV app's pane doesn't offer (review S6)

    func test_build_for_this_mac_waits_for_an_apple_tv_app_and_export_does_not() {
        let cached = CachedIPARecord(exists: true, app: "example-tv", bundleId: "com.example.tv", version: "1.0",
                                     filename: "com.example.tv_1.0_tvos.ipa", path: "/c/x.ipa", sizeBytes: 1)
        XCTAssertEqual(AppDetailView.popoverWait(.macBuild, refusal: nil, cached: cached,
                                                 use: AppStoreSourceRow.getLatestButton, platform: .tvos),
                       AppDetailView.tvosNotOnMac)
        XCTAssertNil(AppDetailView.popoverWait(.export, refusal: nil, cached: cached, use: AppStoreSourceRow.getLatestButton,
                                               platform: .tvos))
        XCTAssertNil(AppDetailView.popoverWait(.macBuild, refusal: nil, cached: cached, use: AppStoreSourceRow.getLatestButton,
                                               platform: .ios))
    }

    func test_attach_is_refused_for_an_apple_tv_app() {
        XCTAssertEqual(AppDetailView.attachRefusal(.tvos), AppDetailView.tweaksNotOnTVOS)
        XCTAssertNil(AppDetailView.attachRefusal(.ios))
    }

    // MARK: the Add Apple TV sheet

    func test_the_sheet_goes_searching_then_pin_then_paired() throws {
        var state = AppleTVStore.Pairing.idle
        let found = try BuildEvent.decode(line: #"{"type":"appletv-found","name":"Example TV","identifier":"P-1"}"#)
        let tvs = [AppleTVStore.FoundTV(name: "Example TV", identifier: "P-1")]
        state = AppleTVStore.next(state, on: found, found: tvs)
        XCTAssertEqual(state, .searching)
        let pin = try BuildEvent.decode(line: #"{"type":"appletv-pin","name":"Example TV"}"#)
        state = AppleTVStore.next(state, on: pin, found: tvs)
        XCTAssertEqual(state, .needsPIN(tv: "Example TV"))
        let events = [found, pin,
                      try BuildEvent.decode(line: #"{"type":"appletv-paired","udid":"\#(Self.tv)","replaced":false,"registered":false}"#),
                      try BuildEvent.decode(line: Self.tvLine)]
        XCTAssertEqual(AppleTVStore.outcome(of: events, last: .pairing(tv: "Example TV")),
                       .paired(udid: Self.tv, name: "Example TV", replaced: false, registered: false))
    }

    func test_several_tvs_ask_for_a_choice_and_a_refusal_is_a_failure() throws {
        let several = try BuildEvent.decode(line:
            #"{"type":"appletv-pair-failed","kind":"appletv-several","message":"Several"}"#)
        let tvs = [AppleTVStore.FoundTV(name: "A", identifier: "P-1"), AppleTVStore.FoundTV(name: "B", identifier: "P-2")]
        XCTAssertEqual(AppleTVStore.next(.searching, on: several, found: tvs), .choosing(tvs))
        let refused = try BuildEvent.decode(line:
            #"{"type":"appletv-pair-failed","kind":"appletv-pin-refused","message":"No"}"#)
        XCTAssertEqual(AppleTVStore.next(.pairing(tv: "A"), on: refused, found: Array(tvs.prefix(1))),
                       .failed(kind: "appletv-pin-refused", message: "No"))
    }

    func test_a_pin_is_four_to_eight_digits() {
        XCTAssertTrue(AppleTVStore.isPIN("123456"))
        XCTAssertTrue(AppleTVStore.isPIN(" 1234 "))
        XCTAssertFalse(AppleTVStore.isPIN("12a456"))
        XCTAssertFalse(AppleTVStore.isPIN("123"))
        XCTAssertFalse(AppleTVStore.isPIN("123456789"))
        XCTAssertFalse(AppleTVStore.isPIN("12\n3456"))
    }

    // MARK: the device row and page

    func test_a_tv_row_says_tvos_and_not_reachable() throws {
        let tv = try device(Self.tvLine)
        XCTAssertEqual(DeviceSidebarRow.subtitle(for: tv), "tvOS 27.0 · Not reachable")
        XCTAssertEqual(DeviceSidebarRow.connectedLabel(for: tv), "Not reachable")
        XCTAssertTrue(DeviceSidebarRow.subtitleHelp(for: tv).contains("same network"))
    }

    func test_the_tv_page_s_facts() throws {
        let facts = AppleTVDetailView.facts(of: try device(Self.tvLine), account: .paid)
        XCTAssertEqual(facts.map(\.label), ["Model", "Developer Mode", "Status", "UDID"], "no tvOS fact")
        XCTAssertEqual(facts.map(\.value),
                       ["Apple TV 4K (3rd generation)", "On", "Not reachable", Self.tv])
    }

    /// Spec 7.10: the header subtitle is the tvOS version and Wi-Fi, for a TV
    /// that answered; one that didn't says no Wi-Fi.
    func test_the_tv_page_s_subtitle_is_the_tvos_version_and_wi_fi() throws {
        let reachable = try device(Self.tvLine.replacingOccurrences(of: #""reachable":false"#, with: #""reachable":true"#)
            .replacingOccurrences(of: #""os_version":"27.0""#, with: #""os_version":"26.1""#))
        XCTAssertEqual(AppleTVDetailView.subtitle(of: reachable), "tvOS 26.1 · Wi-Fi")
        let silent = try device(Self.tvLine.replacingOccurrences(of: #""os_version":"27.0""#, with: #""os_version":"26.1""#))
        XCTAssertEqual(AppleTVDetailView.subtitle(of: silent), "tvOS 26.1")
        let facts = AppleTVDetailView.facts(of: reachable, account: .paid)
        XCTAssertEqual(facts.map(\.label), ["Model", "Developer Mode", "UDID"],
                       "a reachable TV shows no status, no tvOS fact and no last-reached row")
    }

    /// Spec 7.10: when Graft last reached the TV, from `last_seen`, only
    /// while the TV isn't reachable.
    func test_the_tv_page_says_when_graft_last_reached_it_only_while_it_is_not_reachable() throws {
        let seen = try device(Self.tvLine.replacingOccurrences(
            of: #""developer_mode":true}"#, with: #""developer_mode":true,"last_seen":"2026-11-30T21:15:00+00:00"}"#))
        XCTAssertEqual(seen.lastSeen, "2026-11-30T21:15:00+00:00")
        let row = try XCTUnwrap(AppleTVDetailView.facts(of: seen, account: .paid).first { $0.label == "Last reached" })
        XCTAssertEqual(row.value, DateHelpers.readable("2026-11-30T21:15:00+00:00"))
        XCTAssertNotEqual(row.value, "2026-11-30T21:15:00+00:00", "a date a person reads")
        XCTAssertNil(try device(Self.tvLine).lastSeen)
        let reachable = try device(Self.tvLine.replacingOccurrences(of: #""reachable":false"#, with: #""reachable":true"#)
            .replacingOccurrences(of: #""developer_mode":true}"#,
                                  with: #""developer_mode":true,"last_seen":"2026-11-30T21:15:00+00:00"}"#))
        XCTAssertNil(AppleTVDetailView.facts(of: reachable, account: .paid).first { $0.label == "Last reached" })
    }

    // MARK: Edit App

    func test_edit_app_locks_what_an_apple_tv_app_can_t_use() {
        XCTAssertEqual(AdvancedOptionsSection.tvosLock(.tvos), "Not for Apple TV apps")
        XCTAssertNil(AdvancedOptionsSection.tvosLock(.ios))
    }

    private func app(platform: String?, delivery: String = "sideload") throws -> AppRecord {
        let line = """
        {"type":"app","name":"example","bundle_id":"com.example.app","preferred_version":"latest",\
        "tweaks":[],"display_name":null,"delivery":"\(delivery)","auto_profile":false,\
        "keep_bundle_id":false,"strip_extensions":false,"strip_supported_devices":true,\
        "compression_level":6,"lc_bundle_id":null\(platform.map { #","platform":"\#($0)""# } ?? "")}
        """
        guard case let .app(record) = try BuildEvent.decode(line: line) else {
            XCTFail("not an app event"); throw CancellationError()
        }
        return record
    }

    /// Each control the CLI refuses for an Apple TV app (`app_options.TVOS_LOCKED`:
    /// icon, remove_watch_app, enable_documents, lc_bundle_id,
    /// strip_supported_devices; export_fakesign is in its own words, below),
    /// and the delivery, by the lock that control reads.
    func test_each_edit_app_control_an_apple_tv_app_can_t_use_is_locked() throws {
        let tv = try app(platform: "tvos"), phone = try app(platform: nil, delivery: "livecontainer")
        let reason = AdvancedOptionsSection.tvosReason
        XCTAssertEqual(AdvancedOptionsSection.iconLock(tv.platform), reason)
        XCTAssertEqual(AdvancedOptionsSection.watchLock(keepBundleId: true, platform: tv.platform), reason)
        XCTAssertEqual(AdvancedOptionsSection.documentsLock(.sideload, platform: tv.platform), reason)
        XCTAssertEqual(AdvancedOptionsSection.stripSupportedDevicesLock(tv.platform), reason)
        XCTAssertEqual(EditAppSheet.deliveryLock(app: tv, account: .paid), reason)
        XCTAssertFalse(EditAppSheet.offersLCPin(app: tv, delivery: .livecontainer), "no LiveContainer pin")

        XCTAssertNil(AdvancedOptionsSection.iconLock(phone.platform))
        XCTAssertNil(AdvancedOptionsSection.watchLock(keepBundleId: true, platform: phone.platform))
        XCTAssertNil(AdvancedOptionsSection.documentsLock(.sideload, platform: phone.platform))
        XCTAssertNil(AdvancedOptionsSection.stripSupportedDevicesLock(phone.platform))
        XCTAssertNil(EditAppSheet.deliveryLock(app: phone, account: .paid))
    }

    /// Hands-on P2: Fakesign (for TrollStore) is locked for an Apple TV app
    /// only, in words about TrollStore rather than the other rows' reason.
    func test_fakesign_is_locked_for_an_apple_tv_app_only() {
        XCTAssertEqual(AdvancedOptionsSection.fakesignLock(.tvos),
                       "TrollStore is for iPhone and iPad; it doesn't install Apple TV apps.")
        XCTAssertNil(AdvancedOptionsSection.fakesignLock(.ios))
    }

    // MARK: iOS device choices never offer a TV (review S3)

    private func defaultTV() throws -> DeviceRecord {
        try device(Self.tvLine.replacingOccurrences(of: #""is_default":false"#, with: #""is_default":true"#))
    }

    func test_settings_default_device_lists_no_apple_tv() throws {
        let all = [try device(Self.tvLine), try device(Self.phoneLine)]
        XCTAssertEqual(SettingsView.defaultDeviceChoices(all).map(\.udid), [Self.phone])
    }

    func test_edit_app_s_default_device_is_never_the_default_tv() throws {
        let tv = try defaultTV()
        XCTAssertTrue(tv.isDefault)
        XCTAssertNil(EditAppSheet.defaultDevice(in: [tv, try device(Self.phoneLine)]))
    }

    func test_reinstall_takes_the_devices_and_default_of_the_build_s_platform() throws {
        let all = [try device(Self.tvLine), try device(Self.phoneLine)]
        let phone = BuildsView.reinstallDevices(all, defaultDevice: Self.phone, defaultTV: Self.tv, platform: .ios)
        XCTAssertEqual(phone.devices.map(\.udid), [Self.phone])
        XCTAssertEqual(phone.defaultDevice, Self.phone)
        let tv = BuildsView.reinstallDevices(all, defaultDevice: Self.phone, defaultTV: Self.tv, platform: .tvos)
        XCTAssertEqual(tv.devices.map(\.udid), [Self.tv])
        XCTAssertEqual(tv.defaultDevice, Self.tv)
    }

    func test_an_iphone_build_with_only_a_tv_paired_names_no_device() throws {
        let only = BuildsView.reinstallDevices([try device(Self.tvLine)], defaultDevice: nil, defaultTV: nil,
                                               platform: .ios)
        let line = #"{"type":"build-record","id":1,"timestamp":"2026-08-18T12:00:00Z","app":"example","bundle_id":"com.example.app","version":"2.4.1","tweaks":[],"ipa_path":"/cache/built/y.ipa","ipa_sha256":null,"log_path":null,"signing_team":null,"udid":null,"target":"device","success":true,"error":null}"#
        guard case let .buildRecord(build)? = line.buildEvents().first else { return XCTFail("fixture") }
        XCTAssertEqual(BuildsView.reinstallTarget(for: build, defaultDevice: only.defaultDevice, defaultKnown: true,
                                                  devices: only.devices, unreadable: []),
                       .noneConnected)
    }

    // MARK: settings

    /// The tvOS profile is typed, so it's the draft's, sent only when it
    /// differs. The Default Apple TV is a picker that applies at once, so
    /// it isn't in the draft: its picker shows the saved TV.
    @MainActor
    func test_the_draft_carries_the_tvos_profile_and_the_picker_shows_the_saved_tv() async throws {
        let record = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"TEAM1","default_tv_udid":"\#(Self.tv)","signing_tvos_profile":"/tv.mp"}"#
        let store = SettingsStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        _ = try await store.loadSettings(argsOverride: ["-c", "printf '%s\\n' '\(record)'"])
        store.reseedDraftIfIdle()
        XCTAssertEqual(store.shownDefaultTV, Self.tv)
        XCTAssertEqual(store.draft.edited.signingTvosProfile, "/tv.mp")
        XCTAssertFalse(store.draft.hasChanges)
        store.draft.edited.signingTvosProfile = "/tv2.mp"
        XCTAssertEqual(store.draft.changed(\.signingTvosProfile), "/tv2.mp")
        XCTAssertEqual(store.draft.changed(\.signingTvosProfile, in: .appleTV), "/tv2.mp")
        XCTAssertNil(store.draft.changed(\.signingTvosProfile, in: .signing))
        // Ask each time is "", a value of its own: shown before its write.
        store.change(.defaultTV(""))
        XCTAssertEqual(store.shownDefaultTV, "", "Ask each time unsets it")
    }

    func test_settings_default_tv_lists_only_apple_tvs() throws {
        let all = [try device(Self.tvLine), try device(Self.phoneLine)]
        XCTAssertEqual(SettingsView.defaultTVChoices(all).map(\.udid), [Self.tv])
    }

    /// The tvOS profile's Save sends it alone, with its own flag; a Default
    /// Apple TV pick is its own write, with its own flag, and no Save.
    @MainActor
    func test_the_tv_settings_are_sent_with_their_own_flags() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "tv_settings_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appending(path: "graft.sh")
        let settings = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"TEAM1","default_tv_udid":null,"signing_tvos_profile":null}"#
        try """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(dir.path)/argv.txt'
        case "$*" in
          *--set-settings*) printf '%s\\n' '{"type":"settings-updated","changed":["default_tv_udid","signing_tvos_profile"]}' ;;
        esac
        printf '%s\\n' '\(settings)'
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let store = SettingsStore(runner: CLIRunner(executable: script))
        _ = try await store.loadSettings()
        store.reseedDraftIfIdle()
        store.draft.edited.signingTvosProfile = "/tv.mp"

        await store.saveDraft(.appleTV)
        await store.apply(.defaultTV(Self.tv))

        XCTAssertNil(store.lastError)
        XCTAssertNil(store.atOnceFailure[.defaultTV])
        let argv = (try? String(contentsOf: dir.appending(path: "argv.txt"), encoding: .utf8)) ?? ""
        let writes = argv.split(separator: "\n").filter { $0.contains("--set-settings") }.map(String.init)
        XCTAssertEqual(writes, ["--json --set-settings --signing-tvos-profile /tv.mp",
                                "--json --set-settings --default-tv \(Self.tv)"], argv)
    }

    func test_the_settings_record_reads_the_tv_settings_and_an_older_cli_s_lack_of_them() throws {
        let line = #"{"type":"settings","default_device_udid":null,"archive_keep":null,"signing_cert":null,"signing_profile":null,"signing_team_id":null,"default_tv_udid":"U","signing_tvos_profile":"/tmp/tv.mobileprovision"}"#
        guard case let .settings(record) = try BuildEvent.decode(line: line) else {
            return XCTFail("not a settings event")
        }
        XCTAssertEqual(record.defaultTVUDID, "U")
        XCTAssertEqual(record.signingTvosProfile, "/tmp/tv.mobileprovision")
        let old = #"{"type":"settings","default_device_udid":null,"archive_keep":null,"signing_cert":null,"signing_profile":null,"signing_team_id":null}"#
        guard case let .settings(older) = try BuildEvent.decode(line: old) else {
            return XCTFail("not a settings event")
        }
        XCTAssertNil(older.defaultTVUDID)
    }
}

private extension BuildEvent {
    /// The device, or a throw: for the test that an iPhone without an iOS
    /// version is refused.
    func deviceOrThrow() throws -> DeviceRecord {
        if case let .device(record) = self { return record }
        throw CocoaError(.coderReadCorrupt)
    }
}

/// `AppleTVStore` against `/bin/sh` stand-ins for the CLI (review S2, S9):
/// the PIN goes on stdin and never in argv, Cancel stops the process and a
/// reopen starts clean, a choice among several pairs by identifier, Forget's
/// note outlives the page, and Register says what the CLI said.
@MainActor
final class AppleTVStoreTests: XCTestCase {
    private static let tv = "0000XXXX-XXXXXXXXXXXXXX0A"
    private static let pin = "482913"

    private func cli(_ body: (URL) -> String) throws -> (CLIRunner, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "appletv_store_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "graft.sh")
        try """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(dir.path)/argv.txt'
        \(body(dir))
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return (CLIRunner(executable: file), dir)
    }

    private func read(_ dir: URL, _ name: String) -> String {
        (try? String(contentsOf: dir.appending(path: name), encoding: .utf8)) ?? ""
    }

    private static func line(_ json: String) -> String { "printf '%s\\n' '\(json)'" }

    private static let found = line(#"{"type":"appletv-found","name":"Example TV","identifier":"P-1"}"#)
    private static let asksPIN = line(#"{"type":"appletv-pin","name":"Example TV"}"#)
    private static let paired = line(#"{"type":"appletv-paired","udid":"\#(tv)","replaced":false}"#)
    private static let device = line(#"{"type":"device","udid":"\#(tv)","name":"Example TV","model":"AppleTV14,1","ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","reachable":true}"#)

    func test_the_pin_goes_on_stdin_and_never_in_argv() async throws {
        let (runner, dir) = try cli { dir in """
            \(Self.found)
            \(Self.asksPIN)
            IFS= read -r pin
            printf '%s' "$pin" > '\(dir.path)/pin.txt'
            \(Self.paired)
            \(Self.device)
            """ }
        let store = AppleTVStore(runner: runner)
        store.startPairing()
        XCTAssertTrue(store.isPairing)
        await eventually { store.pairing == .needsPIN(tv: "Example TV") }
        XCTAssertTrue(store.submitPIN(Self.pin))
        await eventually { store.pairing == .paired(udid: Self.tv, name: "Example TV", replaced: false, registered: nil) }
        XCTAssertFalse(store.isPairing, "the sheet's button says Close once the run ended")
        XCTAssertEqual(read(dir, "pin.txt"), Self.pin)
        XCTAssertFalse(read(dir, "argv.txt").contains(Self.pin))
    }

    func test_cancel_stops_the_cli_and_a_reopen_starts_clean() async throws {
        let (runner, dir) = try cli { dir in """
            printf '%s' "$$" > '\(dir.path)/pid.txt'
            \(Self.found)
            \(Self.asksPIN)
            sleep 30 &
            wait $!
            """ }
        let store = AppleTVStore(runner: runner)
        store.startPairing()
        await eventually { store.pairing == .needsPIN(tv: "Example TV") }
        let pid = try XCTUnwrap(Int32(read(dir, "pid.txt")))

        store.cancelPairing()
        XCTAssertFalse(store.isPairing, "Cancel is at once, not when the process has gone")
        XCTAssertEqual(store.pairing, .idle, "no PIN field on a closed stdin")
        XCTAssertFalse(store.submitPIN(Self.pin))
        await eventually { kill(pid, 0) != 0 }

        store.reset()
        store.startPairing()
        XCTAssertEqual(store.pairing, .searching)
        await eventually { store.pairing == .needsPIN(tv: "Example TV") }
        store.cancelPairing()
    }

    /// The run that finds several TVs is still exiting when the choice can
    /// come: the stand-in holds it there until the test lets it go, so the
    /// choice lands before its end every time.
    func test_a_choice_among_several_pairs_by_identifier() async throws {
        let (runner, dir) = try cli { dir in """
            case "$*" in
              *--name*) exit 1 ;;
            esac
            \(Self.line(#"{"type":"appletv-found","name":"Example TV","identifier":"P-1"}"#))
            \(Self.line(#"{"type":"appletv-found","name":"Example TV","identifier":"P-2"}"#))
            \(Self.line(#"{"type":"appletv-pair-failed","kind":"appletv-several","message":"Several"}"#))
            while [ ! -e '\(dir.path)/go' ]; do sleep 0.02; done
            exit 8
            """ }
        let store = AppleTVStore(runner: runner)
        store.startPairing()
        await eventually { if case .choosing = store.pairing { return true }; return false }
        guard case let .choosing(tvs) = store.pairing else { return XCTFail("a choice") }
        XCTAssertEqual(tvs.map(\.identifier), ["P-1", "P-2"], "two TVs with one name stay two")
        XCTAssertNotEqual(AppleTVStore.choiceLabel(tvs[0], among: tvs), AppleTVStore.choiceLabel(tvs[1], among: tvs))
        XCTAssertTrue(store.isPairing, "premise: the run that found them hasn't exited")
        store.startPairing(tv: tvs[1])
        XCTAssertEqual(store.pairing, .searching, "the choice is taken while that run is still exiting")
        FileManager.default.createFile(atPath: dir.appending(path: "go").path, contents: nil)
        await eventually { !store.isPairing }
        let runs = read(dir, "argv.txt").split(separator: "\n")
        XCTAssertEqual(runs.count, 2, "the chosen TV's run starts once the first has exited: \(runs)")
        XCTAssertTrue(runs.last?.hasSuffix("--name P-2") == true, "\(runs)")
    }

    func test_forget_s_note_is_shown_before_the_list_drops_the_tv() async throws {
        let (runner, _) = try cli { _ in
            Self.line(#"{"type":"device-forgotten","udid":"\#(Self.tv)","note":"To remove this Mac from the Apple TV too, open it there."}"#)
        }
        let store = AppleTVStore(runner: runner)
        var noteWhenReloaded: AppleTVStore.Forgotten?
        store.onDevicesChanged = { noteWhenReloaded = store.forgotten }
        try await store.forget(udid: Self.tv, name: "Example TV")
        XCTAssertEqual(store.forgotten?.name, "Example TV")
        XCTAssertEqual(store.forgotten?.note, "To remove this Mac from the Apple TV too, open it there.")
        XCTAssertNotNil(noteWhenReloaded, "the note is up before the reload swaps the page out")
    }
}

/// The Add Apple TV sheet and an Apple TV's page, hosted in a window and read
/// through the accessibility tree, against a `/bin/sh` stand-in for the CLI
/// (review round 1's tests to add): the sheet searching, several TVs, the PIN
/// (focused, sent on stdin), a wrong PIN, Cancel and success; the page's Not
/// reachable, Register's confirmation and Forget's note.
@MainActor
final class AppleTVHostedTests: XCTestCase {
    static let tv = "0000XXXX-XXXXXXXXXXXXXX0A"
    static let pin = "482913"
    static let name = "Living Room"

    override func setUp() async throws {
        try AccessibilityTree.requireServed()
    }

    private func cli(_ body: (URL) -> String) throws -> (CLIRunner, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "appletv_hosted_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "graft.sh")
        try """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(dir.path)/argv.txt'
        \(body(dir))
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return (CLIRunner(executable: file), dir)
    }

    private func read(_ dir: URL, _ name: String) -> String {
        (try? String(contentsOf: dir.appending(path: name), encoding: .utf8)) ?? ""
    }

    private static func line(_ json: String) -> String { "printf '%s\\n' '\(json)'" }
    private static func found(_ id: String = "P-1") -> String {
        line(#"{"type":"appletv-found","name":"\#(name)","identifier":"\#(id)"}"#)
    }
    private static let asksPIN = line(#"{"type":"appletv-pin","name":"\#(name)"}"#)
    private static let deviceJSON = #"{"type":"device","udid":"\#(tv)","name":"\#(name)","model":"AppleTV14,1","model_name":"Apple TV 4K (3rd generation)","ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","reachable":true,"developer_mode":true}"#
    /// No apostrophe: the stand-in prints it inside a shell's single quotes.
    static let refusedLine = "The Apple TV did not accept that PIN. Try again with the number the TV shows now."

    /// Found, the PIN asked, then paired for the right PIN and refused for
    /// any other.
    private static func pairs(_ dir: URL) -> String { """
        \(found())
        \(asksPIN)
        IFS= read -r pin
        printf '%s' "$pin" > '\(dir.path)/pin.txt'
        if [ "$pin" = "\(pin)" ]; then
          \(line(#"{"type":"appletv-paired","udid":"\#(tv)","replaced":false}"#))
          \(line(deviceJSON))
          exit 0
        fi
        \(line(#"{"type":"appletv-pair-failed","kind":"appletv-pin-refused","message":"\#(refusedLine)"}"#))
        exit 8
        """ }

    private func settings(key: Bool = false) async throws -> SettingsStore {
        let store = SettingsStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        let portal = key ? #","app_store_connect":{"key_id":"K","issuer_id":"I","key_file":"/k.p8","key_file_exists":true}"# : ""
        let line = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"TEAM1"\#(portal)}"#
        _ = try await store.loadSettings(argsOverride: ["-c", "printf '%s\\n' '\(line)'"])
        return store
    }

    private func sheet(_ runner: CLIRunner) async throws -> (Hosted, AppleTVStore) {
        let store = AppleTVStore(runner: runner)
        let box = hosted(AddAppleTVSheet(store: store, settings: try await settings()),
                         size: NSSize(width: 560, height: 460))
        addTeardownBlock { store.cancelPairing() }
        settle(box)
        return (box, store)
    }

    private func texts(_ box: Hosted) throws -> [String] { try AccessibilityTree.texts(in: box.window) }

    private func waitFor(_ box: Hosted, _ what: String, timeout: TimeInterval = 5,
                         _ holds: ([AccessibilityTree.Node]) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if holds(try AccessibilityTree.nodes(in: box.window)) { return }
            try await Task.sleep(nanoseconds: 50_000_000)
            settle(box, seconds: 0.05)
        }
        XCTFail("never showed: \(what); texts: \(try texts(box))")
    }

    private func waitForText(_ box: Hosted, _ text: String) async throws {
        try await waitFor(box, text) { nodes in
            nodes.contains { $0.role == kAXStaticTextRole && ($0.value as? String) == text }
        }
    }

    private func waitForButton(_ box: Hosted, _ name: String) async throws {
        try await waitFor(box, "the \(name) button") { nodes in
            nodes.contains { $0.role == kAXButtonRole && $0.name == name }
        }
    }

    private func pinField(_ box: Hosted) throws -> NSTextField {
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
        }
        return try XCTUnwrap(box.window.contentView.flatMap(fields(in:))?.first { $0.isEditable }, "no PIN field")
    }

    private func type(_ text: String, into field: NSTextField, in box: Hosted) throws {
        if field.currentEditor() == nil { XCTAssertTrue(box.window.makeFirstResponder(field)) }
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "no field editor")
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(box, seconds: 0.1)
    }

    private func pinPrompt() -> String { AddAppleTVSheet.pinPrompt(tv: Self.name) }

    // MARK: the sheet

    func test_the_sheet_says_it_is_searching_then_what_it_found() async throws {
        let (runner, dir) = try cli { dir in """
            n=0
            while [ ! -e '\(dir.path)/go' ] && [ -d '\(dir.path)' ] && [ $n -lt 600 ]; do sleep 0.05; n=$((n + 1)); done
            \(Self.found())
            sleep 30 &
            wait $!
            """ }
        let (box, _) = try await sheet(runner)
        try await waitForText(box, AddAppleTVSheet.searchingLine)
        try await waitForButton(box, "Cancel")
        FileManager.default.createFile(atPath: dir.appending(path: "go").path, contents: nil)
        try await waitForText(box, "Found \(Self.name). Requesting a PIN…")
    }

    func test_several_tvs_are_listed_and_the_one_chosen_is_paired_by_identifier() async throws {
        let (runner, dir) = try cli { _ in """
            case "$*" in
              *--name*) \(Self.found("P-2")); \(Self.asksPIN); sleep 30 & wait $! ;;
            esac
            \(Self.found("P-1"))
            \(Self.found("P-2"))
            \(Self.line(#"{"type":"appletv-pair-failed","kind":"appletv-several","message":"Several"}"#))
            exit 8
            """ }
        let (box, _) = try await sheet(runner)
        try await waitForText(box, AddAppleTVSheet.choosePrompt)
        try await waitForButton(box, "\(Self.name) (P-1)")
        try await waitForButton(box, "\(Self.name) (P-2)")
        try await waitForButton(box, "Close")
        try clickButton(named: "\(Self.name) (P-2)", in: box.window)
        try await waitForText(box, pinPrompt())
        XCTAssertTrue(read(dir, "argv.txt").split(separator: "\n").last?.hasSuffix("--name P-2") == true,
                      read(dir, "argv.txt"))
    }

    func test_the_pin_field_takes_focus_and_its_pin_goes_on_stdin_then_the_sheet_says_paired() async throws {
        let (runner, dir) = try cli(Self.pairs)
        let (box, _) = try await sheet(runner)
        try await waitForText(box, pinPrompt())
        let field = try pinField(box)
        XCTAssertNotNil(field.currentEditor(), "the PIN field has focus when it shows")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let pair = try XCTUnwrap(nodes.first {
            $0.role == kAXButtonRole && $0.name == "Pair"
        })
        XCTAssertEqual(pair.enabled, false, "no PIN yet")
        try type(Self.pin, into: field, in: box)
        try clickButton(named: "Pair", in: box.window)
        try await waitForText(box, "Paired with \(Self.name).")
        try await waitForText(box, "UDID \(Self.tv)")
        try await waitForText(box, AddAppleTVSheet.portalLead)
        for (n, step) in AddAppleTVSheet.portalSteps(hasKey: false).enumerated() {
            try await waitForText(box, "\(n + 1). \(step)")
        }
        try await waitForButton(box, AddAppleTVSheet.copyUDIDLabel)
        try await waitForButton(box, AddAppleTVSheet.openPortalLabel)
        try await waitForButton(box, AddAppleTVSheet.chooseProfileLabel)
        let said = try texts(box)
        XCTAssertFalse(said.contains { $0.contains("choose it later") }, "no 'also later' line: \(said)")
        try await waitForButton(box, "Close")
        XCTAssertEqual(read(dir, "pin.txt"), Self.pin)
        XCTAssertFalse(read(dir, "argv.txt").contains(Self.pin), "never an argument")
    }

    func test_a_wrong_pin_says_the_cli_s_words_and_offers_try_again() async throws {
        let (runner, _) = try cli(Self.pairs)
        let (box, store) = try await sheet(runner)
        try await waitForText(box, pinPrompt())
        try type("111111", into: try pinField(box), in: box)
        try clickButton(named: "Pair", in: box.window)
        try await waitForText(box, Self.refusedLine)
        try await waitForButton(box, AddAppleTVSheet.tryAgainLabel)
        try await waitForButton(box, "Close")
        try clickButton(named: AddAppleTVSheet.tryAgainLabel, in: box.window)
        try await waitForText(box, pinPrompt())
        XCTAssertTrue(store.isPairing)
    }

    func test_cancel_stops_the_cli_at_once() async throws {
        let (runner, dir) = try cli { dir in """
            printf '%s' "$$" > '\(dir.path)/pid.txt'
            \(Self.found())
            \(Self.asksPIN)
            sleep 30 &
            wait $!
            """ }
        let (box, store) = try await sheet(runner)
        try await waitForText(box, pinPrompt())
        let pid = try XCTUnwrap(Int32(read(dir, "pid.txt")))
        try clickButton(named: "Cancel", in: box.window)
        XCTAssertFalse(store.isPairing)
        await eventually({ kill(pid, 0) != 0 }, "the pairing's CLI is still running")
        try await waitForButton(box, "Close")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertNil(nodes.first { $0.role == kAXTextFieldRole },
                     "no PIN field on a closed stdin")
    }

    // MARK: the TV's page

    private func device(reachable: Bool, lastSeen: String? = nil, registered: Bool? = nil) throws -> DeviceRecord {
        var json = Self.deviceJSON.replacingOccurrences(of: #""reachable":true"#, with: #""reachable":\#(reachable)"#)
        if let registered { json = json.replacingOccurrences(of: "}", with: #","registered":\#(registered)}"#) }
        if let lastSeen { json = json.replacingOccurrences(of: "}", with: #","last_seen":"\#(lastSeen)"}"#) }
        guard case let .device(record) = try BuildEvent.decode(line: json) else {
            XCTFail("not a device"); throw CancellationError()
        }
        return record
    }

    private func page(_ device: DeviceRecord, runner: CLIRunner, key: Bool) async throws -> (Hosted, AppleTVStore) {
        let store = AppleTVStore(runner: runner)
        let view = AppleTVDetailView(
            device: device, appleTV: store, config: ConfigStore(runner: runner, notify: { _ in }),
            settings: try await settings(key: key), delivery: DeviceDeliveryStore(runner: runner),
            artwork: ArtworkStore(runner: runner)
        ).forgottenAppleTVNotice(store)
        let box = hosted(view, size: NSSize(width: 760, height: 560))
        settle(box)
        return (box, store)
    }

    private func attachedSheet(_ box: Hosted, containing text: String) async throws -> NSWindow {
        func views(in view: NSView?) -> [NSView] {
            guard let view else { return [] }
            return [view] + view.subviews.flatMap { views(in: $0) }
        }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let sheet = box.window.attachedSheet,
               views(in: sheet.contentView).contains(where: { ($0 as? NSTextField)?.stringValue == text }) {
                return sheet
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTFail("no sheet over the window with “\(text)”")
        throw CancellationError()
    }

    private func button(_ title: String, in sheet: NSWindow) -> NSButton? {
        func views(in view: NSView?) -> [NSView] {
            guard let view else { return [] }
            return [view] + view.subviews.flatMap { views(in: $0) }
        }
        return views(in: sheet.contentView).compactMap { $0 as? NSButton }.first { $0.title == title }
    }

    func test_a_tv_that_doesn_t_answer_says_so_and_when_it_last_did() async throws {
        let (runner, _) = try cli { _ in "exit 0" }
        let (box, _) = try await page(try device(reachable: false, lastSeen: "2026-11-30T21:15:00+00:00"),
                                      runner: runner, key: false)
        try await waitForText(box, DeviceSidebarRow.notReachable)
        try await waitForText(box, DeviceSidebarRow.notReachableHelp)
        try await waitForText(box, "Last reached")
        try await waitForText(box, DateHelpers.readable("2026-11-30T21:15:00+00:00"))
    }

    /// Spec 7.10: a TV that answered shows "tvOS 26.1 · Wi-Fi" under its
    /// name, and neither a tvOS fact, a status nor a last-reached row.
    func test_a_tv_that_answered_shows_its_subtitle_and_no_last_reached() async throws {
        let (runner, _) = try cli { _ in "exit 0" }
        let (box, _) = try await page(try device(reachable: true, lastSeen: "2026-11-30T21:15:00+00:00"),
                                      runner: runner, key: false)
        try await waitForText(box, "tvOS 27.0 · Wi-Fi")
        let said = try texts(box)
        XCTAssertFalse(said.contains("Last reached"), "\(said)")
        XCTAssertFalse(said.contains("tvOS"), "no tvOS fact: \(said)")
        XCTAssertFalse(said.contains("Reachable over Wi-Fi"), "\(said)")
        XCTAssertFalse(said.contains(DeviceSidebarRow.notReachableHelp), "\(said)")
    }

    func test_a_tv_the_account_doesn_t_have_shows_its_udid_and_the_portal_steps_and_no_register() async throws {
        let (runner, dir) = try cli { _ in "exit 0" }
        let (box, _) = try await page(try device(reachable: true, registered: false), runner: runner, key: true)
        try await waitForText(box, AddAppleTVSheet.portalLead)
        for (n, step) in AddAppleTVSheet.portalSteps(hasKey: true).enumerated() {
            try await waitForText(box, "\(n + 1). \(step)")
        }
        try await waitForText(box, "Not registered")
        try await waitForButton(box, AddAppleTVSheet.copyUDIDLabel)
        try await waitForButton(box, AddAppleTVSheet.openPortalLabel)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertEqual(nodes.filter { $0.role == kAXButtonRole && $0.name == AddAppleTVSheet.copyUDIDLabel }.count, 1,
                       "Copy UDID sits in step 1 and nowhere else")
        let names = nodes.map(\.name)
        XCTAssertFalse(names.contains { $0.lowercased().contains("register this") }, "\(names)")
        XCTAssertFalse(read(dir, "argv.txt").contains("register"), "nothing asks to register")
    }

    func test_developer_mode_off_says_tvos_has_no_switch_for_it() async throws {
        let (runner, _) = try cli { _ in "exit 0" }
        let off = try BuildEvent.decode(line: Self.deviceJSON.replacingOccurrences(
            of: #""developer_mode":true"#, with: #""developer_mode":false"#))
        guard case let .device(record) = off else { return XCTFail("not a device") }
        let (box, _) = try await page(record, runner: runner, key: true)
        try await waitForText(box, "Developer Mode is off on this Apple TV. tvOS has no switch for it: "
                              + "pairing the TV with Xcode turns on its developer settings.")
        let shown = try texts(box)
        XCTAssertFalse(shown.contains { $0.contains("Privacy & Security") })
    }

    func test_a_tv_the_account_has_shows_no_steps() async throws {
        let (runner, _) = try cli { _ in "exit 0" }
        let (box, _) = try await page(try device(reachable: true, registered: true), runner: runner, key: true)
        try await waitForText(box, "Registered")
        let shown = try texts(box)
        XCTAssertFalse(shown.contains(AddAppleTVSheet.portalSteps(hasKey: true)))
    }

    func test_forget_asks_then_its_note_stays_below_the_pane_while_the_list_reloads() async throws {
        let note = AppleTVStore.forgetNote
        let (runner, dir) = try cli { _ in """
            case "$*" in
              *--forget-device*) \(Self.line(#"{"type":"device-forgotten","udid":"\#(Self.tv)","note":"\#(note)"}"#)) ;;
            esac
            exit 0
            """ }
        let (box, store) = try await page(try device(reachable: true), runner: runner, key: false)
        var reloads = 0
        store.onDevicesChanged = { reloads += 1 }
        try await waitForButton(box, AppleTVDetailView.forgetLabel)
        try clickButton(named: AppleTVDetailView.forgetLabel, in: box.window)
        let ask = try await attachedSheet(box, containing: AppleTVDetailView.forgetQuestion)
        XCTAssertFalse(read(dir, "argv.txt").contains("--forget-device"), "nothing runs before the yes")
        try XCTUnwrap(button("Forget", in: ask)).performClick(nil)
        try await waitForText(box, "Living Room forgotten")
        try await waitForText(box, "Also remove this Mac on the TV: Settings › Remotes and Devices › Remote App and Devices.")
        try await waitForText(box, note)
        XCTAssertTrue(read(dir, "argv.txt").contains("--forget-device \(Self.tv)"))
        XCTAssertEqual(reloads, 1, "the list reloads behind the note")
        try await waitForButton(box, "Dismiss")
        try clickButton(named: "Dismiss", in: box.window)
        await eventually({ store.forgotten == nil }, "Dismiss takes the note down")
    }

    // MARK: Edit App's Fakesign (hands-on P2)

    /// What the locked switch says, as the person reads it.
    static let fakesignReason = "TrollStore is for iPhone and iPad; it doesn't install Apple TV apps."

    /// Edit App for example as a Sideload app of `platform`, with Fakesign
    /// on in config.yaml.
    private func editSheet(platform: String) throws -> Hosted {
        let line = AdvancedOptionsTests.appLine(advanced: ["platform": platform, "export_fakesign": true])
            .replacingOccurrences(of: #""delivery":"livecontainer""#, with: #""delivery":"sideload""#)
        guard case let .app(record) = try BuildEvent.decode(line: line) else { throw XCTSkip("not an app event") }
        XCTAssertEqual(record.platform.rawValue, platform, "the fixture's platform")
        XCTAssertTrue(record.exportFakesign, "premise: config.yaml has Fakesign on")
        let store = ConfigStore(runner: accountTestShell, cliArgs: ["-c", "true"], notify: { _ in })
        let box = hosted(EditAppSheet(
            app: record, store: store, liveContainer: LiveContainerStore(runner: accountTestShell),
            devices: DevicesStore(runner: accountTestShell), settings: SettingsStore(runner: accountTestShell),
            onClose: {}
        ), size: NSSize(width: 460, height: 900))
        settle(box)
        return box
    }

    private func fakesign(in box: Hosted) throws -> AccessibilityTree.Node {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        return try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == AdvancedOptions.fakesignLabel },
                             "no Fakesign switch: \(nodes.filter { $0.role == kAXCheckBoxRole }.map(\.name))")
    }

    /// Hands-on P2: TrollStore installs iPhone and iPad apps only, so an
    /// Apple TV app's Fakesign (for TrollStore) is locked off and says why.
    /// The CLI leaves it out of the app's export too (`test_app_options_tvos`).
    func test_an_apple_tv_app_s_fakesign_is_locked_off_and_says_trollstore_is_for_iphone_and_ipad() throws {
        let box = try editSheet(platform: "tvos")
        let toggle = try fakesign(in: box)
        XCTAssertEqual(toggle.enabled, false, "locked")
        XCTAssertEqual((toggle.value as? NSNumber)?.intValue, 0, "shown off, whatever config.yaml says")
        let shown = try texts(box)
        XCTAssertTrue(shown.contains(Self.fakesignReason), "\(shown)")
    }

    /// Review focus 3: every control 2.6 locked for an Apple TV app still
    /// reads "Not for Apple TV apps" beside its label, in its D§6.4 group;
    /// Delivery keeps the reason as its tooltip, as in 2.6; and the Source
    /// group keeps 2.6's rows for tvOS: App Store version, no App Store
    /// region.
    func test_an_apple_tv_app_s_locks_read_not_for_apple_tv_apps_in_their_groups() throws {
        let box = try editSheet(platform: "tvos")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        // In order: each group's heading, then its texts.
        let shown = nodes.compactMap { node -> String? in
            if node.role == "AXHeading" { return node.name }
            return node.role == kAXStaticTextRole ? node.value as? String : nil
        }
        let headings = ["General", "Source", "Installation", "Modifications", "Export options"]
        XCTAssertEqual(nodes.filter { $0.role == "AXHeading" }.map(\.name), headings, "\(shown)")
        func group(of text: String) -> String? {
            guard let at = shown.firstIndex(of: text) else { return nil }
            return shown[..<at].last { headings.contains($0) }
        }
        for (label, heading) in [("Icon", "General"), ("Remove the Apple Watch app", "Modifications"),
                                 ("Show its Documents in Files", "Modifications"),
                                 ("Strip supported devices", "Modifications")] {
            XCTAssertEqual(group(of: label), heading, label)
            let at = try XCTUnwrap(shown.firstIndex(of: label), label)
            XCTAssertEqual(shown.dropFirst(at + 1).first, AdvancedOptionsSection.tvosReason, "\(label): \(shown)")
        }
        XCTAssertEqual(group(of: "Minimum tvOS"), "General")
        XCTAssertEqual(group(of: Self.fakesignReason), "Export options")
        XCTAssertEqual(group(of: "IPA version"), "Source", "2.6 had the version row for an Apple TV app")
        XCTAssertFalse(shown.contains("App Store region"), "no App Store region for an Apple TV app (2.6)")

        let delivery = try XCTUnwrap(nodes.first {
            $0.role == kAXPopUpButtonRole && ($0.value as? String) == DeliveryMode.sideload.displayName
        }, "the Delivery picker")
        XCTAssertEqual(delivery.enabled, false)
        XCTAssertEqual(delivery.help, AdvancedOptionsSection.tvosReason)
        XCTAssertFalse(nodes.contains { $0.role == kAXPopUpButtonRole && $0.name == "LiveContainer" },
                       "no LiveContainer picker")
        let choose = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == AdvancedOptions.chooseIcon })
        XCTAssertEqual(choose.enabled, false, "Choose… is locked for an Apple TV icon")
    }

    /// An Apple TV app never comes from the App Store. Its version row is
    /// the hold that chooses which of its IPAs builds use
    /// (`ipa_cache.find_in_cache`: "latest" is the highest version staged),
    /// so it's named for the IPA, and its Source group says nothing of the
    /// App Store.
    func test_an_apple_tv_app_s_version_row_names_its_ipa() throws {
        let box = try editSheet(platform: "tvos")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let source = try XCTUnwrap(nodes.firstIndex { $0.role == "AXHeading" && $0.name == "Source" }, "no Source")
        let next = try XCTUnwrap(nodes[(source + 1)...].firstIndex { $0.role == "AXHeading" }, "no group after Source")
        let group = nodes[(source + 1)..<next]
        let said = group.compactMap { $0.value as? String } + group.map(\.name) + group.compactMap(\.help)
        XCTAssertFalse(said.contains { $0.contains("App Store") }, "\(said)")
        let field = try XCTUnwrap(group.first { $0.role == kAXTextFieldRole && $0.name == "IPA version" },
                                  "\(group.map { "\($0.role) \($0.name)" })")
        XCTAssertEqual(field.help, "The IPA version builds use, such as 1.2.0. Leave empty to use the newest "
                       + "version among this app's IPAs.")
        XCTAssertEqual(AccessibilityTree.placeholder(of: field), "Newest")
    }

    func test_an_iphone_app_s_fakesign_is_its_own() throws {
        let box = try editSheet(platform: "ios")
        let toggle = try fakesign(in: box)
        XCTAssertNotEqual(toggle.enabled, false)
        XCTAssertEqual((toggle.value as? NSNumber)?.intValue, 1, "config.yaml's")
        let shown = try texts(box)
        XCTAssertFalse(shown.contains(Self.fakesignReason), "\(shown)")
    }
}

// MARK: - Settings › Apple TV (2.6)

/// Settings › Other's Apple TV row, hosted as `ContentView` shows Settings
/// and read off the accessibility tree: what the row holds, that Account and
/// signing doesn't hold the tvOS profile, what a free Apple ID sees there, and
/// that an edit there shows Revert and Save beside Other's title.
///
/// Which part of the page a control is in is read the way
/// `ScreenshotTests.test_settings` cuts Settings into its groups: by where the
/// group titles and Other's row labels sit.
@MainActor
final class AppleTVSettingsSectionTests: XCTestCase {
    private static let tv = "0000XXXX-XXXXXXXXXXXXXX0A"
    private static let tvName = "Living Room"
    private static let savedProfile = "/profiles/example-tvos.mobileprovision"
    private static let typedProfile = "/profiles/other-tvos.mobileprovision"
    /// Every group title Settings draws, and Other's row labels, so a part
    /// ends where the next one, whichever it is, begins.
    private static let sectionTitles = [
        SettingsView.checksTitle, SettingsView.accountTitle, "App Store", SettingsView.buildsTitle, "Updates",
        SettingsView.otherTitle, AppleTVSettingsSection.sectionTitle, JailbreakDumpingSection.sectionTitle,
        CommandLineToolSection.rowLabel, SettingsView.foldersLabel,
    ]

    final class Presses {
        var count = 0
    }

    override func setUp() async throws {
        try AccessibilityTree.requireServed()
    }

    /// A stand-in graft that logs each run's argv to argv.txt. `--settings`
    /// prints the settings, with the default Apple TV and the tvOS profile
    /// from files `--set-settings` writes; while a file named refuse is in
    /// the folder, `--set-settings` writes nothing and fails with exit 2 and
    /// "error: config.yaml is read-only"; `--devices` prints the paired TV
    /// (if `tvPaired`) and counts each listing in scans.txt; anything else
    /// prints nothing.
    private func cli(tvPaired: Bool, defaultTV: String?, profile: String?) throws -> (CLIRunner, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "appletv_settings_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        func json(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
        try json(defaultTV).write(to: dir.appending(path: "tv"), atomically: true, encoding: .utf8)
        try json(profile).write(to: dir.appending(path: "profile"), atomically: true, encoding: .utf8)
        let device = #"{"type":"device","udid":"\#(Self.tv)","name":"\#(Self.tvName)","model":"AppleTV14,1","ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","reachable":true,"developer_mode":true}"#
        let file = dir.appending(path: "graft.sh")
        try #"""
        #!/bin/sh
        d='\#(dir.path)'
        printf '%s\n' "$*" >> "$d/argv.txt"
        settings() {
          printf '{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mobileprovision","signing_team_id":"TEAM1","default_tv_udid":%s,"signing_tvos_profile":%s}\n' "$(cat "$d/tv")" "$(cat "$d/profile")"
        }
        case " $* " in
          *" --set-settings "*)
            if [ -e "$d/refuse" ]; then
              printf 'error: config.yaml is read-only\n' >&2
              exit 2
            fi
            changed=''; prev=''
            for arg in "$@"; do
              case "$prev" in
                --default-tv) printf '"%s"' "$arg" > "$d/tv"; changed="$changed\"default_tv_udid\"," ;;
                --signing-tvos-profile) printf '"%s"' "$arg" > "$d/profile"; changed="$changed\"signing_tvos_profile\"," ;;
              esac
              prev="$arg"
            done
            printf '{"type":"settings-updated","changed":[%s]}\n' "${changed%,}"
            settings ;;
          *" --settings "*) settings ;;
          *" --devices "*)
            printf 'scan\n' >> "$d/scans.txt"
            \#(tvPaired ? "printf '%s\\n' '\(device)'" : ":")
            printf '{"type":"devices-end","count":\#(tvPaired ? 1 : 0),"failed":0}\n' ;;
        esac
        exit 0
        """#.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return (CLIRunner(executable: file), dir)
    }

    private func lines(_ dir: URL, _ name: String) -> [String] {
        ((try? String(contentsOf: dir.appending(path: name), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// The pane's device list, for `pickAtOnce`.
    private var paneDevices: DevicesStore?

    /// Settings as `ContentView` shows it, over stores that have each read
    /// once, in a window taller than every section together.
    private func pane(
        account: AccountMode, tvPaired: Bool, defaultTV: String? = nil, profile: String? = nil,
        onAddAppleTV: (() -> Void)? = nil
    ) async throws -> (box: Hosted, settings: SettingsStore, dir: URL) {
        let (runner, dir) = try cli(tvPaired: tvPaired, defaultTV: defaultTV, profile: profile)
        let settings = SettingsStore(runner: runner)
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        let devices = DevicesStore(runner: runner)
        _ = try await devices.load()
        paneDevices = devices
        XCTAssertEqual(devices.devices.map(\.udid), tvPaired ? [Self.tv] : [], "premise: the TVs paired")
        let view = SettingsView(
            store: settings, devicesStore: devices,
            appStore: AppStoreStore(runner: accountTestShell, shell: NoAdminShell()),
            account: account, onAddAppleTV: onAddAppleTV
        )
        let box = hosted(view, size: NSSize(width: 900, height: 2400))
        try await Task.sleep(nanoseconds: 300_000_000)
        settle(box)
        return (box, settings, dir)
    }

    /// A node's frame on screen, top-left based, as the accessibility tree
    /// places it.
    private func frame(_ node: AccessibilityTree.Node) throws -> CGRect {
        let found = AccessibilityTree.frame(of: node)
        return try XCTUnwrap(found, "\(node.role) \(node.name) has no frame")
    }

    /// The stretch of the pane the section titled `title` takes, top to
    /// bottom: from its title to the next section's. Both ends sit half a
    /// group gap above the titles, so a control that stands a little taller
    /// than its title is in it, and nothing of the section above is.
    private func section(_ title: String, in nodes: [AccessibilityTree.Node]) throws -> Range<CGFloat> {
        let titles: [(title: String, top: CGFloat)] = try nodes.filter { $0.role == kAXStaticTextRole }
            .compactMap { node -> (title: String, top: CGFloat)? in
                guard let text = node.value as? String,
                      let title = Self.sectionTitles.first(where: { $0.caseInsensitiveCompare(text) == .orderedSame })
                else { return nil }
                return (title, try frame(node).minY)
            }
        let top = try XCTUnwrap(titles.first { $0.title == title }?.top,
                                "no section titled \(title) among \(titles.map(\.title))")
        let next = titles.map(\.top).filter { $0 > top }.min() ?? .infinity
        let slack = Metrics.groupGap / 2
        return (top - slack)..<(next - slack)
    }

    private func node(_ node: AccessibilityTree.Node, isIn title: String,
                      _ nodes: [AccessibilityTree.Node]) throws -> Bool {
        try section(title, in: nodes).contains(frame(node).midY)
    }

    private func texts(_ nodes: [AccessibilityTree.Node], _ text: String) -> [AccessibilityTree.Node] {
        nodes.filter {
            $0.role == kAXStaticTextRole && (($0.value as? String) ?? "").caseInsensitiveCompare(text) == .orderedSame
        }
    }

    private func buttons(_ nodes: [AccessibilityTree.Node], _ name: String) -> [AccessibilityTree.Node] {
        nodes.filter { $0.role == kAXButtonRole && $0.name == name }
    }

    /// Click `node` through the window's own event pipeline (`clickButton`'s
    /// way, for one node of several with the same name).
    private func press(_ node: AccessibilityTree.Node, in box: Hosted) throws {
        let onScreen = try frame(node)
        let window = box.window
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        click(at: NSPoint(x: onScreen.midX - window.frame.minX,
                          y: (primaryHeight - onScreen.midY) - window.frame.minY), in: window)
    }

    /// Type `text` over what the field showing `value` holds.
    private func type(_ text: String, intoFieldShowing value: String, in box: Hosted) throws {
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields(in: $0) }
        }
        let field = try XCTUnwrap(
            box.window.contentView.flatMap(fields(in:))?.first { $0.isEditable && $0.stringValue == value },
            "no field showing \(value)"
        )
        XCTAssertTrue(box.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "no field editor")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(box, seconds: 0.1)
    }

    func testAppleTVSectionHasTheButtonAndTheProfileField() async throws {
        let presses = Presses()
        let (box, settings, _) = try await pane(account: .paid, tvPaired: false, profile: Self.savedProfile,
                                                onAddAppleTV: { presses.count += 1 })
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let title = AppleTVSettingsSection.sectionTitle
        XCTAssertEqual(AppleTVSettingsSection.sectionTitle, "Apple TV")
        XCTAssertEqual(AppleTVSettingsSection.note, "Install Apple TV apps on a TV paired over Wi-Fi.")
        XCTAssertEqual(AppleTVSettingsSection.addLabel, "Add Apple TV…")
        _ = try section(title, in: nodes)
        let note = try XCTUnwrap(texts(nodes, AppleTVSettingsSection.note).first, "no note")
        XCTAssertTrue(try node(note, isIn: title, nodes))

        let add = buttons(nodes, AppleTVSettingsSection.addLabel)
        XCTAssertEqual(add.count, 1, "one Add Apple TV… in Settings")
        let button = try XCTUnwrap(add.first)
        XCTAssertTrue(try node(button, isIn: title, nodes))
        XCTAssertNotEqual(button.enabled, false)
        try press(button, in: box)
        settle(box, seconds: 0.2)
        XCTAssertEqual(presses.count, 1, "Add Apple TV… opens the pairing sheet, once")

        let label = texts(nodes, "tvOS profile")
        XCTAssertEqual(label.count, 1)
        XCTAssertTrue(try label.allSatisfy { try node($0, isIn: title, nodes) })
        let field = try XCTUnwrap(nodes.first {
            $0.role == kAXTextFieldRole && ($0.value as? String) == Self.savedProfile
        }, "no field showing the saved tvOS profile")
        XCTAssertTrue(try node(field, isIn: title, nodes))
        XCTAssertNotEqual(field.enabled, false)
        try type(Self.typedProfile, intoFieldShowing: Self.savedProfile, in: box)
        XCTAssertEqual(settings.draft.edited.signingTvosProfile, Self.typedProfile,
                       "the field is the draft's tvOS profile")
        XCTAssertEqual(settings.draft.changed(\.signingTvosProfile), Self.typedProfile)
    }

    func testSigningHasNoTVOSProfile() async throws {
        let (box, _, _) = try await pane(account: .paid, tvPaired: false, profile: Self.savedProfile)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let signing = try section(SettingsView.accountTitle, in: nodes)
        let fields = try nodes.filter { $0.role == kAXTextFieldRole }.filter { signing.contains(try frame($0).midY) }
        XCTAssertEqual(Set(fields.compactMap { $0.value as? String }), ["/c.p12", "/p.mobileprovision", "TEAM1"],
                       "Account and signing has the certificate, the profile and the Team ID, and no tvOS profile")
        XCTAssertEqual(fields.count, 3)
        let label = texts(nodes, "tvOS profile")
        XCTAssertEqual(label.count, 1, "one tvOS profile in Settings")
        XCTAssertFalse(try label.contains { signing.contains(try frame($0).midY) },
                       "the tvOS profile is in Account and signing")
    }

    func testDefaultAppleTVRowLivesInTheAppleTVSection() async throws {
        let (box, _, _) = try await pane(account: .paid, tvPaired: true)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let rows = texts(nodes, "Default Apple TV")
        XCTAssertEqual(rows.count, 1, "one Default Apple TV row once a TV is paired")
        let row = try XCTUnwrap(rows.first)
        XCTAssertTrue(try node(row, isIn: AppleTVSettingsSection.sectionTitle, nodes))
        XCTAssertFalse(try node(row, isIn: SettingsView.buildsTitle, nodes), "the Default Apple TV is in Builds")

        let (unpaired, _, dir) = try await pane(account: .paid, tvPaired: false)
        let empty = try AccessibilityTree.nodes(in: unpaired.window)
        XCTAssertFalse(SettingsView.showsDefaultTV(devices: [], saved: nil), "premise")
        _ = try section(AppleTVSettingsSection.sectionTitle, in: empty)
        XCTAssertEqual(texts(empty, "Default Apple TV").count, 0, "none paired and none saved: no row")
        // Opening Settings never looks for a TV: only Add Apple TV… does.
        XCTAssertFalse(lines(dir, "argv.txt").contains { $0.contains(CLIContract.Flag.pairAppleTV) }, "\(lines(dir, "argv.txt"))")
    }

    /// With no Xcode route in the view, a free Apple ID can't sign for a TV:
    /// the row stays, every control in it is disabled with the reason on its
    /// tooltip, the one shared line under the account row says why (D§6.3),
    /// and the saved default still shows (Review Focus 1). The tvOS profile
    /// isn't shown: a free Apple ID's Apple TV apps get their profile from
    /// Xcode (spec §5.2's 2026-12-18 amendment).
    func testAppleTVSectionIsDisabledOnAFreeAppleID() async throws {
        let presses = Presses()
        let (box, _, _) = try await pane(account: .free, tvPaired: true, defaultTV: Self.tv,
                                         profile: Self.savedProfile, onAddAppleTV: { presses.count += 1 })
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let title = AppleTVSettingsSection.sectionTitle
        let area = try section(title, in: nodes)
        XCTAssertEqual(PaidOnly.settings, "Needs a paid Apple Developer account.")
        let line = texts(nodes, PaidOnly.settings)
        XCTAssertEqual(line.count, 1, "one shared line, not one per row")
        XCTAssertTrue(try node(XCTUnwrap(line.first), isIn: SettingsView.accountTitle, nodes),
                      "the shared line is under the account row")
        _ = try XCTUnwrap(texts(nodes, AppleTVSettingsSection.note).first, "no note")

        let add = try XCTUnwrap(buttons(nodes, AppleTVSettingsSection.addLabel).first, "Add Apple TV… is hidden")
        XCTAssertEqual(add.enabled, false, "Add Apple TV… is live on a free Apple ID")
        XCTAssertEqual(add.help, PaidOnly.settings)
        XCTAssertNil(nodes.first { $0.role == kAXTextFieldRole && ($0.value as? String) == Self.savedProfile },
                     "a free Apple ID's Settings shows the tvOS profile")
        XCTAssertEqual(texts(nodes, "tvOS profile").count, 0, "the tvOS profile's label")
        let pickers = try nodes.filter { $0.role == kAXPopUpButtonRole }.filter { area.contains(try frame($0).midY) }
        XCTAssertEqual(pickers.map { $0.value as? String }, [Self.tvName], "the saved default Apple TV doesn't show")
        XCTAssertTrue(pickers.allSatisfy { $0.enabled == false }, "the Default Apple TV is live on a free Apple ID")
    }

    /// The Save and Revert lying between `top` and `bottom`, with frames.
    private func pair(between top: CGFloat, and bottom: CGFloat,
                      in nodes: [AccessibilityTree.Node]) throws -> [(node: AccessibilityTree.Node, frame: CGRect)] {
        try nodes.filter { $0.role == kAXButtonRole && ["Save", "Revert"].contains($0.name) }
            .map { (node: $0, frame: try frame($0)) }
            .filter { $0.frame.midY > top && $0.frame.midY < bottom }
    }

    /// The Save and Revert under the tvOS profile field showing `profile`,
    /// above Jailbreak dumping.
    private func profilePair(showing profile: String,
                             in nodes: [AccessibilityTree.Node]) throws -> [(node: AccessibilityTree.Node, frame: CGRect)] {
        let field = nodes.first { $0.role == kAXTextFieldRole && ($0.value as? String) == profile }
        let above = try frame(XCTUnwrap(field, "no tvOS profile field showing \(profile)"))
        let next = texts(nodes, JailbreakDumpingSection.sectionTitle).first
        let below = try frame(XCTUnwrap(next, "no Jailbreak dumping row"))
        return try pair(between: above.maxY - 1, and: below.minY + 1, in: nodes)
    }

    /// Wait for `condition`, pumping the pane, for up to 5 s.
    private func eventually(_ box: Hosted, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            settle(box, seconds: 0.05)
        }
        settle(box, seconds: 0.1)
    }

    /// The tvOS profile is Settings' draft (Review Focus 2): its Revert and
    /// Save sit under it, inside the Apple TV row, and act on it alone. An
    /// edit in Account and signing lights that group's pair, not this one.
    /// Save writes the profile once, and scans for no device. The Default
    /// Apple TV applies at once, with no Save, and re-reads the device list.
    func testTheTVOSProfilesSaveSitsUnderItAndTheDefaultTVAppliesAtOnce() async throws {
        let (box, settings, dir) = try await pane(account: .paid, tvPaired: true, profile: Self.savedProfile)
        let row = AppleTVSettingsSection.sectionTitle
        XCTAssertEqual(lines(dir, "scans.txt").count, 1, "premise: one listing, the page's own")
        var nodes = try AccessibilityTree.nodes(in: box.window)
        let area = try section(row, in: nodes)
        var found = try profilePair(showing: Self.savedProfile, in: nodes)
        XCTAssertEqual(found.map { $0.node.name }.sorted(), ["Revert", "Save"], "no pair under the tvOS profile")
        XCTAssertTrue(found.allSatisfy { area.contains($0.frame.midY) }, "the pair isn't in the Apple TV row")
        XCTAssertTrue(found.allSatisfy { $0.node.enabled == false }, "nothing to save: \(found.map { $0.node.enabled })")

        // An edit in Account and signing lights its own pair only.
        try type("TEAM2", intoFieldShowing: "TEAM1", in: box)
        _ = box.window.makeFirstResponder(nil)
        settle(box)
        nodes = try AccessibilityTree.nodes(in: box.window)
        found = try profilePair(showing: Self.savedProfile, in: nodes)
        XCTAssertTrue(found.allSatisfy { $0.node.enabled == false }, "Account and signing's edit lit the Apple TV row's pair")

        // This row's edit lights its pair; its Revert puts back the saved
        // profile and leaves Account and signing's edit.
        try type(Self.typedProfile, intoFieldShowing: Self.savedProfile, in: box)
        _ = box.window.makeFirstResponder(nil)
        settle(box)
        nodes = try AccessibilityTree.nodes(in: box.window)
        found = try profilePair(showing: Self.typedProfile, in: nodes)
        XCTAssertEqual(found.count, 2)
        XCTAssertTrue(found.allSatisfy { $0.node.enabled != false }, "the edit didn't enable its pair")
        let revert = try XCTUnwrap(found.first { $0.node.name == "Revert" }?.node)
        try press(revert, in: box)
        settle(box, seconds: 0.2)
        XCTAssertEqual(settings.draft.edited.signingTvosProfile, Self.savedProfile, "the tvOS profile isn't put back")
        XCTAssertEqual(settings.draft.edited.signingTeamId, "TEAM2", "the row's Revert undid Account and signing's edit")

        // Its Save writes the profile alone, once, and scans for nothing.
        try type(Self.typedProfile, intoFieldShowing: Self.savedProfile, in: box)
        _ = box.window.makeFirstResponder(nil)
        settle(box)
        nodes = try AccessibilityTree.nodes(in: box.window)
        found = try profilePair(showing: Self.typedProfile, in: nodes)
        let save = try XCTUnwrap(found.first { $0.node.name == "Save" }?.node)
        try press(save, in: box)
        try await eventually(box) { !settings.isSaving && settings.settings?.signingTvosProfile == Self.typedProfile }
        XCTAssertNil(settings.lastError)
        var sent = lines(dir, "argv.txt").filter { $0.contains(CLIContract.Flag.setSettings) }
        XCTAssertEqual(sent, ["--json --set-settings --signing-tvos-profile \(Self.typedProfile)"],
                         "the row's Save sent more than its field, or more than once")
        XCTAssertEqual(lines(dir, "scans.txt").count, 1, "a tvOS profile's Save spent a device scan")
        XCTAssertEqual(settings.draft.edited.signingTeamId, "TEAM2", "the save's reseed lost Account and signing's edit")

        // The Default Apple TV, through its picker's one real menu: a pick
        // writes at once and re-reads the list.
        let tvRow = try section(row, in: try AccessibilityTree.nodes(in: box.window))
        chooseInPicker(Self.tvName, in: box, test: self, picker: { node in
            AccessibilityTree.frame(of: node).map { tvRow.contains($0.midY) } ?? false
        }) {
            settings.wanted[.defaultTV] != nil || settings.settings?.defaultTVUDID != nil
        }
        try await eventually(box) {
            !settings.isApplying && settings.settings?.defaultTVUDID == Self.tv && lines(dir, "scans.txt").count == 2
        }
        sent = lines(dir, "argv.txt").filter { $0.contains(CLIContract.Flag.setSettings) }
        XCTAssertEqual(sent.last, "--json --set-settings --default-tv \(Self.tv)", "the pick wasn't written by itself")
        XCTAssertEqual(sent.count, 2, "\(sent)")
        XCTAssertEqual(lines(dir, "scans.txt").count, 2, "the pick didn't re-read the device list")
        nodes = try AccessibilityTree.nodes(in: box.window)
        let pickers = try nodes.filter { $0.role == kAXPopUpButtonRole }.filter { area.contains(try frame($0).midY) }
        XCTAssertEqual(pickers.map { $0.value as? String }, [Self.tvName], "the picker doesn't show the saved TV")
    }

    /// A refused Default Apple TV says why under its picker, in Save's words,
    /// and the picker shows what's saved. No device scan.
    func testARefusedDefaultAppleTVSaysWhyUnderItsPicker() async throws {
        let (box, settings, dir) = try await pane(account: .paid, tvPaired: true, profile: Self.savedProfile)
        try "".write(to: dir.appending(path: "refuse"), atomically: true, encoding: .utf8)

        let devices = try XCTUnwrap(paneDevices, "no device list")
        pickAtOnce(settings, devices, .defaultTV(Self.tv))
        settle(box, seconds: 0.2)
        try await eventually(box) { !settings.isApplying && settings.atOnceFailure[.defaultTV] != nil }

        let words = "config.yaml is read-only."
        XCTAssertEqual(settings.atOnceFailure[.defaultTV], words, "Save's words for the refusal")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let area = try section(AppleTVSettingsSection.sectionTitle, in: nodes)
        // One place, once: a selectable text can come up as two nodes over
        // one another.
        var said: [(node: AccessibilityTree.Node, frame: CGRect)] = []
        for node in texts(nodes, words) {
            let here = try frame(node)
            if let at = said.firstIndex(where: { $0.frame.intersects(here) }) {
                if said[at].node.help == nil, node.help != nil { said[at] = (node, here) }
            } else {
                said.append((node, here))
            }
        }
        XCTAssertEqual(said.count, 1, "no line says why, or more than one: \(said.map { $0.frame })")
        let line = try XCTUnwrap(said.first?.node)
        XCTAssertEqual(line.help, words, "its tooltip is the whole line")
        let lineFrame = try XCTUnwrap(said.first?.frame)
        let pickers = try nodes.filter { $0.role == kAXPopUpButtonRole }.filter { area.contains(try frame($0).midY) }
        let picker = try XCTUnwrap(pickers.first, "no Default Apple TV picker")
        let pickerFrame = try frame(picker)
        let profileLabel = try XCTUnwrap(texts(nodes, "tvOS profile").first)
        let profileFrame = try frame(profileLabel)
        XCTAssertTrue(area.contains(lineFrame.midY), "the line isn't in the Apple TV row")
        XCTAssertGreaterThanOrEqual(lineFrame.minY, pickerFrame.maxY - 1, "the line isn't under the picker")
        XCTAssertLessThanOrEqual(lineFrame.maxY, profileFrame.minY + 1, "the line isn't above the tvOS profile")
        XCTAssertEqual(picker.value as? String, "Ask each time", "the picker pretends the pick was saved")
        XCTAssertNil(settings.settings?.defaultTVUDID)
        XCTAssertNil(settings.lastError, "an alert over the page as well as the line")
        XCTAssertEqual(lines(dir, "scans.txt").count, 1, "a refused pick spent a device scan")
    }
}

/// Hands-on C9: Forget This Apple TV with the TV's page open. `ContentView` in
/// a window like `WindowGroup`'s (full-size content under a unified toolbar),
/// against a `/bin/sh` stand-in for the CLI: twelve apps, a phone and the TV,
/// the sidebar scrolled to its end. Forget goes through the page's button and
/// the dialog's Forget, as a person presses them. Once a listing leaves the TV
/// out, nothing is selected: the TV is gone, so the pane says "Pick an app, a
/// device, or a section." and not "That device isn't connected right now."
/// After Forget, the sidebar's rows sit where its list says they belong, and
/// it scrolls back to its top, with the window's tree read first, as an
/// assistive app reads it. A drop-off keeps the sidebar's list. The offset
/// sidebar seen after Forget in C9 came from Forget's note, which asked for
/// more height than the window has; `BottomNoteWindowLayoutTests` covers that.
@MainActor
final class ForgetSelectionTests: XCTestCase {
    static let tv = "0000XXXX-XXXXXXXXXXXXXX0A"
    static let phone = "0000XXXX-XXXXXXXXXXXXXX01"
    static let apps = 12

    override func setUp() async throws {
        try AccessibilityTree.requireServed()
    }

    private static func line(_ json: String) -> String { "printf '%s\\n' '\(json)'" }

    private static func app(_ i: Int) -> String {
        let n = String(format: "%02d", i)
        return #"{"type":"app","name":"photos-\#(n)","bundle_id":"com.example.photos\#(n)","preferred_version":"latest","tweaks":[],"display_name":"Photos \#(n)","delivery":"sideload","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6}"#
    }

    /// Devices, the phone and the TV; Apps and twelve; Library and four; Activity and two.
    static let rowsWithTV = 3 + 1 + apps + 5 + 3

    /// `--list` prints the apps; `--devices` the phone and the TV, until Forget
    /// or a drop-off (`gone`) leaves the TV out. `--devices --brief` says the
    /// same, so the window's poll lists again only when that changes. With
    /// `hold`, each listing after the first waits for `go` (and marks
    /// `waiting`), so a test can act while a reload is out.
    private func cli(tvReachable: Bool = true) throws -> (CLIRunner, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "forget_sidebar_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let d = dir.path
        let tvJSON = #"{"type":"device","udid":"\#(Self.tv)","name":"Living Room","model":"AppleTV14,1","model_name":"Apple TV 4K (3rd generation)","ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","reachable":\#(tvReachable),"developer_mode":true}"#
        let phoneJSON = #"{"type":"device","udid":"\#(Self.phone)","name":"Example iPhone","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":null}"#
        let tvBrief = #"{"type":"device-brief","udid":"\#(Self.tv)","connection_type":"Network"}"#
        let phoneBrief = #"{"type":"device-brief","udid":"\#(Self.phone)","connection_type":"USB"}"#
        let end = Self.line(#"{"type":"devices-end","count":0,"failed":0}"#)
        let file = dir.appending(path: "graft.sh")
        try """
        #!/bin/sh
        tv() { [ ! -e '\(d)/forgotten' ] && [ ! -e '\(d)/gone' ]; }
        case "$*" in
          *--forget-device*) touch '\(d)/forgotten'
             \(Self.line(#"{"type":"device-forgotten","udid":"\#(Self.tv)","note":"Remove it on the TV too."}"#)) ;;
          "--json --devices --brief")
             \(Self.line(phoneBrief))
             if tv; then \(Self.line(tvBrief)); fi
             \(end) ;;
          "--json --devices")
             if [ -e '\(d)/listed' ] && [ -e '\(d)/hold' ]; then
               touch '\(d)/waiting'
               # Bounded: a test that ends first takes the folder away, and
               # 30 s is the most any test here waits.
               n=0
               while [ ! -e '\(d)/go' ] && [ -d '\(d)' ] && [ $n -lt 600 ]; do sleep 0.05; n=$((n + 1)); done
               [ -d '\(d)' ] || exit 1
             fi
             touch '\(d)/listed'
             \(Self.line(phoneJSON))
             if tv; then \(Self.line(tvJSON)); fi
             \(end) ;;
          "--json --list")
             \((1...Self.apps).map { Self.line(Self.app($0)) }.joined(separator: "\n     ")) ;;
        esac
        exit 0
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return (CLIRunner(executable: file), dir)
    }

    private func touch(_ dir: URL, _ names: String...) {
        for name in names {
            FileManager.default.createFile(atPath: dir.appending(path: name).path, contents: nil)
        }
    }

    private func exists(_ dir: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: dir.appending(path: name).path)
    }

    /// `ContentView` on the TV's page, its apps and the TV's row listed, with
    /// its Apple TV store, so a test can see the token Forget leaves.
    private func host(_ runner: CLIRunner) async throws -> (NSWindow, AppleTVStore) {
        let store = ConfigStore(runner: runner, notify: { _ in })
        let appleTV = AppleTVStore(runner: runner)
        let window = window(ContentView(store: store, selection: .device(Self.tv), adminShell: NoAdminShell(),
                                        appleTV: appleTV))
        await eventually({ store.apps.count == Self.apps }, timeout: 10, "the apps")
        await eventually({ self.sidebar(window)?.numberOfRows == Self.rowsWithTV }, timeout: 10, "the TV's row")
        await settle(window, 1)
        return (window, appleTV)
    }

    /// The row views on screen that don't sit where the list says their row is.
    private func misplaced(_ list: NSTableView) -> [String] {
        (0..<list.numberOfRows).compactMap { row -> String? in
            guard let view = list.rowView(atRow: row, makeIfNecessary: false) else { return nil }
            let place = list.rect(ofRow: row)
            return abs(view.frame.minY - place.minY) < 0.5 ? nil : "row \(row) at \(view.frame.minY), belongs at \(place.minY)"
        }
    }

    /// Where row 0's view starts, in points from the window's top; nil when it has none.
    private func firstRowTop(_ list: NSTableView, in window: NSWindow) -> CGFloat? {
        list.rowView(atRow: 0, makeIfNecessary: false).map { window.frame.height - $0.convert($0.bounds, to: nil).maxY }
    }

    private func scrollToEnd(_ list: NSTableView) {
        guard let clip = list.enclosingScrollView?.contentView else { return }
        scroll(list, toY: list.frame.height - clip.bounds.height)
    }

    private func waitForButton(_ name: String, in window: NSWindow) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if try AccessibilityTree.nodes(in: window).contains(where: { $0.role == kAXButtonRole && $0.name == name }) { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("no \(name) button")
    }

    /// A window like `WindowGroup`'s, made key so a click reaches it.
    private func window<V: View>(_ view: V) -> NSWindow {
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = []
        if #available(macOS 14, *) { controller.sceneBridgingOptions = .all }
        let size = NSSize(width: 1100, height: 640)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.animationBehavior = .none
        window.toolbarStyle = .unified
        window.contentViewController = controller
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        HostedWindows.track(window)
        return window
    }

    /// The sidebar's table: the first column of the window's split view.
    private func sidebar(_ window: NSWindow) -> NSTableView? {
        func split(_ view: NSView) -> NSSplitView? {
            (view as? NSSplitView) ?? view.subviews.lazy.compactMap(split).first
        }
        guard let root = window.contentView, let column = split(root)?.arrangedSubviews.first else { return nil }
        return backingTableView(in: column)
    }

    private func settle(_ window: NSWindow, _ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    private func scroll(_ table: NSTableView, toY y: CGFloat) {
        guard let scroll = table.enclosingScrollView else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private func sheet(over window: NSWindow) async throws -> NSWindow {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let sheet = window.attachedSheet { return sheet }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTFail("no Forget dialog over the window")
        throw CancellationError()
    }

    private func button(_ title: String, in sheet: NSWindow) -> NSButton? {
        func views(in view: NSView?) -> [NSView] {
            guard let view else { return [] }
            return [view] + view.subviews.flatMap { views(in: $0) }
        }
        return views(in: sheet.contentView).compactMap { $0 as? NSButton }.first { $0.title == title }
    }

    func test_after_forget_nothing_is_selected_and_the_sidebar_s_rows_sit_where_they_belong_and_scroll_to_the_top() async throws {
        let (runner, dir) = try cli()
        let (window, appleTV) = try await host(runner)
        let table = try XCTUnwrap(sidebar(window))
        let scrollView = try XCTUnwrap(table.enclosingScrollView)
        let titleBar = scrollView.contentInsets.top
        XCTAssertGreaterThan(titleBar, 0, "the list runs under the title bar, as in the app")
        XCTAssertGreaterThan(table.frame.height, scrollView.contentView.bounds.height,
                             "the sidebar has to scroll for this to test anything")
        // As in C9: the sidebar scrolled to its end, the TV's row out of sight above.
        scrollToEnd(table)
        await settle(window, 0.5)

        _ = try AccessibilityTree.nodes(in: window)
        try clickButton(named: AppleTVDetailView.forgetLabel, in: window)
        let ask = try await sheet(over: window)
        try XCTUnwrap(button("Forget", in: ask), "the dialog's Forget").performClick(nil)
        await eventually({ self.exists(dir, "forgotten") }, timeout: 10, "--forget-device")
        await eventually({ self.sidebar(window)?.numberOfRows == Self.rowsWithTV - 1 }, timeout: 10, "the TV's row to go")
        await settle(window, 1)
        // Looked up again: whichever table the window shows after Forget.
        let list = try XCTUnwrap(sidebar(window))

        // Every row on screen sits where the list says its row is.
        XCTAssertEqual(misplaced(list), [], "rows left where they were before the TV's row went")

        // And the list scrolls: to its end, then back to the top, where the
        // first row is drawn right below the title bar. Going down first is
        // what makes the way back up a test.
        let clip = try XCTUnwrap(list.enclosingScrollView).contentView
        scrollToEnd(list)
        await settle(window, 0.5)
        XCTAssertGreaterThan(clip.bounds.origin.y, 0, "the list didn't scroll down")
        scroll(list, toY: -titleBar)
        await settle(window, 0.5)
        let top = firstRowTop(list, in: window)
        XCTAssertNotNil(top, "scrolled to the top, the sidebar has no first row: it can't be scrolled back up")
        if let top { XCTAssertEqual(top, titleBar, accuracy: 0.5, "the first row starts right below the title bar") }

        // The TV's page went with its row: nothing is selected, as after an app is removed.
        let texts = try AccessibilityTree.texts(in: window)
        XCTAssertFalse(texts.contains("This device isn't connected."),
                       "the selection stayed on the forgotten TV")
        XCTAssertTrue(texts.contains("Select an app, device or section."), "\(texts)")
        // And the token is spent: a TV paired again under the same UDID that
        // later drops off a poll keeps its selection.
        XCTAssertNil(appleTV.forgottenUDID, "Forget's token outlived the listing that left the TV out")
    }

    /// A TV that a listing leaves out with no Forget (a Wi-Fi drop-off) keeps
    /// its selection, so its page says it isn't connected, and the sidebar
    /// keeps its list. Here the listing is the one the page of a TV shown Not
    /// reachable asks for.
    func test_a_tv_gone_from_a_listing_without_forget_keeps_its_selection_and_its_list() async throws {
        let (runner, dir) = try cli(tvReachable: false)
        touch(dir, "hold")
        let (window, _) = try await host(runner)
        await eventually({ self.exists(dir, "waiting") }, timeout: 10, "the page's listing")
        let before = try XCTUnwrap(sidebar(window))
        touch(dir, "gone", "go")
        await eventually({ self.sidebar(window)?.numberOfRows == Self.rowsWithTV - 1 }, timeout: 10, "the TV's row to go")
        await settle(window, 1)
        XCTAssertTrue(sidebar(window) === before, "the sidebar's list was built again for a TV that dropped off")
        let texts = try AccessibilityTree.texts(in: window)
        XCTAssertTrue(texts.contains("This device isn't connected."), "\(texts)")
    }

    /// Forget's note dismissed before the reload after Forget lands: once the
    /// listing leaves the TV out, the selection is still cleared.
    func test_forget_finishes_when_its_note_is_dismissed_before_the_reload_lands() async throws {
        let (runner, dir) = try cli()
        touch(dir, "hold")
        let (window, appleTV) = try await host(runner)
        try clickButton(named: AppleTVDetailView.forgetLabel, in: window)
        let ask = try await sheet(over: window)
        try XCTUnwrap(button("Forget", in: ask), "the dialog's Forget").performClick(nil)
        await eventually({ self.exists(dir, "waiting") }, timeout: 10, "the reload after Forget")
        try await waitForButton("Dismiss", in: window)
        try clickButton(named: "Dismiss", in: window)
        await settle(window, 0.5)
        let shown = try AccessibilityTree.texts(in: window)
        XCTAssertFalse(shown.contains(AppleTVStore.forgottenTitle("Living Room")), "the note is still up")
        XCTAssertEqual(sidebar(window)?.numberOfRows, Self.rowsWithTV, "the reload landed before the note went")
        // The TV is still listed, so Forget's token waits for the listing that leaves it out.
        XCTAssertEqual(appleTV.forgottenUDID, Self.tv, "Forget's token was spent while the TV was still listed")

        touch(dir, "go")
        await eventually({ self.sidebar(window)?.numberOfRows == Self.rowsWithTV - 1 }, timeout: 10, "the TV's row to go")
        await settle(window, 1)
        let texts = try AccessibilityTree.texts(in: window)
        XCTAssertFalse(texts.contains("This device isn't connected."),
                       "the selection stayed on the forgotten TV")
        XCTAssertTrue(texts.contains("Select an app, device or section."), "\(texts)")
        XCTAssertNil(appleTV.forgottenUDID, "Forget's token outlived the listing that left the TV out")
    }
}

/// C9, the shifted window after Forget: a note along the bottom of the pane
/// whose text was wrapped with a vertical fixed size made the window
/// content's minimum height grow with the note's height at a narrow width.
/// AppKit then laid both columns out taller than the window, centered, so
/// the sidebar's and the pane's tops sat under the title bar and the note
/// itself fell below the window. The real CLI's note is long enough to do it
/// at the owner's window size; a short one wasn't, which is why a stand-in
/// with a short note never showed it.
@MainActor
final class BottomNoteWindowLayoutTests: XCTestCase {
    private static let size = NSSize(width: 900, height: 612)

    /// A window like Graft's: a sidebar list beside a pane, with `strip`
    /// along the pane's bottom, the way ContentView puts its notes there.
    private func window<Strip: View>(@ViewBuilder strip: @escaping () -> Strip) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { window.close() }
        window.contentView = NSHostingView(rootView: NavigationSplitView {
            List(0..<24, id: \.self) { Text("Row \($0)") }
        } detail: {
            Text("Page")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) { strip() }
        })
        return window
    }

    private func settle(_ window: NSWindow) async {
        for _ in 0..<6 {
            window.contentView?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Every scroll view's frame, in the content view's coordinates.
    private func scrollFrames(_ window: NSWindow) -> [NSRect] {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        guard let content = window.contentView else { return [] }
        return all(content).compactMap { $0 as? NSScrollView }.map { $0.convert($0.bounds, to: content) }
    }

    private func assertInside(_ window: NSWindow, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let bounds = window.contentView?.bounds ?? .zero
        XCTAssertEqual(bounds.height, Self.size.height, accuracy: 0.5, "the window grew to fit \(what)", file: file, line: line)
        let frames = scrollFrames(window)
        XCTAssertFalse(frames.isEmpty, "no scroll view to measure", file: file, line: line)
        for frame in frames {
            XCTAssertLessThanOrEqual(frame.height, bounds.height + 0.5,
                                     "\(what): a column is taller than the window: \(frame) in \(bounds)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(frame.minY, -0.5,
                                        "\(what): a column starts outside the window: \(frame) in \(bounds)", file: file, line: line)
        }
    }

    func test_forgets_note_with_the_real_cli_text_keeps_both_columns_inside_the_window() async throws {
        let store = AppleTVStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/usr/bin/false")))
        let window = window { EmptyView() }
        window.contentView = NSHostingView(rootView: NavigationSplitView {
            List(0..<24, id: \.self) { Text("Row \($0)") }
        } detail: {
            Text("Page")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .forgottenAppleTVNotice(store)
        })
        await settle(window)
        assertInside(window, "before Forget")
        store.forgotten = .init(udid: "U", name: "Living Room", note: AppleTVStore.forgetNote)
        await settle(window)
        assertInside(window, "Forget's note")
    }

    func test_a_failed_updates_long_reason_keeps_both_columns_inside_the_window() async throws {
        let why = "GitHub answered with something Graft couldn't read, so the update stopped before anything "
            + "was downloaded. Graft keeps running this version. Try again later, or download the new version "
            + "from its release page and replace Graft in your Applications folder."
        let window = window {
            UpdateNotice(notice: UpdateStore.Notice(version: "9.9", state: .failed(why, retryable: true)),
                         onUpdate: {}, onRestart: {}, onOpenPage: {})
        }
        await settle(window)
        assertInside(window, "a failed update's reason")
    }
}
