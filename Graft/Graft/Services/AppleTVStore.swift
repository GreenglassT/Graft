import Foundation

/// Apple TV (2.6): pairing one over Wi-Fi and forgetting one, through the
/// CLI's `--pair-apple-tv` and `--forget-device`. Graft never registers a
/// device (Decision 4 reversed, 2026-12-01): pairing says whether the
/// developer account has the TV, and the sheet shows how to add it.
///
/// Pairing runs one `--pair-apple-tv --json` process. It browses for a TV
/// showing its pairing screen and says so (`appletv-found`); with one, it
/// pairs, and when the TV shows its PIN (`appletv-pin`) it reads one line on
/// stdin, which the sheet's PIN field sends through a `ChildInput`. The PIN
/// is never an argument and never in an event. With several TVs it stops
/// (`appletv-several`) and the sheet runs it again with the one chosen, by
/// its identifier: two TVs can share a name.
@MainActor
final class AppleTVStore: ObservableObject {
    /// A TV waiting to pair, as `appletv-found` named it.
    struct FoundTV: Hashable {
        let name: String
        let identifier: String
    }

    /// Where the Add Apple TV sheet is.
    enum Pairing: Equatable {
        case idle
        /// Browsing: none found yet.
        case searching
        /// Several TVs are waiting: the person picks one.
        case choosing([FoundTV])
        /// The TV shows its PIN; the field is open.
        case needsPIN(tv: String)
        /// The PIN is sent; the pairing and the first tunnel are running.
        case pairing(tv: String)
        /// Paired. `replaced`: it replaced an earlier pairing with this TV.
        /// `registered`: whether the developer account has it (nil: unknown).
        case paired(udid: String, name: String, replaced: Bool, registered: Bool?)
        /// Failed: `kind` is the CLI's (`appletv-pin-refused`, …).
        case failed(kind: String?, message: String)
    }

    @Published private(set) var pairing: Pairing = .idle
    /// The TVs `appletv-found` named in this run, in order.
    @Published private(set) var found: [FoundTV] = []
    /// A pairing run is going: the sheet's button says Cancel. False the
    /// moment Cancel is pressed, while the stopped CLI is still exiting.
    @Published private(set) var isPairing = false

    /// The Apple TV Forget just removed, and the note on removing this Mac on
    /// the TV too. ContentView shows it, since the TV's page goes with the TV
    /// (review S2); nil once it's dismissed.
    struct Forgotten: Identifiable, Equatable {
        let udid: String
        let name: String
        let note: String
        var id: String { udid }
    }
    @Published var forgotten: Forgotten?
    /// The UDID of the TV the last Forget removed, until ContentView sees its
    /// row gone from the sidebar and clears this (hands-on C9). Kept apart
    /// from `forgotten`, which the note's Dismiss clears: the reload after
    /// Forget can land after the note is gone, and a listing that fails
    /// leaves the row to a later one.
    @Published var forgottenUDID: String?

    let runner: CLIRunner
    /// Unpublished: the running pairing's stdin, which only `submitPIN` and
    /// the run's own end touch; nothing draws it.
    private var input: ChildInput?
    /// Unpublished: the running pairing's task, which `cancelPairing` stops
    /// and the next start waits for; `isPairing` is what the sheet reads.
    private var task: Task<Void, Never>?
    /// Unpublished: which run may still change the state. Cancel and each
    /// start move it on, so a stopped run's last events and its end land
    /// nowhere (review S9: a reopen showed a PIN field on a closed stdin).
    private var generation = 0
    /// Unpublished: a callback, not state. Called after a pairing, a Forget
    /// or a registration changed the device list: the devices store rescans.
    var onDevicesChanged: () async -> Void = {}

    init(runner: CLIRunner) {
        self.runner = runner
    }

    /// Start pairing: with `tv`, the one the person chose among several. The
    /// choice can come while the run that found them is still exiting. That
    /// run, or one Cancel stopped, is waited for first, so two never share
    /// the TV, and its end changes nothing once this one has started.
    func startPairing(tv: FoundTV? = nil) {
        // A run that's going takes no second start, except a choice: the run
        // that asked for one has stopped pairing and is on its way out.
        if isPairing {
            guard tv != nil, case .choosing = pairing else { return }
        }
        let previous = task
        generation += 1
        let mine = generation
        let input = ChildInput()
        self.input = input
        found = []
        pairing = .searching
        isPairing = true
        task = Task { [weak self] in
            await previous?.value
            await self?.runPairing(identifier: tv?.identifier, input: input, generation: mine)
        }
    }

    /// Send the PIN the TV shows, as one line on the CLI's stdin. False when
    /// it isn't asked for now, or isn't 4 to 8 digits.
    @discardableResult
    func submitPIN(_ pin: String) -> Bool {
        guard case let .needsPIN(tv) = pairing, let input,
              Self.isPIN(pin) else { return false }
        var bytes = Array(pin.trimmingCharacters(in: .whitespaces).utf8)
        guard input.send(&bytes) else { return false }
        pairing = .pairing(tv: tv)
        return true
    }

    /// What a PIN field may send: the 4 to 8 digits the TV shows.
    nonisolated static func isPIN(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return (4...8).contains(trimmed.count) && trimmed.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Stop the run: its stdin closes, its CLI gets SIGTERM, and the sheet
    /// is idle at once.
    func cancelPairing() {
        input?.close()
        input = nil
        task?.cancel()
        generation += 1
        isPairing = false
        pairing = .idle
        found = []
    }

    func reset() {
        if !isPairing { pairing = .idle; found = [] }
    }

    /// A choice's label: the name, and when another TV waiting has the same
    /// name, its identifier too.
    nonisolated static func choiceLabel(_ tv: FoundTV, among tvs: [FoundTV]) -> String {
        tvs.filter { $0.name == tv.name }.count > 1 ? "\(tv.name) (\(tv.identifier))" : tv.name
    }

    /// The sheet's state after `event`, from `state` (`found` is the TVs
    /// named so far). Pure, for the state machine's tests.
    nonisolated static func next(_ state: Pairing, on event: BuildEvent, found: [FoundTV]) -> Pairing {
        switch event {
        case .appleTVFound:
            return state == .idle ? .searching : state
        case let .appleTVPin(record):
            return .needsPIN(tv: record.name)
        case let .appleTVPairFailed(record):
            if record.kind == "appletv-several" { return .choosing(found) }
            return .failed(kind: record.kind, message: record.message)
        default:
            return state
        }
    }

    /// The final state from the whole run's events: `paired` once
    /// `appletv-paired` and the TV's `device` came, else what `next` left.
    nonisolated static func outcome(of events: [BuildEvent], last: Pairing) -> Pairing {
        var udid: String?
        var replaced = false
        var registered: Bool?
        for event in events {
            if case let .appleTVPaired(record) = event {
                udid = record.udid
                replaced = record.replaced ?? false
                registered = record.registered
            }
        }
        guard let udid else { return last }
        let name = events.lazy.compactMap { event -> String? in
            if case let .device(record) = event, record.udid == udid { return record.name }
            return nil
        }.first ?? udid
        return .paired(udid: udid, name: name, replaced: replaced, registered: registered)
    }

    private func runPairing(identifier: String?, input: ChildInput, generation mine: Int) async {
        var args = [CLIContract.Flag.json, CLIContract.Flag.pairAppleTV]
        // `--name` takes a TV's name or its identifier; the identifier is the
        // one two TVs can't share.
        if let identifier { args += [CLIContract.Flag.name, identifier] }
        var events: [BuildEvent] = []
        var failure: Error?
        do {
            events = try await runner.streamEvents(args, failing: "Pair Apple TV", input: input) {
                [weak self] event in
                self?.note(event, generation: mine)
            }
        } catch {
            failure = error
        }
        input.close()
        // Cancelled, or another run started: this one changes nothing more.
        guard generation == mine else { return }
        self.input = nil
        task = nil
        isPairing = false
        if let failure {
            // A failure the CLI described (`appletv-pair-failed`) is already
            // the state; any other is its stderr.
            if case .failed = pairing {} else if case .choosing = pairing {} else {
                pairing = .failed(kind: nil, message: failure.localizedDescription)
            }
        }
        if !events.isEmpty { pairing = Self.outcome(of: events, last: pairing) }
        if case .paired = pairing { await onDevicesChanged() }
    }

    private func note(_ event: BuildEvent, generation mine: Int) {
        guard generation == mine else { return }
        if case let .appleTVFound(record) = event, !found.contains(where: { $0.identifier == record.identifier }) {
            found.append(FoundTV(name: record.name, identifier: record.identifier))
        }
        pairing = Self.next(pairing, on: event, found: found)
    }

    // MARK: Forget

    /// Forget This Apple TV: the CLI removes the pair record and what Graft
    /// remembers. The note on removing this Mac on the TV too goes up first
    /// (`forgotten`, shown by ContentView), then the device list is read
    /// again, which takes the TV and its page away.
    func forget(udid: String, name: String) async throws {
        let events = try await runner.runEvents(
            [CLIContract.Flag.json, CLIContract.Flag.forgetDevice, udid], failing: "Forget Apple TV"
        )
        let note = events.lazy.compactMap { event -> String? in
            if case let .deviceForgotten(record) = event { return record.note ?? Self.forgetNote }
            return nil
        }.first ?? Self.forgetNote
        forgotten = Forgotten(udid: udid, name: name, note: note)
        forgottenUDID = udid
        await onDevicesChanged()
    }

    /// The title over Forget's note: "Living Room forgotten".
    nonisolated static func forgottenTitle(_ name: String) -> String { "\(name) forgotten" }

    static let forgetNote = "Also remove this Mac on the TV: Settings › Remotes and Devices › "
        + "Remote App and Devices."
}
