import XCTest
@testable import Graft

final class SettingsStoreTests: XCTestCase {
    @MainActor
    func test_runChecks_parses_preflight_events() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let script = #"""
        printf '{"type":"preflight-check","name":"cyan","ok":true,"detail":"/opt/homebrew/bin/cyan","hint":null}\n{"type":"preflight-check","name":"zsign","ok":false,"detail":"not found","hint":"brew install zsign"}\n{"type":"preflight-end","ok_count":1,"fail_count":1}\n'
        """#
        let store = SettingsStore(runner: runner)
        try await store.runChecks(argsOverride: ["-c", script])
        XCTAssertEqual(store.checks.count, 2)
        XCTAssertEqual(store.checks[0].name, "cyan")
        XCTAssertTrue(store.checks[0].ok)
        XCTAssertEqual(store.checks[1].hint, "brew install zsign")
        XCTAssertNil(store.checks[0].actionKey)
        XCTAssertEqual(store.okCount, 1)
        XCTAssertEqual(store.failCount, 1)
        XCTAssertFalse(store.isRunning)
    }

    /// A locked device and Developer Mode off wait for the person (2.4):
    /// counted as Waiting, not Fail. Re-run says the result to VoiceOver; a
    /// scan nobody asked for says nothing.
    @MainActor
    func test_a_row_that_waits_for_you_is_not_a_failure_and_rerun_says_the_result() async throws {
        let cli = try ScriptCLI(#"""
        printf '%s\n' '{"type":"preflight-check","name":"cyan","ok":true,"detail":"/opt/homebrew/bin/cyan","hint":null}' '{"type":"preflight-check","name":"zsign","ok":false,"detail":"not found","hint":"brew install zsign"}' '{"type":"preflight-check","name":"LiveContainer on device","ok":false,"detail":"Example iPhone is locked","hint":"unlock the device and keep it on the home screen, then check again","action_key":"unlock-device"}' '{"type":"preflight-check","name":"Developer Mode","ok":false,"detail":"off on Example iPhone","hint":"Turn on Developer Mode","action_key":"developer-mode"}' '{"type":"preflight-end","ok_count":1,"fail_count":3}'
        exit 3
        """#, test: self)
        let store = SettingsStore(runner: cli.runner)
        var said: [String] = []
        store.announce = { said.append($0) }

        try await store.runChecks()
        XCTAssertEqual(said, [], "a scan nobody asked for says nothing")
        XCTAssertEqual(store.checks.map(\.waitsForYou), [false, false, true, true])
        XCTAssertEqual([store.okCount, store.failCount, store.waitingCount], [1, 1, 2])

        try await store.rerun()
        XCTAssertEqual(said, ["Checks: 1 OK, 1 Fail, 2 Waiting."])
    }

    /// Whole-diff review, app-1: Preflight's Re-run, pressed, asks the login
    /// shell for its PATH again before the scan, so a tool installed into a
    /// folder just added to it is found; every other scan uses the answer
    /// already held.
    @MainActor
    func test_only_a_rerun_asks_the_login_shell_again() async throws {
        final class Asks: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            var count: Int { lock.withLock { n } }
            func add() { lock.withLock { n += 1 } }
        }
        let asks = Asks()
        let runner = CLIRunner(resolving: {
            CLIRunner.Target(executable: URL(fileURLWithPath: "/bin/sh"), environment: nil)
        }, refresh: { asks.add(); return true })
        let store = SettingsStore(runner: runner)
        let script = #"printf '%s\n' '{"type":"preflight-end","ok_count":0,"fail_count":0}'"#
        try await store.runChecks(argsOverride: ["-c", script])
        XCTAssertEqual(asks.count, 0, "a scan on its own")
        try await store.runChecks(argsOverride: ["-c", script], askingShellAgain: true)
        XCTAssertEqual(asks.count, 1, "Re-run")
        XCTAssertFalse(store.shellAskedTooRecently)
    }

    /// The try14 delta audit's D14-APP-3: a Re-run within the shell's
    /// interval scanned with the last answer and looked as if it had asked.
    /// It says so now, until the next scan.
    @MainActor
    func test_a_rerun_the_shell_wasnt_asked_for_says_so() async throws {
        let runner = CLIRunner(resolving: {
            CLIRunner.Target(executable: URL(fileURLWithPath: "/bin/sh"), environment: nil)
        }, refresh: { false })
        let store = SettingsStore(runner: runner)
        let script = #"printf '%s\n' '{"type":"preflight-end","ok_count":0,"fail_count":0}'"#
        try await store.runChecks(argsOverride: ["-c", script], askingShellAgain: true)
        XCTAssertTrue(store.shellAskedTooRecently)
        try await store.runChecks(argsOverride: ["-c", script])
        XCTAssertFalse(store.shellAskedTooRecently)
    }

    @MainActor
    func test_runChecks_decodes_action_key() async throws {
        let runner = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let script = #"""
        printf '{"type":"preflight-check","name":".p12 password","ok":false,"detail":"(missing)","hint":"run set-p12-password","action_key":"set-p12-password"}\n{"type":"preflight-end","ok_count":0,"fail_count":1}\n'
        """#
        let store = SettingsStore(runner: runner)
        try await store.runChecks(argsOverride: ["-c", script])
        XCTAssertEqual(store.checks.first?.actionKey, "set-p12-password")
    }

    /// Exit 3 is "some checks failed" — the pane's whole subject — and must
    /// still parse, notice line and all.
    @MainActor
    func test_a_scan_with_failures_is_data_not_an_error() async throws {
        let store = SettingsStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        let script = #"""
        printf '%s\n' '{"type":"log","source":"startup","line":"TB_SSH_PASS is set but no longer read; use GRAFT_SSH_PASS"}' '{"type":"preflight-check","name":"zsign","ok":false,"detail":"not found","hint":"brew install zsign"}' '{"type":"preflight-end","ok_count":0,"fail_count":1}'
        exit 3
        """#
        try await store.runChecks(argsOverride: ["-c", script])
        XCTAssertEqual(store.checks.map(\.name), ["zsign"], "the notice is not a check row")
    }

    /// K6(b): a config that will not load exits 2, and the startup notice
    /// in front of it used to make stdout non-empty — so the pane got no
    /// checks and no error. It is an error.
    @MainActor
    func test_a_scan_that_could_not_run_throws_even_with_a_notice_on_stdout() async throws {
        let store = SettingsStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
        let script = #"""
        printf '%s\n' '{"type":"log","source":"startup","line":"TB_SSH_PASS is set but no longer read; use GRAFT_SSH_PASS"}'
        printf 'error: config.yaml: mapping values are not allowed here\n' >&2
        exit 2
        """#
        do {
            try await store.runChecks(argsOverride: ["-c", script])
            XCTFail("a scan that never ran reported success")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("mapping values are not allowed here"),
                          error.localizedDescription)
        }
        XCTAssertTrue(store.hasChecked, "it finished, badly")
        XCTAssertFalse(store.isRunning)
    }
}

// MARK: - Writing settings

extension SettingsStoreTests {

    @MainActor
    private func shStore() -> SettingsStore {
        SettingsStore(runner: CLIRunner(executable: URL(fileURLWithPath: "/bin/sh")))
    }

    /// The guard that makes the whole pane trustworthy: a field the CLI
    /// silently declined is indistinguishable from a saved one from here, and
    /// the user then trusts a value that is not on disk.
    @MainActor
    func test_a_field_the_cli_did_not_apply_is_reported_as_a_failure() async throws {
        // Asked for two; the CLI reports one.
        let script = #"printf '{"type":"settings-updated","changed":["archive_keep"]}\n'"#
        let store = shStore()
        do {
            _ = try await store.updateSettings(
                archiveKeep: 4, signingTeamId: "TEAM9", argsOverride: ["-c", script]
            )
            XCTFail("expected the dropped field to throw")
        } catch let error as CLIError {
            XCTAssertTrue(
                error.localizedDescription.contains("signing_team_id"),
                "the error must name what was dropped, got: \(error.localizedDescription)"
            )
            XCTAssertFalse(error.localizedDescription.contains("archive_keep"))
        }
    }

    @MainActor
    func test_a_fully_applied_save_returns_what_changed() async throws {
        let script = #"""
        printf '{"type":"settings-updated","changed":["archive_keep","signing_team_id"]}\n'
        """#
        let store = shStore()
        let result = try await store.updateSettings(
            archiveKeep: 4, signingTeamId: "TEAM9", argsOverride: ["-c", script]
        )
        XCTAssertEqual(result.changed, ["archive_keep", "signing_team_id"])
    }

    /// Nothing to save must not spawn the CLI at all — the pane's Save button
    /// is disabled then, but the store is the thing that guarantees it.
    @MainActor
    func test_saving_nothing_runs_no_subprocess() async throws {
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("settings-noop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let store = shStore()

        let result = try await store.updateSettings(
            argsOverride: ["-c", "touch '\(marker.path)'"]
        )

        XCTAssertEqual(result.changed, [])
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: marker.path),
            "an empty save still spawned graft"
        )
    }

    /// The argv, checked against the real spellings rather than inferred.
    @MainActor
    func test_the_save_sends_only_the_flags_for_the_fields_given() async throws {
        let dir = NSTemporaryDirectory()
        let capture = dir + "settings_args_\(UUID().uuidString).txt"
        let scriptPath = dir + "settings_stub_\(UUID().uuidString).sh"
        let script = """
        #!/bin/sh
        for arg in "$@"; do printf '%s\\n' "$arg" >> "\(capture)"; done
        printf '{"type":"settings-updated","changed":["archive_keep"]}\\n'
        """
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: scriptPath
        )
        defer {
            try? FileManager.default.removeItem(atPath: scriptPath)
            try? FileManager.default.removeItem(atPath: capture)
        }

        let store = SettingsStore(runner: CLIRunner(executable: URL(fileURLWithPath: scriptPath)))
        _ = try await store.updateSettings(archiveKeep: 7)

        let args = try String(contentsOfFile: capture, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        XCTAssertEqual(args, ["--json", "--set-settings", "--archive-keep", "7"])
    }

    /// Reading back what the CLI has, which is what the pane's fields are
    /// seeded from — an unset device must survive as nil, not as "".
    @MainActor
    func test_loading_settings_keeps_an_unset_device_nil() async throws {
        let script = #"""
        printf '{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"T1"}\n'
        """#
        let store = shStore()
        let record = try await store.loadSettings(argsOverride: ["-c", script])

        XCTAssertNil(record?.defaultDeviceUDID)
        XCTAssertEqual(record?.archiveKeep, 2)
        XCTAssertEqual(store.settings, record)
    }

    /// The lenient read, decoded — the half of the contract that was never
    /// widened.
    ///
    /// `read_settings` bypasses config validation on purpose so a config with
    /// gaps still reports the fields it has. While `SettingsRecord`'s signing
    /// fields were non-optional this line failed to decode, `buildEvents()`'s
    /// `try?` dropped it, `loadSettings` returned nil, and the pane showed
    /// "Couldn't read your settings." on the one config the editor was built
    /// to repair. The Python side asserted the null; nothing decoded it.
    @MainActor
    func test_a_settings_line_with_missing_fields_still_decodes() async throws {
        let script = #"""
        printf '{"type":"settings","default_device_udid":null,"archive_keep":null,"signing_cert":"/c.p12","signing_profile":null,"signing_team_id":null}\n'
        """#
        let store = shStore()
        let record = try await store.loadSettings(argsOverride: ["-c", script])

        XCTAssertNotNil(record, "a config with gaps read as no settings at all")
        XCTAssertEqual(record?.signingCert, "/c.p12")
        XCTAssertNil(record?.signingTeamId)
        XCTAssertNil(record?.archiveKeep, "an unreadable retention is null, not the default")
    }
}

// MARK: - The pane's pending edit

extension SettingsStoreTests {

    /// A store that has read its settings, holding a clean draft over them.
    ///
    /// Seeded through `loadSettings` rather than by assigning `draft`, because
    /// `resetDraft` restores from `settings` — the store's last read — and a
    /// test that set only the draft would be reverting to a baseline the store
    /// does not have.
    @MainActor
    private func seeded() async throws -> SettingsStore {
        let store = shStore()
        let script = #"""
        printf '{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"TEAM1"}\n'
        """#
        _ = try await store.loadSettings(argsOverride: ["-c", script])
        store.reseedDraftIfIdle()
        return store
    }

    /// The write reports the resulting state, so a save is one process.
    ///
    /// `--set-settings` emits `settings-updated` *and* `settings`. The save used
    /// to spawn `--settings` afterward to learn what it had just written — a
    /// whole extra interpreter start for a value the writer already held.
    @MainActor
    func test_a_save_takes_the_new_state_from_the_write() async throws {
        let script = #"""
        printf '{"type":"settings-updated","changed":["signing_team_id"]}\n{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"TEAM9"}\n'
        """#

        let result = try await shStore().updateSettings(
            signingTeamId: "TEAM9", argsOverride: ["-c", script]
        )

        XCTAssertEqual(result.changed, ["signing_team_id"])
        XCTAssertEqual(
            result.fresh?.signingTeamId, "TEAM9",
            "the write did not report the state it produced, so the save must re-read"
        )
    }

    /// An older installed graft reports only what changed. The save has
    /// to notice and pay for the extra read rather than reseed the draft from
    /// values it just replaced.
    @MainActor
    func test_a_write_that_reports_no_new_state_is_detectable() async throws {
        let script = #"printf '{"type":"settings-updated","changed":["signing_team_id"]}\n'"#

        let result = try await shStore().updateSettings(
            signingTeamId: "TEAM9", argsOverride: ["-c", script]
        )

        XCTAssertEqual(result.changed, ["signing_team_id"])
        XCTAssertNil(result.fresh)
    }

    /// The full reset discards what `reseedDraftIfIdle` keeps: every pending
    /// edit. Routing a discard through `reseedDraftIfIdle`, which does nothing
    /// while there are edits, would discard nothing, silently.
    @MainActor
    func test_reverting_discards_a_pending_edit() async throws {
        let store = try await seeded()
        store.draft.edited.signingTeamId = "TYPED"
        XCTAssertTrue(store.draft.hasChanges, "premise: there is something to revert")

        store.resetDraft()

        XCTAssertFalse(store.draft.hasChanges, "Revert left the edit in place")
        XCTAssertEqual(store.draft.edited.signingTeamId, "TEAM1")
    }

    /// Revert beside one group puts back that group's fields only (D§6.3):
    /// an edit in another group is still there.
    @MainActor
    func test_reverting_one_group_leaves_another_groups_edit() async throws {
        let store = try await seeded()
        store.draft.edited.signingTeamId = "TYPED"
        store.draft.edited.signingTvosProfile = "/tv.mp"

        store.revertDraft(.signing)

        XCTAssertEqual(store.draft.edited.signingTeamId, "TEAM1", "Revert left the edit in place")
        XCTAssertFalse(store.draft.hasChanges(in: .signing))
        XCTAssertEqual(store.draft.edited.signingTvosProfile, "/tv.mp",
                       "Account and signing's Revert undid the Apple TV row's edit")
        XCTAssertTrue(store.draft.hasChanges(in: .appleTV))
    }

    /// Save beside one group sends that group's edits and no other's, and the
    /// other group's edit is still in the draft once the save has reseeded
    /// it from what the CLI reported.
    @MainActor
    func test_saving_one_group_sends_only_its_edits_and_keeps_another_groups() async throws {
        let cli = try ScriptCLI(#"""
        case " $* " in
          *" --set-settings "*)
            printf '%s\n' '{"type":"settings-updated","changed":["signing_team_id"]}' '{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"TEAM9"}' ;;
          *" --settings "*)
            printf '%s\n' '{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"TEAM1"}' ;;
          *" --check "*)
            printf '%s\n' '{"type":"preflight-end","ok_count":0,"fail_count":0}' ;;
        esac
        exit 0
        """#, test: self)
        let store = SettingsStore(runner: cli.runner)
        _ = try await store.loadSettings()
        store.reseedDraftIfIdle()
        store.draft.edited.signingTeamId = "TEAM9"
        store.draft.edited.signingTvosProfile = "/tv.mp"

        await store.saveDraft(.signing)

        let save = try XCTUnwrap(cli.argv().first { $0.contains("--set-settings") }, "\(cli.argv())")
        XCTAssertEqual(save, "--json --set-settings --signing-team-id TEAM9", "only Account and signing's edit")
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.settings?.signingTeamId, "TEAM9", "premise: the save landed")
        XCTAssertEqual(store.draft.original.signingTeamId, "TEAM9", "the draft is reseeded from the save")
        XCTAssertFalse(store.draft.hasChanges(in: .signing))
        XCTAssertEqual(store.draft.edited.signingTvosProfile, "/tv.mp",
                       "the Apple TV row's unsaved edit was lost to the reseed")
        XCTAssertTrue(store.draft.hasChanges(in: .appleTV), "the Apple TV row's Save went with the other group's")
    }

    /// And the background path keeps its opposite guarantee: a re-read landing
    /// while somebody is typing must not throw their work away.
    @MainActor
    func test_a_background_reseed_keeps_a_pending_edit() async throws {
        let store = try await seeded()
        store.draft.edited.signingTeamId = "HALF-TYP"

        store.reseedDraftIfIdle()

        XCTAssertEqual(store.draft.edited.signingTeamId, "HALF-TYP")
    }

    /// A refused save reports why and leaves the edit where the user can fix
    /// it — retyping a blanked Team ID from memory is not a recovery story.
    @MainActor
    func test_a_refused_save_keeps_the_draft_and_reports_the_error() async throws {
        // The seeding read goes through `-c`; the save does not, so `/bin/sh`
        // gets `--json --set-settings …` and rejects it with exit 2 and a line
        // on stderr — the shape of a `--set-settings` that refused a value.
        let store = try await seeded()
        store.draft.edited.signingTeamId = "TEAM9"

        await store.saveDraft(.signing)

        XCTAssertNotNil(store.saveFailure[.signing], "a rejected save looked like not clicking Save")
        XCTAssertNil(store.lastError, "a Save's refusal raised the alert, not the line under its pair")
        XCTAssertEqual(
            store.draft.edited.signingTeamId, "TEAM9",
            "the rejected edit was thrown away, so there is nothing left to correct"
        )
        XCTAssertFalse(store.isSaving, "the pane stayed frozen after a failed save")
    }

    /// A save that lands but whose re-read fails must leave the saved values on
    /// screen.
    ///
    /// The write is already on disk. Reseeding the draft here pulls from
    /// `settings`, which still holds the *pre-save* record because the re-read
    /// is what failed — so the fields silently snap back to the old values and
    /// the user, seeing their edit gone, types it again.
    @MainActor
    func test_a_save_whose_re_read_fails_keeps_the_saved_values_on_screen() async throws {
        let path = NSTemporaryDirectory() + "settings_stub_\(UUID().uuidString).sh"
        // Writes fine; refuses to read back. That is the old-CLI path — no
        // `settings` event on the write — followed by a failing `--settings`.
        let script = """
        #!/bin/sh
        for arg in "$@"; do
          if [ "$arg" = "--set-settings" ]; then
            printf '{"type":"settings-updated","changed":["signing_team_id"]}\\n'
            exit 0
          fi
        done
        exit 1
        """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        defer { try? FileManager.default.removeItem(atPath: path) }

        let store = SettingsStore(runner: CLIRunner(executable: URL(fileURLWithPath: path)))
        store.draft = SettingsDraft(SettingsRecord(
            defaultDeviceUDID: nil, archiveKeep: 2,
            signingCert: "/c.p12", signingProfile: "/p.mp", signingTeamId: "TEAM1"
        ))
        store.draft.edited.signingTeamId = "TEAM9"

        await store.saveDraft(.signing)

        XCTAssertEqual(
            store.draft.edited.signingTeamId, "TEAM9",
            "the re-read failed and reverted fields whose write had already landed"
        )
        let said = try XCTUnwrap(store.saveFailure[.signing], "the stale re-read was not mentioned at all")
        XCTAssertTrue(said.hasPrefix(SettingsStore.savedButUnreadPrefix), said)
        XCTAssertNil(store.lastError)
    }

    /// Nothing to save must not spawn anything, and must not clear the error
    /// the previous attempt left on screen.
    @MainActor
    func test_saving_a_clean_draft_does_nothing() async throws {
        let store = try await seeded()
        store.lastError = "left from earlier"

        await store.saveDraft(.signing)

        XCTAssertEqual(store.lastError, "left from earlier")
    }
}

// MARK: - The default device, after the save

/// What has to happen to the *device list* when a save moves the default
/// device — which is a different store from the one the save wrote to, and was
/// the gap this pane shipped with.
///
/// The fact moved between commits and nothing followed it. `default_device_udid`
/// used to be read from `SettingsStore.settings`, which `saveDraft` replaces
/// from the write's own answer; it is now `DeviceRecord.isDefault`, delivered by
/// `--devices`, and no part of a save re-ran `--devices`. The result closed a
/// loop through the app pane's own button: the build-target bar says "Nothing is
/// set as the default device", its Change control opens this pane, the user
/// picks a phone and saves, and the bar still says it. The device pane's DEFAULT
/// TARGET chip reads the same `isDefault` and was stale in the same way — a
/// regression against `master`, where that chip was fed from `settings`.
///
/// **These cases are about staleness surviving a save, not about a reload
/// happening.** Asserting "something called `load()`" would pass against a
/// reload that fetched the same answer twice; what broke is that the *old*
/// answer was still on screen afterward, so both cases assert on what the two
/// surfaces would render — `BuildTargetBar.target` for the bar's sentence, and
/// `isDefault` itself for the chip.
@MainActor
final class SettingsDefaultDeviceRescanTests: XCTestCase {

    private static let phoneA = "00008130-000A1111AAAA001A"
    private static let phoneB = "00008130-000B2222BBBB001B"

    /// A stub `graft` that remembers which phone is the default.
    ///
    /// Stateful rather than a canned transcript, because the whole question
    /// here is whether a *second* `--devices` is run and what it says: a script
    /// that printed a fixed listing would answer "iPhone A is the default" to
    /// the rescan as well, and the case could never fail. So `--set-settings`
    /// writes the udid it was handed to a file, and `--devices` marks whichever
    /// phone that file names — the one behavior of the real CLI this suite
    /// depends on (`json_output.py` sets `is_default` where the udid matches
    /// `default_device_udid`).
    ///
    /// Both stores are given the same runner, as `ContentView` gives them the
    /// same one, so the script sees the whole conversation and the scan counter
    /// counts every `--devices` either store spawns. The counter is a file the
    /// script appends to, the way `AppDetailLayoutTests` counts `--tweaks`
    /// runs: a subprocess that was never spawned leaves no other trace.
    ///
    /// Nothing is passed through `argsOverride` anywhere below. The point of
    /// the fixture is that `saveDraft` and `load()` build their own argument
    /// vectors — the production ones — and the script answers those.
    private func stubCLI() throws -> (runner: CLIRunner, deviceScans: () -> Int) {
        let id = UUID().uuidString
        let dir = NSTemporaryDirectory()
        let statePath = dir + "tb_default_device_\(id)"
        let teamPath = dir + "tb_team_id_\(id)"
        let keepPath = dir + "tb_keep_\(id)"
        let counterPath = dir + "tb_device_scans_\(id)"
        let scriptPath = dir + "tb_stub_\(id).sh"
        try Self.phoneA.write(toFile: statePath, atomically: true, encoding: .utf8)
        try "TEAM1".write(toFile: teamPath, atomically: true, encoding: .utf8)
        try "2".write(toFile: keepPath, atomically: true, encoding: .utf8)
        let script = """
        #!/bin/sh
        state='\(statePath)'
        team='\(teamPath)'
        keep='\(keepPath)'
        counter='\(counterPath)'
        emit_settings() {
          printf '{"type":"settings","default_device_udid":"%s","archive_keep":%s,\
        "signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"%s"}\\n' \
        "$(cat "$state")" "$(cat "$keep")" "$(cat "$team")"
        }
        emit_device() {
          if [ "$1" = "$(cat "$state")" ]; then flag=true; else flag=false; fi
          printf '{"type":"device","udid":"%s","name":"%s","model":"iPhone16,1",\
        "ios_version":"26.1","connection_type":"USB",\
        "livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345","is_default":%s}\\n' \
        "$1" "$2" "$flag"
        }
        case " $* " in
          *' --set-settings '*)
            changed=''
            prev=''
            for arg in "$@"; do
              case "$prev" in
                --default-device)
                  printf '%s' "$arg" > "$state"
                  changed="$changed\\"default_device_udid\\","
                  ;;
                --signing-team-id)
                  printf '%s' "$arg" > "$team"
                  changed="$changed\\"signing_team_id\\","
                  ;;
                --archive-keep)
                  printf '%s' "$arg" > "$keep"
                  changed="$changed\\"archive_keep\\","
                  ;;
              esac
              prev="$arg"
            done
            printf '{"type":"settings-updated","changed":[%s]}\\n' "${changed%,}"
            emit_settings
            ;;
          *' --settings '*)
            emit_settings
            ;;
          *' --devices '*)
            printf 'scan\\n' >> "$counter"
            emit_device '\(Self.phoneA)' 'iPhone A'
            emit_device '\(Self.phoneB)' 'iPhone B'
            printf '{"type":"devices-end","count":2,"failed":0}\\n'
            ;;
        esac
        exit 0
        """
        try script.write(toFile: scriptPath, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: scriptPath
        )
        addTeardownBlock {
            for path in [statePath, teamPath, keepPath, counterPath, scriptPath] {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
        return (
            CLIRunner(executable: URL(fileURLWithPath: scriptPath)),
            {
                guard let text = try? String(contentsOfFile: counterPath, encoding: .utf8)
                else { return 0 }
                return text.split(separator: "\n", omittingEmptySubsequences: true).count
            }
        )
    }

    /// The pane as `ContentView` builds it, over two stores that have both read
    /// once — which is the state a user who has opened Settings is in.
    private func pane(
        _ cli: (runner: CLIRunner, deviceScans: () -> Int)
    ) async throws -> (view: SettingsView, settings: SettingsStore, devices: DevicesStore) {
        let settings = SettingsStore(runner: cli.runner)
        let devices = DevicesStore(runner: cli.runner)
        _ = try await settings.loadSettings()
        settings.reseedDraftIfIdle()
        _ = try await devices.load()
        return (
            SettingsView(
                store: settings, devicesStore: devices,
                appStore: AppStoreStore(runner: cli.runner, shell: NoAdminShell()),
                account: .paid
            ),
            settings, devices
        )
    }

    /// Pick a different phone, and the surfaces that name the default device
    /// must be naming the new one: the pick is written at once, with no Save.
    func test_picking_a_new_default_device_re_reads_the_device_list() async throws {
        let cli = try stubCLI()
        let (view, settings, devices) = try await pane(cli)

        XCTAssertEqual(
            BuildTargetBar.target(devices: devices.devices, delivery: .livecontainer),
            .device(name: "iPhone A", mode: "LiveContainer"),
            "premise: before the pick, the bar names the phone the first scan marked"
        )

        await view.apply(.defaultDevice(Self.phoneB))

        XCTAssertEqual(
            settings.settings?.defaultDeviceUDID, Self.phoneB,
            "premise: the write itself landed, so what follows is about the device list"
        )
        XCTAssertEqual(
            BuildTargetBar.target(devices: devices.devices, delivery: .livecontainer),
            .device(name: "iPhone B", mode: "LiveContainer"),
            "the app pane's build-target bar is still reading the listing from before the "
            + "pick — which is the loop this pane's own Change button walks the user into"
        )
        XCTAssertEqual(
            devices.devices.first(where: \.isDefault)?.name, "iPhone B",
            "the device pane's DEFAULT TARGET chip reads this same flag, and stayed "
            + "on the old phone"
        )
        XCTAssertEqual(
            cli.deviceScans(), 2,
            "one listing for the pane's own load and one for the pick; more than that "
            + "is a rescan running twice"
        )
    }

    /// And the gate: a write that leaves the defaults alone must not pay for
    /// a listing. `--devices` is a lockdown handshake per phone, ~1s, and
    /// Archived builds kept is a number no device knows anything about.
    func test_a_write_that_leaves_the_default_alone_does_not_rescan() async throws {
        let cli = try stubCLI()
        let (view, settings, _) = try await pane(cli)
        XCTAssertEqual(cli.deviceScans(), 1, "premise: the pane's own listing has run")

        await view.apply(.archiveKeep(5))

        XCTAssertEqual(
            settings.settings?.archiveKeep, 5,
            "premise: the write landed, so a scan that did not happen is a decision "
            + "rather than a write that never ran"
        )
        XCTAssertEqual(
            cli.deviceScans(), 1,
            "stepping Archived builds kept spent a device scan on a fact no device reports"
        )
    }

    /// A typed field's Save never moves a default, so it never scans.
    func test_a_typed_save_does_not_rescan() async throws {
        let cli = try stubCLI()
        let (_, settings, _) = try await pane(cli)
        settings.draft.edited.signingTeamId = "TEAM9"

        await settings.saveDraft(.signing)

        XCTAssertEqual(settings.settings?.signingTeamId, "TEAM9", "premise: the save landed")
        XCTAssertEqual(cli.deviceScans(), 1, "a Team ID's Save spent a device scan")
    }
}

// MARK: - App Store Connect key (--set-portal / --clear-portal)

extension SettingsStoreTests {
    /// A script that logs its argv, then runs `body`.
    @MainActor
    private func portalStore(_ body: String) throws -> (SettingsStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "settings_portal_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appending(path: "argv.log")
        let script = dir.appending(path: "graft")
        try """
        #!/bin/sh
        echo "$*" >> '\(log.path)'
        \(body)
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return (SettingsStore(runner: CLIRunner(executable: script)), log)
    }

    private static let settingsWithKey = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mobileprovision","signing_team_id":"ABCDE12345","parse_error":null,"paths_are_defaults":false,"app_store_connect":{"key_id":"KEY1234567","issuer_id":"ISS","key_file":"/cfg/AuthKey_KEY1234567.p8","key_file_exists":true}}"#
    private static let settingsWithout = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mobileprovision","signing_team_id":"ABCDE12345","parse_error":null,"paths_are_defaults":false,"app_store_connect":null}"#
    private static let settingsFromOldCLI = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p.mobileprovision","signing_team_id":"ABCDE12345"}"#

    /// Review #6: on a config that doesn't parse the CLI leaves the key out,
    /// and the section read that as an old CLI and said to update graft.
    @MainActor
    func test_an_unparseable_config_does_not_say_update_graft() throws {
        let broken = #"{"type":"settings","default_device_udid":null,"archive_keep":null,"signing_cert":null,"signing_profile":null,"signing_team_id":null,"parse_error":"while parsing a flow sequence","paths_are_defaults":true,"graft_version":"2.0.0"}"#
        guard case let .settings(record) = try XCTUnwrap(broken.buildEvents().first)
        else { return XCTFail() }
        XCTAssertFalse(record.reportsAppStoreConnect, "premise: the key is left out")

        let status = AppStoreConnectSection.status(of: record)

        XCTAssertEqual(status, .unknown(AppStoreConnectSection.parseErrorLine))
        guard case let .unknown(sentence) = status else { return XCTFail() }
        XCTAssertFalse(sentence.contains("Update"), sentence)
        XCTAssertFalse(AppStoreConnectSection.offersForm(status, editing: true, account: .paid),
                       "nothing can be saved to it")
    }

    @MainActor
    func test_an_old_cli_still_gets_the_update_sentence() throws {
        guard case let .settings(old) = try XCTUnwrap(Self.settingsFromOldCLI.buildEvents().first)
        else { return XCTFail() }
        guard case let .unknown(sentence) = AppStoreConnectSection.status(of: old)
        else { return XCTFail() }
        XCTAssertTrue(sentence.contains("Update"), sentence)
    }

    @MainActor
    func test_settings_decode_the_key_and_tell_unset_from_unreported() throws {
        let with = try XCTUnwrap(Self.settingsWithKey.buildEvents().first)
        guard case let .settings(record) = with else { return XCTFail("\(with)") }
        XCTAssertEqual(record.appStoreConnect?.keyId, "KEY1234567")
        XCTAssertEqual(record.appStoreConnect?.keyFileExists, true)
        XCTAssertTrue(record.reportsAppStoreConnect)

        guard case let .settings(unset) = try XCTUnwrap(Self.settingsWithout.buildEvents().first)
        else { return XCTFail() }
        XCTAssertNil(unset.appStoreConnect)
        XCTAssertTrue(unset.reportsAppStoreConnect, "null is an answer: no key is set")

        guard case let .settings(old) = try XCTUnwrap(Self.settingsFromOldCLI.buildEvents().first)
        else { return XCTFail() }
        XCTAssertFalse(old.reportsAppStoreConnect, "absent is no answer at all")
    }

    @MainActor
    func test_save_and_test_sends_the_three_fields_and_reports_the_device_count() async throws {
        let (store, log) = try portalStore("""
        printf '%s\\n' '{"type":"portal-set","key_id":"KEY1234567","issuer_id":"ISS","key_file":"/cfg/AuthKey_KEY1234567.p8","devices":4}'
        printf '%s\\n' '\(Self.settingsWithKey)'
        """)

        await store.setPortal(keyId: " KEY1234567 ", issuerId: "ISS", keyFile: "/Downloads/AuthKey_KEY1234567.p8")

        XCTAssertEqual(
            try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init),
            ["--json --set-portal --asc-key-id KEY1234567 --asc-issuer-id ISS --asc-key-file /Downloads/AuthKey_KEY1234567.p8",
             "--json --check"]
        )
        XCTAssertEqual(store.portalResult, .connected(devices: 4))
        XCTAssertEqual(store.settings?.appStoreConnect?.keyId, "KEY1234567", "the echo is the new state")
        XCTAssertFalse(store.isSavingPortal)
    }

    /// Fix-check #7/#27: setting a key warns about an earlier
    /// AuthKey_<id>.p8 left in the config folder. The result line under the
    /// form says so, after the all-clear and in amber; a startup notice is
    /// not about the key.
    @MainActor
    func test_save_and_test_shows_the_warning_about_an_earlier_key() async throws {
        let warning = "AuthKey_AAAAAAAAAA.p8 is still in /cfg: a private key no setting uses. "
            + "Delete it once you have revoked it in App Store Connect"
        let (store, _) = try portalStore("""
        case " $* " in
          *" --set-portal "*)
            printf '%s\\n' '{"type":"log","source":"startup","line":"TB_SSH_PASS is set but no longer read; use GRAFT_SSH_PASS"}'
            printf '%s\\n' '{"type":"log","source":"warning","line":"\(warning)"}'
            printf '%s\\n' '{"type":"portal-set","key_id":"BBBBBBBBBB","issuer_id":"ISS","key_file":"/cfg/AuthKey_BBBBBBBBBB.p8","devices":4}'
            printf '%s\\n' '\(Self.settingsWithKey)' ;;
        esac
        """)

        await store.setPortal(keyId: "BBBBBBBBBB", issuerId: "ISS", keyFile: "/Downloads/AuthKey_BBBBBBBBBB.p8")

        XCTAssertEqual(store.portalResult, .connected(devices: 4, warnings: [warning]))
        let line = try XCTUnwrap(AppStoreConnectSection.resultLine(store.portalResult))
        XCTAssertEqual(line.text, "✓ Connected. 4 iOS devices in App Store Connect.\nwarning: " + warning)
        XCTAssertEqual(line.tone, .warning)
        XCTAssertEqual(
            AppStoreConnectSection.resultLine(.connected(devices: 4))?.tone, .success,
            "no warning, the all-clear stays green"
        )
    }

    @MainActor
    func test_a_key_app_store_connect_refuses_reports_the_message_and_the_hint() async throws {
        let (store, _) = try portalStore("""
        echo "error: App Store Connect rejected the JWT (401)" >&2
        echo "  hint: check key_id / issuer_id / .p8 file; the key may have been revoked" >&2
        exit 10
        """)

        await store.setPortal(keyId: "KEY1234567", issuerId: "ISS", keyFile: "/k.p8")

        guard case let .failed(message) = store.portalResult else {
            return XCTFail("\(String(describing: store.portalResult))")
        }
        XCTAssertTrue(message.contains("rejected the JWT"), message)
        XCTAssertTrue(message.contains("may have been revoked"), message)
        XCTAssertNil(store.settings, "a refused key changes nothing")
    }

    @MainActor
    func test_remove_clears_the_key_and_takes_the_new_state() async throws {
        let (store, log) = try portalStore("""
        printf '%s\\n' '{"type":"portal-cleared","removed":true,"key_file":"/cfg/AuthKey_KEY1234567.p8"}'
        printf '%s\\n' '\(Self.settingsWithout)'
        """)

        await store.clearPortal()

        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "--json --clear-portal\n--json --check\n")
        XCTAssertNil(store.settings?.appStoreConnect)
        XCTAssertEqual(store.settings?.reportsAppStoreConnect, true)
        XCTAssertNil(store.portalResult)
        XCTAssertNil(store.lastError)
    }

    /// Remove names, in a `log` warning, the sideload apps with
    /// `auto_profile` whose builds now fail for want of a key. The section
    /// dropped it, so the one change here that breaks builds didn't say which.
    @MainActor
    func test_remove_shows_the_warning_naming_the_apps_it_breaks() async throws {
        let warning = "example, other still create their provisioning profile automatically "
            + "(auto_profile); their builds fail until a key is set again or that is turned off"
        let (store, _) = try portalStore("""
        case " $* " in
          *" --clear-portal "*)
            printf '%s\\n' '{"type":"log","source":"startup","line":"TB_SSH_PASS is set but no longer read; use GRAFT_SSH_PASS"}'
            printf '%s\\n' '{"type":"log","source":"warning","line":"\(warning)"}'
            printf '%s\\n' '{"type":"portal-cleared","removed":true,"key_file":"/cfg/AuthKey_KEY1234567.p8"}'
            printf '%s\\n' '\(Self.settingsWithout)' ;;
        esac
        """)

        await store.clearPortal()

        XCTAssertNil(store.settings?.appStoreConnect, "premise: the key is gone")
        XCTAssertEqual(store.portalResult, .removed(warnings: [warning]),
                       "the CLI's warning, and not the startup notice, which is not about Remove")
        let line = try XCTUnwrap(AppStoreConnectSection.resultLine(store.portalResult))
        XCTAssertEqual(line.text, "warning: " + warning)
        XCTAssertEqual(line.tone, .warning)
    }

    @MainActor
    func test_a_save_keeps_the_paths_the_echo_does_not_carry() async throws {
        let withPaths = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":"/c.p12","signing_profile":"/p","signing_team_id":"T","paths":{"config_dir":"/cfg","cache_dir":"/c","built_dir":"/b","state_dir":"/s","tweaks_dir":"/t"},"parse_error":null,"paths_are_defaults":false,"app_store_connect":null}"#
        let (store, _) = try portalStore("""
        case " $* " in
          *" --settings "*) printf '%s\\n' '\(withPaths)' ;;
          *) printf '%s\\n' '{"type":"portal-set","key_id":"K","issuer_id":"I","key_file":"/cfg/AuthKey_K.p8","devices":0}'
             printf '%s\\n' '\(Self.settingsWithKey)' ;;
        esac
        """)
        _ = try await store.loadSettings()

        await store.setPortal(keyId: "K", issuerId: "I", keyFile: "/k.p8")

        XCTAssertEqual(store.paths?.configDir, "/cfg")
        XCTAssertEqual(store.portalResult, .connected(devices: 0))
    }

    @MainActor
    func test_the_cli_version_is_read_off_the_settings_event() throws {
        let line = #"{"type":"settings","default_device_udid":null,"archive_keep":2,"signing_cert":null,"signing_profile":null,"signing_team_id":null,"graft_version":"1.1.0"}"#
        guard case let .settings(record)? = line.buildEvents().first else { return XCTFail() }
        XCTAssertEqual(record.cliVersion, "1.1.0")
        guard case let .settings(old)? = Self.settingsFromOldCLI.buildEvents().first else { return XCTFail() }
        XCTAssertNil(old.cliVersion)
    }

    func test_the_version_line_names_both_halves() {
        XCTAssertEqual(SettingsView.versionLine(app: "1.2", cli: "1.1.0", hasSettings: true),
                       "Graft 1.2 · command-line tool 1.1.0")
        XCTAssertEqual(SettingsView.versionLine(app: "1.2", cli: nil, hasSettings: false),
                       "Graft 1.2 · command-line tool: shown once Graft has read your settings")
        XCTAssertEqual(SettingsView.versionLine(app: "1.2", cli: nil, hasSettings: true),
                       "Graft 1.2 · command-line tool: version not reported")
        XCTAssertEqual(SettingsView.versionLine(app: nil, cli: "1.1.0", hasSettings: true),
                       "command-line tool 1.1.0")
    }

    /// The pane's Save and test: nothing to send until all three are there.
    func test_the_form_is_ready_only_with_every_field() {
        XCTAssertFalse(SettingsStore.portalFormReady(keyId: "K", issuerId: "", keyFile: "/k.p8"))
        XCTAssertFalse(SettingsStore.portalFormReady(keyId: " ", issuerId: "I", keyFile: "/k.p8"))
        XCTAssertFalse(SettingsStore.portalFormReady(keyId: "K", issuerId: "I", keyFile: ""))
        XCTAssertTrue(SettingsStore.portalFormReady(keyId: "K", issuerId: "I", keyFile: "/k.p8"))
    }

    /// A CLI whose preflight has the row an `auto_profile` app adds: its
    /// signing profile, green while a key is set and red once there is none.
    /// `keySet` is the state it starts in.
    @MainActor
    private func keyDependentChecks(keySet: Bool) throws -> (SettingsStore, URL) {
        let flag = FileManager.default.temporaryDirectory
            .appending(path: "settings_portal_key_\(UUID().uuidString)")
        if keySet { FileManager.default.createFile(atPath: flag.path, contents: Data()) }
        addTeardownBlock { try? FileManager.default.removeItem(at: flag) }
        return try portalStore("""
        case " $* " in
          *" --set-portal "*)
            touch '\(flag.path)'
            printf '%s\\n' '{"type":"portal-set","key_id":"KEY1234567","issuer_id":"ISS","key_file":"/cfg/AuthKey_KEY1234567.p8","devices":4}'
            printf '%s\\n' '\(Self.settingsWithKey)' ;;
          *" --clear-portal "*)
            rm -f '\(flag.path)'
            printf '%s\\n' '{"type":"portal-cleared","removed":true,"key_file":"/cfg/AuthKey_KEY1234567.p8"}'
            printf '%s\\n' '\(Self.settingsWithout)' ;;
          *" --check "*)
            if [ -e '\(flag.path)' ]; then
              printf '%s\\n' '{"type":"preflight-check","name":"signing profile","ok":true,"detail":"example: made through App Store Connect","hint":null}' '{"type":"preflight-end","ok_count":1,"fail_count":0}'
            else
              printf '%s\\n' '{"type":"preflight-check","name":"signing profile","ok":false,"detail":"example: auto_profile needs an App Store Connect key","hint":"set one in Settings"}' '{"type":"preflight-end","ok_count":0,"fail_count":1}'
              exit 3
            fi ;;
        esac
        """)
    }

    private func argv(_ log: URL) throws -> [String] {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    /// The setup checks depend on the key: an `auto_profile` app's signing
    /// profile row is red without one. `saveDraft` re-runs them; Save and
    /// test didn't, so the row a working key had just fixed stayed red until
    /// a manual Re-run.
    @MainActor
    func test_saving_a_key_re_runs_the_checks() async throws {
        let (store, log) = try keyDependentChecks(keySet: false)
        try await store.runChecks()
        XCTAssertEqual(store.checks.map(\.ok), [false], "premise: no key, so the row is red")

        await store.setPortal(keyId: "KEY1234567", issuerId: "ISS", keyFile: "/k.p8")

        XCTAssertEqual(store.portalResult, .connected(devices: 4), "premise: the key saved")
        XCTAssertEqual(store.checks.map(\.ok), [true],
                       "the signing profile row is still the scan from before the key")
        XCTAssertEqual(try argv(log).last, "--json --check")
        XCTAssertFalse(store.isRunning)
    }

    /// And the other way: after Remove the row stayed green over a key that
    /// is gone, which is the one build-breaking change this section makes.
    @MainActor
    func test_removing_the_key_re_runs_the_checks() async throws {
        let (store, log) = try keyDependentChecks(keySet: true)
        try await store.runChecks()
        XCTAssertEqual(store.checks.map(\.ok), [true], "premise: a key is set, so the row is green")

        await store.clearPortal()

        XCTAssertNil(store.settings?.appStoreConnect, "premise: the key is gone")
        XCTAssertEqual(store.checks.map(\.ok), [false],
                       "the signing profile row still says a key that is gone works")
        XCTAssertEqual(try argv(log).last, "--json --check")
    }

    /// A key App Store Connect turned away wrote nothing, so there is nothing
    /// new for a scan to find.
    @MainActor
    func test_a_refused_key_runs_no_checks() async throws {
        let (store, log) = try portalStore("echo 'error: App Store Connect rejected the JWT (401)' >&2; exit 10")

        await store.setPortal(keyId: "KEY1234567", issuerId: "ISS", keyFile: "/k.p8")

        let calls = try argv(log)
        XCTAssertEqual(calls.count, 1, "\(calls)")
        XCTAssertFalse(store.hasChecked)
    }

    /// The scan a save or Remove ends with must not race a Re-run, for the
    /// reason `isBusy` gives for `saveDraft`: whichever `--check` finished
    /// last would win, and could be the one from before the write.
    @MainActor
    func test_the_preflight_is_busy_while_the_key_saves() async throws {
        let (store, _) = try portalStore("""
        sleep 1
        printf '%s\\n' '{"type":"portal-set","key_id":"K","issuer_id":"I","key_file":"/cfg/AuthKey_K.p8","devices":0}'
        """)
        let save = Task { await store.setPortal(keyId: "K", issuerId: "I", keyFile: "/k.p8") }
        let deadline = Date().addingTimeInterval(5)
        while !store.isSavingPortal, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(store.isSavingPortal, "premise: the save is in flight")

        XCTAssertTrue(store.isBusy, "Re-run is live over a save that ends with its own scan")
        await save.value
    }
}

// MARK: - Settings that apply at once

/// A stand-in graft that keeps what each `--set-settings` writes, one file
/// per setting, and answers `--settings` from those files: what a later read
/// of config.yaml would say. Every run's argv goes to argv.txt. While `hold`
/// is on, a write waits before it writes; while `refuse` is on, a write fails
/// with exit 2 and "error: config.yaml is read-only" on stderr, writing
/// nothing; while `holdChecks` is on, `--check` waits before it answers.
/// While `checksReportDefaultDevice` is on, `--check` answers one row,
/// "default device", whose detail is the default device it read as it
/// started. Each write's and each check's process id goes to writepids.txt
/// and checkpids.txt. `--devices` lists iPhone 15 Pro, iPad mini and the Apple
/// TV Living Room, counting each listing in scans.txt. Nothing reaches a
/// real config: the script is the only `graft` these stores run.
struct SettingsStandIn {
    static let phone = "0000XXXX-XXXXXXXXXXXXXX01"
    static let pad = "0000XXXX-XXXXXXXXXXXXXX02"
    static let tv = "0000XXXX-XXXXXXXXXXXXXX0A"
    static let refusal = "config.yaml is read-only"
    /// What the app shows for `refusal`: the CLI text as a sentence.
    static let shownRefusal = "config.yaml is read-only."
    static let cert = "/signing/dev.p12"
    static let profile = "/signing/dev.mobileprovision"
    static let team = "ABCDE12345"
    static let tvosProfile = "/profiles/example-tvos.mobileprovision"

    let runner: CLIRunner
    let dir: URL

    /// `keep` is the saved Archived builds kept, nil for one the CLI can't
    /// read; `device` and `tv` the saved defaults, nil for Ask each time.
    init(test: XCTestCase, device: String? = nil, keep: Int? = 3, tv: String? = nil) throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "settings_at_once_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let made = dir
        test.addTeardownBlock { try? FileManager.default.removeItem(at: made) }
        func json(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
        let values = [
            "device": json(device), "keep": keep.map(String.init) ?? "null",
            "cert": json(Self.cert), "profile": json(Self.profile), "team": json(Self.team),
            "tv": json(tv), "tvprofile": json(Self.tvosProfile),
        ]
        for (name, value) in values {
            try value.write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
        }
        let phone = #"{"type":"device","udid":"\#(Self.phone)","name":"iPhone 15 Pro","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","device_class":"iphone","reachable":true,"developer_mode":true}"#
        let pad = #"{"type":"device","udid":"\#(Self.pad)","name":"iPad mini","model":"iPad14,1","ios_version":"27.0","connection_type":"USB","device_class":"ipad","reachable":true,"developer_mode":true}"#
        let tvLine = #"{"type":"device","udid":"\#(Self.tv)","name":"Living Room","model":"AppleTV14,1","ios_version":null,"os_version":"27.0","connection_type":"Network","device_class":"appletv","reachable":true,"developer_mode":true}"#
        let script = dir.appending(path: "graft.sh")
        try #"""
        #!/bin/sh
        d='\#(dir.path)'
        printf '%s\n' "$*" >> "$d/argv.txt"
        settings() {
          printf '{"type":"settings","default_device_udid":%s,"archive_keep":%s,"signing_cert":%s,"signing_profile":%s,"signing_team_id":%s,"default_tv_udid":%s,"signing_tvos_profile":%s}\n' \
            "$(cat "$d/device")" "$(cat "$d/keep")" "$(cat "$d/cert")" "$(cat "$d/profile")" \
            "$(cat "$d/team")" "$(cat "$d/tv")" "$(cat "$d/tvprofile")"
        }
        case " $* " in
          *" --set-settings "*)
            printf '%s\n' "$$" >> "$d/writepids.txt"
            while [ -e "$d/hold" ]; do sleep 0.05; done
            if [ -e "$d/refuse" ]; then
              printf 'error: %s\n' "$(cat "$d/refuse")" >&2
              exit 2
            fi
            changed=''; prev=''
            for arg in "$@"; do
              key=''
              case "$prev" in
                --default-device) key=device; field=default_device_udid ;;
                --archive-keep) key=keep; field=archive_keep ;;
                --signing-cert) key=cert; field=signing_cert ;;
                --signing-profile) key=profile; field=signing_profile ;;
                --signing-team-id) key=team; field=signing_team_id ;;
                --default-tv) key=tv; field=default_tv_udid ;;
                --signing-tvos-profile) key=tvprofile; field=signing_tvos_profile ;;
              esac
              if [ -n "$key" ]; then
                if [ "$key" = keep ]; then printf '%s' "$arg" > "$d/$key"
                elif [ -z "$arg" ]; then printf 'null' > "$d/$key"
                else printf '"%s"' "$arg" > "$d/$key"; fi
                changed="$changed\"$field\","
              fi
              prev="$arg"
            done
            printf '{"type":"settings-updated","changed":[%s]}\n' "${changed%,}"
            settings ;;
          *" --settings "*) settings ;;
          *" --check "*)
            printf '%s\n' "$$" >> "$d/checkpids.txt"
            device=$(cat "$d/device")
            while [ -e "$d/checkhold" ]; do sleep 0.05; done
            if [ -e "$d/checkrows" ]; then
              printf '{"type":"preflight-check","name":"default device","ok":true,"detail":%s}\n' "$device"
            fi ;;
          *" --devices "*)
            printf 'scan\n' >> "$d/scans.txt"
            printf '%s\n' '\#(phone)' '\#(pad)' '\#(tvLine)' '{"type":"devices-end","count":3,"failed":0}' ;;
        esac
        exit 0
        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        runner = CLIRunner(executable: script)
    }

    private func lines(_ name: String) -> [String] {
        ((try? String(contentsOf: dir.appending(path: name), encoding: .utf8)) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
    }

    /// Every run's argv, oldest first.
    func argv() -> [String] { lines("argv.txt") }

    /// The `--set-settings` runs' argv, oldest first, each logged as its run
    /// starts (a held write is in it).
    func writes() -> [String] { argv().filter { $0.contains(CLIContract.Flag.setSettings) } }

    /// How many `--devices` listings have run.
    var scans: Int { lines("scans.txt").count }

    private func flag(_ name: String, _ on: Bool, _ contents: String = "") {
        let url = dir.appending(path: name)
        if on {
            try? contents.write(to: url, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Writes wait while this is on.
    func hold(_ on: Bool) { flag("hold", on) }

    /// Writes fail while this is on.
    func refuse(_ on: Bool) { flag("refuse", on, Self.refusal) }

    /// `--check` waits while this is on.
    func holdChecks(_ on: Bool) { flag("checkhold", on) }

    /// `--check` answers its "default device" row while this is on.
    func checksReportDefaultDevice(_ on: Bool) { flag("checkrows", on) }

    /// The "default device" row's name.
    static let deviceRow = "default device"

    /// The `--check` runs' argv, oldest first, each logged as it starts.
    func checks() -> [String] { argv().filter { $0.contains(CLIContract.Flag.check) } }

    /// The `--set-settings` runs' process ids, oldest first.
    func writePIDs() -> [pid_t] { lines("writepids.txt").compactMap { pid_t($0) } }

    /// The `--check` runs' process ids, oldest first.
    func checkPIDs() -> [pid_t] { lines("checkpids.txt").compactMap { pid_t($0) } }

    /// Whether the process `pid` still runs: signal 0 sends nothing, and
    /// only asks.
    static func runs(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    /// What a fresh `--settings` reads: what's on "disk".
    @MainActor
    func reread() async throws -> SettingsRecord? {
        try await SettingsStore(runner: runner).loadSettings()
    }
}

/// Default device, Archived builds kept and Default Apple TV write the
/// moment they change (D§6.3), through the call their Save made, with no
/// Save; a failure says so in Save's words and the control shows what's
/// saved; a newer value lands after an older one in flight, never under it.
@MainActor
final class SettingsAtOnceTests: XCTestCase {
    typealias AtOnce = SettingsStore.AtOnce

    /// Each setting: a value to write, the argv Save sent for it, and how a
    /// read reports it.
    private static let cases: [(value: AtOnce, argv: String, read: (SettingsRecord?) -> AtOnce?)] = [
        (.defaultDevice(SettingsStandIn.pad),
         "--json --set-settings --default-device \(SettingsStandIn.pad)",
         { $0.map { .defaultDevice($0.defaultDeviceUDID ?? "") } }),
        (.archiveKeep(5), "--json --set-settings --archive-keep 5",
         { $0?.archiveKeep.map(AtOnce.archiveKeep) }),
        (.defaultTV(SettingsStandIn.tv),
         "--json --set-settings --default-tv \(SettingsStandIn.tv)",
         { $0.map { .defaultTV($0.defaultTVUDID ?? "") } }),
    ]

    /// Whether a task's call has come back.
    private final class Returned: @unchecked Sendable {
        var yes = false
    }

    private func store(_ cli: SettingsStandIn) async throws -> SettingsStore {
        let store = SettingsStore(runner: cli.runner)
        store.announce = { _ in }
        _ = try await store.loadSettings()
        store.reseedDraftIfIdle()
        return store
    }

    /// Wait, off the main actor's back, until `condition` holds or 5 s pass.
    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// The flags `updateSettings` sends are the CLI's own: the argv below
    /// spells them out.
    func test_the_flags_are_the_contracts() {
        XCTAssertEqual(CLIContract.Flag.defaultDevice, "--default-device")
        XCTAssertEqual(CLIContract.Flag.archiveKeep, "--archive-keep")
        XCTAssertEqual(CLIContract.Flag.defaultTV, "--default-tv")
    }

    func test_each_setting_is_written_at_once_by_the_call_its_save_made() async throws {
        for (value, argv, read) in Self.cases {
            let cli = try SettingsStandIn(test: self)
            let store = try await store(cli)

            await store.apply(value)

            XCTAssertEqual(cli.writes(), [argv], "\(value): one write, the one Save sent, with no Save")
            XCTAssertEqual(read(store.settings), value, "\(value): the store reads the write back")
            XCTAssertEqual(store.shown(value.key), value, "\(value): the control shows it")
            XCTAssertNil(store.wanted[value.key], "\(value): nothing left to write")
            XCTAssertNil(store.atOnceFailure[value.key])
            let saved = try await cli.reread()
            XCTAssertEqual(read(saved), value, "\(value): a fresh read has it: it's saved")
            // As Save did: the checks run once the write has landed.
            let all = cli.argv()
            let write = all.firstIndex(of: argv) ?? .max
            XCTAssertTrue(all.indices.contains { $0 > write && all[$0].contains(CLIContract.Flag.check) },
                          "\(value): no checks after the write: \(all)")
            XCTAssertFalse(store.isApplying)
        }
    }

    /// Ask each time is a value of its own: "" writes the default away.
    func test_ask_each_time_is_written_as_no_default() async throws {
        let cli = try SettingsStandIn(test: self, device: SettingsStandIn.pad, tv: SettingsStandIn.tv)
        let store = try await store(cli)
        XCTAssertEqual(store.shownDefaultDevice, SettingsStandIn.pad, "premise: a default is saved")

        await store.apply(.defaultDevice(""))
        await store.apply(.defaultTV(""))

        XCTAssertEqual(cli.writes(), ["--json --set-settings --default-device ", "--json --set-settings --default-tv "])
        let saved = try await cli.reread()
        XCTAssertNil(saved?.defaultDeviceUDID)
        XCTAssertNil(saved?.defaultTVUDID)
        XCTAssertEqual(store.shownDefaultDevice, "")
        XCTAssertEqual(store.shownDefaultTV, "")
    }

    /// Choosing what's saved writes nothing, and runs no checks.
    func test_the_saved_value_writes_nothing() async throws {
        let cli = try SettingsStandIn(test: self, device: SettingsStandIn.pad)
        let store = try await store(cli)
        let before = cli.argv().count

        await store.apply(.archiveKeep(3))
        await store.apply(.defaultDevice(SettingsStandIn.pad))

        XCTAssertEqual(cli.argv().count, before, "\(cli.argv())")
        XCTAssertTrue(store.wanted.isEmpty)
    }

    /// A refused write says why in the words Save's failure used, and the
    /// control goes back to the saved value: it doesn't pretend the change
    /// landed. The next change clears the line.
    func test_a_refused_write_says_what_save_said_and_shows_the_saved_value() async throws {
        for (value, _, read) in Self.cases {
            let cli = try SettingsStandIn(test: self)
            let store = try await store(cli)
            let before = store.shown(value.key)
            cli.refuse(true)
            // Save's words for the same refusal, from a typed field's Save.
            store.draft.edited.signingTeamId = "TEAM9"
            await store.saveDraft(.signing)
            let saveSaid = try XCTUnwrap(store.saveFailure[.signing], "premise: Save reports the refusal")
            XCTAssertNil(store.lastError, "a Save's refusal raised the alert")
            store.revertDraft(.signing)

            await store.apply(value)

            XCTAssertEqual(store.atOnceFailure[value.key], saveSaid, "\(value)")
            XCTAssertEqual(saveSaid, SettingsStandIn.shownRefusal, "the CLI's own words")
            XCTAssertNil(store.lastError, "\(value): an alert over the page as well as the line")
            XCTAssertEqual(store.shown(value.key), before, "\(value): the control kept a value that isn't saved")
            XCTAssertNil(store.wanted[value.key])
            let saved = try await cli.reread()
            XCTAssertEqual(read(saved), before, "\(value): premise: nothing was written")

            cli.refuse(false)
            store.change(before)
            XCTAssertNil(store.atOnceFailure[value.key], "\(value): the next change keeps the old failure")
        }
    }

    /// The stand-in holds the first write. A newer value, chosen while it
    /// runs, shows at once and is written after it: the newer value is what's
    /// saved, never the older.
    func test_a_newer_value_supersedes_one_in_flight() async throws {
        let newer: [AtOnce] = [.defaultDevice(SettingsStandIn.phone), .archiveKeep(9), .defaultTV("")]
        for ((older, olderArgv, read), newer) in zip(Self.cases, newer) {
            let cli = try SettingsStandIn(test: self)
            let store = try await store(cli)
            cli.hold(true)
            let first = Task { await store.apply(older) }
            try await eventually { cli.writes().count == 1 }
            XCTAssertEqual(cli.writes(), [olderArgv], "\(older): premise: the first write is held")

            // As the control does: change, then write. While a write runs,
            // the write call returns at once, and the running one writes the
            // newer value after its own. In a task, so a write call that
            // waited would fail here rather than hold the test.
            store.change(newer)
            let returned = Returned()
            let second = Task {
                await store.writeWanted()
                returned.yes = true
            }
            try await eventually { returned.yes }

            XCTAssertTrue(returned.yes, "\(older): the write call waited behind the held write")
            XCTAssertEqual(store.shown(newer.key), newer, "\(older): the control doesn't show the newer value")
            XCTAssertTrue(store.isApplying, "\(older): premise: the first write is still held")
            XCTAssertEqual(cli.writes().count, 1, "\(older): a second write ran beside the held one")
            cli.hold(false)
            await first.value
            await second.value

            XCTAssertEqual(cli.writes().count, 2, "\(older): \(cli.writes())")
            XCTAssertEqual(cli.writes().first, olderArgv)
            XCTAssertEqual(read(store.settings), newer, "\(older): the older value is what the store has")
            XCTAssertEqual(store.shown(newer.key), newer)
            let saved = try await cli.reread()
            XCTAssertEqual(read(saved), newer, "\(older): the older value is what's saved")
            XCTAssertNil(store.atOnceFailure[newer.key])
        }
    }

    /// Steps that come while a write is held are written once, at the last.
    /// Going back to the saved value while a write runs writes it back.
    func test_steps_during_a_write_land_their_last_value() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        cli.hold(true)
        let first = Task { await store.apply(.archiveKeep(4)) }
        try await eventually { cli.writes().count == 1 }
        for keep in [5, 6, 7] { store.change(.archiveKeep(keep)) }
        XCTAssertEqual(store.shownArchiveKeep, 7)
        cli.hold(false)
        await first.value
        XCTAssertEqual(cli.writes(), ["--json --set-settings --archive-keep 4", "--json --set-settings --archive-keep 7"])
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.archiveKeep, 7)

        cli.hold(true)
        let again = Task { await store.apply(.archiveKeep(8)) }
        try await eventually { cli.writes().count == 3 }
        store.change(.archiveKeep(7))
        cli.hold(false)
        await again.value
        XCTAssertEqual(cli.writes().suffix(2), ["--json --set-settings --archive-keep 8",
                                                "--json --set-settings --archive-keep 7"])
        let back = try await cli.reread()
        XCTAssertEqual(back?.archiveKeep, 7, "the step back to the saved value didn't land")
    }

    /// An Archived builds kept the CLI can't read shows the default, and a
    /// step replaces it.
    func test_an_unreadable_count_shows_the_default_and_a_step_replaces_it() async throws {
        let cli = try SettingsStandIn(test: self, keep: nil)
        let store = try await store(cli)
        XCTAssertEqual(store.shownArchiveKeep, SettingsStore.defaultArchiveKeep)
        XCTAssertFalse(store.draft.hasChanges, "nothing pending in the draft")

        await store.apply(.archiveKeep(SettingsStore.defaultArchiveKeep + 1))

        let saved = try await cli.reread()
        XCTAssertEqual(saved?.archiveKeep, SettingsStore.defaultArchiveKeep + 1)
    }

    /// A step made while the checks that end a write run is written then and
    /// there, through the stepper's own binding, and the checks run again
    /// once it lands, so their rows end on it. The checks are held until
    /// after the step has landed: a `--check` that never answered would
    /// hold nothing unwritten.
    func test_a_step_while_the_checks_run_is_written() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let keep = SettingsView.appliedAtOnce(store, devices, shown: { store.shownArchiveKeep },
                                              as: { .archiveKeep($0) })
        cli.holdChecks(true)
        addTeardownBlock { cli.holdChecks(false) }

        keep.wrappedValue = 4
        try await eventually { cli.checks().count == 1 }
        XCTAssertEqual(cli.writes(), ["--json --set-settings --archive-keep 4"], "premise: the first step's write")
        XCTAssertEqual(cli.checks().count, 1, "premise: its checks are running")
        keep.wrappedValue = 5
        try await eventually { cli.writes().count == 2 }

        XCTAssertEqual(cli.writes(), ["--json --set-settings --archive-keep 4", "--json --set-settings --archive-keep 5"],
                       "the step made while the checks ran wasn't written")
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.archiveKeep, 5, "the stepper shows 5 and config.yaml doesn't have it")
        XCTAssertEqual(store.shownArchiveKeep, 5)
        cli.holdChecks(false)
        try await eventually { !store.isRunning && cli.checks().count >= 2 }
        let all = cli.argv()
        let lastWrite = all.lastIndex { $0.contains(CLIContract.Flag.setSettings) } ?? .max
        XCTAssertTrue(all.indices.contains { $0 > lastWrite && all[$0].contains(CLIContract.Flag.check) },
                      "no checks after the last write: \(all)")
        XCTAssertTrue(store.wanted.isEmpty, "\(store.wanted)")
    }

    /// A Default device pick made while a step's checks run is written then
    /// and there, through the picker's own binding, and the device list is
    /// read again for it.
    func test_a_pick_while_the_checks_run_is_written_and_rescans() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        XCTAssertEqual(cli.scans, 1, "premise: one listing")
        let keep = SettingsView.appliedAtOnce(store, devices, shown: { store.shownArchiveKeep },
                                              as: { .archiveKeep($0) })
        let device = SettingsView.appliedAtOnce(store, devices, shown: { store.shownDefaultDevice },
                                                as: { .defaultDevice($0) })
        cli.holdChecks(true)
        addTeardownBlock { cli.holdChecks(false) }

        keep.wrappedValue = 4
        try await eventually { cli.checks().count == 1 }
        device.wrappedValue = SettingsStandIn.pad
        try await eventually { cli.writes().count == 2 && cli.scans == 2 }

        XCTAssertEqual(cli.writes().last, "--json --set-settings --default-device \(SettingsStandIn.pad)",
                       "the pick made while the checks ran wasn't written")
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.defaultDeviceUDID, SettingsStandIn.pad)
        XCTAssertEqual(cli.scans, 2, "the device list wasn't read again for the new default")
        cli.holdChecks(false)
        try await eventually { !store.isRunning && cli.checks().count >= 2 }
        XCTAssertEqual(store.shownDefaultDevice, SettingsStandIn.pad)
        XCTAssertTrue(store.wanted.isEmpty, "\(store.wanted)")
    }

    /// A `--check` that never answers holds no change unwritten: with the
    /// first write's checks held for the whole test, each later change of
    /// each setting is still written, and a fresh read has them all.
    func test_a_check_that_never_answers_holds_no_change_unwritten() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        cli.holdChecks(true)
        addTeardownBlock { cli.holdChecks(false) }
        let first = Task { await store.apply(.archiveKeep(4)) }
        try await eventually { cli.checks().count == 1 }

        for value in [AtOnce.archiveKeep(6), .defaultDevice(SettingsStandIn.pad), .defaultTV(SettingsStandIn.tv)] {
            store.change(value)
            let next = Task { await store.writeWanted() }
            try await eventually { store.wanted[value.key] == nil }
            XCTAssertNil(store.wanted[value.key], "\(value) is shown and not written")
            next.cancel()
        }

        let saved = try await cli.reread()
        XCTAssertEqual(saved?.archiveKeep, 6)
        XCTAssertEqual(saved?.defaultDeviceUDID, SettingsStandIn.pad)
        XCTAssertEqual(saved?.defaultTVUDID, SettingsStandIn.tv)
        XCTAssertEqual(cli.writes().count, 4, "\(cli.writes())")
        cli.holdChecks(false)
        await first.value
    }

    // MARK: The time limit

    /// The limit in these tests, and the line a write stopped at it shows.
    private static let shortLimit: Duration = .seconds(1)
    private static let stoppedLine = "The save ran past 1 second, so Graft stopped it."

    /// The line's words, at the real limit and at a test's.
    func test_a_stopped_write_says_it_ran_past_its_time_limit() {
        XCTAssertEqual(SettingsStore(runner: accountTestShell).timeLimit, .seconds(30))
        XCTAssertEqual(SettingsStore.timedOutLine(.seconds(30)), "The save ran past 30 seconds, so Graft stopped it.")
        XCTAssertEqual(SettingsStore.timedOutLine(Self.shortLimit), Self.stoppedLine)
        XCTAssertEqual(SettingsStore.TimedOut(limit: .seconds(30)).localizedDescription,
                       SettingsStore.timedOutLine(.seconds(30)))
    }

    /// A Default device pick, Archived builds kept step or Default Apple TV
    /// pick whose write never answers is stopped at the limit: its CLI is
    /// gone, the line under its control says so, the control shows what's
    /// saved, and the write queued behind it, a typed Save here, then runs
    /// and lands.
    func test_a_held_write_is_stopped_at_the_time_limit_and_the_next_write_lands() async throws {
        for (value, _, read) in Self.cases {
            let cli = try SettingsStandIn(test: self)
            let store = try await store(cli)
            store.timeLimit = Self.shortLimit
            let before = store.shown(value.key)
            cli.hold(true)
            addTeardownBlock { cli.hold(false) }
            let started = Date()
            let first = Task { await store.apply(value) }
            try await eventually { cli.writes().count == 1 }
            let pid = try XCTUnwrap(cli.writePIDs().first, "\(value): premise: the held write's process")
            store.draft.edited.signingTeamId = "TEAM9"
            let save = Task { await store.saveDraft(.signing) }

            try await eventually { store.atOnceFailure[value.key] != nil }
            let waited = Date().timeIntervalSince(started)
            XCTAssertEqual(store.atOnceFailure[value.key], Self.stoppedLine, "\(value): the line under its control")
            XCTAssertGreaterThanOrEqual(waited, 0.9, "\(value): stopped before its limit")
            XCTAssertLessThan(waited, 4, "\(value): stopped \(waited) s into a 1 s limit")
            XCTAssertFalse(SettingsStandIn.runs(pid), "\(value): the held write's CLI still runs")
            XCTAssertEqual(store.shown(value.key), before, "\(value): the control kept a value that isn't saved")
            XCTAssertNil(store.lastError, "\(value): an alert as well as the line")
            try await eventually { cli.writes().count == 2 }
            XCTAssertEqual(cli.writes().count, 2, "\(value): the Save behind it never started: \(cli.writes())")
            cli.hold(false)
            await save.value
            await first.value

            XCTAssertNil(store.saveFailure[.signing], "\(value): the Save behind it failed")
            let saved = try await cli.reread()
            XCTAssertEqual(saved?.signingTeamId, "TEAM9", "\(value): the Save behind it didn't land")
            XCTAssertEqual(read(saved), before, "\(value): premise: the stopped write wrote nothing")
        }
    }

    /// A typed Save whose write never answers is stopped at the limit: its
    /// CLI is gone, the line under its pair says so, the fields keep what
    /// was typed, and a pick queued behind it then lands.
    func test_a_held_save_is_stopped_at_the_time_limit_and_the_next_write_lands() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        store.timeLimit = Self.shortLimit
        cli.hold(true)
        addTeardownBlock { cli.hold(false) }
        store.draft.edited.signingTeamId = "TEAM9"
        let started = Date()
        let save = Task { await store.saveDraft(.signing) }
        try await eventually { cli.writes().count == 1 }
        let pid = try XCTUnwrap(cli.writePIDs().first, "premise: the held write's process")
        store.change(.defaultDevice(SettingsStandIn.pad))
        let pick = Task { await store.writeWanted() }

        try await eventually { store.saveFailure[.signing] != nil }
        let waited = Date().timeIntervalSince(started)
        XCTAssertEqual(store.saveFailure[.signing], Self.stoppedLine, "the line under its pair")
        XCTAssertGreaterThanOrEqual(waited, 0.9, "stopped before its limit")
        XCTAssertLessThan(waited, 4, "stopped \(waited) s into a 1 s limit")
        XCTAssertFalse(SettingsStandIn.runs(pid), "the held Save's CLI still runs")
        XCTAssertEqual(store.draft.edited.signingTeamId, "TEAM9", "the draft wasn't kept")
        XCTAssertNil(store.lastError, "an alert as well as the line")
        try await eventually { cli.writes().count == 2 }
        XCTAssertEqual(cli.writes().count, 2, "the pick behind it never started: \(cli.writes())")
        cli.hold(false)
        await pick.value
        await save.value

        let saved = try await cli.reread()
        XCTAssertEqual(saved?.defaultDeviceUDID, SettingsStandIn.pad, "the pick behind it didn't land")
        XCTAssertEqual(saved?.signingTeamId, SettingsStandIn.team, "premise: the stopped Save wrote nothing")
        XCTAssertNil(store.atOnceFailure[.defaultDevice])
    }

    /// A `--check` that never answers, ending a Default device pick's
    /// write, is stopped at the limit and fails as those checks do, with no
    /// alert: its CLI is gone and the checks aren't running. The pick's own
    /// call then returns and reads the device list again for the new
    /// default, and the next write runs its own checks, which never answer
    /// either and are stopped the same way.
    func test_a_held_check_is_stopped_at_the_time_limit_and_the_next_write_gets_its_checks() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        store.timeLimit = Self.shortLimit
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        XCTAssertEqual(cli.scans, 1, "premise: one listing")
        cli.holdChecks(true)
        addTeardownBlock { cli.holdChecks(false) }
        let returned = Returned()
        let started = Date()
        store.change(.defaultDevice(SettingsStandIn.pad))
        let pick = Task {
            await SettingsView.writeAndRescanIfDefaultMoved(store, devices)
            returned.yes = true
        }
        try await eventually { cli.checks().count == 1 }
        let pid = try XCTUnwrap(cli.checkPIDs().first, "premise: the held check's process")

        try await eventually { returned.yes }
        let waited = Date().timeIntervalSince(started)
        XCTAssertTrue(returned.yes, "the pick's call is still held by its checks")
        XCTAssertGreaterThanOrEqual(waited, 0.9, "stopped before its limit")
        XCTAssertLessThan(waited, 4, "stopped \(waited) s into a 1 s limit")
        XCTAssertFalse(store.isRunning, "the checks still run")
        XCTAssertFalse(SettingsStandIn.runs(pid), "the held check's CLI still runs")
        XCTAssertEqual(cli.scans, 2, "the pick's own rescan never ran")
        XCTAssertNil(store.lastError, "a stopped check raised the alert")

        await store.apply(.archiveKeep(5))
        XCTAssertEqual(cli.writes().last, "--json --set-settings --archive-keep 5", "premise: the next write")
        XCTAssertEqual(cli.checks().count, 2, "the next write's checks didn't run: \(cli.argv())")
        XCTAssertFalse(store.isRunning, "the next write's checks still run")
        cli.holdChecks(false)
        await pick.value
    }

    /// Steps made while a write's checks run are each written then and
    /// there, and the checks run once more after the last: twice in all for
    /// four steps, never once per step.
    func test_fast_steps_run_the_checks_once_after_the_last_write_not_after_each() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        let devices = DevicesStore(runner: cli.runner)
        devices.announce = { _ in }
        _ = try await devices.load()
        let keep = SettingsView.appliedAtOnce(store, devices, shown: { store.shownArchiveKeep },
                                              as: { .archiveKeep($0) })
        cli.holdChecks(true)
        addTeardownBlock { cli.holdChecks(false) }

        keep.wrappedValue = 4
        try await eventually { cli.checks().count == 1 }
        for step in 5...7 {
            keep.wrappedValue = step
            try await eventually { cli.writes().count == step - 3 }
        }
        XCTAssertEqual(cli.writes().count, 4, "premise: each step written: \(cli.writes())")
        XCTAssertEqual(cli.checks().count, 1, "a step ran the checks beside the held ones: \(cli.argv())")
        cli.holdChecks(false)
        try await eventually { !store.isRunning && cli.checks().count >= 2 }
        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertEqual(cli.checks().count, 2, "the checks ran \(cli.checks().count) times for four steps")
        let all = cli.argv()
        let lastWrite = all.lastIndex { $0.contains(CLIContract.Flag.setSettings) } ?? .max
        XCTAssertTrue(all.indices.contains { $0 > lastWrite && all[$0].contains(CLIContract.Flag.check) },
                      "no checks after the last write: \(all)")
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.archiveKeep, 7)
    }

    // MARK: A write during any check

    /// A write that lands while any check runs gets its checks: Check
    /// again's, a typed Save's, or the launch check's, held here. Released,
    /// the checks run exactly once more, after that one ends, and the rows
    /// show the write: the default device it saved, which the held run read
    /// before it.
    func test_a_write_that_lands_during_any_check_gets_its_checks_once_more() async throws {
        let starters: [(name: String, start: @MainActor (SettingsStore) async -> Void)] = [
            ("Check again", { try? await $0.rerun() }),
            ("a typed Save's checks", { store in
                store.draft.edited.signingTeamId = "TEAM9"
                await store.saveDraft(.signing)
            }),
            ("the launch check", { try? await $0.runChecks() }),
        ]
        for (name, start) in starters {
            let cli = try SettingsStandIn(test: self)
            cli.checksReportDefaultDevice(true)
            let store = try await store(cli)
            cli.holdChecks(true)
            addTeardownBlock { cli.holdChecks(false) }
            let first = Task { await start(store) }
            try await eventually { cli.checks().count == 1 }
            XCTAssertTrue(store.isRunning, "\(name): premise: its checks are held")

            await store.apply(.defaultDevice(SettingsStandIn.pad))
            XCTAssertEqual(cli.writes().last, "--json --set-settings --default-device \(SettingsStandIn.pad)",
                           "\(name): premise: the write landed")
            XCTAssertEqual(cli.checks().count, 1, "\(name): premise: the write's own checks waited on the held ones")
            cli.holdChecks(false)
            await first.value
            try await Task.sleep(nanoseconds: 300_000_000)

            XCTAssertEqual(cli.checks().count, 2, "\(name): the checks didn't run exactly once more: \(cli.argv())")
            let all = cli.argv()
            let write = all.lastIndex { $0.contains(CLIContract.Flag.setSettings) } ?? .max
            XCTAssertTrue(all.indices.contains { $0 > write && all[$0].contains(CLIContract.Flag.check) },
                          "\(name): no checks after the write: \(all)")
            let row = store.checks.first { $0.name == SettingsStandIn.deviceRow }
            XCTAssertEqual(row?.detail, SettingsStandIn.pad, "\(name): the rows don't show the write")
            XCTAssertFalse(store.isRunning, "\(name)")
        }
    }

    /// A setting saved by another path, Make … the default, clears its
    /// failure line.
    func test_a_save_by_another_path_clears_the_failure_line() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        cli.refuse(true)
        await store.apply(.defaultDevice(SettingsStandIn.pad))
        await store.apply(.defaultTV(SettingsStandIn.tv))
        XCTAssertNotNil(store.atOnceFailure[.defaultDevice], "premise: the pick was refused")
        XCTAssertNotNil(store.atOnceFailure[.defaultTV], "premise: the pick was refused")
        cli.refuse(false)

        try await store.makeDefaultDevice(SettingsStandIn.pad)
        try await store.makeDefaultTV(SettingsStandIn.tv)

        XCTAssertNil(store.atOnceFailure[.defaultDevice], "the line outlived Make … the default")
        XCTAssertNil(store.atOnceFailure[.defaultTV], "the line outlived Make … the default")
        XCTAssertEqual(store.shownDefaultDevice, SettingsStandIn.pad)
    }

    /// A refused typed Save says why for its own group, in the CLI's words,
    /// with no alert, and keeps the draft. The group's next edit, Revert or
    /// Save clears it; another group's line stays.
    func test_a_refused_save_says_why_for_its_group_until_the_next_edit_revert_or_save() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        cli.refuse(true)
        store.draft.edited.signingTeamId = "TEAM9"
        store.draft.edited.signingTvosProfile = "/profiles/other-tvos.mobileprovision"
        await store.saveDraft(.signing)
        await store.saveDraft(.appleTV)

        XCTAssertEqual(store.saveFailure[.signing], SettingsStandIn.shownRefusal)
        XCTAssertEqual(store.saveFailure[.appleTV], SettingsStandIn.shownRefusal)
        XCTAssertNil(store.lastError, "a Save's refusal raised the alert")
        XCTAssertEqual(store.draft.edited.signingTeamId, "TEAM9", "the draft wasn't kept")
        XCTAssertTrue(store.draft.hasChanges(in: .signing), "Save isn't enabled to try again")

        store.draft.edited.signingTeamId = "TEAM8"
        XCTAssertNil(store.saveFailure[.signing], "an edit kept the line")
        XCTAssertEqual(store.saveFailure[.appleTV], SettingsStandIn.shownRefusal, "another group's edit cleared its line")
        store.revertDraft(.appleTV)
        XCTAssertNil(store.saveFailure[.appleTV], "Revert kept the line")

        await store.saveDraft(.signing)
        XCTAssertNotNil(store.saveFailure[.signing], "premise: refused again")
        cli.refuse(false)
        await store.saveDraft(.signing)
        XCTAssertNil(store.saveFailure[.signing], "a Save that landed kept the line")
        let saved = try await cli.reread()
        XCTAssertEqual(saved?.signingTeamId, "TEAM8")
    }

    /// A write that lands from a CLI too old to answer with the settings,
    /// whose read back then fails, says so as Save does, under the control.
    func test_a_write_whose_read_back_fails_says_it_was_saved() async throws {
        let state = FileManager.default.temporaryDirectory.appending(path: "at_once_reread_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: state) }
        let settings = #"{"type":"settings","default_device_udid":null,"archive_keep":3,"signing_cert":"/c.p12","signing_profile":"/p.mp","signing_team_id":"TEAM1"}"#
        let cli = try ScriptCLI("""
            case " $* " in
              *" --set-settings "*) printf '%s\\n' '{"type":"settings-updated","changed":["archive_keep"]}' ;;
              *" --settings "*)
                [ -e '\(state.path)/read' ] && exit 1
                : > '\(state.path)/read'
                printf '%s\\n' '\(settings)' ;;
            esac
            exit 0
            """, test: self)
        let store = SettingsStore(runner: cli.runner)
        _ = try await store.loadSettings()

        await store.apply(.archiveKeep(5))

        let said = try XCTUnwrap(store.atOnceFailure[.archiveKeep], "the failed read back said nothing")
        XCTAssertTrue(said.hasPrefix(SettingsStore.savedButUnreadPrefix), said)
        XCTAssertEqual(SettingsStore.savedButUnreadPrefix, "Saved, but couldn't re-read your settings: ")
        XCTAssertNil(store.wanted[.archiveKeep])
    }

    /// Every `--set-settings` runs on its own, in the order asked: a typed
    /// field's Save waits for a held write of the stepper, then runs.
    func test_writes_run_one_at_a_time_in_order() async throws {
        let cli = try SettingsStandIn(test: self)
        let store = try await store(cli)
        cli.hold(true)
        let step = Task { await store.apply(.archiveKeep(4)) }
        try await eventually { cli.writes().count == 1 }
        store.draft.edited.signingTeamId = "TEAM9"
        let save = Task { await store.saveDraft(.signing) }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(cli.writes().count, 1, "the Save's write started beside the held one: \(cli.writes())")
        cli.hold(false)
        await step.value
        await save.value
        XCTAssertEqual(cli.writes(), ["--json --set-settings --archive-keep 4",
                                      "--json --set-settings --signing-team-id TEAM9"])
        XCTAssertEqual(store.settings?.archiveKeep, 4)
        XCTAssertEqual(store.settings?.signingTeamId, "TEAM9")
    }
}
