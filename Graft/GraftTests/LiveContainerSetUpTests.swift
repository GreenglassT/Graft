import SwiftUI
import XCTest
@testable import Graft

/// A stand-in `graft` for the `--lc-*` verbs. It appends each argv to
/// `argv.log` and answers each verb as the real one does:
/// - `--lc-status`: one `lc-status` for the iPad, with `certificate_pushed`
///   true while `cert.mark` exists (standing in for the build log's record),
///   the primary listed unless `no-primary` exists, managed by AltStore
///   while `altstore` exists, and held until `hold-status` is gone;
/// - `--lc-install`: with `fail-check`, fails before any progress, as the
///   registered-device check does (Plan E); otherwise `fetch` progress, then
///   with `hang-install` it waits, with `fail-install` it fails, and
///   otherwise it installs the primary;
/// - `--lc-push-cert`: with `fail-push`, fails; otherwise makes `cert.mark`;
/// - `--lc-clean`: removes `cert.mark`;
/// - `--settings`: with `no-key`, settings whose `app_store_connect` is null
///   (no key); otherwise nothing, so the sheet knows nothing of the key and
///   disables nothing;
/// - `--device-info`: Developer Mode off with `devmode-off`, on with
///   `devmode-on`, otherwise null (couldn't tell).
struct FakeLiveContainerCLI {
    static let primary = "com.kdt.livecontainer.ABCDE12345"
    let dir: URL

    var runner: CLIRunner { CLIRunner(executable: dir.appending(path: "graft")) }

    init(for test: XCTestCase, udid: String, freeSteps: [String] = []) throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "lc_setup_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let made = dir
        test.addTeardownBlock { try? FileManager.default.removeItem(at: made) }
        let steps = freeSteps.map { "\"\($0)\"" }.joined(separator: ",")
        let p = Self.primary
        let script = """
        #!/bin/sh
        D='\(dir.path)'
        echo "$*" >> "$D/argv.log"
        case "$*" in
        *--lc-status*)
          while [ -f "$D/hold-status" ]; do sleep 0.05; done
          if [ -f "$D/cert.mark" ]; then P=true; else P=false; fi
          V=3.8.14; U=false
          if [ -f "$D/behind" ]; then V=3.8.0; U=true; fi
          I='[{"bundle_id":"\(p)","version":"'"$V"'","role":"primary","wildcard_signed":false}]'
          if [ -f "$D/no-primary" ]; then I='[]'; fi
          if [ -f "$D/three-same" ]; then I='[{"bundle_id":"\(p)","version":"3.7.2","role":"primary","wildcard_signed":false},{"bundle_id":"\(p)2","version":"3.7.2","role":"2","wildcard_signed":false},{"bundle_id":"\(p)3","version":"3.7.2","role":"3","wildcard_signed":false}]'; fi
          if [ -f "$D/three-mixed" ]; then I='[{"bundle_id":"\(p)","version":"3.7.2","role":"primary","wildcard_signed":false},{"bundle_id":"\(p)2","version":"3.8.14","role":"2","wildcard_signed":false},{"bundle_id":"\(p)3","version":"3.7.2","role":"3","wildcard_signed":false}]'; fi
          M=graft
          if [ -f "$D/altstore" ]; then M=altstore; fi
          printf '%s\\n' '{"type":"lc-status","udid":"\(udid)","reachable":true,"instances":'"$I"',"managed_by":"'"$M"'","latest":{"version":"3.8.14","channel":"nightly"},"update_available":'"$U"',"sources":{},"certificate_pushed":'"$P"',"free_setup_steps":[\(steps)]}'
          ;;
        *--lc-install*)
          if [ -f "$D/fail-check" ]; then
            echo "error: Example iPad isn't registered in your developer account: add it at developer.apple.com, then try again" >&2
            exit 7
          fi
          printf '%s\\n' '{"type":"lc-install-progress","udid":"\(udid)","instance":null,"step":"fetch","detail":"LiveContainer (nightly)"}'
          if [ -f "$D/hang-install" ]; then exec sleep 30; fi
          if [ -f "$D/fail-install" ]; then
            echo "error: installing \(p) failed" >&2
            exit 8
          fi
          printf '%s\\n' '{"type":"lc-installed","udid":"\(udid)","bundle_id":"\(p)","instance":1,"version":"3.8.14","channel":"nightly"}'
          ;;
        *--lc-push-cert*)
          if [ -f "$D/fail-push" ]; then
            echo "error: \(p) already has a Documents/AppleDevelopment.p12 that Graft did not push; not overwriting it" >&2
            exit 21
          fi
          touch "$D/cert.mark"
          printf '%s\\n' '{"type":"lc-cert-pushed","udid":"\(udid)","bundle_id":"\(p)","path":"Documents/AppleDevelopment.p12"}'
          ;;
        *--lc-clean*)
          rm -f "$D/cert.mark"
          printf '%s\\n' '{"type":"lc-cleaned","udid":"\(udid)","bundle_id":"\(p)","removed":["AppleDevelopment.p12"],"kept":0}'
          ;;
        *--settings*)
          if [ -f "$D/no-key" ]; then
            printf '%s\\n' '{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c","signing_profile":"/p","signing_team_id":"ABCDE12345","app_store_connect":null}'
          fi
          ;;
        *--device-info*)
          DM=null
          if [ -f "$D/devmode-off" ]; then DM=false; fi
          if [ -f "$D/devmode-on" ]; then DM=true; fi
          printf '%s\\n' '{"type":"device-info","udid":"\(udid)","reachable":true,"total_bytes":null,"free_bytes":null,"battery_percent":null,"battery_charging":null,"developer_mode":'"$DM"'}'
          ;;
        esac
        """
        let file = dir.appending(path: "graft")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// Turn a marker on or off: `fail-check`, `fail-install`, `hang-install`,
    /// `fail-push`, `no-primary`, `three-same` and `three-mixed` (three copies), `behind` (an older copy, with an update
    /// out), `altstore`, `hold-status`, `no-key`,
    /// `devmode-off`, `devmode-on`, or `cert.mark` (the certificate's record).
    func set(_ marker: String, _ on: Bool = true) throws {
        let file = dir.appending(path: marker)
        if on {
            try Data().write(to: file)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Every argv the CLI was run with, in order.
    var argv: [String] {
        ((try? String(contentsOf: dir.appending(path: "argv.log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// Each run's verb (`--lc-install`, …), in order: the word after `--json`.
    var verbs: [String] {
        argv.map { line in line.split(separator: " ").dropFirst().first.map(String.init) ?? "" }
    }
}

/// Set Up LiveContainer (spec §5c): what `--lc-status` says about the
/// certificate and a free Apple ID's steps, the store's Set Up run, the
/// sheet's words and both accounts' variants, the device page's reminder, and
/// the two ways into the sheet.
///
/// The CLI is `FakeLiveContainerCLI`. Hosted views skip when macOS isn't
/// serving the accessibility tree.
@MainActor
final class LiveContainerSetUpTests: XCTestCase {
    static let udid = "00008030-0000000000000002"

    /// One `lc-status` for the iPad, with `tail` after `sources`.
    func status(_ tail: String) -> LCStatusRecord? {
        let line = #"{"type":"lc-status","udid":"\#(Self.udid)","reachable":true,"instances":[],"managed_by":"unknown","latest":null,"update_available":false,"sources":{}\#(tail)}"#
        if case let .lcStatus(record)? = line.buildEvents().first { return record }
        return nil
    }

    /// Another device, an iPhone, for choices kept per device.
    static let otherUDID = "0000XXXX-XXXXXXXXXXXXXX03"

    /// The iPad, as `--devices` lists it, or another device by `udid` and
    /// `name`.
    func deviceRecord(udid other: String? = nil, name: String = "Example iPad") -> DeviceRecord? {
        let udid = other ?? Self.udid
        let line = #"{"type":"device","udid":"\#(udid)","name":"\#(name)","model":"iPad13,16","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":null,"is_default":false}"#
        if case let .device(record)? = line.buildEvents().first { return record }
        return nil
    }

    // MARK: - What --lc-status says

    func test_status_says_whether_a_certificate_of_grafts_is_on_the_device() throws {
        XCTAssertTrue(try XCTUnwrap(status(#","certificate_pushed":true"#)).certificatePushed)
        XCTAssertFalse(try XCTUnwrap(status(#","certificate_pushed":false"#)).certificatePushed)
        XCTAssertFalse(try XCTUnwrap(status("")).certificatePushed, "an older CLI says nothing: no reminder")
    }

    func test_status_carries_a_free_apple_ids_device_steps() throws {
        let steps = ["Install SideStore (https://example.invalid/sidestore).", "Install LiveContainer."]
        let tail = #","free_setup_steps":["Install SideStore (https://example.invalid/sidestore).","Install LiveContainer."]"#
        XCTAssertEqual(try XCTUnwrap(status(tail)).freeSetupSteps, steps)
        XCTAssertEqual(try XCTUnwrap(status("")).freeSetupSteps, [])
    }

    /// The premise every test below stands on.
    /// The checkbox is selected, in American English, not ticked (final
    /// review part 1, #4), as the README and the CLI's note say it.
    func test_the_certificate_checkbox_note_says_selecting() {
        XCTAssertEqual(SetUpLiveContainerSheet.tickNote(name: "Example iPad"),
                       "Checking this removes it from Example iPad, where LiveContainer's apps could read it.")
        XCTAssertEqual(SetUpLiveContainerSheet.tickWaits(name: "Example iPad"),
                       "No Graft certificate is on Example iPad. Set up copies one to it.")
        XCTAssertEqual(SetUpLiveContainerSheet.tickWaits(name: "Example iPad", verb: .install),
                       "No Graft certificate is on Example iPad. Install copies one to it.")
        XCTAssertEqual(SetUpLiveContainerSheet.tickWaits(name: "Example iPad", verb: .update),
                       "No Graft certificate is on Example iPad. Update copies one to it.")
    }

    func test_the_stand_in_cli_answers_as_the_real_one() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let store = LiveContainerStore(runner: cli.runner)

        await store.load(udid: Self.udid)
        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, false)
        try cli.set("cert.mark")
        await store.load(udid: Self.udid)

        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, true)
        XCTAssertEqual(cli.verbs, ["--lc-status", "--lc-status"])
    }

    // MARK: - The store's Set Up

    func test_set_up_installs_then_puts_the_certificate_on() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let store = LiveContainerStore(runner: cli.runner)

        await store.runSetUp(udid: Self.udid, instances: [1], channel: "nightly")

        XCTAssertEqual(cli.verbs, ["--lc-install", "--lc-status", "--lc-push-cert", "--lc-status"],
                       "install, then the certificate, each followed by a fresh status")
        XCTAssertEqual(cli.argv.first,
                       "--json --lc-install --device \(Self.udid) --instances 1 --channel nightly")
        let setUp = try XCTUnwrap(store.setUp)
        XCTAssertEqual(setUp.states, [.check: .done, .install: .done, .pushCert: .done])
        XCTAssertEqual(setUp.left, [])
        XCTAssertTrue(setUp.finished)
        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, true, "the reminder's fact, from the CLI")
        XCTAssertFalse(store.isBusy)
    }

    /// Plan E's refresh found the device isn't registered: `--lc-install`
    /// stops before any progress, which is Set Up's first step.
    func test_a_device_the_account_doesnt_have_stops_set_up_at_the_check() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("fail-check")
        let store = LiveContainerStore(runner: cli.runner)

        await store.runSetUp(udid: Self.udid, instances: [1], channel: nil)

        XCTAssertEqual(cli.verbs, ["--lc-install", "--lc-status"], "the certificate step never ran")
        let setUp = try XCTUnwrap(store.setUp)
        guard case let .failed(message)? = setUp.states[.check] else {
            return XCTFail("the check should have failed: \(setUp.states)")
        }
        XCTAssertTrue(message.contains("isn't registered in your developer account"), message)
        XCTAssertEqual(setUp.states[.install], .notRun)
        XCTAssertEqual(setUp.states[.pushCert], .notRun)
        XCTAssertEqual(setUp.left, [.check, .install, .pushCert])
    }

    func test_a_failed_install_stops_set_up_after_the_check() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("fail-install")
        let store = LiveContainerStore(runner: cli.runner)

        await store.runSetUp(udid: Self.udid, instances: [1], channel: nil)

        XCTAssertEqual(cli.verbs, ["--lc-install", "--lc-status"])
        let setUp = try XCTUnwrap(store.setUp)
        XCTAssertEqual(setUp.states[.check], .done, "it got past the check to the download")
        guard case let .failed(message)? = setUp.states[.install] else {
            return XCTFail("the install should have failed: \(setUp.states)")
        }
        XCTAssertTrue(message.contains("Installing"), message)
        XCTAssertEqual(setUp.states[.pushCert], .notRun)
        XCTAssertEqual(setUp.left, [.install, .pushCert])
    }

    func test_a_failed_certificate_push_leaves_only_the_push() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("fail-push")
        let store = LiveContainerStore(runner: cli.runner)

        await store.runSetUp(udid: Self.udid, instances: [1], channel: nil)

        XCTAssertEqual(cli.verbs, ["--lc-install", "--lc-status", "--lc-push-cert", "--lc-status"])
        let setUp = try XCTUnwrap(store.setUp)
        XCTAssertEqual(setUp.states[.check], .done)
        XCTAssertEqual(setUp.states[.install], .done)
        guard case let .failed(message)? = setUp.states[.pushCert] else {
            return XCTFail("the push should have failed: \(setUp.states)")
        }
        XCTAssertTrue(message.contains("not overwriting it"), message)
        XCTAssertEqual(setUp.left, [.pushCert])
        XCTAssertTrue(setUp.resumesAtCertificate)
        XCTAssertTrue(store.resumesAtCertificate(udid: Self.udid, instances: [1], channel: nil))
        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, false)
    }

    func test_set_up_again_after_a_failed_push_puts_the_certificate_on_only() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("fail-push")
        let store = LiveContainerStore(runner: cli.runner)
        await store.runSetUp(udid: Self.udid, instances: [1], channel: nil)
        try cli.set("fail-push", false)

        await store.runSetUp(udid: Self.udid, instances: [1], channel: nil)

        XCTAssertEqual(Array(cli.verbs.dropFirst(4)), ["--lc-push-cert", "--lc-status"], "no second install")
        XCTAssertEqual(store.setUp?.states, [.check: .done, .install: .done, .pushCert: .done])
        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, true)
    }

    // MARK: When Set Up again starts over (review amendment 3)

    /// After a failed push, `runSetUp` again for the same udid, instances
    /// and channel; true when it went straight to the certificate.
    private func resumed(
        _ cli: FakeLiveContainerCLI, _ store: LiveContainerStore,
        udid: String = LiveContainerSetUpTests.udid, instances: Set<Int> = [1], channel: String? = nil,
        between: () async throws -> Void = {}
    ) async throws -> Bool {
        try cli.set("fail-push")
        await store.runSetUp(udid: Self.udid, instances: [1], channel: nil)
        XCTAssertTrue(store.setUp?.resumesAtCertificate == true, "premise: the push failed after the install")
        try await between()
        try cli.set("fail-push", false)
        let before = cli.verbs.count
        await store.runSetUp(udid: udid, instances: instances, channel: channel)
        return !cli.verbs.dropFirst(before).contains("--lc-install")
    }

    /// The premise for the guards below: unchanged, it resumes.
    func test_set_up_again_unchanged_resumes() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let resumed = try await resumed(cli, LiveContainerStore(runner: cli.runner))
        XCTAssertTrue(resumed)
    }

    func test_set_up_on_another_device_runs_in_full() async throws {
        let other = "00008030-00000000000000FF"
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let store = LiveContainerStore(runner: cli.runner)
        let resumed = try await resumed(cli, store, udid: other, between: {
            await store.load(udid: other)
            XCTAssertEqual(store.status[other]?.hasPrimary, true, "premise: it has a primary too")
        })
        XCTAssertFalse(resumed, "the install that's done is on the other device")
    }

    func test_changed_choices_mean_a_full_run() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let more = try await resumed(cli, LiveContainerStore(runner: cli.runner), instances: [1, 2])
        XCTAssertFalse(more, "another LiveContainer to install")
        let other = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let stable = try await resumed(other, LiveContainerStore(runner: other.runner), channel: "stable")
        XCTAssertFalse(stable, "another channel to install from")
    }

    /// The LiveContainer it installed was deleted since: the push has
    /// nowhere to go until it's installed again.
    func test_set_up_resumes_only_while_the_primary_is_still_there() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let store = LiveContainerStore(runner: cli.runner)
        let resumed = try await resumed(cli, store, between: {
            try cli.set("no-primary")
            await store.load(udid: Self.udid)
            XCTAssertEqual(store.status[Self.udid]?.instances, [], "premise")
        })
        XCTAssertFalse(resumed)
    }

    /// The last run is no longer the failed push: a removal ran since.
    func test_set_up_resumes_only_straight_after_its_failed_push() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let store = LiveContainerStore(runner: cli.runner)
        let resumed = try await resumed(cli, store, between: {
            await store.removeCert(udid: Self.udid)
            XCTAssertNotNil(store.setUp, "premise: a removal (the tick) doesn't end Set Up")
        })
        XCTAssertFalse(resumed)
    }

    /// Install, Put certificate and Clean up, one step at a time, end Set Up:
    /// its rows go, and the next Set Up runs in full.
    func test_a_one_step_action_ends_set_up() async throws {
        for start in [
            { (s: LiveContainerStore) in s.startInstall(udid: Self.udid, instances: [1], channel: nil) },
            { (s: LiveContainerStore) in s.startPushCert(udid: Self.udid) },
            { (s: LiveContainerStore) in s.startClean(udid: Self.udid) },
        ] {
            let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
            let store = LiveContainerStore(runner: cli.runner)
            let resumed = try await resumed(cli, store, between: {
                try cli.set("fail-push", false)
                start(store)
                await store.currentAction?.value
                XCTAssertNil(store.setUp)
            })
            XCTAssertFalse(resumed)
        }
    }

    /// A resumed push that fails again doesn't make every later Set Up skip
    /// the install: the next one starts over, from the check.
    func test_a_resumed_push_that_fails_again_starts_the_next_one_over() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let store = LiveContainerStore(runner: cli.runner)
        try cli.set("fail-push")
        await store.runSetUp(udid: Self.udid, instances: [1], channel: nil)
        await store.runSetUp(udid: Self.udid, instances: [1], channel: nil)
        XCTAssertEqual(Array(cli.verbs.dropFirst(4)), ["--lc-push-cert", "--lc-status"], "premise: it resumed")
        XCTAssertEqual(store.setUp?.left, [.pushCert])

        XCTAssertEqual(store.setUp?.resumesAtCertificate, false)
        let before = cli.verbs.count
        await store.runSetUp(udid: Self.udid, instances: [1], channel: nil)
        XCTAssertEqual(cli.verbs.dropFirst(before).first, "--lc-install")
    }

    func test_stop_during_the_install_ends_set_up_there() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("hang-install")
        let store = LiveContainerStore(runner: cli.runner)

        store.startSetUp(udid: Self.udid, instances: [1], channel: nil)
        let deadline = Date().addingTimeInterval(10)
        while store.run(for: Self.udid)?.progress.isEmpty ?? true, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(store.isBusy, "premise: the install is running")
        let action = store.currentAction
        store.stop()
        await action?.value

        let setUp = try XCTUnwrap(store.setUp)
        XCTAssertEqual(setUp.states[.check], .done)
        XCTAssertEqual(setUp.states[.install], .stopped)
        XCTAssertEqual(setUp.states[.pushCert], .notRun)
        XCTAssertTrue(setUp.stopped)
        XCTAssertFalse(cli.verbs.contains("--lc-push-cert"))
        XCTAssertFalse(store.isBusy)
    }

    /// The reminder follows a removal or a clean up at once.
    func test_a_removal_or_clean_up_reads_the_status_again() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("cert.mark")
        let store = LiveContainerStore(runner: cli.runner)
        await store.load(udid: Self.udid)
        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, true, "premise")

        await store.removeCert(udid: Self.udid)
        XCTAssertEqual(Array(cli.verbs.suffix(2)), ["--lc-clean", "--lc-status"])
        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, false)

        try cli.set("cert.mark")
        await store.load(udid: Self.udid)
        await store.clean(udid: Self.udid)
        XCTAssertEqual(Array(cli.verbs.suffix(2)), ["--lc-clean", "--lc-status"])
        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, false)
    }

    /// Between Set Up's two runs (here, the status read after the install)
    /// nothing runs, and still every button that starts one waits, here and
    /// on another device's page.
    func test_set_up_is_busy_between_its_runs_and_says_where() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("hold-status")
        let store = LiveContainerStore(runner: cli.runner)

        store.startSetUp(udid: Self.udid, instances: [1], channel: nil)
        let deadline = Date().addingTimeInterval(10)
        while !cli.verbs.contains("--lc-status"), Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(cli.verbs, ["--lc-install", "--lc-status"], "premise: between the two runs")
        XCTAssertFalse(store.isRunning, "premise: the install's run is over")
        XCTAssertTrue(store.isBusy)
        XCTAssertEqual(store.busyElsewhere(than: "00008030-00000000000000FF"), Self.udid)
        XCTAssertNil(store.busyElsewhere(than: Self.udid))
        try cli.set("hold-status", false)
        await store.currentAction?.value
        XCTAssertFalse(store.isBusy)
    }

    // MARK: - The sheet's words and variants

    /// One `lc-status` for the iPad, reachable or not, with or without the
    /// primary, managed by `managedBy`.
    func lcStatus(
        managedBy: String = "unknown", reachable: Bool = true, primary: Bool = true
    ) -> LCStatusRecord? {
        let list = primary
            ? #"[{"bundle_id":"\#(FakeLiveContainerCLI.primary)","version":"3.8.14","role":"primary","wildcard_signed":false}]"#
            : "[]"
        let error = reachable ? "" : #","error":"Device not found""#
        let line = #"{"type":"lc-status","udid":"\#(Self.udid)","reachable":\#(reachable)\#(error),"instances":\#(list),"managed_by":"\#(managedBy)","latest":null,"update_available":false,"sources":{}}"#
        if case let .lcStatus(record)? = line.buildEvents().first { return record }
        return nil
    }

    func test_only_a_paid_account_gets_the_set_up_button() {
        XCTAssertTrue(SetUpLiveContainerSheet.showsSetUp(account: .paid))
        XCTAssertTrue(SetUpLiveContainerSheet.showsSetUp(account: nil), "not known yet disables nothing")
        XCTAssertFalse(SetUpLiveContainerSheet.showsSetUp(account: .free))
    }

    /// The password is the person's, and Settings › Set .p12 password keeps
    /// it in the keychain: "Graft never asks for it" wasn't so.
    func test_the_paid_device_steps_name_the_device_and_leave_the_password_to_its_owner() {
        let steps = SetUpLiveContainerSheet.deviceSteps(account: .paid, kind: "iPad")
        XCTAssertEqual(steps.map(\.removesCertificate), [true, false, false, false])
        XCTAssertTrue(steps[0].text.contains("On My iPad › LiveContainer"), steps[0].text)
        // A model Graft can't name is a "device" (`BuildTarget.deviceKind`);
        // the Files app has no "On My device".
        let unnamed = SetUpLiveContainerSheet.deviceSteps(account: .paid, kind: "device")
        XCTAssertTrue(unnamed[0].text.contains("(On My iPhone or iPad › LiveContainer)"), unnamed[0].text)
        // An iPod touch's folder is "On My iPod", as the Files app names it.
        let pod = SetUpLiveContainerSheet.deviceSteps(account: .paid, kind: BuildTarget.deviceKind(model: "iPod9,1"))
        XCTAssertTrue(pod[0].text.contains("(On My iPod › LiveContainer)"), pod[0].text)
        // Spec §7.9's step 1, word for word.
        XCTAssertEqual(steps[0].text, "Settings › Import Certificate: choose AppleDevelopment.p12 (On My iPad › "
                       + "LiveContainer), then enter its password on the device. On iOS 26 and later, apps "
                       + "won't open until the certificate is imported.")
        XCTAssertFalse(steps[0].text.contains("never asks"), steps[0].text)
        XCTAssertTrue(steps[1].text.contains("JIT-Less Diagnose"), steps[1].text)
        XCTAssertEqual(steps[2].text, "Import your apps from the Documents folder.")
        XCTAssertEqual(steps[3].text, "Long-press each app › Convert to Shared App.")
        XCTAssertEqual(SetUpLiveContainerSheet.checklistTitle(name: "Example iPad"),
                       "Then, in LiveContainer on Example iPad:")
    }

    func test_the_free_device_steps_have_no_certificate_of_grafts() {
        let steps = SetUpLiveContainerSheet.deviceSteps(account: .free, kind: "iPad")
        XCTAssertFalse(steps.contains(where: \.removesCertificate))
        XCTAssertFalse(steps.contains { $0.text.contains("AppleDevelopment.p12") })
        XCTAssertEqual(steps.map(\.text), Array(SetUpLiveContainerSheet.deviceSteps(account: .paid, kind: "iPad")
            .dropFirst().map(\.text)), "the same device steps, without Graft's certificate")
    }

    /// A paid account's phone where SideStore installed LiveContainer: its
    /// certificate comes from SideStore, which on iOS 26 nothing works
    /// without, and Graft put none there to tick off.
    func test_a_paid_sidestore_phone_imports_the_certificate_from_sidestore() {
        let steps = SetUpLiveContainerSheet.deviceSteps(account: .paid, kind: "iPad", managedBy: .altstore)
        XCTAssertFalse(steps.contains(where: \.removesCertificate))
        XCTAssertTrue(steps[0].text.hasPrefix("Settings › Import Certificate from SideStore"), steps[0].text)
        XCTAssertTrue(steps[0].text.contains("On iOS 26 and later, apps won't open until the certificate is imported."),
                      steps[0].text)
        XCTAssertFalse(steps.contains { $0.text.contains("AppleDevelopment.p12") })
        XCTAssertEqual(steps.dropFirst().map(\.text), Array(SetUpLiveContainerSheet.deviceSteps(
            account: .paid, kind: "iPad").dropFirst().map(\.text)))
    }

    /// With no steps from the CLI (an older one, or the device not read
    /// yet), the free side still says the step iOS 26 needs.
    func test_the_free_fallback_still_says_to_import_sidestores_certificate() {
        let fallback = SetUpLiveContainerSheet.freeFallback
        XCTAssertTrue(fallback[0].contains("SideStore or iloader"), fallback[0])
        XCTAssertTrue(fallback.contains { $0.contains("Import Certificate from SideStore") && $0.contains("iOS 26") },
                      "\(fallback)")
    }

    /// Not read yet, unreachable, SideStore's or AltStore's, busy, or nothing
    /// to install: no Set Up. A resume installs nothing, so it needs no
    /// LiveContainer ticked.
    func test_set_up_waits_for_a_device_graft_can_install_on() throws {
        typealias Sheet = SetUpLiveContainerSheet
        let ok = try XCTUnwrap(lcStatus())
        XCTAssertTrue(Sheet.setUpEnabled(status: ok, busy: false, instances: [1], resumes: false))
        XCTAssertFalse(Sheet.setUpEnabled(status: nil, busy: false, instances: [1], resumes: false), "not read")
        XCTAssertFalse(Sheet.setUpEnabled(status: try XCTUnwrap(lcStatus(reachable: false)), busy: false,
                                          instances: [1], resumes: false), "unreachable")
        XCTAssertFalse(Sheet.setUpEnabled(status: try XCTUnwrap(lcStatus(managedBy: "altstore", primary: false)),
                                          busy: false, instances: [1], resumes: false),
                       "SideStore is there and LiveContainer isn't: the CLI won't install")
        XCTAssertFalse(Sheet.setUpEnabled(status: try XCTUnwrap(lcStatus(managedBy: "altstore")),
                                          busy: false, instances: [1], resumes: false))
        XCTAssertFalse(Sheet.setUpEnabled(status: ok, busy: true, instances: [1], resumes: false))
        XCTAssertFalse(Sheet.setUpEnabled(status: ok, busy: false, instances: [], resumes: false))
        XCTAssertTrue(Sheet.setUpEnabled(status: ok, busy: false, instances: [], resumes: true))
    }

    /// The old gate: Put certificate on its own only with a primary Graft
    /// can put it in.
    func test_put_certificate_alone_is_offered_only_where_graft_can_put_it() throws {
        typealias Sheet = SetUpLiveContainerSheet
        XCTAssertTrue(Sheet.offersPushCert(status: try XCTUnwrap(lcStatus())))
        XCTAssertFalse(Sheet.offersPushCert(status: try XCTUnwrap(lcStatus(primary: false))))
        XCTAssertFalse(Sheet.offersPushCert(status: try XCTUnwrap(lcStatus(managedBy: "altstore"))))
        XCTAssertFalse(Sheet.offersPushCert(status: try XCTUnwrap(lcStatus(reachable: false))))
        XCTAssertFalse(Sheet.offersPushCert(status: nil))
    }

    func test_each_step_says_where_it_is() {
        typealias Sheet = SetUpLiveContainerSheet
        XCTAssertEqual(Sheet.stepLine(.check, .running, name: "Example iPad"),
                       "Check Example iPad and your developer account…")
        XCTAssertEqual(Sheet.stepLine(.check, .failed("Example iPad isn't registered"), name: "Example iPad"),
                       "Check Example iPad and your developer account: failed")
        XCTAssertEqual(Sheet.stepLine(.install, .done, name: "Example iPad"),
                       "Install LiveContainer from its GitHub releases: done")
        XCTAssertEqual(Sheet.stepLine(.install, .stopped, name: "Example iPad"),
                       "Install LiveContainer from its GitHub releases: stopped")
        XCTAssertEqual(Sheet.stepLine(.pushCert, .notRun, name: "Example iPad"),
                       "Copy the certificate to Example iPad: not run")
        XCTAssertEqual(Sheet.stepLine(.pushCert, .waiting, name: "Example iPad"),
                       "Copy the certificate to Example iPad")
    }

    /// The check's tooltip says when the registered devices are read
    /// again, and doesn't promise it: a pinned list never is.
    func test_the_check_says_when_it_reads_the_registered_devices_again() {
        let help = SetUpLiveContainerSheet.checkHelp(name: "Example iPad")
        XCTAssertTrue(help.contains("If Example iPad is new to the device list Graft saved, and you "
                                    + "haven't pinned that list"), help)
    }

    func test_a_failure_says_what_is_left_and_where_set_up_picks_up() {
        typealias Sheet = SetUpLiveContainerSheet
        var setUp = LiveContainerStore.SetUp(udid: Self.udid, instances: [1], channel: nil)
        setUp.states = [.check: .failed("x"), .install: .notRun, .pushCert: .notRun]
        setUp.finished = true
        XCTAssertEqual(Sheet.leftLine(setUp, name: "Example iPad"),
                       "Remaining: check Example iPad, install LiveContainer, copy the certificate to "
                       + "Example iPad. Running it again starts from the check.")

        setUp.states = [.check: .done, .install: .done, .pushCert: .failed("x")]
        XCTAssertEqual(Sheet.leftLine(setUp, name: "Example iPad"),
                       "Remaining: copy the certificate to Example iPad. Running it again copies the "
                       + "certificate without reinstalling.")

        setUp.resumed = true
        XCTAssertEqual(Sheet.leftLine(setUp, name: "Example iPad"),
                       "Remaining: copy the certificate to Example iPad. Running it again starts from the check.",
                       "a resumed push that failed again starts over")

        setUp.states = [.check: .done, .install: .done, .pushCert: .done]
        XCTAssertNil(Sheet.leftLine(setUp, name: "Example iPad"), "nothing is left")

        setUp.states = [.check: .done, .install: .running, .pushCert: .waiting]
        setUp.finished = false
        XCTAssertNil(Sheet.leftLine(setUp, name: "Example iPad"), "not while it runs")
    }

    /// VoiceOver hears each step as it starts, and how Set Up ended.
    func test_voiceover_hears_each_step_and_the_end() {
        typealias Sheet = SetUpLiveContainerSheet
        var setUp = LiveContainerStore.SetUp(udid: Self.udid, instances: [1], channel: nil)
        XCTAssertNil(Sheet.announcement(setUp, name: "Example iPad"), "nothing has started")
        setUp.states = [.check: .running, .install: .waiting, .pushCert: .waiting]
        XCTAssertEqual(Sheet.announcement(setUp, name: "Example iPad"),
                       "Check Example iPad and your developer account…")
        setUp.states = [.check: .done, .install: .running, .pushCert: .waiting]
        XCTAssertEqual(Sheet.announcement(setUp, name: "Example iPad"),
                       "Install LiveContainer from its GitHub releases…")
        setUp.states = [.check: .done, .install: .done, .pushCert: .done]
        setUp.finished = true
        XCTAssertEqual(Sheet.announcement(setUp, name: "Example iPad"),
                       "Done: LiveContainer and the certificate are on Example iPad.")
        setUp.states = [.check: .done, .install: .failed("x"), .pushCert: .notRun]
        XCTAssertEqual(Sheet.announcement(setUp, name: "Example iPad"), Sheet.leftLine(setUp, name: "Example iPad"))
    }

    func test_the_tick_shows_what_became_of_the_certificate() {
        typealias Sheet = SetUpLiveContainerSheet
        XCTAssertFalse(Sheet.importTicked(ticked: false, certificatePushed: true, busy: false), "untouched")
        XCTAssertTrue(Sheet.importTicked(ticked: true, certificatePushed: true, busy: true), "coming off")
        XCTAssertTrue(Sheet.importTicked(ticked: true, certificatePushed: false, busy: false), "off")
        XCTAssertFalse(Sheet.importTicked(ticked: true, certificatePushed: true, busy: false),
                       "the removal failed: it can be ticked again")
    }

    /// The tick's action is today's Remove certificate: the certificate only.
    func test_ticking_takes_the_certificate_off_and_nothing_else() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("cert.mark")
        let store = LiveContainerStore(runner: cli.runner)

        SetUpLiveContainerSheet.tick(false, store: store, udid: Self.udid)
        XCTAssertNil(store.currentAction, "unticking puts nothing back")

        SetUpLiveContainerSheet.tick(true, store: store, udid: Self.udid)
        await store.currentAction?.value

        XCTAssertEqual(cli.argv.first, "--json --lc-clean --cert-only --device \(Self.udid)",
                       "the certificate only: the IPAs still wait to be imported")
        XCTAssertEqual(cli.verbs, ["--lc-clean", "--lc-status"])
        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, false)
    }

    /// "Busy with LiveContainer on Example iPad", not on its UDID.
    func test_a_busy_device_is_named() throws {
        let store = LiveContainerStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        XCTAssertEqual(store.name(of: Self.udid), Self.udid, "never shown: its UDID is all there is")
        store.remember(try XCTUnwrap(deviceRecord()))
        XCTAssertEqual(store.name(of: Self.udid), "Example iPad")
    }

    // MARK: - New-user dead ends (2.3.1 B6)

    private func settings(_ part: String) throws -> SettingsRecord {
        let line = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c","signing_profile":"/p","signing_team_id":"T"\#(part)}"#
        guard case let .settings(record)? = line.buildEvents().first else { throw XCTSkip("fixture") }
        return record
    }

    /// Without an App Store Connect key `--lc-install` can't make
    /// LiveContainer's profiles, so Set Up says so before it's pressed. Not
    /// known (settings unread, a CLI too old to say, the account unknown)
    /// disables nothing, as everywhere (`AccountMode`).
    func test_set_up_needs_an_app_store_connect_key() throws {
        typealias Sheet = SetUpLiveContainerSheet
        let key = #","app_store_connect":{"key_id":"K","issuer_id":"I","key_file":"/k.p8","key_file_exists":true}"#
        let lost = #","app_store_connect":{"key_id":"K","issuer_id":"I","key_file":"/k.p8","key_file_exists":false}"#
        XCTAssertEqual(Sheet.needsKeyLine,
                       "Add an App Store Connect key in Settings › Account and signing first.")
        XCTAssertEqual(Sheet.needsKey(account: .paid, settings: try settings(#","app_store_connect":null"#)),
                       Sheet.needsKeyLine)
        XCTAssertEqual(Sheet.needsKey(account: .paid, settings: try settings(lost)), Sheet.needsKeyLine,
                       "a key whose .p8 is gone makes no profile either")
        XCTAssertNil(Sheet.needsKey(account: .paid, settings: try settings(key)))
        XCTAssertNil(Sheet.needsKey(account: .paid, settings: try settings("")), "a CLI too old to say")
        XCTAssertNil(Sheet.needsKey(account: .paid, settings: nil), "not read yet")
        let store = LCStatusRecord(
            udid: Self.udid, reachable: true, error: nil, instances: [], managedBy: .altstore, latest: nil,
            updateAvailable: false, sources: [:], certificatePushed: false, freeSetupSteps: [])
        XCTAssertNil(Sheet.needsKey(account: .paid, settings: try settings(#","app_store_connect":null"#),
                                    status: store),
                     "SideStore or AltStore manages it: Graft installs nothing there, key or not")
        XCTAssertEqual(Sheet.needsKey(account: .paid, settings: try settings(#","app_store_connect":null"#),
                                      status: try XCTUnwrap(status(""))), Sheet.needsKeyLine)
        XCTAssertNil(Sheet.needsKey(account: .free, settings: try settings(#","app_store_connect":null"#)),
                     "a free Apple ID installs nothing")
        XCTAssertEqual(Sheet.needsKey(account: nil, settings: try settings(#","app_store_connect":null"#)),
                       Sheet.needsKeyLine, "the paid side shows for an account not known yet")

        let status = try XCTUnwrap(status(""))
        XCTAssertFalse(Sheet.setUpEnabled(status: status, busy: false, instances: [1], resumes: false,
                                          keyMissing: true))
        XCTAssertTrue(Sheet.setUpEnabled(status: status, busy: false, instances: [1], resumes: true,
                                         keyMissing: true), "putting the certificate on needs no key")
        XCTAssertTrue(Sheet.setUpEnabled(status: status, busy: false, instances: [1], resumes: false,
                                         keyMissing: false))
    }

    /// Graft's LiveContainer is signed with a development profile, so on iOS 16
    /// and later it opens only with Developer Mode on. The sheet says so where
    /// Graft installs it: not on a free Apple ID (SideStore or iloader installs
    /// it), not where SideStore or AltStore manages it, and not before iOS 16.
    func test_developer_mode_is_shown_where_graft_installs_livecontainer() throws {
        typealias Sheet = SetUpLiveContainerSheet
        let graft = try XCTUnwrap(status(""))
        let store = LCStatusRecord(
            udid: Self.udid, reachable: true, error: nil, instances: [], managedBy: .altstore, latest: nil,
            updateAvailable: false, sources: [:], certificatePushed: false, freeSetupSteps: [])
        XCTAssertEqual(Sheet.developerMode(account: .paid, status: graft, iosVersion: "26.1", reading: false), .off)
        XCTAssertEqual(Sheet.developerMode(account: .paid, status: graft, iosVersion: "26.1", reading: true), .on)
        XCTAssertEqual(Sheet.developerMode(account: .paid, status: graft, iosVersion: "26.1", reading: nil), .unknown)
        XCTAssertEqual(Sheet.developerMode(account: nil, status: nil, iosVersion: "16.0", reading: nil), .unknown)
        XCTAssertNil(Sheet.developerMode(account: .free, status: graft, iosVersion: "26.1", reading: false))
        XCTAssertNil(Sheet.developerMode(account: .paid, status: store, iosVersion: "26.1", reading: false))
        XCTAssertNil(Sheet.developerMode(account: .paid, status: graft, iosVersion: "15.8", reading: nil))
        let note = Sheet.developerModeNote(name: "Example iPad")
        XCTAssertTrue(note.contains("Settings › Privacy & Security › Developer Mode"), note)
        XCTAssertTrue(note.contains("Example iPad"), note)
    }

    /// One LiveContainer unless more are there already: an update still
    /// updates each one Graft finds.
    func test_set_up_starts_with_one_livecontainer() throws {
        typealias Sheet = SetUpLiveContainerSheet
        XCTAssertEqual(Sheet.defaultInstances(status: nil), [1])
        XCTAssertEqual(Sheet.defaultInstances(status: try XCTUnwrap(status(""))), [1])
        let two = LCStatusRecord(udid: Self.udid, reachable: true, error: nil, instances: [
                LCInstanceRecord(bundleId: FakeLiveContainerCLI.primary, version: "3.8.14", role: "primary",
                                 wildcardSigned: false),
                LCInstanceRecord(bundleId: "com.kdt.LiveContainer2.ABCDE12345", version: "3.8.14", role: "2",
                                 wildcardSigned: false),
                LCInstanceRecord(bundleId: "com.kdt.livecontainer", version: "3.0", role: "legacy",
                                 wildcardSigned: false),
            ], managedBy: .graft, latest: nil, updateAvailable: false, sources: [:],
            certificatePushed: false, freeSetupSteps: [])
        XCTAssertEqual(Sheet.defaultInstances(status: two), [1, 2])
        XCTAssertEqual(Sheet.instanceLabel(1), "LiveContainer (the primary)")
        XCTAssertEqual(Sheet.instanceLabel(2), "LiveContainer2")
        XCTAssertEqual(Sheet.instanceLabel(3), "LiveContainer3")
    }

    /// A free Apple ID with LiveContainer already on the device is told so,
    /// and has one step left, importing the certificate; without it, every
    /// step.
    func test_a_free_sheet_with_livecontainer_there_has_only_the_certificate_step() throws {
        typealias Sheet = SetUpLiveContainerSheet
        let given = ["Install SideStore.", "Install LiveContainer.", "Import Certificate from SideStore."]
        let none = try XCTUnwrap(status(""))
        let there = LCStatusRecord(udid: Self.udid, reachable: true, error: nil, instances: [
                LCInstanceRecord(bundleId: "com.kdt.livecontainer.ABCDE12345", version: "3.8.14",
                                 role: "primary", wildcardSigned: false),
            ], managedBy: .unknown, latest: nil, updateAvailable: false, sources: [:],
            certificatePushed: false, freeSetupSteps: given)
        XCTAssertEqual(Sheet.freeSteps(given: given, status: none), given)
        XCTAssertEqual(Sheet.freeSteps(given: given, status: there), ["Import Certificate from SideStore."])
        XCTAssertEqual(Sheet.freeSteps(given: [], status: there), [Sheet.freeFallback.last!],
                       "a CLI too old to send its steps")
        XCTAssertEqual(Sheet.freeSteps(given: [], status: nil), Sheet.freeFallback)
        XCTAssertNil(Sheet.foundLine(status: none, name: "Example iPad"))
        XCTAssertEqual(Sheet.foundLine(status: there, name: "Example iPad"),
                       "Graft found LiveContainer 3.8.14 on Example iPad.")
    }

    // MARK: - The sheet, hosted

    /// The sheet for `device` (the iPad when nil), over `store`, or a new
    /// store when nil: as `ContentView` presents it, a new sheet each time
    /// it opens, over the one store.
    private func hostedSheet(
        account: AccountMode, cli: FakeLiveContainerCLI, onRunEnded: @escaping () -> Void = {},
        onOpenSettings: (() -> Void)? = nil, optionsOpen: Bool = true,
        store kept: LiveContainerStore? = nil, device shown: DeviceRecord? = nil,
        verb: DeviceLiveContainerSection.SetUpButton = .setUp
    ) async throws -> (Hosted, LiveContainerStore) {
        try AccessibilityTree.requireServed()
        let store = kept ?? LiveContainerStore(runner: cli.runner)
        let device = try XCTUnwrap(shown ?? deviceRecord())
        await store.load(udid: device.udid)
        let box = hosted(
            SetUpLiveContainerSheet(
                device: device, store: store, settings: SettingsStore(runner: cli.runner),
                deviceInfo: DeviceInfoStore(runner: cli.runner), account: account, verb: verb,
                onRunEnded: onRunEnded, onOpenSettings: onOpenSettings, optionsOpen: optionsOpen
            ),
            size: NSSize(width: 600, height: 900)
        )
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(box)
        return (box, store)
    }

    func test_the_paid_sheet_sets_up_and_its_tick_takes_the_certificate_off() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("cert.mark")
        let (box, store) = try await hostedSheet(account: .paid, cli: cli)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let buttons = nodes.filter { $0.role == kAXButtonRole }
        let setUp = try XCTUnwrap(buttons.first { $0.name == SetUpLiveContainerSheet.setUpLabel },
                                  "\(buttons.map(\.name))")
        XCTAssertNotEqual(setUp.enabled, false)
        XCTAssertNotNil(buttons.first { $0.name == SetUpLiveContainerSheet.installLabel }, "one step at a time")
        XCTAssertNotNil(buttons.first { $0.name == SetUpLiveContainerSheet.pushLabel })
        XCTAssertTrue(nodes.contains { node in
            node.role == "AXHeading"
                && ((node.value as? String) == "Set up LiveContainer on Example iPad"
                    || node.name == "Set up LiveContainer on Example iPad")
        }, "the title is a heading, for VoiceOver's rotor: \(nodes.map { ($0.role, $0.name) })")
        let tick = try XCTUnwrap(
            nodes.first { $0.role == kAXCheckBoxRole && $0.name == SetUpLiveContainerSheet.tickLabel },
            "\(nodes.map(\.name))"
        )
        XCTAssertNotEqual(tick.enabled, false, "a certificate is on the device to take off")

        try clickButton(named: SetUpLiveContainerSheet.tickLabel, in: box.window, role: kAXCheckBoxRole)
        let deadline = Date().addingTimeInterval(10)
        while store.status[Self.udid]?.certificatePushed != false, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertTrue(cli.argv.contains("--json --lc-clean --cert-only --device \(Self.udid)"), "\(cli.argv)")
        XCTAssertFalse(cli.argv.contains("--json --lc-clean --device \(Self.udid)"), "the IPAs stay")
        XCTAssertEqual(store.status[Self.udid]?.certificatePushed, false)
    }

    // MARK: - The choices kept per device

    /// What the sheet shows for its choices: the LiveContainer checkboxes
    /// that are on, the channel, and the "Certificate imported" tick.
    private func shownChoices(in box: Hosted) throws -> (instances: Set<Int>, channel: String?, ticked: Bool?) {
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let boxes = nodes.filter { $0.role == kAXCheckBoxRole }
        func on(_ name: String) -> Bool? { (boxes.first { $0.name == name }?.value as? NSNumber)?.boolValue }
        let instances = Set((1...3).filter { on(SetUpLiveContainerSheet.instanceLabel($0)) == true })
        let channel = nodes.first {
            $0.role == kAXPopUpButtonRole && $0.name == SetUpLiveContainerSheet.channelLabel
        }?.value as? String
        return (instances, channel, on(SetUpLiveContainerSheet.tickLabel))
    }

    /// The sheet goes, as Close or its Settings button takes it away: its
    /// view, and every state of its own, with it.
    private func close(_ box: Hosted) {
        box.window.contentView = nil
        box.window.orderOut(nil)
    }

    /// Two LiveContainers, the stable channel and "Certificate imported",
    /// each chosen in the sheet: closed and opened again for the iPad, it
    /// shows all three. Not written anywhere but the store.
    func test_the_choices_are_back_when_the_sheet_opens_again_for_the_device() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("cert.mark")
        let (first, store) = try await hostedSheet(account: .paid, cli: cli)
        let fresh = try shownChoices(in: first)
        XCTAssertEqual(fresh.instances, [1], "premise: the primary alone")
        XCTAssertEqual(fresh.channel, "nightly", "premise: nightly")
        XCTAssertEqual(fresh.ticked, false, "premise: not ticked")

        try clickButton(named: SetUpLiveContainerSheet.instanceLabel(2), in: first.window, role: kAXCheckBoxRole)
        chooseInPicker("stable", in: first, test: self, picker: {
            $0.name == SetUpLiveContainerSheet.channelLabel
        }) { store.setUpChoices[Self.udid]?.channel == "stable" }
        try clickButton(named: SetUpLiveContainerSheet.tickLabel, in: first.window, role: kAXCheckBoxRole)
        await eventually({ store.status[Self.udid]?.certificatePushed == false && !store.isBusy },
                         timeout: 10, "the tick's removal never ended")
        settle(first, seconds: 0.2)
        let chosen = try shownChoices(in: first)
        XCTAssertEqual(chosen.instances, [1, 2], "premise: two LiveContainers chosen")
        XCTAssertEqual(chosen.channel, "stable", "premise: stable chosen")
        XCTAssertEqual(chosen.ticked, true, "premise: ticked")
        close(first)

        let (again, _) = try await hostedSheet(account: .paid, cli: cli, store: store)
        let back = try shownChoices(in: again)
        XCTAssertEqual(back.instances, [1, 2], "the LiveContainers chosen are gone")
        XCTAssertEqual(back.channel, "stable", "the channel chosen is gone")
        XCTAssertEqual(back.ticked, true, "Certificate imported is gone")
    }

    /// The iPad's choices, kept: the sheet for another device starts from
    /// its own defaults, and the iPad's stay.
    func test_another_device_starts_fresh() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("cert.mark")
        let (first, store) = try await hostedSheet(account: .paid, cli: cli)
        try clickButton(named: SetUpLiveContainerSheet.instanceLabel(2), in: first.window, role: kAXCheckBoxRole)
        store.setUpChoices[Self.udid]?.channel = "stable"
        settle(first, seconds: 0.2)
        let chosen = try shownChoices(in: first)
        XCTAssertEqual(chosen.instances, [1, 2], "premise: two LiveContainers chosen")
        XCTAssertEqual(chosen.channel, "stable", "premise: stable chosen")
        close(first)

        let other = try XCTUnwrap(deviceRecord(udid: Self.otherUDID, name: "Example iPhone"))
        let (box, _) = try await hostedSheet(account: .paid, cli: cli, store: store, device: other)
        let shown = try shownChoices(in: box)
        XCTAssertEqual(shown.instances, [1], "another device has the iPad's LiveContainers")
        XCTAssertEqual(shown.channel, "nightly", "another device has the iPad's channel")
        XCTAssertEqual(shown.ticked, false, "another device has a tick")
        XCTAssertEqual(store.setUpChoices[Self.udid]?.instances, [1, 2], "the iPad's choices went")
    }

    /// An install or update that finishes on the iPad, Install or update
    /// only here, forgets its choices: opened again, the sheet starts
    /// fresh.
    func test_after_a_finished_install_the_device_starts_fresh() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("cert.mark")
        let (first, store) = try await hostedSheet(account: .paid, cli: cli)
        try clickButton(named: SetUpLiveContainerSheet.instanceLabel(2), in: first.window, role: kAXCheckBoxRole)
        store.setUpChoices[Self.udid]?.channel = "stable"
        store.setUpChoices[Self.udid]?.ticked = true
        settle(first, seconds: 0.2)
        let chosen = try shownChoices(in: first)
        XCTAssertEqual(chosen.instances, [1, 2], "premise: two LiveContainers chosen")
        XCTAssertEqual(chosen.channel, "stable", "premise: stable chosen")

        try clickButton(named: SetUpLiveContainerSheet.installLabel, in: first.window)
        let install = try XCTUnwrap(store.currentAction, "premise: the click started the install")
        await install.value
        XCTAssertNil(store.run(for: Self.udid)?.error, "premise: the install worked")
        XCTAssertTrue(cli.argv.contains("--json --lc-install --device \(Self.udid) --instances 1,2 --channel stable"),
                      "premise: it installed the choices: \(cli.argv)")
        close(first)

        let (again, _) = try await hostedSheet(account: .paid, cli: cli, store: store)
        let shown = try shownChoices(in: again)
        XCTAssertEqual(shown.instances, [1], "the LiveContainers chosen before the install are back")
        XCTAssertEqual(shown.channel, "nightly", "the channel chosen before the install is back")
        XCTAssertEqual(shown.ticked, false, "Certificate imported is kept over a new install")
    }

    /// The store's half: Set Up forgets a device's choices once it has done
    /// every step, and only that device's; one whose push failed keeps
    /// them, so Set up again, with the same choices, puts the certificate
    /// on only. Install or update only forgets them when it works, and
    /// keeps them when it fails.
    func test_a_finished_set_up_or_install_forgets_the_devices_choices_and_a_failure_keeps_them() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let store = LiveContainerStore(runner: cli.runner)
        let kept = LiveContainerStore.SetUpChoices(instances: [1, 2], channel: "stable", ticked: true)
        store.setUpChoices = [Self.udid: kept, Self.otherUDID: kept]

        try cli.set("fail-push")
        await store.runSetUp(udid: Self.udid, instances: [1, 2], channel: "stable")
        XCTAssertEqual(store.setUpChoices[Self.udid], kept, "a Set Up whose push failed forgot the choices")
        XCTAssertTrue(store.resumesAtCertificate(udid: Self.udid, instances: [1, 2], channel: "stable"),
                      "premise: the same choices resume")
        try cli.set("fail-push", false)
        await store.runSetUp(udid: Self.udid, instances: [1, 2], channel: "stable")
        XCTAssertTrue(store.setUp?.finished == true && store.setUp?.left == [], "premise: Set Up did every step")
        XCTAssertNil(store.setUpChoices[Self.udid], "a finished Set Up kept the choices")
        XCTAssertEqual(store.setUpChoices[Self.otherUDID], kept, "another device's choices went too")

        store.setUpChoices[Self.udid] = kept
        try cli.set("fail-install")
        store.startInstall(udid: Self.udid, instances: [1, 2], channel: "stable")
        await store.currentAction?.value
        XCTAssertNotNil(store.run(for: Self.udid)?.error, "premise: the install failed")
        XCTAssertEqual(store.setUpChoices[Self.udid], kept, "a failed install forgot the choices")
        try cli.set("fail-install", false)
        store.startInstall(udid: Self.udid, instances: [1, 2], channel: "stable")
        await store.currentAction?.value
        XCTAssertNil(store.run(for: Self.udid)?.error, "premise: the install worked")
        XCTAssertNil(store.setUpChoices[Self.udid], "a finished install kept the choices")
    }

    // MARK: - Spec §7.9: Set up first, the choices under Options

    func test_the_sheets_words() {
        typealias Sheet = SetUpLiveContainerSheet
        XCTAssertEqual(Sheet.title(name: "iPad mini"), "Set up LiveContainer on iPad mini")
        XCTAssertEqual(Sheet.setUpLabel, "Set up")
        XCTAssertEqual(Sheet.paidIntro(name: "iPad mini"),
                       "Installs LiveContainer from GitHub, signed with your certificate so its apps stay "
                       + "signed in, then copies the certificate to iPad mini.")
        XCTAssertEqual(Sheet.tickLabel, "Certificate imported")
        XCTAssertEqual([Sheet.installLabel, Sheet.pushLabel, Sheet.optionsLabel],
                       ["Install or update only", "Copy certificate only", "Options"])
        XCTAssertEqual(Sheet.developerModeNote(name: "iPad mini"),
                       "LiveContainer from Graft needs Developer Mode on iOS 16 and later. On iPad mini: "
                       + "Settings › Privacy & Security › Developer Mode, then confirm after it restarts. "
                       + "The switch appears once LiveContainer is installed.")
        XCTAssertEqual(Sheet.busyLine(name: "iPad mini"),
                       "LiveContainer task running on iPad mini. This device's actions wait until it finishes.")
        XCTAssertEqual(Sheet.closeWaits,
                       "Wait for setup to finish, or click Stop. Closing the sheet leaves setup running with no window.")
        XCTAssertEqual(Sheet.channelHelp, "The LiveContainer developers recommend nightly.")
        XCTAssertEqual(Sheet.individualStepsLabel, "Individual steps:")
        XCTAssertEqual(Sheet.freeFallback.last,
                       "In LiveContainer, open Settings and tap Import Certificate from SideStore, so it can "
                       + "sign the apps you import. iloader doesn't do this. On iOS 26 and later, apps "
                       + "won't open until the certificate is imported.")
    }

    /// Set up is the first button, and the LiveContainers, the channel and
    /// the two one-step buttons are inside Options: closed, none of them is
    /// there; open, all are.
    func test_set_up_is_first_and_the_choices_are_inside_options() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("cert.mark")
        let (closed, _) = try await hostedSheet(account: .paid, cli: cli, optionsOpen: false)
        let shut = try AccessibilityTree.nodes(in: closed.window)
        let shutButtons = shut.filter { $0.role == kAXButtonRole }.map(\.name)
        XCTAssertEqual(shutButtons.first { $0 != "" && $0 != "Options" }, SetUpLiveContainerSheet.setUpLabel,
                       "Set up is the first button: \(shutButtons)")
        for hidden in [SetUpLiveContainerSheet.installLabel, SetUpLiveContainerSheet.pushLabel] {
            XCTAssertFalse(shutButtons.contains(hidden), "\(hidden) is inside Options: \(shutButtons)")
        }
        XCTAssertFalse(shut.contains { $0.role == kAXCheckBoxRole && $0.name == SetUpLiveContainerSheet.instanceLabel(2) },
                       "the LiveContainers are inside Options")
        XCTAssertFalse(shut.contains { $0.role == kAXPopUpButtonRole && $0.name == SetUpLiveContainerSheet.channelLabel },
                       "the channel is inside Options")

        let (open, _) = try await hostedSheet(account: .paid, cli: cli, optionsOpen: true)
        let nodes = try AccessibilityTree.nodes(in: open.window)
        let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
        let order = buttons.firstIndex(of: SetUpLiveContainerSheet.setUpLabel) ?? Int.max
        for inside in [SetUpLiveContainerSheet.installLabel, SetUpLiveContainerSheet.pushLabel] {
            let at = try XCTUnwrap(buttons.firstIndex(of: inside), "\(inside): \(buttons)")
            XCTAssertLessThan(order, at, "Set up comes before \(inside): \(buttons)")
        }
        XCTAssertTrue(nodes.contains { $0.role == kAXCheckBoxRole && $0.name == SetUpLiveContainerSheet.instanceLabel(2) })
        XCTAssertTrue(nodes.contains { $0.role == kAXPopUpButtonRole && $0.name == SetUpLiveContainerSheet.channelLabel })
    }

    // MARK: - Set up is the filled default

    /// Press Return in `window`, as a person does: offered to the window's
    /// key equivalents first, then, if nothing took it, sent as a key-down
    /// and a key-up.
    private func pressReturn(in window: NSWindow) throws {
        func key(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
            ))
        }
        let down = try key(.keyDown)
        if window.performKeyEquivalent(with: down) { return }
        window.sendEvent(down)
        window.sendEvent(try key(.keyUp))
    }

    /// The share of `node`'s own pixels in a saturated, bright color: the
    /// app's fill, where a button is filled with it.
    private func tintShare(of node: AccessibilityTree.Node, in box: Hosted) throws -> Double {
        let found = AccessibilityTree.frame(of: node)
        let frame = try XCTUnwrap(found, "\(node.name) has no frame")
        let content = try XCTUnwrap(box.window.contentView)
        let picture = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: picture)
        let onScreen = box.window.convertToScreen(content.convert(content.bounds, to: nil))
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let left = frame.minX - onScreen.minX
        let top = frame.minY - (primaryHeight - onScreen.maxY)
        let scale = CGFloat(picture.pixelsWide) / content.bounds.width
        let x0 = max(0, Int(left * scale)), x1 = min(picture.pixelsWide, Int((left + frame.width) * scale))
        let y0 = max(0, Int(top * scale)), y1 = min(picture.pixelsHigh, Int((top + frame.height) * scale))
        guard x0 < x1, y0 < y1 else {
            XCTFail("\(node.name) is outside the window: \(frame)")
            return 0
        }
        let xs = x0..<x1
        let ys = y0..<y1
        var tinted = 0
        for x in xs {
            for y in ys {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.saturationComponent > 0.45, color.brightnessComponent > 0.3 { tinted += 1 }
            }
        }
        return Double(tinted) / Double(max(1, xs.count * ys.count))
    }

    /// Return presses Set up while it's enabled: the run starts
    /// (`--lc-install`), as a click on it does.
    func test_return_runs_set_up_while_it_is_enabled() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let (box, store) = try await hostedSheet(account: .paid, cli: cli, optionsOpen: false)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let setUp = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == SetUpLiveContainerSheet.setUpLabel },
                                  "\(nodes.map(\.name))")
        XCTAssertNotEqual(setUp.enabled, false, "premise: Set up is enabled")
        XCTAssertFalse(cli.verbs.contains("--lc-install"), "premise: nothing has run")

        try pressReturn(in: box.window)

        await eventually({ cli.verbs.contains("--lc-install") }, timeout: 10, "Return didn't press Set up")
        await eventually({ !store.isBusy }, timeout: 15, "Set up never ended")
    }

    /// Return does nothing while Set up is disabled: here SideStore or
    /// AltStore is on the device, so Graft installs nothing there.
    func test_return_does_nothing_while_set_up_is_disabled() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("altstore")
        let (box, store) = try await hostedSheet(account: .paid, cli: cli, optionsOpen: false)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let setUp = try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == SetUpLiveContainerSheet.setUpLabel },
                                  "\(nodes.map(\.name))")
        XCTAssertEqual(setUp.enabled, false, "premise: Set up is disabled")

        try pressReturn(in: box.window)
        settle(box, seconds: 0.5)
        try await Task.sleep(nanoseconds: 500_000_000)

        let ran = cli.verbs.filter { $0 == "--lc-install" || $0 == "--lc-push-cert" }
        XCTAssertEqual(ran, [], "Return ran Set up while it was disabled")
        XCTAssertFalse(store.isBusy, "nothing is running")
    }

    /// Set up is filled with the app's fill (`FilledButtonStyle`), and keeps
    /// its place: the sheet's first button, with Close the footer's last.
    /// The pixels skip when a prominent button draws gray (the test host
    /// isn't the active app), and are read with the sheet's window key
    /// again once the probe has taken key from it (`makeKeyForDrawing`).
    func test_set_up_is_filled_and_keeps_its_place() async throws {
        XCTAssertTrue(type(of: SetUpLiveContainerSheet.setUpStyle) == FilledButtonStyle.self, "prominent")
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let (box, _) = try await hostedSheet(account: .paid, cli: cli, optionsOpen: false)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        // The sheet's buttons, without the test window's own title bar's.
        let titleBar: Set<String> = [kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole,
                                     kAXFullScreenButtonSubrole]
        let buttons = nodes.filter { $0.role == kAXButtonRole && !titleBar.contains($0.subrole ?? "") }
        let names = buttons.map(\.name)
        XCTAssertEqual(names.first { $0 != "" && $0 != SetUpLiveContainerSheet.optionsLabel },
                       SetUpLiveContainerSheet.setUpLabel, "Set up is the first button: \(names)")
        XCTAssertEqual(names.last, SetUpLiveContainerSheet.closeLabel, "Close ends the footer: \(names)")
        let setUp = try XCTUnwrap(buttons.first { $0.name == SetUpLiveContainerSheet.setUpLabel })
        let close = try XCTUnwrap(buttons.first { $0.name == SetUpLiveContainerSheet.closeLabel })

        let probe = hosted(Button("Set up") {}.buttonStyle(.borderedProminent).padding(8), width: 160)
        settle(probe, seconds: 0.2)
        let probeNodes = try AccessibilityTree.nodes(in: probe.window)
        let probeButton = try XCTUnwrap(probeNodes.first { $0.role == kAXButtonRole && $0.name == "Set up" })
        let tint = try tintShare(of: probeButton, in: probe)
        guard tint > 0.3 else {
            throw XCTSkip("this run draws a prominent button without the tint (\(tint)): "
                          + "the test host isn't the active app, so a fill can't be seen")
        }
        takeDown(probe)
        try makeKeyForDrawing(box, "the sheet")
        let filled = try tintShare(of: setUp, in: box)
        let plain = try tintShare(of: close, in: box)
        XCTAssertGreaterThan(filled, 0.3, "Set up is filled with the tint: \(filled)")
        XCTAssertLessThan(plain, 0.05, "Close isn't: \(plain)")
    }

    /// The checkbox keeps its note, and the tooltip that repeated the note
    /// is gone: with a certificate on the device it has none.
    /// The sheet says the verb of the button that opened it, in its title
    /// and on its run's button: Install LiveContainer… opens "Install
    /// LiveContainer on Example iPad" with Install, Update LiveContainer…
    /// "Update LiveContainer on …" with Update, and Set up LiveContainer…
    /// "Set up LiveContainer on …" with Set up. No other verb is on a
    /// button there.
    func test_the_sheet_says_the_verb_of_the_button_that_opened_it() async throws {
        let verbs: [(DeviceLiveContainerSection.SetUpButton, String)] = [
            (.install, "Install"), (.update, "Update"), (.setUp, "Set up"),
        ]
        for (verb, word) in verbs {
            let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
            let (box, _) = try await hostedSheet(account: .paid, cli: cli, optionsOpen: false, verb: verb)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let title = "\(word) LiveContainer on Example iPad"
            XCTAssertTrue(nodes.contains { $0.role == "AXHeading" && (($0.value as? String) == title || $0.name == title) },
                          "the title, \(title): \(nodes.compactMap { $0.value as? String })")
            let names = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
            XCTAssertTrue(names.contains(word), "\(word) runs it: \(names)")
            for other in verbs.map(\.1) where other != word {
                XCTAssertFalse(names.contains(other), "no \(other) beside \(word): \(names)")
            }
            takeDown(box)
        }
        XCTAssertEqual(SetUpLiveContainerSheet.runLabel(.setUp), SetUpLiveContainerSheet.setUpLabel)
    }

    /// Opened by Install, Update or Set up, the sheet names no button it
    /// doesn't show: no line or tooltip says another verb's word, the
    /// certificate's tooltip names the run's own button, and the lines that
    /// describe the run name none.
    func test_the_sheet_names_no_button_it_doesnt_show() async throws {
        typealias Sheet = SetUpLiveContainerSheet
        let verbs: [DeviceLiveContainerSection.SetUpButton] = [.install, .update, .setUp]
        for verb in verbs {
            let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
            let (box, _) = try await hostedSheet(account: .paid, cli: cli, optionsOpen: false, verb: verb)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            let said = nodes.compactMap { $0.value as? String } + nodes.compactMap(\.help)
                + nodes.filter { $0.role == kAXButtonRole }.map(\.name)
            let tick = nodes.first { $0.role == kAXCheckBoxRole && $0.name == Sheet.tickLabel }?.help
            let run = nodes.first { $0.role == kAXButtonRole && $0.name == verb.verb }?.help
            for other in verbs where other != verb {
                let named = said.filter { $0.range(of: "\\b\(other.verb)\\b", options: .regularExpression) != nil }
                XCTAssertEqual(named, [], "opened by \(verb.verb), the sheet names \(other.verb)")
            }
            XCTAssertEqual(tick, Sheet.tickWaits(name: "Example iPad", verb: verb), "the tick's tooltip names \(verb.verb)")
            XCTAssertEqual(run, Sheet.runHelp(name: "Example iPad", verb: verb), "\(verb.verb)'s tooltip")
            takeDown(box)
        }
        var setUp = LiveContainerStore.SetUp(udid: Self.udid, instances: [1], channel: nil)
        setUp.states = [.check: .done, .install: .done, .pushCert: .failed("x")]
        setUp.finished = true
        let left = Sheet.leftLine(setUp, name: "Example iPad") ?? ""
        setUp.states = [.check: .done, .install: .done, .pushCert: .done]
        let done = Sheet.announcement(setUp, name: "Example iPad") ?? ""
        for verb in verbs {
            XCTAssertNil(left.range(of: "\\b\(verb.verb)\\b", options: .regularExpression), left)
            XCTAssertNil(done.range(of: "\\b\(verb.verb)\\b", options: .regularExpression), done)
        }
        XCTAssertEqual(Sheet.runHelp(name: "Example iPad", verb: .update),
                       "Check Example iPad, update LiveContainer and copy the certificate, in that order")
        XCTAssertEqual(Sheet.runHelp(name: "Example iPad", verb: .install),
                       "Check Example iPad, install LiveContainer and copy the certificate, in that order")
    }

    /// The device card's Install LiveContainer… and Update LiveContainer…
    /// each hand the sheet their verb, and the sheet they open says it: in
    /// its title and on its run button. As Set up does.
    func test_the_cards_install_and_update_open_the_sheet_with_their_verb() async throws {
        try AccessibilityTree.requireServed()
        final class Opened { var verbs: [DeviceLiveContainerSection.SetUpButton] = [] }
        let states: [(String?, DeviceLiveContainerSection.SetUpButton)] = [
            ("no-primary", .install), ("behind", .update), (nil, .setUp),
        ]
        for (marker, expected) in states {
            let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
            if let marker { try cli.set(marker) }
            let store = LiveContainerStore(runner: cli.runner)
            await store.load(udid: Self.udid)
            let device = try XCTUnwrap(deviceRecord())
            let opened = Opened()
            let card = hosted(
                DeviceLiveContainerSection(device: device, store: store, account: .paid,
                                           confirmingRemove: .constant(false), onSetUp: { opened.verbs.append($0) }),
                width: 700
            )
            try await Task.sleep(nanoseconds: 300_000_000)
            settle(card)
            try clickButton(named: expected.label, in: card.window)
            XCTAssertEqual(opened.verbs, [expected], "\(expected.label) hands the sheet its verb")
            takeDown(card)
            let verb = try XCTUnwrap(opened.verbs.first, "nothing opened the sheet")
            let (sheet, _) = try await hostedSheet(account: .paid, cli: cli, optionsOpen: false, store: store,
                                                    verb: verb)
            let nodes = try AccessibilityTree.nodes(in: sheet.window)
            let title = "\(expected.verb) LiveContainer on Example iPad"
            let titled = nodes.contains { $0.role == "AXHeading" && (($0.value as? String) == title || $0.name == title) }
            let buttons = nodes.filter { $0.role == kAXButtonRole }.map(\.name)
            XCTAssertTrue(titled, "the sheet's title is \(title)")
            XCTAssertTrue(buttons.contains(expected.verb), "its run button is \(expected.verb): \(buttons)")
            takeDown(sheet)
        }
    }

    /// The card draws what `instanceLines` decides: three copies on one
    /// version show one status line and the dim line naming them; copies on
    /// different versions show a line each.
    func test_the_card_folds_copies_on_one_version_into_one_line() async throws {
        try AccessibilityTree.requireServed()
        for (marker, expected, absent) in [
            ("three-same",
             ["LiveContainer 3.7.2 · 3.8.14 available",
              "3 copies on this device: LiveContainer, LiveContainer2, LiveContainer3"],
             ["LiveContainer2 3.7.2 · 3.8.14 available", "LiveContainer3 3.7.2 · 3.8.14 available"]),
            ("three-mixed",
             ["LiveContainer 3.7.2 · 3.8.14 available", "LiveContainer2 3.8.14 · up to date",
              "LiveContainer3 3.7.2 · 3.8.14 available"],
             ["3 copies on this device: LiveContainer, LiveContainer2, LiveContainer3"]),
        ] {
            let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
            try cli.set(marker)
            let store = LiveContainerStore(runner: cli.runner)
            await store.load(udid: Self.udid)
            let device = try XCTUnwrap(deviceRecord())
            let card = hosted(
                DeviceLiveContainerSection(device: device, store: store, account: .paid,
                                           confirmingRemove: .constant(false)),
                width: 700
            )
            try await Task.sleep(nanoseconds: 300_000_000)
            settle(card)
            let texts = try AccessibilityTree.texts(in: card.window)
            for line in expected { XCTAssertTrue(texts.contains(line), "\(marker): \(line) in \(texts)") }
            for line in absent { XCTAssertFalse(texts.contains(line), "\(marker): \(line) in \(texts)") }
            takeDown(card)
        }
    }

    func test_the_checkbox_has_its_note_and_no_repeating_tooltip() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("cert.mark")
        let (box, _) = try await hostedSheet(account: .paid, cli: cli, optionsOpen: false)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let tick = try XCTUnwrap(nodes.first { $0.role == kAXCheckBoxRole && $0.name == SetUpLiveContainerSheet.tickLabel })
        XCTAssertTrue((tick.help ?? "").isEmpty, "the note beside it says it: \(tick.help ?? "")")
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(SetUpLiveContainerSheet.tickNote(name: "Example iPad")), "\(texts)")
        XCTAssertTrue(texts.contains(SetUpLiveContainerSheet.paidIntro(name: "Example iPad")), "\(texts)")
        XCTAssertTrue(texts.contains(SetUpLiveContainerSheet.deviceSteps(account: .paid, kind: "iPad")[0].text), "\(texts)")
    }

    func test_the_free_sheet_has_no_set_up_and_no_certificate_of_grafts() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid, freeSteps: [
            "Install SideStore (https://example.invalid/sidestore) with your free Apple ID.",
            "Install LiveContainer with it.",
            "In LiveContainer, import the certificate from SideStore.",
        ])
        try cli.set("no-primary")
        let (box, _) = try await hostedSheet(account: .free, cli: cli)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let names = nodes.map(\.name)

        for label in [SetUpLiveContainerSheet.setUpLabel, SetUpLiveContainerSheet.installLabel,
                      SetUpLiveContainerSheet.pushLabel] {
            XCTAssertFalse(nodes.contains { $0.role == kAXButtonRole && $0.name == label }, "\(label): \(names)")
        }
        XCTAssertFalse(nodes.contains { $0.role == kAXCheckBoxRole && $0.name == SetUpLiveContainerSheet.tickLabel })
        XCTAssertTrue(nodes.contains { $0.role == "AXLink" && $0.name == "Open example.invalid" },
                      "the CLI's steps, with their links: \(names)")
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(texts.contains { $0.contains("needs a paid Apple Developer account") },
                       "the steps say what to do; no refusal: \(texts)")
        XCTAssertTrue(texts.contains("Then, in LiveContainer on Example iPad:"), "\(texts)")
        XCTAssertTrue(texts.contains("Long-press each app › Convert to Shared App."), "\(texts)")
    }

    /// No App Store Connect key: Set Up and Install / Update wait, with the
    /// line saying what to do and, beside it, the button named for the
    /// Settings row it opens.
    func test_a_paid_sheet_without_a_key_says_where_to_set_one_up() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("no-key")
        final class Opened { var count = 0 }
        let opened = Opened()
        let (box, _) = try await hostedSheet(account: .paid, cli: cli, onOpenSettings: { opened.count += 1 })
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let buttons = nodes.filter { $0.role == kAXButtonRole }
        XCTAssertEqual(buttons.first { $0.name == SetUpLiveContainerSheet.setUpLabel }?.enabled, false,
                       "\(buttons.map(\.name))")
        XCTAssertEqual(buttons.first { $0.name == SetUpLiveContainerSheet.installLabel }?.enabled, false)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(SetUpLiveContainerSheet.needsKeyLine), "\(texts)")
        XCTAssertTrue(cli.argv.contains("--json --settings"), "the sheet read the settings: \(cli.argv)")

        try clickButton(named: "Open App Store Connect key settings", in: box.window)
        XCTAssertEqual(opened.count, 1)
        XCTAssertFalse(cli.verbs.contains("--lc-install"))
    }

    /// Developer Mode off on the device: said, with what to do, and read
    /// again on Check again.
    func test_the_paid_sheet_says_developer_mode_is_off() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("devmode-off")
        let (box, _) = try await hostedSheet(account: .paid, cli: cli)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(SetUpLiveContainerSheet.developerModeLine(isOn: false)), "\(texts)")
        XCTAssertTrue(texts.contains(SetUpLiveContainerSheet.developerModeNote(name: "Example iPad")), "\(texts)")
        XCTAssertTrue(cli.argv.contains("--json --device-info --device \(Self.udid)"), "\(cli.argv)")

        try cli.set("devmode-off", false)
        try cli.set("devmode-on")
        try clickButton(named: SetUpLiveContainerSheet.checkAgainLabel, in: box.window)
        let deadline = Date().addingTimeInterval(10)
        var after: [String] = []
        repeat {
            try await Task.sleep(nanoseconds: 100_000_000)
            settle(box)
            after = try AccessibilityTree.texts(in: box.window)
        } while !after.contains(SetUpLiveContainerSheet.developerModeLine(isOn: true)) && Date() < deadline
        XCTAssertTrue(after.contains(SetUpLiveContainerSheet.developerModeLine(isOn: true)), "\(after)")
        XCTAssertEqual(SetUpLiveContainerSheet.developerModeLine(isOn: true), "Developer Mode: On")
        XCTAssertFalse(after.contains(SetUpLiveContainerSheet.developerModeNote(name: "Example iPad")), "\(after)")
    }

    /// The three LiveContainer checkboxes and the channel picker say what
    /// they are to VoiceOver, and only the primary starts checked.
    func test_the_install_choices_are_labeled_and_start_with_one() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("no-primary")
        let (box, _) = try await hostedSheet(account: .paid, cli: cli)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let boxes = nodes.filter { $0.role == kAXCheckBoxRole }
        for n in 1...3 {
            let node = try XCTUnwrap(boxes.first { $0.name == SetUpLiveContainerSheet.instanceLabel(n) },
                                     "\(boxes.map(\.name))")
            XCTAssertEqual((node.value as? NSNumber)?.boolValue, n == 1, "LiveContainer \(n)")
        }
        XCTAssertTrue(nodes.contains { $0.role == kAXPopUpButtonRole && $0.name == SetUpLiveContainerSheet.channelLabel },
                      "\(nodes.filter { $0.role == kAXPopUpButtonRole }.map(\.name))")
    }

    /// A free Apple ID with LiveContainer already on the device: no refusal
    /// first, Graft says what it found, and the one step left.
    func test_the_free_sheet_with_livecontainer_there_says_so() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid, freeSteps: [
            "Install SideStore (https://example.invalid/sidestore) with your free Apple ID.",
            "Install LiveContainer with it.",
            "In LiveContainer, import the certificate from SideStore.",
        ])
        let (box, _) = try await hostedSheet(account: .free, cli: cli)
        let texts = try AccessibilityTree.texts(in: box.window)
        let found = "Graft found LiveContainer 3.8.14 on Example iPad."
        XCTAssertTrue(texts.contains(found), "\(texts)")
        XCTAssertFalse(texts.contains { $0.contains("Install SideStore") }, "\(texts)")
        XCTAssertTrue(texts.contains { $0.contains("import the certificate from SideStore") }, "\(texts)")
        XCTAssertFalse(texts.contains { $0.contains("needs a paid Apple Developer account") },
                       "no refusal: \(texts)")
    }

    /// A paid account's SideStore phone: no Set Up, no Put certificate, no
    /// tick, as on the device's page; the certificate comes from SideStore.
    func test_a_paid_sidestore_phone_is_offered_no_set_up() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("altstore")
        let (box, _) = try await hostedSheet(account: .paid, cli: cli)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        let buttons = nodes.filter { $0.role == kAXButtonRole }
        XCTAssertEqual(buttons.first { $0.name == SetUpLiveContainerSheet.setUpLabel }?.enabled, false,
                       "\(buttons.map(\.name))")
        XCTAssertEqual(buttons.first { $0.name == SetUpLiveContainerSheet.installLabel }?.enabled, false)
        XCTAssertNil(buttons.first { $0.name == SetUpLiveContainerSheet.pushLabel })
        XCTAssertFalse(nodes.contains { $0.role == kAXCheckBoxRole && $0.name == SetUpLiveContainerSheet.tickLabel })
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(SetUpLiveContainerSheet.altStoreNote(name: "Example iPad")), "\(texts)")
        XCTAssertTrue(texts.contains(SetUpLiveContainerSheet.storeCertificateStep), "\(texts)")
    }

    /// The same phone with no App Store Connect key: Set Up is off for
    /// SideStore's sake, so the key isn't what to fix, and isn't said.
    func test_a_paid_sidestore_phone_says_nothing_of_the_key() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("altstore")
        try cli.set("no-key")
        let (box, _) = try await hostedSheet(account: .paid, cli: cli, onOpenSettings: {})
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains(SetUpLiveContainerSheet.altStoreNote(name: "Example iPad")), "\(texts)")
        XCTAssertTrue(cli.argv.contains("--json --settings"), "premise: the settings were read: \(cli.argv)")
        XCTAssertFalse(texts.contains(SetUpLiveContainerSheet.needsKeyLine), "\(texts)")
        let nodes = try AccessibilityTree.nodes(in: box.window)
        XCTAssertFalse(nodes.contains {
            $0.role == kAXButtonRole && $0.name == "Open App Store Connect key settings"
        })
    }

    /// While a run goes, Close waits (Stop is beside it), so nothing carries
    /// on out of sight; and the devices are read again when the run ends,
    /// not when the sheet closes.
    func test_close_waits_for_the_run_and_its_end_reads_the_devices_again() async throws {
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("hang-install")
        final class Ended { var count = 0 }
        let ended = Ended()
        let (box, store) = try await hostedSheet(account: .paid, cli: cli, onRunEnded: { ended.count += 1 })
        let beforeRun = try AccessibilityTree.nodes(in: box.window)
        XCTAssertNotEqual(beforeRun.first { $0.role == kAXButtonRole && $0.name == SetUpLiveContainerSheet.closeLabel }?
            .enabled, false, "premise: nothing runs, Close closes")

        try clickButton(named: SetUpLiveContainerSheet.setUpLabel, in: box.window)
        var deadline = Date().addingTimeInterval(10)
        while store.run(for: Self.udid)?.progress.isEmpty ?? true, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        settle(box)
        let running = try AccessibilityTree.nodes(in: box.window)
        XCTAssertEqual(running.first { $0.role == kAXButtonRole && $0.name == SetUpLiveContainerSheet.closeLabel }?
            .enabled, false, "the install is running")
        XCTAssertEqual(ended.count, 0)

        try clickButton(named: "Stop", in: box.window)
        deadline = Date().addingTimeInterval(10)
        while store.isBusy, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        settle(box)
        let afterStop = try AccessibilityTree.nodes(in: box.window)
        XCTAssertNotEqual(afterStop.first { $0.role == kAXButtonRole && $0.name == SetUpLiveContainerSheet.closeLabel }?
            .enabled, false)
        XCTAssertEqual(ended.count, 1, "the run ended: read the devices once")
    }

    // MARK: - The device page's reminder

    func test_the_reminder_shows_while_a_certificate_of_grafts_is_on_the_device() throws {
        let on = try XCTUnwrap(status(#","certificate_pushed":true"#))
        let off = try XCTUnwrap(status(""))
        XCTAssertEqual(DeviceLiveContainerSection.blocks(for: on, account: .paid).first, .certificateReminder)
        XCTAssertEqual(DeviceLiveContainerSection.blocks(for: on, account: .free).first, .certificateReminder,
                       "a push from a paid account before: Remove certificate works on either")
        XCTAssertFalse(DeviceLiveContainerSection.blocks(for: off, account: .paid).contains(.certificateReminder))
        XCTAssertEqual(DeviceLiveContainerSection.reminder(name: "Example iPad"),
                       "Certificate still on Example iPad. Apps in LiveContainer can read it.")
        XCTAssertEqual(DeviceLiveContainerSection.removeCertificateLabel, "Remove certificate")
    }

    /// A free Apple ID's sheet installs nothing and puts no certificate on.
    func test_set_up_livecontainers_tooltip_suits_the_account() {
        let free = DeviceLiveContainerSection.setUpHelp(account: .free, name: "Example iPad")
        XCTAssertFalse(free.contains("Install LiveContainer"), free)
        XCTAssertFalse(free.contains("certificate"), free)
        XCTAssertTrue(free.contains("SideStore or iloader"), free)
        let paid = DeviceLiveContainerSection.setUpHelp(account: .paid, name: "Example iPad")
        XCTAssertTrue(paid.hasPrefix("Install LiveContainer on Example iPad"), paid)
        // Tone §2 #150: no "in one sheet", and the certificate is copied.
        XCTAssertFalse(free.contains("in one sheet") || paid.contains("in one sheet"), "\(free) / \(paid)")
        XCTAssertTrue(paid.contains("copy its certificate"), paid)
    }

    func test_the_device_page_reminds_and_its_buttons_open_set_up_and_remove_the_certificate() async throws {
        try AccessibilityTree.requireServed()
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        try cli.set("cert.mark")
        let store = LiveContainerStore(runner: cli.runner)
        await store.load(udid: Self.udid)
        final class Opened { var verbs: [DeviceLiveContainerSection.SetUpButton] = [] }
        let opened = Opened()
        let device = try XCTUnwrap(deviceRecord())
        let box = hosted(
            DeviceLiveContainerSection(device: device, store: store, account: .paid,
                                       confirmingRemove: .constant(false), onSetUp: { opened.verbs.append($0) }),
            width: 700
        )
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(box)
        let before = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(before.contains("Certificate still on Example iPad. Apps in LiveContainer can read it."),
                      "\(before)")

        try clickButton(named: DeviceLiveContainerSection.setUpLabel, in: box.window)
        XCTAssertEqual(opened.verbs, [.setUp], "Set up LiveContainer… opens the sheet, with its verb")

        try clickButton(named: DeviceLiveContainerSection.removeCertificateLabel, in: box.window)
        let deadline = Date().addingTimeInterval(10)
        while store.status[Self.udid]?.certificatePushed != false, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(cli.argv.contains("--json --lc-clean --cert-only --device \(Self.udid)"), "\(cli.argv)")
        XCTAssertFalse(cli.argv.contains("--json --lc-clean --device \(Self.udid)"), "the certificate only")
        settle(box)
        let after = try AccessibilityTree.texts(in: box.window)
        XCTAssertFalse(after.contains("Certificate still on Example iPad. Apps in LiveContainer can read it."),
                       "\(after)")
    }

    // MARK: - ⋯ › Remove certificate and IPAs… asks first

    final class Asking: ObservableObject {
        @Published var on = false
    }

    /// The section as the device page has it, with Remove certificate and
    /// IPAs…'s question bound to a value the test can read and raise.
    private struct RemoveHarness: View {
        let device: DeviceRecord
        @ObservedObject var store: LiveContainerStore
        @ObservedObject var asking: Asking
        var body: some View {
            DeviceLiveContainerSection(device: device, store: store, account: .paid, confirmingRemove: $asking.on)
        }
    }

    private func allViews(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { allViews(in: $0) }
    }

    /// Choose `title` in the window's one SwiftUI `Menu`, as a click does
    /// (`BuildsViewTests.choose`): SwiftUI fills the `NSMenu` as it opens,
    /// so this asks for the same fill, then performs the item.
    private func choose(_ title: String, in window: NSWindow) throws {
        let popups = allViews(in: window.contentView).compactMap { $0 as? NSPopUpButton }
        XCTAssertEqual(popups.count, 1, "one menu in the section")
        let popup = try XCTUnwrap(popups.first, "no ⋯ in the section")
        let menu = try XCTUnwrap(popup.menu)
        let fill = NSSelectorFromString("popUpButtonCell:willShowMenu:")
        let coordinator = try XCTUnwrap(menu.delegate as AnyObject?, "⋯ has no SwiftUI coordinator")
        guard coordinator.responds(to: fill) else {
            return XCTFail("SwiftUI doesn't fill a Menu through \(fill): this test needs another way in")
        }
        _ = coordinator.perform(fill, with: popup.cell, with: menu)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.title == title }, "no \(title) in \(menu.items.map(\.title))")
        menu.performActionForItem(at: index)
    }

    /// The question `.alert` puts over the window, once it's there.
    private func confirmation(over window: NSWindow) -> NSWindow? {
        let deadline = Date().addingTimeInterval(3)
        while window.attachedSheet == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return window.attachedSheet
    }

    private func waitUntilGone(_ sheet: NSWindow, from window: NSWindow) {
        let deadline = Date().addingTimeInterval(3)
        while window.attachedSheet === sheet, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// ⋯ › Remove certificate and IPAs… asks first (D§6.2): choosing it puts
    /// the question up and runs nothing on the device; Cancel runs nothing;
    /// only the alert's Remove runs `--lc-clean`, once.
    func test_remove_certificate_and_ipas_asks_first_and_cleans_only_once_confirmed() async throws {
        try AccessibilityTree.requireServed()
        let cli = try FakeLiveContainerCLI(for: self, udid: Self.udid)
        let store = LiveContainerStore(runner: cli.runner)
        await store.load(udid: Self.udid)
        let status = try XCTUnwrap(store.status[Self.udid], "premise: the device was read")
        XCTAssertEqual(DeviceLiveContainerSection.moreItems(for: status), [.removeCertificateAndIPAs], "premise")
        let device = try XCTUnwrap(deviceRecord())
        let asking = Asking()
        let box = hosted(RemoveHarness(device: device, store: store, asking: asking), width: 700)
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(box)
        func cleans() -> [String] { cli.argv.filter { $0.contains(CLIContract.Flag.lcClean) } }
        let label = DeviceLiveContainerSection.MoreItem.removeCertificateAndIPAs.label

        try choose(label, in: box.window)
        settle(box)
        // Long enough for a clean started by the choice to have run.
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(cleans(), [], "choosing \(label) ran --lc-clean before the question was answered")
        XCTAssertTrue(asking.on, "choosing \(label) didn't put its question up")
        let sheet = try XCTUnwrap(confirmation(over: box.window), "\(label) shows no question")
        let texts = allViews(in: sheet.contentView).compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(texts.contains(DeviceLiveContainerSection.removeTitle(name: "Example iPad")), "\(texts)")
        XCTAssertTrue(texts.contains(DeviceLiveContainerSection.removeMessage), "\(texts)")

        let buttons = allViews(in: sheet.contentView).compactMap { $0 as? NSButton }
        try XCTUnwrap(buttons.first { $0.title == "Cancel" }).performClick(nil)
        waitUntilGone(sheet, from: box.window)
        settle(box)
        XCTAssertFalse(asking.on)
        XCTAssertEqual(cleans(), [], "Cancel ran --lc-clean")

        asking.on = true
        settle(box)
        let again = try XCTUnwrap(confirmation(over: box.window), "asked again")
        let remove = try XCTUnwrap(allViews(in: again.contentView).compactMap { $0 as? NSButton }
            .first { $0.title == "Remove" }, "no Remove in the question")
        remove.performClick(nil)
        waitUntilGone(again, from: box.window)
        await eventually({ !cleans().isEmpty }, "the alert's Remove ran nothing")
        XCTAssertEqual(cleans(), [LiveContainerStore.cleanArgs(udid: Self.udid).joined(separator: " ")],
                       "confirmed: the whole clean, once")
        await eventually({ !store.isBusy }, "the clean never ended")
    }

    // MARK: - The app pane's way in

    /// Plan E makes `.liveContainerMissing` only when `--devices` could read
    /// the phone's apps (`livecontainerKnown`), so the button is offered only
    /// when LiveContainer is known to be absent.
    func test_only_a_target_without_livecontainer_offers_set_up() {
        let missing = BuildTarget.liveContainerMissing(name: "Example iPad", udid: Self.udid, kind: "iPad")
        XCTAssertEqual(BuildTargetBar.setUpTarget(missing)?.udid, Self.udid)
        XCTAssertEqual(BuildTargetBar.setUpTarget(missing)?.kind, "iPad")
        XCTAssertNil(BuildTargetBar.setUpTarget(.noDevice))
        XCTAssertNil(BuildTargetBar.setUpTarget(.device(name: "Example iPad", mode: "LiveContainer")))
        for account in [AccountMode.free, .paid, nil] {
            let why = BuildTargetBar.explanation(for: missing, account: account)
            let label = BuildTargetBar.setUpButton(account: account).label
            XCTAssertTrue(why.contains("\(label) sets it up on this iPad"), "\(String(describing: account)): \(why)")
            XCTAssertFalse(why.contains("page"), "the button sets it up here, not on the device's page: \(why)")
        }
    }

    /// The bar's words, its LiveContainer button's tooltip too, follow the
    /// button's name. On a free Apple ID the sheet installs nothing and puts
    /// no certificate on, so they promise neither; a paid account's, or one
    /// not known yet, name Install LiveContainer….
    func test_the_bars_words_follow_the_buttons_name() {
        let missing = BuildTarget.liveContainerMissing(name: "Example iPad", udid: Self.udid, kind: "iPad")
        let free = BuildTargetBar.explanation(for: missing, account: .free)
        XCTAssertFalse(free.contains("installs it"), free)
        XCTAssertFalse(free.contains("Install LiveContainer"), free)
        XCTAssertFalse(free.contains("certificate"), free)
        for account in [AccountMode.paid, nil] {
            let why = BuildTargetBar.explanation(for: missing, account: account)
            XCTAssertTrue(why.contains("Install LiveContainer… sets it up on this iPad"), why)
            XCTAssertFalse(why.contains("Set up LiveContainer…"), why)
        }
    }

    func test_the_bars_button_opens_set_up_for_that_device() async throws {
        try AccessibilityTree.requireServed()
        final class Asked { var udids: [String] = [] }
        let asked = Asked()
        let box = hosted(
            BuildTargetBar(
                target: .liveContainerMissing(name: "Example iPad", udid: Self.udid, kind: "iPad"),
                onSetUpLiveContainer: { asked.udids.append($0) },
                onChange: {}
            ),
            width: 900
        )
        settle(box)
        let texts = try AccessibilityTree.texts(in: box.window)
        XCTAssertTrue(texts.contains("LiveContainer isn't on Example iPad"), "no trailing period: \(texts)")
        XCTAssertFalse(texts.contains(BuildTargetBar.sideloadOffer), "not known to be paid: \(texts)")

        // No account passed: not known yet, named as a paid one is.
        try clickButton(named: DeviceLiveContainerSection.installLabel, in: box.window)

        XCTAssertEqual(asked.udids, [Self.udid])
    }
}
