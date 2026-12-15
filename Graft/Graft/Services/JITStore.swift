import Foundation

/// Open with JIT, as the app runs it (spec §7, with the phone tests'
/// changes): the CLI's readiness per app and device, where the action shows,
/// why it's disabled, and one session at a time (Task 23).
///
/// Every fact comes from the CLI (`--jit-check`); the words here are the
/// app's own and name no flag. An older graft has no `--jit-check`: Click
/// refuses the option, and the action isn't offered (`unsupported`).
@MainActor
final class JITStore: ObservableObject {
    struct Key: Hashable {
        /// Graft's name for the app; "" for the device page's own check.
        let app: String
        let udid: String
    }

    enum Placement: Equatable { case hidden, header, buildOptions }

    @Published private(set) var checks: [Key: JITCheckRecord] = [:]
    @Published private(set) var unsupported = false
    @Published var session: Session?
    /// The sheet that's open, by app and device.
    @Published var sheetFor: Key?
    /// The device the sheet was opened for, kept: a cable pull empties the
    /// live list just as `link-dropped` arrives, and the sheet must still
    /// say it (B7).
    @Published private(set) var sheetDevice: DeviceRecord?
    /// The device whose disk image is being removed, or nil.
    @Published private(set) var removing: String?
    /// Why the last Remove on a device didn't remove anything, by UDID: the
    /// CLI's `reason`, or its error.
    @Published private(set) var removeErrors: [String: String] = [:]
    /// Unpublished: no view reads the task; `isRunning` is derived from it,
    /// and `session` (published) changes whenever it starts or ends.
    var runTask: Task<Void, Never>?
    /// Unpublished: the run's Stop, read only by `stop()` and `quitStop()`.
    var stopper: RunStopper?
    /// Unpublished: the run's quit hold, read only to relabel its quit line.
    var ticket: TerminationHold.Ticket?

    let runner: CLIRunner
    let hold: TerminationHold
    let stopGrace: TimeInterval
    /// Unpublished: how the store speaks to VoiceOver; a test listens instead.
    private let announce: @MainActor (String) -> Void

    /// One store for the app (S2), made by `GraftApp` with `hold: .shared`;
    /// a test passes its own hold, and listens to `announce`.
    init(runner: CLIRunner, hold: TerminationHold, stopGrace: TimeInterval = cliStopGrace,
         announce: @escaping @MainActor (String) -> Void = { VoiceOverAnnouncement.thisMac.post($0) }) {
        self.runner = runner
        self.hold = hold
        self.stopGrace = stopGrace
        self.announce = announce
    }

    // MARK: argv

    static func checkArgs(app: String?, udid: String) -> [String] {
        var args = [CLIContract.Flag.json, CLIContract.Flag.jitCheck]
        if let app { args += [CLIContract.Flag.app, app] }
        return args + [CLIContract.Flag.device, udid]
    }

    static func runArgs(app: String, udid: String) -> [String] {
        [CLIContract.Flag.json, CLIContract.Flag.jit, CLIContract.Flag.app, app, CLIContract.Flag.device, udid]
    }

    static func removeArgs(udid: String) -> [String] {
        [CLIContract.Flag.json, CLIContract.Flag.jitRemoveDDI, CLIContract.Flag.device, udid]
    }

    // MARK: checks

    func check(app: String?, udid: String) -> JITCheckRecord? {
        checks[Key(app: app ?? "", udid: udid)]
    }

    /// Ask the CLI again. A refusal of the option itself is an older graft.
    ///
    /// Never on the device a session runs on, until it ends: a check racing
    /// the session's disk image can forget Graft's record of mounting it,
    /// and then Remove is never offered. `finish` asks again.
    ///
    /// An older graft is asked again too, each time, not remembered until
    /// relaunch: the graft under the app can change while it runs, and a
    /// refusal costs one quick exit.
    func refresh(app: String?, udid: String) async {
        if let s = session, runTask != nil, s.ending == nil, s.key.udid == udid { return }
        let key = Key(app: app ?? "", udid: udid)
        guard let result = try? await runner.stream(arguments: Self.checkArgs(app: app, udid: udid),
                                                    onEvent: { _ in }) else { return }
        if result.exitCode == 2, Self.isOlderCLI(stderr: result.stderr) {
            unsupported = true
            checks[key] = nil
            return
        }
        let found = result.events.compactMap { event -> JITCheckRecord? in
            if case let .jitCheck(record) = event { return record }
            return nil
        }.last
        if let found {
            if unsupported { unsupported = false }
            checks[key] = found
        }
    }

    static func isOlderCLI(stderr: String) -> Bool {
        stderr.contains("No such option") && stderr.contains(CLIContract.Flag.jitCheck)
    }

    // MARK: where the action shows, and when it can't run

    /// The spec's Decision 1, with the owner's on the universal protocol: the header for an app
    /// with a reason to think it can use JIT here (no TXM, a tested way of
    /// asking in its code, or a past success); Build options otherwise; not
    /// at all without a check.
    static func placement(check: JITCheckRecord?) -> Placement {
        guard let check else { return .hidden }
        if check.txm == false || check.app?.openedBefore == true { return .header }
        switch check.app?.protocolSeen ?? "" {
        case CLIContract.JIT.protocolLegacy, CLIContract.JIT.protocolBoth:
            return .header
        case CLIContract.JIT.protocolUniversal:
            return check.app?.protocolTested == true ? .header : .buildOptions
        default:
            return .buildOptions
        }
    }

    /// Why the action can't run now, as its `.help`; nil when it can.
    ///
    /// `connectionType`: how the device list last saw the device, for a
    /// check that couldn't say (its `connection` nil): one on the cable that
    /// Graft can't read is told what to do (the check's `reachable` row
    /// says, from a CLI that read why), not to connect it. `running`:
    /// the session that runs, if one does; the app runs one at a time.
    /// `removing`: Remove runs on this device.
    static func disabledReason(check: JITCheckRecord, appName: String, deviceName: String,
                               connectionType: DeviceRecord.ConnectionType? = nil, livecontainer: Bool,
                               running: Session?, removing: Bool = false, building: Bool) -> String? {
        let onUSB = check.connection.map { $0 == CLIContract.JIT.connectionUSB } ?? (connectionType == .usb)
        if !check.reachable, onUSB {
            // What to do, as the CLI says it when it could tell (J2): unlock
            // it, tap Trust, or plug it back in after a refused Trust.
            let fix = check.checks.first { $0.key == CLIContract.JIT.checkReachable && !$0.ok }?.fix
            return "Graft can't read \(deviceName). " + (fix ?? "Unlock it, and tap Trust if it asks.")
        }
        if !onUSB {
            return "Connect \(deviceName) with a USB cable to open \(appName) with JIT."
        }
        if check.checks.contains(where: { $0.key == CLIContract.JIT.checkIOS && !$0.ok }) {
            return "\(deviceName) needs iOS 17.4 or later to use JIT."
        }
        if !livecontainer, check.app?.installed == false {
            return "\(appName) isn't on \(deviceName) yet. Build & Install it first."
        }
        if check.app?.getTaskAllow == false {
            return livecontainer
                // The device page's button, by where it is: there it reads
                // Set up or Update LiveContainer…, by account and release.
                ? "LiveContainer on \(deviceName) wasn't signed for debugging. Use the LiveContainer button on "
                    + "\(deviceName)'s page to install it again."
                : "\(appName)'s profile doesn't allow debugging, so it can't use JIT. Sign it with a "
                    + "development profile in Edit App, then Build & Install."
        }
        if let running {
            return Self.oneAtATime(running)
        }
        if removing {
            return "Graft is removing the developer disk image from \(deviceName). Wait for it to finish."
        }
        if building { return "Wait for the build to finish." }
        return nil
    }

    /// Why Open with JIT waits while a session runs, for any app on any
    /// device: the app runs one at a time, and names it.
    static func oneAtATime(_ running: Session) -> String {
        "Graft is already opening \(running.appName) with JIT on \(running.deviceName). Stop it first; "
            + "Graft opens one app with JIT at a time."
    }

    /// The device a build of the app goes to, as the build bar picks it:
    /// the pick, else the default, else the only device; nil otherwise.
    static func device(pick: String?, devices: [DeviceRecord]) -> DeviceRecord? {
        if let pick { return devices.first { $0.udid == pick } }
        return devices.first { $0.isDefault } ?? (devices.count == 1 ? devices.first : nil)
    }

    // MARK: what waits for it (S6, S7)

    /// Why Build & Install, an update or a re-install of an app waits while
    /// it's open with JIT: the install would close it. Nil when it isn't.
    static func buildWait(appName: String, running: Bool) -> String? {
        running ? "Graft is opening \(appName) with JIT. Stop it first; an install would close it." : nil
    }

    func isRunning(app: String) -> Bool { runTask != nil && session?.key.app == app }

    /// Why an update or a re-install of `apps` waits: one of them is open
    /// with JIT. Named as the sidebar names it, from the session.
    func waitReason(apps: [String]) -> String? {
        guard let s = session, apps.contains(where: isRunning(app:)) else { return nil }
        return Self.buildWait(appName: s.appName, running: true)
    }

    static let buttonLabel = "Open with JIT…"
    static let menuLabel = "Open with JIT…"
    static func buttonHelp(appName: String) -> String {
        "Open \(appName) on the device with JIT on, over the USB cable."
    }

    // MARK: Remove (the device page)

    /// Why Remove can't run now: during a session on the device (the CLI
    /// refuses it too, `busy`), or while another removal runs.
    func removeRefusal(udid: String) -> String? {
        if isRunning, session?.key.udid == udid { return "Stop Open with JIT on this device first." }
        if removing != nil { return "Graft is already removing the developer disk image." }
        return nil
    }

    /// `--jit-remove-ddi`, holding a quit while it runs. It has no Stop, so
    /// Quit Anyway waits for it (`reasonsWithoutStop`): it takes a few seconds.
    func removeDDI(udid: String) async {
        guard removeRefusal(udid: udid) == nil else { return }
        removing = udid
        removeErrors[udid] = nil
        let ticket = hold.begin(TerminationHold.removingDiskImage, stop: nil)
        defer {
            hold.end(ticket)
            removing = nil
        }
        let result = try? await runner.stream(arguments: Self.removeArgs(udid: udid), onEvent: { _ in })
        let answer = result?.events.compactMap { event -> JITDDIRemovedRecord? in
            if case let .jitDDIRemoved(record) = event { return record }
            return nil
        }.last
        if let answer, !answer.removed {
            removeErrors[udid] = answer.reason ?? "Graft didn't remove the developer disk image."
        } else if answer == nil {
            removeErrors[udid] = result.map { CLIFailure.summary(exitCode: $0.exitCode, stderr: $0.stderr) }
                ?? "Graft couldn't remove the developer disk image."
        }
        await refresh(app: nil, udid: udid)
    }
}

extension JITStore {
    struct Session: Equatable {
        let key: Key
        let appName: String
        let deviceName: String
        let livecontainer: Bool
        var phase: Phase = .starting
        var txm: Bool?
        /// attach or wait, from `jit-attached`.
        var mode: String?
        var asked = false
        /// Regions prepared, from `jit-end`.
        var regions = 0
        /// The run's warnings (`log` events with source "warning"), in order.
        var warnings: [String] = []
        var hidden = false
        var confirmingStop = false
        var stopRequested = false
        var ending: Ending?
    }

    enum Phase: Equatable {
        case starting, connecting, approving, mounting, opening, watching, attaching, waiting, stopping
        case downloading(done: Int, total: Int)
        case preparing(bytes: Int)
        /// The app asked (the universal protocol's prepare) and keeps Graft attached.
        case attachedAfterAsking
    }

    enum Ending: Equatable {
        /// Let go after the app asked, or at once on a device without TXM.
        case done
        /// The app asked, kept Graft attached, then closed.
        case closedAfterAsking
        case stopped(asked: Bool)
        /// The app closed before it asked (`app-exited`).
        case closedWithoutAsking(txm: Bool?)
        case nextStep(message: String, hint: String?)
        case failed(message: String, hint: String?)
    }

    /// `event` applied to `s`: the reducer the view state comes from.
    static func applying(_ event: BuildEvent, to s: Session) -> Session {
        var s = s
        switch event {
        case let .jitStep(step):
            switch (step.step, step.status, step.phase ?? "") {
            case ("connect", "start", _): s.phase = .connecting
            case (CLIContract.JIT.stepDDI, _, CLIContract.JIT.phaseDownload):
                s.phase = .downloading(done: step.bytes ?? 0, total: step.totalBytes ?? 0)
            case (CLIContract.JIT.stepDDI, "start", CLIContract.JIT.phaseApprove): s.phase = .approving
            case (CLIContract.JIT.stepDDI, "start", CLIContract.JIT.phaseMount): s.phase = .mounting
            case ("launch", "start", _): s.phase = .opening
            case ("watch", "start", _): s.phase = .watching
            case ("attach", "start", _): s.phase = .attaching
            default: break
            }
        case let .jitAttached(attached):
            s.txm = attached.txm
            s.mode = attached.mode
        case .jitWaiting:
            if !s.asked { s.phase = .waiting }
        case let .jitRequest(request):
            if ["prepare", "legacy", "detach"].contains(request.kind) { s.asked = true }
            if request.kind == CLIContract.JIT.kindPrepare, request.ok { s.phase = .attachedAfterAsking }
        case let .jitRegion(region):
            s.phase = .preparing(bytes: region.size)
        case .jitStopping:
            s.phase = .stopping
        case let .log(source, line) where source == CLIContract.warningLogSource:
            s.warnings.append(line)
        case let .jitEnd(end):
            s.regions = end.regions
            s.ending = ending(of: end, in: s)
            s.confirmingStop = false
        default:
            break
        }
        return s
    }

    private static func ending(of end: JITEndRecord, in s: Session) -> Ending {
        if end.stopped { return .stopped(asked: s.asked || end.asked) }
        if end.ok { return end.letGoBy == CLIContract.JIT.letGoByExit ? .closedAfterAsking : .done }
        if end.nextStep == CLIContract.JIT.nextStepDeveloperMode {
            return .nextStep(message: end.error ?? "", hint: end.hint)
        }
        if end.failure == CLIContract.JIT.failureAppExited { return .closedWithoutAsking(txm: end.txm ?? s.txm) }
        return .failed(message: end.error ?? "Graft couldn't open the app with JIT.", hint: end.hint)
    }

    private static func megabytes(_ bytes: Int) -> String { String(format: "%.1f", Double(bytes) / 1_000_000) }

    /// 134 MB, 4.3 GB: decimal units, as `protocol.size_text` writes them.
    private static func size(_ bytes: Int) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.1f GB", Double(bytes) / 1e9)
            : "\(max(1, Int((Double(bytes) / 1e6).rounded()))) MB"
    }

    /// The sheet's progress line, one at a time, in place (spec §7.2).
    static func progressLine(_ s: Session) -> String {
        switch s.phase {
        case .starting, .connecting: return "Connecting to \(s.deviceName)…"
        case let .downloading(done, total):
            return "Downloading the developer disk image (\(megabytes(done)) of \(megabytes(total)) MB)…"
        case .approving: return "Asking Apple to approve the developer disk image…"
        case .mounting: return "Setting up the developer disk image…"
        case .opening: return "Opening \(s.appName)…"
        case .watching: return "Watching for \(s.appName) to start. Tap \(s.appName) in LiveContainer."
        case .attaching: return "Turning on JIT…"
        case .waiting:
            return "Waiting for \(s.appName) to request JIT. Open the part of the app that needs it, such as a "
                + "game or a virtual machine. Keep \(s.deviceName) connected."
        case let .preparing(bytes): return "Preparing \(size(bytes)) for JIT…"
        case .attachedAfterAsking:
            return "JIT is on. Graft stays connected while \(s.appName) runs; close the app or click Stop when "
                + "you're done."
        case .stopping: return "Detaching from \(s.appName)…"
        }
    }

    /// How it ended, in one line; a failure's hint is the sheet's second line.
    static func endingLine(_ s: Session) -> String? {
        switch s.ending {
        case nil: return nil
        case .done:
            // Asked, and got no memory (a refused or failed region): not "JIT is on".
            // What went wrong, not an untested notice said before it.
            if s.mode == "wait", s.regions == 0 {
                return s.warnings.first(where: { !isUntestedNotice($0) })
                    ?? "Graft detached when \(s.appName) requested JIT; \(s.appName) didn't request JIT memory."
            }
            return "JIT is on for \(s.appName) until you close it."
        case .closedAfterAsking: return "\(s.appName) closed."
        case .stopped(asked: false): return "Stopped. Graft detached from \(s.appName) without turning on JIT."
        case .stopped(asked: true): return "Stopped. Graft detached from \(s.appName)."
        case let .closedWithoutAsking(txm):
            return "\(s.appName) closed." + (txm == false ? "" : " It may not support JIT on \(s.deviceName).")
        case let .nextStep(message, _), let .failed(message, _): return message
        }
    }

    /// A warning that only says Graft hasn't been tested yet with this app's
    /// way of asking, or on this iOS: said first, whatever happens next, so
    /// never why a run ended as it did. Told apart by the hint that ends it
    /// (`diagnose.warning`: the message, then the hint).
    static func isUntestedNotice(_ warning: String) -> Bool {
        warning.hasSuffix(CLIContract.JIT.universalUntestedHint) || warning.hasSuffix(CLIContract.JIT.iosUntestedHint)
    }

    /// Stop asks first while a TXM device (or one Graft can't tell about)
    /// waits for the app: letting go then means the app closes when it asks.
    static func asksBeforeStopping(_ s: Session) -> Bool {
        s.ending == nil && s.phase == .waiting && !s.asked && s.txm != false
    }

    /// What VoiceOver hears when `old` becomes `new` (spec §7.5), or nil:
    /// the tap (B4), the wait, JIT on, and the ending, each once. The sheet's
    /// line changes in place, which VoiceOver doesn't read out, so the store
    /// says these whether or not the sheet is showing.
    static func announcement(from old: Session?, to new: Session) -> String? {
        if new.ending != nil { return old?.ending == nil ? endingLine(new) : nil }
        guard old?.phase != new.phase else { return nil }
        switch new.phase {
        case .watching: return "Tap \(new.appName) in LiveContainer."
        case .waiting: return "Waiting for \(new.appName) to request JIT."
        case .attachedAfterAsking: return "JIT is on for \(new.appName)."
        default: return nil
        }
    }

    static func quitLine(appName: String) -> String {
        "If \(appName) requests JIT after Graft quits, \(appName) closes."
    }
}

// The run itself, beside the reducer it drives.
extension JITStore {
    var isRunning: Bool { runTask != nil }

    /// The sheet for `app` on `device`, before anything runs; the device is kept (B7).
    ///
    /// One session at a time: while one runs, a press for its own app and
    /// device brings its sheet back, and a press for any other is refused,
    /// never answered with the running session's sheet (the button says why,
    /// `oneAtATime`). False when refused.
    @discardableResult
    func open(app: String, appName: String, device: DeviceRecord, livecontainer: Bool) -> Bool {
        let key = Key(app: app, udid: device.udid)
        guard runTask == nil else {
            guard session?.key == key else { return false }
            show()
            return true
        }
        session = nil
        sheetDevice = device
        sheetFor = key
        return true
    }

    @discardableResult
    func start(app: String, appName: String, device: DeviceRecord, livecontainer: Bool) -> Bool {
        guard runTask == nil else { return false }
        let key = Key(app: app, udid: device.udid)
        sheetDevice = device
        session = Session(key: key, appName: appName, deviceName: device.name, livecontainer: livecontainer)
        sheetFor = key
        let stopper = RunStopper(grace: stopGrace)
        self.stopper = stopper
        let hold = self.hold, runner = self.runner, args = Self.runArgs(app: app, udid: device.udid)
        let ticket = hold.begin(TerminationHold.openingWithJIT) { [weak self] in self?.quitStop() }
        self.ticket = ticket
        runTask = Task { [weak self] in
            let result = try? await runner.stream(arguments: args, stopper: stopper) { [weak self] event in
                self?.apply(event)
            }
            self?.finish(result)
            hold.end(ticket)
            self?.runTask = nil
            self?.stopper = nil
            self?.ticket = nil
        }
        return true
    }

    private func apply(_ event: BuildEvent) {
        guard let s = session, s.ending == nil else { return }
        let next = Self.applying(event, to: s)
        session = next
        if let said = Self.announcement(from: s, to: next) { announce(said) }
        if let ticket {  // S3: the quit question's line, only while the app is waited for
            hold.detail(ticket, Self.asksBeforeStopping(next) ? Self.quitLine(appName: next.appName) : nil)
        }
    }

    /// The ending from the collected events, never from the callback alone:
    /// its main-actor hops may not have run yet (`CLIRunner.streamEvents`).
    /// Replayed onto a fresh session that keeps only what the person did
    /// (Hide, the Stop question, a Stop), so an event the callbacks already
    /// applied isn't applied twice (a warning would be listed twice).
    private func finish(_ result: CLIRunner.RunResult?) {
        guard var s = session else { return }
        // An ending `apply` already announced was set before this ran, so
        // `before` has it and nothing is said twice.
        let before = session
        if s.ending == nil, let result {
            var replayed = Session(key: s.key, appName: s.appName, deviceName: s.deviceName,
                                   livecontainer: s.livecontainer)
            replayed.hidden = s.hidden
            replayed.stopRequested = s.stopRequested
            s = Self.replaying(result.events, onto: replayed)
        }
        if s.ending == nil {
            // Stopped, and killed before it said so: still a Stop, not "exit 9".
            if s.stopRequested {
                s.ending = .stopped(asked: s.asked)
            } else {
                let said = result.map { CLIFailure.summary(exitCode: $0.exitCode, stderr: $0.stderr) }
                s.ending = .failed(message: said ?? "Graft couldn't open the app with JIT.", hint: nil)
            }
        }
        s.confirmingStop = false
        session = s
        if let said = Self.announcement(from: before, to: s) { announce(said) }
        // S5: a success, a mount or a past-success signal may have changed them.
        let key = s.key
        Task { [weak self] in
            await self?.refresh(app: key.app, udid: key.udid)
            await self?.refresh(app: nil, udid: key.udid)
        }
    }

    /// `events` applied to `s` in order, as `apply` applies them one by one:
    /// nothing after the ending (`jit-end`), which `apply` drops too.
    static func replaying(_ events: [BuildEvent], onto s: Session) -> Session {
        var s = s
        for event in events where s.ending == nil { s = applying(event, to: s) }
        return s
    }

    /// Stop: at once, unless it's waiting on a TXM device for the app to ask.
    /// Then the question is asked at window level (`JITStopQuestion`), with
    /// the sheet hidden: one place asks, whichever Stop was pressed (B6).
    func stop() {
        guard var s = session, s.ending == nil, runTask != nil, !s.stopRequested else { return }
        if Self.asksBeforeStopping(s) && !s.confirmingStop {
            s.confirmingStop = true
            s.hidden = true
            session = s
            sheetFor = nil
            return
        }
        confirmStop()
    }

    func confirmStop() {
        guard var s = session, !s.stopRequested else { return }
        s.confirmingStop = false
        s.stopRequested = true
        session = s
        stopper?.stop()
    }

    func keepWaiting() { session?.confirmingStop = false }

    /// Quit Anyway's stop: a first Stop with no question, and never a second (S1).
    func quitStop() {
        guard var s = session, s.ending == nil, !s.stopRequested else { return }
        s.stopRequested = true
        s.confirmingStop = false
        session = s
        stopper?.stop()
    }

    func hide() {
        session?.hidden = true
        session?.confirmingStop = false
        sheetFor = nil
    }

    func show() {
        session?.hidden = false
        sheetFor = session?.key
    }

    /// Done or Cancel: not while it runs.
    func dismiss() {
        guard runTask == nil else { hide(); return }
        session = nil
        sheetFor = nil
        sheetDevice = nil
    }

    func waitForEnd() async { await runTask?.value }
}
