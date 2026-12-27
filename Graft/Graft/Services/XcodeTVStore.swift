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
/// **Each Apple TV's own answer.** `--xcode-tv-status` answers for one TV:
/// the one asked about (`--device`), or with none the TV a build would go
/// to (the default, or the only one paired). The answer doesn't say which,
/// so each is kept as the TV asked about's (`answers`; nil is the default),
/// with its own failure, its own 5 s between checks and its own generation.
/// A TV's page draws its own answer, checking until it lands, and a check
/// of the default leaves another TV's be (`readiness(for:)`). The rows about
/// Xcode and its Apple ID are the same in every answer, and are read from
/// the newest, any TV's (`accountReadiness`). A TV forgotten in Graft loses
/// its answer, its failure and its 5 s (`setScope`).
///
/// **Day 7** (spec §5.6). Each Apple TV app signed through Xcode has a
/// profile that ends 7 days on, read from `--delivery-state --device`
/// (`profile_expires`, `loadExpiries`). Re-sign runs `--resign-tv`
/// (`resign`), which holds Graft's busy slot while it runs. The window's
/// hourly loop (`resignLoopStep`) runs it for each app whose profile has
/// ended while Graft isn't busy, in the background too: whether the TV
/// answers is `--resign-tv`'s to find out as it runs. It re-signs on a TV
/// once Xcode's setup is ready for that TV, by its own answer; a TV that
/// isn't ready holds back its own apps alone. It covers the TVs paired in
/// Graft (`resignScope`): a forgotten TV's apps leave it. It wakes 2 minutes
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
/// tools. A forced check doesn't wait. A refresh while that TV's check runs
/// waits for it, with no second run (`join`).
///
/// **A check no page waits for stops, and leaves nothing behind.** A check
/// runs in a task of the store's own, so the page that started it leaving
/// doesn't stop it while another page still waits for it. Once every
/// refresh waiting for it is canceled (its page left, its sheet closed), it
/// stops: CLIRunner sends its CLI SIGTERM, which says nothing of Xcode's
/// setup. So it records nothing, no answer and no failure, and its 5 s are
/// cleared: the next visit checks at once (`keeps`).
@MainActor
final class XcodeTVStore: ObservableObject {
    /// Each Apple TV's last answer, by the TV asked about: its UDID, or nil
    /// for the default one. A TV has none until its first lands.
    @Published private(set) var answers: [String?: XcodeTVStatus] = [:]
    /// The newest answer, any TV's: the rows about Xcode and its Apple ID,
    /// the same in each, are read from it (`accountReadiness`).
    @Published private(set) var newestAnswer: XcodeTVStatus?
    /// Why saving Xcode's team failed, in the CLI's words; nil once one
    /// saves, or none was tried.
    @Published private(set) var saveFailure: String?
    /// Why each TV's last check failed, by the TV asked about, in the CLI's
    /// words, or "Check Xcode's setup failed" when it said nothing, answer
    /// included; gone once one answered.
    @Published private(set) var checkFailures: [String?: String] = [:]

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
    /// Unpublished: bookkeeping. When each TV's last check started, by the
    /// TV asked about (`refresh`'s 5 s).
    private var checkedAt: [String?: Date] = [:]
    /// Unpublished: bookkeeping. Which check of each TV may still set its
    /// answer: a newer one moves it on, so an older answer landing late
    /// changes nothing.
    private var generations: [String?: Int] = [:]
    /// Each TV's check while it runs, by the TV asked about (`start`): a
    /// refresh then waits for it (`join`), and the checklist and the gates
    /// show it checking (`isChecking`).
    @Published private var running: [String?: RunningCheck] = [:]

    /// One TV's check while it runs: its task, the store's own and no
    /// page's, and how many refreshes wait for it (`join`).
    @MainActor
    private final class RunningCheck {
        var task: Task<Void, Never>?
        var waiting = 0

        /// Canceled once no refresh waited for it (`leave`), with its CLI
        /// still exiting: it records nothing (`keeps`), so it's no check to
        /// wait for.
        var stopping: Bool { task?.isCancelled ?? false }

        /// A refresh waiting for it was canceled. With none left waiting,
        /// the check stops (`keeps`).
        func leave() {
            waiting -= 1
            if waiting <= 0 { task?.cancel() }
        }
    }
    /// Unpublished: bookkeeping. The Apple TVs the Day 7 loop covers, as the
    /// window last handed them (`resignLoopStep`, `refreshAndResignDue`):
    /// every one paired in Graft; empty with none (`endResignScope`). Nil
    /// before then, when every TV counts.
    private var resignScope: Set<String>?

    init(runner: CLIRunner, open: @escaping @MainActor (URL) -> Void, now: @escaping () -> Date = Date.init,
         hold: TerminationHold = .shared, config: ConfigStore? = nil) {
        self.runner = runner
        self.openURL = open
        self.now = now
        self.hold = hold
        self.config = config
    }

    /// `tv`'s last answer, or nil before its first; `tv` nil is the default
    /// Apple TV. Another TV's answer never stands in.
    func status(for tv: String?) -> XcodeTVStatus? { answers[tv] }

    /// The default Apple TV's last answer (`status(for: nil)`).
    var status: XcodeTVStatus? { status(for: nil) }

    /// Why `tv`'s last check failed, or nil.
    func checkFailure(for tv: String?) -> String? { checkFailures[tv] }

    /// Why the default Apple TV's last check failed (`checkFailure(for: nil)`).
    var checkFailure: String? { checkFailure(for: nil) }

    /// Every row of `tv`'s answer ok, and the team builds use saved (R25).
    func isReady(for tv: String?) -> Bool { Self.isReady(status(for: tv)) }

    /// `isReady(for:)` the default Apple TV.
    var isReady: Bool { isReady(for: nil) }

    nonisolated static func isReady(_ status: XcodeTVStatus?) -> Bool {
        status.map { $0.ready && $0.teamSaved } ?? false
    }

    /// What an Apple TV control's gate reads for `tv`, the TV it acts on:
    /// checking until that TV's first answer lands (a check is on its way
    /// from wherever the gate is shown), and not ready once one failed to
    /// come, unless it's being tried again. A ready answer whose team isn't
    /// saved yet reads as checking while its check runs, never Needs setup:
    /// that check saves the team, then checks again (`check`).
    func readiness(for tv: String?) -> XcodeTVReadiness {
        Self.readiness(status(for: tv), checkFailed: checkFailure(for: tv) != nil, checking: isChecking(tv))
    }

    /// `readiness(for:)` the default Apple TV.
    var readiness: XcodeTVReadiness { readiness(for: nil) }

    /// `checking`: a check of the TV is running.
    nonisolated static func readiness(_ status: XcodeTVStatus?, checkFailed: Bool,
                                      checking: Bool = false) -> XcodeTVReadiness {
        if isReady(status) { return .ready }
        guard let status else { return checkFailed && !checking ? .needsSetup : .checking }
        return status.ready && checking ? .checking : .needsSetup
    }

    /// Whether a check of `tv` is running.
    func isChecking(_ tv: String?) -> Bool { running[tv] != nil }

    /// Where the rows about Xcode and its Apple ID stand
    /// (`XcodeTVRow.accountKeys`), from the newest answer, any TV's: they're
    /// the same in each. Checking until one lands, and not ready once a
    /// check failed with none. Settings' Default Apple TV picker reads it,
    /// so a row about a TV never locks it.
    var accountReadiness: XcodeTVReadiness {
        if let newestAnswer { return Self.accountReady(newestAnswer) ? .ready : .needsSetup }
        return checkFailures.isEmpty ? .checking : .needsSetup
    }

    /// What Add App reads for an Apple TV IPA: the rows about Xcode and its
    /// Apple ID (`accountReadiness`), and the team builds use saved, from the
    /// newest answer, any TV's. Adding one needs Xcode's route saved
    /// (config.yaml's `xcode_tv`, the CLI's `Config.require_delivery`), never a TV, so
    /// no row about a TV holds it: not with several TVs and no default, nor
    /// with the default still to set up. A ready answer whose team isn't
    /// saved reads as checking while a check runs, as `readiness` does: that
    /// check saves it (`check`).
    var addReadiness: XcodeTVReadiness {
        guard accountReadiness == .ready, let newestAnswer, !newestAnswer.teamSaved else { return accountReadiness }
        return newestAnswer.ready && !running.isEmpty ? .checking : .needsSetup
    }

    /// Whether `status` has every row about Xcode and its Apple ID, each ok.
    nonisolated static func accountReady(_ status: XcodeTVStatus?) -> Bool {
        guard let rows = status?.rows else { return false }
        return XcodeTVRow.accountKeys.allSatisfy { key in rows.contains { $0.key == key && $0.ok } }
    }

    /// The default Apple TV's `tv-in-graft` row asks for a Default Apple TV
    /// (several are paired, none is the default): Settings' Default Apple TV
    /// picker is how, so it stays open for it.
    var asksForDefaultTV: Bool {
        status?.rows.contains(where: \.asksForDefaultTV) ?? false
    }

    /// Check `tv` again, unless it was checked less than `throttle` ago and
    /// the check isn't `force`d. `tv` nil asks about the default Apple TV.
    /// While a check of `tv` runs, it waits for that one, unless `force`d:
    /// a forced check starts at once, and its answer is the one kept, since
    /// the running one may be about the TV that was the default. Returns
    /// once the newest check of `tv` has ended. Called canceled, it does
    /// nothing. A check that's stopping counts as none: one page's check
    /// canceled and another's for the same TV starting in the same update
    /// checks again, rather than wait on a check that records nothing.
    func refresh(tv: String?, force: Bool = false) async {
        guard !Task.isCancelled else { return }
        let current = running[tv]
        if force || current?.stopping != false {
            // A stopping check's 5 s don't count either: they're cleared
            // only once its CLI has exited (`keeps`).
            if !force, current == nil, let at = checkedAt[tv], now().timeIntervalSince(at) < Self.throttle { return }
            start(tv: tv, saving: true)
        }
        await join(tv)
    }

    /// Use `id`, one of Xcode's free teams, for Apple TV builds. Throws the
    /// CLI's refusal (a paid team, one Xcode doesn't list); the picker says
    /// it under itself. Checks `tv` again once saved: the TV whose checklist
    /// the picker is on (nil, the default).
    func chooseTeam(_ id: String, tv: String? = nil) async throws {
        try await save(team: id)
        saveFailure = nil
        start(tv: tv, saving: false)
        await join(tv)
    }

    /// A row's action on `tv`'s checklist: opens the Xcode its answer found,
    /// or Xcode's page in the Mac App Store. The other two are the views'
    /// (the picker, the Add Apple TV sheet), so nothing happens here for
    /// them, and nothing runs a step for the person.
    func open(_ action: XcodeTVAction, tv: String? = nil) {
        guard let url = Self.link(for: action, status: status(for: tv)) else { return }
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

    /// Start a check of `tv` (`check`), in a task of the store's own, not
    /// any page's: a page leaving stops it only once no refresh waits for it
    /// (`join`). A check of `tv` already running carries on, but its answer
    /// is dropped: this one is the newer (`generations`).
    private func start(tv: String?, saving: Bool) {
        checkedAt[tv] = now()
        let mine = (generations[tv] ?? 0) + 1
        generations[tv] = mine
        let entry = RunningCheck()
        running[tv] = entry
        entry.task = Task { [weak self] in
            guard let self else { return }
            await self.check(tv: tv, generation: mine, saving: saving)
            if self.running[tv] === entry { self.running[tv] = nil }
        }
    }

    /// Wait for `tv`'s check while one runs, and for a newer one started
    /// before it ends. A refresh canceled while it waits stops waiting on it
    /// (`RunningCheck.leave`), though it returns only once that check ends.
    private func join(_ tv: String?) async {
        while !Task.isCancelled, let entry = running[tv] {
            entry.waiting += 1
            await withTaskCancellationHandler {
                await entry.task?.value
            } onCancel: {
                Task { @MainActor in entry.leave() }
            }
        }
    }

    /// The `mine`th check of `tv` (`start`). `saving`: whether a ready
    /// answer with its team unsaved saves it, then checks again. Not on the
    /// check after a pick (`chooseTeam`), nor on the one after a save, so a
    /// CLI that still says unsaved can't make a loop.
    private func check(tv: String?, generation mine: Int, saving: Bool) async {
        guard let found = await ask(tv: tv, generation: mine),
              saving, found.ready, !found.teamSaved, let team = found.teamID else { return }
        do {
            try await save(team: team)
        } catch {
            if keeps(tv: tv, generation: mine) { saveFailure = error.localizedDescription }
            return
        }
        saveFailure = nil
        guard keeps(tv: tv, generation: mine) else { return }
        _ = await ask(tv: tv, generation: mine)
    }

    /// Run `--xcode-tv-status` for `tv`, and record its answer, or why it
    /// failed, while the `mine`th check counts (`keeps`). The answer it
    /// recorded, or nil.
    private func ask(tv: String?, generation mine: Int) async -> XcodeTVStatus? {
        var args = [CLIContract.Flag.json, CLIContract.Flag.xcodeTVStatus]
        if let tv { args += [CLIContract.Flag.device, tv] }
        let outcome: Result<XcodeTVStatus, Error>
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
            outcome = .success(answer)
        } catch {
            outcome = .failure(error)
        }
        guard keeps(tv: tv, generation: mine) else { return nil }
        switch outcome {
        case let .failure(error):
            checkFailures[tv] = error.localizedDescription
            return nil
        case let .success(found):
            answers[tv] = found
            newestAnswer = found
            checkFailures[tv] = nil
            // Saved since, by a pick or by hand: the old failure is moot.
            if found.teamSaved { saveFailure = nil }
            return found
        }
    }

    /// Whether the `mine`th check of `tv` still records what it finds: not
    /// once a newer one started, nor once it was canceled, when no refresh
    /// waits for it any more (`join`). CLIRunner stopped its CLI then (exit
    /// 143, or a CancellationError before it started), which says nothing of
    /// Xcode's setup. A canceled check also clears its 5 s, so the next
    /// visit checks at once.
    private func keeps(tv: String?, generation mine: Int) -> Bool {
        guard mine == generations[tv] else { return false }
        guard Task.isCancelled else { return true }
        checkedAt[tv] = nil
        return false
    }

    // MARK: Day 7

    /// Read the profile expiries of every app installed on each of `tvs`,
    /// replacing what the store held for them. A TV whose read fails keeps its
    /// old dates: stale is closer to the truth than none.
    ///
    /// A TV that left the loop's scope (`resignScope`: forgotten in Graft),
    /// and isn't one of `tvs`, loses its dates, messages and marks: nothing
    /// is re-signed on it, and its old message doesn't come back if it's
    /// paired again.
    func loadExpiries(tvs: [String]) async {
        let asked = Set(tvs)
        for key in Set(expiries.keys).union(resignMessages.keys).union(removed.keys)
        where !inScope(key.tv) && !asked.contains(key.tv) {
            expiries[key] = nil
            resignMessages[key] = nil
            removed[key] = nil
        }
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

    /// Whether `key` was found missing from its TV at the expiry recorded
    /// for it (`expiries`).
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
            // A TV forgotten while it ran keeps nothing: no message comes
            // back if it's paired again.
            if inScope(tv) { resignMessages[key] = error.localizedDescription }
            return
        }
        guard inScope(tv) else { return }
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

    /// The loop's scope (`resignScope`) becomes `tvs`, the Apple TVs paired
    /// in Graft. A TV that was in it and isn't (forgotten) loses its answer,
    /// its failure and its 5 s, as its dates do (`loadExpiries`): paired
    /// again, its checklist draws no answer from before until its own check
    /// lands. A check of it still running records nothing (`generations`),
    /// and a refresh after this starts one of its own rather than wait for
    /// that one (`running`). Before the window first hands the store its TVs,
    /// none was covered, so none goes.
    private func setScope(_ tvs: Set<String>) {
        for tv in (resignScope ?? []).subtracting(tvs) {
            answers[tv] = nil
            checkFailures[tv] = nil
            checkedAt[tv] = nil
            generations[tv] = (generations[tv] ?? 0) + 1
            running[tv] = nil
        }
        resignScope = tvs
    }

    /// Whether `tv` is one the loop covers (`resignScope`); any TV before
    /// the window first hands it its TVs.
    private func inScope(_ tv: String) -> Bool {
        resignScope?.contains(tv) ?? true
    }

    /// The installs whose profile has ended, on a TV the loop covers, in a
    /// fixed order: not one the TV was found without at its recorded expiry
    /// (`removed`), which waits for its expiry to change.
    private var dueInstalls: [Install] {
        expiries.filter { inScope($0.key.tv) && XcodeTVExpiry.isExpired($0.value, now: now()) && !isRemoved($0.key) }
            .keys.sorted { ($0.tv, $0.app) < ($1.tv, $1.app) }
    }

    /// Re-sign each app whose profile has ended, one at a time, in a fixed
    /// order, unless Graft is `busy` with a build or an update. It asks
    /// nothing of Xcode's setup: the loop's passes are the ones that do.
    func resignDueApps(busy: Bool) async {
        guard !busy else { return }
        await runPass { store in await store.resignDue { _ in true } }
    }

    /// The window's Day 7 loop covers no Apple TV: the last one paired in
    /// Graft was forgotten, or the account isn't a free Apple ID. An empty
    /// scope: a pass running skips the apps it has left, and every TV's
    /// dates, messages and marks go, and so do the answers of the TVs it
    /// covered (`setScope`).
    func endResignScope() {
        setScope([])
        expiries = [:]
        resignMessages = [:]
        removed = [:]
    }

    /// A freed busy slot's pass over `tvs`, the Apple TVs paired in Graft:
    /// the dates read again first, so a build, Re-install or update that just
    /// renewed an app isn't signed again on a date from before it, then each
    /// app due is re-signed on a TV ready by its own answer, as the hourly
    /// loop does (`readyAsking`). So an app whose profile ended while a build
    /// held the slot is re-signed once the build ends, though only the
    /// default's answer was seen: the loop's wake for it passed while Graft
    /// was busy, and its next is up to an hour off.
    func refreshAndResignDue(tvs: [String], busy: Bool) async {
        setScope(Set(tvs))
        guard !busy else { return }
        await runPass { store in
            await store.loadExpiries(tvs: tvs)
            await store.resignDue { tv in await store.readyAsking(tv) }
        }
    }

    /// Whether Xcode's setup is ready for `tv`, by its own answer, asked
    /// again first when it isn't (`refresh`, at most once every 5 s): what a
    /// pass gates each TV with an app due on.
    private func readyAsking(_ tv: String) async -> Bool {
        if !isReady(for: tv) { await refresh(tv: tv) }
        return isReady(for: tv)
    }

    /// How long the loop waits after the first check that finds Xcode's setup
    /// not ready with an app due. A second one in a row waits the normal wake.
    static let notReadyWake: TimeInterval = 60

    /// One wake of the window's hourly loop over `tvs`, every Apple TV paired
    /// in Graft (the loop's scope, `resignScope`): the dates read again, then
    /// each app whose profile has ended re-signed (`resign`, quietly), unless
    /// Graft is `busy`. Returns how long to sleep.
    ///
    /// A TV's apps are re-signed only once Xcode's setup is ready for that
    /// TV, by its own answer (`isReady(for:)`): one that isn't holds back its
    /// own apps alone. The default TV's answer isn't asked: it may be neither
    /// TV's, or ask for a default. A TV with an app due that isn't ready is
    /// checked again (`refresh`), once a wake, so a check that failed at
    /// launch (devicectl timing out, say) doesn't hold the loop until a page
    /// or the window comes forward. With nothing due, Xcode isn't asked.
    /// While such a TV is still not ready after that, the loop gets one quick
    /// retry (`notReadyWake`), then the normal wake, so Xcode isn't read every
    /// minute for as long as it stays so.
    func resignLoopStep(tvs: [String], busy: Bool) async -> TimeInterval {
        setScope(Set(tvs))
        guard !busy else { return nextResignWake(now: now()) }
        await runPass { store in
            await store.loadExpiries(tvs: tvs)
            await store.resignDue { tv in await store.readyAsking(tv) }
        }
        guard dueInstalls.contains(where: { !isReady(for: $0.tv) }) else {
            notReadyWakes = 0
            return nextResignWake(now: now())
        }
        notReadyWakes += 1
        return notReadyWakes == 1 ? Self.notReadyWake : nextResignWake(now: now())
    }

    /// Re-sign each app due, TV by TV in a fixed order, on a TV `ready` says
    /// yes to; one it says no to skips its own apps alone. A TV that leaves
    /// the scope while the pass runs (forgotten) is skipped from then on.
    private func resignDue(ready: @MainActor (String) async -> Bool) async {
        let due = dueInstalls
        var tvs: [String] = []
        for key in due where !tvs.contains(key.tv) { tvs.append(key.tv) }
        for tv in tvs where inScope(tv) {
            guard await ready(tv) else { continue }
            for key in due where key.tv == tv && inScope(tv) {
                await resign(app: key.app, tv: key.tv, quiet: true)
            }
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

    /// How long the loop sleeps next (`XcodeTVExpiry.nextWake`), by the dates
    /// of the TVs it covers.
    func nextResignWake(now: Date) -> TimeInterval {
        XcodeTVExpiry.nextWake(expiries: expiries.filter { inScope($0.key.tv) }.map(\.value), now: now)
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
