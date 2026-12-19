import Foundation
import Combine

private typealias Flag = CLIContract.Flag

@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var checks: [PreflightCheck] = []
    /// The editable settings as the CLI currently has them, or nil before the
    /// first read. The pane seeds its fields from this and diffs against it,
    /// so it can send only what the user actually changed.
    @Published private(set) var settings: SettingsRecord?

    /// Where the CLI says this config keeps everything, for Settings → Paths.
    ///
    /// Held apart from `settings` because only `--settings` reports it: a save
    /// replaces `settings` with `--set-settings`' echo, which carries no
    /// paths, and the section would blank on every save. Nothing a save writes
    /// moves a directory, so the last report stays true. Nil until the first
    /// read, and after it against a CLI too old to report them.
    @Published private(set) var paths: SettingsPaths?

    /// Whether `paths` are the defaults rather than this config's own: the
    /// read that reported them could not parse config.yaml (C-SETTINGS), so
    /// a `cache_dir` or `tweaks_dir` it sets was never seen. Kept with `paths`,
    /// which outlives a save for the reason given there.
    @Published private(set) var pathsAreDefaults = false

    /// Why the last `--settings` could not read config.yaml, or nil when it
    /// could — or when the CLI is too old to say (C-SETTINGS).
    ///
    /// Read off `settings` rather than held apart: a save replaces `settings`,
    /// and a save can only land on a config that parses, so the two cannot
    /// disagree.
    var parseError: String? { settings?.parseError }

    /// The pending edit, and whether a save is in flight.
    ///
    /// On the store rather than in `SettingsView`'s `@State` for the reason
    /// `ConfigStore` holds `buildFailures`: `ContentView`'s `switch selection`
    /// destroys the pane on every section change, so a half-typed certificate
    /// path was discarded the moment the user clicked Devices to check a UDID
    /// — silently, with no prompt. The store is owned by ContentView and
    /// outlives the switch.
    ///
    /// An edit or a Revert in a group clears that group's `saveFailure`: the
    /// line says why what was typed didn't save, and it's been changed.
    @Published var draft = SettingsDraft() {
        didSet {
            for group in SettingsDraft.Group.allCases where saveFailure[group] != nil
                && !SettingsDraft.same(draft.edited, oldValue.edited, in: group) {
                saveFailure[group] = nil
            }
        }
    }
    @Published private(set) var isSaving = false
    /// Why `group`'s last Save failed, in the CLI's words, for the line under
    /// its Revert and Save (D§6.3). Its next Save, edit or Revert clears it.
    @Published private(set) var saveFailure: [SettingsDraft.Group: String] = [:]
    /// The group whose Save is running, so only its Save reads "Saving…".
    @Published private(set) var savingGroup: SettingsDraft.Group?

    /// Whether anything is running that a second `--check` would race.
    ///
    /// The Re-run button was gated on `isRunning`, which only `runChecks`
    /// sets, so it stayed live during a save — and `save()` ends by running
    /// the preflight itself. Two concurrent `--check` processes then raced,
    /// and whichever finished last won `checks`, so the pane could settle on
    /// the *pre-save* scan and show a red row for a path just fixed. The App
    /// Store Connect key's Save and test and Remove end with a scan too, for
    /// the same reason `save()` does, so they hold it as well, and so do the
    /// writes of the settings that apply at once (`writeWanted`).
    var isBusy: Bool { isRunning || isSaving || isSavingPortal || isApplying }
    @Published private(set) var isRunning: Bool = false
    /// The last Re-run found the login shell asked too recently to ask again,
    /// and scanned with its last answer (`ShellEnvironment.askedTooRecentlyNote`).
    @Published private(set) var shellAskedTooRecently = false
    @Published var lastError: String?

    /// The row a button elsewhere opened Settings at ("Open App Store
    /// settings"), which the Settings page takes once: it scrolls the row
    /// into view and highlights it (`land(on:)`). Set with the selection
    /// that shows Settings (`ContentView.openSettings(at:)`), so the page
    /// takes it whether it was showing or not. Nil for none: the sidebar's
    /// Settings lands where it always has, with no highlight.
    @Published var requestedRow: SettingsRow?

    /// The row the page highlights: set by `land(on:)`, cleared once
    /// `highlightDuration` has passed or the page goes. Nil for none.
    @Published private(set) var highlightedRow: SettingsRow?

    /// How long a landed-on row stays highlighted, before it fades: about
    /// 1.5 s.
    /// Unpublished: a setting, drawn nowhere, which a test shortens.
    var highlightDuration: Duration = .milliseconds(1500)

    /// The running highlight's clock, so a newer landing or the page going
    /// ends it.
    /// Unpublished: bookkeeping, drawn nowhere.
    private var highlightClock: Task<Void, Never>?

    /// The page took `row`: the request is spent, and the row is
    /// highlighted for `highlightDuration`. A newer landing starts the time
    /// again.
    func land(on row: SettingsRow) {
        requestedRow = nil
        highlightClock?.cancel()
        highlightedRow = row
        let duration = highlightDuration
        highlightClock = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.highlightedRow = nil
        }
    }

    /// The page went: nothing stays highlighted for a return by the sidebar,
    /// and a row asked for that the page hadn't landed on yet is dropped,
    /// so that return doesn't land on it either.
    func endHighlight() {
        requestedRow = nil
        highlightClock?.cancel()
        highlightClock = nil
        highlightedRow = nil
    }

    /// The pill's two counts. An `info` row is in neither: a free Apple ID's
    /// account row is `ok` on the wire, and counting it would call "you have
    /// a free account" a check that passed. So the fail count is the failed
    /// rows themselves, not "everything that is not OK", which would count it
    /// there instead.
    var okCount: Int { checks.lazy.filter { $0.ok && !$0.isInfo }.count }
    var failCount: Int { checks.lazy.filter { !$0.ok && !$0.waitsForYou }.count }
    /// Rows that wait for the person (`PreflightCheck.waitsForYou`): a
    /// locked device, Developer Mode off. Not failures.
    var waitingCount: Int { checks.lazy.filter(\.waitsForYou).count }

    /// The failed rows that are a tool to install, with its command — what
    /// the setup screen's step 3 and the window's notice list. A failed row
    /// with nothing to install (no phone plugged in, a certificate about to
    /// expire) is not one: it has no command, and Settings is where it is
    /// read.
    var missingTools: [MissingTool] { MissingTool.all(in: checks) }

    /// Whether a `--check` has finished at least once, whatever it found.
    /// `checks.isEmpty` cannot say: it is equally "not run yet" and "the run
    /// failed", and `ContentView` must not run a second launch-time scan for
    /// the first case only.
    @Published private(set) var hasChecked = false

    /// The account `--check` last reported on its `preflight-end`, or nil
    /// before a scan has finished (and from a CLI that predates free mode).
    ///
    /// Not what the pane renders: every surface reads `ConfigStore.account`,
    /// so the app has one answer. This is a second reading, from whichever
    /// scan ran last — the launch scan, a Re-run, the end of a save, a
    /// password set, an App Store Connect key saved or removed, Switch all
    /// to LiveContainer's switches, or a return to the window while tools
    /// are missing or once the app list reports an account other than this
    /// one. (Not from entering Settings: that scans only while the pane has
    /// no rows, which after the launch scan is never.) When it disagrees
    /// with the app list's, config.yaml changed account under the app, and
    /// `ContentView` reloads the list.
    ///
    /// The first reading — and the one that notices an account change made
    /// in Terminal (`graft --init`) — is the app list itself, which
    /// `ContentView` re-reads every time the window comes back to the front.
    @Published private(set) var account: AccountMode?

    let runner: CLIRunner

    init(runner: CLIRunner) {
        self.runner = runner
    }

    /// Says Check again's result to VoiceOver (`rerun`): the line
    /// changes with nothing else on screen saying so. A test listens.
    /// Unpublished: a setting, drawn nowhere.
    var announce: (String) -> Void = { VoiceOverAnnouncement.thisMac.post($0) }

    /// The counts as a sentence, for VoiceOver after Check again: "Checks: 7
    /// OK, 1 Fail, 1 Waiting."
    /// Counts of none are left out.
    var summaryLine: String {
        let parts = [(okCount, "OK"), (failCount, "Fail"), (waitingCount, "Waiting")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return "Checks: " + (parts.isEmpty ? "nothing to check" : parts.joined(separator: ", ")) + "."
    }

    /// Settings › Checks' Check again: the checks, the shell asked again, and
    /// the result said to VoiceOver, or why they couldn't run. The checks a
    /// save or a return to the window run say nothing: nobody asked.
    func rerun() async throws {
        do {
            try await runChecks(askingShellAgain: true)
        } catch {
            announce("Checks couldn't run: \(CLIFailure.afterLabel(error))")
            throw error
        }
        announce(summaryLine)
    }

    /// Not `runner.run(_:failing:pick:)`: this call carries a secret on stdin,
    /// emits no JSON-Lines events, and reports its refusals on *stdout* — the
    /// keychain helper writes there, not to stderr — so it keeps its own body.
    func setP12Password(_ password: String) async throws {
        let result = try await runner.runOnce(arguments: [Flag.setP12Password], stdin: password)
        guard result.exitCode == 0 else {
            throw CLIError.exited(
                doing: "Set .p12 password",
                code: result.exitCode,
                stderr: result.stderr.isEmpty ? result.stdout : result.stderr
            )
        }
    }

    /// Also not `runner.run(...)`: for `--check`, one non-zero exit is data.
    /// Exit 3 means "some checks failed", which is exactly what this pane
    /// exists to display; 0 means none did. Any other exit is the scan not
    /// happening at all — 2 is a config.yaml that will not load — and throws.
    ///
    /// The test used to be "non-zero *and* stdout empty", and stdout is not
    /// empty when the CLI has a startup notice to give (C-NOTICE: a `log`
    /// line written before the verb runs). A broken config plus a renamed
    /// environment variable then reached the pane as an empty check list with
    /// no error at all.
    ///
    /// `askingShellAgain` is Check again, clicked: the login shell is
    /// asked for its PATH again first, so a tool installed into a folder just
    /// added to it is found. Only then: the launch-time answer serves every
    /// other scan (whole-diff review, app-1; `ShellEnvironment`).
    ///
    /// `limited` is for the checks that end a settings write (`writeWanted`,
    /// `saveDraft`): a `--check` past `timeLimit` is stopped, and fails as
    /// any of theirs does, so one that never answers can't hold
    /// `isRunning`, and with it every later write's checks, for good.
    ///
    /// A write that lands while these run, whichever they are (Check again,
    /// a typed Save's, the launch check, a write's own), has its own checks
    /// skipped by the guard below. So they run once more when these end, and
    /// again while a write lands during that run: the rows end on the last
    /// write, and a burst of writes during one run costs one more run, not
    /// one per write. Those runs are a write's own: within `timeLimit`, and
    /// a failure of theirs is dropped. A failure of the first is thrown,
    /// once they're done.
    func runChecks(argsOverride: [String]? = nil, askingShellAgain: Bool = false,
                   limited: Bool = false) async throws {
        // Reentrancy guard: two overlapping scans race on `checks`, and the
        // first to finish would clear `isRunning` while the other is still
        // going, stopping the spinner over a live scan.
        guard !isRunning else { return }
        shellAskedTooRecently = askingShellAgain && !runner.refreshEnvironment()
        let args = argsOverride ?? [Flag.json, Flag.check]
        var landed = writesLanded
        var failure: Error?
        do {
            try await check(args, limited: limited)
        } catch {
            failure = error
        }
        while writesLanded != landed, !Task.isCancelled {
            landed = writesLanded
            try? await check(args, limited: true)
        }
        if let failure { throw failure }
    }

    /// One `--check`, past `runChecks`' guard: `isRunning` while it runs,
    /// then its rows into `checks` and its account into `account`.
    private func check(_ args: [String], limited: Bool) async throws {
        isRunning = true
        let result: CLIRunner.RunResult
        do {
            let runner = runner
            if limited {
                result = try await self.limited { try await runner.runOnce(arguments: args) }
            } else {
                result = try await runner.runOnce(arguments: args)
            }
        } catch {
            isRunning = false
            if !Task.isCancelled { hasChecked = true }
            throw error
        }
        isRunning = false
        if !Task.isCancelled { hasChecked = true }
        guard result.exitCode == 0 || result.exitCode == 3 else {
            throw CLIError.exited(
                doing: "Checks", code: result.exitCode, stderr: result.stderr
            )
        }
        let events = result.stdout.buildEvents()
        self.checks = events.compactMap { event in
            if case let .preflightCheck(check) = event { return check }
            return nil
        }
        for case let .preflightEnd(_, _, reported) in events {
            account = reported
        }
    }

    /// Write global settings, and refuse to report success for any the CLI
    /// didn't apply.
    ///
    /// Pass only what changed. The reconciliation against `changed` is the
    /// same guard `ConfigStore.updateAppOptions` applies — it exists because a
    /// silently-dropped field is indistinguishable from a saved one from the
    /// pane's side, and the user then trusts a value that is not on disk.
    ///
    /// Field names come from `CLIContract.SettingField`, not literals: they
    /// must match the CLI's config-key spellings exactly or this reports a
    /// phantom failure for a write that landed.
    @discardableResult
    func updateSettings(
        defaultDeviceUDID: String? = nil,
        archiveKeep: Int? = nil,
        signingCert: String? = nil,
        signingProfile: String? = nil,
        signingTeamId: String? = nil,
        defaultTVUDID: String? = nil,
        signingTvosProfile: String? = nil,
        argsOverride: [String]? = nil
    ) async throws -> (changed: [String], fresh: SettingsRecord?) {
        // One row per setting: the contract name, the flag that writes it, and
        // the value. Five copies of `if let x { args += [Flag.x, x]; request(.x) }`
        // is the shape where a paste keeps the wrong `request(...)` and the pane
        // reports a phantom failure for a field that landed.
        let sending: [(field: CLIContract.SettingField, flag: String, value: String?)] = [
            (.defaultDeviceUDID, Flag.defaultDevice, defaultDeviceUDID),
            (.archiveKeep, Flag.archiveKeep, archiveKeep.map(String.init)),
            (.signingCert, Flag.signingCert, signingCert),
            (.signingProfile, Flag.signingProfile, signingProfile),
            (.signingTeamId, Flag.signingTeamId, signingTeamId),
            (.defaultTVUDID, Flag.defaultTV, defaultTVUDID),
            (.signingTvosProfile, Flag.signingTvosProfile, signingTvosProfile),
        ]
        var args = [Flag.json, Flag.setSettings]
        var requested: Set<String> = []
        for (field, flag, value) in sending {
            guard let value else { continue }
            args += [flag, value]
            requested.insert(field.rawValue)
        }
        guard !requested.isEmpty else { return ([], nil) }

        // One write at a time, in the order asked: each answers with the
        // settings as its own write left them, so an answer that overlapped
        // another write could miss that write's change, and two writes of one
        // setting could land in either order (`takeWriteTurn`).
        await takeWriteTurn()
        defer { endWriteTurn() }
        // Every event from the one process, because `--set-settings` answers
        // both questions: which keys it changed, and what the settings now are.
        // The save used to spawn `--settings` afterward to ask the second —
        // a whole extra interpreter start (~150ms, as much as the write itself)
        // for a value the writer already had in hand.
        //
        // Within `timeLimit`: a write that never answers is stopped, and the
        // turn goes to the next one.
        let runner = runner
        let sent = argsOverride ?? args
        let events = try await limited { try await runner.runEvents(sent, failing: "Save settings") }
        var changed: [String] = []
        var fresh: SettingsRecord?
        for event in events {
            switch event {
            case let .settingsUpdated(record): changed = record.changed
            case let .settings(record): fresh = record
            default: break
            }
        }

        try requireApplied(requested, reportedIn: changed)
        writesLanded += 1
        // A setting saved, by whichever path (Make … the default included),
        // isn't failing: the line under its control goes.
        let atOnce: [(CLIContract.SettingField, AtOnce.Key)] = [
            (.defaultDeviceUDID, .defaultDevice), (.archiveKeep, .archiveKeep), (.defaultTVUDID, .defaultTV),
        ]
        for (field, key) in atOnce where requested.contains(field.rawValue) {
            atOnceFailure[key] = nil
        }
        return (changed, fresh)
    }

    /// Read the settings the pane can edit.
    @discardableResult
    func loadSettings(argsOverride: [String]? = nil) async throws -> SettingsRecord? {
        let record = try await runner.run(
            argsOverride ?? [Flag.json, Flag.settings], failing: "Load settings"
        ) { event -> SettingsRecord? in
            if case let .settings(record) = event { return record }
            return nil
        }
        settings = record
        if let record, let reported = record.paths {
            paths = reported
            pathsAreDefaults = record.pathsAreDefaults
        }
        return record
    }

    /// A write of config.yaml that isn't a settings write landed, one the
    /// checks read: ContentView's apps hook calls it for any app change they
    /// read (`rerunChecksAfterAppChange`), and Switch all's writes reach it
    /// through the hold. The checks then run
    /// as after a settings write, within `timeLimit`, and once more if a
    /// check was already running as it landed (`runChecks`). A failure of
    /// theirs is dropped, as one after a settings write is.
    ///
    /// While writes are held (`holdConfigWrites`), the landing is noted and
    /// the checks wait for the release.
    func configWriteLanded() async {
        guard configWriteHolds == 0 else {
            configWriteLandedWhileHeld = true
            return
        }
        writesLanded += 1
        try? await runChecks(limited: true)
    }

    /// How long a release waits before it counts what landed while held: a
    /// change the window reports to `configWriteLanded` arrives a moment
    /// after the write that made it.
    /// Unpublished: a setting, drawn nowhere, which a test shortens.
    var holdSettle: Duration = .milliseconds(300)

    /// Switch all's writes are many, one per app, and each lands in
    /// `configWriteLanded`. Held from its start, they run the checks once,
    /// at `releaseConfigWrites`.
    func holdConfigWrites() {
        configWriteHolds += 1
    }

    /// Let the held writes through: after `holdSettle`, one run of the checks
    /// if any landed while held, none if none did.
    func releaseConfigWrites() async {
        try? await Task.sleep(for: holdSettle)
        guard configWriteHolds > 0 else { return }
        configWriteHolds -= 1
        guard configWriteHolds == 0, configWriteLandedWhileHeld else { return }
        configWriteLandedWhileHeld = false
        await configWriteLanded()
    }

    /// Unpublished: a count of open holds, drawn nowhere.
    private var configWriteHolds = 0
    /// Unpublished: bookkeeping for the hold, drawn nowhere.
    private var configWriteLandedWhileHeld = false

    /// Write `group`'s edits, re-read, and refresh the preflight: that
    /// group's Save (D§6.3).
    ///
    /// Only `group`'s fields are sent. Another group's unsaved edits aren't,
    /// and the draft keeps them when the save reseeds it
    /// (`SettingsDraft.reseeded(from:keepingAllBut:)`).
    ///
    /// Owned by the store because the pane it was in does not survive a
    /// section change, and because `isSaving` has to be visible to the
    /// Checks' Check again button — which would otherwise race the
    /// scan this ends with.
    func saveDraft(_ group: SettingsDraft.Group) async {
        // Nothing to save into: `--set-settings` refuses a config it cannot
        // parse (exit 2), and the pane says why instead of offering Save.
        guard draft.hasChanges(in: group), !isSaving, parseError == nil else { return }
        isSaving = true
        savingGroup = group
        defer {
            isSaving = false
            savingGroup = nil
        }
        saveFailure[group] = nil

        let fresh: SettingsRecord?
        do {
            fresh = try await updateSettings(
                signingCert: draft.changed(\.signingCert, in: group),
                signingProfile: draft.changed(\.signingProfile, in: group),
                signingTeamId: draft.changed(\.signingTeamId, in: group),
                signingTvosProfile: draft.changed(\.signingTvosProfile, in: group)
            ).fresh
        } catch {
            saveFailure[group] = error.localizedDescription
            return
        }

        // Past the write, so nothing below may report the save as failed —
        // `CLIStore.mutate`'s rule: the write already landed on disk, so
        // rethrowing here would report failure for a change that succeeded.
        if let fresh {
            settings = fresh
            draft = draft.reseeded(from: settings, keepingAllBut: group)
        } else {
            // An installed graft too old to report the post-write state.
            // Costs the extra process rather than reseeding the draft from
            // values the save just replaced.
            do {
                _ = try await loadSettings()
                draft = draft.reseeded(from: settings, keepingAllBut: group)
            } catch {
                // Deliberately *not* reseeding. `settings` still holds the
                // pre-save record, so resetting here would put the old values
                // back into fields the user successfully saved — the write is
                // on disk and the pane would be showing that it isn't, which is
                // worse than showing a draft that still reads as unsaved.
                saveFailure[group] = Self.savedButUnreadPrefix + CLIFailure.afterLabel(error)
            }
        }
        // The signing paths are exactly what preflight checks, so a save that
        // fixes one clears its red row without being asked. Within
        // `timeLimit`, as the at-once writes' checks are.
        try? await runChecks(limited: true)
    }

    /// What a write that landed, then couldn't be read back, says first.
    nonisolated static let savedButUnreadPrefix = "Saved, but couldn't re-read your settings: "

    /// Seed the draft from the last read, unless the user is mid-edit.
    ///
    /// The background path: a re-read that landed while the pane was open must
    /// not discard what somebody was halfway through typing.
    func reseedDraftIfIdle() {
        if !draft.hasChanges { resetDraft() }
    }

    /// Make `udid` the default device, from the app pane's Change menu (spec
    /// §5b): that one setting written (`updateSettings`), the record taken
    /// from the write, and the draft reseeded only if nobody is editing
    /// (`reseedDraftIfIdle`), so an unsaved edit in Settings survives.
    func makeDefaultDevice(_ udid: String, argsOverride: [String]? = nil) async throws {
        let (_, fresh) = try await updateSettings(defaultDeviceUDID: udid, argsOverride: argsOverride)
        if let fresh {
            settings = fresh
        } else {
            // An installed graft too old to report the post-write state.
            _ = try await loadSettings()
        }
        reseedDraftIfIdle()
    }

    /// Make the Apple TV `udid` the one a tvOS app's build goes to when none
    /// is picked (`default_tv_udid`, 2.6). The iPhone and iPad default stays.
    func makeDefaultTV(_ udid: String, argsOverride: [String]? = nil) async throws {
        let (_, fresh) = try await updateSettings(defaultTVUDID: udid, argsOverride: argsOverride)
        if let fresh { settings = fresh } else { _ = try await loadSettings() }
        reseedDraftIfIdle()
    }

    /// Set the tvOS App Development profile Apple TV apps sign with when they
    /// have none of their own (`signing.tvos_profile`, 2.6).
    func setTvosProfile(_ path: String, argsOverride: [String]? = nil) async throws {
        let (_, fresh) = try await updateSettings(signingTvosProfile: path, argsOverride: argsOverride)
        if let fresh { settings = fresh } else { _ = try await loadSettings() }
        reseedDraftIfIdle()
    }

    // MARK: Settings that apply at once

    /// A value for a setting whose control writes it the moment it changes
    /// (D§6.3): Settings' pickers and its stepper. They have no Save and
    /// nothing in the draft. The write is the one their Save sent:
    /// `updateSettings` with that one field, `--set-settings` with its flag.
    enum AtOnce: Equatable {
        /// Builds › Default device: an iPhone or iPad's UDID, "" for Ask
        /// each time.
        case defaultDevice(String)
        /// Builds › Archived builds kept, per app version.
        case archiveKeep(Int)
        /// Other › Apple TV › Default Apple TV: a TV's UDID, "" for Ask each
        /// time.
        case defaultTV(String)

        /// Which setting a value is for. A setting has one value wanted at a
        /// time: a newer one replaces it.
        enum Key: CaseIterable {
            case defaultDevice, archiveKeep, defaultTV
        }

        var key: Key {
            switch self {
            case .defaultDevice: return .defaultDevice
            case .archiveKeep: return .archiveKeep
            case .defaultTV: return .defaultTV
            }
        }
    }

    /// Mirrors `config.DEFAULT_ARCHIVE_KEEP`: what Archived builds kept shows
    /// for a value on disk the CLI refuses to read, which the pane says out
    /// loud rather than papering over (`SettingsView.archiveKeepNote`).
    nonisolated static let defaultArchiveKeep = 2

    /// The newest value asked for, per setting, until it's saved or its
    /// write fails. Its control shows it meanwhile (`shown(_:)`), so a
    /// picker doesn't snap back while its write runs.
    @Published private(set) var wanted: [AtOnce.Key: AtOnce] = [:]
    /// Why a setting's last write failed, in the words Save's failure used,
    /// for the line under its control. Its next change clears it.
    @Published private(set) var atOnceFailure: [AtOnce.Key: String] = [:]
    /// The wanted values are being written (`writeWanted`).
    @Published private(set) var isApplying = false

    /// What `key`'s control shows: the value asked for while its write runs,
    /// else the saved one. An Archived builds kept the CLI can't read shows
    /// `defaultArchiveKeep`.
    func shown(_ key: AtOnce.Key) -> AtOnce {
        if let value = wanted[key] { return value }
        switch key {
        case .defaultDevice: return .defaultDevice(settings?.defaultDeviceUDID ?? "")
        case .archiveKeep: return .archiveKeep(settings?.archiveKeep ?? Self.defaultArchiveKeep)
        case .defaultTV: return .defaultTV(settings?.defaultTVUDID ?? "")
        }
    }

    /// `shown(.defaultDevice)`'s UDID: the Default device picker's selection.
    var shownDefaultDevice: String {
        if case let .defaultDevice(udid) = shown(.defaultDevice) { return udid }
        return ""
    }

    /// `shown(.archiveKeep)`'s count: the stepper's number.
    var shownArchiveKeep: Int {
        if case let .archiveKeep(keep) = shown(.archiveKeep) { return keep }
        return Self.defaultArchiveKeep
    }

    /// `shown(.defaultTV)`'s UDID: the Default Apple TV picker's selection.
    var shownDefaultTV: String {
        if case let .defaultTV(udid) = shown(.defaultTV) { return udid }
        return ""
    }

    /// What config.yaml holds for `key`, as `settings` reported it. Nil for
    /// an Archived builds kept the CLI can't read: no value matches it, so
    /// any step writes.
    private func saved(_ key: AtOnce.Key) -> AtOnce? {
        guard let settings else { return nil }
        switch key {
        case .defaultDevice: return .defaultDevice(settings.defaultDeviceUDID ?? "")
        case .archiveKeep: return settings.archiveKeep.map(AtOnce.archiveKeep)
        case .defaultTV: return .defaultTV(settings.defaultTVUDID ?? "")
        }
    }

    /// A control changed: show `value` and clear its last failure. Nothing
    /// is written until `writeWanted`, which the control calls next.
    func change(_ value: AtOnce) {
        atOnceFailure[value.key] = nil
        wanted[value.key] = value
    }

    /// `change`, then `writeWanted`. It can return before `value` is written:
    /// while another call's writes run, that call writes it, and this one
    /// returns at once. Read `wanted` and `settings` for where it stands.
    func apply(_ value: AtOnce) async {
        change(value)
        await writeWanted()
    }

    /// Write every wanted value that differs from config.yaml, one at a time,
    /// then run the checks, as Save does.
    ///
    /// While a call's writes run, another returns at once: the running one
    /// writes the newer value too, once the write in hand ends. So a newer
    /// value always lands after an older one, never under it, and a value
    /// changed several times during one write is written once, at its last.
    /// The control stays usable throughout.
    ///
    /// The writes are over before the checks start, and so is `isApplying`:
    /// a change made while `--check` runs is written by its own call, then
    /// and there, and a `--check` that never returns holds no later change
    /// unwritten. The checks run again while a write lands during them, or
    /// during any other check (that call's own are skipped, and `runChecks`
    /// runs them), so their rows end on the last write. Anything still
    /// wanted after them is written.
    ///
    /// Nothing is written with no settings read, or into a config.yaml that
    /// doesn't parse (`--set-settings` refuses it): the pane disables the
    /// controls then, and this is the belt under that.
    func writeWanted() async {
        guard !isApplying else { return }
        isApplying = true
        var wrote = false
        while let value = nextWrite() {
            wrote = true
            await write(value)
        }
        isApplying = false
        guard wrote else { return }
        // `saveDraft`'s rule: the write landed either way, and the checks
        // read the default device. Within `timeLimit`: a `--check` that
        // never answers is stopped, and this call returns, its caller's
        // rescan included (`SettingsView.writeAndRescanIfDefaultMoved`).
        // A write that lands while they run gets them once more
        // (`runChecks`).
        try? await runChecks(limited: true)
        if !isApplying, nextWrite() != nil {
            await writeWanted()
        }
    }

    /// The next wanted value to write, in `Key` order. A value config.yaml
    /// already holds is dropped, unwritten.
    private func nextWrite() -> AtOnce? {
        for key in AtOnce.Key.allCases {
            guard let value = wanted[key] else { continue }
            if settings == nil || parseError != nil || value == saved(key) {
                wanted[key] = nil
                continue
            }
            return value
        }
        return nil
    }

    /// One setting's write, through the call its Save made. A failure is
    /// said under its control in Save's words, and the control goes back to
    /// the saved value, unless a newer value is wanted: that one is written
    /// next, and this failure describes nothing on screen.
    private func write(_ value: AtOnce) async {
        let key = value.key
        do {
            let fresh: SettingsRecord?
            switch value {
            case let .defaultDevice(udid): fresh = try await updateSettings(defaultDeviceUDID: udid).fresh
            case let .archiveKeep(keep): fresh = try await updateSettings(archiveKeep: keep).fresh
            case let .defaultTV(udid): fresh = try await updateSettings(defaultTVUDID: udid).fresh
            }
            if let fresh {
                settings = fresh
            } else {
                // An installed graft too old to report the post-write state
                // (`saveDraft`'s case, in its words).
                do {
                    _ = try await loadSettings()
                } catch {
                    if wanted[key] == value {
                        atOnceFailure[key] = Self.savedButUnreadPrefix + CLIFailure.afterLabel(error)
                    }
                }
            }
            reseedDraftIfIdle()
        } catch {
            if wanted[key] == value { atOnceFailure[key] = error.localizedDescription }
        }
        // Saved or failed, this value is done; a newer one stays wanted.
        if wanted[key] == value { wanted[key] = nil }
    }

    // MARK: One write at a time

    /// How long a settings write (`updateSettings`), or the checks that end
    /// one (`runChecks`' `limited`), may run before it's stopped: 30
    /// seconds. A stuck write would otherwise hold every later one, and a
    /// `--check` that never answers would hold the checks of every write
    /// after it.
    /// Unpublished: a setting, drawn nowhere, which a test shortens.
    var timeLimit: Duration = .seconds(30)

    /// What a write stopped at `timeLimit` throws: its failure line says it
    /// (`timedOutLine`), under its control or its pair. A check stopped
    /// there doesn't throw it: its `runOnce` comes back with the stop's exit
    /// status (143 for the SIGTERM), which `check` throws as
    /// `CLIError.exited`, and that failure is dropped, as any failure of the
    /// checks that end a write is.
    struct TimedOut: LocalizedError, Equatable {
        let limit: Duration
        var errorDescription: String? { SettingsStore.timedOutLine(limit) }
    }

    /// "The save ran past 30 seconds, so Graft stopped it.": a stopped
    /// write, its number from the limit.
    nonisolated static func timedOutLine(_ limit: Duration) -> String {
        let seconds = limit.components.seconds
        return "The save ran past \(seconds) \(seconds == 1 ? "second" : "seconds"), so Graft stopped it."
    }

    /// `body`, a CLI call, within `timeLimit`. Past it, `body`'s task is
    /// canceled, and the runner stops its CLI as every Stop does: SIGTERM to
    /// the process and its children, then SIGKILL `cliStopGrace` later if it
    /// still runs (`CLIRunner.runOnce`). It ends once that run has ended, so
    /// a write can't land under the next one. A `body` that throws for the
    /// stop, as a write's `runEvents` does, throws `TimedOut` here; one that
    /// returns the run's result, as a check's `runOnce` does, returns it,
    /// with the stop's exit status (143 for the SIGTERM), for its caller to
    /// read. A call that came back with a result as the limit passed keeps
    /// it: the write landed. Canceling the caller cancels `body` too.
    private func limited<T>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let limit = timeLimit
        let outcome = LimitedOutcome<T>()
        let run = Task { @MainActor in
            do {
                outcome.result = .success(try await body())
            } catch {
                outcome.result = .failure(error)
            }
        }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, outcome.result == nil else { return }
            outcome.stopped = true
            run.cancel()
        }
        await withTaskCancellationHandler {
            await run.value
        } onCancel: {
            run.cancel()
        }
        timer.cancel()
        switch outcome.result {
        case let .success(value)?:
            return value
        case let .failure(error)?:
            throw outcome.stopped ? TimedOut(limit: limit) : error
        case nil:
            throw CancellationError()
        }
    }

    /// How many `--set-settings` have landed, and other writes of config.yaml
    /// the checks read (`configWriteLanded`), so `runChecks` can tell one
    /// landed while it ran.
    /// Unpublished: a count, drawn nowhere.
    private var writesLanded = 0

    /// A `--set-settings` is running (`takeWriteTurn`).
    /// Unpublished: bookkeeping for the turns, drawn nowhere.
    private var writeInHand = false
    /// The writes waiting for their turn, oldest first.
    /// Unpublished: bookkeeping for the turns, drawn nowhere.
    private var waitingToWrite: [CheckedContinuation<Void, Never>] = []

    /// Wait until no other `--set-settings` of this store's is running, then
    /// hold the turn until `endWriteTurn`. Turns go in the order asked.
    private func takeWriteTurn() async {
        guard writeInHand else {
            writeInHand = true
            return
        }
        await withCheckedContinuation { waitingToWrite.append($0) }
    }

    /// Hand the turn to the oldest waiting write, or free it.
    private func endWriteTurn() {
        if waitingToWrite.isEmpty {
            writeInHand = false
        } else {
            waitingToWrite.removeFirst().resume()
        }
    }

    // MARK: App Store Connect key

    /// What the last Save and test (or Remove) came to, for the App Store
    /// Connect section to show under its form. Nil before one, and after a
    /// Remove that worked with nothing to warn about.
    enum PortalResult: Equatable {
        /// The key works: App Store Connect listed this many iOS devices.
        /// `warnings` are the CLI's on the way, such as an earlier
        /// `AuthKey_<id>.p8` left in the config folder that no setting uses
        /// now (fix-check #7/#27).
        case connected(devices: Int, warnings: [String] = [])
        /// The key is gone, and the CLI warned on the way out: which sideload
        /// apps with `auto_profile` now fail to build without one.
        case removed(warnings: [String])
        /// The CLI's message and hint, on one line.
        case failed(String)
    }

    @Published private(set) var portalResult: PortalResult?
    @Published private(set) var isSavingPortal = false

    /// The section's three fields, held here for `draft`'s reason: the pane
    /// is torn down on every section change, and a half-typed Issuer ID
    /// should survive a trip to the Devices tab. Cleared once a key saves.
    struct PortalForm: Equatable {
        var keyId = ""
        var issuerId = ""
        var keyFile = ""

        var isReady: Bool { SettingsStore.portalFormReady(keyId: keyId, issuerId: issuerId, keyFile: keyFile) }

        /// The Key ID a downloaded key's filename carries (`AuthKey_<id>.p8`),
        /// for the field to start from when the user picks the file first.
        static func keyId(fromFilename name: String) -> String? {
            guard name.hasPrefix("AuthKey_"), name.hasSuffix(".p8") else { return nil }
            let id = String(name.dropFirst("AuthKey_".count).dropLast(".p8".count))
            return id.isEmpty ? nil : id
        }
    }

    @Published var portalForm = PortalForm()

    /// Whether Save and test has something to send: all three fields.
    nonisolated static func portalFormReady(keyId: String, issuerId: String, keyFile: String) -> Bool {
        ![keyId, issuerId, keyFile].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func setPortalArgs(keyId: String, issuerId: String, keyFile: String) -> [String] {
        [
            Flag.json, Flag.setPortal,
            Flag.ascKeyId, keyId.trimmingCharacters(in: .whitespaces),
            Flag.ascIssuerId, issuerId.trimmingCharacters(in: .whitespaces),
            Flag.ascKeyFile, keyFile,
        ]
    }

    /// Check the key against App Store Connect and, if it works, save it —
    /// `--set-portal`, which writes nothing when the check fails.
    ///
    /// Answers in `portalResult` rather than `lastError`: the section shows
    /// the outcome under the form it came from, and a refused key is the
    /// common case worth a sentence there, not an alert over the pane.
    func setPortal(keyId: String, issuerId: String, keyFile: String) async {
        guard !isSavingPortal else { return }
        isSavingPortal = true
        defer { isSavingPortal = false }
        do {
            let events = try await runner.runEvents(
                Self.setPortalArgs(keyId: keyId, issuerId: issuerId, keyFile: keyFile),
                failing: "Save the App Store Connect key"
            )
            var devices: Int?
            var fresh: SettingsRecord?
            for event in events {
                switch event {
                case let .portalSet(record): devices = record.devices
                case let .settings(record): fresh = record
                default: break
                }
            }
            guard let devices else {
                portalResult = .failed("Graft couldn't tell whether the key was saved. Press Save and test again.")
                return
            }
            portalResult = .connected(devices: devices, warnings: events.warningLines)
            portalForm = PortalForm()
            await adopt(fresh)
            // An app with `auto_profile` has a signing profile row that checks
            // for a key, so a key that works clears it without a Re-run —
            // `saveDraft`'s rule, and its `try?`: the key is saved either way.
            try? await runChecks()
        } catch {
            portalResult = .failed(error.localizedDescription)
        }
    }

    /// Remove the key from config.yaml (`--clear-portal`). The .p8 stays.
    ///
    /// The CLI warns, in a `log` event sourced `warning`, which sideload apps
    /// with `auto_profile` will no longer build; that goes to `portalResult`
    /// for the section's result line. A startup notice is not about Remove,
    /// so it is not shown there.
    func clearPortal() async {
        guard !isSavingPortal else { return }
        isSavingPortal = true
        defer { isSavingPortal = false }
        do {
            let events = try await runner.runEvents(
                [Flag.json, Flag.clearPortal], failing: "Remove the App Store Connect key"
            )
            let warnings = events.warningLines
            portalResult = warnings.isEmpty ? nil : .removed(warnings: warnings)
            let fresh = events.lazy.compactMap { event -> SettingsRecord? in
                if case let .settings(record) = event { return record }
                return nil
            }.first
            await adopt(fresh)
            // The same row, the other way: without a key it fails, and it
            // must not stay green over one that is gone.
            try? await runChecks()
        } catch {
            portalResult = .failed(error.localizedDescription)
        }
    }

    /// Take a writer's `settings` echo as the current state, keeping `paths`
    /// (which only `--settings` reports). Without an echo, read it — the
    /// write landed, and a failed re-read must not report it as failed.
    private func adopt(_ fresh: SettingsRecord?) async {
        if let fresh {
            settings = fresh
        } else {
            _ = try? await loadSettings()
        }
    }

    /// Throw every pending edit away and start again from the last read.
    ///
    /// Separate from `reseedDraftIfIdle` because the two want opposite things:
    /// that one does nothing while there are edits, and this one discards
    /// them. A group's Revert is `revertDraft(_:)`, which discards only that
    /// group's; the same split applies there, since Revert shows only while
    /// its group has an edit.
    func resetDraft() {
        draft = SettingsDraft(settings)
    }

    /// Put `group`'s fields back to the last read, leaving every other
    /// group's edits: that group's Revert (D§6.3).
    func revertDraft(_ group: SettingsDraft.Group) {
        draft.revert(group)
    }
}

/// `SettingsStore.limited`'s run: what `body` came back with, and whether
/// the time limit stopped it.
@MainActor
private final class LimitedOutcome<T> {
    var result: Result<T, Error>?
    var stopped = false
}
