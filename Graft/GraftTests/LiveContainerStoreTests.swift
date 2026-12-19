import XCTest
@testable import Graft

/// `LiveContainerStore` and the `lc-*` events it decodes.
///
/// The CLI is `/bin/sh -c <script>` printing the lines the real CLI prints —
/// the pattern the other store tests use. The argv the store builds is pinned
/// separately through its static builders, since an override replaces it.
final class LiveContainerStoreTests: XCTestCase {
    private static let ipad = "00008030-0000000000000002"

    /// Real `--lc-status --json` output for the iPad, 2026-11-17, shortened to
    /// two instances.
    private static let ipadStatus = #"""
    {"type":"lc-status","udid":"00008030-0000000000000002","reachable":true,"instances":[{"bundle_id":"com.kdt.livecontainer.ABCDE12345","version":"3.8.14","role":"primary","wildcard_signed":false},{"bundle_id":"com.kdt.LiveContainer2.ABCDE12345","version":"3.8.14","role":"2","wildcard_signed":false}],"managed_by":"unknown","latest":{"version":"3.8.14","channel":"nightly"},"update_available":false,"sources":{"stable":"https://github.com/LiveContainer/LiveContainer/releases/download/1.0/apps.json","nightly":"https://github.com/LiveContainer/LiveContainer/releases/download/nightly/apps_nightly.json"}}
    """#

    private static let iphoneStatus = #"""
    {"type":"lc-status","udid":"00008030-0000000000000001","reachable":true,"instances":[{"bundle_id":"com.kdt.livecontainer.ABCDE12345","version":"3.7.2","role":"primary","wildcard_signed":false}],"managed_by":"altstore","latest":{"version":"3.8.14","channel":"nightly"},"update_available":true,"sources":{"stable":"s","nightly":"n"}}
    """#

    private func sh() -> CLIRunner { CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")) }

    private func printing(_ lines: [String], exit code: Int32 = 0, stderr: String = "") -> [String] {
        let body = lines.map { "printf '%s\\n' '\($0)'" }.joined(separator: "; ")
        let err = stderr.isEmpty ? "" : "; printf '%s' '\(stderr)' >&2"
        return ["-c", "\(body)\(err); exit \(code)"]
    }

    // MARK: decoding

    func test_status_decodes() throws {
        let events = Self.ipadStatus.buildEvents()
        guard case let .lcStatus(status)? = events.first else {
            return XCTFail("not decoded as lc-status: \(events)")
        }
        XCTAssertEqual(status.udid, Self.ipad)
        XCTAssertEqual(status.managedBy, .unknown)
        XCTAssertEqual(status.instances.map(\.displayName), ["LiveContainer", "LiveContainer2"])
        XCTAssertEqual(status.latest, .init(version: "3.8.14", channel: "nightly"))
        XCTAssertFalse(status.updateAvailable)
        XCTAssertNil(status.error)
    }

    func test_an_unreachable_status_decodes() throws {
        let line = #"{"type":"lc-status","udid":"u","reachable":false,"error":"Device not found","instances":[],"managed_by":"unknown","latest":null,"update_available":false,"sources":{}}"#
        guard case let .lcStatus(status)? = line.buildEvents().first else {
            return XCTFail("not decoded")
        }
        XCTAssertFalse(status.reachable)
        XCTAssertEqual(status.error, "Device not found")
        XCTAssertNil(status.latest)
    }

    func test_every_install_event_decodes() {
        let lines = [
            #"{"type":"lc-install-progress","udid":"u","instance":null,"step":"fetch","detail":"LiveContainer (nightly)"}"#,
            #"{"type":"lc-install-waiting","udid":"u","instance":1,"bundle_id":"b","message":"close LiveContainer on the device to finish"}"#,
            #"{"type":"lc-installed","udid":"u","bundle_id":"b","instance":1,"version":"3.8.14","channel":"nightly"}"#,
            #"{"type":"lc-cert-pushed","udid":"u","bundle_id":"b","path":"Documents/AppleDevelopment.p12"}"#,
            #"{"type":"lc-cleaned","udid":"u","bundle_id":"b","removed":["AppleDevelopment.p12"],"kept":2}"#,
        ]
        let events = lines.joined(separator: "\n").buildEvents()
        XCTAssertEqual(events.count, 5)
        var seen: [String] = []
        for event in events {
            switch event {
            case let .lcInstallProgress(r): seen.append("progress:\(r.instance.map(String.init) ?? "nil")")
            case let .lcInstallWaiting(r): seen.append("waiting:\(r.instance)")
            case let .lcInstalled(r): seen.append("installed:\(r.version)")
            case let .lcCertPushed(r): seen.append("pushed:\(r.path)")
            case let .lcCleaned(r): seen.append("cleaned:\(r.kept)")
            default: seen.append("other")
            }
        }
        XCTAssertEqual(seen, [
            "progress:nil", "waiting:1", "installed:3.8.14",
            "pushed:Documents/AppleDevelopment.p12", "cleaned:2",
        ])
    }

    // MARK: what the section promises before an install

    private func status(managedBy: String, wildcard: [Bool]) throws -> LCStatusRecord {
        let instances = wildcard.enumerated().map { i, w in
            #"{"bundle_id":"com.kdt.LiveContainer\#(i + 2).T","version":"3.7.2","role":"\#(i + 2)","wildcard_signed":\#(w)}"#
        }.joined(separator: ",")
        let line = #"{"type":"lc-status","udid":"U","reachable":true,"instances":[\#(instances)],"managed_by":"\#(managedBy)","latest":null,"update_available":false,"sources":{}}"#
        guard case let .lcStatus(s)? = line.buildEvents().first else {
            throw XCTSkip("fixture did not decode")
        }
        return s
    }

    /// The old line said the replacement keeps the apps inside, full stop.
    /// It does keep the *data* on an in-place upgrade — but apps signed under
    /// another certificate then need re-signing, and that must be said.
    func test_a_copy_installed_elsewhere_is_told_about_re_signing_not_promised_untouched() throws {
        let notes = DeviceLiveContainerSection.installNotes(
            for: try status(managedBy: "unknown", wildcard: [false])
        )

        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].contains("keeps its data"), notes[0])
        XCTAssertTrue(notes[0].contains("Force Sign"), notes[0])
        XCTAssertFalse(notes.joined().contains("apps inside it are kept"))
        XCTAssertFalse(notes.joined().contains("Delete"), "no wildcard copy here")
    }

    func test_a_wildcard_signed_copy_is_told_to_delete_first_and_lose_its_data() throws {
        let notes = DeviceLiveContainerSection.installNotes(
            for: try status(managedBy: "unknown", wildcard: [false, true])
        )

        let deleteLine = try XCTUnwrap(notes.first { $0.contains("Delete") })
        XCTAssertTrue(deleteLine.contains("LiveContainer3"), deleteLine)
        XCTAssertFalse(deleteLine.contains("LiveContainer2"), deleteLine)
        // Tone §2 #105.
        XCTAssertEqual(deleteLine, "LiveContainer3 can't be updated in place because of how it was signed. "
                       + "Delete it on the device first (this erases its data), then install.")
    }

    /// The line names the card's button in that state by its word.
    func test_wildcard_line_says_deleting_erases_data() {
        XCTAssertEqual(
            DeviceLiveContainerSection.wildcardLine(button: .setUp),
            "Apps in this copy can't stay signed in: it has a wildcard signature. Delete it on the "
            + "device, which erases its data, then use Set up to install a copy that keeps sign-ins."
        )
        XCTAssertEqual(
            DeviceLiveContainerSection.wildcardLine(button: .update),
            "Apps in this copy can't stay signed in: it has a wildcard signature. Delete it on the "
            + "device, which erases its data, then use Update to install a copy that keeps sign-ins."
        )
        XCTAssertTrue(DeviceLiveContainerSection.wildcardLine(button: .update).contains("which erases its data"))
    }

    /// Our own install, same certificate: nothing to re-sign, nothing to say.
    func test_our_own_copy_needs_no_caveat() throws {
        XCTAssertEqual(
            DeviceLiveContainerSection.installNotes(for: try status(managedBy: "graft", wildcard: [false])),
            []
        )
    }

    // MARK: review fixes — cancellation, supersession, Stop, late events

    private func slow(_ seconds: Int, then lines: [String] = []) -> [String] {
        let body = lines.map { "printf '%s\\n' '\($0)'" }.joined(separator: "; ")
        return ["-c", "sleep \(seconds)" + (body.isEmpty ? "" : "; \(body)")]
    }

    /// The `.task(id:)` is canceled when the user picks another device; the
    /// SIGTERMed CLI comes back as a non-zero exit, and that is not a failure.
    @MainActor
    func test_a_cancelled_load_records_nothing_and_a_new_one_proceeds() async throws {
        let store = LiveContainerStore(runner: sh())
        let task = Task { await store.load(udid: Self.ipad, argsOverride: slow(10)) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        await task.value

        XCTAssertNil(store.loadErrors[Self.ipad], "a canceled load is not a failed one")
        XCTAssertFalse(store.hasLoaded.contains(Self.ipad))
        XCTAssertFalse(store.loading.contains(Self.ipad))

        await store.load(udid: Self.ipad, argsOverride: printing([Self.ipadStatus]))
        XCTAssertEqual(store.status[Self.ipad]?.instances.count, 2)
    }

    /// A→B→A: the second A load must run, and the first must not overwrite it.
    @MainActor
    func test_a_newer_load_for_the_same_device_wins_over_one_still_in_flight() async throws {
        let store = LiveContainerStore(runner: sh())
        let first = Task {
            await store.load(udid: Self.ipad, argsOverride: slow(1, then: [Self.iphoneStatus]))
        }
        try await Task.sleep(nanoseconds: 100_000_000)

        await store.load(udid: Self.ipad, argsOverride: printing([Self.ipadStatus]))
        XCTAssertEqual(store.status[Self.ipad]?.managedBy, .unknown, "the newer load ran")
        await first.value

        XCTAssertEqual(store.status[Self.ipad]?.managedBy, .unknown, "the older one was ignored")
        XCTAssertFalse(store.loading.contains(Self.ipad))
    }

    @MainActor
    func test_a_cancelled_action_is_reported_as_stopped_and_frees_the_buttons() async throws {
        let store = LiveContainerStore(runner: sh())
        let task = Task { await store.pushCert(udid: "U", argsOverride: slow(30)) }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(store.isRunning)
        XCTAssertEqual(store.busyElsewhere(than: "other"), "U")
        XCTAssertNil(store.busyElsewhere(than: "U"))

        let started = Date()
        task.cancel()
        await task.value

        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "the CLI was stopped, not waited out")
        XCTAssertFalse(store.isRunning)
        XCTAssertEqual(store.run(for: "U")?.stopped, true)
        XCTAssertEqual(store.run(for: "U")?.error, "Stopped.")
    }

    @MainActor
    func test_stop_cancels_the_action_the_store_started() async {
        let store = LiveContainerStore(runner: sh())
        store.startClean(udid: "U")
        let action = store.currentAction
        store.stop()

        XCTAssertEqual(action?.isCancelled, true)
        await action?.value
        XCTAssertFalse(store.isRunning)
    }

    /// Two clicks in one main-actor turn: the first task has not started, so
    /// `run` is not set yet and `isRunning` says no. Without a guard of its
    /// own, `launch` made a second task, `actionTask` pointed at it (it
    /// returns at once, finding the first running), and Stop canceled that
    /// one instead of the CLI that was actually running.
    @MainActor
    func test_a_double_click_starts_one_action_and_stop_cancels_that_one() async {
        let store = LiveContainerStore(runner: sh())

        store.startClean(udid: "U")
        let first = store.currentAction
        store.startClean(udid: "U")

        XCTAssertNotNil(first)
        XCTAssertEqual(store.currentAction, first, "the second click must not replace the first")
        store.stop()
        XCTAssertEqual(first?.isCancelled, true)
        await first?.value
        XCTAssertFalse(store.isRunning)
    }

    /// A partial install changed the device too.
    @MainActor
    func test_a_failed_install_still_re_reads_the_device() async {
        let store = LiveContainerStore(runner: sh())

        await store.install(udid: "U", instances: [1], channel: nil,
                            argsOverride: printing([], exit: 8, stderr: "failed"))

        XCTAssertTrue(store.hasLoaded.contains("U"), "the status load ran after the failure")
    }

    @MainActor
    func test_an_event_after_the_run_finished_is_ignored() async {
        let store = LiveContainerStore(runner: sh())
        await store.pushCert(udid: "U", argsOverride: printing([]))
        XCTAssertEqual(store.run(for: "U")?.finished, true)

        let late = #"{"type":"lc-install-waiting","udid":"U","instance":1,"bundle_id":"b","message":"close LiveContainer on the device to finish"}"#
        for event in late.buildEvents() { store.apply(event) }

        XCTAssertNil(store.run(for: "U")?.waitingMessage)
    }

    func test_the_certificate_note_decodes() {
        let line = #"{"type":"lc-cert-pushed","udid":"u","bundle_id":"b","path":"Documents/AppleDevelopment.p12","note":"stays until removed"}"#
        guard case let .lcCertPushed(r)? = line.buildEvents().first else {
            return XCTFail("not decoded")
        }
        XCTAssertEqual(r.note, "stays until removed")
    }

    func test_remove_certificate_argv() {
        XCTAssertEqual(
            LiveContainerStore.removeCertArgs(udid: "U"),
            ["--json", "--lc-clean", "--cert-only", "--device", "U"]
        )
    }

    // MARK: argv

    func test_the_argv_names_the_device_every_time() {
        XCTAssertEqual(LiveContainerStore.statusArgs(udid: "U"), ["--json", "--lc-status", "--device", "U"])
        XCTAssertEqual(LiveContainerStore.pushCertArgs(udid: "U"), ["--json", "--lc-push-cert", "--device", "U"])
        XCTAssertEqual(LiveContainerStore.cleanArgs(udid: "U"), ["--json", "--lc-clean", "--device", "U"])
    }

    func test_install_argv_is_sorted_and_omits_a_default_channel() {
        XCTAssertEqual(
            LiveContainerStore.installArgs(udid: "U", instances: [3, 1], channel: nil),
            ["--json", "--lc-install", "--device", "U", "--instances", "1,3"]
        )
        XCTAssertEqual(
            LiveContainerStore.installArgs(udid: "U", instances: [2], channel: "stable"),
            ["--json", "--lc-install", "--device", "U", "--instances", "2", "--channel", "stable"]
        )
    }

    // MARK: status

    @MainActor
    func test_load_stores_the_status_and_marks_the_device_loaded() async {
        let store = LiveContainerStore(runner: sh())
        XCTAssertFalse(store.hasLoaded.contains(Self.ipad))

        await store.load(udid: Self.ipad, argsOverride: printing([Self.ipadStatus]))

        XCTAssertTrue(store.hasLoaded.contains(Self.ipad))
        XCTAssertEqual(store.status[Self.ipad]?.instances.count, 2)
        XCTAssertTrue(store.canInstall(udid: Self.ipad))
    }

    /// A failed load is still a load: "Checking…" forever is the
    /// `isEmpty`-as-load-state defect in a new costume.
    @MainActor
    func test_a_failed_load_still_counts_as_loaded_and_says_why() async {
        let store = LiveContainerStore(runner: sh())

        await store.load(udid: "U", argsOverride: printing([], exit: 3, stderr: "boom"))

        XCTAssertTrue(store.hasLoaded.contains("U"))
        XCTAssertNil(store.status["U"])
        XCTAssertNotNil(store.loadErrors["U"])
        XCTAssertFalse(store.canInstall(udid: "U"))
    }

    @MainActor
    func test_an_altstore_device_cannot_be_installed_to() async {
        let store = LiveContainerStore(runner: sh())

        await store.load(udid: "00008030-0000000000000001", argsOverride: printing([Self.iphoneStatus]))

        XCTAssertEqual(store.status["00008030-0000000000000001"]?.managedBy, .altstore)
        XCTAssertFalse(store.canInstall(udid: "00008030-0000000000000001"))
    }

    // MARK: actions

    @MainActor
    func test_install_collects_progress_and_results_and_clears_the_wait() async {
        let store = LiveContainerStore(runner: sh())
        let lines = [
            #"{"type":"lc-install-progress","udid":"U","instance":1,"step":"install","detail":"b"}"#,
            #"{"type":"lc-install-waiting","udid":"U","instance":1,"bundle_id":"b","message":"close LiveContainer on the device to finish"}"#,
            #"{"type":"lc-installed","udid":"U","bundle_id":"b","instance":1,"version":"3.8.14","channel":"nightly"}"#,
            #"{"type":"log","source":"graft","line":"LiveContainer.app: T.b keychain-groups=128"}"#,
        ]

        await store.install(udid: "U", instances: [1], channel: nil, argsOverride: printing(lines))

        let run = try? XCTUnwrap(store.run(for: "U"))
        XCTAssertEqual(run?.action, .install)
        XCTAssertEqual(run?.finished, true)
        XCTAssertEqual(run?.progress.map(\.step), ["install"])
        XCTAssertEqual(run?.installed.map(\.bundleId), ["b"])
        XCTAssertNil(run?.waitingMessage, "the wait is over once it installed")
        XCTAssertEqual(run?.notes, ["LiveContainer.app: T.b keychain-groups=128"])
        XCTAssertNil(run?.error)
        XCTAssertFalse(store.isRunning)
        XCTAssertNil(store.run(for: "other"), "a run belongs to its device")
    }

    /// C-NOTICE: a startup notice is about the machine, not this run.
    @MainActor
    func test_a_startup_notice_is_not_one_of_the_runs_notes() async {
        let store = LiveContainerStore(runner: sh())
        let lines = [
            #"{"type":"log","source":"startup","line":"TB_SSH_PASS is set but no longer read; use GRAFT_SSH_PASS"}"#,
            #"{"type":"lc-cleaned","udid":"U","bundle_id":"b","removed":[],"kept":0}"#,
            #"{"type":"log","source":"graft","line":"nothing to clean"}"#,
        ]
        await store.clean(udid: "U", argsOverride: printing(lines))
        XCTAssertEqual(store.run(for: "U")?.cleaned.count, 1, "premise: the run happened")
        XCTAssertEqual(store.run(for: "U")?.notes, ["nothing to clean"])
    }

    /// The CLI keeps waiting after it says so; if the run ends without an
    /// install (killed, failed) the notice must not outlive it.
    @MainActor
    func test_a_waiting_notice_does_not_outlive_a_failed_run() async {
        let store = LiveContainerStore(runner: sh())
        let waiting = #"{"type":"lc-install-waiting","udid":"U","instance":1,"bundle_id":"b","message":"close LiveContainer on the device to finish"}"#

        await store.install(
            udid: "U", instances: [1], channel: nil,
            argsOverride: printing([waiting], exit: 8, stderr: "installing b failed")
        )

        XCTAssertNil(store.run(for: "U")?.waitingMessage)
        XCTAssertEqual(store.run(for: "U")?.error?.contains("installing b failed"), true)
    }

    @MainActor
    func test_push_and_clean_report_what_they_did() async {
        let store = LiveContainerStore(runner: sh())

        await store.pushCert(udid: "U", argsOverride: printing([
            #"{"type":"lc-cert-pushed","udid":"U","bundle_id":"b","path":"Documents/AppleDevelopment.p12"}"#,
        ]))
        XCTAssertEqual(store.run(for: "U")?.pushed?.path, "Documents/AppleDevelopment.p12")

        await store.clean(udid: "U", argsOverride: printing([
            #"{"type":"lc-cleaned","udid":"U","bundle_id":"b","removed":["example.ipa"],"kept":3}"#,
        ]))
        XCTAssertEqual(store.run(for: "U")?.action, .clean)
        XCTAssertEqual(store.run(for: "U")?.cleaned.map(\.removed), [["example.ipa"]])
        XCTAssertNil(store.run(for: "U")?.pushed, "a new run starts clean")
    }

    /// `--lc-clean` reports one `lc-cleaned` per LiveContainer instance it
    /// cleaned — the primary first, then LiveContainer2/3 — and the run used to
    /// hold a single record, so the last instance's event overwrote the
    /// primary's and the certificate's removal vanished from the report.
    @MainActor
    func test_a_clean_keeps_every_instances_record_in_order() async {
        let store = LiveContainerStore(runner: sh())
        await store.clean(udid: "U", argsOverride: printing([
            #"{"type":"lc-cleaned","udid":"U","bundle_id":"com.example.lc.primary","removed":["AppleDevelopment.p12","example.ipa"],"kept":1}"#,
            #"{"type":"lc-cleaned","udid":"U","bundle_id":"com.example.lc.second","removed":["other.ipa"],"kept":0}"#,
        ]))
        let cleaned = store.run(for: "U")?.cleaned ?? []
        XCTAssertEqual(cleaned.map(\.bundleId), ["com.example.lc.primary", "com.example.lc.second"])
        XCTAssertEqual(cleaned.map(\.removed), [["AppleDevelopment.p12", "example.ipa"], ["other.ipa"]])
    }

    /// One record reads as it always has. More than one names each instance —
    /// by the name it calls itself when the status lists it, by bundle id when
    /// it doesn't — so the user can tell which LiveContainer lost which file.
    // MARK: - The device page's card (D§6.2)

    private func instance(_ version: String, role: String = "primary") throws -> LCInstanceRecord {
        let line = #"{"type":"lc-status","udid":"U","reachable":true,"instances":[{"bundle_id":"com.kdt.livecontainer.ABCDE12345","version":"\#(version)","role":"\#(role)","wildcard_signed":false}],"managed_by":"graft","latest":null,"update_available":false,"sources":{}}"#
        guard case let .lcStatus(status)? = line.buildEvents().first, let first = status.instances.first else {
            throw XCTSkip("fixture did not decode")
        }
        return first
    }

    /// One line per copy: up to date, a newer version available, or no
    /// status when the latest release is unknown. Versions compare as
    /// numbers, so 3.10.0 is newer than 3.9.0.
    func test_a_copy_reads_in_one_line() throws {
        typealias S = DeviceLiveContainerSection
        let latest = LCStatusRecord.Latest(version: "3.4.0", channel: "nightly")
        XCTAssertEqual(S.instanceLine(try instance("3.4.0"), latest: latest), "LiveContainer 3.4.0 · up to date")
        XCTAssertEqual(S.instanceLine(try instance("3.4.0"), latest: .init(version: "3.5.0", channel: "nightly")),
                       "LiveContainer 3.4.0 · 3.5.0 available")
        XCTAssertEqual(S.instanceLine(try instance("3.9.0"), latest: .init(version: "3.10.0", channel: "nightly")),
                       "LiveContainer 3.9.0 · 3.10.0 available")
        XCTAssertEqual(S.instanceLine(try instance("3.4.0"), latest: nil), "LiveContainer 3.4.0",
                       "the lookup failed: no claim either way")
        XCTAssertFalse(S.instanceLine(try instance("3.3.0", role: "legacy"), latest: latest).contains("·"),
                       "the CLI counts no update for a legacy copy")
        XCTAssertEqual(S.notInstalledLine, "LiveContainer not installed")
    }

    /// Copies from (role, version, wildcard) triples, in the order given.
    private func copies(_ specs: [(role: String, version: String, wildcard: Bool)]) throws -> [LCInstanceRecord] {
        let items = specs.enumerated().map { i, c in
            #"{"bundle_id":"com.kdt.livecontainer.C\#(i)","version":"\#(c.version)","role":"\#(c.role)","wildcard_signed":\#(c.wildcard)}"#
        }.joined(separator: ",")
        let line = #"{"type":"lc-status","udid":"U","reachable":true,"instances":[\#(items)],"managed_by":"graft","latest":null,"update_available":false,"sources":{}}"#
        guard case let .lcStatus(status)? = line.buildEvents().first else { throw XCTSkip("fixture did not decode") }
        return status.instances
    }

    private func three(version: String = "3.7.2", wildcard: Bool = false, role: String? = nil)
        throws -> [LCInstanceRecord] {
        try copies([("primary", version, false), ("2", version, wildcard), (role ?? "3", version, false)])
    }

    /// Copies on one version share a line, with a dim one naming them; any
    /// other set is one line per copy.
    func test_copies_on_the_same_version_share_one_line() throws {
        typealias S = DeviceLiveContainerSection
        let behind = LCStatusRecord.Latest(version: "3.8.15", channel: "nightly")
        let names = "3 copies on this device: LiveContainer, LiveContainer2, LiveContainer3"

        let one = try copies([("primary", "3.7.2", false)])
        XCTAssertEqual(S.instanceLines(one, latest: behind),
                       [.init(text: "LiveContainer 3.7.2 · 3.8.15 available", dim: false, instance: one[0])])

        let same = try three()
        XCTAssertEqual(S.instanceLines(same, latest: behind), [
            .init(text: "LiveContainer 3.7.2 · 3.8.15 available", dim: false, instance: nil),
            .init(text: names, dim: true, instance: nil),
        ])
        XCTAssertEqual(S.instanceLines(same, latest: .init(version: "3.7.2", channel: "nightly")), [
            .init(text: "LiveContainer 3.7.2 · up to date", dim: false, instance: nil),
            .init(text: names, dim: true, instance: nil),
        ])
        XCTAssertEqual(S.instanceLines(same, latest: nil), [
            .init(text: "LiveContainer 3.7.2", dim: false, instance: nil),
            .init(text: names, dim: true, instance: nil),
        ])
        XCTAssertEqual(S.instanceLines(Array(same.prefix(2)), latest: nil).last?.text,
                       "2 copies on this device: LiveContainer, LiveContainer2")

        let mixed = try copies([("primary", "3.7.2", false), ("2", "3.8.15", false), ("3", "3.7.2", false)])
        XCTAssertEqual(S.instanceLines(mixed, latest: behind).map(\.text), [
            "LiveContainer 3.7.2 · 3.8.15 available",
            "LiveContainer2 3.8.15 · up to date",
            "LiveContainer3 3.7.2 · 3.8.15 available",
        ])
        XCTAssertEqual(S.instanceLines(mixed, latest: behind).map(\.instance), mixed.map { $0 })
        XCTAssertEqual(S.instanceLines(mixed, latest: behind).map(\.dim), [false, false, false])

        let wildcard = try three(wildcard: true)
        XCTAssertEqual(S.instanceLines(wildcard, latest: behind).map(\.text), [
            "LiveContainer 3.7.2 · 3.8.15 available",
            "LiveContainer2 3.7.2 · 3.8.15 available",
            "LiveContainer3 3.7.2 · 3.8.15 available",
        ], "a wildcard-signed copy keeps its own line and warning")
        XCTAssertEqual(S.instanceLines(wildcard, latest: behind).map { $0.instance?.wildcardSigned }, [false, true, false])

        let legacy = try three(role: "legacy")
        XCTAssertEqual(S.instanceLines(legacy, latest: behind).map(\.text), [
            "LiveContainer 3.7.2 · 3.8.15 available",
            "LiveContainer2 3.7.2 · 3.8.15 available",
            "com.kdt.livecontainer.C2 3.7.2",
        ], "a legacy copy is never folded in")
    }

    /// The card's button, named for what the device needs (the usability
    /// batch, item 9): Install with none there, Update when the CLI says a
    /// newer release is out (`update_available`), Set up otherwise. A free
    /// Apple ID's sheet installs nothing, so on a free Apple ID it's Set up
    /// in every state, none there included; nil (not known yet) is named as
    /// a paid account is. Only Update is filled.
    func test_the_livecontainer_button_is_named_for_what_the_device_needs() throws {
        typealias S = DeviceLiveContainerSection
        func status(instances: String, update: Bool) throws -> LCStatusRecord {
            let line = #"{"type":"lc-status","udid":"U","reachable":true,"instances":\#(instances),"managed_by":"unknown","latest":{"version":"3.9.0","channel":"nightly"},"update_available":\#(update),"sources":{}}"#
            guard case let .lcStatus(record)? = line.buildEvents().first else {
                throw XCTSkip("fixture did not decode: \(line)")
            }
            return record
        }
        let copy = #"[{"bundle_id":"com.kdt.livecontainer.ABCDE12345","version":"3.8.14","role":"primary","wildcard_signed":false}]"#
        let none = try status(instances: "[]", update: false)
        let behind = try status(instances: copy, update: true)
        let current = try status(instances: copy, update: false)
        for account in [AccountMode.paid, nil] {
            XCTAssertEqual(S.setUpButton(for: none, account: account), .install, "\(String(describing: account))")
        }
        for account in [AccountMode.paid, .free, nil] {
            XCTAssertEqual(S.setUpButton(for: current, account: account), .setUp, "\(String(describing: account))")
        }
        XCTAssertEqual(S.setUpButton(for: none, account: .free), .setUp, "a free Apple ID's sheet installs nothing")
        XCTAssertEqual(S.setUpButton(for: behind, account: .paid), .update)
        XCTAssertEqual(S.setUpButton(for: behind, account: nil), .update, "not known to be free")
        XCTAssertEqual(S.setUpButton(for: behind, account: .free), .setUp, "the other tool updates it")
        XCTAssertEqual([S.SetUpButton.install, .update, .setUp].map(\.label),
                       ["Install LiveContainer…", "Update LiveContainer…", "Set up LiveContainer…"])
        XCTAssertEqual([S.installLabel, S.updateLabel, S.setUpLabel],
                       ["Install LiveContainer…", "Update LiveContainer…", "Set up LiveContainer…"])
        XCTAssertEqual([S.SetUpButton.install, .update, .setUp].map(\.filled), [false, true, false])
    }

    /// ⋯ holds Remove certificate and IPAs…, which asks first, in D§6.2's
    /// words; a device with no LiveContainer has nothing in it.
    func test_remove_certificate_and_ipas_asks_first() throws {
        typealias S = DeviceLiveContainerSection
        guard case let .lcStatus(status)? = Self.ipadStatus.buildEvents().first else {
            return XCTFail("status fixture did not decode")
        }
        XCTAssertEqual(S.moreItems(for: status), [.removeCertificateAndIPAs])
        XCTAssertEqual(S.MoreItem.removeCertificateAndIPAs.label, "Remove certificate and IPAs…")
        XCTAssertEqual(S.removeTitle(name: "iPhone 15 Pro"), "Remove the certificate and IPAs from iPhone 15 Pro?")
        XCTAssertEqual(S.removeMessage, "Removes the signing certificate and the IPAs Graft delivered from "
                       + "LiveContainer's Documents folder. Nothing else changes.")
        let empty = #"{"type":"lc-status","udid":"U","reachable":true,"instances":[],"managed_by":"unknown","latest":null,"update_available":false,"sources":{}}"#
        guard case let .lcStatus(none)? = empty.buildEvents().first else { return XCTFail("fixture did not decode") }
        XCTAssertEqual(S.moreItems(for: none), [])
        XCTAssertFalse(S.blocks(for: none, account: .paid).contains(.more))
    }

    /// D§6.2's other shortened warnings, word for word: the certificate
    /// left on the device and another device's task.
    func test_the_cards_warnings_are_short_and_keep_their_fact() {
        typealias S = DeviceLiveContainerSection
        XCTAssertEqual(S.reminder(name: "iPhone 15 Pro"),
                       "Certificate still on iPhone 15 Pro. Apps in LiveContainer can read it.")
        XCTAssertEqual(S.removeCertificateLabel, "Remove certificate")
        XCTAssertEqual(S.busyLine(elsewhere: "iPad mini"),
                       "LiveContainer task running on iPad mini. This device's actions wait until it finishes.")
        XCTAssertEqual(S.setUpLabel, "Set up LiveContainer…")
    }

    func test_the_clean_report_names_each_instance_when_there_is_more_than_one() throws {
        func record(_ id: String, _ removed: [String]) throws -> LCCleanedRecord {
            let names = removed.map { "\"\($0)\"" }.joined(separator: ",")
            let line = #"{"type":"lc-cleaned","udid":"U","bundle_id":"\#(id)","removed":[\#(names)],"kept":0}"#
            guard case let .lcCleaned(r)? = line.buildEvents().first else {
                throw XCTSkip("fixture did not decode: \(line)")
            }
            return r
        }
        let primary = try record("com.kdt.livecontainer.ABCDE12345", ["AppleDevelopment.p12"])
        let second = try record("com.kdt.LiveContainer2.ABCDE12345", [])
        let unknown = try record("com.example.lc.other", ["a.ipa"])
        guard case let .lcStatus(status)? = Self.ipadStatus.buildEvents().first else {
            return XCTFail("status fixture did not decode")
        }

        XCTAssertEqual(
            DeviceLiveContainerSection.cleanedLines([primary], instances: status.instances),
            ["✓ Removed AppleDevelopment.p12"]
        )
        XCTAssertEqual(DeviceLiveContainerSection.cleanedLines([], instances: status.instances), [])
        XCTAssertEqual(
            DeviceLiveContainerSection.cleanedLines([try record("com.kdt.livecontainer.ABCDE12345", [])],
                                                    instances: status.instances),
            ["✓ Nothing to remove"], "the action is Remove certificate and IPAs…, not Clean up"
        )
        XCTAssertEqual(
            DeviceLiveContainerSection.cleanedLines(
                [primary, second, unknown], instances: status.instances
            ),
            [
                "✓ LiveContainer: removed AppleDevelopment.p12",
                "✓ LiveContainer2: nothing to remove",
                "✓ com.example.lc.other: removed a.ipa",
            ]
        )
    }
}
