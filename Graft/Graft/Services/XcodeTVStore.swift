import AppKit
import Foundation

/// A free Apple ID on an Apple TV, through the person's own Xcode (spec §5):
/// the setup checklist (`--xcode-tv-status`), choosing among Xcode's free
/// teams (`--xcode-tv-team`), and a row's action, which only opens Xcode or
/// its page in the Mac App Store.
///
/// **Ready means buildable** (R25). A build goes by config.yaml's
/// `xcode_tv.team_id`, and Xcode's one free team stands in for the checklist
/// without being saved. So when a status comes back ready with its team
/// unsaved, the store saves that team (`--xcode-tv-team`) and reads the
/// status again, with no click: it only records the one free Apple ID Xcode
/// already has. `isReady` waits for that. A save that fails is said on
/// Settings' row (`saveFailure`), with no alert.
///
/// **Day 7** (spec §5.6). Each Apple TV app signed through Xcode has a
/// profile that ends 7 days on, read from `--delivery-state --device`
/// (`profile_expires`, `loadExpiries`). Re-sign runs `--resign-tv`
/// (`resign`), which holds Graft's busy slot while it runs. The window's
/// hourly loop (`resignLoopStep`) runs it for each app whose profile has
/// ended while Graft isn't busy, in the background too: whether the TV
/// answers is `--resign-tv`'s to find out as it runs. It wakes 2 minutes
/// after the earliest expiry (`nextResignWake`). Its passes run in a task of
/// the store's own, so the loop starting again never stops one halfway. A
/// failure is said on that app's row (`resignMessages`), never as an alert.
///
/// **An app the person deleted from the TV** (spec §5.6). The loop's
/// `--resign-tv` passes `--if-installed`, so the CLI asks Xcode first whether
/// the TV still has the app; Re-sign, the button, doesn't ask. One the TV
/// doesn't have is marked removed at its current expiry (`removed`, in memory
/// only: a Graft opened again asks once more). Its row says so in place of
/// "Stopped opening", and the loop leaves it alone until its recorded expiry
/// changes or Re-sign is pressed.
///
/// **It checks at most once every 5 s** for one TV (`refresh(tv:)`), however
/// often a page appears or the window comes forward: each check reads Xcode's
/// tools.
@MainActor
final class XcodeTVStore: ObservableObject {
    /// The last answer, or nil before the first.
    @Published private(set) var status: XcodeTVStatus?
    /// Why saving Xcode's team failed, in the CLI's words; nil once one
    /// saves, or none was tried.
    @Published private(set) var saveFailure: String?
    /// Why the last check failed, in the CLI's words, or "Check Xcode's
    /// setup failed" when it said nothing, answer included; nil once one
    /// answered.
    @Published private(set) var checkFailure: String?

    /// One app installed on one Apple TV: what a profile's expiry belongs to.
    struct Install: Hashable {
        let tv: String
        let app: String
    }

    /// When each free-signed install's profile ends, as the log recorded it.
    @Published private(set) var expiries: [Install: Date] = [:]
    /// Why the last re-sign of an install failed, in the CLI's words; gone
    /// once one starts.
    @Published private(set) var resignMessages: [Install: String] = [:]
    /// The installs being re-signed now.
    @Published private(set) var resigning: Set<Install> = []
    /// The installs the automatic re-sign found missing from their TV (the
    /// person deleted the app there), each with the expiry it was found at.
    /// A different expiry, or a Re-sign press, clears one.
    @Published private(set) var removed: [Install: Date] = [:]

    /// How often one TV is checked, at most.
    static let throttle: TimeInterval = 5

    /// What a check is called in its failure: "Check Xcode's setup failed"
    /// when the CLI says nothing of why (`CLIError`).
    private static let checkLabel = "Check Xcode's setup"

    let runner: CLIRunner
    /// Unpublished: a callback, not state. Opens Xcode, or its page in the
    /// Mac App Store (`XcodeTVLinks.open` in the app; a recorder in a test).
    let openURL: @MainActor (URL) -> Void
    /// Unpublished: the clock the throttle reads; a test's own.
    let now: () -> Date
    /// Unpublished: what keeps macOS from ending Graft while a re-sign signs
    /// and installs (`TerminationHold`); a test's own.
    let hold: TerminationHold
    /// Unpublished: the window's busy slot (`ConfigStore.busy`), which a
    /// re-sign holds while it runs (`resign`), as a build does. Nil in a test
    /// of something else.
    let config: ConfigStore?
    /// Unpublished: bookkeeping. The pass running now (`runPass`), so a second
    /// one (the hourly loop and a freed busy slot can both start one) does
    /// nothing: two re-signs at once would install twice.
    private var pass: Task<Void, Never>?
    /// Unpublished: bookkeeping. Wakes in a row that checked the setup again
    /// and found it still not ready (`resignLoopStep`).
    private var notReadyWakes = 0
    /// Unpublished: bookkeeping. The TV the last check asked about, and
    /// when it started.
    private var lastCheck: (tv: String?, at: Date)?
    /// Unpublished: bookkeeping. Which check may still set `status`: a
    /// newer one moves it on, so an older answer landing late changes nothing.
    private var generation = 0

    init(runner: CLIRunner, open: @escaping @MainActor (URL) -> Void, now: @escaping () -> Date = Date.init,
         hold: TerminationHold = .shared, config: ConfigStore? = nil) {
        self.runner = runner
        self.openURL = open
        self.now = now
        self.hold = hold
        self.config = config
    }

    /// Every row ok, and the team builds use saved (R25).
    var isReady: Bool { Self.isReady(status) }

    nonisolated static func isReady(_ status: XcodeTVStatus?) -> Bool {
        status.map { $0.ready && $0.teamSaved } ?? false
    }

    /// What an Apple TV control's gate reads: checking until the first
    /// answer lands (a check is on its way from wherever the gate is shown),
    /// and not ready once one failed to come.
    var readiness: XcodeTVReadiness { Self.readiness(status, checkFailed: checkFailure != nil) }

    nonisolated static func readiness(_ status: XcodeTVStatus?, checkFailed: Bool) -> XcodeTVReadiness {
        if isReady(status) { return .ready }
        return status == nil && !checkFailed ? .checking : .needsSetup
    }

    /// The `tv-in-graft` row asks for a Default Apple TV (several are paired,
    /// none is the default): Settings' Default Apple TV picker is how, so it
    /// stays open for it.
    var asksForDefaultTV: Bool {
        status?.rows.contains {
            $0.key == XcodeTVRow.tvInGraft && !$0.ok && $0.fix != nil && $0.action == nil
        } ?? false
    }

    /// Check again, unless this TV was checked less than `throttle` ago.
    /// `tv` nil asks about the default Apple TV.
    func refresh(tv: String?) async {
        if let last = lastCheck, last.tv == tv, now().timeIntervalSince(last.at) < Self.throttle { return }
        await check(tv: tv, saving: true)
    }

    /// Use `id`, one of Xcode's free teams, for Apple TV builds. Throws the
    /// CLI's refusal (a paid team, one Xcode doesn't list); the picker says
    /// it under itself. Checks again once saved.
    func chooseTeam(_ id: String) async throws {
        try await save(team: id)
        saveFailure = nil
        await check(tv: lastCheck?.tv, saving: false)
    }

    /// A row's action: opens Xcode, or Xcode's page in the Mac App Store.
    /// The other two are the views' (the picker, the Add Apple TV sheet), so
    /// nothing happens here for them, and nothing runs a step for the person.
    func open(_ action: XcodeTVAction) {
        guard let url = Self.link(for: action, status: status) else { return }
        openURL(url)
    }

    /// What `action` opens, or nil for none: the Xcode the status found, or
    /// Xcode's page in the Mac App Store.
    nonisolated static func link(for action: XcodeTVAction, status: XcodeTVStatus?) -> URL? {
        switch action {
        case .getXcode: return XcodeTVText.appStorePage
        case .openXcode: return status?.xcodePath.map { URL(fileURLWithPath: $0) }
        case .chooseTeam, .addAppleTV: return nil
        }
    }

    /// `saving`: whether a ready answer with its team unsaved saves it. Not
    /// on the check right after a save, so a CLI that still says unsaved
    /// can't make a loop.
    private func check(tv: String?, saving: Bool) async {
        lastCheck = (tv, now())
        generation += 1
        let mine = generation
        var args = [CLIContract.Flag.json, CLIContract.Flag.xcodeTVStatus]
        if let tv { args += [CLIContract.Flag.device, tv] }
        let found: XcodeTVStatus
        do {
            let answer = try await runner.run(args, failing: Self.checkLabel) { event in
                if case let .xcodeTVStatus(status) = event { return status }
                return nil
            }
            // A run that exits 0 with no answer is a failed check too, in
            // the words of one that failed without saying why. Left at nil
            // with no failure, every gate would say "Checking Xcode…" for
            // good.
            guard let answer else { throw CLIError.reported("\(Self.checkLabel) failed") }
            found = answer
        } catch {
            guard mine == generation else { return }
            checkFailure = error.localizedDescription
            return
        }
        guard mine == generation else { return }
        status = found
        checkFailure = nil
        // Saved since, by a pick or by hand: the old failure is moot.
        if found.teamSaved { saveFailure = nil }
        guard saving, found.ready, !found.teamSaved, let team = found.teamID else { return }
        do {
            try await save(team: team)
            saveFailure = nil
        } catch {
            saveFailure = error.localizedDescription
            return
        }
        await check(tv: tv, saving: false)
    }

    // MARK: Day 7

    /// Read the profile expiries of every app installed on each of `tvs`,
    /// replacing what the store held for them. A TV whose read fails keeps its
    /// old dates: stale is closer to the truth than none.
    func loadExpiries(tvs: [String]) async {
        for tv in tvs {
            let events: [BuildEvent]
            do {
                events = try await runner.runEvents(
                    [CLIContract.Flag.json, CLIContract.Flag.deliveryState, CLIContract.Flag.device, tv],
                    failing: "Read delivery state")
            } catch {
                continue
            }
            var read: [Install: Date] = [:]
            for case let .deliveryState(record) in events {
                if let date = record.profileExpiresDate { read[Install(tv: tv, app: record.app)] = date }
            }
            for key in expiries.keys where key.tv == tv && read[key] == nil {
                expiries[key] = nil
                resignMessages[key] = nil
                removed[key] = nil
            }
            // A new date is a re-sign (or a build, or a Re-install) that worked:
            // what an earlier re-sign said no longer holds, and the app is on
            // the TV again.
            for (key, date) in read where expiries[key] != date {
                expiries[key] = date
                resignMessages[key] = nil
                removed[key] = nil
            }
        }
    }

    /// What `app`'s row on `tv` says: its expiry line, its tone, whether a
    /// re-sign is running and why the last failed; nil with no recorded expiry.
    /// Once its profile has ended, an app the TV doesn't have says so
    /// (`XcodeTVExpiry.removed`) in the normal tone, in place of "Stopped
    /// opening".
    func rowExpiry(app: String, tv: String, now: Date, calendar: Calendar = .current) -> XcodeTVRowExpiry? {
        let key = Install(tv: tv, app: app)
        guard let expires = expiries[key] else { return nil }
        if isRemoved(key), XcodeTVExpiry.isExpired(expires, now: now) {
            return XcodeTVRowExpiry(text: XcodeTVExpiry.removed, tone: .normal, resigning: resigning.contains(key),
                                    message: resignMessages[key], removed: true)
        }
        let line = XcodeTVExpiry.text(expires: expires, now: now, calendar: calendar)
        return XcodeTVRowExpiry(text: line.text, tone: line.tone, resigning: resigning.contains(key),
                                message: resignMessages[key])
    }

    /// Whether `key` was found missing from its TV at the expiry it has now.
    private func isRemoved(_ key: Install) -> Bool {
        guard let at = removed[key] else { return false }
        return expiries[key] == at
    }

    /// Re-sign `app` on `tv`: `--resign-tv`, which signs the archive again
    /// through Xcode and installs it. Reads the dates again after, so the row
    /// shows the new one. A failure is the row's message, never thrown.
    ///
    /// It holds Graft's busy slot while it runs (`ConfigStore.beginResign`),
    /// as a build does: no build starts halfway through it, and it can't put
    /// an older archive back over a newer build. With the slot taken it does
    /// nothing; Re-sign is off then.
    ///
    /// A TV that didn't answer `--resign-tv`'s browse signs nothing and keeps
    /// its date (`build-end` waiting). A press says so on the row; the loop's
    /// pass (`quiet`) says nothing, and tries again within the hour.
    ///
    /// The loop's pass passes `--if-installed`: an app the person deleted from
    /// the TV comes back `not_on_tv`, with nothing signed, and is marked
    /// removed at its current expiry, with nothing said on the row but its
    /// line (`rowExpiry`). A press doesn't ask, and clears the mark: the person
    /// asked for the app back.
    func resign(app: String, tv: String, quiet: Bool = false) async {
        let key = Install(tv: tv, app: app)
        guard !resigning.contains(key) else { return }
        if let config {
            guard config.beginResign(appName: app) else { return }
        }
        defer { config?.endResign(appName: app) }
        resigning.insert(key)
        resignMessages[key] = nil
        if !quiet { removed[key] = nil }
        defer { resigning.remove(key) }
        let args = [CLIContract.Flag.json, CLIContract.Flag.resignTV, app, CLIContract.Flag.device, tv]
            + (quiet ? [CLIContract.Flag.ifInstalled] : [])
        let output: String
        do {
            // Held against a quit: a Graft ended halfway orphans the CLI
            // mid-sign or mid-install (`TerminationHold`).
            let runner = runner
            output = try await hold.holding(TerminationHold.resigning) {
                try await runner.runOutput(args, failing: "Re-sign \(app)")
            }
        } catch {
            resignMessages[key] = error.localizedDescription
            return
        }
        if Self.notOnTV(output) {
            removed[key] = expiries[key]
            return
        }
        if let waiting = Self.waitingSentence(output.buildEvents()) {
            if !quiet { resignMessages[key] = waiting }
            return
        }
        await loadExpiries(tvs: [tv])
    }

    /// The sentence of a `--resign-tv` whose TV didn't answer (`build-end`
    /// waiting: nothing was signed), or nil.
    nonisolated static func waitingSentence(_ events: [BuildEvent]) -> String? {
        for case let .buildEnd(_, ok, error, _, _, waiting, _) in events where !ok && waiting {
            return error ?? ""
        }
        return nil
    }

    /// Whether `output`, `--resign-tv --if-installed`'s JSON Lines, has a
    /// `build-end` with `not_on_tv: true`: the TV doesn't have the app, and
    /// nothing was signed. Read from the lines themselves, beside the events:
    /// `.buildEnd`'s seven fields are matched by position across the app, and
    /// an eighth would change every one of those patterns for this one reader.
    nonisolated static func notOnTV(_ output: String) -> Bool {
        output.split(separator: "\n", omittingEmptySubsequences: true).contains { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            else { return false }
            return object["type"] as? String == "build-end" && object["not_on_tv"] as? Bool == true
        }
    }

    /// The installs whose profile has ended, in a fixed order: not one the
    /// TV was found without at the expiry it has now (`removed`), which waits
    /// for its expiry to change.
    private var dueInstalls: [Install] {
        expiries.filter { XcodeTVExpiry.isExpired($0.value, now: now()) && !isRemoved($0.key) }
            .keys.sorted { ($0.tv, $0.app) < ($1.tv, $1.app) }
    }

    /// Re-sign each app whose profile has ended, one at a time, in a fixed
    /// order, unless Graft is `busy` with a build or an update.
    func resignDueApps(busy: Bool) async {
        guard !busy else { return }
        await runPass { store in await store.resignDue() }
    }

    /// A freed busy slot's pass: the dates read again first, so a build,
    /// Re-install or update that just renewed an app isn't signed again on a
    /// date from before it, then each app due is re-signed.
    func refreshAndResignDue(tvs: [String], busy: Bool) async {
        guard !busy else { return }
        await runPass { store in
            await store.loadExpiries(tvs: tvs)
            await store.resignDue()
        }
    }

    /// How long the loop waits after the first check that finds Xcode's setup
    /// not ready with an app due. A second one in a row waits the normal wake.
    static let notReadyWake: TimeInterval = 60

    /// One wake of the window's hourly loop over `tvs`, every Apple TV paired
    /// in Graft: the dates read again, then each app whose profile has ended
    /// re-signed (`resign`, quietly), unless Graft is `busy`. Returns how long
    /// to sleep.
    ///
    /// Until Xcode's setup is ready nothing is re-signed. When an app is due
    /// then, the setup is checked again (`refresh`), once a wake, so a check
    /// that failed at launch (devicectl timing out, say) doesn't hold the
    /// loop until a page or the window comes forward. With nothing due, Xcode
    /// isn't asked. A setup that is still not ready after that gets one quick
    /// retry (`notReadyWake`), then the normal wake, so Xcode isn't read every
    /// minute for as long as it stays so.
    func resignLoopStep(tvs: [String], busy: Bool) async -> TimeInterval {
        guard !busy else { return nextResignWake(now: now()) }
        await runPass { store in
            await store.loadExpiries(tvs: tvs)
            if !store.isReady {
                guard !store.dueInstalls.isEmpty else { return }
                await store.refresh(tv: nil)
                guard store.isReady else { return }
            }
            await store.resignDue()
        }
        guard !isReady, !dueInstalls.isEmpty else {
            notReadyWakes = 0
            return nextResignWake(now: now())
        }
        notReadyWakes += 1
        return notReadyWakes == 1 ? Self.notReadyWake : nextResignWake(now: now())
    }

    private func resignDue() async {
        for key in dueInstalls {
            await resign(app: key.app, tv: key.tv, quiet: true)
        }
    }

    /// Run `work` as the one pass at a time, and wait for it; with a pass
    /// already running, return at once, having done nothing. It runs in a task
    /// of the store's own, not the caller's, so the caller's being canceled
    /// (the window's loop starting again when the TVs paired in Graft change,
    /// or the window going) never cancels a `--resign-tv` halfway through
    /// signing or installing: it finishes, held against a quit (`resign`),
    /// whose Quit Anyway still stops it.
    private func runPass(_ work: @escaping @MainActor (XcodeTVStore) async -> Void) async {
        guard pass == nil else { return }
        let task = Task { @MainActor in
            await work(self)
            self.pass = nil
        }
        pass = task
        await task.value
    }

    /// How long the loop sleeps next (`XcodeTVExpiry.nextWake`).
    func nextResignWake(now: Date) -> TimeInterval {
        XcodeTVExpiry.nextWake(expiries: Array(expiries.values), now: now)
    }

    private func save(team: String) async throws {
        _ = try await runner.runEvents([CLIContract.Flag.json, CLIContract.Flag.xcodeTVTeam, team],
                                       failing: "Use team \(team)")
    }
}

/// What a checklist row's action opens, in the app: Xcode, or its page in
/// the Mac App Store. `GraftApp` passes `open(_:)` to the window, which
/// hands it to `XcodeTVStore`.
enum XcodeTVLinks {
    /// Never in a test host (`AdminShell.insideTests`): a press in a test
    /// opens nothing, whatever the code under test does. Never mutate the
    /// check (`NoRealDefaultsTests`).
    static func open(_ url: URL) {
        guard !AdminShell.insideTests else { return }
        NSWorkspace.shared.open(url)
    }
}
