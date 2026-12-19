import Foundation
import Combine

private typealias Flag = CLIContract.Flag

@MainActor
final class ConfigStore: ObservableObject, CLIStore {
    @Published private(set) var apps: [AppRecord] = []
    /// The app list has been read at least once: before then an empty
    /// `apps` says nothing about what is configured.
    @Published private(set) var hasLoadedApps = false

    /// Which account config.yaml is for, as the last `--list` reported it, or
    /// nil before one has landed and against a CLI too old to say.
    ///
    /// Every free-mode surface reads this one value — the Add App and Edit
    /// delivery pickers, the app pane's Build & Install, Re-install, the device
    /// pane's LiveContainer section, Settings — so they cannot disagree about
    /// which account this is. See `AccountMode` for why nil disables nothing.
    ///
    /// From `--list`'s `account` event, which it emits even with no apps;
    /// failing that, the `account` an older CLI put on each `app`. A load that
    /// throws leaves it as it was, like `apps`.
    @Published private(set) var account: AccountMode?

    /// Whether each app's last delivery still matches what a build would
    /// produce, keyed by the app's config name. Absent means the CLI said
    /// nothing about it — an older CLI, or a state it declined to compute —
    /// and absent renders as no badge, same as `.current`.
    @Published private(set) var deliveryStates: [String: DeliveryStateRecord] = [:]

    /// Apps whose last verified build was made from an IPA that was never
    /// decrypted, keyed by config name. Absent means the last build that
    /// checked found nothing wrong.
    ///
    /// On the store rather than in AppDetailView's `@State` for the reason
    /// that made this a bug in the first place: the warning has to outlive the
    /// moment it was printed. `@State` in the detail pane is wiped wholesale
    /// on every app switch (see the per-app `.task` there), and "build, click
    /// something else, come back, push the IPA to the phone" is precisely the
    /// sequence that ends with an app crashing on launch and nothing on screen
    /// explaining why.
    ///
    /// Session-scoped, deliberately: the CLI records nothing about this in the
    /// build log, so there is nothing to read back at launch. The next build
    /// of that app decides it again.
    @Published private(set) var encryptedBinaries: [String: EncryptedBinariesRecord] = [:]

    /// Apps whose current build has already reported encrypted binaries.
    ///
    /// Exists only to order two events that arrive in one direction:
    /// `encrypted-binaries` comes first, then the decryption stage's `end`.
    /// Without this, the stage-end that *is* the verdict would immediately
    /// clear the finding the same build had just made.
    /// Unpublished: bookkeeping, which nothing draws.
    private var encryptedReportedThisBuild: Set<String> = []

    /// How the last build of each app ended badly, keyed by config name — or
    /// absent when the last build succeeded or none has run this session.
    ///
    /// On the store for the same reason as `encryptedBinaries`, and it is the
    /// same defect one step further out: `AppDetailView` is removed from the
    /// hierarchy on any sidebar-section change, so a build that is still
    /// running when the user clicks "Devices" finishes into a destroyed view.
    /// `handle(event:owner:)`, `setBuildState` and `report(unexplained:)` all
    /// write to `@State` that no longer renders anywhere, and the pane the
    /// user comes back to shows an idle header over an empty log — for a build
    /// that failed.
    ///
    /// Session-scoped and deliberately not read back from the build log: the
    /// failures that need this most are the ones that never got a log row —
    /// the app gone from config.yaml, a phone unplugged before `build-start`,
    /// a state directory that wouldn't open.
    @Published private(set) var buildFailures: [String: String] = [:]

    /// The step this session's last build of each app stopped at, for the
    /// person to take (`BuildProgress.nextStep`, 2.3.2 D1): Developer Mode
    /// off. In place of a failure, never beside one: the pane shows it as
    /// what to do next, not in red. Scoped and cleared as `buildFailures` is.
    @Published private(set) var buildNextSteps: [String: BuildNextStep] = [:]

    @Published var lastError: String?

    /// Name of the app whose build subprocess is currently in flight, or nil.
    ///
    /// Lives on the store rather than in AppDetailView's `@State` because the
    /// sidebar needs it too: the sidebar's Remove used to be reachable during
    /// a build, and removing the app tears the detail view (and its log panel)
    /// down while the CLI keeps signing and pushing the IPA — a completed
    /// install minutes later with no progress, no notice, and nothing to
    /// cancel. The store is the one object both views already hold.
    @Published private(set) var buildingApp: String?

    /// The apps a running update covers (`AppUpdatesStore`), or nil.
    ///
    /// The same slot a build holds (`busy`), so a build and an update never
    /// overlap, a device check doesn't start during one, and the daily update
    /// check waits for both.
    @Published private(set) var updatingApps: [String]?

    /// Claim the busy slot for an update of `apps`. False when it's taken.
    func beginUpdate(apps: [String]) -> Bool {
        guard busy == nil else { return false }
        updatingApps = apps
        // An update builds them: a step the last build left (Developer Mode)
        // is the update's to meet now, as a new build's is (`beginBuild`).
        for app in apps { buildNextSteps[app] = nil }
        let now = Date()
        for app in apps { ranAt[app] = now }
        return true
    }

    /// The running update's own plan covers more apps than it was started
    /// for (`--with-affected`'s): the slot covers them too. Nothing when no
    /// update holds it.
    func widenUpdate(to apps: [String]) {
        guard let already = updatingApps else { return }
        updatingApps = apps
        // The apps it pulls in are built too: their steps go as `beginUpdate`'s do.
        for app in apps { buildNextSteps[app] = nil }
        // And their run begins now. One already in the update keeps its
        // start: its own row may be written by now.
        let now = Date()
        for app in apps where !already.contains(app) { ranAt[app] = now }
    }

    /// Give the slot back once the update has ended.
    func endUpdate() {
        updatingApps = nil
    }

    /// `app` is in the running update.
    func isUpdating(_ app: String) -> Bool {
        updatingApps?.contains(app) == true
    }

    /// The device picked for one app's next Build & Install, by app name (spec
    /// §5b): the build-target bar's Change menu and Build options' Device
    /// picker both set it, and Build & Install carries it as `--device`.
    ///
    /// Used up only when it's used (spec §11.5): an install starts (`lc-push`
    /// or `install`) or the build succeeds, and the build that carried it
    /// ends (`launchBuild`). A build that fails or is stopped before
    /// installing keeps it, for the retry. A pick changed while the build ran
    /// is the next build's, and stays. An update takes no pick: it installs
    /// on each device the app is on. A Build & Install offered after a
    /// Re-install (spec §11.1) is a Build & Install that picks its device.
    /// Not saved: Settings' default device is the lasting choice.
    @Published private(set) var devicePicks: [String: String] = [:]

    /// What each pick's device was called when it was picked, so the bar can
    /// name it once it's unplugged and nothing else remembers it.
    /// Unpublished: it changes only with `devicePicks` (`pickDevice` sets
    /// both), whose publishing redraws everything that reads either.
    private(set) var devicePickNames: [String: String] = [:]

    /// The apps whose running build has used its pick: an install started,
    /// or it succeeded (`note(_:forBuildOf:)`). Reset when a build launches.
    /// Unpublished: bookkeeping for `settlePick`, which no view reads.
    private var spentPicks: Set<String> = []

    /// The app whose Edit App sheet the sidebar's Edit App… asked for, by
    /// name, until that app's page opens the sheet and clears it
    /// (`AppDetailView`). The sidebar selects the page as it asks, so the
    /// sheet opens whichever page was showing. Nil for none.
    @Published var editAppRequest: String?

    /// The app whose Update sheet the sidebar's Update chip asked for, by
    /// name. That app's page takes the request and clears it
    /// (`AppDetailView`): the page opens the sheet when its Update… would,
    /// and otherwise only shows. As with `editAppRequest`, the chip selects
    /// the page as it asks. Nil for none.
    @Published var updateRequest: String?

    /// The app whose build the App menu's Build & Install asked for, by
    /// name. That app's page takes the request and clears it
    /// (`AppDetailView`): it builds when its Build & Install would, and
    /// otherwise does nothing. Nil for none.
    @Published var buildRequest: String?

    /// File › New App… asked for Add App. The sidebar takes the request and
    /// clears it (`SidebarView`), opening Add App as its + does. False for
    /// none.
    @Published var addAppRequest = false

    /// The apps a line's Switch to LiveContainer or Switch to Sideload is
    /// switching, by name (`switchDelivery`): that app's switch buttons wait
    /// while it runs, so one click sends one change.
    @Published private(set) var switchingDelivery: Set<String> = []

    /// The last switch of each app that failed, by name, shown under the
    /// button that started it. Cleared when the app's next switch starts,
    /// and when any change to the app's options saves (`updateAppOptions`).
    @Published private(set) var deliverySwitchFailures: [String: DeliverySwitchFailure] = [:]

    /// A failed switch: what its line says, in Edit App's words for a failed
    /// save (`EditAppSheet.saveFailed`), and the reason alone, which Switch
    /// all to LiveContainer says once for every app that failed for it
    /// (`AccountSetupView.switchAllFailure`).
    struct DeliverySwitchFailure: Hashable {
        let message: String
        let reason: String
    }

    /// `app`'s pick for its next Build & Install, or nil.
    func devicePick(for app: String) -> String? { devicePicks[app] }

    /// What `app`'s picked device was called when it was picked, or nil.
    func devicePickName(for app: String) -> String? {
        devicePicks[app] == nil ? nil : devicePickNames[app]
    }

    /// Pick `udid` for `app`'s next Build & Install; nil or "" clears the
    /// pick. `name` is what the device is called, when the picker knows.
    func pickDevice(_ udid: String?, for app: String, name: String? = nil) {
        let value = udid.flatMap { $0.isEmpty ? nil : $0 }
        devicePickNames[app] = value == nil ? nil : name
        guard devicePicks[app] != value else { return }
        devicePicks[app] = value
    }

    /// The end of a build that carried `launchedWith`: the pick goes if the
    /// build used it and it's still the one the build launched with.
    private func settlePick(of app: String, launchedWith: String?) {
        let used = spentPicks.remove(app) != nil
        if used, devicePicks[app] == launchedWith { pickDevice(nil, for: app) }
    }

    /// The stage the running build last announced starting, or nil between
    /// builds.
    ///
    /// Read by the cancel confirmation, which has to word itself differently
    /// depending on whether stopping now costs a download or a half-written
    /// file on the phone — see `DeviceRisk`. On the
    /// store rather than derived from `AppDetailView`'s `buildState` because
    /// the sidebar offers the same cancel, and the sidebar has never had the
    /// build's state.
    @Published private(set) var buildStage: String?

    /// When each app's most recent build started this session, keyed by
    /// config name.
    ///
    /// Read by the app pane to retire what a build makes old news — today the
    /// "✓ Staged … from the App Store" line (`AppDetailView.
    /// stagedConfirmation`). Set in `beginBuild`, so every build sets it:
    /// there is one build slot and one way into it. Clearing that line from
    /// the button instead is how "Build for this Mac" came to leave it
    /// standing — Build & Install remembered, the second button did not.
    @Published private(set) var buildStartedAt: [String: ContinuousClock.Instant] = [:]

    /// The Task running the build, so it can be stopped from somewhere other
    /// than the pane that started it.
    ///
    /// Canceling it is what reaches the subprocess: `CLIRunner.launch` wraps
    /// the continuation in a `withTaskCancellationHandler` whose `onCancel`
    /// terminates the adopted process — SIGTERM, then SIGKILL `cliStopGrace`
    /// later for the stretches cyan and zsign spend in native loops.
    ///
    /// Unpublished on purpose: nothing renders the Task itself, and
    /// `buildingApp` already publishes the state the UI reads.
    private var buildTask: Task<Void, Never>?
    /// The running build's hold on the quit, which a Mac build's PlayCover
    /// wait renames (`noteWaitingForPlayCover`).
    /// Unpublished: nothing draws it.
    private var buildTicket: TerminationHold.Ticket?

    /// The app whose build the user asked to stop, until the next build claims
    /// the slot.
    ///
    /// This exists because a canceled build is indistinguishable from a
    /// broken one at the point it lands: the CLI is killed, so it exits
    /// non-zero with whatever it had written to stderr, and the pane's normal
    /// reading of that is "the build failed" — a red Retry and a failure card
    /// for something the user deliberately did a second ago.
    @Published private(set) var cancellingApp: String?

    /// The building app whose build has handed over to PlayCover and is only
    /// waiting for the install (`AppDetailView.handOffToPlayCover`), or nil.
    /// Its Stop ends the wait, and the confirmation says so (`StopWords`).
    @Published private(set) var waitingForPlayCover: String?

    /// What the running build has done to the phone so far — the single value
    /// both the confirmation and the post-mortem read. See `DeviceExposure`.
    ///
    /// This replaced `devicePushCompleted` and a stage-derived branch that two
    /// consumers read differently: the confirmation warned about the window
    /// between `lc-push end` and `build-end`, while the post-mortem read
    /// `buildStage` — nil in exactly that window — and wrote no advice at all.
    @Published private(set) var deviceExposure: DeviceExposure = .notYet

    /// When each app's last Stop happened, so the pane can tell "this build was
    /// stopped" from "an older build failed and is still worth showing".
    /// Unpublished: a change to it alone redraws nothing.
    private var stoppedAt: [String: Date] = [:]

    /// When this app's last Stop happened, or nil.
    ///
    /// Data, not a verdict. `stopSupersedes` took a `Date` the *view* had
    /// parsed and answered a question about the *view's* card, which put the
    /// decision on the wrong side of the boundary and forced the answer back
    /// through a `String?` — so it could never reach the card's title, and the
    /// card rendered "Last build failed" above "An earlier build failed: …".
    func lastStop(of appName: String) -> Date? { stoppedAt[appName] }

    /// When this session last began a build or an update of each app, on the
    /// wall clock a history row's timestamp is on (`latestRunOrStop`).
    /// Unpublished: it changes only with `buildingApp` or `updatingApps`,
    /// which redraw anyway.
    private var ranAt: [String: Date] = [:]

    /// When this session last began a build or an update of `appName`, or
    /// stopped its build, whichever is later; nil when it has done neither.
    ///
    /// A history row older than this is the build before that run: a stop
    /// writes no row, and a run's own row is read only after the run has let
    /// the slot go. So the pane doesn't take that row's step for the run's
    /// (`AppDetailView.nextStep`). Data, not a verdict, as `lastStop` is.
    func latestRunOrStop(of appName: String) -> Date? {
        [ranAt[appName], stoppedAt[appName]].compactMap { $0 }.max()
    }

    /// Whether `lastBuild`'s failure predates the stop the user just performed.
    ///
    /// A stopped build writes no history row, so anything `lastBuild` holds is
    /// necessarily from an *earlier* run — and that run's failure is real news
    /// the user still needs. What must not happen is attributing it to the
    /// build they just stopped, which is a question of labeling, not of hiding.
    func stopSupersedes(_ appName: String, buildTimestamp: Date?) -> Bool {
        guard let stopped = stoppedAt[appName] else { return false }
        guard let buildTimestamp else { return true }
        return buildTimestamp < stopped
    }

    /// The name of the app whose `--reconcile` is in flight, or nil.
    ///
    /// On the store for the same reason as `buildingApp`: `AppDetailView`'s
    /// per-app `.task` resets its `@State` wholesale on every selection
    /// change, so a view-local flag told the user a check had finished merely
    /// because they clicked another app and back — re-enabling the button and
    /// letting a second `--reconcile` race the first on `log.sqlite`.
    @Published private(set) var checkingApp: String?

    /// The app an Apple TV re-sign (`XcodeTVStore.resign`) is signing again
    /// and installing, or nil. The busy slot, as a build's: a build can't
    /// start halfway through one, nor one halfway through a build, which
    /// could put an older archive back over the newer build.
    @Published private(set) var resigningApp: String?

    /// The app whose build Reinstall… (`ReinstallSheet`) is putting on a
    /// device, or nil. The busy slot too: it can't overlap a build, or a
    /// re-sign of the same Apple TV app.
    @Published private(set) var reinstallingApp: String?

    /// What the phone is waiting on while the check runs — the CLI's
    /// `device` line, "Unlock the phone and tap Trust…". Shown live under
    /// Checking…, gone when the check ends, and never part of its result.
    @Published private(set) var deviceCheckStatus: String?

    /// What the running build will actually do to the phone, captured from the
    /// build options at launch. See `EffectiveDelivery`.
    /// Unpublished: a change to it alone redraws nothing.
    private(set) var effectiveDelivery: EffectiveDelivery = .unknown

    /// Builds that have already posted a completion banner, so one build can
    /// never produce two.
    ///
    /// The case that needs it: a `build-end` with `ok: true` followed by a
    /// non-zero exit (the CLI failing during retention or the log write, after
    /// it had already reported success). Both paths record an outcome, and
    /// without this the user gets "example built ✓" and then "example build
    /// failed" for the same run.
    /// Unpublished: bookkeeping, which nothing draws.
    private var notifiedThisBuild: Set<String> = []

    /// How a finished build reaches the user's notification center.
    ///
    /// A seam, because there is no other way to keep a test out of
    /// `UNUserNotificationCenter`: `note(_:forBuildOf:)` is driven directly by
    /// a dozen existing tests, and every one of them reached
    /// `requestAuthorization` once the banner was wired in — raising a real
    /// permission prompt for `com.greenglasst.graft` in the middle of
    /// `xcodebuild test`. It also lets the store's *decisions* be asserted,
    /// which is where the interesting logic now lives.
    ///
    /// No default: `BuildNotifier.post` is named only in `GraftApp`, and a
    /// test passes its own (`NoRealDefaultsTests`).
    /// Unpublished: a change to it alone redraws nothing.
    var postNote: @MainActor (BuildNotifier.Note?) -> Void
    /// Says a build's start and end to VoiceOver (2.4), whichever pane is
    /// showing: the pane that started it may be gone. A test listens.
    /// Unpublished: a setting, drawn nowhere.
    var announce: @MainActor (String) -> Void = { VoiceOverAnnouncement.thisMac.post($0) }

    let runner: CLIRunner
    private let cliArgs: [String]
    /// Holds sudden and automatic termination off while a build runs
    /// (whole-diff review, app-3).
    private let hold: TerminationHold

    init(
        runner: CLIRunner, cliArgs: [String] = [Flag.json, Flag.list],
        notify: @escaping @MainActor (BuildNotifier.Note?) -> Void,
        hold: TerminationHold = .shared
    ) {
        self.runner = runner
        self.cliArgs = cliArgs
        self.postNote = notify
        self.hold = hold
    }

    /// Claim the build slot for `appName`.
    ///
    /// Note what this does *not* do any more: clear `encryptedBinaries`.
    /// It used to, on the reasoning that a build which runs the check gets to
    /// decide again — but starting work is not a verdict. A build that dies
    /// before stage 2.5 (the phone unplugged, no network for the IPA, a bad
    /// `--provide-ipa` path) reached this line and erased a standing "will
    /// crash on launch" finding that nothing had re-examined. The card
    /// vanished for the rest of the session over a cached source IPA that was
    /// byte-identical, and the next thing the user does is re-install the
    /// archived build and push a crashing app with no warning on screen.
    ///
    /// The finding is now cleared by `note(_:forBuildOf:)` when the check
    /// actually ends, which also makes the `--skip-decrypt-check` case
    /// structural rather than a flag every caller has to remember to pass: a
    /// skipped check emits no stage, so nothing clears.
    private func beginBuild(appName: String) {
        buildingApp = appName
        buildStartedAt[appName] = .now
        ranAt[appName] = Date()
        encryptedReportedThisBuild.remove(appName)
        // A new build supersedes the last one's failure: the header is about to
        // say "running" and a red card underneath describing the previous
        // attempt would read as this one's.
        buildFailures[appName] = nil
        buildNextSteps[appName] = nil
        // None of these describe the build that is starting. A stale
        // `cancellingApp` in particular would make this build report itself as
        // canceled the moment it ended, however it ended.
        cancellingApp = nil
        stoppedAt[appName] = nil
        buildStage = nil
        deviceExposure = DeviceExposure(delivery: effectiveDelivery)
        notifiedThisBuild.remove(appName)
        announce(BuildNotifier.startAnnouncement(app: shownName(of: appName)))
    }

    /// Only the build that claimed the flag may release it, so a late `defer`
    /// from a finished build can't clear the marker for one that started after.
    ///
    /// Note what this does *not* touch: `encryptedBinaries` or `buildFailures`.
    /// The build that finds encrypted binaries ends `ok: true` — that is the
    /// whole shape of that defect — so a finding cleared at the end of a build
    /// would be cleared by the very success that hides it.
    ///
    /// Nor `cancellingApp`: this runs from `runBuildProcess`'s `defer`, and the
    /// caller reads that flag *after* the subprocess returns to decide whether
    /// the non-zero exit it is holding was a failure or the user. Clearing it
    /// here would answer "failure" every time. `beginBuild` owns it instead.
    func endBuild(appName: String) {
        guard buildingApp == appName else { return }
        buildingApp = nil
        waitingForPlayCover = nil
        buildStage = nil
        buildTask = nil
    }

    /// Run a build in a Task the store keeps a handle on, claiming the build
    /// slot synchronously. Returns false when a build is already in flight.
    ///
    /// The handle is the entire point: `AppDetailView` used to own it in a
    /// local `Task {}`, which meant the only object that could stop a build
    /// was the pane that started it — and that pane is destroyed by any
    /// sidebar-section change. A build that wedged after the user clicked
    /// away could not be stopped at all, short of quitting the app.
    ///
    /// The slot is claimed *here*, before the Task is created, rather than
    /// inside the work body. `BuildButton` is gated on `buildingApp != nil`,
    /// but a claim made inside the Task does not land until the main actor next
    /// runs it — leaving a window in which the button is still enabled. A
    /// second activation in that window (a double-click, a held Return on the
    /// focused button) reassigned `buildTask` to the newcomer and dropped the
    /// first Task's handle on the floor: two `graft` processes signing
    /// and pushing the same app concurrently, with Stop able to reach only one
    /// of them.
    ///
    /// With `clearingDevicePick`, the app's device pick goes when the build's Task ends.
    /// `reason` is what the quit question says is running; nil is a build's,
    /// by `delivery` (`TerminationHold.reason(forBuild:)`). `deviceName` is
    /// the device the app page's bar named, for Stop's question.
    @discardableResult
    func launchBuild(
        appName: String,
        delivery: EffectiveDelivery,
        clearingDevicePick: Bool = false,
        reason: String? = nil,
        deviceName: String? = nil,
        _ work: @escaping @MainActor () async -> Void
    ) -> Bool {
        guard busy == nil else { return false }
        // Set before `beginBuild`, which derives the run's device exposure from it.
        effectiveDelivery = delivery
        buildDevice = deviceName
        beginBuild(appName: appName)
        spentPicks.remove(appName)
        let launchedPick = devicePicks[appName]
        // macOS mustn't kill the app under a build: the CLI would be left
        // signing or installing with nobody reading it (`TerminationHold`).
        // Quit Anyway stops it as Stop does, while it is still this build.
        let hold = self.hold
        let reason = reason ?? TerminationHold.reason(forBuild: delivery)
        buildTask = Task { @MainActor [weak self] in
            let ticket = hold.begin(reason) { [weak self] in
                guard let self, self.buildingApp == appName else { return }
                self.cancelBuild(appName: appName)
            }
            self?.buildTicket = ticket
            defer {
                if self?.buildTicket == ticket { self?.buildTicket = nil }
                // The pick was for this build, and goes once used: an install
                // started, or the build succeeded (`settlePick`).
                // `BuildOptions.usesDevicePick` says which runs carry one.
                if clearingDevicePick { self?.settlePick(of: appName, launchedWith: launchedPick) }
                hold.end(ticket)
            }
            await work()
        }
        return true
    }

    /// Stop the running build.
    ///
    /// Canceling the Task is what reaches the subprocess — see `buildTask`.
    /// The flag is set *before* the cancel so the completion path, which can
    /// run immediately, already knows why the CLI died.
    ///
    /// - Parameter appName: the build the *caller* meant, re-checked here
    ///   rather than trusted. Both confirmation dialogs can sit open across
    ///   the end of one build and the start of another — the menu that opened
    ///   them was only a snapshot of that moment — and a Stop that then killed
    ///   whatever happened to be running would be the most destructive thing
    ///   in the app firing on the wrong target. Same re-check as
    ///   `SidebarView.remove`. Passing nil means "whatever is building",
    ///   which no UI does today.
    func cancelBuild(appName: String? = nil) {
        guard let buildingApp else {
            // Said out loud, not swallowed. The confirmation sheet warns that
            // stopping now may leave a partial .ipa on the phone; if the build
            // finished while that sheet was open, a silent no-op leaves the
            // user believing it did, and the next thing they do is delete a
            // file that was delivered correctly. Same channel and same reason
            // as `SidebarView.remove`'s stale-confirmation re-check.
            lastError = "That build already finished — nothing was stopped, "
                + "and anything it delivered is intact."
            return
        }
        guard appName == nil || appName == buildingApp else {
            lastError = "\(appName.map(shownName(of:)) ?? "That app") isn't building. "
                + "\(shownName(of: buildingApp)) is building and wasn't stopped."
            return
        }
        cancellingApp = buildingApp
        buildTask?.cancel()
    }

    /// Whether the non-zero exit the caller is holding is the user's own doing.
    func wasCancelled(_ appName: String) -> Bool { cancellingApp == appName }

    /// What stopping the build right now actually costs, as one sentence for a
    /// confirmation dialog.
    ///
    /// On the store rather than in a view because two views offer the cancel —
    /// the detail pane's Stop button and the sidebar's context menu — and a
    /// warning phrased twice is a warning that will eventually disagree with
    /// itself. It also puts the copy where a test can read it, the same reason
    /// `DeliveryKind.statusLabel` lives on the model.
    ///
    /// The Stop is a SIGTERM, and the CLI runs the whole build under
    /// `lc_manage.exit_on_termination`, which turns it into `Stopped` — a
    /// `SystemExit` — so the build unwinds rather than dying where it stands:
    /// `_build_one`'s `finally` removes `tmp_root` (often several hundred MB).
    /// The temp files survive only if that unwinding outlasts `CLIRunner`'s
    /// grace — `cliStopGrace` after the SIGTERM it SIGKILLs the process. That
    /// much is true at every stage, and is the second sentence. (It used to
    /// say graft was "killed outright" and the directory "left behind", from
    /// when the CLI took SIGTERM's default.) What changes is whether anything
    /// had started reaching the *phone*, which is the part that matters — it
    /// is the only consequence the user has to undo by hand.
    ///
    /// Worth stating plainly: none of this is new risk. Force-quitting the app
    /// does all of the same damage with no warning at all, and before there was
    /// a Stop button that was the only way to end a build.
    ///
    /// 2.7 (D§6.1 item 12): the risk sentence alone, naming the device the
    /// build goes to (`buildDevice`). The temp-files sentence went: it was
    /// plumbing, and nothing the person does depends on it.
    var cancelConsequence: String {
        if let waitingForPlayCover, waitingForPlayCover == buildingApp {
            return Self.waitingConsequence
        }
        return deviceExposure.cancelWarning(device: buildDevice)
    }

    /// The device the running build goes to, by name, as the app page's bar
    /// named it when the build started; nil when it named none, or for a
    /// build started anywhere else. Stop's question names it.
    ///
    /// Unpublished: read only as Stop's question is put up
    /// (`cancelConsequence`), never while a view draws.
    private(set) var buildDevice: String?

    /// What stopping costs once a Mac build is only waiting for PlayCover.
    static let waitingConsequence = "PlayCover keeps the build and continues installing it. "
        + "Graft only stops waiting, and won't report when the install finishes."

    /// The building app's handoff has started waiting for PlayCover's
    /// install, or (nil) has stopped. Only the building app can be waiting.
    ///
    /// The quit question says so meanwhile, as Install to Mac…'s does:
    /// "Quit while Graft is waiting for PlayCover to install an app?", not
    /// "building an app" (review part 2, COPY).
    func noteWaitingForPlayCover(_ appName: String?) {
        guard let appName else {
            waitingForPlayCover = nil
            if let buildTicket { hold.relabel(buildTicket, as: nil) }
            return
        }
        guard appName == buildingApp else { return }
        waitingForPlayCover = appName
        if let buildTicket { hold.relabel(buildTicket, as: TerminationHold.waitingForPlayCover) }
    }

    /// Record a build the user stopped.
    ///
    /// Marks it rather than clearing `buildFailures`, which is what this did
    /// first and which was wrong in both directions. Nilling the entry did not
    /// remove the failure card — `AppDetailView.buildFailureMessage` falls
    /// through to `lastBuild`, so it *revealed the previous build's* failure
    /// under an amber "Stopped." And when the CLI had genuinely failed in the
    /// second before the kill landed, nilling it discarded the only record of
    /// why, leaving nothing on screen to explain a build that really did break.
    ///
    /// So a recorded failure is kept: the user stopped a build that was already
    /// failing, and the reason is still the useful thing to show. The marker is
    /// what tells the pane not to invent a card from an older build.
    func noteBuildCancelled(appName: String) {
        // Recorded, not suppressed. An earlier attempt gated the pane's whole
        // fall-through to `lastBuild` on a stop marker that nothing cleared
        // except that app's next *successful* launch — so one Stop hid a
        // genuine earlier failure ("cyan failed: no such file") for the rest of
        // the session. The pane now reads `lastStop(of:)` and *relabels* the
        // older failure rather than hiding it.
        stoppedAt[appName] = Date()
        // Belt and braces with `notify`'s own guard: if a `build-end` raced
        // the kill and already banner'd, at least nothing further will.
        notifiedThisBuild.insert(appName)
    }

    /// Fold one build-stream event into the records that have to outlive the
    /// panel rendering it.
    ///
    /// Called by the build panel for every event, *before* its own "is this
    /// still the app on screen" guard, because the build the user navigated
    /// away from is the one that needs this most — that user is the one about
    /// to import an IPA that crashes, or to sit in front of a pane that shows
    /// no sign a build ever failed.
    ///
    /// - Parameter appName: the app whose build this stream belongs to,
    ///   captured when the build started rather than read from the view.
    func note(_ progress: BuildProgress, forBuildOf appName: String) {
        switch progress {
        case let .encrypted(record):
            // Keyed by the CLI's own `app` field, the same join
            // `delivery-state` uses.
            encryptedBinaries[record.app] = record
            encryptedReportedThisBuild.insert(record.app)
        case let .stage(name, status):
            // The verdict, and the only form an all-clear takes: the CLI emits
            // `encrypted-binaries` when it finds something and nothing at all
            // when it doesn't, so a clean check is this stage ending without
            // one. Guarded so the same build's own finding, which arrives just
            // above this line, isn't what gets cleared.
            //
            // One `case` for both readings of a stage event, where this was
            // two: a `where`-guarded case and a fall-through. A second case
            // matching `.stage` could never run once the guarded one existed,
            // so stage tracking had to live here or not at all.
            if name == CLIContract.Stage.decryptionCheck, status == "end",
               !encryptedReportedThisBuild.contains(appName) {
                encryptedBinaries[appName] = nil
            }
            // An `end` means the CLI is between stages, and it must clear the
            // stage as surely as a `start` sets it. Setting only on `start`
            // was the defect: after `lc-push end` the CLI still runs
            // `_record_delivery_if_pushed`, retention pruning (seconds on a
            // full `built_dir`) and the history write before `build-end`, and
            // for that whole window `cancelConsequence` went on saying "it is
            // writing the .ipa into LiveContainer right now — delete that
            // before you import anything" about a push that had completed
            // correctly. Following that advice deletes a good delivery.
            //
            // Guarded on the name so a late `end` from a stage the CLI has
            // already moved past cannot blank the one now running.
            if status == "start" {
                buildStage = name
            } else if status == "end", buildStage == name {
                buildStage = nil
            }
            // An install started: the device pick has been used (`settlePick`).
            if status == "start",
               name == CLIContract.Stage.liveContainerPush || name == CLIContract.Stage.sideloadInstall {
                spentPicks.insert(appName)
            }
            // `buildStage` is only ever the raw label for "Stopped during cyan."
            // Everything about the *device* lives in one folded value, so the
            // warning and the aftermath cannot read different flags.
            deviceExposure = deviceExposure.advanced(stage: name, status: status)
        case let .finished(ok, error, elapsed):
            buildFailures[appName] = ok ? nil : (error ?? "failed")
            // A build that ended any other way answers the step, or replaces it.
            buildNextSteps[appName] = nil
            if ok { spentPicks.insert(appName) }
            notify(appName, outcome(ok: ok, error: error, elapsed: elapsed, of: appName))
        case let .nextStep(step, _):
            noteNextStep(appName: appName, step)
        case .stopped:
            // C-STOP: the CLI was stopped, and says so. A stop, whoever sent
            // the signal — Stop here, or a `kill` from Terminal — so it is
            // read exactly as one: no failure card (`buildFailures` is left as
            // `beginBuild` cleared it), no "failed" banner, and the build is
            // marked canceled so the pane's guard drops whatever the stream
            // still has queued behind this line. Only while this build holds
            // the slot: a late event from a finished build must not mark the
            // next one canceled.
            if buildingApp == appName { cancellingApp = appName }
            notify(appName, .cancelled)
        case .start, .log, .pruned, .liveContainerChoice, .exported:
            // Transcript-only. `liveContainerChoice` is deliberately here and
            // not given a card of its own: unlike an encrypted binary it is
            // not a standing property of the artifact — it describes one push,
            // it is only actionable in the minute after that push, and the
            // next build re-decides it from what is installed then.
            // `exported` likewise: the pane that started the export reads it
            // off the finished stream for its confirmation, and a banner
            // already says the run ended (`EffectiveDelivery.notDelivered`).
            break
        }
    }

    /// A build that stopped at a step for the person (D1): what to do next,
    /// in place of a failure, and a banner that says it the same way. Also
    /// from the pane once the subprocess has returned (`nextStepReported`),
    /// for a `build-end` still queued behind it; saying it twice changes
    /// nothing, and the banner is once per build (`notify`).
    func noteNextStep(appName: String, _ step: BuildNextStep) {
        buildFailures[appName] = nil
        buildNextSteps[appName] = step
        notify(appName, wasCancelled(appName) ? .cancelled : .nextStep(step))
    }

    /// A build that failed without the event stream accounting for it — the
    /// CLI raising before `build-start`, or the subprocess never launching.
    ///
    /// Separate from `note(_:forBuildOf:)` because there is no event to fold:
    /// this is what the panel knows from the exit status and stderr.
    func noteBuildFailure(appName: String, message: String) {
        buildFailures[appName] = message
        buildNextSteps[appName] = nil
        notify(appName, outcome(ok: false, error: message, elapsed: nil, of: appName))
    }

    /// Classify how a build ended. The store decides *what happened*;
    /// `BuildNotifier.note` decides what to say about it — including that a
    /// stop is worth no banner at all.
    ///
    /// This split is what makes `Outcome.cancelled` reachable. The store used
    /// to return early on `wasCancelled` before ever constructing an outcome,
    /// so the notifier's `case .cancelled: return nil` was dead in production
    /// and the rule it encodes was really being enforced by a guard two files
    /// away. Now the rule sits once, in the exhaustive switch that owns banner
    /// policy, and the test for it guards live code.
    private func outcome(
        ok: Bool, error: String?, elapsed: Double?, of appName: String
    ) -> BuildNotifier.Outcome {
        if wasCancelled(appName) { return .cancelled }
        return ok ? .succeeded(elapsed: elapsed) : .failed(message: error)
    }

    /// Put the build's outcome in front of a user who isn't looking at the app.
    ///
    /// Here rather than in `AppDetailView` for the reason every other record on
    /// this store is: the pane is destroyed by a sidebar-section change, and a
    /// build the user walked away from is precisely the one whose ending they
    /// need told to them. Routing it through the view would deliver a banner
    /// only when the user was already watching.
    private func notify(_ appName: String, _ outcome: BuildNotifier.Outcome) {
        // A cancel in flight makes every outcome from this build the user's
        // own doing, whatever the CLI managed to say on its way down — a
        // `build-end` can still win the race against SIGTERM.
        // `insert` reports whether it was new, which is the once-per-build
        // gate: see `notifiedThisBuild`.
        guard notifiedThisBuild.insert(appName).inserted else { return }
        // `effectiveDelivery`, captured from the build options at launch —
        // deliberately not `apps.first { … }?.delivery`, which is the app's
        // *configured* mode and says nothing about whether this run pushed
        // anything. See `EffectiveDelivery`.
        //
        // By the name the sidebar shows (`shownName(of:)`), not config.yaml's
        // key: the banner read "example: Turn on Developer Mode".
        let name = shownName(of: appName)
        postNote(
            BuildNotifier.note(app: name, outcome: outcome, delivery: effectiveDelivery)
        )
        if let line = BuildNotifier.announcement(app: name, outcome: outcome, delivery: effectiveDelivery) {
            announce(line)
        }
    }

    /// Claim the device-check slot, or refuse when one is already running.
    ///
    /// Returns false rather than queueing: two concurrent `--reconcile`
    /// processes race on `log.sqlite`, and `mark_reconciled` is a write, so the
    /// loser surfaces as "couldn't update the delivery log: database is
    /// locked" — an alarming line about a check that was only ever redundant.
    @discardableResult
    func beginDeviceCheck(appName: String) -> Bool {
        guard busy == nil else { return false }
        checkingApp = appName
        deviceCheckStatus = nil
        return true
    }

    /// Claim the busy slot for a re-sign of `appName` (config.yaml's key).
    /// False when it's taken: the re-sign doesn't run.
    func beginResign(appName: String) -> Bool {
        guard busy == nil else { return false }
        resigningApp = appName
        return true
    }

    /// Claim the busy slot for a Reinstall… of `appName`'s build (config.yaml's
    /// key). False when it's taken: the re-install doesn't run.
    func beginReinstall(appName: String) -> Bool {
        guard busy == nil else { return false }
        reinstallingApp = appName
        return true
    }

    /// Only the re-install that claimed the slot may release it.
    func endReinstall(appName: String) {
        guard reinstallingApp == appName else { return }
        reinstallingApp = nil
    }

    /// Whether a build of any app has to wait for what holds the slot: a
    /// build, an update, a re-sign or a re-install. What Build & Install,
    /// Build without installing and the App menu's Build wait on, so none
    /// looks ready while `launchBuild` would refuse it.
    var buildSlotTaken: Bool {
        buildingApp != nil || updatingApps != nil || resigningApp != nil || reinstallingApp != nil
    }

    /// Only the re-sign that claimed the slot may release it.
    func endResign(appName: String) {
        guard resigningApp == appName else { return }
        resigningApp = nil
    }

    /// Whether any exclusive CLI operation holds the store.
    ///
    /// The rule "a build and a device check may not run at once" used to live
    /// only in view modifiers — three copies of
    /// `store.buildingApp != nil || store.checkingApp != nil` across two files
    /// — so the store itself would happily start either during the other, and
    /// no test could express the invariant because it wasn't there. Both
    /// claims now go through this, and the views read it instead of
    /// re-deriving it.
    /// Each by the name the sidebar shows (`shownName(of:)`), since it's
    /// what `Busy.explanation` says.
    var busy: Busy? {
        if let buildingApp { return .building(shownName(of: buildingApp)) }
        if let checkingApp { return .checking(shownName(of: checkingApp)) }
        if let updatingApps { return .updating(updatingApps.map(shownName(of:))) }
        if let resigningApp { return .resigning(shownName(of: resigningApp)) }
        if let reinstallingApp { return .reinstalling(shownName(of: reinstallingApp)) }
        return nil
    }

    /// The app named `appName` (config.yaml's key) as the sidebar shows it
    /// (`AppRecord.shownName`), or `appName` for one not in the list.
    func shownName(of appName: String) -> String {
        apps.first { $0.name == appName }?.shownName ?? appName
    }

    /// Which exclusive operation holds the store, and for which app.
    ///
    /// A `Bool` here meant every consumer that had to *explain* the
    /// disablement re-derived the distinction, and one got it wrong: with a
    /// check running, the Check-device button's own tooltip fell through to
    /// the build button's and read "Build and install example" on a disabled
    /// control. The gate and the sentence now come from one value.
    enum Busy: Equatable {
        case building(String)
        case checking(String)
        /// An Update & Install (or Update All) of these apps (`AppUpdatesStore`).
        case updating([String])
        /// An Apple TV app's Re-sign (`XcodeTVStore.resign`).
        case resigning(String)
        /// A Reinstall… of one of this app's builds (`ReinstallSheet`).
        case reinstalling(String)

        var explanation: String {
            switch self {
            case let .building(app): return "\(app) is building — wait for it to finish"
            case .checking: return "Checking the device — wait for it to finish"
            case .updating: return "Updating apps — wait for it to finish"
            case let .resigning(app): return "Re-signing \(app) — wait for it to finish"
            case let .reinstalling(app): return "Reinstalling \(app) — wait for it to finish"
            }
        }
    }

    /// Only the check that claimed the slot may release it.
    func endDeviceCheck(appName: String) {
        guard checkingApp == appName else { return }
        checkingApp = nil
        deviceCheckStatus = nil
    }

    /// Read the app list, and the delivery state that rides along with it.
    ///
    /// One subprocess, deliberately. `--list` emits a `delivery-state` beside
    /// every `app`, and it is not cheap: `find_in_cache` cannot short-circuit
    /// under a `latest` pin, so it opens the central directory of every cached
    /// version, putting a realistic refresh (3 apps × 3 versions) at ~250–300
    /// ms. Asking for the badge separately would pay that twice on every
    /// refresh — so the badge arrives *with* the list rather than the list
    /// waiting on it. `DeliveryStateTests` pins the invocation count.
    func loadApps() async throws -> [AppRecord] {
        let events = try await runner.runEvents(cliArgs, failing: "Load apps")

        account = events.lazy.compactMap { event -> AccountMode? in
            if case let .account(mode) = event { return mode }
            return nil
        }.first ?? events.lazy.compactMap { event -> AccountMode? in
            if case let .app(record) = event { return record.account }
            return nil
        }.first

        apps = events.compactMap { event -> AppRecord? in
            if case let .app(record) = event { return record }
            return nil
        }.sorted { $0.name < $1.name }
        hasLoadedApps = true
        // CLI text may begin with an app's key or name, which stays as written.
        CLIFailure.knownNames = Set(apps.flatMap { [$0.name, String($0.shownName.split(separator: " ").first ?? "")] })

        // The join is across two spellings: the `app` event calls the config
        // key `name`, `delivery-state` calls it `app`. Both are pinned by
        // Python tests, so match on the pair rather than "fixing" either.
        //
        // `uniquingKeysWith`, not `uniqueKeysWithValues`: the latter traps on a
        // repeated key, and this dictionary is built from a subprocess's
        // stdout — the one input this process doesn't control. A duplicated app
        // should cost a badge, not the GUI.
        deliveryStates = Dictionary(
            events.compactMap { event -> (String, DeliveryStateRecord)? in
                if case let .deliveryState(record) = event { return (record.app, record) }
                return nil
            },
            uniquingKeysWith: { _, latest in latest }
        )

        // Every other per-app record this store holds, bounded by the app list
        // it is keyed against.
        //
        // `deliveryStates` above gets this for free — it is rebuilt wholesale
        // from the same events, so an app that is gone simply isn't in it. The
        // three below are written by the build stream and purged by nothing,
        // and `removeApp` → `mutate` → `reload()` lands exactly here: remove an
        // app after a failed or encrypted build, re-add it (the ordinary
        // fix-a-botched-add loop, and the CLI dedups back to the same YAML
        // key), and the new app's pane opens with a red "Last build failed"
        // card and a "will crash on launch" warning describing a build of the
        // *previous* app. Surviving a torn-down view is what putting those
        // cards on the store bought; surviving the app itself is not.
        //
        // Their three lifetimes are deliberately different — per-build for
        // `encryptedReportedThisBuild`, per-session for the other two — and
        // this does not flatten them. It is the one bound all three share: a
        // record about an app that no longer exists describes nothing.
        //
        // Only the two session-scoped maps had the defect. The marker is
        // already bounded per app per build by `beginBuild`, so no sequence
        // the UI can produce observes a stale one — it is purged here for the
        // keyspace, not for a bug, and there is deliberately no test claiming
        // otherwise: one would pass with this line deleted.
        let live = Set(apps.map(\.name))
        encryptedBinaries = encryptedBinaries.filter { live.contains($0.key) }
        buildFailures = buildFailures.filter { live.contains($0.key) }
        buildNextSteps = buildNextSteps.filter { live.contains($0.key) }
        encryptedReportedThisBuild.formIntersection(live)
        // And the device pick for an app's next build: re-added under the
        // same key, the app's bar named the old app's device, and its first
        // Build & Install went there (review 23-2, §11). Only when one goes,
        // so a reload with nothing to drop doesn't publish.
        if devicePicks.keys.contains(where: { !live.contains($0) }) {
            devicePicks = devicePicks.filter { live.contains($0.key) }
            devicePickNames = devicePickNames.filter { live.contains($0.key) }
        }

        return apps
    }

    /// What the user still has to do in Terminal before anything here works,
    /// or nil once the app list has loaded. Set only by `checkSetup`.
    @Published private(set) var setupNeed: SetupNeed?

    /// Whether `checkSetup` is running — the setup screen's Check again shows
    /// it, and refuses a second press while it does.
    @Published private(set) var isCheckingSetup = false
    /// The last Check again found the login shell asked too recently to ask
    /// again, and used its last answer (`ShellEnvironment.askedTooRecentlyNote`).
    @Published private(set) var shellAskedTooRecently = false

    /// The app's first load, and the setup screen's Check again.
    ///
    /// `loadApps()` with its failure sorted: one that means "not set up yet"
    /// (`SetupNeed`) becomes `setupNeed` and the setup screen, and anything else
    /// goes to `lastError` and its alert, as every failure here always has. A
    /// success clears `setupNeed`, which is what puts the app back.
    ///
    /// Returns the apps when the load succeeded, nil when it did not — the
    /// caller's "did it work", without a second copy of the state to agree with
    /// this one. A canceled load leaves both channels alone: nobody is waiting
    /// on it, and a SIGTERM'd `--list` is not evidence of anything.
    ///
    /// - Parameters:
    ///   - refreshingEnvironment: ask the login shell again first. Check again
    ///     passes true: the user pressing it has usually just changed their
    ///     setup in Terminal (`pipx ensurepath`, a PATH line), and the answer
    ///     read at launch cannot have seen that.
    ///   - toolChecks: `--check`'s rows, or nil when they could not be read.
    ///     Asked only when the user is on the setup screen and the config now
    ///     loads: that is the moment a new user would otherwise learn which
    ///     tools are missing from a failed build. Missing ones become step 3
    ///     (`SetupNeed.tools`). Someone already using the app is not put back
    ///     on a setup screen for a tool that went missing — the window's
    ///     notice says so instead.
    @discardableResult
    func checkSetup(
        refreshingEnvironment: Bool = false,
        toolChecks: (@MainActor () async -> [PreflightCheck]?)? = nil
    ) async -> [AppRecord]? {
        guard !isCheckingSetup else { return nil }
        isCheckingSetup = true
        defer { isCheckingSetup = false }
        shellAskedTooRecently = refreshingEnvironment && !runner.refreshEnvironment()
        let onSetupScreen = setupNeed != nil
        do {
            let loaded = try await loadApps()
            if onSetupScreen, !toolsStepSkipped, let toolChecks,
               let checks = await toolChecks() {
                let missing = MissingTool.all(in: checks)
                if !missing.isEmpty {
                    setupNeed = .tools(missing)
                    return loaded
                }
            }
            setupNeed = nil
            return loaded
        } catch {
            guard !Task.isCancelled else { return nil }
            if let need = SetupNeed(error: error) {
                setupNeed = need
            } else {
                setupNeed = nil
                lastError = error.localizedDescription
            }
            return nil
        }
    }

    /// The user chose to go on without the tools step 3 lists. For the
    /// session: they have seen the list, and the window's notice keeps
    /// pointing at Settings until the tools are there.
    @Published private(set) var toolsStepSkipped = false

    /// Leave the tools step for the app. Only from that step — every other
    /// step is one the app cannot work without.
    func continueWithoutTools() {
        guard case .tools = setupNeed else { return }
        toolsStepSkipped = true
        setupNeed = nil
    }

    /// `CLIStore`'s post-mutation refresh: for this store, the apps list.
    func reload() async throws {
        _ = try await loadApps()
    }

    /// Re-read the list after a CLI call that changed *the phone* rather than
    /// config.yaml — a build, or a `--reinstall-build`.
    ///
    /// `mutate` already reloads after every config write, which is why
    /// add/remove-app and attach-tweak happened to clear a stale badge. A
    /// build goes through `runner.stream` and writes no config, so nothing
    /// reloaded and `deliveryStates` kept whatever `loadApps()` found at
    /// launch. The user was told "Changed since the last delivery" seconds
    /// after making the phone current, for the rest of the session, and the
    /// obvious response to that is to build again.
    ///
    /// Deliberately unconditional on the build's outcome. The CLI records the
    /// delivery the moment the push returns, and several stages run after that
    /// point (retention, the build-log write) — so a build that ends `ok:
    /// false` may still have delivered, and skipping the refresh there would
    /// leave the badge wrong in exactly the case the user is most likely to be
    /// staring at it.
    ///
    /// Never throws: the CLI work it follows already landed on disk and on the
    /// device, so a failure here is "it worked, the badge is stale" — the same
    /// story `mutate` tells, routed to the same channel. A failed refresh also
    /// leaves the previous badges standing rather than blanking them; stale is
    /// closer to the truth than absent.
    func refreshDeliveryStates() async {
        do {
            _ = try await loadApps()
        } catch {
            // Cancellation is not a failure the user needs an alert about:
            // `runOnce` reports the SIGTERM'd child as a non-zero exit, and
            // work nobody is waiting on should unwind quietly. Same reasoning
            // as `streamEvents`' cancellation check.
            //
            // This is a *quiet* unwind, not a harmless one — see
            // `refreshDeliveryStatesDetached`, which exists because a caller
            // whose Task dies at the finish line ends up here and the badges
            // it was refreshing stay wrong with nothing said about it.
            guard !Task.isCancelled else { return }
            lastError = "Couldn't refresh the delivery badges: "
                + CLIFailure.afterLabel(error)
        }
    }

    /// Start a delivery-badge refresh that outlives the caller's Task, and
    /// hand back the Task so a test (or a caller that wants to wait) can.
    ///
    /// `refreshDeliveryStates()` awaited inline inherits the cancellation of
    /// whatever started it, and for the re-install sheet that is a race it
    /// loses every time: the sheet re-enables Close the moment `build-end`
    /// lands, dismissal cancels the `.task` the refresh is running in, and the
    /// refresh takes ~250–300 ms (`--list` opens the central directory of every
    /// cached version). The cancellation is then swallowed by design, and the
    /// sidebar goes on showing a green "current" for an app whose phone holds
    /// an older archived build the CLI has already recorded as stale. Nothing
    /// re-reads it until the next launch.
    ///
    /// An unstructured `Task` inherits the actor and priority but *not*
    /// cancellation, which is exactly the difference wanted: the push already
    /// happened, so the work is no longer the sheet's to cancel.
    @discardableResult
    func refreshDeliveryStatesDetached() -> Task<Void, Never> {
        Task { await self.refreshDeliveryStates() }
    }

    /// What a device check found: the states it re-reported, and whatever it
    /// couldn't do.
    ///
    /// `warnings` is not an afterthought — it is the only thing separating
    /// "checked, and the file is there" from "never got as far as the phone".
    /// `--reconcile` is best-effort by design: an unreachable device, a row
    /// pushed to a different phone, a locked database all leave the record
    /// untouched and still print the local answer. So the states below look
    /// identical in both cases, and a caller that drops the warnings shows a
    /// button that appears to confirm the delivery when nothing was checked.
    struct ReconcileOutcome {
        let states: [DeliveryStateRecord]
        let warnings: [String]
        /// The device the check asked, and what it found there; nil when it
        /// asked none (`reconcile-checked`).
        var checked: ReconcileCheckedRecord? = nil

        /// The pane's line for a check that raised no warning (2.3.1 §3.5):
        /// the device it asked, by the CLI's name for it, else `knownName`
        /// (the window's), and what it found. The record standing claims
        /// only that the check raised no objection (`AppDetailView`'s
        /// `deviceCheckNote`); a file that's gone says so, as the card above
        /// does. With no device asked there is none to name.
        func cleanLine(knownName: String?) -> String {
            guard let checked else { return "Checked — the delivery record is correct." }
            let name = checked.deviceName ?? knownName ?? "the device"
            return checked.found
                ? "Checked \(name) — the delivery record is correct."
                : "Checked \(name) — the delivered file is missing."
        }
    }

    /// Check the connected device for what was last delivered, then fold the
    /// re-reported states back into the badges.
    ///
    /// This is the one path in the app where a badge can be contradicted by
    /// the phone rather than by our own record. Everywhere else — `--list`,
    /// `refreshDeliveryStates` — the CLI compares an inputs digest against the
    /// delivery log and never looks at the device at all.
    ///
    /// Merged into `deliveryStates`, not assigned over it, which `loadApps()`
    /// deliberately does the other way. The difference is what each call
    /// emits: `--list` reports every app, so a wholesale replacement is how an
    /// app that is *gone* loses its badge. `--reconcile --app example` reports
    /// example and nothing else, so the same assignment would blank every
    /// other app in the sidebar — states the CLI never claimed had changed.
    ///
    /// Not `mutate`: this writes to the delivery log rather than config.yaml,
    /// so `apps` is unchanged and a reload here would be a second `--list`
    /// subprocess (~250–300 ms) that could only re-derive the states this call
    /// already returned — and re-derive them from the row this call just
    /// updated, so it would agree and cost the wait for nothing.
    /// - Parameter deviceUDID: the phone to check, when the user has picked one
    ///   in Build options. Omitting it is not neutral: `_do_reconcile` falls
    ///   back to `select_device(None)`, which takes the *first* connected
    ///   device, and `_reconcile_app` then bails silently on the udid mismatch
    ///   (no `_warn`, by design — a different phone is not evidence). The check
    ///   returns clean, `warnings` is empty, and the pane reports "the record
    ///   still stands" having looked at the wrong phone.
    @discardableResult
    func reconcile(
        appName: String? = nil,
        deviceUDID: String? = nil,
        argsOverride: [String]? = nil
    ) async throws -> ReconcileOutcome {
        var args = [Flag.json, Flag.reconcile]
        if let appName { args += [Flag.app, appName] }
        if let deviceUDID, !deviceUDID.isEmpty { args += [Flag.device, deviceUDID] }
        // Streamed, so the phone's own prompt shows while the check waits on
        // it — up to 60 s for "tap Trust" — rather than after it is over.
        let events = try await runner.streamEvents(
            argsOverride ?? args, failing: "Check the device"
        ) { [weak self] event in
            // Only while a check holds the slot: a line that lands after it
            // ended must not stand under the verdict.
            guard let self, self.checkingApp != nil,
                  case let .log(source, line) = event, source == CLIContract.deviceLogSource
            else { return }
            self.deviceCheckStatus = line
        }

        let states = events.compactMap { event -> DeliveryStateRecord? in
            if case let .deliveryState(record) = event { return record }
            return nil
        }
        for state in states {
            deliveryStates[state.app] = state
        }

        // Every `log` line, not just the ones sourced "warning". The reconcile
        // path speaks to a machine consumer through exactly one function —
        // `_warn` — because stdout carries the JSON event stream and prose
        // can't go there; so on this verb a `log` event *is* the CLI telling
        // the user something went unchecked. Filtering by source would be a
        // guess about a field this side has no contract for (`--describe`
        // reports events, not their fields), and the failure it buys is the
        // silent one: a check that quietly did nothing.
        //
        // The sources that are excluded are the ones the CLI has a contract
        // for. `startup` lines (C-NOTICE) are written before the verb runs —
        // a renamed environment variable, a moved data directory — and are
        // about the machine, not the check. Counted here, "TB_SSH_PASS is set
        // but no longer read" became every device check's result. `device`
        // lines are the phone's prompt while the check waits on it, shown
        // live above; counted, a check that succeeded once the user tapped
        // Trust read as one that hadn't (fix-check #19, #21).
        let notResults: Set<String> = [CLIContract.startupLogSource, CLIContract.deviceLogSource]
        let warnings = events.compactMap { event -> String? in
            if case let .log(source, line) = event, !notResults.contains(source) {
                return line
            }
            return nil
        }

        let checked = events.lazy.compactMap { event -> ReconcileCheckedRecord? in
            if case let .reconcileChecked(record) = event, appName == nil || record.app == appName {
                return record
            }
            return nil
        }.first

        return ReconcileOutcome(states: states, warnings: warnings, checked: checked)
    }

    /// Add an app from an App Store URL (or numeric ID), then reload the
    /// apps list so the sidebar reflects the new entry. Returns the YAML key
    /// the CLI assigned (post-dedup), or nil if no `app-added` event was seen.
    /// `addArgsOverride` exists for tests; in production we invoke the real
    /// CLI with `--json --add-app <url> --delivery <mode>`.
    ///
    /// `delivery` has no default, and must not get one. It defaulted to
    /// `.sideload`, which a free Apple ID cannot build, so any caller that
    /// leaned on it sent `--delivery sideload` and got the paid-account
    /// refusal. The caller decides, and on a free Apple ID that is
    /// `AddAppSheet.delivery(chosen:account:)`'s LiveContainer.
    @discardableResult
    func addApp(
        appStoreURL: String,
        delivery: DeliveryMode,
        addArgsOverride: [String]? = nil
    ) async throws -> String? {
        let trimmed = appStoreURL.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let args = addArgsOverride ?? [
            Flag.json, Flag.addApp, trimmed,
            Flag.delivery, delivery.rawValue,
        ]
        return try await addAndReload(args)
    }

    /// Add an app via the explicit-fields path (no iTunes lookup).
    @discardableResult
    func addAppManual(
        name: String,
        bundleId: String,
        displayName: String?,
        delivery: DeliveryMode,
        storeCountry: String? = nil,
        platform: AppPlatform? = nil,
        addArgsOverride: [String]? = nil
    ) async throws -> String? {
        var args = [
            Flag.json, Flag.addAppManual,
            Flag.name, name,
            Flag.bundleId, bundleId,
            Flag.delivery, delivery.rawValue,
        ]
        if let displayName, !displayName.isEmpty {
            args += [Flag.displayName, displayName]
        }
        if let storeCountry {
            args += [Flag.storeCountry, storeCountry]
        }
        // Only for an Apple TV app: a CLI from before 2.6 refuses the flag,
        // and an iPhone app is what no flag means.
        if platform == .tvos {
            args += [Flag.platform, AppPlatform.tvos.rawValue]
        }
        return try await addAndReload(addArgsOverride ?? args)
    }

    /// The tail both add paths share: they differ only in how they name the
    /// app, and both answer with the key the CLI settled on.
    private func addAndReload(_ args: [String]) async throws -> String? {
        try await mutate(args, failing: "Add app", succeeded: "App added") { event in
            if case let .appAdded(record) = event { return record.name }
            return nil
        }
    }

    /// What `--inspect-ipa` said about a file, as the From IPA tab acts on it.
    enum IPAInspection: Equatable {
        case read(IPAInfoRecord)
        /// The CLI read it and can't use it, saying why, and its line.
        case unusable(IPAInfoReason, message: String? = nil)
        /// No `ipa-info` and a usage error: a CLI from before the verb. The
        /// tab falls back to Manual (both shapes).
        case olderCLI
        /// The read didn't answer in time (`inspectTimeout`): most often an
        /// iCloud Drive file still downloading. Its CLI is stopped.
        case timedOut
        /// Any other failure, in the CLI's own words, for the sheet's banner.
        case failed(String)
    }

    /// Long enough for a large IPA on a slow disk (the hands-on measures one);
    /// short enough that a stalled read doesn't strand the tab on "Reading…".
    /// `nonisolated`: `FromIPAReader`'s nonisolated initializer defaults to it.
    nonisolated static let inspectTimeout: Duration = .seconds(30)

    static func inspectArgs(_ file: URL) -> [String] {
        [Flag.json, Flag.inspectIPA, file.path]
    }

    /// One run's result as an `IPAInspection`. Keyed on the event and the
    /// exit status, never on the CLI's words.
    static func inspection(exitCode: Int32, events: [BuildEvent], stderr: String) -> IPAInspection {
        let info = events.lazy.compactMap { event -> IPAInfoRecord? in
            if case let .ipaInfo(record) = event { return record }
            return nil
        }.first
        if let info {
            if exitCode == 0, info.isUsable { return .read(info) }
            return .unusable(info.reason ?? .unknown, message: info.message)
        }
        // No `ipa-info` at all. A CLI from before `--inspect-ipa` refuses the
        // flag as a usage error: Click's exit 2, before it prints anything,
        // and no `error:` line of Graft's own. Exit 2 is also every config
        // problem, which Graft says with that line (`CLIFailure.parse`), so a
        // config error is a failure in its own words, never an older CLI.
        // And it is every other usage error of Click's, which isn't one
        // either (the 2.6 hands-on's F2): only the one naming this flag is.
        if exitCode == CLIContract.Exit.configError, CLIFailure.parse(stderr: stderr) == nil,
           Self.refusesInspectFlag(stderr: stderr) {
            return .olderCLI
        }
        return .failed(CLIError.exited(doing: "Read the IPA", code: exitCode, stderr: stderr).localizedDescription)
    }

    /// Whether `stderr` is Click refusing `--inspect-ipa` as an option it
    /// doesn't have ("No such option: --inspect-ipa", boxed or not, with or
    /// without a "Did you mean" after it): the one usage error that means a
    /// CLI from before the verb. Any other is a failure in its own words. An
    /// unreadable IPA was one, Click's "Invalid value for '--inspect-ipa':
    /// path … is not readable.", and fell back to Manual instead of the
    /// not-allowed line (the CLI now leaves that file to Graft's own check).
    static func refusesInspectFlag(stderr: String) -> Bool {
        stderr.range(of: "No such option: \(Flag.inspectIPA)", options: .caseInsensitive) != nil
    }

    /// Read `file` with `--inspect-ipa`. The answer comes within `timeout`
    /// either way: a read that stalls (an iCloud Drive file still
    /// downloading) is stopped and answers `.timedOut` at once, without waiting
    /// for the stopped CLI to be gone. Canceling the caller stops the CLI too.
    func inspectIPA(at file: URL, timeout: Duration = ConfigStore.inspectTimeout) async -> IPAInspection {
        let args = Self.inspectArgs(file)
        let run = Task { await self.runInspect(args) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<IPAInspection, Never>) in
                let first = FirstAnswer(cont)
                let timer = Task {
                    try? await Task.sleep(for: timeout)
                    guard !Task.isCancelled, !first.given else { return }
                    run.cancel()
                    first.give(.timedOut)
                }
                Task {
                    first.give(await run.value)
                    timer.cancel()  // not 30 idle seconds per read
                }
            }
        } onCancel: {
            run.cancel()
        }
    }

    private func runInspect(_ args: [String]) async -> IPAInspection {
        do {
            let result = try await runner.runOnce(arguments: args)
            if Task.isCancelled { return .timedOut }
            return Self.inspection(exitCode: result.exitCode, events: result.stdout.buildEvents(), stderr: result.stderr)
        } catch {
            return Task.isCancelled ? .timedOut : .failed(error.localizedDescription)
        }
    }

    /// `inspectIPA`'s continuation, resumed once: by the read or by the timeout.
    @MainActor
    private final class FirstAnswer {
        private var cont: CheckedContinuation<IPAInspection, Never>?
        var given: Bool { cont == nil }

        init(_ cont: CheckedContinuation<IPAInspection, Never>) { self.cont = cont }

        func give(_ answer: IPAInspection) {
            cont?.resume(returning: answer)
            cont = nil
        }
    }

    /// What a drop staged, and whether the CLI had to decrypt it first — the
    /// difference between "your file is in the cache" and "a decrypted copy of
    /// your file is", which the app pane's confirmation says.
    struct ProvidedIPA: Equatable {
        let record: CachedIPARecord
        /// The CLI reported decrypting it (`appstore-decrypted`). Read from
        /// the returned events, not the `onStage` callbacks, which are MainActor
        /// hops that can land after this returns.
        let decrypted: Bool
        /// The CLI's warnings on the way in (`log` events sourced
        /// `CLIContract.warningLogSource`) — after "Use it anyway…", the line
        /// saying it staged a decrypt UnfairPlay could not verify. The pane
        /// keeps it on screen under the confirmation.
        var warnings: [String] = []
        /// The same run changed the app's hold (`appstore-hold`): `--hold`, or
        /// `let_go_of_the_build` turning a hold by build into one by version.
        /// `AppStoreStore` then asks for the app list again (`lastHoldChange`).
        var holdChanged: Bool = false
    }

    /// Validate `fileURL` and stage it in cache_dir for the given app.
    /// Returns the CLI's `ipa-provided` record on success, or nil if no event
    /// was emitted.
    ///
    /// Deliberately not `mutate`: this writes into cache_dir, not config.yaml,
    /// so `apps` is unchanged and a reload here would be a second `--list`
    /// subprocess that can only produce what's already loaded.
    ///
    /// Streamed, so `onStage` can say "Decrypting…": the CLI now decrypts a
    /// drop that came straight from the App Store (UnfairPlay), which takes
    /// seconds where a plain copy takes none. The argv is the same either way —
    /// the CLI decides by the IPA's cryptid, not this app — and a decrypted
    /// drop reports no stage at all.
    ///
    /// `allowUnverified` is "Use it anyway…": the same drop again, after the
    /// CLI refused an unverified decrypt and the user confirmed. That refusal
    /// throws `UnverifiedDecrypt` rather than the CLI's own error.
    @discardableResult
    func provideIPA(
        appName: String,
        fileURL: URL,
        allowUnverified: Bool = false,
        hold: Bool = false,
        argsOverride: [String]? = nil,
        onStage: (@MainActor (AppStoreStage) -> Void)? = nil
    ) async throws -> ProvidedIPA? {
        let args = argsOverride ?? Self.provideArgs(
            appName: appName, fileURL: fileURL, allowUnverified: allowUnverified, hold: hold
        )
        let events = try await runner.streamEvents(
            args, failing: "Provide IPA", refusal: .unverifiedDecrypt
        ) { event in
            if case let .appStoreStage(record) = event { onStage?(record.stage) }
        }
        return Self.provided(in: events)
    }

    static func provideArgs(
        appName: String, fileURL: URL, allowUnverified: Bool = false, hold: Bool = false
    ) -> [String] {
        [Flag.json, Flag.provideIPA, fileURL.path, Flag.app, appName]
            + (allowUnverified ? [Flag.allowUnverified] : [])
            + (hold ? [Flag.hold] : [])
    }

    /// The `ipa-provided` record in a stream, with whether the same stream
    /// reported a decrypt. Shared with the App Store get, which stages the
    /// same way and reports the same two events.
    static func provided(in events: [BuildEvent]) -> ProvidedIPA? {
        let record = events.lazy.compactMap { event -> CachedIPARecord? in
            if case let .ipaProvided(rec) = event { return rec }
            return nil
        }.first
        guard let record else { return nil }
        let decrypted = events.contains { event in
            if case .appStoreDecrypted = event { return true }
            return false
        }
        return ProvidedIPA(
            record: record, decrypted: decrypted, warnings: events.warningLines,
            holdChanged: AppStoreStore.holdChanged(in: events)
        )
    }

    /// Look up what IPA the build pipeline would use for the given app.
    /// Returns the CLI's `cached-ipa` record (which may have `exists: false`)
    /// or nil if no event was emitted. A pure read — no reload.
    func cachedIPA(
        appName: String,
        argsOverride: [String]? = nil
    ) async throws -> CachedIPARecord? {
        let args = argsOverride ?? [Flag.json, Flag.cachedIPA, appName]
        return try await runner.run(args, failing: "Cached IPA lookup") { event in
            if case let .cachedIPA(rec) = event { return rec }
            return nil
        }
    }

    /// Attach a tweak (.deb filename already in tweaks_dir) to an app's
    /// tweaks list. Returns the CLI's `tweak-attached` record on success,
    /// or nil if no event was emitted. Reloads `apps` so the UI reflects
    /// the new list immediately.
    @discardableResult
    func attachTweak(
        appName: String, filename: String,
        argsOverride: [String]? = nil
    ) async throws -> TweakMutationRecord? {
        let args = argsOverride ?? [
            Flag.json, Flag.attachTweak, filename, Flag.app, appName,
        ]
        return try await mutate(args, failing: "Tweak mutation", succeeded: "Tweak updated") { event in
            if case let .tweakAttached(rec) = event { return rec }
            return nil
        }
    }

    /// Detach a tweak from an app's tweaks list. Idempotent at the CLI:
    /// detaching a filename that isn't attached is a successful no-op.
    @discardableResult
    func detachTweak(
        appName: String, filename: String,
        argsOverride: [String]? = nil
    ) async throws -> TweakMutationRecord? {
        let args = argsOverride ?? [
            Flag.json, Flag.detachTweak, filename, Flag.app, appName,
        ]
        return try await mutate(args, failing: "Tweak mutation", succeeded: "Tweak updated") { event in
            if case let .tweakDetached(rec) = event { return rec }
            return nil
        }
    }

    /// Remove an app from config.yaml. Cached IPAs, archived builds, and
    /// sqlite history are deliberately kept — this only drops the entry.
    @discardableResult
    func removeApp(
        appName: String,
        argsOverride: [String]? = nil
    ) async throws -> AppRemovedRecord? {
        let args = argsOverride ?? [Flag.json, Flag.removeApp, appName]
        return try await mutate(args, failing: "Remove app", succeeded: "App removed") { event in
            if case let .appRemoved(rec) = event { return rec }
            return nil
        }
    }

    /// Patch an app's options. Pass only what changed — the CLI writes only
    /// the fields it receives.
    ///
    /// The CLI's `app-updated` event carries `changed`: the exact field names
    /// it actually wrote. We build the set of fields *we* asked for (using
    /// the CLI's own key spellings) and reconcile it against `changed` after
    /// the call. A field we requested that isn't in `changed` means the CLI
    /// silently declined to apply it — that's the class of bug this guards
    /// against (see the `--delivery` default-vs-explicit footgun), so it
    /// throws naming the dropped fields rather than reporting success.
    @discardableResult
    func updateAppOptions(
        appName: String,
        preferredVersion: String? = nil,
        displayName: String? = nil,
        delivery: DeliveryMode? = nil,
        keepBundleId: Bool? = nil,
        stripExtensions: Bool? = nil,
        stripSupportedDevices: Bool? = nil,
        compressionLevel: Int? = nil,
        lcPin: AppOptionsDraft.LCPin? = nil,
        autoProfile: Bool? = nil,
        storeCountry: String? = nil,
        appVersion: String? = nil,
        minimumIOS: String? = nil,
        icon: AppOptionsDraft.IconChoice? = nil,
        infoPlist: [String: PlistValue]? = nil,
        exportEntitlements: [String: PlistValue]? = nil,
        removeWatchApp: Bool? = nil,
        enableDocuments: Bool? = nil,
        exportFakesign: Bool? = nil,
        thin: Bool? = nil,
        argsOverride: [String]? = nil
    ) async throws -> AppUpdatedRecord? {
        var args = [Flag.json, Flag.setAppOptions, Flag.app, appName]
        // Field names come from CLIContract, not literals: they must match the
        // CLI's config-key spellings exactly or the reconciliation below
        // reports a phantom failure. CLIContractTests checks them against the
        // CLI's `--describe` output.
        var requestedFields: Set<String> = []
        func request(_ field: CLIContract.AppOptionField) {
            requestedFields.insert(field.rawValue)
        }
        if let preferredVersion {
            args += [Flag.preferredVersion, preferredVersion]
            request(.preferredVersion)
        }
        if let displayName {
            args += [Flag.displayName, displayName]
            request(.displayName)
        }
        if let delivery {
            args += [Flag.delivery, delivery.rawValue]
            request(.delivery)
        }
        if let keepBundleId {
            args.append(keepBundleId ? Flag.keepBundleId : Flag.noKeepBundleId)
            request(.keepBundleId)
        }
        if let stripExtensions {
            args.append(stripExtensions ? Flag.stripExtensions : Flag.noStripExtensions)
            request(.stripExtensions)
        }
        if let stripSupportedDevices {
            args.append(stripSupportedDevices
                        ? Flag.stripSupportedDevices : Flag.noStripSupportedDevices)
            request(.stripSupportedDevices)
        }
        if let compressionLevel {
            args += [Flag.compressionLevel, String(compressionLevel)]
            request(.compressionLevel)
        }
        // C-LCPIN: setting and clearing are two flags, and both report the one
        // field name in `changed`.
        switch lcPin {
        case let .bundleId(id)?:
            args += [Flag.lcBundleId, id]
            request(.lcBundleId)
        case .automatic?:
            args.append(Flag.noLcBundleId)
            request(.lcBundleId)
        case nil:
            break
        }
        if let autoProfile {
            args.append(autoProfile ? Flag.autoProfile : Flag.noAutoProfile)
            request(.autoProfile)
        }
        if let storeCountry {
            args += [Flag.storeCountry, storeCountry]
            request(.storeCountry)
        }
        // The advanced options. "" clears a text field; a key list sends its
        // whole mapping, which the CLI puts in place of the old one.
        if let appVersion {
            args += [Flag.appVersion, appVersion]
            request(.appVersion)
        }
        if let minimumIOS {
            args += [Flag.minimumIOS, minimumIOS]
            request(.minimumIOS)
        }
        switch icon {
        case let .file(url)?:
            args += [Flag.icon, url.path]
            request(.icon)
        case .remove?:
            args += [Flag.icon, ""]
            request(.icon)
        case .keep?, nil:
            break
        }
        if let infoPlist {
            args += [Flag.infoPlist, PlistValue.json(infoPlist)]
            request(.infoPlist)
        }
        if let exportEntitlements {
            args += [Flag.exportEntitlements, PlistValue.json(exportEntitlements)]
            request(.exportEntitlements)
        }
        if let removeWatchApp {
            args.append(removeWatchApp ? Flag.removeWatchApp : Flag.noRemoveWatchApp)
            request(.removeWatchApp)
        }
        if let enableDocuments {
            args.append(enableDocuments ? Flag.enableDocuments : Flag.noEnableDocuments)
            request(.enableDocuments)
        }
        if let exportFakesign {
            args.append(exportFakesign ? Flag.exportFakesign : Flag.noExportFakesign)
            request(.exportFakesign)
        }
        if let thin {
            args.append(thin ? Flag.thin : Flag.noThin)
            request(.thin)
        }

        let events = try await mutateEvents(
            argsOverride ?? args, failing: "Update app", succeeded: "App updated"
        )
        var record = events.lazy.compactMap { event -> AppUpdatedRecord? in
            if case let .appUpdated(rec) = event { return rec }
            return nil
        }.first
        // Kept for the Edit sheet, which shows them before it closes: the
        // CLI saves an `auto_profile` an app's own `profile:` outranks, and
        // says so only here (fix-check #6/#26).
        record?.warnings = events.warningLines

        try requireApplied(requestedFields, reportedIn: record?.changed ?? [])
        // Whatever saved, a failed switch of this app is past: the line it
        // was shown on reads the app's delivery as config.yaml has it.
        deliverySwitchFailures[appName] = nil
        return record
    }

    /// Write a sheet's pending edit: exactly the fields that differ from what
    /// config said when the sheet opened, and no others.
    ///
    /// This lives here rather than in EditAppSheet so the mapping from draft to
    /// flags is reachable from a test — it is the highest-consequence pure
    /// function in the view layer, and a stray non-nil argument here silently
    /// rewrites a field the user never touched. See
    /// `AppOptionsDraftTests.test_editing_one_field_sends_only_that_flag`.
    @discardableResult
    func updateAppOptions(
        appName: String,
        draft: AppOptionsDraft
    ) async throws -> AppUpdatedRecord? {
        try await updateAppOptions(
            appName: appName,
            preferredVersion: draft.changed(\.preferredVersion),
            displayName: draft.changed(\.displayName),
            delivery: draft.changed(\.delivery),
            keepBundleId: draft.changed(\.keepBundleId),
            stripExtensions: draft.changed(\.stripExtensions),
            stripSupportedDevices: draft.changed(\.stripSupportedDevices),
            compressionLevel: draft.changed(\.compressionLevel),
            lcPin: draft.changed(\.lcPin),
            autoProfile: draft.changed(\.autoProfile),
            // `String??`: nil is unchanged. A change to nil can't be drawn
            // (`EditAppSheet.storeChoices`), so it flattens to unchanged too.
            storeCountry: draft.changed(\.storeCountry) ?? nil,
            appVersion: draft.changed(\.appVersion),
            minimumIOS: draft.changed(\.minimumIOS),
            icon: draft.changed(\.icon),
            // nil while a row has no value; Save waits on that
            // (`AppOptionsDraft.problem`), so a changed list always has one.
            infoPlist: draft.changed(\.infoPlist)?.mapping,
            exportEntitlements: draft.changed(\.exportEntitlements)?.mapping,
            removeWatchApp: draft.changed(\.removeWatchApp),
            enableDocuments: draft.changed(\.enableDocuments),
            exportFakesign: draft.changed(\.exportFakesign),
            thin: draft.changed(\.thin)
        )
    }

    /// Switch `app`'s delivery to `delivery`: a line's Switch to
    /// LiveContainer or Switch to Sideload, and Switch all to LiveContainer.
    ///
    /// The same change as choosing it in Edit App's Delivery and clicking
    /// Save: the sheet's draft for it (`EditAppSheet.deliverySwitch`), with
    /// the picker's checks, written by Save's own call. Nothing here writes
    /// config.yaml a second way.
    ///
    /// Returns why it failed, or nil when it saved, when the app already has
    /// that delivery, or when a switch of the app is already running (the
    /// button waits on that one). A failure is also kept, for the line that
    /// started it (`deliverySwitchFailures`).
    @discardableResult
    func switchDelivery(of app: AppRecord, to delivery: DeliveryMode) async -> String? {
        guard !switchingDelivery.contains(app.name), app.delivery != delivery else { return nil }
        deliverySwitchFailures[app.name] = nil
        // The picker's lock: an Apple TV app is Sideload only, and a free
        // Apple ID can't sideload. Said, never sent.
        if let lock = EditAppSheet.deliveryLock(app: app, account: account) {
            return failed(app, lock)
        }
        guard let draft = EditAppSheet.deliverySwitch(app, to: delivery, account: account) else { return nil }
        switchingDelivery.insert(app.name)
        defer { switchingDelivery.remove(app.name) }
        do {
            try await updateAppOptions(appName: app.name, draft: draft)
            return nil
        } catch {
            return failed(app, CLIFailure.afterLabel(error))
        }
    }

    /// Keep `app`'s failed switch for its line, and say it.
    private func failed(_ app: AppRecord, _ reason: String) -> String {
        let failure = DeliverySwitchFailure(message: EditAppSheet.saveFailed(app, reason), reason: reason)
        deliverySwitchFailures[app.name] = failure
        return failure.message
    }

    /// Why `app`'s switch buttons wait, or nil: a build of it, or an update
    /// that builds it, is running. The account buttons' words in Settings.
    func deliverySwitchWait(_ app: String) -> String? {
        buildingApp == app || isUpdating(app) ? AccountMode.waitForBuild : nil
    }
}
