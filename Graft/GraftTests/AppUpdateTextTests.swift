import XCTest
@testable import Graft

/// Spec 4.2–4.4's words and decisions, one state at a time.
final class AppUpdateTextTests: XCTestCase {
    private typealias F = UpdatePlanFixture

    private func delivery(_ kind: DeliveryKind) -> DeliveryStateRecord {
        DeliveryStateRecord(app: "example", kind: kind, summary: "s", reasons: [], pushedAt: nil)
    }

    // MARK: Every device the app is on (contract G)

    /// The iPad needs the install and isn't connected: the CLI says so,
    /// with `install` false (nothing installs there in this run).
    private func waitingPad() -> [String: Any] {
        F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad"))
    }

    /// The iPhone is current; the iPad needs the install but isn't
    /// connected. Nothing can happen now (spec §11.3, devices that are gone),
    /// but there is something to update once it's back.
    func test_work_waiting_for_a_device_is_not_work_for_now() {
        let plan = F.plan(F.app("example", targets: [F.target("Example iPhone", install: false), waitingPad()]))

        XCTAssertFalse(plan.actionable, "premise: the CLI's word")
        XCTAssertFalse(plan.nothingToDo, "premise: waiting work counts")
        XCTAssertFalse(plan.isActionable)
        XCTAssertTrue(plan.hasUpdate, "something to update once it's back")
        XCTAssertEqual(plan.installTargets, [])
        XCTAssertEqual(plan.waitingTargets.map(\.udid), [F.pad])
    }

    /// The app's own reading holds even if the CLI's `actionable` counted a
    /// waiting device's work as work now.
    func test_a_waiting_devices_work_never_counts_as_work_now() {
        let plan = F.plan(F.app("example", targets: [F.target("Example iPhone", install: false), waitingPad()],
                                actionable: true))

        XCTAssertFalse(plan.isActionable)
    }

    func test_a_new_build_installs_on_every_ready_device_and_waits_for_the_rest() {
        let plan = F.plan(F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), waitingPad(), F.target("Spare iPhone", udid: F.spare),
        ]))

        XCTAssertTrue(plan.isActionable)
        XCTAssertEqual(plan.installTargets.map(\.udid), [F.phone, F.spare])
        XCTAssertEqual(plan.waitingTargets.map(\.udid), [F.pad], "the new build reaches it once it's back")
    }

    func test_an_install_only_offered_is_not_an_update() {
        let offered = F.app("example", install: false, installSkipped: "Re-installed an older build",
                            manualInstall: true)
        let plan = F.plan(offered)

        XCTAssertTrue(plan.manualInstall)
        XCTAssertFalse(plan.nothingToDo, "premise")
        XCTAssertFalse(plan.isActionable, "no badge, and not in Update All (spec §11.1)")
        XCTAssertFalse(plan.hasUpdate)
        var counted = offered
        counted["actionable"] = true
        XCTAssertFalse(F.plan(counted).isActionable, "even if the CLI counted it")
    }

    /// A device that is there but not ready ("Developer Mode is off…") has
    /// its update shown, and nothing runs.
    func test_a_blocked_or_never_delivered_app_is_not_actionable() {
        let blocked = F.plan(F.app("example", blocked: "Developer Mode is off on Example iPhone"))
        XCTAssertEqual(blocked.blockedReason, "Developer Mode is off on Example iPhone")
        XCTAssertFalse(blocked.install, "premise: nothing installs on a blocked device")
        XCTAssertTrue(blocked.hasUpdate, "a blocked app still has an update to show")
        XCTAssertFalse(blocked.isActionable)
        XCTAssertEqual(blocked.blockedTargets.map(\.udid), [F.phone])

        let never = F.plan(F.app("example", to: "2.0", install: false,
                                 installSkipped: CLIContract.Update.notInstalledYet))
        XCTAssertEqual(never.targets, [])
        XCTAssertFalse(never.hasUpdate, "an app never delivered is left to Build & Install")
        XCTAssertFalse(never.isActionable)
    }

    func test_a_readiness_note_never_blocks() {
        let plan = F.plan(F.app("example", readinessNote: "Developer Mode was off on Example iPhone when Graft last checked"))

        XCTAssertTrue(plan.isActionable)
    }

    /// Which devices an update is due on, where a device page's row then
    /// never reads Up to date: a new build is due on every device the app
    /// is on, waiting or not; an install alone, only where it installs,
    /// waits or is blocked; nothing, on a device the app isn't on or with
    /// no update.
    func test_an_update_is_due_on_the_devices_it_reaches() {
        let build = F.plan(F.app("example", to: "2.0", targets: [F.target("Example iPhone"), waitingPad()]))
        XCTAssertTrue(build.hasUpdate(on: F.phone))
        XCTAssertTrue(build.hasUpdate(on: F.pad), "a waiting device gets the new build once it's back")
        XCTAssertFalse(build.hasUpdate(on: F.spare), "not on a device the app isn't on")

        let install = F.plan(F.app("example", targets: [F.target("Example iPhone", install: false), waitingPad()]))
        XCTAssertTrue(install.hasUpdate, "premise: the iPad's install is due")
        XCTAssertFalse(install.hasUpdate(on: F.phone), "the iPhone has the latest build")
        XCTAssertTrue(install.hasUpdate(on: F.pad))

        let blocked = F.plan(F.app("example", blocked: "Developer Mode is off on Example iPhone"))
        XCTAssertTrue(blocked.hasUpdate(on: F.phone), "blocked, still due")

        let none = F.plan(F.app("example", install: false))
        XCTAssertFalse(none.hasUpdate, "premise: nothing to update")
        XCTAssertFalse(none.hasUpdate(on: F.phone))
    }

    // MARK: One indicator per row

    func test_the_badge_replaces_the_stale_dot_and_never_has_no_mark() {
        let stale = F.plan(F.app("example"))
        let never = F.plan(F.app("example", to: "2.0", install: false,
                                 installSkipped: CLIContract.Update.notInstalledYet))
        let nothing = F.plan(F.app("example", install: false, nothingToDo: true))

        XCTAssertEqual(AppUpdateText.indicator(plan: stale, delivery: delivery(.stale)), .update)
        XCTAssertNil(AppUpdateText.indicator(plan: never, delivery: delivery(.never)),
                     "not sent to a device yet is no warning (2.3.2)")
        XCTAssertNil(AppUpdateText.indicator(plan: nil, delivery: delivery(.never)))
        XCTAssertNil(AppUpdateText.indicator(plan: nothing, delivery: delivery(.current)))
        XCTAssertEqual(AppUpdateText.indicator(plan: nil, delivery: delivery(.stale)), .outOfDate,
                       "no plan read: Out of date")
    }

    /// One mark per app, raised only when Update can do something now (spec
    /// §11.3, devices that are gone): work that waits for a device that
    /// isn't connected, or for one that isn't ready, raises nothing, and
    /// doesn't leave the stale dot behind either.
    func test_the_mark_is_raised_only_for_work_update_can_do_now() {
        let waitingOnly = F.plan(F.app("example", targets: [
            F.target("Example iPhone", install: false),
            F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
        ]))
        let blockedOnly = F.plan(F.app("example", to: "2.0", blocked: "Developer Mode is off on Example iPhone"))
        let both = F.plan(F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
        ]))

        XCTAssertNil(AppUpdateText.indicator(plan: waitingOnly, delivery: delivery(.stale)))
        XCTAssertNil(AppUpdateText.indicator(plan: blockedOnly, delivery: delivery(.stale)))
        XCTAssertEqual(AppUpdateText.indicator(plan: both, delivery: delivery(.stale)), .update)
    }

    /// The device part reads "for ...", whether the build is delivered
    /// through LiveContainer or installed by a sideload, so it isn't taken for
    /// a third thing that's available.
    func test_the_headline_says_who_it_is_for_for_either_delivery() {
        for delivery in ["livecontainer", "sideload"] {
            let plan = F.plan(F.app("example", to: "2.0", targets: [F.target("Example iPhone", delivery: delivery)]))
            XCTAssertEqual(AppUpdateText.indicatorHelp(plan),
                           "Update available: App Store 2.0 · for Example iPhone", delivery)
            XCTAssertEqual(AppUpdateText.installsOn(plan), "for Example iPhone", delivery)
        }
    }

    /// The mark's tooltip says what, and on which devices.
    func test_the_marks_tooltip_names_the_devices() {
        let newBuild = F.plan(F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
            F.target("Spare iPhone", udid: F.spare),
        ]))
        let installOnly = F.plan(F.app("example", targets: [
            F.target("Example iPhone", install: false), F.target("Example iPad", udid: F.pad),
        ]))

        XCTAssertEqual(AppUpdateText.indicatorHelp(newBuild),
                       "Update available: App Store 2.0 · for Example iPhone and Spare iPhone")
        XCTAssertEqual(AppUpdateText.indicatorHelp(installOnly),
                       "Update available: the latest build isn't on Example iPad yet")
        XCTAssertEqual(AppUpdateText.indicatorHelp(nil), AppUpdateText.badgeLabel)
    }

    /// The chip is a button: VoiceOver names it for what it does to which
    /// app, by the name the sidebar shows, and its tooltip keeps what the
    /// update is, then says what a click always does: show the update.
    func test_the_chip_is_named_for_its_app_and_its_tooltip_says_a_click_shows_the_update() {
        let plan = F.plan(F.app("example", to: "2.0"))
        XCTAssertEqual(AppUpdateText.chipLabel(app: "Example+"), "Update Example+…")
        XCTAssertEqual(AppUpdateText.chipAction, "Click to see the update.")
        XCTAssertEqual(AppUpdateText.chipHelp(plan),
                       "Update available: App Store 2.0 · for Example iPhone. Click to see the update.")
    }

    /// A click on the chip always shows the app's page, and opens the
    /// update only when Update… there would. So the tooltip promises only
    /// the page's update line, which shows the update in every state the
    /// chip shows: kept answers too (2.4 F1), and with a device waiting or
    /// blocked beside one that installs.
    @MainActor func test_the_pages_update_line_shows_the_update_in_every_state_the_chip_shows() {
        let keptStore = AppUpdatesStore.merged(
            F.plan(F.app("example", skipped: CLIContract.Update.lookupFailed, install: false,
                         storeLookupFailed: true)),
            over: F.plan(F.app("example", to: "2.0", storeLookupFailed: false)))
        let keptTweak = AppUpdatesStore.merged(
            F.plan(F.app("example", tweaks: [F.tweak("a.deb", to: nil, unchecked: true, lookupFailed: true)],
                         install: false, storeLookupFailed: false)),
            over: F.plan(F.app("example", tweaks: [F.tweak("a.deb", lookupFailed: false)], storeLookupFailed: false)))
        let states: [(String, UpdatePlanApp)] = [
            ("an App Store version", F.plan(F.app("example", to: "2.0"))),
            ("a tweak", F.plan(F.app("example", tweaks: [F.tweak("a.deb")]))),
            ("an install only", F.plan(F.app("example", install: true))),
            ("a device waiting beside one that installs", F.plan(F.app("example", to: "2.0", targets: [
                F.target(), F.target("iPad mini", udid: F.pad, waiting: F.notConnected("iPad mini")),
            ]))),
            ("a device blocked beside one that installs", F.plan(F.app("example", to: "2.0", targets: [
                F.target(), F.target("iPad mini", udid: F.pad, blocked: "Developer Mode is off on iPad mini"),
            ]))),
            ("an App Store version kept while it couldn't be asked", keptStore),
            ("a tweak kept while canister.me couldn't be asked", keptTweak),
        ]
        for (state, plan) in states {
            XCTAssertTrue(plan.showsUpdateChip, "premise: \(state) shows the chip")
            let headline = AppUpdateText.paneLine(plan, title: "Example+")?.headline
            XCTAssertTrue(headline?.hasPrefix("Update available: ") == true,
                          "\(state): the page's update line shows it: \(String(describing: headline))")
            XCTAssertTrue(AppUpdateText.chipHelp(plan).hasSuffix(". Click to see the update."), state)
        }
    }

    // MARK: The pane's line

    func test_an_app_store_version_and_a_tweak_is_update_and_install() {
        let line = AppUpdateText.paneLine(F.plan(F.app("example", to: "2026.47.0",
                                                       tweaks: [F.tweak("a-tweak.deb", name: "A Tweak")])))

        XCTAssertEqual(line, .init(headline: "Update available: App Store 2026.47.0 · 1 tweak · for Example iPhone",
                                   notes: [], action: .button("Update…")))
    }

    func test_only_tweaks_is_update_tweaks_and_install() {
        let line = AppUpdateText.paneLine(F.plan(F.app("example", tweaks: [F.tweak("a.deb"), F.tweak("b.deb")])))

        XCTAssertEqual(line?.headline, "Update available: 2 tweaks · for Example iPhone")
        XCTAssertEqual(line?.action, .button("Update…"))
    }

    func test_only_the_install_is_install_update() {
        let line = AppUpdateText.paneLine(F.plan(F.app("example")))

        XCTAssertEqual(line?.headline, "Update available: the latest build isn't on Example iPhone yet")
        XCTAssertEqual(line?.action, .button("Update…"))
    }

    func test_on_intel_a_newer_version_shows_with_no_button_for_it() {
        let line = AppUpdateText.paneLine(F.plan(F.app("example", to: "2026.47.0",
                                                       skipped: CLIContract.Update.needsAppleSilicon,
                                                       install: false, nothingToDo: true)))

        XCTAssertEqual(line, .init(headline: nil, notes: [AppUpdateText.intelNote(version: "2026.47.0")], action: nil))
    }

    /// B8: "App Store has 5.2, needs Apple silicon", under a blue arrow, for
    /// good: it never says what this Mac can do instead.
    func test_on_intel_the_note_says_what_this_mac_can_do_instead() {
        XCTAssertEqual(AppUpdateText.intelNote(version: "5.2"),
                       "The App Store has 5.2. This Mac can't download it: drop a newer decrypted IPA on the IPA section.")
    }

    /// The re-verify's nit: the Intel download on an Apple silicon Mac gets
    /// the same skip ("needs Apple silicon"), and "This Mac can't" isn't so
    /// there: Graft.zip can, where it opens.
    func test_the_intel_download_on_apple_silicon_says_which_download_can() {
        let sonoma = MacSupport(appleSiliconMac: true, build: .flavor(.x86_64), macOSMajorVersion: 14)
        let ventura = MacSupport(appleSiliconMac: true, build: .flavor(.x86_64), macOSMajorVersion: 13)
        let intel = MacSupport(appleSiliconMac: false, build: .flavor(.x86_64), macOSMajorVersion: 14)

        XCTAssertEqual(AppUpdateText.intelNote(version: "5.2", mac: sonoma),
                       "The App Store has 5.2. Graft's Intel download can't get it: use Graft.zip, or drop a "
                       + "newer decrypted IPA on the IPA section.")
        XCTAssertEqual(AppUpdateText.intelNote(version: "5.2", mac: ventura),
                       "The App Store has 5.2. Graft's Intel download can't get it: drop a newer decrypted IPA "
                       + "on the IPA section.")
        XCTAssertEqual(AppUpdateText.intelNote(version: "5.2", mac: intel), AppUpdateText.intelNote(version: "5.2"))
        let line = AppUpdateText.paneLine(F.plan(F.app("example", to: "5.2", skipped: CLIContract.Update.needsAppleSilicon,
                                                       install: false, nothingToDo: true)), mac: sonoma)
        XCTAssertEqual(line?.notes, [AppUpdateText.intelNote(version: "5.2", mac: sonoma)])
    }

    /// A line of notes alone is information, not an update: no arrow.
    func test_only_a_line_with_an_update_has_the_mark() throws {
        let intel = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app(
            "example", to: "5.2", skipped: CLIContract.Update.needsAppleSilicon, install: false,
            nothingToDo: true))))
        let update = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0"))))

        XCTAssertFalse(AppUpdateLine.showsMark(intel))
        XCTAssertTrue(AppUpdateLine.showsMark(update))
    }

    /// B5: before the App Store is set up the plan doesn't get, and the line
    /// says where to set it up, with Open App Store settings.
    func test_before_the_app_store_is_set_up_the_line_says_where() throws {
        for (reason, words) in [(CLIContract.Update.decryptionNotSetUp, AppStoreStore.setUpFirst),
                                (CLIContract.Update.notSignedIn, AppStoreStore.signedOutReason)] {
            let line = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app(
                "example", to: "2.0", skipped: reason, install: false, nothingToDo: true))), reason)

            XCTAssertEqual(line.notes, ["The App Store has 2.0. " + words], reason)
            XCTAssertTrue(line.opensSettings, reason)
            XCTAssertNil(line.action)
        }
        let held = try XCTUnwrap(AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0"))))
        XCTAssertFalse(held.opensSettings)
    }

    /// A device block in a plan is advisory (review S3): Update stays
    /// offered, the reason is a note, and the confirmation's full plan
    /// decides.
    func test_a_device_block_is_a_note_and_update_stays_offered() {
        let line = AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0",
                                                       blocked: "Developer Mode is off on Example iPhone")))

        XCTAssertEqual(line?.action, .button("Update…"))
        XCTAssertEqual(line?.notes, ["Developer Mode is off on Example iPhone"])
        XCTAssertEqual(line?.waiting, [])
    }

    // MARK: The pane's line, on every device (spec §11.3)

    private var waitingPadTarget: [String: Any] {
        F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad"))
    }

    /// The line names the devices a new build installs on, and each device
    /// it waits for, with the CLI's sentence and its Stop updating.
    func test_the_line_names_the_devices_that_install_and_the_ones_that_wait() {
        let line = AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), waitingPadTarget, F.target("Spare iPhone", udid: F.spare),
        ])), title: "Example+")

        XCTAssertEqual(line, .init(
            headline: "Update available: App Store 2.0 · for Example iPhone and Spare iPhone", notes: [],
            action: .button("Update…"),
            waiting: [.init(udid: F.pad, deviceName: "Example iPad",
                            sentence: "Example iPad isn't connected. Connect it to install this update.",
                            stopTitle: "Stop updating Example+ on Example iPad")]
        ))
    }

    /// Only installs due: the headline names the devices ("Update:
    /// iPad mini" in the spec's words), and the iPhone that's current isn't
    /// mentioned.
    func test_only_installs_due_names_the_devices_that_need_one() {
        let line = AppUpdateText.paneLine(F.plan(F.app("example", targets: [
            F.target("Example iPhone", install: false), F.target("Example iPad", udid: F.pad),
        ])))

        XCTAssertEqual(line?.headline, "Update available: the latest build isn't on Example iPad yet")
        XCTAssertEqual(line?.headline?.components(separatedBy: "Example iPad").count, 2, "named once")
        XCTAssertEqual(line?.action, .button("Update…"))
    }

    /// Only a device that isn't connected needs it: the line says so, with
    /// Stop updating, and has no button (nothing could run).
    func test_work_waiting_for_a_device_has_its_sentence_and_no_button() {
        let line = AppUpdateText.paneLine(F.plan(F.app("example", targets: [
            F.target("Example iPhone", install: false), waitingPadTarget,
        ])))

        XCTAssertEqual(line?.headline, "Update available: the latest build isn't on Example iPad yet")
        XCTAssertEqual(line?.waiting.map(\.udid), [F.pad])
        XCTAssertEqual(line?.waiting.first?.stopTitle, "Stop updating example on Example iPad", "the app's name without a title")
        XCTAssertNil(line?.action)
    }

    func test_each_devices_readiness_note_is_shown() {
        let note = "Developer Mode was off on Example iPad when Graft last checked"
        let line = AppUpdateText.paneLine(F.plan(F.app("example", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad, readinessNote: note),
        ])))

        XCTAssertEqual(line?.notes, [note])
    }

    func test_stop_updating_says_which_app_and_device() {
        XCTAssertEqual(AppUpdateText.stopUpdatingTitle(app: "Example+", device: "Example iPad"),
                       "Stop updating Example+ on Example iPad")
        XCTAssertEqual(AppUpdateText.stopUpdatingTitle(app: "Example+", device: nil),
                       "Stop updating Example+ on this device")
    }

    func test_a_refused_version_is_said_and_the_tweaks_still_offered() {
        let reason = "\(CLIContract.Update.refusedPrefix)2.0; get it in the App Store"
        let line = AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0", skipped: reason,
                                                       tweaks: [F.tweak("a.deb")])))

        XCTAssertEqual(line?.notes, [reason])
        XCTAssertEqual(line?.action, .button("Update…"))
    }

    /// A deliberate reinstall of an older build, or an install the device
    /// lost (spec §11.1): no badge, and its own line with a Build & Install
    /// named for its device, pressed on purpose (D§5.3 retires "Install
    /// Update"). The name keeps it apart from the page's own Build & Install,
    /// even with one device offered.
    func test_an_offered_install_has_its_own_line_and_no_badge() {
        let plan = F.plan(F.app("example", install: false, installSkipped: "Re-installed an older build",
                                manualInstall: true))

        XCTAssertEqual(AppUpdateText.paneLine(plan),
                       .init(headline: "Re-installed an older build", notes: [], action: nil,
                             offered: [.init(udid: F.phone, deviceName: "Example iPhone",
                                             title: "Build & Install on Example iPhone",
                                             help: AppUpdateText.offeredHelp(device: "Example iPhone"))]))
        XCTAssertNil(AppUpdateText.indicator(plan: plan, delivery: delivery(.current)), "no daily badge")
        XCTAssertEqual(AppUpdateText.paneLine(F.plan(F.app(
            "example", install: false, installSkipped: "the last install couldn't be found on the device",
            manualInstall: true)))?.headline, "The last install couldn't be found on the device")
    }

    /// With several devices, the offered install says which one it's about,
    /// and its button installs there: on that device, not the bar's.
    func test_an_offered_install_on_one_of_several_devices_names_it_and_installs_there() {
        let plan = F.plan(F.app("example", targets: [
            F.target("Example iPhone", install: false),
            F.target("Example iPad", udid: F.pad, install: false, installSkipped: "Re-installed an older build",
                     manualInstall: true),
        ]))

        let line = AppUpdateText.paneLine(plan)
        XCTAssertEqual(line?.headline, "Re-installed an older build (Example iPad)")
        XCTAssertNil(line?.action, "not Update's button")
        XCTAssertEqual(line?.offered.map(\.udid), [F.pad])
        XCTAssertEqual(line?.offered.map(\.title), ["Build & Install on Example iPad"],
                       "one device offered: still named, apart from the page's Build & Install")
    }

    /// Offered on several devices: one button each, named for its device,
    /// and each reason said once with the devices it's about.
    func test_offered_installs_on_several_devices_have_a_button_each() {
        let older = "Re-installed an older build"
        let lost = "the last install couldn't be found on the device"
        let plan = F.plan(F.app("example", targets: [
            F.target("Example iPhone", install: false, installSkipped: older, manualInstall: true),
            F.target("Example iPad", udid: F.pad, install: false, installSkipped: lost, manualInstall: true),
            F.target("Spare iPhone", udid: F.spare, install: false, installSkipped: older, manualInstall: true),
        ]))

        let line = AppUpdateText.paneLine(plan)
        XCTAssertEqual(line?.headline, "Re-installed an older build (Example iPhone and Spare iPhone)")
        XCTAssertEqual(line?.notes, ["The last install couldn't be found on the device (Example iPad)"])
        XCTAssertEqual(line?.offered.map(\.udid), [F.phone, F.pad, F.spare])
        XCTAssertEqual(line?.offered.map(\.title), ["Build & Install on Example iPhone", "Build & Install on Example iPad",
                                                    "Build & Install on Spare iPhone"])
        XCTAssertEqual(AppUpdateText.offeredName(device: nil), "Build & Install on the device")
        XCTAssertEqual(line?.offered.map(\.help), ["Example iPhone", "Example iPad", "Spare iPhone"]
            .map { AppUpdateText.offeredHelp(device: $0) })
    }

    /// The offered install's tooltip says what it is: a Build & Install to
    /// that one device, which it chooses for that build (spec §11.1), not
    /// Update's "each device it's on".
    func test_an_offered_installs_help_names_its_device_and_the_pick() {
        let help = AppUpdateText.offeredHelp(device: "Example iPad")
        XCTAssertEqual(help, "Build & Install on Example iPad: Graft chooses Example iPad for that build. "
                           + "Update doesn't install it on its own.")
        XCTAssertFalse(help.contains("each device"), help)
        XCTAssertEqual(AppUpdateText.offeredHelp(device: nil),
                       "Build & Install on the device: Graft chooses it for that build. "
                           + "Update doesn't install it on its own.")
    }

    /// A quick plan's remembered "Developer Mode off" is information: shown,
    /// and Update stays offered.
    func test_a_readiness_note_is_shown_and_never_blocks() {
        let note = "Developer Mode was off on Example iPad when Graft last checked"
        let plan = F.plan(F.app("example", to: "2.0", readinessNote: note))

        XCTAssertEqual(AppUpdateText.paneLine(plan),
                       .init(headline: "Update available: App Store 2.0 · for Example iPhone", notes: [note],
                             action: .button("Update…")))
        XCTAssertEqual(AppUpdateText.confirmRows(F.record([F.app("example", to: "2.0", readinessNote: note)]),
                                                 names: [:]).first?.readinessNote, note)
    }

    /// A held app (review S10): its newer version is on the App Store row,
    /// not a note here; its tweaks and install are still offered.
    func test_a_held_app_offers_its_tweaks_without_a_note_for_the_hold() {
        let line = AppUpdateText.paneLine(F.plan(F.app("example", to: "2.0", skipped: "held at 1.0",
                                                       tweaks: [F.tweak("a.deb")])))

        XCTAssertEqual(line, .init(headline: "Update available: 1 tweak · for Example iPhone", notes: [],
                                   action: .button("Update…")))
    }

    /// An `unknown` delivery (review S10) earns no mark of its own; an
    /// update still does.
    func test_an_unknown_delivery_has_no_mark_unless_there_is_an_update() {
        XCTAssertNil(AppUpdateText.indicator(plan: nil, delivery: delivery(.unknown)))
        XCTAssertEqual(AppUpdateText.indicator(plan: F.plan(F.app("example", to: "2.0")), delivery: delivery(.unknown)),
                       .update)
    }

    /// Update's tooltip says where it installs, and that the bar's pick for
    /// the next Build & Install doesn't apply (review S6).
    func test_the_update_buttons_help_says_the_bars_pick_does_not_apply() {
        XCTAssertEqual(AppUpdateText.buttonHelp(F.plan(F.app("example", device: "Example iPad"))),
                       "Installs on Example iPad via LiveContainer: each device that has the app and needs the update. "
                           + "The device chosen for the next Build & Install doesn't apply to Update.")
        XCTAssertEqual(AppUpdateText.buttonHelp(F.plan(F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Spare iPhone", udid: F.spare, delivery: "sideload"),
        ]))), "Installs on Example iPhone and Spare iPhone: each device that has the app and needs the update. "
            + "The device chosen for the next Build & Install doesn't apply to Update.")
    }

    func test_nothing_to_do_and_never_delivered_show_no_line() {
        XCTAssertNil(AppUpdateText.paneLine(F.plan(F.app("example", install: false, nothingToDo: true))))
        XCTAssertNil(AppUpdateText.paneLine(F.plan(F.app("example", install: false,
                                                         installSkipped: CLIContract.Update.notInstalledYet))))
        XCTAssertNil(AppUpdateText.paneLine(nil))
    }

    // MARK: Update All

    /// Every app with an update counts, one a plan says is blocked too
    /// (review S3), in sidebar order.
    /// Update All counts the apps Update can do something for now, in
    /// sidebar order: not one whose work waits for a device that isn't
    /// connected, or isn't ready.
    func test_update_all_counts_the_apps_update_can_run_now() {
        let plans = [
            "example": F.plan(F.app("example")),
            "bravo": F.plan(F.app("bravo", to: "2.0", blocked: "Developer Mode is off on Example iPhone")),
            "charlie": F.plan(F.app("charlie", to: "2.0", waiting: F.notConnected("Example iPhone"))),
            "delta": F.plan(F.app("delta", tweaks: [F.tweak("a.deb")])),
            "foxtrot": F.plan(F.app("foxtrot", install: false, nothingToDo: true)),
        ]

        XCTAssertEqual(AppUpdateText.offered(plans, order: ["bravo", "charlie", "delta", "example", "foxtrot"]),
                       ["delta", "example"])
        XCTAssertEqual(AppUpdateText.updateAllTitle(count: 2), "Update all (2)")
    }

    // MARK: The confirmation

    func test_each_row_says_what_changes_where_it_installs_and_why_a_step_is_skipped() {
        let plan = F.record([
            F.app("example", displayName: "Example+", to: "2.0",
                  tweaks: [F.tweak("a-tweak.deb", name: "A Tweak", also: ["bravo"]),
                           F.tweak("c.deb", name: "C", to: nil, unchecked: true)],
                  device: "Example iPad"),
            F.app("delta", to: "3.0", skipped: "held at 1.0", device: "Spare iPhone", delivery: "sideload"),
            F.app("echo", blocked: "Developer Mode is off on Example iPhone"),
            F.app("foxtrot", install: false, nothingToDo: true),
        ])

        let rows = AppUpdateText.confirmRows(plan, names: ["bravo": "Bravo"])

        XCTAssertEqual(rows.map(\.app), ["example", "delta", "echo"], "nothing to do: no row")
        guard rows.count == 3 else { return }
        XCTAssertEqual(rows[0].title, "Example+")
        XCTAssertEqual(rows[0].changes, ["App Store 1.0 → 2.0", "A Tweak 1.0 → 1.1 from repo.example.com"])
        XCTAssertEqual(rows[0].trust, [], "a verified tweak asks nothing")
        XCTAssertEqual(rows[0].targets, [.init(udid: F.phone, line: "Example+ → Example iPad · import in LiveContainer",
                                               status: .installs)])
        XCTAssertEqual(rows[0].alsoUsed, ["also used by Bravo: it will need an install afterward"])
        XCTAssertEqual(rows[0].skipped, ["C: couldn't check"])
        XCTAssertEqual(rows[1].targets, [.init(udid: F.phone, line: "delta → Spare iPhone", status: .installs)],
                       "a sideload needs no import")
        XCTAssertEqual(rows[1].skipped, ["App Store 3.0: held at 1.0"])
        XCTAssertEqual(rows[2].targets, [.init(udid: F.phone, line: "echo → Example iPhone · import in LiveContainer",
                                               status: .blocked("Developer Mode is off on Example iPhone"))],
                       "a blocked app installs nowhere: its reason says why")
        XCTAssertNil(rows[2].blocked, "said on its device, not twice")
    }

    /// Half online (2.4 F1): the App Store's last answer, kept while it
    /// couldn't be asked, is the mark's, and the pane says on a line of its
    /// own that Update won't get it now.
    @MainActor func test_the_pane_says_a_kept_answer_waits_for_its_source() throws {
        let old = F.plan(F.app("example", to: "2.0", storeLookupFailed: false))
        let down = F.plan(F.app("example", skipped: CLIContract.Update.lookupFailed, install: false,
                                storeLookupFailed: true))
        let kept = AppUpdatesStore.merged(down, over: old)
        XCTAssertTrue(kept.carriedStore, "premise")

        let line = try XCTUnwrap(AppUpdateText.paneLine(kept))

        XCTAssertEqual(line.notes, ["App Store 1.0 → 2.0: couldn't reach the App Store; Update downloads it when the App Store responds"])
        XCTAssertEqual(AppUpdateText.paneLine(old)?.notes, [], "an answer of its own has no such line")
    }

    /// A version the Apple ID was refused is said as the CLI words it, once:
    /// not "App Store 1.2.0: Your Apple ID doesn't have 1.2.0; …" (review
    /// part 1, nits).
    // MARK: A tweak update whose source isn't verified (2.3.1 A1)

    private func unconfirmed(_ filename: String = "a.deb", reason: String = "source unknown: https://repo.example.com")
        -> [String: Any] {
        F.tweak(filename, name: "A Tweak", verified: false, reason: reason)
    }

    func test_an_unconfirmed_tweak_alone_is_shown_but_raises_no_mark() {
        // The CLI says nothing installs: the tweak isn't work until it's confirmed.
        let plan = F.plan(F.app("example", tweaks: [unconfirmed()], install: false))

        XCTAssertFalse(plan.isActionable, "not in Update All, and no sidebar mark")
        XCTAssertNil(AppUpdateText.indicator(plan: plan, delivery: delivery(.current)))
        XCTAssertTrue(plan.hasUpdate)
        let line = AppUpdateText.paneLine(plan)
        XCTAssertEqual(line?.headline, "Update available: 1 tweak to confirm")
        XCTAssertEqual(line?.action, .button("Update…"), "the confirmation is where it's confirmed")
        XCTAssertEqual(AppUpdateText.offered(["example": plan], order: ["example"]), [])
    }

    func test_an_unconfirmed_tweak_beside_a_verified_change_is_said_apart() {
        let plan = F.plan(F.app("example", to: "2.0", tweaks: [F.tweak("b.deb"), unconfirmed()]))

        XCTAssertTrue(plan.isActionable, "the App Store version and the verified tweak still run")
        XCTAssertEqual(AppUpdateText.paneLine(plan)?.headline,
                       "Update available: App Store 2.0 · 1 tweak · 1 tweak to confirm · for Example iPhone")
    }

    func test_the_confirmation_shows_where_an_unconfirmed_tweak_comes_from_and_why() {
        let rows = AppUpdateText.confirmRows(F.record([
            F.app("example", tweaks: [unconfirmed(), unconfirmed("c.deb", reason: "http://c.example.com doesn't use HTTPS")],
                  install: false),
        ]), names: [:])

        XCTAssertEqual(rows.map(\.app), ["example"], "listed, so it can be confirmed")
        XCTAssertEqual(rows.first?.changes, [], "not a change until it's confirmed")
        XCTAssertEqual(rows.first?.trust, [
            .init(filename: "a.deb", line: "A Tweak 1.0 → 1.1 from repo.example.com",
                  reason: "Not verified (source unknown: https://repo.example.com)",
                  toggleName: "Trust repo.example.com for A Tweak"),
            .init(filename: "c.deb", line: "A Tweak 1.0 → 1.1 from repo.example.com",
                  reason: "Not verified (http://c.example.com doesn't use HTTPS)",
                  toggleName: "Trust repo.example.com for A Tweak"),
        ])
    }

    /// A source that lists no checksum (2.3.2 S2): confirmed or trusted, the
    /// yes binds only the URL, so the tweak's line says so, once.
    func test_a_tweak_whose_source_lists_no_checksum_says_so_even_once_confirmed() {
        let trusted = F.tweak("a.deb", name: "A Tweak", verified: false,
                              reason: "repo.example.com lists no checksum for 1.1", confirmed: true,
                              checksum: false)
        let asking = F.tweak("b.deb", name: "B Tweak", verified: false,
                             reason: "repo.example.com lists no checksum for 1.1", checksum: false)
        let inferred = F.tweak("c.deb", name: "C Tweak", verified: false,
                               reason: "source not confirmed yet: https://repo.example.com", checksum: false)
        let checked = F.tweak("d.deb", name: "D Tweak")
        let rows = AppUpdateText.confirmRows(F.record([
            F.app("example", tweaks: [trusted, asking, inferred, checked]),
        ]), names: [:])

        XCTAssertEqual(rows.first?.changes, [
            "A Tweak 1.0 → 1.1 from repo.example.com (no checksum)",
            "D Tweak 1.0 → 1.1 from repo.example.com",
        ])
        XCTAssertEqual(rows.first?.trust.map(\.line), [
            "B Tweak 1.0 → 1.1 from repo.example.com",
            "C Tweak 1.0 → 1.1 from repo.example.com (no checksum)",
        ], "said once: B's reason names it already")
        XCTAssertEqual(rows.first?.trust.first?.reason, "Not verified (repo.example.com lists no checksum for 1.1)")
    }

    func test_a_source_with_no_address_is_named_as_the_cli_names_it() {
        let rows = AppUpdateText.confirmRows(F.record([
            F.app("example", tweaks: [F.tweak("a.deb", name: "A Tweak", source: "canister repository examplerepo")]),
        ]), names: [:])

        XCTAssertEqual(rows.first?.changes, ["A Tweak 1.0 → 1.1 from canister repository examplerepo"])
    }

    func test_a_refused_version_is_said_once_in_the_confirmation() {
        let refused = "\(CLIContract.Update.refusedPrefix)1.2.0; get it in the App Store"
        let rows = AppUpdateText.confirmRows(F.record([
            F.app("example", to: "1.2.0", skipped: refused, tweaks: [F.tweak("a.deb")]),
        ]), names: [:])

        XCTAssertEqual(rows.first?.skipped, [refused])
    }

    /// A row per app and device (spec §11.3): "Example+ → Example iPhone via
    /// LiveContainer", then "Example+ → Example iPad via LiveContainer":
    /// every line names its app, so none reads as a bare device. Each has
    /// its import note, its waiting sentence and Stop updating, or its
    /// block. A device that's current and has nothing coming isn't listed.
    func test_each_card_has_a_line_per_device_with_its_own_state() {
        let old = "00000000-0000000000000004"
        let plan = F.record([F.app("example", displayName: "Example+", to: "2.0", targets: [
            F.target("Example iPhone"),
            F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
            F.target("Spare iPhone", udid: F.spare, delivery: "sideload"),
            F.target("Old iPad", udid: old, blocked: "Developer Mode is off on Old iPad"),
        ])])

        let row = try? XCTUnwrap(AppUpdateText.confirmRows(plan, names: [:]).first)

        XCTAssertEqual(row?.targets, [
            .init(udid: F.phone, line: "Example+ → Example iPhone · import in LiveContainer",
                  status: .installs),
            .init(udid: F.pad, line: "Example+ → Example iPad · import in LiveContainer",
                  status: .waiting(F.notConnected("Example iPad"), stopTitle: "Stop updating Example+ on Example iPad")),
            .init(udid: F.spare, line: "Example+ → Spare iPhone", status: .installs),
            .init(udid: old, line: "Example+ → Old iPad · import in LiveContainer", status: .blocked("Developer Mode is off on Old iPad")),
        ])
        XCTAssertEqual(row?.targets.map(\.status.isTrouble), [false, false, false, true],
                       "a device that isn't connected only waits: dim, not warn-orange (2.3.2)")
        XCTAssertEqual(row?.changes, ["App Store 1.0 → 2.0"])

        let installOnly = F.record([F.app("example", displayName: "Example+", targets: [
            F.target("Example iPhone", install: false), F.target("Example iPad", udid: F.pad),
        ])])
        XCTAssertEqual(AppUpdateText.confirmRows(installOnly, names: [:]).first?.targets.map(\.line),
                       ["Example+ → Example iPad · import in LiveContainer"], "the current iPhone has nothing coming")
    }

    func test_the_toggle_and_the_button_say_who_and_how_many() {
        let plan = F.record([
            F.app("example", tweaks: [F.tweak("a.deb", also: ["bravo", "delta"])]),
            F.app("echo", tweaks: [F.tweak("b.deb", also: ["delta"])]),
        ])

        XCTAssertEqual(AppUpdateText.affected(plan), ["bravo", "delta"])
        XCTAssertEqual(AppUpdateText.alsoInstallTitle(["Bravo", "Delta"]), "Also install Bravo and Delta now")
        XCTAssertEqual(AppUpdateText.confirmButton(count: 1), "Update")
        XCTAssertEqual(AppUpdateText.confirmButton(count: 3), "Update 3 apps")
    }

    // MARK: The progress sheet

    func test_the_phases_and_the_stop_wording() {
        XCTAssertEqual(AppUpdateText.phaseText(.getting("2026.47.0")), "Downloading 2026.47.0")
        XCTAssertEqual(AppUpdateText.phaseText(.installing), "Installing")
        XCTAssertEqual(AppUpdateText.phaseText(.notStarted), "Not started")
        XCTAssertEqual(AppUpdateText.phaseText(.blocked("Example iPad isn't connected")),
                       "Can't install: Example iPad isn't connected", "not Failed")
        XCTAssertEqual(AppUpdateText.stoppingText(UpdateStoppingRecord(app: "example", step: "install")),
                       "Finishing the install, then stopping…")
        XCTAssertEqual(AppUpdateText.stoppingText(UpdateStoppingRecord(app: "example", step: "lc-push")),
                       "Finishing the install, then stopping…")
        XCTAssertEqual(AppUpdateText.stoppingText(UpdateStoppingRecord(app: nil, step: "tweaks")),
                       "Finishing the tweak update, then stopping…")
        XCTAssertEqual(AppUpdateText.stoppingText(nil), "Stopping…")
    }

    /// Spec 4.5: what the quit says while it waits for a deferred step.
    func test_the_quit_says_which_install_it_waits_for() {
        XCTAssertEqual(AppUpdateText.quittingText(UpdateStoppingRecord(app: "example", step: "lc-push"),
                                                  deviceName: "Example iPad"),
                       "Finishing the install on Example iPad, then quitting…")
        XCTAssertEqual(AppUpdateText.quittingText(UpdateStoppingRecord(app: "example", step: "install"),
                                                  deviceName: nil),
                       "Finishing the install, then quitting…")
        XCTAssertEqual(AppUpdateText.quittingText(UpdateStoppingRecord(app: nil, step: "tweaks"),
                                                  deviceName: nil),
                       "Finishing the tweak update, then quitting…")
    }

    func test_each_result_says_what_is_left_or_where_to_import() {
        let ok = UpdateAppEndRecord(app: "example", ok: true, stopped: false, done: ["build"], left: [], error: nil)
        let failed = UpdateAppEndRecord(app: "example", ok: false, stopped: false, done: ["get"], left: ["build"],
                                        error: "2.0 is downloaded; the build failed: cyan exited with code 1")
        let notStarted = UpdateAppEndRecord(app: "bravo", ok: false, stopped: false, done: [], left: ["get", "build"],
                                            error: CLIContract.Update.notStarted)

        XCTAssertEqual(AppUpdateText.resultLine(ok, deviceName: "Example iPhone", liveContainer: true),
                       "Open LiveContainer on Example iPhone to import it")
        XCTAssertEqual(AppUpdateText.resultLine(ok, deviceName: nil, liveContainer: false), "Installed")
        XCTAssertEqual(AppUpdateText.resultLine(failed, deviceName: nil, liveContainer: false),
                       "2.0 is downloaded; the build failed: cyan exited with code 1. Remaining: the build and install.")
        let blocked = UpdateAppEndRecord(app: "bravo", ok: false, stopped: false, done: [], left: ["build"],
                                         error: "Example iPad isn't connected")
        XCTAssertEqual(AppUpdateText.resultLine(blocked, deviceName: nil, liveContainer: false,
                                                blocked: "Example iPad isn't connected"),
                       "Can't install: Example iPad isn't connected")
        XCTAssertEqual(AppUpdateText.resultLine(notStarted, deviceName: nil, liveContainer: false),
                       "Remaining: the App Store download and the build and install.")
        XCTAssertEqual(AppUpdateText.phase(for: notStarted), .notStarted)
        XCTAssertEqual(AppUpdateText.phase(for: failed), .failed)
        XCTAssertEqual(AppUpdateText.phase(for: ok), .done)
    }

    // MARK: The progress sheet, per device (spec §11.3)

    private func targetEnd(_ ok: Bool, error: String? = nil, left: [String] = []) -> UpdateAppEndRecord.Target {
        UpdateAppEndRecord.Target(udid: F.pad, deviceName: "Example iPad", ok: ok, error: error, left: left)
    }

    /// Each device says how its install went: where to import it, what
    /// failed, or what's left after a Stop.
    func test_each_device_says_how_its_install_went() {
        XCTAssertEqual(AppUpdateText.targetResultLine(targetEnd(true), deviceName: "Example iPad", liveContainer: true),
                       "Open LiveContainer on Example iPad to import it")
        XCTAssertEqual(AppUpdateText.targetResultLine(targetEnd(true), deviceName: "Example iPad", liveContainer: false),
                       "Installed")
        XCTAssertEqual(AppUpdateText.targetResultLine(targetEnd(false, error: "the install failed", left: ["install"]),
                                                      deviceName: "Example iPad", liveContainer: true),
                       "the install failed. Remaining: the install.", "as the CLI said it, as the app's line is")
        XCTAssertEqual(AppUpdateText.targetResultLine(targetEnd(false, left: ["install"]),
                                                      deviceName: "Example iPad", liveContainer: true),
                       "Remaining: the install.", "a Stop kept it from starting")
    }

    func test_a_devices_phase_from_its_result() {
        XCTAssertEqual(AppUpdateText.targetPhase(targetEnd(true)), .done)
        XCTAssertEqual(AppUpdateText.targetPhase(targetEnd(false, error: "the install failed")), .failed)
        XCTAssertEqual(AppUpdateText.targetPhase(targetEnd(false, left: ["install"])), .notStarted,
                       "the device a Stop kept the install from")
        // Its install began and Stop Now cancelled it (2.3.1 §3.3): the same
        // result, but it was reached.
        XCTAssertEqual(AppUpdateText.targetPhase(targetEnd(false, left: ["install"]), installBegan: true), .stopped,
                       "the device whose install Stop Now cancelled")
        XCTAssertEqual(AppUpdateText.targetPhase(targetEnd(false, error: "the install failed", left: ["install"]),
                                                 installBegan: true), .failed, "an install that failed says so")
        XCTAssertEqual(AppUpdateText.targetPhase(targetEnd(true), installBegan: true), .done)
        XCTAssertEqual(AppUpdateText.phaseText(.skipped(F.notConnected("Example iPad"))), F.notConnected("Example iPad"))
    }

    /// With each device saying its own, the app's line says only what's the
    /// app's: a get or a build that failed, not an install a device says.
    func test_the_apps_line_says_only_what_no_device_says() {
        let installFailed = UpdateAppEndRecord(app: "example", ok: false, stopped: false, done: ["get", "build"],
                                               left: ["install"], error: "the install failed",
                                               targets: [targetEnd(false, error: "the install failed", left: ["install"])])
        let buildFailed = UpdateAppEndRecord(app: "example", ok: false, stopped: false, done: ["get"],
                                             left: ["build", "install"], error: "cyan exited with code 1",
                                             targets: [targetEnd(false, left: ["install"])])
        let ok = UpdateAppEndRecord(app: "example", ok: true, stopped: false, done: ["build"], left: [], error: nil,
                                    targets: [targetEnd(true)])

        XCTAssertNil(AppUpdateText.appResultLine(installFailed))
        XCTAssertEqual(AppUpdateText.appResultLine(buildFailed), "cyan exited with code 1. Remaining: the build and install.")
        XCTAssertNil(AppUpdateText.appResultLine(ok))
        XCTAssertEqual(AppUpdateText.tryAgainName(app: "Example+", device: "Example iPad"),
                       "Try again: Example+ on Example iPad")
    }

    // MARK: The progress sheet's log

    /// The shared tweak step has no app, so it's named once, in plain words:
    /// "→ Updating tweaks: 1 tweak" (hands-on of 2.3; 2.4).
    func test_the_shared_tweak_steps_line_names_the_step_once() {
        let start = UpdateStepRecord(app: nil, step: CLIContract.Update.stepTweaks,
                                     status: CLIContract.Update.statusStart, detail: "1 tweak")
        let skipped = UpdateStepRecord(app: nil, step: CLIContract.Update.stepTweaks,
                                       status: CLIContract.Update.statusSkipped, detail: "no tweak updates")

        XCTAssertEqual(AppUpdateText.logLines(start).map(\.text), ["→ Updating tweaks: 1 tweak"])
        XCTAssertEqual(AppUpdateText.logLines(skipped).map(\.text), ["  Tweak updates skipped: no tweak updates"])
    }

    /// An app's own step names the app as the sidebar does, and the step in
    /// plain words, with an install's device (2.4): not config.yaml's key and
    /// the CLI's raw step name.
    func test_an_apps_own_step_names_the_app() {
        let get = UpdateStepRecord(app: "example", step: CLIContract.Update.stepGet,
                                   status: CLIContract.Update.statusStart, detail: "2.0")
        let build = UpdateStepRecord(app: "example", step: CLIContract.Update.stepBuild,
                                     status: CLIContract.Update.statusStart, detail: "Example iPhone")
        let installing = UpdateStepRecord(app: "example", step: CLIContract.Update.stepInstall,
                                          status: CLIContract.Update.statusStart, detail: nil,
                                          udid: F.pad, deviceName: "Example iPad")
        let install = UpdateStepRecord(app: "example", step: CLIContract.Update.stepInstall,
                                       status: CLIContract.Update.statusSkipped, detail: "up to date",
                                       udid: F.pad, deviceName: "Example iPad")

        XCTAssertEqual(AppUpdateText.logLines(get, title: "Example+").map(\.text),
                       ["→ Example+: Downloading 2.0 from the App Store"])
        XCTAssertEqual(AppUpdateText.logLines(build, title: "Example+").map(\.text),
                       ["→ Example+: Building for Example iPhone"])
        XCTAssertEqual(AppUpdateText.logLines(installing, title: "Example+").map(\.text),
                       ["→ Example+: Installing on Example iPad"])
        XCTAssertEqual(AppUpdateText.logLines(install, title: "Example+").map(\.text),
                       ["  Example+: Install on Example iPad skipped: up to date"])
        XCTAssertEqual(AppUpdateText.logLines(build).map(\.text), ["→ example: Building for Example iPhone"],
                       "with no name to show, config.yaml's key")
    }

    /// One line per step: it starts with an arrow and turns into a check where
    /// it ends, in place.
    @MainActor
    func test_a_steps_line_turns_from_an_arrow_to_a_check() async {
        let start = UpdateStepRecord(app: "example", step: CLIContract.Update.stepGet,
                                     status: CLIContract.Update.statusStart, detail: "4.2.0")
        let end = UpdateStepRecord(app: "example", step: CLIContract.Update.stepGet,
                                   status: CLIContract.Update.statusEnd, detail: "4.2.0")
        XCTAssertEqual(AppUpdateText.logLines(start, title: "Photos").map(\.text),
                       ["→ Photos: Downloading 4.2.0 from the App Store"])
        XCTAssertEqual(AppUpdateText.logLines(start, title: "Photos").first?.step,
                       AppUpdateText.logLines(end, title: "Photos").first?.step, "the same step")

        let log = UpdateLog()
        let other = UpdateStepRecord(app: "example", step: CLIContract.Update.stepBuild,
                                     status: CLIContract.Update.statusStart, detail: "Example iPhone")
        log.append(AppUpdateText.logLines(start, title: "Photos"))
        log.append(AppUpdateText.logLines(other, title: "Photos"))
        log.flush()
        XCTAssertEqual(log.lines.map(\.text), ["→ Photos: Downloading 4.2.0 from the App Store",
                                               "→ Photos: Building for Example iPhone"])
        log.markDownloaded(app: "example")
        log.append(AppUpdateText.logLines(end, title: "Photos"))
        log.flush()
        XCTAssertEqual(log.lines.map(\.text), ["✓ Photos: Downloading 4.2.0 from the App Store",
                                               "→ Photos: Building for Example iPhone"],
                       "one line per step, the first turned in place")
    }

    /// A step that ends with an error keeps it: the → line turns into a
    /// failure line with the error's words, never ✓. A download's own end
    /// names the version it staged, which is no error.
    @MainActor
    func test_a_failed_step_keeps_its_error_and_is_not_a_check() async {
        let log = UpdateLog()
        let getStart = UpdateStepRecord(app: "example", step: CLIContract.Update.stepGet,
                                        status: CLIContract.Update.statusStart, detail: "4.2.0")
        let getFailed = UpdateStepRecord(app: "example", step: CLIContract.Update.stepGet,
                                         status: CLIContract.Update.statusEnd,
                                         detail: "your Apple ID doesn't have this app")
        log.append(AppUpdateText.logLines(getStart, title: "Photos"))
        log.append(AppUpdateText.logLines(getFailed, title: "Photos"))
        log.flush()
        XCTAssertEqual(log.lines.map(\.text),
                       ["✗ Photos: Downloading 4.2.0 from the App Store: your Apple ID doesn't have this app"],
                       "one line, with the error")
        XCTAssertEqual(log.lines.map(\.kind), [.warn])

        let build = UpdateStepRecord(app: "example", step: CLIContract.Update.stepBuild,
                                     status: CLIContract.Update.statusStart, detail: "Example iPhone")
        let buildFailed = UpdateStepRecord(app: "example", step: CLIContract.Update.stepBuild,
                                           status: CLIContract.Update.statusEnd, detail: "cyan exited with code 1")
        log.append(AppUpdateText.logLines(build, title: "Photos"))
        log.append(AppUpdateText.logLines(buildFailed, title: "Photos"))
        log.flush()
        XCTAssertEqual(log.lines.last?.text, "✗ Photos: Building for Example iPhone: cyan exited with code 1")
        XCTAssertFalse(log.lines.contains { $0.text.hasPrefix("✓") })

        // An end with no → line before it still isn't ✓.
        XCTAssertEqual(AppUpdateText.logLines(buildFailed, title: "Photos").map(\.text),
                       ["✗ Photos: Build: cyan exited with code 1"])
    }

    /// A download succeeds when the CLI staged a file, whatever version its
    /// end names: "4.2.0" or "4.2.1" for a planned "4.2" is no failure.
    @MainActor
    func test_a_downloads_end_is_a_check_whatever_version_it_names() async {
        for staged in ["4.2.0", "4.2.1", "4.2"] {
            let log = UpdateLog()
            let start = UpdateStepRecord(app: "example", step: CLIContract.Update.stepGet,
                                         status: CLIContract.Update.statusStart, detail: "4.2")
            let end = UpdateStepRecord(app: "example", step: CLIContract.Update.stepGet,
                                       status: CLIContract.Update.statusEnd, detail: staged)
            log.append(AppUpdateText.logLines(start, title: "Photos"))
            log.markDownloaded(app: "example")
            log.append(AppUpdateText.logLines(end, title: "Photos"))
            log.flush()
            XCTAssertEqual(log.lines.map(\.text), ["✓ Photos: Downloading 4.2 from the App Store"], staged)
        }
        // Without the CLI's word that it staged a file, an end with an error
        // is a failure; and an end with no → line shows nothing.
        let log = UpdateLog()
        let end = UpdateStepRecord(app: "example", step: CLIContract.Update.stepGet,
                                   status: CLIContract.Update.statusEnd, detail: "4.2.1")
        log.append(AppUpdateText.logLines(end, title: "Photos"))
        log.flush()
        XCTAssertEqual(log.lines.map(\.text), [], "no failure signal, no ✗")
    }

    /// A device that isn't connected waits: its install's end, and a build's
    /// end with none connected, are neither ✓ nor ✗.
    @MainActor
    func test_a_waiting_device_is_not_a_failure_in_the_log() async {
        let sentence = "Example iPad isn't connected. Connect it to install this update."
        let log = UpdateLog()
        let start = UpdateStepRecord(app: "example", step: CLIContract.Update.stepInstall,
                                     status: CLIContract.Update.statusStart, detail: nil,
                                     udid: F.pad, deviceName: "Example iPad")
        var end = UpdateStepRecord(app: "example", step: CLIContract.Update.stepInstall,
                                   status: CLIContract.Update.statusEnd, detail: sentence,
                                   udid: F.pad, deviceName: "Example iPad")
        end.waiting = true
        log.append(AppUpdateText.logLines(start, title: "Photos"))
        log.append(AppUpdateText.logLines(end, title: "Photos"))
        let build = UpdateStepRecord(app: "example", step: CLIContract.Update.stepBuild,
                                     status: CLIContract.Update.statusStart, detail: "Example iPad")
        let none = UpdateStepRecord(app: "example", step: CLIContract.Update.stepBuild,
                                    status: CLIContract.Update.statusEnd, detail: CLIContract.Update.noneConnected)
        log.append(AppUpdateText.logLines(build, title: "Photos"))
        log.append(AppUpdateText.logLines(none, title: "Photos"))
        log.flush()
        XCTAssertEqual(log.lines.map(\.text), ["  Photos: \(sentence)",
                                               "  Photos: none of its devices is connected"])
        XCTAssertEqual(log.lines.map(\.kind), [.dim, .dim])
    }

    func test_the_statuses_read_plainly() {
        XCTAssertEqual(AppUpdateText.phaseText(.getting(nil)), "Downloading from the App Store")
        XCTAssertEqual(AppUpdateText.leftText([CLIContract.Update.stepInstall]), "Remaining: the install.")
        XCTAssertEqual(AppUpdateText.nothingLeft, "No updates remaining")
        XCTAssertEqual(AppUpdateText.updateAllTitle(count: 2), "Update all (2)")
        XCTAssertEqual(AppUpdatesStore.noResult, "graft exited without reporting the update result.")
        XCTAssertEqual(AppUpdatesStore.offlineNote, "Couldn't check online; showing the last known results.")
    }
}
