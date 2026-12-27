import Combine
import XCTest
@testable import Graft

/// `AppUpdatesStore` against a stand-in `graft` that answers the quick plan,
/// the full plan and a run from canned Plan A lines. No real CLI, phone or
/// preference: a throwaway defaults suite, a fixed clock, a hold over a
/// control that does nothing.
@MainActor
final class AppUpdatesStoreTests: XCTestCase {
    private typealias F = UpdatePlanFixture

    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    private let clock = Clock()
    private let hold = TerminationHold(control: InertControl())

    private func throwawayDefaults() throws -> UserDefaults {
        let defaults = throwawayDefaults("AppUpdatesStoreTests")
        return defaults
    }

    private func temporaryURL(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// A `graft` that prints `quick` for `--plan --quick`, `full` for
    /// `--plan`, `list` for `--list`, and `run` for anything else, after
    /// `runFirst`. With `failIf`, the quick plan exits 1 once that file
    /// exists.
    private func fakeCLI(
        quick: String = "", full: String = "", fullExit: Int = 0, run: String = "",
        runExit: Int = 0, runFirst: String = "", failIf: URL? = nil, list: String = ""
    ) throws -> ScriptCLI {
        let fail = failIf.map { "[ -e '\($0.path)' ] && exit 1" } ?? ":"
        return try ScriptCLI("""
        case "$*" in
        *--quick*)
        \(fail)
        cat <<'EOF'
        \(quick)
        EOF
        ;;
        *--plan*)
        cat <<'EOF'
        \(full)
        EOF
        exit \(fullExit)
        ;;
        *--list*)
        cat <<'EOF'
        \(list)
        EOF
        ;;
        *)
        \(runFirst.isEmpty ? ":" : runFirst)
        cat <<'EOF'
        \(run)
        EOF
        exit \(runExit)
        ;;
        esac
        """, test: self)
    }

    private func makeStore(_ cli: ScriptCLI, defaults: UserDefaults? = nil) throws -> (AppUpdatesStore, ConfigStore) {
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: hold)
        let clock = self.clock
        let store = AppUpdatesStore(
            runner: cli.runner, config: config, defaults: try defaults ?? throwawayDefaults(),
            now: { clock.now }, hold: hold
        )
        return (store, config)
    }

    // MARK: A check that reached nothing (T2-A1), and Check for updates now's answer (B10)

    /// A `graft` whose quick plan is `online` until `offline` exists, then
    /// `whenOffline`, the same apps with every lookup failed.
    private func switchingCLI(online: String, whenOffline: String, offline: URL) throws -> ScriptCLI {
        try ScriptCLI("""
        case "$*" in
        *--quick*)
        if [ -e '\(offline.path)' ]; then
        cat <<'EOF'
        \(whenOffline)
        EOF
        else
        cat <<'EOF'
        \(online)
        EOF
        fi
        ;;
        esac
        """, test: self)
    }

    private static let offlinePlan = F.planLine(
        [F.app("example", skipped: CLIContract.Update.lookupFailed, install: false, nothingToDo: true)],
        checksFailed: true)

    /// The two CLIs a plan can come from, for the offline tests (review Q2):
    /// 2.3.3's, which says neither `store.lookup_failed` nor
    /// `attached_tweaks`, and this one's, which says both for every app (2.4
    /// F1). Graft ships the second, so each offline test runs against both.
    private enum Shape: String, CaseIterable { case cli233, current }

    /// `app` as `shape`'s CLI writes it. This CLI says the App Store couldn't
    /// be asked where its step says "couldn't check the App Store", and
    /// canister.me for each unchecked tweak, as offline, and lists each tweak
    /// attached at its `from`.
    nonisolated private static func shaped(_ app: [String: Any], _ shape: Shape) -> [String: Any] {
        guard shape == .current else { return app }
        var app = app
        var store = app["store"] as? [String: Any] ?? [:]
        store["lookup_failed"] = (store["skipped_reason"] as? String) == CLIContract.Update.lookupFailed
        app["store"] = store
        let tweaks = (app["tweaks"] as? [[String: Any]] ?? []).map { tweak -> [String: Any] in
            var tweak = tweak
            tweak["lookup_failed"] = tweak["unchecked"] as? Bool ?? false
            tweak["stale_index"] = false
            tweak["lookup_error"] = NSNull()
            return tweak
        }
        app["tweaks"] = tweaks
        app["attached_tweaks"] = tweaks.map {
            F.attachment($0["filename"] as? String ?? "", version: $0["from"] as? String)
        }
        return app
    }

    /// Every lookup failed, from `shape`'s CLI.
    private static func unreachedPlan(_ shape: Shape) -> String {
        F.planLine([shaped(F.app("example", skipped: CLIContract.Update.lookupFailed, install: false, nothingToDo: true),
                           shape)], checksFailed: true)
    }

    func test_a_plan_says_when_its_checks_failed() throws {
        XCTAssertTrue(F.record([F.app("example")], quick: true).checksFailed == false, "absent is false")
        guard case let .updatePlan(record) = try BuildEvent.decode(line: Self.offlinePlan) else {
            return XCTFail("not an update-plan")
        }
        XCTAssertTrue(record.checksFailed)
    }

    /// A launch on a dead hotspot: every lookup fails and the plan still says
    /// nothing to do. That took the badges down and started the day's clock.
    func test_a_daily_check_that_reached_nothing_keeps_the_badges_and_tries_again() async throws {
        for shape in Shape.allCases {
            let offline = temporaryURL("offline")
            let cli = try switchingCLI(online: F.planLine([Self.shaped(F.app("example", to: "2.0"), shape)]),
                                       whenOffline: Self.unreachedPlan(shape), offline: offline)
            let (store, _) = try makeStore(cli)
            await store.checkIfDue()
            XCTAssertEqual(store.plans["example"]?.hasUpdate, true, "\(shape) premise: the update was found")

            FileManager.default.createFile(atPath: offline.path, contents: nil)
            clock.now += AppUpdatesStore.interval + 1
            await store.checkIfDue()
            XCTAssertEqual(cli.argv().count, 2, "\(shape) premise: the day's check ran")

            XCTAssertEqual(store.plans["example"]?.hasUpdate, true, "\(shape): an answer from nowhere took the badge down")
            XCTAssertEqual(AppUpdateText.indicator(plan: store.plans["example"], delivery: nil), .update,
                           "\(shape): and the chip")
            await store.checkIfDue()
            XCTAssertEqual(cli.argv().count, 3, "\(shape): a check that reached nothing counted as the day's")
        }
    }

    func test_a_check_of_one_app_that_reached_nothing_keeps_its_plan() async throws {
        for shape in Shape.allCases {
            let offline = temporaryURL("offline")
            let cli = try switchingCLI(online: F.planLine([Self.shaped(F.app("example", to: "2.0"), shape)]),
                                       whenOffline: Self.unreachedPlan(shape), offline: offline)
            let (store, _) = try makeStore(cli)
            await store.checkIfDue()
            FileManager.default.createFile(atPath: offline.path, contents: nil)

            await store.recheck(apps: ["example"])

            XCTAssertEqual(store.plans["example"]?.store.to, "2.0", "\(shape)")
            XCTAssertEqual(store.plans["example"]?.showsUpdateChip, true, "\(shape)")
        }
    }

    private func checkNowResult(_ quick: String, apps: [String]? = nil, exit: Int = 0) async throws
        -> (AppUpdatesStore, [String]) {
        let cli = try ScriptCLI("""
        cat <<'EOF'
        \(quick)
        EOF
        echo 'error: the plan broke' >&2
        exit \(exit)
        """, test: self)
        let defaults = try throwawayDefaults()
        defaults.set(false, forKey: AppUpdatesStore.Key.check)
        let (store, _) = try makeStore(cli, defaults: defaults)
        var said: [String] = []
        store.announce = { said.append($0) }
        await store.checkNow(apps: apps)
        return (store, said)
    }

    /// B10: pressed, and nothing to show for it, whatever it found.
    func test_check_now_says_everything_is_up_to_date_and_announces_it() async throws {
        let (store, said) = try await checkNowResult(F.planLine([F.app("example", install: false, nothingToDo: true)]))

        XCTAssertEqual(store.checkResult, .init(apps: nil, message: "Your apps are up to date.", failed: false))
        XCTAssertEqual(said, ["Your apps are up to date."])
    }

    func test_check_now_counts_the_apps_with_updates() async throws {
        let (store, said) = try await checkNowResult(F.planLine([
            F.app("example", to: "2.0"), F.app("bravo", to: "3.0"),
            F.app("delta", install: false, nothingToDo: true),
        ]))

        XCTAssertEqual(store.checkResult?.message, "2 apps have updates.")
        XCTAssertEqual(said, ["2 apps have updates."])
    }

    func test_check_now_for_one_app_names_it() async throws {
        let (store, _) = try await checkNowResult(
            F.planLine([F.app("example", displayName: "Example+", install: false, nothingToDo: true)]),
            apps: ["example"])

        XCTAssertEqual(store.checkResult, .init(apps: ["example"], message: "Example+ is up to date.", failed: false))
    }

    func test_check_now_that_reached_nothing_says_so_and_keeps_what_was_shown() async throws {
        let (store, said) = try await checkNowResult(Self.offlinePlan)

        XCTAssertEqual(store.checkResult?.message, AppUpdatesStore.unreachable)
        XCTAssertEqual(store.checkResult?.failed, true)
        XCTAssertEqual(said, [AppUpdatesStore.unreachable])
        XCTAssertEqual(store.plans["example"]?.hasUpdate, false, "what it knows locally, and nothing more")
    }

    /// The re-verify's nit: with no apps, "Your apps are up to date" said
    /// something about apps nobody has.
    func test_check_now_with_no_apps_says_there_are_none() async throws {
        let (store, _) = try await checkNowResult(F.planLine([]))

        XCTAssertEqual(store.checkResult?.message, AppUpdatesStore.noApps)
    }

    /// And the line stayed after the app was updated or built: anything that
    /// reads the plan again (`recheck`) makes it stale, switch on or off.
    func test_check_now_s_line_goes_once_something_reads_the_plan_again() async throws {
        let (store, _) = try await checkNowResult(F.planLine([F.app("example", to: "2.0")]))
        XCTAssertNotNil(store.checkResult, "premise")

        await store.recheck(apps: ["example"])

        XCTAssertNil(store.checkResult)
    }

    func test_one_app_s_line_stays_while_another_app_is_read_again() async throws {
        let (store, _) = try await checkNowResult(F.planLine([F.app("example", to: "2.0")]), apps: ["example"])

        await store.recheck(apps: ["bravo"])

        XCTAssertNotNil(store.checkResult)
    }

    // MARK: An offline plan's local facts (the failure-mode re-verify of T2-A1)

    /// Offline, a newer IPA staged by hand is an install Graft knows of with
    /// no network: the plan says `checks_failed` and `actionable`, and the
    /// whole plan was dropped, so no badge.
    func test_an_offline_check_still_shows_an_install_it_knows_of() async throws {
        for shape in Shape.allCases {
            let offline = F.planLine([Self.shaped(F.app("example", from: "2.0", skipped: CLIContract.Update.lookupFailed),
                                                  shape)], checksFailed: true)
            let cli = try fakeCLI(quick: offline)
            let (store, _) = try makeStore(cli)

            await store.checkIfDue()

            XCTAssertEqual(store.plans["example"]?.isActionable, true, "\(shape)")
            XCTAssertEqual(store.plans["example"]?.showsUpdateChip, true, "\(shape)")
        }
    }

    /// The App Store's 2.0, from the last online check, and then 2.0 staged by
    /// hand offline: what the old answer rested on changed, so the offline
    /// plan, right about the staged IPA, stands.
    func test_an_ipa_staged_since_the_online_answer_takes_the_offline_plan() async throws {
        for shape in Shape.allCases {
            let offline = temporaryURL("offline")
            let cli = try switchingCLI(
                online: F.planLine([Self.shaped(F.app("example", from: "1.0", to: "2.0"), shape)]),
                whenOffline: F.planLine([Self.shaped(F.app("example", from: "2.0",
                                                           skipped: CLIContract.Update.lookupFailed), shape)],
                                        checksFailed: true),
                offline: offline)
            let (store, _) = try makeStore(cli)
            await store.checkIfDue()
            touch(offline)

            await store.recheck(apps: nil)

            XCTAssertEqual(store.plans["example"]?.store.from, "2.0", "\(shape)")
            XCTAssertEqual(store.plans["example"]?.getsFromStore, false, "\(shape)")
            XCTAssertEqual(store.plans["example"]?.isActionable, true, "\(shape)")
            XCTAssertEqual(store.plans["example"]?.carriedStore, false, "\(shape)")
        }
    }

    /// After an update or a build offline, `finish`'s recheck reads the plan
    /// offline: what it did locally is done, so its badge goes. An App Store
    /// update it couldn't get offline still stands.
    func test_an_offline_recheck_after_an_update_clears_what_it_did_and_keeps_what_it_couldnt() async throws {
        for shape in Shape.allCases {
            let offline = temporaryURL("offline")
            let down = F.planLine([
                Self.shaped(F.app("example", skipped: CLIContract.Update.lookupFailed, install: false, nothingToDo: true),
                            shape),
                Self.shaped(F.app("bravo", skipped: CLIContract.Update.lookupFailed, install: false, nothingToDo: true),
                            shape),
            ], checksFailed: true)
            let up = F.planLine([Self.shaped(F.app("example"), shape), Self.shaped(F.app("bravo", to: "2.0"), shape)])
            let cli = try ScriptCLI("""
            case "$*" in
            *--quick*)
            if [ -e '\(offline.path)' ]; then
            cat <<'EOF'
            \(down)
            EOF
            else
            cat <<'EOF'
            \(up)
            EOF
            fi
            ;;
            *--plan*) ;;
            *)
            touch '\(offline.path)'
            cat <<'EOF'
            \(F.end(ok: true, updated: ["example"]))
            EOF
            ;;
            esac
            """, test: self)
            let (store, _) = try makeStore(cli)
            await store.checkIfDue()
            XCTAssertEqual(store.plans["example"]?.isActionable, true, "\(shape) premise: a local install to do")

            XCTAssertTrue(store.start(apps: ["example"], withAffected: false, plan: nil))
            await eventually { store.lastFinished != nil && cli.argv().filter { $0.contains("--quick") }.count == 2 }
            try await Task.sleep(for: .milliseconds(100))

            XCTAssertEqual(store.plans["example"]?.hasUpdate, false, "\(shape): installed, the badge goes")
            XCTAssertEqual(store.plans["bravo"]?.getsFromStore, true, "\(shape): the App Store's 2.0 is still to get")
            XCTAssertEqual(store.plans["bravo"]?.showsUpdateChip, true, "\(shape): with its chip")
            store.closeSheet()
        }
    }

    /// The confirmation's full plan, offline, said "No updates remaining"
    /// and cleared the badges. It shows what Graft knows, and says so.
    func test_the_confirmation_offline_shows_what_graft_knows() async throws {
        for shape in Shape.allCases {
            let cli = try fakeCLI(
                quick: F.planLine([Self.shaped(F.app("example", to: "2.0"), shape)]),
                full: F.planLine([Self.shaped(F.app("example", skipped: CLIContract.Update.lookupFailed, install: false,
                                                    nothingToDo: true), shape)], quick: false, checksFailed: true))
            let (store, _) = try makeStore(cli)
            await store.checkIfDue()

            store.openConfirmation(apps: ["example"])
            await eventually { store.confirmation?.plan != nil }

            let confirmation = try XCTUnwrap(store.confirmation)
            XCTAssertFalse(confirmation.isNothingLeft, "\(shape)")
            XCTAssertEqual(confirmation.plan?.apps.first?.getsFromStore, true, "\(shape)")
            XCTAssertEqual(confirmation.offlineNote, AppUpdatesStore.offlineNote, "\(shape)")
            XCTAssertNil(confirmation.sourceNote, "\(shape): offline has its own note")
            XCTAssertEqual(store.plans["example"]?.hasUpdate, true, "\(shape): the badge stays")
            XCTAssertEqual(store.plans["example"]?.showsUpdateChip, true, "\(shape): the chip too")
            store.cancelConfirmation()
        }
    }

    // MARK: The merge keeps the old plan only while every local fact is the same

    private static let pad = F.pad

    /// The plan from the last online check: the App Store's 2.0, a tweak's
    /// 1.1, on the iPhone (connected) and the iPad (not, so it waits).
    private static func online(_ shape: Shape, from: String = "1.0", tweak: String = "1.0") -> UpdatePlanApp {
        F.plan(shaped(F.app("example", from: from, to: "2.0",
                            tweaks: [F.tweak("a.deb", from: tweak, to: "1.1")],
                            targets: [F.target("Example iPhone"),
                                      F.target("Example iPad", udid: pad, waiting: F.notConnected("Example iPad"))]),
                      shape))
    }

    /// The same Mac offline: the App Store and canister couldn't be asked, so
    /// nothing has work, and readiness wasn't asked: no `install`, no
    /// `waiting`, though the iPad is still unplugged (`connected`).
    private static func offline(_ shape: Shape, from: String = "1.0", tweak: String = "1.0", kind: String = "current",
                                targets: [[String: Any]]? = nil) -> UpdatePlanApp {
        F.plan(shaped(F.app("example", from: from, skipped: CLIContract.Update.lookupFailed,
                            tweaks: [F.tweak("a.deb", from: tweak, to: nil, unchecked: true)],
                            nothingToDo: true,
                            targets: targets ?? [F.target("Example iPhone", install: false, kind: kind),
                                                 F.target("Example iPad", udid: pad, install: false, kind: kind,
                                                          connected: false)]),
                      shape))
    }

    /// The online answer stood, as `shape`'s merge keeps it: 2.3.3's keeps
    /// the old plan whole; this CLI's keeps its answers field by field, and
    /// the chip while a device it can go to is connected
    /// (`showsUpdateChip`).
    private func assertKeepsOnlineAnswer(_ merged: UpdatePlanApp, _ old: UpdatePlanApp, _ shape: Shape,
                                         _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let what = message.isEmpty ? "\(shape)" : "\(shape): \(message)"
        guard shape == .current else { return XCTAssertEqual(merged, old, what, file: file, line: line) }
        XCTAssertEqual(merged.store.to, old.store.to, what, file: file, line: line)
        XCTAssertEqual(merged.getsFromStore, old.getsFromStore, what, file: file, line: line)
        XCTAssertEqual(merged.tweakUpdates.map(\.to), old.tweakUpdates.map(\.to), what, file: file, line: line)
        XCTAssertEqual(merged.hasUpdate, old.hasUpdate, what, file: file, line: line)
        XCTAssertEqual(merged.showsUpdateChip, old.isActionable, what, file: file, line: line)
    }

    /// Nothing local changed: the old plan's network facts stand, its
    /// `install` and `waiting` included, though the offline plan's differ
    /// (they're worked out only for a target with work).
    func test_with_nothing_local_changed_the_online_answer_stands() {
        for shape in Shape.allCases {
            assertKeepsOnlineAnswer(AppUpdatesStore.merged(Self.offline(shape), over: Self.online(shape)),
                                    Self.online(shape), shape)
        }
    }

    /// The final check of the merge: Stop updating a device offline left it
    /// listed, as `dropTarget`'s recheck got the old plan back.
    func test_a_device_stopped_updating_offline_leaves_the_list() {
        for shape in Shape.allCases {
            let dropped = Self.offline(shape, targets: [F.target("Example iPhone", install: false)])

            XCTAssertEqual(AppUpdatesStore.merged(dropped, over: Self.online(shape)), dropped, "\(shape)")
        }
    }

    /// An offline Build & Install: what was stale on the device is current.
    func test_an_offline_build_and_install_shows_what_the_device_has_now() {
        for shape in Shape.allCases {
            let before = F.plan(Self.shaped(F.app("example", to: "2.0",
                                                  targets: [F.target("Example iPhone", kind: "stale")]), shape))
            let after = Self.offline(shape, targets: [F.target("Example iPhone", install: false, kind: "current")])

            XCTAssertEqual(AppUpdatesStore.merged(after, over: before), after, "\(shape)")
        }
    }

    /// A hand-staged IPA hid behind a tweak update the old plan showed: the
    /// tweak's base was the same, so the old plan was kept whole.
    func test_an_ipa_staged_by_hand_shows_though_a_tweak_update_was_shown() {
        for shape in Shape.allCases {
            let staged = Self.offline(shape, from: "2.0", kind: "stale")

            XCTAssertEqual(AppUpdatesStore.merged(staged, over: Self.online(shape)), staged, "\(shape)")
        }
    }

    /// An update that got and built 2.0 and failed its tweak still said
    /// "App Store 2.0".
    func test_a_half_done_update_shows_what_it_did() {
        for shape in Shape.allCases {
            let halfDone = Self.offline(shape, from: "2.0", kind: "current")

            XCTAssertEqual(AppUpdatesStore.merged(halfDone, over: Self.online(shape)), halfDone, "\(shape)")
        }
    }

    /// The iPad plugged back in offline: its "isn't connected" line is the
    /// old plan's, and wrong now.
    func test_a_device_plugged_in_since_shows_it() {
        for shape in Shape.allCases {
            let plugged = Self.offline(shape, targets: [F.target("Example iPhone", install: false),
                                                        F.target("Example iPad", udid: Self.pad, install: false)])

            XCTAssertEqual(AppUpdatesStore.merged(plugged, over: Self.online(shape)), plugged, "\(shape)")
        }
    }

    /// A tweak detached offline is a local change too.
    func test_a_tweak_detached_offline_shows_it() {
        for shape in Shape.allCases {
            let detached = F.plan(Self.shaped(F.app("example", skipped: CLIContract.Update.lookupFailed, tweaks: [],
                                                    nothingToDo: true,
                                                    targets: [F.target("Example iPhone", install: false),
                                                              F.target("Example iPad", udid: Self.pad, install: false,
                                                                       connected: false)]), shape))

            XCTAssertEqual(AppUpdatesStore.merged(detached, over: Self.online(shape)), detached, "\(shape)")
        }
    }

    /// With no device to compare, why there's none is the local fact: every
    /// device dropped since (`--drop-update-target`) is a change.
    func test_with_no_device_why_there_is_none_is_compared() {
        for shape in Shape.allCases {
            let before = F.plan(Self.shaped(F.app("example", to: "2.0", installSkipped: CLIContract.Update.notInstalledYet),
                                            shape))
            let dropped = F.plan(Self.shaped(F.app("example", skipped: CLIContract.Update.lookupFailed,
                                                   installSkipped: "Update was stopped on every device it's on",
                                                   targets: []), shape))
            let same = F.plan(Self.shaped(F.app("example", skipped: CLIContract.Update.lookupFailed,
                                                installSkipped: CLIContract.Update.notInstalledYet), shape))

            XCTAssertEqual(AppUpdatesStore.merged(dropped, over: before), dropped, "\(shape)")
            assertKeepsOnlineAnswer(AppUpdatesStore.merged(same, over: before), before, shape)
        }
    }

    /// The boundary itself: which of an app's facts are the network's.
    func test_an_old_online_answer_stands_only_while_unanswered_and_what_it_rests_on_is_the_same() {
        for shape in Shape.allCases {
            let plan = { (app: [String: Any]) in F.plan(Self.shaped(app, shape)) }
            let old = plan(F.app("example", from: "1.0", to: "2.0"))
            let offline = plan(F.app("example", from: "1.0", skipped: CLIContract.Update.lookupFailed,
                                     install: false, nothingToDo: true))
            let answered = plan(F.app("example", from: "1.0", install: false, nothingToDo: true))
            let staged = plan(F.app("example", from: "2.0", skipped: CLIContract.Update.lookupFailed))
            let oldTweak = plan(F.app("example", tweaks: [F.tweak("a.deb", from: "1.0", to: "1.1")]))
            let tweakOffline = plan(F.app("example", tweaks: [F.tweak("a.deb", from: "1.0", to: nil, unchecked: true)],
                                          install: false, nothingToDo: true))

            assertKeepsOnlineAnswer(AppUpdatesStore.merged(offline, over: old), old, shape,
                                    "the App Store couldn't be asked")
            XCTAssertEqual(AppUpdatesStore.merged(answered, over: old), answered, "\(shape): it was asked")
            XCTAssertEqual(AppUpdatesStore.merged(staged, over: old), staged, "\(shape): a newer IPA was staged since")
            assertKeepsOnlineAnswer(AppUpdatesStore.merged(tweakOffline, over: oldTweak), oldTweak, shape,
                                    "canister couldn't be asked")
            XCTAssertEqual(AppUpdatesStore.merged(offline, over: nil), offline, "\(shape)")
        }
    }

    // MARK: Half online: each source's last answer, field by field (2.4 F1)

    private typealias Step = UpdatePlanApp.StoreStep
    private static let failedLookup = CLIContract.Update.lookupFailed
    /// Two tweaks attached at 1.0, as this CLI lists them (`attached_tweaks`).
    private static let both = [F.attachment("a.deb"), F.attachment("b.deb")]
    /// What the confirmation's row says of an App Store answer Graft
    /// couldn't check now (§2.5).
    private static let carriedStoreLine =
        "App Store 1.0 → 2.0: couldn't reach the App Store; Update downloads it when the App Store responds"

    /// The last online answer, from this CLI: the App Store's `store`, and
    /// `tweaks`, each answered.
    private static func answered(_ name: String = "example", store: String? = "2.0", tweaks: [[String: Any]] = [],
                                 attached: [[String: Any]] = both,
                                 targets: [[String: Any]]? = nil) -> [String: Any] {
        F.app(name, to: store, tweaks: tweaks, install: store != nil || !tweaks.isEmpty,
              targets: targets, storeLookupFailed: false, attached: attached)
    }

    /// The App Store couldn't be asked now: nothing to do, unless `tweaks`
    /// or `targets` give it work of its own.
    /// `skipped`: the step's reason, "couldn't check the App Store" unless
    /// this Mac has its own (a hold).
    private static func storeDown(_ name: String = "example", skipped: String? = nil, tweaks: [[String: Any]] = [],
                                  from: String = "1.0", attached: [[String: Any]] = both,
                                  targets: [[String: Any]]? = nil, readiness: String = "likely") -> [String: Any] {
        let work = tweaks.contains { $0["to"] is String && !($0["unchecked"] as? Bool ?? false) }
        return F.app(name, from: from, skipped: skipped ?? failedLookup, tweaks: tweaks, install: work,
                     readiness: readiness, targets: targets, storeLookupFailed: true, attached: attached)
    }

    /// canister.me couldn't be asked for `filename` now.
    private static func tweakDown(_ filename: String = "a.deb") -> [String: Any] {
        F.tweak(filename, to: nil, unchecked: true, lookupFailed: true, staleIndex: false)
    }

    private static func canisterDown(store: String? = nil, tweaks: [[String: Any]]? = nil) -> [String: Any] {
        F.app("example", to: store, tweaks: tweaks ?? [tweakDown()], install: store != nil, storeLookupFailed: false,
              attached: both)
    }

    /// A `graft` whose quick plan is `online`, then `down` once `downFile`
    /// exists, then `back` once `backFile` does; its full plan is `full`,
    /// then `fullDown` once `downFile` exists.
    private func sourcesCLI(online: String, down: String, back: String = "", full: String = "",
                            fullDown: String = "", downFile: URL, backFile: URL? = nil) throws -> ScriptCLI {
        return try ScriptCLI("""
        case "$*" in
        *--quick*)
        if [ -e '\(backFile?.path ?? "/nonexistent")' ]; then
        cat <<'EOF'
        \(back)
        EOF
        elif [ -e '\(downFile.path)' ]; then
        cat <<'EOF'
        \(down)
        EOF
        else
        cat <<'EOF'
        \(online)
        EOF
        fi
        ;;
        *--plan*)
        if [ -e '\(downFile.path)' ]; then
        cat <<'EOF'
        \(fullDown)
        EOF
        else
        cat <<'EOF'
        \(full)
        EOF
        fi
        ;;
        esac
        """, test: self)
    }

    private func touch(_ url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
    }

    /// 1. A 2.3.3 CLI says only `unchecked` and "couldn't check the App
    /// Store", with `checks_failed` false half online: that plan stands
    /// whole, as it did, names no source, and starts the day's clock.
    func test_a_plan_without_the_new_fields_reads_as_today() async throws {
        let down = temporaryURL("half-online")
        let cli = try sourcesCLI(
            online: F.planLine([F.app("example", to: "2.0")]),
            down: F.planLine([F.app("example", skipped: Self.failedLookup,
                                    tweaks: [F.tweak("a.deb", to: nil, unchecked: true)],
                                    install: false, nothingToDo: true)], checksFailed: false),
            downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        XCTAssertEqual(store.plans["example"]?.hasUpdate, true, "premise: the App Store's 2.0")
        touch(down)
        clock.now += AppUpdatesStore.interval + 1
        var said: [String] = []
        store.announce = { said.append($0) }

        await store.checkNow(apps: nil)

        XCTAssertEqual(store.plans["example"]?.hasUpdate, false, "merged nothing: checks_failed is false")
        XCTAssertEqual(store.plans["example"]?.carriedStore, false)
        XCTAssertEqual(said, ["Your apps are up to date."], "and names no source")
        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, 2, "the day's clock started, as in 2.3.3")
        let shown = AppUpdatesStore.Confirmation(apps: ["example"], plan: F.record([
            F.app("example", skipped: Self.failedLookup, tweaks: [F.tweak("a.deb", to: nil, unchecked: true)],
                  install: false, nothingToDo: true),
        ]))
        XCTAssertNil(shown.sourceNote)
        XCTAssertNil(shown.offlineNote)
    }

    /// 2.
    func test_the_new_fields_decode_and_are_nil_or_false_when_left_out() {
        let new = F.plan(F.app("example", skipped: Self.failedLookup, tweaks: [
            Self.tweakDown("a.deb"),
            F.tweak("b.deb", to: nil, unchecked: true, lookupFailed: false, staleIndex: true),
            F.tweak("c.deb", to: nil, unchecked: true, lookupFailed: false, staleIndex: false,
                    lookupError: "canister.me no longer has the repository example-repo"),
        ], install: false, nothingToDo: true, storeLookupFailed: true, attached: Self.both))

        XCTAssertEqual(new.store.lookupFailed, true)
        XCTAssertEqual(new.tweaks.map(\.lookupFailed), [true, false, false])
        XCTAssertEqual(new.tweaks.map(\.staleIndex), [false, true, false])
        XCTAssertEqual(new.tweaks.map(\.lookupError), [nil, nil, "canister.me no longer has the repository example-repo"])
        XCTAssertEqual(new.attachedTweaks, [
            .init(filename: "a.deb", packageId: "com.example.a", version: "1.0"),
            .init(filename: "b.deb", packageId: "com.example.b", version: "1.0"),
        ])
        XCTAssertTrue(new.saysWhichSourceFailed)
        XCTAssertTrue(new.storeCouldntBeAsked)
        XCTAssertEqual(new.tweaksCouldntBeAsked, ["a.deb"])

        let old = F.plan(F.app("example", skipped: Self.failedLookup,
                               tweaks: [F.tweak("a.deb", to: nil, unchecked: true)], install: false, nothingToDo: true))
        XCTAssertNil(old.store.lookupFailed)
        XCTAssertEqual(old.tweaks.map(\.lookupFailed), [nil])
        XCTAssertEqual(old.tweaks.map(\.staleIndex), [false])
        XCTAssertEqual(old.tweaks.map(\.lookupError), [nil])
        XCTAssertNil(old.attachedTweaks)
        XCTAssertFalse(old.saysWhichSourceFailed)
        XCTAssertFalse(old.storeCouldntBeAsked, "absent is not \"couldn't be asked\"")
        XCTAssertEqual(old.tweaksCouldntBeAsked, [])
        XCTAssertFalse(old.carriedStore)
        XCTAssertEqual(old.carriedTweaks, [])
    }

    /// 3. "couldn't check the App Store" is also what "not sold" says, and
    /// 3b8cd5ea kept that app's mark for good.
    func test_an_app_the_app_store_doesnt_sell_never_keeps_a_mark() async throws {
        let notSold = F.app("example", skipped: Self.failedLookup, install: false, storeLookupFailed: false,
                            attached: Self.both)
        XCTAssertEqual(AppUpdatesStore.merged(F.plan(notSold), over: F.plan(Self.answered())), F.plan(notSold))

        let down = temporaryURL("not-sold")
        let cli = try sourcesCLI(online: F.planLine([Self.answered()]), down: F.planLine([notSold]), downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        XCTAssertEqual(store.plans["example"]?.isActionable, true, "premise")
        touch(down)
        clock.now += AppUpdatesStore.interval + 1

        await store.checkIfDue()

        XCTAssertEqual(cli.argv().count, 2, "premise: the day's check ran")
        XCTAssertEqual(store.plans["example"]?.hasUpdate, false, "the mark drops")
        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, 2, "an App Store that answered starts the day's clock")
    }

    /// 4.
    func test_the_app_store_down_alone_keeps_its_last_answer_and_canisters_new_one_stands() {
        let old = F.plan(Self.answered(tweaks: [F.tweak("a.deb", to: "1.2", lookupFailed: false)]))
        let found = F.plan(Self.storeDown(tweaks: [F.tweak("a.deb", to: "1.3", lookupFailed: false)]))

        let merged = AppUpdatesStore.merged(found, over: old)

        XCTAssertEqual(merged.store, Step(from: "1.0", to: "2.0", skippedReason: nil, lookupFailed: true))
        XCTAssertTrue(merged.getsFromStore)
        XCTAssertTrue(merged.carriedStore)
        XCTAssertEqual(merged.tweaks, found.tweaks, "canister's 1.3, not the old 1.2")
        XCTAssertEqual(merged.carriedTweaks, [])
        XCTAssertEqual(merged.targets, found.targets, "both change the build: the rest is the new plan's")
        XCTAssertEqual(merged.actionable, found.actionable)
    }

    /// 5.
    func test_canister_down_alone_keeps_a_tweaks_last_answer_and_the_app_stores_new_one_stands() {
        let old = F.plan(Self.answered(tweaks: [F.tweak("a.deb", to: "1.2", lookupFailed: false)]))

        let newer = AppUpdatesStore.merged(F.plan(Self.canisterDown(store: "2.1")), over: old)
        XCTAssertEqual(newer.store.to, "2.1", "the App Store's new answer")
        XCTAssertFalse(newer.carriedStore)
        XCTAssertEqual(newer.tweaks.map(\.to), ["1.2"], "canister's last answer")
        XCTAssertEqual(newer.tweaks.first?.lookupFailed, true, "and it says it couldn't be asked now")
        XCTAssertEqual(newer.carriedTweaks, ["a.deb"])

        let none = AppUpdatesStore.merged(F.plan(Self.canisterDown(store: nil)), over: old)
        XCTAssertNil(none.store.to, "the App Store answered: nothing newer")
        XCTAssertEqual(none.tweaks.map(\.to), ["1.2"])
        XCTAssertTrue(none.showsUpdateChip, "the tweak's update is still a mark")
        XCTAssertFalse(none.isActionable, "but nothing Update All counts")
    }

    /// 6. Offline, a repo index passing 24 h made the answers differ, and
    /// 3b8cd5ea dropped every mark 2.3.1 kept.
    func test_a_stale_index_tweak_doesnt_drop_every_mark_offline() async throws {
        let down = temporaryURL("offline")
        let stale = F.tweak("b.deb", to: nil, unchecked: true, lookupFailed: false, staleIndex: true)
        let cli = try sourcesCLI(
            online: F.planLine([Self.answered(tweaks: [F.tweak("a.deb", lookupFailed: false),
                                                       F.tweak("b.deb", lookupFailed: false)])]),
            down: F.planLine([Self.storeDown(tweaks: [Self.tweakDown("a.deb"), stale])], checksFailed: true),
            downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        touch(down)

        await store.recheck(apps: nil)

        let plan = try XCTUnwrap(store.plans["example"])
        XCTAssertEqual(plan.store.to, "2.0", "the App Store's mark stands")
        XCTAssertEqual(plan.tweaks.first { $0.filename == "a.deb" }?.to, "1.1", "the failed tweak's stands")
        XCTAssertEqual(plan.tweaks.first { $0.filename == "b.deb" },
                       F.plan(Self.storeDown(tweaks: [stale])).tweaks.first, "the stale one is the new plan's")
        XCTAssertTrue(plan.hasUpdate)
        XCTAssertTrue(plan.showsUpdateChip)
        let rows = AppUpdateText.confirmRows(UpdatePlanRecord(quick: true, apps: [plan]), names: [:])
        XCTAssertEqual(rows.first?.skipped, ["b.deb: couldn't check: its repo's index is over a day old"])
    }

    /// 7. canister.me said what it will say next time: nothing is kept.
    func test_a_lookup_error_tweak_keeps_nothing_and_its_row_says_why() {
        let why = "canister.me no longer has the repository example-repo"
        let old = F.plan(Self.answered(tweaks: [F.tweak("a.deb", lookupFailed: false)]))
        let found = F.plan(F.app("example", to: "2.0", tweaks: [
            F.tweak("a.deb", to: nil, unchecked: true, lookupFailed: false, staleIndex: false, lookupError: why),
        ], storeLookupFailed: false, attached: Self.both))

        let merged = AppUpdatesStore.merged(found, over: old)

        XCTAssertEqual(merged, found)
        let rows = AppUpdateText.confirmRows(UpdatePlanRecord(quick: false, apps: [merged]), names: [:])
        XCTAssertEqual(rows.first?.changes, ["App Store 1.0 → 2.0"])
        XCTAssertEqual(rows.first?.skipped, ["a.deb: couldn't check: \(why)"])
    }

    /// 8. Each local fact on its own: a change takes the new plan.
    func test_a_local_change_still_wins() {
        let old = F.plan(Self.answered())
        XCTAssertTrue(AppUpdatesStore.merged(F.plan(Self.storeDown()), over: old).carriedStore,
                      "premise: nothing changed here, so the App Store's answer is kept")

        let staged = F.plan(Self.storeDown(from: "2.0"))
        XCTAssertEqual(AppUpdatesStore.merged(staged, over: old), staged, "a. an IPA staged")
        let detached = F.plan(Self.storeDown(attached: [F.attachment("a.deb")]))
        XCTAssertEqual(AppUpdatesStore.merged(detached, over: old), detached, "b. a tweak detached")
        let unplugged = F.plan(Self.storeDown(targets: [F.target("Example iPhone", install: false, connected: false)]))
        XCTAssertEqual(AppUpdatesStore.merged(unplugged, over: old), unplugged, "c. a device unplugged")
    }

    /// 9. An online plan names only the tweaks with something to say: one
    /// that has nothing to say now isn't one detached.
    func test_a_tweak_whose_answer_became_nothing_to_say_keeps_the_other_sources_marks() {
        let old = F.plan(Self.answered(tweaks: [
            F.tweak("b.deb", to: nil, unchecked: true, lookupFailed: false, staleIndex: false,
                    lookupError: "canister.me answered with something Graft can't read"),
        ]))
        let found = F.plan(Self.storeDown(tweaks: []))

        let merged = AppUpdatesStore.merged(found, over: old)

        XCTAssertEqual(merged.store.to, "2.0")
        XCTAssertTrue(merged.getsFromStore)
        XCTAssertTrue(merged.carriedStore)
    }

    /// 10. A carried entry never has two reasons.
    func test_an_unchecked_old_entry_is_never_carried() {
        let old = F.plan(F.app("example", tweaks: [
            F.tweak("a.deb", to: nil, unchecked: true, lookupFailed: false, staleIndex: true),
        ], install: false, storeLookupFailed: false, attached: Self.both))
        let found = F.plan(Self.canisterDown())

        let merged = AppUpdatesStore.merged(found, over: old)

        XCTAssertEqual(merged, found)
        XCTAssertEqual(merged.tweaks.first?.staleIndex, false)
        XCTAssertEqual(merged.tweaks.first?.lookupFailed, true)
    }

    /// The quick plan's App Store 2.0, then the full plan with the App Store
    /// down: its confirmation, once read.
    private func confirmationOverStoreDown(quick: [String: Any], full: [String: Any]) async throws
        -> (AppUpdatesStore, AppUpdatesStore.Confirmation) {
        let cli = try fakeCLI(quick: F.planLine([quick]), full: F.planLine([full], quick: false))
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        XCTAssertEqual(store.plans["example"]?.isActionable, true, "premise: the App Store's 2.0")
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }
        return (store, try XCTUnwrap(store.confirmation))
    }

    /// 11. Finding 3 of the revert: a quick plan's "likely" stood for the
    /// full probe's block.
    func test_the_confirmation_keeps_the_full_probes_readiness_blocks_and_targets() async throws {
        let blocked = "Developer Mode is off on Example iPhone"
        let probed = Self.storeDown(targets: [F.target("Example iPhone", blocked: blocked, readiness: "checked",
                                                       kind: "stale")], readiness: "checked")
        let (_, a) = try await confirmationOverStoreDown(
            quick: Self.answered(targets: [F.target("Example iPhone", kind: "stale")]), full: probed)
        let sheet = try XCTUnwrap(a.plan?.apps.first)
        XCTAssertEqual(sheet.targets, F.plan(probed).targets, "a. the probe's block")
        XCTAssertEqual(sheet.blockedReason, blocked)
        XCTAssertEqual(sheet.readiness, "checked")
        XCTAssertTrue(sheet.carriedStore, "premise: the App Store's 2.0 is kept")

        let nothing = Self.storeDown(targets: [F.target("Example iPhone", install: false, readiness: "checked")],
                                     readiness: "checked")
        let (_, b) = try await confirmationOverStoreDown(quick: Self.answered(), full: nothing)
        let quiet = try XCTUnwrap(b.plan?.apps.first)
        XCTAssertEqual(quiet.targets, F.plan(nothing).targets, "b. nothing to do: still the probe's")
        XCTAssertEqual(quiet.readiness, "checked")
        XCTAssertTrue(quiet.carriedStore, "premise")
    }

    /// 12a. A run makes its own plan, and can't get from a source that's
    /// down: the change is shown, on its own line, and nothing runs.
    func test_a_carried_change_is_shown_and_never_run() async throws {
        let (_, sheet) = try await confirmationOverStoreDown(
            quick: Self.answered(),
            full: Self.storeDown(targets: [F.target("Example iPhone", install: false, readiness: "checked")]))
        let plan = try XCTUnwrap(sheet.plan)

        XCTAssertFalse(sheet.isNothingLeft)
        let rows = AppUpdateText.confirmRows(plan, names: [:])
        XCTAssertEqual(rows.first?.carried, [Self.carriedStoreLine])
        XCTAssertEqual(rows.first?.changes, [])
        XCTAssertEqual(sheet.runnable, [], "nothing of its own to do")
        XCTAssertEqual(AppUpdatesSheet.confirmTitle(sheet), "Done")
    }

    /// 12b. A stale delivery on a ready device runs; the carried change
    /// isn't part of it.
    func test_beside_work_of_its_own_a_carried_change_is_not_part_of_the_run() async throws {
        let (_, sheet) = try await confirmationOverStoreDown(
            quick: Self.answered(targets: [F.target("Example iPhone", kind: "stale")]),
            full: Self.storeDown(targets: [F.target("Example iPhone", readiness: "checked", kind: "stale")],
                                 readiness: "checked"))
        let plan = try XCTUnwrap(sheet.plan)

        XCTAssertEqual(sheet.runnable, ["example"], "the stale delivery runs")
        let rows = AppUpdateText.confirmRows(plan, names: [:])
        XCTAssertFalse(rows.first?.changes.contains("App Store 1.0 → 2.0") ?? true)
        XCTAssertEqual(rows.first?.carried, [Self.carriedStoreLine])
    }

    /// 13. The sheet's record has the full plan's `actionable`, false:
    /// written to `plans`, it took the mark down as the sheet opened, and
    /// kept it down on the next half-online check.
    func test_opening_the_confirmation_leaves_the_sidebars_mark() async throws {
        let down = temporaryURL("store-down")
        let cli = try sourcesCLI(
            online: F.planLine([Self.answered()]), down: F.planLine([Self.storeDown()]),
            fullDown: F.planLine([Self.storeDown(targets: [F.target("Example iPhone", install: false,
                                                                    readiness: "checked")])], quick: false),
            downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        touch(down)

        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }
        XCTAssertEqual(store.confirmation?.runnable, [], "premise: the sheet runs nothing")

        XCTAssertEqual(store.plans["example"]?.showsUpdateChip, true, "the mark stays as the sheet opens")
        store.cancelConfirmation()
        await store.recheck(apps: nil)
        XCTAssertEqual(store.plans["example"]?.showsUpdateChip, true, "and on the next half-online check")
    }

    /// 14. Offline doesn't start the day's clock; half online doesn't
    /// either, so the next hourly poll asks again until both answer.
    func test_a_half_online_check_doesnt_start_the_days_clock() async throws {
        let down = temporaryURL("canister-down")
        let cli = try sourcesCLI(online: F.planLine([Self.answered()]), down: F.planLine([Self.canisterDown()]),
                                 downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        touch(down)
        clock.now += AppUpdatesStore.interval + 1
        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, 2, "premise: the day's check ran")

        await store.checkIfDue()

        XCTAssertEqual(cli.argv().count, 3, "canister.me wasn't asked: the next poll asks again")
    }

    /// 15. A carried answer is carried again; once its source answers, its
    /// new answer replaces it.
    func test_two_half_online_checks_in_a_row_keep_the_mark() async throws {
        let down = temporaryURL("canister-down")
        let back = temporaryURL("canister-back")
        let online = Self.answered(store: nil, tweaks: [F.tweak("a.deb", to: "1.1", lookupFailed: false)])
        let cli = try sourcesCLI(
            online: F.planLine([online]), down: F.planLine([Self.canisterDown()]),
            back: F.planLine([Self.answered(store: nil, tweaks: [F.tweak("a.deb", to: "1.2", lookupFailed: false)])]),
            fullDown: F.planLine([Self.canisterDown()], quick: false), downFile: down, backFile: back)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        touch(down)
        clock.now += 60 * 60
        var said: [String] = []
        store.announce = { said.append($0) }

        await store.checkNow(apps: nil)
        await store.checkNow(apps: nil)

        XCTAssertEqual(store.plans["example"]?.showsUpdateChip, true, "the mark stands")
        XCTAssertEqual(store.plans["example"]?.tweakUpdates.map(\.to), ["1.1"])
        XCTAssertEqual(said.last, "Couldn't check canister.me. 1 app has an update.")
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }
        XCTAssertEqual(store.confirmation?.sourceNote, "Couldn't check canister.me; showing the last known results.")
        store.cancelConfirmation()
        let checks = cli.argv().count
        clock.now += AppUpdatesStore.interval - 60 * 60 + 1
        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, checks + 1, "the day's clock is still the online check's")

        touch(back)
        await store.checkNow(apps: nil)
        XCTAssertEqual(store.plans["example"]?.tweakUpdates.map(\.to), ["1.2"], "canister's new answer")
        XCTAssertEqual(store.plans["example"]?.carriedTweaks, [])
        XCTAssertEqual(said.last, "1 app has an update.")

        // The App Store's own, twice in a row, by the merge alone.
        let storeOnce = AppUpdatesStore.merged(F.plan(Self.storeDown()), over: F.plan(Self.answered()))
        let storeTwice = AppUpdatesStore.merged(F.plan(Self.storeDown()), over: storeOnce)
        XCTAssertEqual(storeTwice.store.to, "2.0")
        XCTAssertTrue(storeTwice.getsFromStore)
        XCTAssertTrue(storeTwice.showsUpdateChip)
    }

    /// 16. It counts what it shows, and names the source it couldn't check.
    func test_check_now_counts_the_merged_plans_and_names_the_source_it_couldnt_check() async throws {
        let down = temporaryURL("store-down")
        let cli = try sourcesCLI(online: F.planLine([Self.answered()]), down: F.planLine([Self.storeDown()]),
                                 downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        touch(down)
        var said: [String] = []
        store.announce = { said.append($0) }

        await store.checkNow(apps: nil)

        XCTAssertEqual(said, ["Couldn't check the App Store. 1 app has an update."])
        XCTAssertEqual(store.checkResult?.failed, false, "half an answer isn't a failure")
        await store.checkNow(apps: ["example"])
        XCTAssertEqual(said.last, "Couldn't check the App Store. example has an update.")
    }

    /// 17. §3's table.
    func test_the_note_says_which_source_couldnt_be_checked() {
        func note(_ apps: [[String: Any]], checksFailed: Bool = false) -> AppUpdatesStore.Confirmation {
            AppUpdatesStore.Confirmation(apps: ["example"],
                                         plan: UpdatePlanRecord(quick: false, checksFailed: checksFailed,
                                                                apps: F.record(apps).apps))
        }
        let stale = F.tweak("b.deb", to: nil, unchecked: true, lookupFailed: false, staleIndex: true)
        let unusable = F.tweak("b.deb", to: nil, unchecked: true, lookupFailed: false, staleIndex: false,
                               lookupError: "canister.me answered with something Graft can't read")
        let notSold = F.app("example", skipped: Self.failedLookup, install: false, storeLookupFailed: false,
                            attached: Self.both)
        let offline = note([Self.storeDown(tweaks: [Self.tweakDown()])], checksFailed: true)

        XCTAssertEqual(offline.offlineNote, "Couldn't check online; showing the last known results.")
        XCTAssertNil(offline.sourceNote, "offline has its own note")
        XCTAssertEqual(note([Self.storeDown()]).sourceNote, "Couldn't check the App Store; showing the last known results.")
        XCTAssertEqual(note([Self.canisterDown()]).sourceNote, "Couldn't check canister.me; showing the last known results.")
        XCTAssertEqual(note([Self.storeDown(tweaks: [Self.tweakDown()])]).sourceNote,
                       "Couldn't check the App Store or canister.me; showing the last known results.")
        XCTAssertEqual(note([Self.storeDown(), F.app("bravo", tweaks: [Self.tweakDown()], install: false,
                                                     storeLookupFailed: false, attached: Self.both)]).sourceNote,
                       "Couldn't check the App Store or canister.me; showing the last known results.", "across apps")
        XCTAssertNil(note([notSold]).sourceNote, "not sold: the App Store answered")
        XCTAssertNil(note([Self.canisterDown(tweaks: [stale])]).sourceNote, "a stale index: no source failed")
        XCTAssertNil(note([Self.canisterDown(tweaks: [unusable])]).sourceNote, "canister.me answered")
        XCTAssertNil(note([Self.storeDown()]).offlineNote)
    }

    // MARK: The chip while a source is down (review fix 1)

    private static let reinstalled = "Re-installed an older build"

    /// (a) On an iPhone, connected and current, and an iPad, unplugged with
    /// a stale delivery: the App Store's 2.0 online, or the App Store down.
    private static func onTwoDevices(_ name: String = "example", down: Bool) -> [String: Any] {
        let pad = F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad"), kind: "stale")
        return down ? storeDown(name, targets: [F.target("Example iPhone", install: false), pad])
            : answered(name, targets: [F.target("Example iPhone"), pad])
    }

    /// (b) On one device, whose last install was a Re-install of an older
    /// build: online the App Store's 2.0 gives it work; with the App Store
    /// down, its install is only offered, so `nothing_to_do` is false and
    /// `actionable` false, as the CLI writes it.
    private static func afterReinstall(down: Bool) -> [String: Any] {
        guard down else { return answered(targets: [F.target("Example iPhone", kind: "stale")]) }
        return F.app("example", skipped: failedLookup, installSkipped: reinstalled,
                     targets: [F.target("Example iPhone", install: false, installSkipped: reinstalled,
                                        manualInstall: true, kind: "stale")],
                     storeLookupFailed: true, attached: both)
    }

    /// `app` as 2.3.3's CLI wrote it, without what 2.4 F1 added.
    nonisolated private static func asCLI233(_ app: [String: Any]) -> [String: Any] {
        var app = app
        var store = app["store"] as? [String: Any] ?? [:]
        store["lookup_failed"] = nil
        app["store"] = store
        app["attached_tweaks"] = nil
        app["tweaks"] = (app["tweaks"] as? [[String: Any]] ?? []).map { tweak -> [String: Any] in
            var tweak = tweak
            for key in ["lookup_failed", "stale_index", "lookup_error"] { tweak[key] = nil }
            return tweak
        }
        return app
    }

    /// `down` over `online` keeps the chip, and isn't Update All's: through
    /// the day's check half online, offline (`checksFailed`), and offline
    /// from 2.3.3's CLI, which kept it too; and through the confirmation's
    /// write into the sidebar.
    private func assertKeepsTheChip(online: [String: Any], down: [String: Any], _ label: String,
                                    file: StaticString = #filePath, line: UInt = #line) async throws {
        for (checksFailed, cli233) in [(false, false), (true, false), (true, true)] {
            let what = "\(label), the day's check" + (checksFailed ? ", offline" : "") + (cli233 ? ", 2.3.3's CLI" : "")
            let shown = { (app: [String: Any]) in cli233 ? Self.asCLI233(app) : app }
            let flag = temporaryURL("down")
            let cli = try sourcesCLI(online: F.planLine([shown(online)]),
                                     down: F.planLine([shown(down)], checksFailed: checksFailed), downFile: flag)
            let (store, _) = try makeStore(cli)
            await store.checkIfDue()
            XCTAssertEqual(store.plans["example"]?.isActionable, true, "\(what): premise", file: file, line: line)
            touch(flag)
            clock.now += AppUpdatesStore.interval + 1

            await store.checkIfDue()

            XCTAssertEqual(AppUpdateText.indicator(plan: store.plans["example"], delivery: nil), .update, what,
                           file: file, line: line)
            if !cli233 {
                XCTAssertEqual(AppUpdateText.offered(store.plans, order: ["example"]), [],
                               "\(what): not Update All's", file: file, line: line)
            }
        }
        let flag = temporaryURL("down")
        let cli = try sourcesCLI(online: F.planLine([online]), down: F.planLine([online]),
                                 fullDown: F.planLine([down], quick: false), downFile: flag)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        touch(flag)
        store.openConfirmation(apps: ["example"])
        await eventually({ store.confirmation?.plan != nil }, file: file, line: line)
        XCTAssertEqual(store.confirmation?.runnable, [], "\(label): the sheet runs nothing", file: file, line: line)
        XCTAssertEqual(AppUpdateText.indicator(plan: store.plans["example"], delivery: nil), .update,
                       "\(label), the confirmation's write", file: file, line: line)
        XCTAssertEqual(AppUpdateText.offered(store.plans, order: ["example"]), [],
                       "\(label), the confirmation's write: not Update All's", file: file, line: line)
        store.cancelConfirmation()
    }

    /// The first build took `actionable` from the new plan whenever it had
    /// work of its own, and an iPad that isn't connected is work: the chip
    /// dropped though the iPhone could take the App Store's 2.0.
    func test_a_kept_answer_keeps_the_chip_beside_a_device_that_isnt_connected() async throws {
        try await assertKeepsTheChip(online: Self.onTwoDevices(down: false), down: Self.onTwoDevices(down: true), "(a)")
    }

    /// And an install only offered is work too, never actionable.
    func test_a_kept_answer_keeps_the_chip_beside_an_install_only_offered() async throws {
        try await assertKeepsTheChip(online: Self.afterReinstall(down: false), down: Self.afterReinstall(down: true),
                                     "(b)")
    }

    /// Online, work that waits for a device that isn't connected raises
    /// nothing (spec §11.3): a kept answer doesn't either.
    func test_an_app_on_an_unplugged_ipad_alone_keeps_no_chip() {
        let old = F.plan(Self.answered(targets: [F.target("Example iPad", udid: F.pad,
                                                          waiting: F.notConnected("Example iPad"))]))
        let merged = AppUpdatesStore.merged(
            F.plan(Self.storeDown(targets: [F.target("Example iPad", udid: F.pad, install: false, connected: false)])),
            over: old)

        XCTAssertTrue(merged.carriedStore, "premise: the App Store's answer is kept")
        XCTAssertNil(AppUpdateText.indicator(plan: old, delivery: nil), "premise: online, no chip either")
        XCTAssertNil(AppUpdateText.indicator(plan: merged, delivery: nil))
        XCTAssertNil(AppUpdateText.paneLine(merged)?.action, "and no button")
    }

    /// The full probe found the only device blocked: no chip, as online.
    func test_a_kept_answer_whose_only_device_is_blocked_keeps_no_chip() async throws {
        let blocked = "Developer Mode is off on Example iPhone"
        let (store, sheet) = try await confirmationOverStoreDown(
            quick: Self.answered(targets: [F.target("Example iPhone", kind: "stale")]),
            full: Self.storeDown(targets: [F.target("Example iPhone", blocked: blocked, readiness: "checked",
                                                    kind: "stale")], readiness: "checked"))

        XCTAssertEqual(sheet.plan?.apps.first?.carriedStore, true, "premise")
        XCTAssertNil(AppUpdateText.indicator(plan: store.plans["example"], delivery: nil))
    }

    /// Update All counts and runs what an app can do on its own: a kept
    /// change isn't, with nothing else to do or beside work that can't run
    /// now. An app the App Store answered for still counts.
    func test_update_all_leaves_out_an_app_whose_only_update_is_kept() async throws {
        let down = temporaryURL("store-down")
        let answeredApp = F.app("bravo", to: "3.0", storeLookupFailed: false, attached: [])
        let order = ["example", "delta", "bravo"]
        let cli = try sourcesCLI(
            online: F.planLine([Self.answered(), Self.onTwoDevices("delta", down: false), answeredApp]),
            down: F.planLine([Self.storeDown(), Self.onTwoDevices("delta", down: true), answeredApp]),
            downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        XCTAssertEqual(AppUpdateText.offered(store.plans, order: order), order, "premise")
        touch(down)

        await store.recheck(apps: nil)

        XCTAssertEqual(store.plans["example"]?.showsUpdateChip, true, "premise: nothing of its own to do")
        XCTAssertEqual(store.plans["delta"]?.showsUpdateChip, true, "premise: work of its own that can't run now")
        XCTAssertEqual(AppUpdateText.offered(store.plans, order: order), ["bravo"])
    }

    /// The chip's app has the pane's button. The confirmation it opens asks
    /// the App Store again, and while it's still down runs nothing.
    func test_a_kept_only_apps_button_opens_a_confirmation_that_runs_nothing_while_the_store_is_down() async throws {
        let down = temporaryURL("store-down")
        let cli = try sourcesCLI(online: F.planLine([Self.answered()]), down: F.planLine([Self.storeDown()]),
                                 fullDown: F.planLine([Self.storeDown()], quick: false), downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        touch(down)
        await store.recheck(apps: nil)
        let plan = try XCTUnwrap(store.plans["example"])
        XCTAssertEqual(plan.showsUpdateChip, true, "premise")

        XCTAssertEqual(AppUpdateText.paneLine(plan)?.action, .button("Update…"))
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }

        XCTAssertTrue(cli.argv().contains("--json --update example --plan"), "it asks the App Store again")
        XCTAssertEqual(store.confirmation?.runnable, [])
        XCTAssertFalse(store.confirm())
        XCTAssertFalse(cli.argv().contains("--json --update example"), "nothing ran")
        XCTAssertNil(store.sheet)
    }

    // MARK: A kept tweak update is never part of a run (review Q1)

    private static let unverified = F.tweak("a.deb", verified: false, reason: "source unknown: https://repo.example.com",
                                            lookupFailed: false)

    func test_a_kept_tweak_update_isnt_among_the_changes() {
        let old = F.plan(Self.answered(store: nil, tweaks: [F.tweak("a.deb", lookupFailed: false)]))
        let merged = AppUpdatesStore.merged(F.plan(Self.canisterDown()), over: old)
        XCTAssertEqual(merged.carriedTweaks, ["a.deb"], "premise")

        let rows = AppUpdateText.confirmRows(UpdatePlanRecord(quick: false, apps: [merged]), names: [:])

        XCTAssertEqual(rows.first?.changes, [])
        XCTAssertEqual(rows.first?.carried, [
            "a.deb 1.0 → 1.1 from repo.example.com: couldn't reach canister.me; Update downloads it when canister.me responds",
        ])
    }

    /// The key is for an update the run can't see: the run's own plan can't
    /// ask canister.me.
    func test_a_kept_tweak_to_confirm_has_no_trust_line_no_key_and_runs_nothing() throws {
        let old = F.plan(Self.answered(tweaks: [Self.unverified]))
        let merged = AppUpdatesStore.merged(F.plan(Self.storeDown(tweaks: [Self.tweakDown()])), over: old)
        XCTAssertEqual(merged.carriedTweaks, ["a.deb"], "premise")
        XCTAssertTrue(merged.carriedStore, "premise: a row, for the App Store's 2.0")
        let record = UpdatePlanRecord(quick: false, apps: [merged])

        let sheet = AppUpdatesStore.Confirmation(apps: ["example"], plan: record, trusted: ["a.deb"])

        XCTAssertEqual(AppUpdateText.confirmRows(record, names: [:]).first?.trust, [], "nothing to confirm")
        XCTAssertEqual(sheet.trustedKeys, [], "though its filename is trusted")
        XCTAssertEqual(sheet.runnable, [])
    }

    func test_a_kept_tweak_shared_with_another_app_offers_no_also_install() {
        let stale = [F.target("Example iPhone", kind: "stale")]
        let old = F.plan(Self.answered(store: nil, tweaks: [F.tweak("a.deb", also: ["bravo"], lookupFailed: false)],
                                       targets: stale))
        let found = F.plan(F.app("example", tweaks: [Self.tweakDown()], targets: stale, storeLookupFailed: false,
                                 attached: Self.both))
        let merged = AppUpdatesStore.merged(found, over: old)
        XCTAssertEqual(merged.carriedTweaks, ["a.deb"], "premise")
        let record = UpdatePlanRecord(quick: false, apps: [merged])
        XCTAssertEqual(AppUpdatesStore.Confirmation(apps: ["example"], plan: record).runnable, ["example"],
                       "premise: it runs, for its stale delivery")

        XCTAssertEqual(AppUpdateText.affected(record), [], "no Also install")
        XCTAssertEqual(AppUpdateText.confirmRows(record, names: [:]).first?.alsoUsed, [])
    }

    // MARK: This Mac's own reason, a kept tweak to confirm, and the rest (review Q3–Q5, small)

    /// A hold, say, without the App Store's answer: its last version is
    /// information, never a get, and raises no chip.
    func test_a_local_reason_keeps_no_get_and_no_chip() {
        let merged = AppUpdatesStore.merged(F.plan(Self.storeDown(skipped: "held at 1.0")), over: F.plan(Self.answered()))

        XCTAssertFalse(merged.getsFromStore)
        XCTAssertEqual(merged.store.skippedReason, "held at 1.0", "this Mac's reason, now")
        XCTAssertEqual(merged.store.to, "2.0")
        XCTAssertEqual(AppUpdateText.carriedLines(merged), [])
        XCTAssertNil(AppUpdateText.indicator(plan: merged, delivery: nil))
    }

    /// "Your apps are up to date" said what Graft can't know.
    func test_check_now_with_a_source_down_and_no_update_says_no_other_was_found() async throws {
        let down = temporaryURL("canister-down")
        let cli = try sourcesCLI(online: F.planLine([Self.answered(store: nil)]), down: F.planLine([Self.canisterDown()]),
                                 downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        touch(down)
        var said: [String] = []
        store.announce = { said.append($0) }

        await store.checkNow(apps: nil)
        await store.checkNow(apps: ["example"])

        XCTAssertEqual(said, ["Couldn't check canister.me. No other updates found.",
                              "Couldn't check canister.me. No other updates found."])
    }

    func test_a_kept_tweak_to_confirm_alone_offers_nothing_to_confirm() throws {
        let old = F.plan(F.app("example", tweaks: [Self.unverified], install: false, storeLookupFailed: false,
                               attached: Self.both))
        XCTAssertEqual(AppUpdateText.paneLine(old)?.headline, "Update available: 1 tweak to confirm", "premise")
        let merged = AppUpdatesStore.merged(F.plan(Self.canisterDown()), over: old)
        XCTAssertEqual(merged.carriedTweaks, ["a.deb"], "premise")

        let line = try XCTUnwrap(AppUpdateText.paneLine(merged))

        XCTAssertNil(line.headline, "nothing to confirm until canister.me answers")
        XCTAssertNil(line.action)
        XCTAssertEqual(line.notes, [
            "a.deb 1.0 → 1.1 from repo.example.com: couldn't reach canister.me; confirm it when canister.me responds",
        ])
        XCTAssertEqual(AppUpdateText.confirmRows(UpdatePlanRecord(quick: false, apps: [merged]), names: [:]), [],
                       "and no row")
    }

    func test_beside_a_kept_app_store_change_a_kept_tweak_to_confirm_isnt_counted() throws {
        let merged = AppUpdatesStore.merged(F.plan(Self.storeDown(tweaks: [Self.tweakDown()])),
                                            over: F.plan(Self.answered(tweaks: [Self.unverified])))

        let line = try XCTUnwrap(AppUpdateText.paneLine(merged))

        XCTAssertEqual(line.headline, "Update available: App Store 2.0")
        XCTAssertEqual(line.action, .button("Update…"))
        XCTAssertEqual(line.notes, [
            Self.carriedStoreLine,
            "a.deb 1.0 → 1.1 from repo.example.com: couldn't reach canister.me; confirm it when canister.me responds",
        ])
    }

    /// A CLI that says `store.lookup_failed` and not `attached_tweaks` takes
    /// 2.3.3's path, which keeps nothing half online: no note says it shows
    /// what Graft knows, and the day's clock starts.
    func test_a_plan_with_half_the_new_fields_names_no_source() async throws {
        var half = Self.storeDown()
        half["attached_tweaks"] = nil
        let down = temporaryURL("half-new")
        let cli = try sourcesCLI(online: F.planLine([Self.answered()]), down: F.planLine([half]), downFile: down)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        touch(down)
        clock.now += AppUpdatesStore.interval + 1
        var said: [String] = []
        store.announce = { said.append($0) }

        await store.checkNow(apps: nil)

        XCTAssertEqual(store.plans["example"]?.hasUpdate, false, "premise: 2.3.3's path kept nothing")
        XCTAssertEqual(said, ["Your apps are up to date."])
        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, 2, "the day's clock started")
        XCTAssertNil(AppUpdatesStore.Confirmation(apps: ["example"], plan: F.record([half])).sourceNote)
    }

    /// A run's row said "Updating tweaks" for a tweak it couldn't update.
    func test_a_runs_row_doesnt_say_it_updates_a_kept_tweak() async throws {
        let merged = AppUpdatesStore.merged(
            F.plan(Self.canisterDown()), over: F.plan(Self.answered(store: nil, tweaks: [F.tweak("a.deb", lookupFailed: false)])))
        XCTAssertEqual(merged.carriedTweaks, ["a.deb"], "premise")
        let (store, _) = try makeStore(try fakeCLI(run: F.end(ok: true)))

        XCTAssertTrue(store.start(apps: ["example"], withAffected: false,
                                  plan: UpdatePlanRecord(quick: false, apps: [merged])))

        XCTAssertEqual(store.progress?.rows.first?.updatesTweaks, false)
        await eventually { store.lastFinished != nil }
    }

    func test_check_now_that_failed_says_why() async throws {
        let (store, said) = try await checkNowResult("", exit: 1)

        XCTAssertEqual(store.checkResult?.failed, true)
        XCTAssertTrue(store.checkResult?.message.hasPrefix("Couldn't check for updates") == true,
                      store.checkResult?.message ?? "nil")
        XCTAssertTrue(store.checkResult?.message.contains("the plan broke") == true)
        XCTAssertEqual(said.count, 1)
    }

    /// The daily check stays quiet: only a check someone pressed for says
    /// how it went.
    func test_the_daily_check_says_nothing() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example", install: false, nothingToDo: true)]))
        let (store, _) = try makeStore(cli)
        var said: [String] = []
        store.announce = { said.append($0) }

        await store.checkIfDue()

        XCTAssertNil(store.checkResult)
        XCTAssertEqual(said, [])
    }

    // MARK: The daily check

    func test_the_daily_check_is_the_quick_plan_of_every_app_and_keeps_what_it_found() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example", to: "2.0"),
                                                 F.app("bravo", install: false, nothingToDo: true)]))
        let (store, _) = try makeStore(cli)

        await store.checkIfDue()

        XCTAssertEqual(cli.argv(), ["--json --update --all --plan --quick"])
        XCTAssertEqual(store.plans["example"]?.hasUpdate, true)
        XCTAssertEqual(store.plans["bravo"]?.hasUpdate, false)
    }

    func test_it_runs_at_launch_then_once_a_day() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]))
        let (store, _) = try makeStore(cli)

        await store.checkIfDue()
        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, 1, "not again within the day")

        clock.now += AppUpdatesStore.interval + 1
        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, 2)
    }

    func test_the_switch_is_on_by_default_and_off_checks_nothing_and_clears_the_badges() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]))
        let defaults = try throwawayDefaults()
        let (store, _) = try makeStore(cli, defaults: defaults)
        XCTAssertTrue(store.checkApps)
        await store.checkIfDue()
        XCTAssertFalse(store.plans.isEmpty)

        store.checkApps = false

        XCTAssertTrue(store.plans.isEmpty)
        XCTAssertEqual(defaults.object(forKey: AppUpdatesStore.Key.check) as? Bool, false)
        clock.now += AppUpdatesStore.interval + 1
        await store.checkIfDue()
        await store.recheck(apps: ["example"])
        XCTAssertEqual(cli.argv().count, 1, "nothing runs with the switch off")
    }

    /// Off then on (review S5): the next check is due at once, not a day
    /// after the last.
    func test_turning_the_switch_off_and_on_checks_again_at_once() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]))
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, 1)

        store.checkApps = false
        store.checkApps = true

        await eventually { cli.argv().count == 2 && !store.plans.isEmpty }
        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, 2, "and that one counts as the day's")
    }

    /// With the switch off there's no automatic check, but "Check for
    /// updates now" still runs (spec §11.4), and what it finds is what the
    /// Update buttons show: it is kept, as it was found.
    func test_with_the_switch_off_check_now_still_runs_and_drives_update() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example", to: "2.0")]))
        let defaults = try throwawayDefaults()
        defaults.set(false, forKey: AppUpdatesStore.Key.check)
        let (store, _) = try makeStore(cli, defaults: defaults)
        await store.checkIfDue()
        XCTAssertEqual(cli.argv(), [], "no automatic check")

        await store.checkNow()

        XCTAssertEqual(cli.argv(), ["--json --update --all --plan --quick"])
        XCTAssertEqual(store.plans["example"]?.store.to, "2.0")
        XCTAssertFalse(store.checkApps)
    }

    /// The switch off means nothing is sent but by Check for updates now
    /// (spec §11.4, review part 1 #3): after one, a later build, get, tweak
    /// update, update or change of devices reads no plan, and the buttons
    /// keep what that check found.
    func test_with_the_switch_off_a_check_now_starts_no_rechecks() async throws {
        let cli = try fakeCLI(quick: waitingPlan, run: F.end(ok: true, updated: ["example"]))
        let defaults = try throwawayDefaults()
        defaults.set(false, forKey: AppUpdatesStore.Key.check)
        let (store, _) = try makeStore(cli, defaults: defaults)
        await store.checkNow()
        XCTAssertEqual(cli.argv().count, 1, "premise: the check by hand ran")
        let found = store.plans
        XCTAssertFalse(found.isEmpty, "premise")

        // A build of the app ended (`ContentView` asks for its plan).
        await store.recheck(apps: ["example"])
        // A tweak update ended, or an update did.
        await store.recheck(apps: nil)
        // The iPad listed while an update waits for it.
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        // An update ran and finished.
        XCTAssertTrue(store.start(apps: ["example"], withAffected: false, plan: nil))
        await eventually { store.lastFinished != nil }
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(cli.argv().filter { $0.contains("--plan") }, ["--json --update --all --plan --quick"],
                       "nothing but the check by hand asked for a plan")
        XCTAssertEqual(store.plans, found, "the buttons keep what it found")
    }

    /// With the switch off, a Stop updating sends no plan either: the
    /// device leaves the line the buttons show, from what was found.
    func test_with_the_switch_off_stop_updating_reads_no_plan() async throws {
        let cli = try fakeCLI(quick: waitingPlan)
        let defaults = try throwawayDefaults()
        defaults.set(false, forKey: AppUpdatesStore.Key.check)
        let (store, _) = try makeStore(cli, defaults: defaults)
        await store.checkNow()
        XCTAssertEqual(store.plans["example"]?.waitingTargets.map(\.udid), [F.pad], "premise")

        await store.dropTarget(app: "example", udid: F.pad)

        XCTAssertEqual(cli.argv(), [
            "--json --update --all --plan --quick",
            "--json \(CLIContract.Flag.dropUpdateTarget) example --device \(F.pad)",
        ])
        XCTAssertEqual(store.plans["example"]?.targets.map(\.udid), [F.phone])
        XCTAssertNil(AppUpdateText.paneLine(store.plans["example"]), "nothing left to show for it")
    }

    func test_a_check_that_comes_due_while_busy_waits_for_the_slot() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]))
        let (store, config) = try makeStore(cli)
        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]))

        await store.checkIfDue()
        XCTAssertEqual(cli.argv(), [], "it waits")

        config.endUpdate()
        await store.slotFreed()
        XCTAssertEqual(cli.argv(), ["--json --update --all --plan --quick"])
    }

    /// Rechecks that wait for the slot remember which apps they're for
    /// (2.3.1 §3.6): one check of the apps asked for, in the order they
    /// were, not every app's. The daily check stays due.
    func test_rechecks_that_wait_for_the_slot_run_once_for_the_apps_they_name() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example"), F.app("bravo")]))
        let (store, config) = try makeStore(cli)
        XCTAssertTrue(config.beginUpdate(apps: ["charlie"]))

        await store.recheck(apps: ["example"])
        await store.recheck(apps: ["bravo", "example"])
        XCTAssertEqual(cli.argv(), [], "they wait")

        config.endUpdate()
        await store.slotFreed()
        XCTAssertEqual(cli.argv(), ["--json --update example bravo --plan --quick"])
        XCTAssertNotNil(store.plans["bravo"])

        await store.checkIfDue()
        XCTAssertEqual(cli.argv().last, "--json --update --all --plan --quick", "a recheck isn't the daily check")
    }

    /// Any of them for every app, and the one check is of every app.
    func test_a_waiting_check_of_every_app_covers_the_rechecks_with_it() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]))
        let (store, config) = try makeStore(cli)
        XCTAssertTrue(config.beginUpdate(apps: ["charlie"]))

        await store.recheck(apps: ["example"])
        await store.checkIfDue()
        await store.recheck(apps: ["bravo"])

        config.endUpdate()
        await store.slotFreed()
        XCTAssertEqual(cli.argv(), ["--json --update --all --plan --quick"])
    }

    /// The hands-on's case: a get that changes a hold rechecks its app, and
    /// the config change it makes asks for the same app's plan while that
    /// runs. The second check is that app's again, not every app's.
    func test_a_recheck_that_comes_while_one_runs_is_of_its_own_apps() async throws {
        let go = temporaryURL("update-recheck-go")
        let cli = try ScriptCLI("""
        case "$*" in
        *--quick*)
        while [ ! -e '\(go.path)' ]; do sleep 0.05; done
        cat <<'EOF'
        \(F.planLine([F.app("example")]))
        EOF
        ;;
        esac
        """, test: self)
        let (store, _) = try makeStore(cli)

        let first = Task { await store.recheck(apps: ["example"]) }
        await eventually { store.isChecking }
        await store.recheck(apps: ["example"])
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await first.value

        XCTAssertEqual(cli.argv(), ["--json --update example --plan --quick",
                                    "--json --update example --plan --quick"])
        XCTAssertFalse(store.isChecking)
    }

    func test_a_failed_check_shows_nothing_and_keeps_the_last_answer() async throws {
        let marker = temporaryURL("update-check-fails")
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]), failIf: marker)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        let found = store.plans

        FileManager.default.createFile(atPath: marker.path, contents: nil)
        clock.now += AppUpdatesStore.interval + 1
        await store.checkIfDue()

        XCTAssertEqual(cli.argv().count, 2)
        XCTAssertEqual(store.plans, found)
    }

    // MARK: A device coming back (spec §11.3)

    /// An app whose iPad isn't connected: the iPhone is current.
    private var waitingPlan: String {
        F.planLine([F.app("example", targets: [
            F.target("Example iPhone", install: false),
            F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
        ])])
    }

    /// One quick plan of every app, and that plan read again once.
    private static let once = ["--json --update --all --plan --quick"]
    private static let twice = once + once

    /// A listing that holds the device an update waits for (spec §11.3):
    /// the plan, made before usbmux listed it, is read again for every app,
    /// so the pane offers the install without a relaunch. Once: the plan
    /// read again still waits for it (the stand-in says so), and the same
    /// listing again reads nothing more, past the 10 minutes too.
    func test_a_listing_with_the_device_a_plan_waits_for_reads_the_plan_again_once() async throws {
        let cli = try fakeCLI(quick: waitingPlan)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()

        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv(), Self.twice)

        clock.now += AppUpdatesStore.deviceRecheckInterval + 1
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv(), Self.twice, "the same devices, waited for and listed, aren't read again")
    }

    /// With no update waiting for a device, a listing reads nothing: the
    /// check goes online, and nothing is waiting to be offered.
    func test_a_listing_reads_nothing_when_no_device_waits() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example", to: "2.0")]))
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()

        await store.deviceSetChanged(listed: [F.phone, F.pad])

        XCTAssertEqual(cli.argv(), Self.once)
    }

    /// The iPad an update waits for is away at launch and plugged in three
    /// minutes later. The first listing, without it, contradicts no plan:
    /// it reads nothing and leaves the 10 minutes alone, so the plug-in
    /// reads the plan at once.
    func test_a_device_away_at_launch_and_plugged_in_later_reads_the_plan_at_once() async throws {
        let cli = try fakeCLI(quick: waitingPlan)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()

        await store.deviceSetChanged(listed: [F.phone])
        XCTAssertEqual(cli.argv(), Self.once, "a listing without the iPad reads nothing")

        clock.now += 3 * 60
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv(), Self.twice, "the iPad plugged in: read at once")
    }

    /// A UDID matches whatever its case, as the CLI matches one.
    /// Both sides are compared in lowercase: an uppercase plan against a
    /// lowercase listing, and a lowercase plan against an uppercase one.
    func test_a_listed_device_matches_the_one_a_plan_waits_for_whatever_its_case() async throws {
        let pad = "0000XXXX-XXXXXXXXXXXXXX02"
        for (planned, listed) in [(pad, pad.lowercased()), (pad.lowercased(), pad)] {
            let cli = try fakeCLI(quick: F.planLine([F.app("example", targets: [
                F.target("Example iPad", udid: planned, waiting: F.notConnected("Example iPad")),
            ])]))
            let (store, _) = try makeStore(cli)
            await store.checkIfDue()

            await store.deviceSetChanged(listed: [listed])

            XCTAssertEqual(cli.argv(), Self.twice, "plan \(planned), listing \(listed)")
        }
    }

    /// A device re-read is no reason to drop Check for updates now's line:
    /// it names no device.
    func test_a_device_re_read_keeps_check_nows_line() async throws {
        let cli = try fakeCLI(quick: waitingPlan)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        await store.deviceSetChanged(listed: [F.phone])
        await store.checkNow()
        XCTAssertNotNil(store.checkResult, "premise: the check landed a line")

        await store.deviceSetChanged(listed: [F.phone, F.pad])

        XCTAssertEqual(cli.argv().count, 3, "premise: the device re-read ran")
        XCTAssertNotNil(store.checkResult)
    }

    /// The iPad an update waits for, listed, unplugged and plugged in
    /// again: listed again, it reads the plan again, once the 10 minutes
    /// allow.
    func test_a_device_unplugged_and_plugged_in_again_reads_the_plan_again() async throws {
        let cli = try fakeCLI(quick: waitingPlan)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv(), Self.twice, "premise: listed, it reads the plan")

        await store.deviceSetChanged(listed: [F.phone])
        clock.now += AppUpdatesStore.deviceRecheckInterval + 1
        await store.deviceSetChanged(listed: [F.phone, F.pad])

        XCTAssertEqual(cli.argv(), Self.twice + Self.once, "plugged in again: read again")
    }

    /// At most once every 10 minutes. A device listed inside them is read
    /// once they're up, so a device plugged back in soon after a read is
    /// still noticed.
    func test_device_listings_read_the_plan_at_most_once_every_ten_minutes() async throws {
        XCTAssertEqual(AppUpdatesStore.deviceRecheckInterval, 10 * 60)
        let cli = try fakeCLI(quick: waitingPlan)
        let (store, _) = try makeStore(cli)
        store.deviceRecheckTick = .milliseconds(20)
        await store.checkIfDue()
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv().count, 2, "premise: the first listing with the iPad reads it")

        clock.now += 5 * 60
        await store.deviceSetChanged(listed: [F.phone])
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(cli.argv().count, 2, "not within the 10 minutes")

        clock.now += 5 * 60
        await eventually { cli.argv().count == 3 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(cli.argv().count, 3, "the plug-in inside them, read once")

        await store.deviceSetChanged(listed: [F.phone])
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv().count, 3, "and that one counts as the last")
    }

    /// A `graft` whose quick plan prints `quick` once `go` exists, so a
    /// test can act while a check runs. It gives up after 10 seconds.
    private func heldQuickCLI(_ quick: String, until go: URL) throws -> ScriptCLI {
        try ScriptCLI("""
        case "$*" in
        *--quick*)
        i=0
        while [ ! -e '\(go.path)' ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done
        cat <<'EOF'
        \(quick)
        EOF
        ;;
        esac
        """, test: self)
    }

    /// A listing while the launch's check runs is kept, and the plan the
    /// check lands is held up against it: waiting for the listed iPad, it's
    /// read once more. That read lands still waiting for it, against the
    /// same listing: nothing more, past the 10 minutes too.
    func test_a_listing_during_a_check_reads_the_plan_it_lands_again_once() async throws {
        let go = temporaryURL("update-devices-go")
        let cli = try heldQuickCLI(waitingPlan, until: go)
        let (store, _) = try makeStore(cli)
        store.deviceRecheckTick = .milliseconds(20)

        let launch = Task { await store.checkIfDue() }
        await eventually({ store.isChecking }, "premise: the launch's check runs")
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await launch.value
        XCTAssertEqual(cli.argv(), Self.twice, "the landed plan waits for the listed iPad: read once more")

        clock.now += AppUpdatesStore.deviceRecheckInterval + 1
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(cli.argv(), Self.twice, "the read's own landing reads nothing more")
        XCTAssertFalse(store.isChecking)
    }

    /// The same, but the plan that lands waits for no device: nothing more
    /// runs.
    func test_a_listing_during_a_check_reads_nothing_more_when_the_plan_waits_for_none() async throws {
        let go = temporaryURL("update-devices-go")
        let cli = try heldQuickCLI(F.planLine([F.app("example", to: "2.0")]), until: go)
        let (store, _) = try makeStore(cli)

        let launch = Task { await store.checkIfDue() }
        await eventually({ store.isChecking }, "premise: the launch's check runs")
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await launch.value
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(cli.argv(), Self.once)
    }

    /// A listing before any check, then the launch's plan, from a CLI whose
    /// own usbmux lookup missed the listed iPad: it waits for it, and is
    /// read once more as it lands.
    func test_a_listing_before_the_launch_check_reads_the_plan_it_lands_again() async throws {
        let cli = try fakeCLI(quick: waitingPlan)
        let (store, _) = try makeStore(cli)
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv(), [], "no plan to read yet")

        await store.checkIfDue()

        XCTAssertEqual(cli.argv(), Self.twice)
    }

    /// A check of every app waiting to run when the plan lands waiting for
    /// a listed device stands in for the read: one more plan, not two.
    func test_a_check_of_every_app_waiting_to_run_stands_in_for_the_read() async throws {
        let go = temporaryURL("update-devices-go")
        let cli = try heldQuickCLI(waitingPlan, until: go)
        let (store, _) = try makeStore(cli)

        let launch = Task { await store.checkIfDue() }
        await eventually({ store.isChecking }, "premise: the launch's check runs")
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        // A tweak update ended meanwhile: a check of every app waits for this one.
        await store.recheck(apps: nil)
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await launch.value
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(cli.argv(), Self.twice)
    }

    /// A listing while the busy slot is held, with no check running, waits
    /// for the slot as any check does (`PendingCheck`), then reads the plan.
    func test_a_listing_while_the_slot_is_held_reads_the_plan_once_it_frees() async throws {
        let cli = try fakeCLI(quick: waitingPlan)
        let (store, config) = try makeStore(cli)
        await store.checkIfDue()
        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]))

        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv(), Self.once, "it waits")

        config.endUpdate()
        await store.slotFreed()
        XCTAssertEqual(cli.argv(), Self.twice)
    }

    /// A re-read that fails reads no plan, so it says nothing about the
    /// device it was for: the next listing of that device, once the 10
    /// minutes allow, reads the plan again.
    func test_a_failed_re_read_is_tried_again_at_the_next_listing() async throws {
        let marker = temporaryURL("update-reread-fails")
        let cli = try fakeCLI(quick: waitingPlan, failIf: marker)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        FileManager.default.createFile(atPath: marker.path, contents: nil)
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv(), Self.twice, "premise: the listing read the plan again, and that failed")

        try FileManager.default.removeItem(at: marker)
        clock.now += AppUpdatesStore.deviceRecheckInterval + 1
        await store.deviceSetChanged(listed: [F.phone, F.pad])

        XCTAssertEqual(cli.argv(), Self.twice + Self.once, "the same listing reads it again")
    }

    /// The same failed re-read, and no listing after it: the window passes
    /// one only when the devices change, so an iPad that stays plugged in
    /// lists nothing more. The plan is read again once the 10 minutes are
    /// up, and only once: that read still waits for the iPad.
    func test_a_failed_re_read_is_tried_again_once_the_ten_minutes_are_up() async throws {
        let marker = temporaryURL("update-reread-fails")
        let cli = try fakeCLI(quick: waitingPlan, failIf: marker)
        let (store, _) = try makeStore(cli)
        store.deviceRecheckTick = .milliseconds(20)
        await store.checkIfDue()
        FileManager.default.createFile(atPath: marker.path, contents: nil)
        await store.deviceSetChanged(listed: [F.phone, F.pad])
        XCTAssertEqual(cli.argv(), Self.twice, "premise: the listing read the plan again, and that failed")

        try FileManager.default.removeItem(at: marker)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(cli.argv().count, 2, "not within the 10 minutes")

        clock.now += AppUpdatesStore.deviceRecheckInterval + 1
        await eventually({ cli.argv().count == 3 }, "the failed re-read, tried again")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(cli.argv(), Self.twice + Self.once, "read again once")
    }

    /// A plan from a run that then failed isn't kept, and doesn't count as
    /// the day's check.
    func test_a_check_that_exits_with_an_error_keeps_nothing_it_printed() async throws {
        let cli = try ScriptCLI("""
        echo '\(F.planLine([F.app("example")]))'
        exit 1
        """, test: self)
        let (store, _) = try makeStore(cli)

        await store.checkIfDue()
        XCTAssertTrue(store.plans.isEmpty, "a failed check shows nothing")

        await store.checkIfDue()
        XCTAssertEqual(cli.argv().count, 2, "and the next one tries again")
    }

    func test_a_recheck_reads_the_plan_again_for_those_apps_only() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example", to: "2.0")]))
        let (store, _) = try makeStore(cli)

        await store.recheck(apps: ["example"])

        XCTAssertEqual(cli.argv(), ["--json --update example --plan --quick"])
        XCTAssertEqual(store.plans["example"]?.store.to, "2.0")
    }

    // MARK: A change to an app's config (hands-on of 2.3)

    /// The list as `--list` read it before an edit: example held at 1.2.0,
    /// bravo and charlie as `appLine` makes them.
    private let before = [F.appRecord("bravo"), F.appRecord("charlie"),
                          F.appRecord("example", with: ["preferred_version": "1.2.0"])]

    /// Releasing a hold in Edit App… left "Update available" on the pane and
    /// "Update All (3)" in the sidebar while the CLI had nothing to do: an
    /// app's config changed and its plan wasn't read again. Now it is, for
    /// that app alone.
    func test_a_change_to_an_apps_config_reads_its_plan_again() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example", install: false, nothingToDo: true)]))
        let (store, _) = try makeStore(cli)
        var after = before
        after[2] = F.appRecord("example", with: ["preferred_version": "latest"])

        await store.configChanged(from: before, to: after)

        XCTAssertEqual(cli.argv(), ["--json --update example --plan --quick"])
        XCTAssertEqual(store.plans["example"]?.hasUpdate, false)
    }

    /// Each thing an app's plan is worked out from: its version or hold,
    /// tweaks, delivery, LiveContainer pin, signing, cyan options, bundle id
    /// and App Store country.
    func test_every_input_of_an_apps_plan_counts_as_a_change() async throws {
        let changes: [String: Any] = [
            "preferred_version": "2.0", "tweaks": ["example.deb"], "delivery": "sideload",
            "lc_bundle_id": "com.example.livecontainer", "auto_profile": true,
            "profile_override": "profiles/example.mobileprovision", "display_name": "Example+",
            "keep_bundle_id": false, "strip_extensions": true, "strip_supported_devices": false,
            "compression_level": 9, "bundle_id": "com.example.other", "store_country": "gb",
            "account": "free",
        ]
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]))
        let (store, _) = try makeStore(cli)
        let was = F.appRecord("example")

        for (key, value) in changes.sorted(by: { $0.key < $1.key }) {
            await store.configChanged(from: [was], to: [F.appRecord("example", with: [key: value])])
            XCTAssertEqual(cli.argv().last, "--json --update example --plan --quick", "\(key) changed")
        }
        XCTAssertEqual(cli.argv().count, changes.count)
    }

    /// Several apps changed by one reload (a change outside the app, read
    /// when the list was read again): one check, naming each of them, and
    /// none of the apps that didn't change.
    func test_several_apps_changed_at_once_are_one_check() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("bravo"), F.app("example")]))
        let (store, _) = try makeStore(cli)
        var after = before
        after[0] = F.appRecord("bravo", with: ["compression_level": 9])
        after[2] = F.appRecord("example", with: ["preferred_version": "latest"])

        await store.configChanged(from: before, to: after)

        XCTAssertEqual(cli.argv(), ["--json --update bravo example --plan --quick"])
    }

    /// A reload that changes nothing about an app reads no plan: after a
    /// build, a delivery state refresh, a hold that was already there. Nor
    /// does one that changes only what isn't config: whether its profile
    /// needs Developer Mode, which a build's own profile changes, and the
    /// build's end reads that app's plan already.
    func test_a_reload_that_changes_no_apps_config_reads_no_plan() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]))
        let (store, _) = try makeStore(cli)

        await store.configChanged(from: before, to: before)
        var after = before
        after[2] = F.appRecord("example", with: ["preferred_version": "1.2.0", "needs_developer_mode": true])
        await store.configChanged(from: before, to: after)

        XCTAssertEqual(cli.argv(), [])
    }

    /// An app added is checked; an app removed drops what was found for it,
    /// so a later app of the same name doesn't show it.
    func test_an_app_added_is_checked_and_one_removed_drops_its_result() async throws {
        // Every app for the daily check; the app named for a recheck.
        let cli = try ScriptCLI("""
        case "$*" in
        *--all*)
        cat <<'EOF'
        \(F.planLine([F.app("bravo"), F.app("charlie"), F.app("example")]))
        EOF
        ;;
        *)
        cat <<'EOF'
        \(F.planLine([F.app("delta")]))
        EOF
        ;;
        esac
        """, test: self)
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()
        XCTAssertNotNil(store.plans["charlie"], "premise")

        await store.configChanged(from: before, to: [before[0], F.appRecord("delta"), before[2]])

        XCTAssertEqual(cli.argv(), ["--json --update --all --plan --quick", "--json --update delta --plan --quick"])
        XCTAssertNotNil(store.plans["delta"])
        XCTAssertNil(store.plans["charlie"])
        XCTAssertNotNil(store.plans["example"], "an app that didn't change keeps its result")
    }

    /// A `graft` that refuses a plan naming charlie, as the CLI refuses one
    /// naming an app it doesn't know (`update_plan`), and answers example's.
    private func refusingCharlie() throws -> ScriptCLI {
        try ScriptCLI("""
        case "$*" in
        *charlie*) echo "graft: no app named charlie" >&2; exit 2 ;;
        *--quick*)
        cat <<'EOF'
        \(F.planLine([F.app("example", to: "2.0")]))
        EOF
        ;;
        esac
        """, test: self)
    }

    /// An app removed while a check of it waits for the slot (2.3.1
    /// review): the CLI refuses the whole plan over the one it doesn't
    /// know, and the quick plan is quiet, so the other apps' badges stayed
    /// as they were. The removed app leaves the waiting check; the rest of
    /// it still runs.
    func test_an_app_removed_while_its_check_waits_leaves_that_check() async throws {
        let cli = try refusingCharlie()
        let (store, config) = try makeStore(cli)
        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]))
        await store.recheck(apps: ["charlie", "example"])
        XCTAssertEqual(cli.argv(), [], "premise: it waits")

        await store.configChanged(from: before, to: [before[0], before[2]])
        config.endUpdate()
        await store.slotFreed()

        XCTAssertEqual(cli.argv(), ["--json --update example --plan --quick"])
        XCTAssertEqual(store.plans["example"]?.store.to, "2.0")
    }

    /// A waiting check of removed apps alone is dropped: nothing is left
    /// for it to ask about.
    func test_a_waiting_check_of_removed_apps_alone_is_dropped() async throws {
        let cli = try refusingCharlie()
        let (store, config) = try makeStore(cli)
        XCTAssertTrue(config.beginUpdate(apps: ["bravo"]))
        await store.checkNow(apps: ["charlie"])

        await store.configChanged(from: before, to: [before[0], before[2]])
        config.endUpdate()
        await store.slotFreed()

        XCTAssertEqual(cli.argv(), [])
    }

    /// With "Check my apps for updates" off, a change to an app's config
    /// sends nothing (spec §11.4): only a check by hand does.
    func test_with_the_switch_off_a_change_to_an_apps_config_reads_no_plan() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example", to: "2.0")]))
        let defaults = try throwawayDefaults()
        defaults.set(false, forKey: AppUpdatesStore.Key.check)
        let (store, _) = try makeStore(cli, defaults: defaults)
        await store.checkNow()
        let found = store.plans
        var after = before
        after[2] = F.appRecord("example", with: ["preferred_version": "latest"])

        await store.configChanged(from: before, to: after)

        XCTAssertEqual(cli.argv(), ["--json --update --all --plan --quick"], "nothing but the check by hand")
        XCTAssertEqual(store.plans, found)
    }

    // MARK: Stop updating on a device (spec §11.3, devices that are gone)

    /// Stop updating drops that device for that app, then reads that app's
    /// plan again.
    func test_stop_updating_drops_that_device_then_plans_that_app_again() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]))
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()

        await store.dropTarget(app: "example", udid: F.pad)

        XCTAssertEqual(cli.argv(), [
            "--json --update --all --plan --quick",
            "--json \(CLIContract.Flag.dropUpdateTarget) example --device \(F.pad)",
            "--json --update example --plan --quick",
        ])
        XCTAssertNil(store.dropFailure)
        XCTAssertNil(store.dropping)
    }

    /// A refusal ("example isn't on that device") is said, and nothing is
    /// planned again.
    func test_a_refused_stop_updating_says_why() async throws {
        let cli = try fakeCLI(quick: F.planLine([F.app("example")]), runExit: 2,
                              runFirst: "echo \"error: example isn't on that device\" >&2")
        let (store, _) = try makeStore(cli)
        await store.checkIfDue()

        await store.dropTarget(app: "example", udid: F.pad)

        XCTAssertEqual(store.dropFailure?.app, "example")
        XCTAssertTrue(store.dropFailure?.message.contains("isn't on that device") == true,
                      store.dropFailure?.message ?? "nil")
        XCTAssertEqual(cli.argv().count, 2, "no plan after a refusal")
    }

    /// Not while an update runs: its plan is already made.
    func test_stop_updating_waits_for_no_update() async throws {
        let go = temporaryURL("drop-go")
        let cli = try fakeCLI(run: F.end(ok: true, updated: ["example"]),
                              runFirst: "case \"$*\" in *--update*) while [ ! -e '\(go.path)' ]; do /bin/sleep 0.05; done ;; esac")
        let (store, _) = try makeStore(cli)
        store.start(apps: ["example"], withAffected: false, plan: nil)

        await store.dropTarget(app: "example", udid: F.pad)

        XCTAssertFalse(cli.argv().contains { $0.contains(CLIContract.Flag.dropUpdateTarget) })
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await eventually { store.lastFinished != nil }
    }

    /// From the confirmation, Stop updating reads its full plan again.
    func test_stop_updating_in_the_confirmation_reads_its_full_plan_again() async throws {
        let cli = try fakeCLI(full: F.planLine([F.app("example", readiness: "checked")], quick: false))
        let (store, _) = try makeStore(cli)
        store.openConfirmation(apps: ["example", "bravo"])
        await eventually { store.confirmation?.plan != nil }

        await store.dropTarget(app: "example", udid: F.pad)

        XCTAssertEqual(cli.argv(), [
            "--json --update example bravo --plan",
            "--json \(CLIContract.Flag.dropUpdateTarget) example --device \(F.pad)",
            "--json --update example bravo --plan",
        ])
        XCTAssertNotNil(store.confirmation?.plan)
        XCTAssertEqual(store.sheet, .confirm)
    }

    // MARK: The confirmation

    func test_the_confirmation_runs_the_full_plan_and_its_button_waits_for_it() async throws {
        let full = F.planLine([F.app("example", to: "2.0", readiness: "checked"),
                               F.app("bravo", blocked: "Example iPad isn't connected", readiness: "checked")],
                              quick: false)
        let cli = try fakeCLI(full: full)
        let (store, _) = try makeStore(cli)

        store.openConfirmation(apps: ["example", "bravo"])

        XCTAssertEqual(store.sheet, .confirm)
        XCTAssertEqual(store.confirmation?.isLoading, true, "the button waits for the full plan")
        await eventually { store.confirmation?.plan != nil }
        XCTAssertEqual(cli.argv(), ["--json --update example bravo --plan"])
        XCTAssertEqual(store.confirmation?.runnable, ["example"])
        XCTAssertEqual(store.plans["bravo"]?.blockedReason, "Example iPad isn't connected",
                       "the full plan is better news than the quick one")
    }

    func test_update_runs_the_ready_apps_with_affected_only_when_asked() async throws {
        let full = F.planLine([F.app("example", tweaks: [F.tweak("a.deb", also: ["bravo"])], readiness: "checked")],
                              quick: false)
        let cli = try fakeCLI(full: full, run: F.end(ok: true, updated: ["example", "bravo"]))
        let (store, _) = try makeStore(cli)
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }
        XCTAssertEqual(store.confirmation?.alsoInstall, false, "off by default")

        store.setAlsoInstall(true)
        XCTAssertTrue(store.confirm())

        XCTAssertEqual(store.sheet, .progress)
        await eventually { store.progress?.end != nil }
        XCTAssertTrue(cli.argv().contains("--json --update example --with-affected"))
    }

    // MARK: A tweak update that needs the person's OK (2.3.1 A1)

    private func unverified(_ filename: String = "a.deb") -> [String: Any] {
        F.tweak(filename, name: "A Tweak", verified: false, reason: "source unknown: https://repo.example.com")
    }

    func test_an_unconfirmed_tweak_runs_only_once_its_source_is_trusted() async throws {
        let full = F.planLine([F.app("example", tweaks: [unverified()], install: false, readiness: "checked")],
                              quick: false)
        let cli = try fakeCLI(full: full, run: F.end(ok: true, updated: ["example"]))
        let (store, _) = try makeStore(cli)
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }

        XCTAssertEqual(store.confirmation?.trusted, [], "off by default")
        XCTAssertEqual(store.confirmation?.runnable, [], "nothing runs without the person's OK")
        XCTAssertEqual(store.confirmation.map(AppUpdatesSheet.confirmTitle), "Done")

        store.setTrusted("a.deb", true)
        XCTAssertEqual(store.confirmation?.runnable, ["example"])
        XCTAssertEqual(store.confirmation.map(AppUpdatesSheet.confirmTitle), "Update")
        XCTAssertTrue(store.confirm())

        await eventually { store.progress?.end != nil }
        XCTAssertTrue(cli.argv().contains("--json --update example --trust-tweak \(F.key("a.deb"))"),
                      "the key of the update the sheet showed, not the bare file: \(cli.argv())")
    }

    func test_a_trust_taken_back_runs_nothing() async throws {
        let full = F.planLine([F.app("example", tweaks: [unverified()], install: false, readiness: "checked")],
                              quick: false)
        let cli = try fakeCLI(full: full)
        let (store, _) = try makeStore(cli)
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }

        store.setTrusted("a.deb", true)
        store.setTrusted("a.deb", false)

        XCTAssertEqual(store.confirmation?.runnable, [])
        XCTAssertFalse(store.confirm())
        XCTAssertFalse(cli.argv().contains { !$0.contains("--plan") }, "no run")
    }

    func test_beside_a_verified_change_an_untrusted_tweak_is_left_out_of_the_run() async throws {
        let full = F.planLine([F.app("example", to: "2.0", tweaks: [unverified()], readiness: "checked")],
                              quick: false)
        let cli = try fakeCLI(full: full, run: F.end(ok: true, updated: ["example"]))
        let (store, _) = try makeStore(cli)
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }

        XCTAssertEqual(store.confirmation?.runnable, ["example"], "the App Store version still runs")
        XCTAssertTrue(store.confirm())

        await eventually { store.progress?.end != nil }
        let runs = cli.argv().filter { !$0.contains("--plan") }
        XCTAssertEqual(runs, ["--json --update example"], "no --trust-tweak: the CLI leaves the tweak out")
    }

    func test_one_trust_covers_a_tweak_two_apps_share() async throws {
        let full = F.planLine([F.app("example", tweaks: [unverified()], install: false, readiness: "checked"),
                               F.app("bravo", tweaks: [unverified()], install: false, readiness: "checked")],
                              quick: false)
        let cli = try fakeCLI(full: full)
        let (store, _) = try makeStore(cli)
        store.openConfirmation(apps: ["example", "bravo"])
        await eventually { store.confirmation?.plan != nil }

        store.setTrusted("a.deb", true)

        XCTAssertEqual(store.confirmation?.runnable, ["example", "bravo"])
        XCTAssertEqual(store.confirmation?.trustedKeys, [F.key("a.deb")], "one key, for the one tweak")
        XCTAssertEqual(AppUpdatesStore.runArguments(apps: ["example", "bravo"], withAffected: false,
                                                    trusted: [F.key("b.deb"), F.key("a.deb")]),
                       ["--json", "--update", "example", "bravo",
                        "--trust-tweak", F.key("a.deb"), "--trust-tweak", F.key("b.deb")])
    }

    /// A tweak the CLI gave no `confirm_key` can't be confirmed: there's
    /// nothing to bind the yes to.
    func test_an_unconfirmed_tweak_without_a_key_never_runs() async throws {
        var tweak = unverified()
        tweak["confirm_key"] = NSNull()
        let full = F.planLine([F.app("example", tweaks: [tweak], install: false, readiness: "checked")],
                              quick: false)
        let cli = try fakeCLI(full: full)
        let (store, _) = try makeStore(cli)
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }

        store.setTrusted("a.deb", true)

        XCTAssertEqual(store.confirmation?.runnable, [])
        XCTAssertEqual(store.confirmation?.trustedKeys, [])
    }

    /// The confirmation turns into the progress in place: one sheet id for
    /// both, so `.sheet(item:)` doesn't close it and open another (review S7).
    func test_the_sheet_keeps_its_id_from_the_confirmation_to_the_progress() {
        XCTAssertEqual(AppUpdatesStore.Sheet.confirm.id, AppUpdatesStore.Sheet.progress.id)
        XCTAssertNotEqual(AppUpdatesStore.Sheet.confirm, AppUpdatesStore.Sheet.progress)
    }

    func test_cancel_runs_nothing() async throws {
        let cli = try fakeCLI(full: F.planLine([F.app("example", readiness: "checked")], quick: false))
        let (store, config) = try makeStore(cli)
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }

        store.cancelConfirmation()

        XCTAssertNil(store.sheet)
        XCTAssertNil(config.busy)
        XCTAssertEqual(cli.argv(), ["--json --update example --plan"])
    }

    func test_a_plan_that_failed_says_so_and_offers_no_update() async throws {
        let cli = try fakeCLI(fullExit: 1)
        let (store, _) = try makeStore(cli)

        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.failure != nil }

        XCTAssertFalse(store.confirm())
        XCTAssertNil(store.progress)
    }

    /// A full plan that failed offers Done (review part 2, #5), and Done
    /// closes the sheet rather than doing nothing.
    func test_done_after_a_failed_plan_closes_the_sheet() async throws {
        let cli = try fakeCLI(fullExit: 1)
        let (store, _) = try makeStore(cli)
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.failure != nil }
        let confirmation = try XCTUnwrap(store.confirmation)
        XCTAssertEqual(AppUpdatesSheet.confirmTitle(confirmation), AppUpdateText.done, "premise: the button is Done")

        XCTAssertFalse(store.confirm())

        XCTAssertNil(store.sheet)
        XCTAssertNil(store.confirmation)
        XCTAssertEqual(cli.argv(), ["--json --update example --plan"], "nothing ran")
    }

    /// An app's own get, drop or tweak update doesn't hold the busy slot,
    /// and an update of it waits for it, as its pane's button does (review
    /// part 2, #2): the confirmation's Update says why, and nothing runs.
    func test_update_waits_for_an_apps_own_get_or_tweak_update() async throws {
        let cli = try fakeCLI(full: F.planLine([F.app("example", to: "2.0", readiness: "checked")], quick: false),
                              run: F.end(ok: true, updated: ["example"]))
        let (store, config) = try makeStore(cli)
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }
        let getting = "Example+ is downloading from the App Store — wait for it to finish"

        store.setAppWork(["example": getting])

        XCTAssertEqual(store.waitsFor(["bravo", "example"]), getting)
        XCTAssertNil(store.waitsFor(["bravo"]))
        XCTAssertFalse(store.confirm())
        XCTAssertEqual(store.confirmation?.refusal, getting)
        XCTAssertFalse(store.start(apps: ["example"], withAffected: false, plan: nil))
        XCTAssertNil(config.busy)
        XCTAssertEqual(cli.argv(), ["--json --update example --plan"], "no run")

        store.setAppWork([:])
        XCTAssertTrue(store.confirm(), "once it's done, Update runs")
        await eventually { store.lastFinished != nil }
    }

    /// An update of an app open with JIT waits, before any other reason
    /// (review S6): its install would close the app.
    func test_update_waits_while_its_app_is_open_with_jit() async throws {
        let cli = try fakeCLI(full: F.planLine([F.app("example", to: "2.0", readiness: "checked")], quick: false),
                              run: F.end(ok: true, updated: ["example"]))
        let (store, config) = try makeStore(cli)
        let session = try ScriptCLI(#"""
            trap 'kill $! 2>/dev/null; exit 143' TERM
            echo '{"type":"jit-waiting","for":"request"}'
            /bin/sleep 30 & wait $!
            """#, test: self)
        let jit = JITStore(runner: session.runner, hold: hold, stopGrace: 1)
        store.jit = jit
        XCTAssertNil(store.waitsFor(["example"]), "premise: nothing waits before it opens")
        jit.start(app: "example", appName: "Example+", device: try JITStoreTests.device(), livecontainer: false)
        let opening = "Graft is opening Example+ with JIT. Stop it first; an install would close it."

        store.setAppWork(["example": "Example+ is downloading from the App Store — wait for it to finish"])

        XCTAssertEqual(store.waitsFor(["bravo", "example"]), opening)
        XCTAssertNil(store.waitsFor(["bravo"]))
        XCTAssertFalse(store.start(apps: ["example"], withAffected: false, plan: nil))
        XCTAssertNil(config.busy)
        jit.quitStop()
        await jit.waitForEnd()
        XCTAssertEqual(store.waitsFor(["example"]), "Example+ is downloading from the App Store — wait for it to finish",
                       "once it's over, the app's own work")
    }

    /// What each app is doing, from the window's stores: its get or drop,
    /// and an update of a tweak it uses.
    func test_an_apps_own_work_is_its_get_its_drop_or_a_tweak_it_uses() {
        let apps = [F.appRecord("example"), F.appRecord("bravo", tweaks: ["a.deb"]),
                    F.appRecord("charlie", tweaks: ["b.deb"]), F.appRecord("delta")]
        let names = ["example": "Example+", "bravo": "Bravo+", "charlie": "Charlie+", "delta": "Delta+"]

        XCTAssertEqual(
            AppUpdatesStore.appWork(apps: apps, staging: ["example": .getting, "delta": .providing],
                                    updatingTweak: "a.deb", names: names),
            ["example": "Example+ is downloading from the App Store — wait for it to finish",
             "bravo": "A tweak Bravo+ uses is updating — wait for it to finish",
             "delta": "Delta+ is staging an IPA — wait for it to finish"]
        )
        XCTAssertEqual(AppUpdatesStore.appWork(apps: apps, staging: [:], updatingTweak: nil, names: names), [:])
    }

    // MARK: The run

    func test_an_update_holds_the_slot_and_the_quit_until_it_ends_then_reads_the_plan_again() async throws {
        let go = temporaryURL("update-go")
        let cli = try fakeCLI(run: F.end(ok: true, updated: ["example"]),
                              runFirst: "while [ ! -e '\(go.path)' ]; do /bin/sleep 0.05; done")
        let (store, config) = try makeStore(cli)

        XCTAssertTrue(store.start(apps: ["example"], withAffected: false, plan: nil))

        XCTAssertEqual(config.busy, .updating(["example"]))
        XCTAssertEqual(hold.reasons, [TerminationHold.updatingApps], "held from the start, with the slot")
        XCTAssertFalse(store.start(apps: ["bravo"], withAffected: false, plan: nil), "one at a time")
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await eventually { config.busy == nil && store.lastFinished != nil }
        XCTAssertEqual(hold.reasons, [])
        XCTAssertEqual(store.progress?.end?.ok, true)
        XCTAssertEqual(store.lastFinished?.apps, ["example"])
        await eventually { cli.argv().contains("--json --update --all --plan --quick") }
    }

    /// A download's end names the version it staged, which can differ from
    /// the planned one: it is a success when the CLI said it staged a file
    /// (`ipa-provided`), and a failure, with its error, when it didn't.
    func test_a_download_ends_as_a_check_by_what_the_cli_staged_not_by_its_version() async throws {
        let provided = #"{"type":"ipa-provided","app":"example","bundle_id":"com.example.app","version":"4.2.1","filename":"com.example.app_4.2.1.ipa","path":"/c/x.ipa","size_bytes":1}"#
        let lines = [
            F.planLine([F.app("example", displayName: "Photos", to: "4.2"), F.app("bravo", displayName: "Maps", to: "1.0")],
                       quick: false),
            F.step("example", "get", "start", "4.2"),
            provided,
            F.step("example", "get", "end", "4.2.1"),
            F.step("example", "build", "skipped", "nothing newer"),
            F.appEnd("example", ok: true, done: ["get"], targets: [F.targetEnd(ok: true)]),
            F.step("bravo", "get", "start", "1.0"),
            F.step("bravo", "get", "end", "your Apple ID doesn't have this app"),
            F.appEnd("bravo", ok: false, left: ["get", "build"], error: "your Apple ID doesn't have this app"),
            F.end(ok: false, updated: ["example"], failed: ["bravo"]),
        ].joined(separator: "\n")
        let (store, _) = try makeStore(try fakeCLI(run: lines, runExit: 1))
        let plan = F.record([F.app("example", displayName: "Photos", to: "4.2"), F.app("bravo", displayName: "Maps", to: "1.0")])

        store.start(apps: ["example", "bravo"], withAffected: false, plan: plan)
        await eventually { store.lastFinished != nil }

        let texts = store.log.lines.map(\.text)
        XCTAssertTrue(texts.contains("✓ Photos: Downloading 4.2 from the App Store"), "\(texts)")
        XCTAssertTrue(texts.contains(
            "✗ Maps: Downloading 1.0 from the App Store: your Apple ID doesn't have this app"), "\(texts)")
        XCTAssertFalse(texts.contains { $0.contains("4.2.1") }, "the staged version is no error: \(texts)")
    }

    func test_the_rows_follow_the_run_and_end_with_each_apps_result() async throws {
        let lines = [
            F.planLine([F.app("example"), F.app("bravo")], quick: false),
            F.step(nil, "tweaks", "skipped", "no tweak updates"),
            F.step("example", "get", "skipped", "nothing newer"),
            F.step("example", "build", "start", "Example iPhone"),
            #"{"type":"stage","name":"lc-push","status":"start","transport":"usb"}"#,
            F.step("example", "build", "end"),
            F.appEnd("example", ok: true, done: ["build"], targets: [F.targetEnd(ok: true)]),
            F.step("bravo", "get", "start", "5.1"),
            F.step("bravo", "get", "end", "received error: something went wrong"),
            F.appEnd("bravo", ok: false, left: ["get", "build"], error: "received error: something went wrong"),
            F.end(ok: false, updated: ["example"], failed: ["bravo"]),
        ].joined(separator: "\n")
        let cli = try fakeCLI(run: lines, runExit: 1)
        let (store, _) = try makeStore(cli)
        let plan = F.record([F.app("example", displayName: "Example+"), F.app("bravo")])

        store.start(apps: ["example", "bravo"], withAffected: false, plan: plan)
        await eventually {
            store.progress?.end != nil && store.progress?.rows.allSatisfy { $0.result != nil } == true
        }

        let rows = try XCTUnwrap(store.progress?.rows)
        XCTAssertEqual(rows.map(\.phase), [.done, .failed])
        guard rows.count == 2 else { return }
        XCTAssertEqual(rows[0].title, "Example+")
        let phone = try XCTUnwrap(rows[0].targets.first)
        XCTAssertEqual(AppUpdateText.targetResultLine(try XCTUnwrap(phone.result), deviceName: phone.deviceName,
                                                      liveContainer: phone.liveContainer),
                       "Open LiveContainer on Example iPhone to import it")
        XCTAssertEqual(store.progress?.unfinished, ["bravo"])
        await eventually({ store.log.lines.contains { $0.text.contains("Example+: Building") } }, "the live log, in the sidebar's name and plain words")
    }

    /// The run passes each build's own events through, its `build-start`
    /// among them: once for the build, and again for each later device's
    /// install. The update's step line before each has already said it in
    /// plain words, so the log doesn't say it again in the CLI's: never "→
    /// build start: example (livecontainer)", config.yaml's key and the raw
    /// step, which the 2.4 screenshot round found on the second device.
    func test_the_live_log_says_each_devices_build_once_in_plain_words() async throws {
        let buildStart = #"{"type":"build-start","app":"example","bundle_id":"com.example.app","delivery":"livecontainer"}"#
        let push = #"{"type":"stage","name":"lc-push","status":"start","transport":"usb"}"#
        func buildEnd(_ elapsed: Double) -> String {
            #"{"type":"build-end","app":"example","ok":true,"stopped":false,"error":null,"elapsed_seconds":\#(elapsed)}"#
        }
        let targets = [F.target("Example iPhone"), F.target("Example iPad", udid: F.pad)]
        let lines = [
            F.planLine([F.app("example", displayName: "Example+", to: "2.0", targets: targets)], quick: false),
            F.step("example", "build", "start", "Example iPhone"),
            buildStart,
            F.step("example", "install", "start", udid: F.phone, device: "Example iPhone"),
            push,
            F.step("example", "install", "end", udid: F.phone, device: "Example iPhone"),
            buildEnd(48.2),
            F.step("example", "build", "end"),
            F.step("example", "install", "start", udid: F.pad, device: "Example iPad"),
            buildStart,
            push,
            buildEnd(6.1),
            F.step("example", "install", "end", udid: F.pad, device: "Example iPad"),
            F.appEnd("example", ok: true, done: ["build", "install"],
                     targets: [F.targetEnd(ok: true), F.targetEnd(F.pad, device: "Example iPad", ok: true)]),
            F.end(ok: true, updated: ["example"]),
        ].joined(separator: "\n")
        let (store, _) = try makeStore(try fakeCLI(run: lines))
        let plan = F.record([F.app("example", displayName: "Example+", to: "2.0", targets: targets)])

        store.start(apps: ["example"], withAffected: false, plan: plan)
        await eventually { store.lastFinished != nil }

        let texts = store.log.lines.map(\.text)
        // Each step's line turned from → to ✓ where it ended: one line per step.
        XCTAssertEqual(texts.filter { $0.hasPrefix("→") || $0.hasPrefix("✓ Example+") }, [
            "✓ Example+: Building for Example iPhone",
            "✓ Example+: Installing on Example iPhone",
            "→ Sending to LiveContainer",
            "✓ Example+: Installing on Example iPad",
            "→ Sending to LiveContainer",
        ], "\(texts)")
        XCTAssertFalse(texts.contains { $0.contains("build start") || $0.contains("example (") }, "\(texts)")
        XCTAssertEqual(texts.filter { $0.hasPrefix("✓ done") }, ["✓ done in 48.2s", "✓ done in 6.1s"],
                       "each build's end is still said")
    }

    /// The live log is its own object (`UpdateLog`), published in batches:
    /// a streamed line redraws only the sheet's log panel, never the views
    /// that observe the store (the sidebar, each pane's update line).
    func test_the_live_log_is_batched_apart_from_the_store() async throws {
        let lines = (1...50).map { #"{"type":"log","source":"cyan","line":"line \#($0)"}"# }
            + [F.end(ok: true, updated: ["example"])]
        let cli = try fakeCLI(run: lines.joined(separator: "\n"))
        let (store, _) = try makeStore(cli)
        var storeChanges = 0
        var logChanges = 0
        let watching = [store.objectWillChange.sink { storeChanges += 1 },
                        store.log.objectWillChange.sink { logChanges += 1 }]

        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.lastFinished != nil }

        XCTAssertEqual(store.log.lines.filter { $0.text.contains("[cyan] line") }.count, 50, "every line, flushed at the end")
        XCTAssertLessThan(storeChanges, 25, "a log line doesn't change the store")
        XCTAssertLessThan(logChanges, 10, "the lines arrive in batches")
        withExtendedLifetime(watching) {}
    }

    func test_stop_waits_for_the_install_when_the_cli_says_it_is_finishing() async throws {
        let dir = temporaryURL("update-stop")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try (#"{"type":"update-stopping","app":"example","step":"install"}"# + "\n")
            .write(to: dir.appending(path: "stopping"), atomically: true, encoding: .utf8)
        try (F.appEnd("example", ok: true, done: ["build"]) + "\n" + F.end(ok: false, stopped: true, updated: ["example"]) + "\n")
            .write(to: dir.appending(path: "end"), atomically: true, encoding: .utf8)
        let cli = try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        trap "cat '\(dir.path)/stopping'" TERM
        echo '\(F.step("example", "build", "start"))'
        i=0
        while [ $i -lt 50 ]; do /bin/sleep 0.05; i=$((i+1)); done
        cat '\(dir.path)/end'
        """, test: self)
        let (store, _) = try makeStore(cli)
        store.stopGrace = 1

        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.progress?.current == "example" }
        store.stop()

        XCTAssertEqual(store.progress?.stopRequested, true)
        await eventually { store.progress?.stopping != nil }
        XCTAssertEqual(AppUpdateText.stoppingText(store.progress?.stopping), "Finishing the install, then stopping…")
        await eventually({ store.progress?.end != nil }, timeout: 15, "the CLI finished the install, then stopped")
        XCTAssertEqual(store.progress?.end?.stopped, true)
        XCTAssertEqual(store.progress?.rows.first?.phase, .done)
    }

    /// Spec 4.5: Quit Anyway during a deferred install waits for that app's
    /// `update-app-end` (`QuitGuard.finishGrace`). The hold says it is
    /// finishing, in words naming the phone, from `update-stopping` until
    /// that app's `update-app-end`, while the update still holds.
    func test_quit_anyway_during_an_install_waits_for_that_apps_end() async throws {
        let dir = temporaryURL("update-quit")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try (#"{"type":"update-stopping","app":"example","step":"lc-push"}"# + "\n")
            .write(to: dir.appending(path: "stopping"), atomically: true, encoding: .utf8)
        try (F.appEnd("example", ok: true, done: ["build"]) + "\n")
            .write(to: dir.appending(path: "appEnd"), atomically: true, encoding: .utf8)
        try (F.end(ok: false, stopped: true, updated: ["example"]) + "\n")
            .write(to: dir.appending(path: "end"), atomically: true, encoding: .utf8)
        let installed = dir.appending(path: "installed")
        let exited = dir.appending(path: "exit")
        // Each wait gives up after 20 s, so a failing test leaves no stand-in.
        let cli = try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        trap "cat '\(dir.path)/stopping'" TERM
        echo '\(F.step("example", "build", "start"))'
        i=0
        while [ ! -e '\(installed.path)' ] && [ $i -lt 400 ]; do /bin/sleep 0.05; i=$((i+1)); done
        cat '\(dir.path)/appEnd'
        i=0
        while [ ! -e '\(exited.path)' ] && [ $i -lt 400 ]; do /bin/sleep 0.05; i=$((i+1)); done
        cat '\(dir.path)/end'
        """, test: self)
        let (store, _) = try makeStore(cli)
        store.stopGrace = 1
        let plan = F.record([F.app("example", device: "Example iPad")])

        store.start(apps: ["example"], withAffected: false, plan: plan)
        await eventually { store.progress?.current == "example" }
        XCTAssertEqual(hold.finishingNotes, [], "nothing deferred yet")

        hold.stopAll()  // Quit Anyway's stop, which is the update's own

        await eventually { self.hold.finishingNotes == ["Finishing the install on Example iPad, then quitting…"] }
        FileManager.default.createFile(atPath: installed.path, contents: nil)
        await eventually { store.progress?.rows.first?.result != nil }
        XCTAssertEqual(hold.finishingNotes, [], "the install is done: that app's update-app-end")
        XCTAssertEqual(hold.reasons, [TerminationHold.updatingApps], "while the update still holds")

        FileManager.default.createFile(atPath: exited.path, contents: nil)
        await eventually { store.lastFinished != nil }
        XCTAssertEqual(hold.reasons, [])
        XCTAssertEqual(store.progress?.end?.stopped, true)
    }

    func test_try_again_confirms_the_apps_that_did_not_finish() async throws {
        let run = [F.appEnd("example", ok: true),
                   F.appEnd("bravo", ok: false, left: ["build"], error: "cyan exited with code 1"),
                   F.end(ok: false, updated: ["example"], failed: ["bravo"])].joined(separator: "\n")
        let cli = try fakeCLI(full: F.planLine([F.app("bravo", readiness: "checked")], quick: false),
                              run: run, runExit: 1)
        let (store, _) = try makeStore(cli)
        store.start(apps: ["example", "bravo"], withAffected: false, plan: nil)
        await eventually { store.lastFinished != nil }

        store.tryAgain()

        XCTAssertEqual(store.sheet, .confirm, "Update always confirms")
        XCTAssertEqual(store.confirmation?.apps, ["bravo"])
        await eventually { store.confirmation?.plan != nil }
        XCTAssertTrue(cli.argv().contains("--json --update bravo --plan"))
    }

    func test_a_run_that_ends_without_a_summary_says_why() async throws {
        let cli = try fakeCLI(runExit: 1, runFirst: "echo 'error: the delivery log is locked' >&2")
        let (store, _) = try makeStore(cli)

        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.lastFinished != nil }

        XCTAssertEqual(store.progress?.isRunning, false)
        XCTAssertTrue(store.progress?.failure?.contains("The delivery log is locked") == true)
        XCTAssertEqual(store.progress?.unfinished, ["example"])
    }

    /// A run that ends with no word on a row (review part 2, #4): a CLI
    /// that died mid-install leaves that app "Didn't finish", not
    /// "Installing", and the app after it "Not started", not "Waiting".
    func test_rows_a_dead_run_left_mid_step_settle_when_it_ends() async throws {
        let cli = try fakeCLI(runExit: 1, runFirst: """
        echo '\(F.step("example", "build", "start"))'
        echo '\(F.step("example", "install", "start", udid: F.phone, device: "Example iPhone"))'
        echo 'error: the phone went away' >&2
        """)
        let (store, _) = try makeStore(cli)
        let plan = F.record([F.app("example"), F.app("bravo")])

        store.start(apps: ["example", "bravo"], withAffected: false, plan: plan)
        await eventually { store.lastFinished != nil }

        XCTAssertEqual(store.progress?.rows.map(\.phase), [.unfinished, .notStarted])
        XCTAssertEqual(store.progress?.rows.first?.targets.map(\.phase), [.unfinished])
        XCTAssertEqual(AppUpdateText.phaseText(.unfinished), "Didn't finish")
        XCTAssertEqual(store.progress?.rows.first?.targets.first?.canTryAgain, true)
    }

    /// After a Stop that cut a step off with no word on it, the row reads
    /// "Stopped", and the sheet no longer says it is stopping.
    func test_rows_a_stopped_run_left_mid_step_read_stopped_and_the_stop_line_goes() async throws {
        let cli = try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        trap "exit 143" TERM
        echo '\(F.step("example", "build", "start"))'
        i=0
        while [ $i -lt 100 ]; do /bin/sleep 0.05; i=$((i+1)); done
        """, test: self)
        let (store, _) = try makeStore(cli)
        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.progress?.current == "example" }
        XCTAssertEqual(store.progress?.rows.first?.phase, .building, "premise")

        store.stop()
        await eventually { store.lastFinished != nil }

        XCTAssertEqual(store.progress?.rows.first?.phase, .stopped)
        let progress = try XCTUnwrap(store.progress)
        XCTAssertNil(AppUpdatesSheet.stopLine(progress), "no orange Stopping… under Update Finished")
    }

    // MARK: A held kill (spec §11.2)

    /// A stand-in run that defers its Stop: on SIGTERM it counts the TERM
    /// and says `update-stopping` for example's install, then goes on, and
    /// says nothing more for 20 s.
    private func deferringRun() throws -> (cli: ScriptCLI, terms: URL) {
        let dir = temporaryURL("update-held")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try (#"{"type":"update-stopping","app":"example","step":"install"}"# + "\n")
            .write(to: dir.appending(path: "stopping"), atomically: true, encoding: .utf8)
        let terms = dir.appending(path: "terms")
        let cli = try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        trap "echo x >> '\(terms.path)'; cat '\(dir.path)/stopping'" TERM
        echo '\(F.step("example", "build", "start"))'
        i=0
        while [ $i -lt 400 ]; do /bin/sleep 0.05; i=$((i+1)); done
        """, test: self)
        return (cli, terms)
    }

    func test_after_three_minutes_held_force_stop_is_offered_and_ends_the_run_at_once() async throws {
        let (cli, _) = try deferringRun()
        let (store, _) = try makeStore(cli)
        // A grace no test waits out: only Force Stop can end this run in time.
        store.stopGrace = 30
        store.forceStopTick = .milliseconds(20)
        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.progress?.current == "example" }

        store.stop()
        await eventually { store.progress?.heldSince != nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.progress?.offersForceStop, false, "not before three minutes")

        clock.now += AppUpdatesStore.forceStopAfter
        await eventually { store.progress?.offersForceStop == true }
        XCTAssertEqual(AppUpdatesStore.forceStopAfter, 180, "spec §11.2")

        let pressed = Date()
        store.forceStop()
        await eventually { store.lastFinished != nil }
        XCTAssertLessThan(Date().timeIntervalSince(pressed), 3, "at once, not after the install")
        XCTAssertEqual(store.progress?.offersForceStop, false)
        XCTAssertNotNil(store.progress?.failure)
    }

    func test_a_second_stop_cancels_the_install_it_waited_for() async throws {
        let (cli, terms) = try deferringRun()
        let (store, _) = try makeStore(cli)
        store.stopGrace = 0.3
        store.start(apps: ["example"], withAffected: false, plan: F.record([F.app("example", device: "Example iPad")]))
        await eventually { store.progress?.current == "example" }

        store.stop()
        await eventually { store.progress?.stopping != nil && !self.hold.finishingNotes.isEmpty }
        store.stop()

        XCTAssertNil(store.progress?.stopping, "nothing is being finished now")
        XCTAssertNil(store.progress?.heldSince)
        XCTAssertEqual(hold.finishingNotes, [], "a quit no longer waits for it")
        await eventually { store.lastFinished != nil }
        let sent = (try? String(contentsOf: terms, encoding: .utf8)) ?? ""
        XCTAssertEqual(sent.split(separator: "\n").count, 2, "the second Stop reached the CLI")
    }

    /// Quit Anyway after the person's own Stop (review part 2, #1) is no
    /// second Stop: the install that Stop waits for isn't canceled, and the
    /// quit waits for it, saying so (spec 4.5).
    func test_quit_anyway_after_a_stop_waits_for_the_install_and_sends_nothing_more() async throws {
        let (cli, terms) = try deferringRun()
        let (store, _) = try makeStore(cli)
        store.stopGrace = 0.3
        store.start(apps: ["example"], withAffected: false, plan: F.record([F.app("example", device: "Example iPad")]))
        await eventually { store.progress?.current == "example" }
        store.stop()
        await eventually { store.progress?.stopping != nil && !self.hold.finishingNotes.isEmpty }

        hold.stopAll()  // Quit Anyway

        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNotNil(store.progress?.stopping, "the install is still being finished")
        XCTAssertEqual(store.progress?.stoppedAgain, false)
        XCTAssertEqual(hold.finishingNotes, ["Finishing the install on Example iPad, then quitting…"],
                       "the quit waits for it")
        let sent = (try? String(contentsOf: terms, encoding: .utf8)) ?? ""
        XCTAssertEqual(sent.split(separator: "\n").count, 1, "one SIGTERM: the person's Stop's")
        store.forceStop()
        await eventually { store.lastFinished != nil }
    }

    /// A CLI that dies while it stops says why, beside "Stopped."; one that
    /// unwinds as a Stop asks (SIGTERM's 143) says only that.
    func test_a_cli_that_dies_while_stopping_shows_what_it_said() async throws {
        func stoppedRun(_ onTerm: String) async throws -> String? {
            let cli = try ScriptCLI("""
            case "$*" in *--plan*) exit 0 ;; esac
            trap "\(onTerm)" TERM
            echo '\(F.step("example", "build", "start"))'
            i=0
            while [ $i -lt 100 ]; do /bin/sleep 0.05; i=$((i+1)); done
            """, test: self)
            let (store, _) = try makeStore(cli)
            store.start(apps: ["example"], withAffected: false, plan: nil)
            await eventually { store.progress?.current == "example" }
            store.stop()
            await eventually { store.lastFinished != nil }
            return store.progress?.failure
        }

        let died = try await stoppedRun(
            "echo 'Traceback (most recent call last):' >&2; echo 'RuntimeError: the phone went away' >&2; exit 1"
        )
        XCTAssertTrue(died?.contains("RuntimeError: the phone went away") == true, died ?? "nil")
        XCTAssertTrue(died?.hasPrefix("Stopped") == true, died ?? "nil")

        let clean = try await stoppedRun("exit 143")
        XCTAssertEqual(clean, AppUpdatesStore.stopped)
    }

    // MARK: Each device's install (spec §11.3)

    /// Each device's install sits under its app: the waiting one is skipped
    /// first, the first install runs inside the build, the next after it,
    /// and `update-app-end` settles each one.
    func test_each_devices_install_follows_the_run_and_ends_with_its_own_result() async throws {
        let go = temporaryURL("update-devices")
        let old = "00000000-0000000000000004"
        let plan = F.planLine([F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad),
            F.target("Old iPad", udid: old, waiting: F.notConnected("Old iPad")),
        ])], quick: false)
        let first = [
            plan,
            F.step("example", "install", "skipped", F.notConnected("Old iPad"), udid: old, device: "Old iPad",
                   waiting: true),
            F.step("example", "get", "start", "2.0"),
            F.step("example", "get", "end"),
            F.step("example", "build", "start", "Example iPhone"),
            F.step("example", "install", "start", udid: F.phone, device: "Example iPhone"),
            #"{"type":"stage","name":"lc-push","status":"start","transport":"usb"}"#,
            F.step("example", "install", "end", udid: F.phone, device: "Example iPhone"),
            F.step("example", "build", "end"),
            F.step("example", "install", "start", udid: F.pad, device: "Example iPad"),
        ].joined(separator: "\n")
        let rest = [
            F.step("example", "install", "end", "the install failed", udid: F.pad, device: "Example iPad"),
            F.appEnd("example", ok: false, done: ["get", "build"], left: ["install"], error: "the install failed", targets: [
                F.targetEnd(F.phone, device: "Example iPhone", ok: true),
                F.targetEnd(F.pad, device: "Example iPad", ok: false, error: "the install failed", left: ["install"]),
                F.targetEnd(old, device: "Old iPad", ok: false, left: ["install"]),
            ]),
            F.end(ok: false, failed: ["example"], waiting: 1),
        ].joined(separator: "\n")
        let cli = try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        cat <<'EOF'
        \(first)
        EOF
        i=0
        while [ ! -e '\(go.path)' ] && [ $i -lt 200 ]; do /bin/sleep 0.05; i=$((i+1)); done
        cat <<'EOF'
        \(rest)
        EOF
        exit 1
        """, test: self)
        let (store, _) = try makeStore(cli)

        store.start(apps: ["example"], withAffected: false, plan: F.record([F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad),
            F.target("Old iPad", udid: old, waiting: F.notConnected("Old iPad")),
        ])]))
        await eventually {
            store.progress?.rows.first?.targets.map(\.phase) == [.done, .installing, .skipped(F.notConnected("Old iPad"))]
        }
        XCTAssertEqual(store.progress?.rows.first?.phase, .installing)
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await eventually { store.lastFinished != nil }

        let targets = try XCTUnwrap(store.progress?.rows.first?.targets)
        XCTAssertEqual(targets.map(\.udid), [F.phone, F.pad, old])
        XCTAssertEqual(targets.map(\.phase), [.done, .failed, .skipped(F.notConnected("Old iPad"))],
                       "the device that isn't connected stays waiting, not failed")
        XCTAssertEqual(targets.map { $0.result?.ok }, [true, false, false])
        XCTAssertEqual(store.progress?.unfinished, ["example"])
        XCTAssertEqual(store.progress?.end?.waiting, 1)
    }

    /// A device a Stop kept the install from reads "Not started".
    /// A device unplugged during the run (review part 2, #9) waits for
    /// it, as one not connected from the start does: its sentence, no Try
    /// Again, and its app done.
    func test_a_device_unplugged_during_the_run_waits_and_offers_no_try_again() async throws {
        let gone = F.notConnected("Example iPad")
        let run = [
            F.step("example", "install", "start", udid: F.phone, device: "Example iPhone"),
            F.step("example", "install", "end", udid: F.phone, device: "Example iPhone"),
            F.step("example", "install", "start", udid: F.pad, device: "Example iPad"),
            F.step("example", "install", "end", gone, udid: F.pad, device: "Example iPad", waiting: true),
            F.appEnd("example", ok: true, done: ["build"], targets: [
                F.targetEnd(F.phone, device: "Example iPhone", ok: true),
                F.targetEnd(F.pad, device: "Example iPad", ok: false, error: gone, left: ["install"], waiting: true),
            ]),
            F.end(ok: true, updated: ["example"], waiting: 1),
        ].joined(separator: "\n")
        let cli = try fakeCLI(run: run)
        let (store, _) = try makeStore(cli)

        store.start(apps: ["example"], withAffected: false, plan: F.record([F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad),
        ])]))
        await eventually { store.lastFinished != nil }

        let row = try XCTUnwrap(store.progress?.rows.first)
        XCTAssertEqual(row.phase, .done)
        XCTAssertEqual(row.targets.map(\.phase), [.done, .skipped(gone)], "waiting, not failed")
        XCTAssertEqual(row.targets.map(\.canTryAgain), [false, false])
        XCTAssertNil(AppUpdateText.targetResultLine(try XCTUnwrap(row.targets[1].result), deviceName: "Example iPad",
                                                    liveContainer: true), "the sentence is said once")
        XCTAssertEqual(store.progress?.unfinished, [])
    }

    /// A device the build was refused for (Developer Mode off at build time,
    /// a stranger's IPA in LiveContainer's Documents) has its install
    /// skipped with the error and no `waiting`, and its result not ok: it
    /// failed, with Try Again, while the next device installs (final review
    /// part 3, #3). One skipped because it isn't connected waits.
    func test_a_device_refused_at_build_time_fails_and_one_unplugged_before_its_turn_waits() throws {
        var progress = AppUpdatesStore.Progress(rows: [])
        progress.adopt(F.record([F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad),
            F.target("Spare iPhone", udid: F.spare),
        ])]))
        let refused = "Developer Mode is off on Example iPhone"
        let gone = F.notConnected("Spare iPhone")
        func step(_ line: String) throws -> UpdateStepRecord {
            guard case let .updateStep(record) = try BuildEvent.decode(line: line) else {
                throw XCTSkip("not an update-step line")
            }
            return record
        }
        progress.installStep(try step(F.step("example", "install", "skipped", refused, udid: F.phone,
                                             device: "Example iPhone", waiting: false)))
        progress.installStep(try step(F.step("example", "install", "skipped", gone, udid: F.spare,
                                             device: "Spare iPhone", waiting: true)))
        XCTAssertEqual(progress.rows.first?.targets.map(\.phase), [.failed, .waiting, .skipped(gone)])

        guard case let .updateAppEnd(end) = try BuildEvent.decode(line: F.appEnd(
            "example", ok: false, done: ["build"], left: ["install"], error: refused, targets: [
                F.targetEnd(F.phone, device: "Example iPhone", ok: false, error: refused, left: ["install"],
                            waiting: false),
                F.targetEnd(F.pad, device: "Example iPad", ok: true, waiting: false),
                F.targetEnd(F.spare, device: "Spare iPhone", ok: false, error: gone, left: ["install"], waiting: true),
            ])) else { return XCTFail("not an update-app-end line") }
        progress.finish(end)

        let targets = try XCTUnwrap(progress.rows.first?.targets)
        XCTAssertEqual(targets.map(\.phase), [.failed, .done, .skipped(gone)])
        XCTAssertEqual(targets.map(\.canTryAgain), [true, false, false])
        XCTAssertEqual(AppUpdateText.targetResultLine(try XCTUnwrap(targets[0].result), deviceName: "Example iPhone",
                                                      liveContainer: true),
                       "Developer Mode is off on Example iPhone. Remaining: the install.")
    }

    /// The app's end has the last word: a device the plan had waiting whose
    /// result is neither ok nor waiting, with an error, failed, with Try
    /// Again; one with no word beyond "not ok" keeps waiting.
    func test_a_result_neither_ok_nor_waiting_fails_a_device_the_plan_had_waiting() throws {
        var progress = AppUpdatesStore.Progress(rows: [])
        progress.adopt(F.record([F.app("example", to: "2.0", targets: [
            F.target("Example iPad", udid: F.pad, waiting: F.notConnected("Example iPad")),
            F.target("Spare iPhone", udid: F.spare, waiting: F.notConnected("Spare iPhone")),
        ])]))
        guard case let .updateAppEnd(end) = try BuildEvent.decode(line: F.appEnd(
            "example", ok: false, left: ["install"], error: "the install failed", targets: [
                F.targetEnd(F.pad, device: "Example iPad", ok: false, error: "the install failed", left: ["install"],
                            waiting: false),
                F.targetEnd(F.spare, device: "Spare iPhone", ok: false, left: ["install"]),
            ])) else { return XCTFail("not an update-app-end line") }

        progress.finish(end)

        XCTAssertEqual(progress.rows.first?.targets.map(\.phase),
                       [.failed, .skipped(F.notConnected("Spare iPhone"))])
    }

    /// A device's result with `waiting` reads waiting even when no install
    /// step said so first (its install never started: unplugged before its
    /// turn), with no Try Again and no line of its own.
    func test_a_devices_waiting_result_reads_waiting_without_its_step() throws {
        var progress = AppUpdatesStore.Progress(rows: [])
        progress.adopt(F.record([F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad),
        ])]))
        let gone = F.notConnected("Example iPad")
        let end = try XCTUnwrap({ () -> UpdateAppEndRecord? in
            guard case let .updateAppEnd(record) = try? BuildEvent.decode(line: F.appEnd(
                "example", ok: true, done: ["build"], targets: [
                    F.targetEnd(F.phone, device: "Example iPhone", ok: true),
                    F.targetEnd(F.pad, device: "Example iPad", ok: false, error: gone, left: ["install"], waiting: true),
                ])) else { return nil }
            return record
        }())

        progress.finish(end)

        XCTAssertEqual(progress.rows.first?.targets.map(\.phase), [.done, .skipped(gone)])
        XCTAssertEqual(progress.rows.first?.targets.map(\.canTryAgain), [false, false])
    }

    /// An install step's end with `waiting` alone, before its app's end,
    /// already reads as waiting; one without it is a failure as before.
    func test_an_install_that_ended_waiting_reads_waiting_before_its_apps_end() {
        var progress = AppUpdatesStore.Progress(rows: [])
        progress.adopt(F.record([F.app("example", to: "2.0", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad),
        ])]))
        let gone = F.notConnected("Example iPad")
        progress.installStep(UpdateStepRecord(app: "example", step: "install", status: "end", detail: gone,
                                              udid: F.pad, deviceName: "Example iPad", waiting: true))
        progress.installStep(UpdateStepRecord(app: "example", step: "install", status: "end", detail: "it failed",
                                              udid: F.phone, deviceName: "Example iPhone"))

        XCTAssertEqual(progress.rows.first?.targets.map(\.phase), [.failed, .skipped(gone)])
    }

    func test_a_device_a_stop_kept_from_its_install_is_not_started() async throws {
        let run = [
            F.planLine([F.app("example", targets: [F.target("Example iPhone"), F.target("Example iPad", udid: F.pad)])],
                       quick: false),
            F.step("example", "install", "start", udid: F.phone, device: "Example iPhone"),
            F.step("example", "install", "end", udid: F.phone, device: "Example iPhone"),
            F.appEnd("example", ok: false, stopped: true, done: ["build"], left: ["install"], targets: [
                F.targetEnd(F.phone, device: "Example iPhone", ok: true),
                F.targetEnd(F.pad, device: "Example iPad", ok: false, left: ["install"]),
            ]),
            F.end(ok: false, stopped: true),
        ].joined(separator: "\n")
        let (store, _) = try makeStore(try fakeCLI(run: run, runExit: 143))

        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.lastFinished != nil }

        XCTAssertEqual(store.progress?.rows.first?.targets.map(\.phase), [.done, .notStarted])
    }

    /// Stop Now cancels the install under way (2.3.1 §3.3): its device's
    /// install started and never ended, and its result is the same as one a
    /// Stop kept from starting. It reads "Stopped", with Try Again; the
    /// device after it, never reached, "Not started".
    func test_a_device_whose_install_stop_now_cancelled_reads_stopped() async throws {
        let run = [
            F.planLine([F.app("example", targets: [
                F.target("Example iPhone"), F.target("Example iPad", udid: F.pad),
                F.target("Spare iPhone", udid: F.spare),
            ])], quick: false),
            F.step("example", "install", "start", udid: F.phone, device: "Example iPhone"),
            F.step("example", "install", "end", udid: F.phone, device: "Example iPhone"),
            F.step("example", "install", "start", udid: F.pad, device: "Example iPad"),
            F.appEnd("example", ok: false, stopped: true, done: ["build"], left: ["install"], targets: [
                F.targetEnd(F.phone, device: "Example iPhone", ok: true),
                F.targetEnd(F.pad, device: "Example iPad", ok: false, left: ["install"]),
                F.targetEnd(F.spare, device: "Spare iPhone", ok: false, left: ["install"]),
            ]),
            F.end(ok: false, stopped: true),
        ].joined(separator: "\n")
        let (store, _) = try makeStore(try fakeCLI(run: run, runExit: 143))

        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.lastFinished != nil }

        let targets = try XCTUnwrap(store.progress?.rows.first?.targets)
        XCTAssertEqual(targets.map(\.phase), [.done, .stopped, .notStarted])
        XCTAssertEqual(targets.map { AppUpdateText.phaseText($0.phase) }, ["Done", "Stopped", "Not started"])
        XCTAssertEqual(targets.map(\.canTryAgain), [false, true, true])
    }

    /// The quit says which device's install it waits for: the one being
    /// installed on, not the app's first (spec 4.5).
    func test_the_quit_names_the_device_whose_install_it_waits_for() async throws {
        let dir = temporaryURL("update-quit-device")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try (#"{"type":"update-stopping","app":"example","step":"install"}"# + "\n")
            .write(to: dir.appending(path: "stopping"), atomically: true, encoding: .utf8)
        let started = [
            F.step("example", "install", "start", udid: F.phone, device: "Example iPhone"),
            F.step("example", "install", "end", udid: F.phone, device: "Example iPhone"),
            F.step("example", "install", "start", udid: F.pad, device: "Example iPad"),
        ].joined(separator: "\n")
        let cli = try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        trap "cat '\(dir.path)/stopping'" TERM
        cat <<'EOF'
        \(started)
        EOF
        i=0
        while [ $i -lt 100 ]; do /bin/sleep 0.05; i=$((i+1)); done
        """, test: self)
        let (store, _) = try makeStore(cli)
        store.stopGrace = 0.3
        store.start(apps: ["example"], withAffected: false, plan: F.record([F.app("example", targets: [
            F.target("Example iPhone"), F.target("Example iPad", udid: F.pad),
        ])]))
        await eventually { store.progress?.rows.first?.targets.last?.phase == .installing }

        hold.stopAll()

        await eventually { self.hold.finishingNotes == ["Finishing the install on Example iPad, then quitting…"] }
        await eventually({ store.lastFinished != nil }, timeout: 10)
    }

    /// A device's own Try Again confirms its app again: the CLI installs
    /// only where it's still needed.
    func test_try_again_on_one_device_confirms_its_app() async throws {
        let run = [F.appEnd("example", ok: true), F.appEnd("bravo", ok: false, left: ["install"], error: "the install failed"),
                   F.end(ok: false, updated: ["example"], failed: ["bravo"])].joined(separator: "\n")
        let cli = try fakeCLI(full: F.planLine([F.app("bravo", readiness: "checked")], quick: false), run: run, runExit: 1)
        let (store, _) = try makeStore(cli)
        store.start(apps: ["example", "bravo", "delta"], withAffected: false, plan: nil)
        await eventually { store.lastFinished != nil }

        store.tryAgain(apps: ["bravo"])

        XCTAssertEqual(store.sheet, .confirm)
        XCTAssertEqual(store.confirmation?.apps, ["bravo"], "that app alone, not every unfinished one")
    }

    // MARK: The run's own plan (review S4)

    /// `--with-affected` adds apps the confirmation didn't name. The run's
    /// first event, its own plan, names them: each gets a row with its name,
    /// phone and delivery, the busy slot covers it, and `lastFinished` names
    /// it for the window's refreshes.
    func test_the_runs_own_plan_names_the_rows_and_the_slot_with_the_affected_apps() async throws {
        let go = temporaryURL("update-affected")
        let plan = F.planLine([F.app("example", tweaks: [F.tweak("a.deb", also: ["bravo"])]),
                               F.app("bravo", displayName: "Bravo+", device: "Example iPad", delivery: "sideload")],
                              quick: false)
        let rest = [F.appEnd("example", ok: true), F.appEnd("bravo", ok: true),
                    F.end(ok: true, updated: ["example", "bravo"])].joined(separator: "\n")
        let cli = try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        echo '\(plan)'
        i=0
        while [ ! -e '\(go.path)' ] && [ $i -lt 200 ]; do /bin/sleep 0.05; i=$((i+1)); done
        cat <<'EOF'
        \(rest)
        EOF
        """, test: self)
        let (store, config) = try makeStore(cli)

        store.start(apps: ["example"], withAffected: true, plan: F.record([F.app("example", displayName: "Example+")]))
        await eventually { store.progress?.rows.count == 2 }

        let rows = try XCTUnwrap(store.progress?.rows)
        XCTAssertEqual(rows.map(\.app), ["example", "bravo"])
        // A failure here must fail the test, not crash the run.
        guard rows.count == 2 else { return }
        XCTAssertEqual(rows[0].title, "Example+", "the confirmation's name stands")
        XCTAssertEqual(rows[1].title, "Bravo+")
        XCTAssertEqual(rows[1].targets.map(\.deviceName), ["Example iPad"])
        XCTAssertEqual(rows[1].targets.first?.liveContainer, false)
        XCTAssertEqual(config.updatingApps, ["example", "bravo"], "the slot covers them too")

        FileManager.default.createFile(atPath: go.path, contents: nil)
        await eventually { store.lastFinished != nil }
        XCTAssertEqual(store.lastFinished?.apps, ["example", "bravo"])
    }

    func test_also_install_counts_the_affected_apps_on_the_button() async throws {
        let full = F.planLine([F.app("example", tweaks: [F.tweak("a.deb", also: ["bravo", "delta"])], readiness: "checked"),
                               F.app("echo", readiness: "checked")], quick: false)
        let cli = try fakeCLI(full: full)
        let (store, _) = try makeStore(cli)
        store.openConfirmation(apps: ["example", "echo"])
        await eventually { store.confirmation?.plan != nil }

        XCTAssertEqual(store.confirmation?.count, 2)
        store.setAlsoInstall(true)
        XCTAssertEqual(store.confirmation?.count, 4)
        XCTAssertEqual(AppUpdateText.confirmButton(count: 4), "Update 4 apps")
    }

    // MARK: Try Again and a changed plan (review S11)

    private var bravoFails: String {
        [F.appEnd("example", ok: true),
         F.appEnd("bravo", ok: false, left: ["build"], error: "cyan exited with code 1"),
         F.end(ok: false, updated: ["example"], failed: ["bravo"])].joined(separator: "\n")
    }

    /// Try Again whose full plan finds nothing left (fixed meanwhile): the
    /// confirmation says so and its button is Done, which runs nothing.
    func test_try_again_with_nothing_left_says_so_and_offers_done() async throws {
        let cli = try fakeCLI(
            full: F.planLine([F.app("bravo", install: false, readiness: "checked", nothingToDo: true)], quick: false),
            run: bravoFails, runExit: 1
        )
        let (store, _) = try makeStore(cli)
        store.start(apps: ["example", "bravo"], withAffected: false, plan: nil)
        await eventually { store.lastFinished != nil }

        store.tryAgain()
        await eventually { store.confirmation?.plan != nil }

        XCTAssertEqual(store.confirmation?.isNothingLeft, true)
        XCTAssertEqual(AppUpdateText.nothingLeft, "No updates remaining")
        XCTAssertEqual(AppUpdateText.confirmButton(count: try XCTUnwrap(store.confirmation?.count)), "Done")
        XCTAssertFalse(store.confirm(), "Done runs nothing")
        XCTAssertNil(store.sheet, "and closes the sheet")
        XCTAssertEqual(cli.argv().filter { !$0.contains("--plan") }.count, 1, "one run only")
    }

    func test_try_again_after_every_app_finished_has_nothing_left_and_asks_nothing() async throws {
        let cli = try fakeCLI(run: [F.appEnd("example", ok: true), F.end(ok: true, updated: ["example"])]
            .joined(separator: "\n"))
        let (store, _) = try makeStore(cli)
        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.lastFinished != nil }
        let runs = cli.argv().filter { $0.contains("--plan") && !$0.contains("--quick") }.count

        store.tryAgain()

        XCTAssertEqual(store.sheet, .confirm)
        XCTAssertEqual(store.confirmation?.isNothingLeft, true)
        XCTAssertEqual(cli.argv().filter { $0.contains("--plan") && !$0.contains("--quick") }.count, runs,
                       "no plan to ask for")
    }

    /// The CLI refuses a whole plan that names an app it doesn't know: one
    /// removed since the last plan is left out, once the app list is read.
    func test_an_app_removed_since_the_last_plan_is_left_out() async throws {
        let cli = try fakeCLI(full: F.planLine([F.app("example", readiness: "checked")], quick: false),
                              list: F.appLine("example"))
        let (store, config) = try makeStore(cli)
        _ = try await config.loadApps()

        store.openConfirmation(apps: ["example", "gone"])
        await eventually { store.confirmation?.plan != nil || store.confirmation?.failure != nil }

        XCTAssertTrue(cli.argv().contains("--json --update example --plan"), "\(cli.argv())")
        XCTAssertNil(store.confirmation?.failure)
        XCTAssertEqual(store.confirmation?.apps, ["example"])
    }

    func test_try_again_keeps_also_install() async throws {
        let cli = try fakeCLI(full: F.planLine([F.app("bravo", readiness: "checked")], quick: false),
                              run: bravoFails, runExit: 1)
        let (store, _) = try makeStore(cli)
        store.start(apps: ["example", "bravo"], withAffected: true, plan: nil)
        await eventually { store.lastFinished != nil }

        store.tryAgain()

        XCTAssertEqual(store.confirmation?.apps, ["bravo"])
        XCTAssertEqual(store.confirmation?.alsoInstall, true, "as the run had it")
    }

    // MARK: The review's nits

    private final class Gate: @unchecked Sendable {
        var open = false
    }

    /// The sheet's running state is the process's: `update-end` arrives a
    /// moment before the CLI exits, and Done waits for the exit.
    func test_the_run_is_running_until_the_cli_has_exited() async throws {
        let go = temporaryURL("update-exit")
        let cli = try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        echo '\(F.end(ok: true, updated: ["example"]))'
        i=0
        while [ ! -e '\(go.path)' ] && [ $i -lt 200 ]; do /bin/sleep 0.05; i=$((i+1)); done
        """, test: self)
        let (store, _) = try makeStore(cli)
        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.progress?.end != nil }

        XCTAssertEqual(store.progress?.isRunning, true, "the CLI is still there")
        store.closeSheet()
        XCTAssertEqual(store.sheet, .progress)

        FileManager.default.createFile(atPath: go.path, contents: nil)
        await eventually { store.progress?.isRunning == false }
        store.closeSheet()
        XCTAssertNil(store.sheet)
    }

    /// Update refused because a build took the slot meanwhile says why.
    func test_update_says_why_when_a_build_holds_the_slot() async throws {
        let cli = try fakeCLI(full: F.planLine([F.app("example", readiness: "checked")], quick: false))
        let (store, config) = try makeStore(cli)
        let gate = Gate()
        store.openConfirmation(apps: ["example"])
        await eventually { store.confirmation?.plan != nil }
        XCTAssertTrue(config.launchBuild(appName: "bravo", delivery: .unknown) {
            while !gate.open { try? await Task.sleep(nanoseconds: 10_000_000) }
            config.endBuild(appName: "bravo")
        })

        XCTAssertFalse(store.confirm())

        XCTAssertEqual(store.confirmation?.refusal, "bravo is building — wait for it to finish")
        XCTAssertEqual(store.sheet, .confirm)
        gate.open = true
        await eventually { config.busy == nil }
        XCTAssertTrue(store.confirm())
        await eventually { store.lastFinished != nil }
    }

    /// An app the run's plan blocks didn't fail: its row says why.
    func test_a_blocked_app_reads_blocked_not_failed() async throws {
        let run = [
            F.planLine([F.app("example"), F.app("bravo", blocked: "Example iPad isn't connected")], quick: false),
            F.appEnd("example", ok: true),
            F.appEnd("bravo", ok: false, left: ["build"], error: "Example iPad isn't connected"),
            F.end(ok: false, updated: ["example"], blocked: ["bravo"]),
        ].joined(separator: "\n")
        let cli = try fakeCLI(run: run, runExit: 1)
        let (store, _) = try makeStore(cli)

        store.start(apps: ["example", "bravo"], withAffected: false, plan: nil)
        await eventually { store.lastFinished != nil }

        XCTAssertEqual(store.progress?.rows.map(\.phase), [.done, .blocked("Example iPad isn't connected")])
    }

    /// The shared tweak step shows on the rows whose tweaks it updates.
    func test_the_shared_tweak_step_shows_on_the_rows_it_updates() async throws {
        let go = temporaryURL("update-tweaks")
        let plan = F.planLine([F.app("example", tweaks: [F.tweak("a.deb")]), F.app("bravo")], quick: false)
        let cli = try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        echo '\(plan)'
        echo '\(F.step(nil, "tweaks", "start"))'
        i=0
        while [ ! -e '\(go.path)' ] && [ $i -lt 200 ]; do /bin/sleep 0.05; i=$((i+1)); done
        echo '\(F.step(nil, "tweaks", "end"))'
        echo '\(F.end(ok: true, updated: ["example", "bravo"]))'
        """, test: self)
        let (store, _) = try makeStore(cli)
        store.start(apps: ["example", "bravo"], withAffected: false, plan: nil)

        await eventually { store.progress?.rows.map(\.phase) == [.updatingTweaks, .waiting] }
        FileManager.default.createFile(atPath: go.path, contents: nil)
        await eventually { store.lastFinished != nil }
        // Done with the tweaks: back to waiting, then, as the run ended with
        // no word on either app, not started (review part 2, #4). A row the
        // tweak step had left updating would read "Didn't finish".
        XCTAssertEqual(store.progress?.rows.map(\.phase), [.notStarted, .notStarted])
    }

    // MARK: The window

    func test_after_an_update_the_window_reads_again_what_it_changed() async throws {
        let cli = try fakeCLI()
        let config = ConfigStore(runner: cli.runner, notify: { _ in }, hold: hold)
        let builds = BuildsStore(runner: cli.runner)
        let artwork = ArtworkStore(runner: cli.runner)
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let tweaks = TweaksStore(runner: cli.runner)
        let staged = StagedIPAStore(runner: cli.runner)
        // A device page each was opened for this session: the update may have
        // installed on either (review 23-2, item 7). UDID-2 is unplugged now.
        let delivery = DeviceDeliveryStore(runner: cli.runner)
        let liveContainer = LiveContainerStore(runner: cli.runner, hold: hold)
        for udid in ["UDID-1", "UDID-2"] {
            await delivery.load(udid: udid)
            await liveContainer.load(udid: udid)
        }
        let before = cli.argv().count

        await ContentView.afterUpdate(["example"], config: config, builds: builds, artwork: artwork,
                                      appStore: appStore, tweaks: tweaks, staged: staged,
                                      deviceDelivery: delivery, liveContainer: liveContainer,
                                      connected: ["UDID-1"])

        let argv = Array(cli.argv().dropFirst(before))
        XCTAssertTrue(argv.contains { $0.hasPrefix(CLIContract.Flag.json + " " + CLIContract.Flag.list) },
                      "the list, with its delivery states: \(argv)")
        XCTAssertTrue(argv.contains { $0.contains(CLIContract.Flag.builds) }, "the Builds list")
        XCTAssertTrue(argv.contains { $0.contains(CLIContract.Flag.artwork) }, "artwork")
        XCTAssertTrue(argv.contains { $0.contains(CLIContract.Flag.tweaks) }, "the tweak library")
        XCTAssertTrue(argv.contains { $0.contains(CLIContract.Flag.appstoreCheck) && $0.contains("example") },
                      "the version line")
        XCTAssertTrue(argv.contains { $0.contains(CLIContract.Flag.stagedIPAs) }, "the Cache pane: \(argv)")
        XCTAssertEqual(argv.filter { $0.contains(CLIContract.Flag.deliveryState) },
                       ["UDID-1", "UDID-2"].map { DeviceDeliveryStore.stateArgs(udid: $0).joined(separator: " ") },
                       "each device page's delivery rows, read on this Mac: \(argv)")
        XCTAssertEqual(argv.filter { $0.contains(CLIContract.Flag.lcStatus) },
                       [LiveContainerStore.statusArgs(udid: "UDID-1").joined(separator: " ")],
                       "LiveContainer on the connected device, and not on the one that's gone: \(argv)")
    }

    func test_the_sheet_names_apps_as_the_sidebar_does() {
        XCTAssertEqual(ContentView.displayNames([F.appRecord("example", displayName: "Example+"), F.appRecord("bravo")]),
                       ["example": "Example+", "bravo": F.appRecord("bravo").shownName])
    }

    // MARK: The quit and the hang (review S10)

    /// A run that defers its Stop for example's install: on SIGTERM it says
    /// so and goes on; `install` seconds after it starts it ends that app,
    /// then hangs for `hang` seconds (ignoring SIGTERM) before it ends the run.
    private func deferringInstall(install: Double, hang: Double) throws -> ScriptCLI {
        let dir = temporaryURL("update-install")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try (#"{"type":"update-stopping","app":"example","step":"lc-push"}"# + "\n")
            .write(to: dir.appending(path: "stopping"), atomically: true, encoding: .utf8)
        try (F.appEnd("example", ok: true, done: ["build"]) + "\n")
            .write(to: dir.appending(path: "appEnd"), atomically: true, encoding: .utf8)
        try (F.end(ok: false, stopped: true, updated: ["example"]) + "\n")
            .write(to: dir.appending(path: "end"), atomically: true, encoding: .utf8)
        return try ScriptCLI("""
        case "$*" in *--plan*) exit 0 ;; esac
        trap "cat '\(dir.path)/stopping'" TERM
        echo '\(F.step("example", "build", "start"))'
        i=0
        while [ $i -lt \(Int(install / 0.05)) ]; do /bin/sleep 0.05; i=$((i+1)); done
        cat '\(dir.path)/appEnd'
        i=0
        while [ $i -lt \(Int(hang / 0.05)) ]; do /bin/sleep 0.05; i=$((i+1)); done
        cat '\(dir.path)/end'
        """, test: self)
    }

    /// Quit Anyway during an install the update is finishing: the quit waits
    /// for that app's `update-app-end`, saying where, then quits.
    func test_quit_anyway_waits_for_the_install_the_update_is_finishing() async throws {
        let cli = try deferringInstall(install: 1, hang: 0)
        let (store, _) = try makeStore(cli)
        store.stopGrace = 0.3
        store.start(apps: ["example"], withAffected: false, plan: F.record([F.app("example", device: "Example iPad")]))
        await eventually { store.progress?.current == "example" }
        final class Seen { var notices: [String?] = []; var replied = false; var endedFirst = false }
        let seen = Seen()
        let quitGuard = QuitGuard(
            hold: hold,
            present: { _, answer in
                Task { @MainActor in answer(.quitAnyway) }
                return { $0() }
            },
            reply: { _ in
                seen.replied = true
                seen.endedFirst = store.progress?.rows.first?.result != nil
            },
            schedule: { delay, block in
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(delay))
                    block()
                }
            },
            notice: { seen.notices.append($0) }
        )

        XCTAssertEqual(quitGuard.shouldTerminate(), .terminateLater)
        await eventually({ seen.replied }, timeout: 10, "Graft quits")

        XCTAssertTrue(seen.endedFirst, "only once that app's install had ended")
        XCTAssertEqual(seen.notices.first, "Finishing the install on Example iPad, then quitting…")
        XCTAssertEqual(seen.notices.last, .some(nil), "the notice came down")
    }

    /// A CLI that hangs after finishing the install a Stop waited for is
    /// killed once its kill is armed again (spec §11.2), and the row keeps
    /// what it did.
    func test_a_cli_that_hangs_after_the_install_it_finished_is_ended() async throws {
        let cli = try deferringInstall(install: 0.3, hang: 20)
        let (store, _) = try makeStore(cli)
        store.stopGrace = 0.5
        store.start(apps: ["example"], withAffected: false, plan: nil)
        await eventually { store.progress?.current == "example" }

        store.stop()
        let stopped = Date()
        await eventually({ store.lastFinished != nil }, timeout: 8, "not after the hang")

        XCTAssertLessThan(Date().timeIntervalSince(stopped), 5)
        XCTAssertEqual(store.progress?.rows.first?.phase, .done)
        XCTAssertTrue(store.progress?.failure?.hasPrefix(AppUpdatesStore.stopped) == true,
                      store.progress?.failure ?? "nil")
    }
}
