import XCTest
@testable import Graft

/// The two pure decisions behind the app pane's "Build for this Mac".
///
/// Static members of the view rather than a hosted body, for the reason
/// `AppDetailView.identityLine` and `BuildsView`-style row actions are: the
/// interesting part is a function of a build-log row and a subprocess's answer,
/// and asserting it through a rendered SwiftUI body would be slower, more
/// brittle, and would need a real `graft` to produce the row.
final class AppDetailMacBuildTests: XCTestCase {
    /// B3: Build & Install with no IPA failed with a red card of CLI flags.
    /// It waits, saying how to add one. Only once the cache has said there's
    /// none: a read still running, or one that failed, isn't that answer.
    func test_build_and_install_waits_while_the_ipa_is_known_to_be_missing() {
        let missing = CachedIPARecord(exists: false, app: "example", bundleId: "", version: "", filename: "",
                                      path: "", sizeBytes: 0)
        let staged = CachedIPARecord(exists: true, app: "example", bundleId: "com.example.app", version: "1.0",
                                     filename: "com.example.app_1.0.ipa", path: "/x.ipa", sizeBytes: 1)

        XCTAssertEqual(AppDetailView.missingIPA(missing, use: AppStoreSourceRow.getLatestButton),
                       "Add a decrypted IPA first: drop one on the IPA section below, or use Get latest from App Store.")
        XCTAssertNil(AppDetailView.missingIPA(staged, use: AppStoreSourceRow.getLatestButton))
        XCTAssertNil(AppDetailView.missingIPA(nil, use: AppStoreSourceRow.getLatestButton), "not read yet is no answer")
    }

    /// A get button that waits for sign-in (or a claim that can't run) isn't
    /// named: the line says to drop an IPA, and the App Store row says why the
    /// button waits.
    func test_the_ipa_wait_names_no_get_that_waits_for_sign_in() {
        let missing = CachedIPARecord(exists: false, app: "example", bundleId: "", version: "", filename: "",
                                      path: "", sizeBytes: 0)
        let dropOnly = "Add a decrypted IPA first: drop one on the IPA section below."
        let waiting = AppDetailView.ipaWaitNames(.getLatest, getBlocked: AppStoreStore.signedOutReason,
                                                 claimBlocked: nil)
        XCTAssertNil(waiting)
        XCTAssertEqual(AppDetailView.missingIPA(missing, use: waiting), dropOnly)
        XCTAssertNil(AppDetailView.ipaWaitNames(.getFree, getBlocked: nil, claimBlocked: AppStoreStore.signedOutReason))
        XCTAssertEqual(AppDetailView.ipaWaitNames(.getLatest, getBlocked: nil, claimBlocked: "x"),
                       "Get latest from App Store")
        XCTAssertEqual(AppDetailView.ipaWaitNames(.getFree, getBlocked: "x", claimBlocked: nil), "Get (free)")
        XCTAssertNil(AppDetailView.ipaWaitNames(.openInStore, getBlocked: nil, claimBlocked: nil))
        XCTAssertNil(AppDetailView.ipaWaitNames(nil, getBlocked: nil, claimBlocked: nil))
    }

    /// The wait names the button the App Store row shows, from the row's own
    /// choice (`AppStoreSourceRow.getButton`): Get latest from App Store, or
    /// Get (free) for a free app the Apple ID doesn't have yet. For a paid
    /// app it doesn't have (Open in App Store), only the drop: Graft never
    /// buys, and that button says the rest.
    func test_the_ipa_wait_names_the_button_the_app_store_row_shows() {
        let missing = CachedIPARecord(exists: false, app: "example", bundleId: "", version: "", filename: "",
                                      path: "", sizeBytes: 0)
        let free = AppStoreStore.LicenseNeed(price: 0, formattedPrice: "Free", trackId: 1)
        let paid = AppStoreStore.LicenseNeed(price: 2.99, formattedPrice: "$2.99", trackId: 1)
        func button(_ license: AppStoreStore.LicenseNeed?) -> AppStoreSourceRow.GetButton? {
            AppStoreSourceRow.getButton(license: license, version: nil, showsGetLatest: true)
        }
        XCTAssertEqual(button(nil), .getLatest)
        XCTAssertEqual(button(free), .getFree)
        XCTAssertEqual(button(paid), .openInStore)
        XCTAssertNil(AppStoreSourceRow.getButton(license: nil, version: nil, showsGetLatest: false),
                     "Get latest in ⋯: no button on the row")
        XCTAssertEqual(AppDetailView.missingIPA(missing, use: button(nil)?.namedByIPAWait),
                       "Add a decrypted IPA first: drop one on the IPA section below, or use Get latest from App Store.")
        XCTAssertEqual(AppDetailView.missingIPA(missing, use: button(free)?.namedByIPAWait),
                       "Add a decrypted IPA first: drop one on the IPA section below, or use Get (free).")
        XCTAssertEqual(AppDetailView.missingIPA(missing, use: button(paid)?.namedByIPAWait),
                       "Add a decrypted IPA first: drop one on the IPA section below.")
        XCTAssertEqual([AppStoreSourceRow.GetButton.getLatest, .getFree, .openInStore].map(\.label),
                       ["Get latest from App Store", "Get (free)", "Open in App Store"])
    }

    /// Where no App Store get can run (an Intel Mac, or the Intel download),
    /// Get latest is disabled: the wait doesn't send anyone to it.
    func test_without_app_store_gets_the_ipa_wait_names_only_the_drop() {
        let missing = CachedIPARecord(exists: false, app: "example", bundleId: "", version: "", filename: "",
                                      path: "", sizeBytes: 0)

        XCTAssertEqual(AppDetailView.missingIPA(missing, use: nil),
                       "Add a decrypted IPA first: drop one on the IPA section below.")
    }

    /// The re-verify of B3: Build for this Mac and Export IPA… ran with no
    /// IPA too, and failed with flag hints. Both wait for it now; only the
    /// Mac build waits for a refusal of every build, since an export signs
    /// nothing.
    func test_build_for_this_mac_and_export_wait_for_an_ipa_too() {
        let missing = CachedIPARecord(exists: false, app: "example", bundleId: "", version: "", filename: "",
                                      path: "", sizeBytes: 0)
        let staged = CachedIPARecord(exists: true, app: "example", bundleId: "com.example.app", version: "1.0",
                                     filename: "com.example.app_1.0.ipa", path: "/x.ipa", sizeBytes: 1)
        let refused = "Sideload needs a paid Apple Developer account."
        let latest = AppStoreSourceRow.getLatestButton
        let words = AppDetailView.missingIPA(missing, use: latest)

        XCTAssertEqual(AppDetailView.popoverWait(.macBuild, refusal: nil, cached: missing, use: latest), words)
        XCTAssertEqual(AppDetailView.popoverWait(.export, refusal: nil, cached: missing, use: latest), words)
        XCTAssertEqual(AppDetailView.popoverWait(.macBuild, refusal: refused, cached: staged, use: latest), refused)
        XCTAssertNil(AppDetailView.popoverWait(.export, refusal: refused, cached: staged, use: latest),
                     "an export signs nothing: a sideload app on a free Apple ID can still have one")
        XCTAssertNil(AppDetailView.popoverWait(.macBuild, refusal: nil, cached: nil, use: latest),
                     "not read yet is no answer")
        XCTAssertEqual(AppDetailView.popoverWait(.export, refusal: nil, cached: missing, use: nil),
                       AppDetailView.missingIPA(missing, use: nil))
        XCTAssertEqual(AppDetailView.popoverWait(.macBuild, refusal: nil, cached: missing, use: "Get (free)"),
                       AppDetailView.missingIPA(missing, use: "Get (free)"))
    }


    // MARK: - Which archive gets handed over

    func test_a_mac_build_hands_over_its_archive() throws {
        XCTAssertEqual(
            AppDetailView.handoffFilename(from: try record(target: "mac")),
            "example_21.16.2_20260818T134203.ipa"
        )
    }

    /// The polarity that matters, and the reason this function exists at all.
    ///
    /// `--install-to-mac` does not check: it hands whatever file it is named to
    /// PlayCover. A device build sent through it installs an app whose tweak
    /// dylib still wants the private `Preferences.framework` macOS does not
    /// have — the mirror of the hazard `--reinstall-build` refuses on the other
    /// side, and the one this whole feature is shaped around.
    func test_a_device_build_is_never_handed_to_playcover() throws {
        XCTAssertNil(AppDetailView.handoffFilename(from: try record(target: "device")))
    }

    /// A failed build's row carries no artifact — `cli.py` NULLs `ipa_path`
    /// unless the build succeeded — so there is nothing to install.
    func test_a_failed_build_hands_over_nothing() throws {
        XCTAssertNil(
            AppDetailView.handoffFilename(from: try record(target: "mac", success: false))
        )
        XCTAssertNil(
            AppDetailView.handoffFilename(from: try record(target: "mac", ipaPath: nil))
        )
    }

    /// The archive may have been swept away by the retention prune, which
    /// clears the path on the row rather than deleting it.
    func test_an_archiveless_row_hands_over_nothing() throws {
        XCTAssertNil(
            AppDetailView.handoffFilename(from: try record(target: "mac", ipaPath: ""))
        )
    }

    /// There is no row at all when the `--builds` read failed, and a build
    /// nothing recorded is not one to hand over.
    func test_no_record_hands_over_nothing() {
        XCTAssertNil(AppDetailView.handoffFilename(from: nil))
    }

    /// A filename, not the path: `--install-to-mac` refuses anything with a
    /// directory in it ("is not a filename"), and resolves the bare name
    /// against `cache_dir` and then `built_dir`.
    func test_the_handoff_takes_the_filename_not_the_path() throws {
        let filename = AppDetailView.handoffFilename(
            from: try record(target: "mac", ipaPath: "/Users/t/.graft/built/x.ipa")
        )
        XCTAssertEqual(filename, "x.ipa")
    }

    // MARK: - A failed handoff is not a failed build

    /// PlayCover refusing the file adds two warnings to the transcript and
    /// nothing else.
    ///
    /// The "nothing else" is the assertion, and it is carried by the type: a
    /// `Handoff` produces `[LogLine]`, which cannot express a failed build.
    /// `buildState` and `store.noteBuildFailure` are the only two things that
    /// paint one and neither is reachable from here — so a run whose handoff
    /// failed keeps the `✓ done` its `build-end` earned, and the archive it
    /// made stays listed for the retry.
    func test_a_refused_handoff_only_adds_transcript() {
        let lines = AppDetailView.Handoff
            .refused(filename: "x.ipa", complaint: "PlayCover is not installed")
            .logLines
        XCTAssertEqual(lines.map(\.kind), [.warn, .warn])
        XCTAssertEqual(
            lines.first?.text, "  ✗ PlayCover is not installed",
            "the CLI's own sentence, carried rather than composed"
        )
        XCTAssertEqual(
            lines.last?.text,
            "The build succeeded and x.ipa is saved. To retry, choose Install on Mac… on its row "
            + "in Builds.",
            "a user who reads this as a failed build rebuilds for nothing"
        )
    }

    /// The handoff's line, streamed the moment the CLI says it, doesn't claim
    /// an install: `open -b` returns as soon as LaunchServices delivers the
    /// event. The waiting line says what comes next (spec 5d item 7).
    func test_the_handoff_streams_its_line_and_the_wait() throws {
        let handed = try BuildEvent.decode(line: #"{"type":"handed-to-playcover","filename":"x.ipa","path":"/tmp/x.ipa","bundle_id":"com.example.app","display_name":"Example"}"#)
        let lines = MacInstall.streamLines(for: handed, app: "example")
        XCTAssertEqual(lines.map(\.text), [
            "  ✓ handed x.ipa to PlayCover",
            "Waiting for PlayCover to install Example…",
        ])
        XCTAssertFalse(lines[0].text.contains("installed"), "nothing has seen an install finish yet")
    }

    func test_the_wait_names_the_app_by_the_panes_name_when_the_archive_has_none() throws {
        let handed = try BuildEvent.decode(line: #"{"type":"handed-to-playcover","filename":"x.ipa","path":"/tmp/x.ipa","bundle_id":"com.example.app"}"#)
        XCTAssertEqual(MacInstall.streamLines(for: handed, app: "Example").last?.text,
                       "Waiting for PlayCover to install Example…")
    }

    /// An install the CLI confirmed ends the pane's log with it, and the
    /// first-handoff notice — still transcript only.
    func test_a_confirmed_install_ends_the_log_with_it() throws {
        guard case let .playCoverInstalled(record) = try BuildEvent.decode(line: #"{"type":"playcover-installed","bundle_id":"com.example.app","version":"1.0","display_name":"Example","settings_disabled":["keymapping"],"settings_restored":[]}"#)
        else { return XCTFail("fixture") }
        let install = MacInstall(handed: nil, ending: .installed(record))
        let lines = AppDetailView.Handoff.of(install, filename: "x.ipa", app: "example").logLines
        XCTAssertEqual(lines.map(\.text), [
            "  ✓ PlayCover installed Example 1.0. Open it from PlayCover.",
            "Graft turned off PlayCover's keymapping for Example. For a game, turn keymapping "
                + "back on in PlayCover; Graft keeps it from then on.",
        ])
    }

    func test_a_refusal_is_still_the_refusal() {
        let install = MacInstall(handed: nil, ending: .refused("PlayCover is not installed"))
        XCTAssertEqual(
            AppDetailView.Handoff.of(install, filename: "x.ipa", app: "example"),
            .refused(filename: "x.ipa", complaint: "PlayCover is not installed")
        )
    }

    func test_a_stopped_wait_is_one_dim_line_not_a_failure() {
        let lines = AppDetailView.Handoff.of(
            MacInstall(handed: nil, ending: .stopped), filename: "x.ipa", app: "Example"
        ).logLines
        XCTAssertEqual(lines.map(\.kind), [.dim])
    }

    /// The wait keeps the build slot, so Stop is there while it runs (spec
    /// 5d item 7); a phone build's slot goes when the CLI exits, as before.
    func test_only_a_mac_build_holds_the_slot_through_the_handoff() {
        var mac = BuildOptions()
        mac.forPlaycover = true
        XCTAssertTrue(AppDetailView.holdsSlotThroughHandoff(mac))
        XCTAssertFalse(AppDetailView.holdsSlotThroughHandoff(BuildOptions()))
    }

    // MARK: - Stop during the wait

    /// Once the build has handed over and only the wait for PlayCover is
    /// left, Stop says that's what it stops.
    func test_the_stop_confirmation_says_what_it_stops() {
        XCTAssertEqual(StopWords.title(name: "Example", waitingForPlayCover: false), "Stop building Example?")
        XCTAssertEqual(StopWords.keep(waitingForPlayCover: false), "Keep building")
        XCTAssertEqual(StopWords.title(name: "Example", waitingForPlayCover: true), "Stop waiting for PlayCover?")
        XCTAssertEqual(StopWords.keep(waitingForPlayCover: true), "Keep waiting")
    }

    @MainActor
    func test_only_the_building_app_can_be_waiting_and_the_consequence_says_so() {
        let store = ConfigStore(
            runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")), notify: { _ in }
        )
        store.noteWaitingForPlayCover("example")
        XCTAssertNil(store.waitingForPlayCover, "nothing is building, so nothing is waiting")
        XCTAssertFalse(store.cancelConsequence.contains("PlayCover"))
        XCTAssertEqual(
            ConfigStore.waitingConsequence,
            "PlayCover keeps the build and continues installing it. Graft only stops waiting, "
                + "and won't report when the install finishes."
        )
    }

    // MARK: - What to expect (spec 5d item 4)

    func test_the_expectations_are_the_specs_words() {
        XCTAssertEqual(
            PlayCover.expectations,
            "Not every iPhone or iPad app runs under PlayCover, even without tweaks: some open to "
                + "a blank window, can't open their data, or have buttons that don't respond. If an "
                + "app doesn't work, try it without tweaks first (Install on Mac… on its row in "
                + "IPAs); if that fails too, PlayCover can't run that app."
        )
    }

    /// D§7.18's tooltip says what to expect of any app under PlayCover, in
    /// short; `PlayCover.expectations` is the long form the README and wiki
    /// pin.
    func test_build_for_this_mac_says_what_to_expect() {
        XCTAssertTrue(AppDetailView.macBuildHelp.contains("Some apps don't run under PlayCover"),
                      AppDetailView.macBuildHelp)
        XCTAssertTrue(AppDetailView.macBuildHelp.contains("try it without tweaks"), AppDetailView.macBuildHelp)
    }

    func test_the_readme_says_the_same() throws {
        let readme = try SourceScan.appSources()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("README.md")
        let text = try String(contentsOf: readme, encoding: .utf8)
            .replacingOccurrences(of: "\n", with: " ")
        XCTAssertTrue(text.contains(PlayCover.expectations), "README's Running builds on this Mac")
    }

    func test_a_build_with_no_archive_says_so_rather_than_going_quiet() {
        let lines = AppDetailView.Handoff.noArchive.logLines
        XCTAssertEqual(lines.map(\.kind), [.warn])
        XCTAssertEqual(lines.map(\.text), [
            "The build finished, but Graft recorded no Mac archive to hand over. Check the Builds page.",
        ], "a page, not a pane (D§5.3)")
    }

    // MARK: - Fixture

    /// A `--builds` row, decoded the way `BuildEvent` decodes one, so the
    /// `target` field goes through the same `CodingKeys` production does.
    private func record(
        target: String,
        success: Bool = true,
        ipaPath: String? = "/Users/t/.graft/built/example_21.16.2_20260818T134203.ipa"
    ) throws -> BuildRecord {
        let path = ipaPath.map { "\"\($0)\"" } ?? "null"
        let json = """
        {"id":1,"timestamp":"2026-08-18T13:42:03","app":"example",
         "bundle_id":"com.example.app","version":"21.16.2","tweaks":[],
         "ipa_path":\(path),"ipa_sha256":null,"log_path":null,
         "signing_team":null,"udid":null,"success":\(success),"error":null,
         "target":"\(target)"}
        """
        // A plain decoder, which is what `BuildEvent.decode` uses — the field
        // names come from `BuildRecord.CodingKeys`, not from a key strategy.
        return try JSONDecoder().decode(BuildRecord.self, from: Data(json.utf8))
    }

    /// Build for this Mac waits on the whole busy slot, not only a build: a
    /// device check, a re-sign, a Reinstall… or an update would have
    /// `launchBuild` refuse a silent press. Its tooltip is the busy reason,
    /// and it is enabled again once the slot is free.
    @MainActor
    func test_build_for_this_mac_waits_on_every_holder_of_the_busy_slot() {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        func store() -> ConfigStore { ConfigStore(runner: sh, cliArgs: ["-c", "true"], notify: { _ in }) }
        func gate(_ store: ConfigStore) -> (disabled: Bool, help: String) {
            (AppDetailView.macBuildDisabled(slotTaken: store.buildSlotTaken, ipaBusy: false, wait: nil),
             AppDetailView.macBuildTip(wait: nil, busy: store.busy?.explanation))
        }
        let free = store()
        XCTAssertEqual(gate(free).disabled, false)
        XCTAssertEqual(gate(free).help, AppDetailView.macBuildHelp)

        let checking = store()
        XCTAssertTrue(checking.beginDeviceCheck(appName: "example"))
        let resigning = store()
        XCTAssertTrue(resigning.beginResign(appName: "example"))
        let reinstalling = store()
        XCTAssertTrue(reinstalling.beginReinstall(appName: "example"))
        let updating = store()
        XCTAssertTrue(updating.beginUpdate(apps: ["example"]))
        for held in [checking, resigning, reinstalling, updating] {
            XCTAssertFalse(held.launchBuild(appName: "example", delivery: .unknown) {},
                           "premise: a press would do nothing (\(held.busy?.explanation ?? ""))")
            XCTAssertTrue(gate(held).disabled, "waits while \(held.busy?.explanation ?? "")")
            XCTAssertEqual(gate(held).help, held.busy?.explanation)
        }
        XCTAssertEqual(gate(checking).help, "Checking the device — wait for it to finish")
        checking.endDeviceCheck(appName: "example")
        XCTAssertFalse(gate(checking).disabled, "enabled again once the check ends")
        resigning.endResign(appName: "example")
        XCTAssertFalse(gate(resigning).disabled, "enabled again when the slot is free")
        XCTAssertEqual(AppDetailView.macBuildTip(wait: "Add a decrypted IPA first", busy: "x"), "Add a decrypted IPA first")
    }
}
