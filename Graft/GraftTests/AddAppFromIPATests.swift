import SwiftUI
import XCTest
@testable import Graft

/// Add App's From IPA: `--inspect-ipa`'s answer, the reading, and what Add sends.
@MainActor
final class AddAppFromIPATests: XCTestCase {
    private typealias Flag = CLIContract.Flag

    func test_an_ipa_info_line_decodes_every_field() throws {
        let line = #"{"type":"ipa-info","ok":true,"path":"/Users/x/Downloads/Example.ipa","filename":"Example.ipa","size_bytes":312456789,"bundle_id":"com.example.app","version":"21.16.2","display_name":"Example","name_source":"display_name","suggested_name":"example","minimum_ios":"16.0","device_family":["iphone","ipad"],"encrypted":false,"decrypt_ready":null,"configured_as":null,"bundle_id_case_differs":false,"builds_from_instead":null}"#
        guard case let .ipaInfo(record) = try BuildEvent.decode(line: line) else {
            return XCTFail("not decoded as ipa-info")
        }
        XCTAssertEqual(record, IPAInfoRecord(
            ok: true, path: "/Users/x/Downloads/Example.ipa", filename: "Example.ipa",
            sizeBytes: 312_456_789, bundleId: "com.example.app", version: "21.16.2",
            displayName: "Example", nameSource: "display_name", suggestedName: "example",
            minimumIOS: "16.0", deviceFamily: ["iphone", "ipad"], encrypted: false,
            bundleIdCaseDiffers: false
        ))
        XCTAssertTrue(record.isUsable)
        XCTAssertFalse(record.namedByBundleID)
    }

    func test_every_reason_the_cli_gives_decodes_to_its_own_case() {
        let pairs: [(String, IPAInfoReason)] = [
            (CLIContract.IPAUnusable.missing, .missing), (CLIContract.IPAUnusable.notAllowed, .notAllowed),
            (CLIContract.IPAUnusable.notIPA, .notIPA), (CLIContract.IPAUnusable.damaged, .damaged),
            (CLIContract.IPAUnusable.noApp, .noApp), (CLIContract.IPAUnusable.badInfo, .badInfo),
            (CLIContract.IPAUnusable.unsafeLinks, .unsafeLinks), (CLIContract.IPAUnusable.badLayout, .badLayout),
        ]
        for (wire, reason) in pairs { XCTAssertEqual(IPAInfoReason(wire: wire), reason, wire) }
    }

    func test_a_refusal_decodes_its_reason_and_a_later_one_reads_unknown() throws {
        let refused = #"{"type":"ipa-info","ok":false,"path":"/Users/x/Example.zip","filename":"Example.zip","reason":"not-ipa","message":"Example.zip isn't an IPA"}"#
        guard case let .ipaInfo(known) = try BuildEvent.decode(line: refused) else { return XCTFail() }
        XCTAssertEqual(known.reason, .notIPA)
        XCTAssertFalse(known.isUsable)
        let later = refused.replacingOccurrences(of: "not-ipa", with: "too-new")
        guard case let .ipaInfo(unknown) = try BuildEvent.decode(line: later) else { return XCTFail() }
        XCTAssertEqual(unknown.reason, .unknown)
    }

    // MARK: - A stand-in CLI

    /// A stand-in `graft`. Each run's argv goes to `capture`, one argument a
    /// line, then `--end--`.
    /// - `--inspect-ipa`: when its path has "slow" in it, sleeps 2 s first,
    ///   then writes `slowFinished`. A read that was stopped never writes it.
    ///   Then prints `inspect` when there is one, `inspectStderr` on stderr,
    ///   and exits `inspectExit`.
    /// - `--add-app-manual`: an `app-added` naming `added`.
    /// - `--provide-ipa`: an `ipa-provided` for the `--app` it was given, then,
    ///   with `--hold`, an `appstore-hold`. Its `builds_from_instead` is
    ///   `providedInstead`, and null with `--hold`, as the CLI's is. With
    ///   `refuseUnverifiedOnce`, the first one without `--allow-unverified` is
    ///   refused as unverified instead (exit 20).
    struct Stub {
        let runner: CLIRunner
        let capture: URL
        let slowFinished: URL

        var runs: [[String]] {
            let text = (try? String(contentsOf: capture, encoding: .utf8)) ?? ""
            return text.components(separatedBy: "--end--\n")
                .map { $0.split(separator: "\n").map(String.init) }
                .filter { !$0.isEmpty }
        }
    }

    func stub(
        inspect: String? = nil, inspectExit: Int32 = 0, inspectStderr: String = "",
        added: String = "example", refuseUnverifiedOnce: Bool = false, providedPlatform: String? = nil,
        providedInstead: String? = nil
    ) throws -> Stub {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("graft-fromipa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let capture = dir.appendingPathComponent("argv.txt")
        let refused = dir.appendingPathComponent("refused-once")
        let slowFinished = dir.appendingPathComponent("slow-finished")
        let script = dir.appendingPathComponent("graft")
        let inspectLine = inspect.map { "printf '%s\\n' '\($0)'" } ?? "true"
        // `ipa-provided`'s platform (2.6), as the shell's printf writes it.
        let platformField = providedPlatform.map { ",\\\"platform\\\":\\\"\($0)\\\"" } ?? ""
        let instead = providedInstead.map { "'\"\($0)\"'" } ?? "null"
        try """
        #!/bin/sh
        for arg in "$@"; do printf '%s\\n' "$arg" >> '\(capture.path)'; done
        printf '%s\\n' '--end--' >> '\(capture.path)'
        app=""; prev=""
        for arg in "$@"; do [ "$prev" = "--app" ] && app="$arg"; prev="$arg"; done
        case " $* " in
          *" --inspect-ipa "*)
            case "$*" in *slow*) sleep 2; : > '\(slowFinished.path)' ;; esac
            \(inspectLine)
            printf '%s\\n' '\(inspectStderr)' >&2
            exit \(inspectExit) ;;
          *" --add-app-manual "*)
            printf '%s\\n' '{"type":"app-added","name":"\(added)","bundle_id":"com.example.app","display_name":"Example","delivery":"sideload"}' ;;
          *" --provide-ipa "*)
            if \(refuseUnverifiedOnce ? "true" : "false") && [ ! -e '\(refused.path)' ]; then
              case " $* " in
                *" --allow-unverified "*) ;;
                *) : > '\(refused.path)'
                   printf '%s\\n' "{\\"type\\":\\"appstore-refused\\",\\"app\\":\\"$app\\",\\"reason\\":\\"unverified\\"}"
                   exit 20 ;;
              esac
            fi
            instead=\(instead)
            case " $* " in *" --hold "*) instead=null ;; esac
            printf '%s\\n' "{\\"type\\":\\"ipa-provided\\",\\"app\\":\\"$app\\",\\"bundle_id\\":\\"com.example.app\\",\\"version\\":\\"21.16.2\\",\\"filename\\":\\"com.example.app_21.16.2.ipa\\",\\"path\\":\\"/c/com.example.app_21.16.2.ipa\\",\\"size_bytes\\":1,\\"builds_from_instead\\":$instead\(platformField)}"
            case " $* " in
              *" --hold "*) printf '%s\\n' "{\\"type\\":\\"appstore-hold\\",\\"app\\":\\"$app\\",\\"bundle_id\\":\\"com.example.app\\",\\"version\\":\\"21.16.2\\",\\"version_id\\":null,\\"previous\\":null}" ;;
            esac ;;
        esac
        exit 0
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return Stub(runner: CLIRunner(executable: script), capture: capture, slowFinished: slowFinished)
    }

    func waitUntilIdle(_ store: AppStoreStore, _ app: String) async {
        let deadline = Date().addingTimeInterval(10)
        while store.isBusy(app), Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    static let readLine = #"{"type":"ipa-info","ok":true,"path":"/Users/x/Downloads/Example.ipa","filename":"Example.ipa","size_bytes":312456789,"bundle_id":"com.example.app","version":"21.16.2","display_name":"Example","name_source":"display_name","suggested_name":"example","minimum_ios":"16.0","device_family":["iphone","ipad"],"encrypted":false}"#
    static let file = URL(fileURLWithPath: "/Users/x/Downloads/Example.ipa")
    static let slowFile = URL(fileURLWithPath: "/Users/x/Downloads/slow/Example.ipa")

    // MARK: - Reading

    func test_the_inspection_reads_each_shape() throws {
        func events(_ line: String) -> [BuildEvent] { [try! BuildEvent.decode(line: line)] }
        let refused = #"{"type":"ipa-info","ok":false,"path":"/Users/x/Example.zip","filename":"Example.zip","reason":"not-ipa","message":"x"}"#

        guard case let .read(record) = ConfigStore.inspection(exitCode: 0, events: events(Self.readLine), stderr: "") else {
            return XCTFail("a read")
        }
        XCTAssertEqual(record.suggestedName, "example")
        XCTAssertEqual(ConfigStore.inspection(exitCode: 14, events: events(refused), stderr: ""),
                       .unusable(.notIPA, message: "x"))
        XCTAssertEqual(ConfigStore.inspection(exitCode: CLIContract.Exit.configError, events: [],
                                              stderr: "Error: No such option: --inspect-ipa"), .olderCLI)
        if case .failed = ConfigStore.inspection(exitCode: 1, events: [], stderr: "error: boom") {} else {
            XCTFail("an exit 1 with no event is a failure, not an older CLI")
        }
        // Review S3: exit 2 is also every config problem. With Graft's own
        // `error:` line, it's a failure in Graft's words, not an older CLI.
        let configError = "error: config file not found: /Users/x/.config/graft/config.yaml\n  hint: open Graft.app"
        if case .failed = ConfigStore.inspection(exitCode: CLIContract.Exit.configError, events: [],
                                                  stderr: configError) {} else {
            XCTFail("a config error is no older CLI")
        }
    }

    func test_inspect_ipa_runs_the_verb_on_the_file_and_reads_the_answer() async throws {
        let cli = try stub(inspect: Self.readLine)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })

        let answer = await store.inspectIPA(at: Self.file)

        guard case .read = answer else { return XCTFail("\(answer)") }
        XCTAssertEqual(cli.runs, [[Flag.json, Flag.inspectIPA, Self.file.path]])
    }

    /// Both shapes: a CLI from before `--inspect-ipa` says so as a usage error.
    func test_a_cli_without_the_verb_reads_as_an_older_cli() async throws {
        let cli = try stub(inspectExit: 2, inspectStderr: "Error: No such option: --inspect-ipa")
        let store = ConfigStore(runner: cli.runner, notify: { _ in })

        let answer = await store.inspectIPA(at: Self.file)

        XCTAssertEqual(answer, .olderCLI)
    }

    /// The 2.6 hands-on's F2: only Click's "No such option" naming
    /// `--inspect-ipa` is a CLI from before the verb. Any other usage error is
    /// a failure in its own words: an IPA without read permission was Click's
    /// "Invalid value …", and the sheet fell back to Manual.
    func test_a_usage_error_other_than_the_missing_flag_is_no_older_cli() {
        let unreadable = """
        Usage: graft [OPTIONS] [APPS]... COMMAND [ARGS]...
        Try 'graft --help' for help.
        ╭─ Error ──────────────────────────────────────────────────────────────────────╮
        │ Invalid value for '--inspect-ipa': path '/Users/x/Downloads/Example.ipa' is  │
        │ not readable.                                                                │
        ╰──────────────────────────────────────────────────────────────────────────────╯
        """
        for stderr in [unreadable, "Error: No such option: --staged-ipas"] {
            let answer = ConfigStore.inspection(exitCode: CLIContract.Exit.configError, events: [], stderr: stderr)
            guard case .failed = answer else { return XCTFail("\(answer) for \(stderr)") }
        }
        // The flag itself is still an older CLI: boxed as Typer prints it, and
        // with Click's suggestion after it.
        let boxed = """
        ╭─ Error ──────────────────────────────────────────────────────────────────────╮
        │ No such option: --inspect-ipa Did you mean --install-to-mac?                 │
        ╰──────────────────────────────────────────────────────────────────────────────╯
        """
        XCTAssertEqual(ConfigStore.inspection(exitCode: CLIContract.Exit.configError, events: [], stderr: boxed),
                       .olderCLI)
    }

    /// The CLI's answer for an IPA without read permission (`not-allowed`,
    /// exit 14, now that Click leaves the file to Graft): the sheet shows the
    /// not-allowed line, not Manual.
    func test_an_unreadable_ipa_shows_the_not_allowed_line() async throws {
        let refused = #"{"type":"ipa-info","ok":false,"path":"/Users/x/Downloads/Example.ipa","filename":"Example.ipa","reason":"not-allowed","message":"macOS refused the read"}"#
        let cli = try stub(inspect: refused, inspectExit: 14, inspectStderr: "error: macOS refused the read")
        let store = ConfigStore(runner: cli.runner, notify: { _ in })

        let answer = await store.inspectIPA(at: Self.file)

        XCTAssertEqual(answer, .unusable(.notAllowed, message: "macOS refused the read"))
        XCTAssertEqual(FromIPA.outcome(answer, url: Self.file), .show(.refused(FromIPAText.line(for: .notAllowed))))
    }

    /// Review change 4: an iCloud Drive file still downloading reads as a read
    /// that never ends. The answer comes at the timeout, not when the stopped
    /// CLI is finally gone.
    func test_a_read_that_stalls_times_out_without_waiting_for_the_cli() async throws {
        let cli = try stub(inspect: Self.readLine)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let started = Date()

        let answer = await store.inspectIPA(at: Self.slowFile, timeout: .milliseconds(500))

        XCTAssertEqual(answer, .timedOut)
        // At the timeout, not once the stopped CLI is gone (drain grace).
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.2)
        try await Task.sleep(nanoseconds: 2_500_000_000)  // past the stub's 2 s
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.slowFinished.path),
                       "the stalled read's CLI was stopped")
    }

    // MARK: - A hold through staging

    func test_provide_args_carry_the_hold_only_when_asked() {
        XCTAssertTrue(ConfigStore.provideArgs(appName: "example", fileURL: Self.file, hold: true).contains(Flag.hold))
        XCTAssertFalse(ConfigStore.provideArgs(appName: "example", fileURL: Self.file).contains(Flag.hold))
    }

    func test_use_it_anyway_keeps_the_hold() async throws {
        let cli = try stub(refuseUnverifiedOnce: true)
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())

        appStore.startProvide(app: "example", fileURL: Self.file, config: config, hold: true)
        await waitUntilIdle(appStore, "example")
        XCTAssertEqual(appStore.unverifiedRetry["example"], .drop(Self.file, hold: true))
        XCTAssertTrue(appStore.useUnverified(app: "example", config: config))
        await waitUntilIdle(appStore, "example")

        let provides = cli.runs.filter { $0.contains(Flag.provideIPA) }
        XCTAssertEqual(provides.count, 2)
        XCTAssertTrue(provides[1].contains(Flag.allowUnverified) && provides[1].contains(Flag.hold), "\(provides[1])")
    }

    /// Review B2: a drop that changed the app's hold (`--hold`, or
    /// `let_go_of_the_build`'s own `appstore-hold`) asks for the app list
    /// again, as a get of a chosen version does.
    func test_a_drop_that_changed_the_hold_asks_for_the_app_list_again() async throws {
        let cli = try stub()
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        XCTAssertNil(appStore.lastHoldChange)

        appStore.startProvide(app: "example", fileURL: Self.file, config: config, hold: true)
        await waitUntilIdle(appStore, "example")

        XCTAssertEqual(appStore.lastHoldChange?.app, "example")
    }

    func test_a_drop_that_changed_no_hold_asks_for_nothing() async throws {
        let cli = try stub()
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())

        appStore.startProvide(app: "example", fileURL: Self.file, config: config)
        await waitUntilIdle(appStore, "example")

        XCTAssertNotNil(appStore.staged["example"], "premise: it staged")
        XCTAssertNil(appStore.lastHoldChange)
    }

    func test_provided_says_whether_the_events_changed_a_hold() throws {
        let provided = #"{"type":"ipa-provided","app":"example","bundle_id":"com.example.app","version":"21.16.2","filename":"com.example.app_21.16.2.ipa","path":"/c/x.ipa","size_bytes":1}"#
        let hold = #"{"type":"appstore-hold","app":"example","bundle_id":"com.example.app","version":"21.16.2","version_id":null,"previous":null}"#
        XCTAssertEqual(ConfigStore.provided(in: [try BuildEvent.decode(line: provided)])?.holdChanged, false)
        XCTAssertEqual(ConfigStore.provided(in: [provided, hold].map { try! BuildEvent.decode(line: $0) })?.holdChanged, true)
    }

    // MARK: - A drop on the app's own page that builds won't use (the 2.6 hands-on's F1)

    func test_ipa_provided_decodes_what_builds_use_instead() throws {
        let line = #"{"type":"ipa-provided","app":"example","bundle_id":"com.example.app","version":"1.0","filename":"com.example.app_1.0.ipa","path":"/c/x.ipa","size_bytes":1,"builds_from_instead":"1.1"}"#
        XCTAssertEqual(ConfigStore.provided(in: [try BuildEvent.decode(line: line)])?.record.buildsFromInstead, "1.1")
        // Null, and absent (a get's, an older CLI's): builds use it.
        let null = line.replacingOccurrences(of: #""1.1"}"#, with: "null}")
        XCTAssertNil(ConfigStore.provided(in: [try BuildEvent.decode(line: null)])?.record.buildsFromInstead)
        let absent = line.replacingOccurrences(of: #","builds_from_instead":"1.1""#, with: "")
        XCTAssertNil(ConfigStore.provided(in: [try BuildEvent.decode(line: absent)])?.record.buildsFromInstead)
    }

    /// The page's decision: only a drop builds won't use offers the hold, and
    /// the line says what they use, the newer copy or the held version.
    func test_a_drop_builds_wont_use_offers_add_apps_hold() {
        let dropped = URL(fileURLWithPath: "/Users/x/Downloads/Example 1.0.ipa")
        let older = AppStoreStore.Staged(
            source: .drop(filename: dropped.lastPathComponent), version: "1.0", decrypted: false,
            buildsFromInstead: "1.1", file: dropped
        )
        let offer = AppStoreStore.Staged.HoldOffer(version: "1.0", instead: "1.1", file: dropped)
        XCTAssertEqual(older.holdOffer, offer)
        XCTAssertEqual(AppDetailView.olderDropLine(offer, pin: "latest", app: "Example"),
                       "Builds still use 1.1, the newer copy staged, not this one.")
        XCTAssertEqual(AppDetailView.olderDropLine(offer, pin: "1.1", app: "Example"),
                       "Builds still use 1.1, the version Example is held at, not this one.")
        XCTAssertEqual(FromIPAText.hold("Example", at: offer.version), "Hold Example at 1.0, so builds use this IPA")

        var used = older
        used.buildsFromInstead = nil
        XCTAssertNil(used.holdOffer, "builds use it: nothing to offer")
        let get = AppStoreStore.Staged(source: .appStore, version: "1.0", decrypted: true, buildsFromInstead: "1.1")
        XCTAssertNil(get.holdOffer, "a get has its own hold (Get an older version…)")
    }

    func test_an_older_drop_says_so_and_its_hold_stages_it_again_with_hold() async throws {
        let cli = try stub(providedInstead: "22.0.0")
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())

        appStore.startProvide(app: "example", fileURL: Self.file, config: config)
        await waitUntilIdle(appStore, "example")

        XCTAssertEqual(appStore.staged["example"]?.holdOffer,
                       AppStoreStore.Staged.HoldOffer(version: "21.16.2", instead: "22.0.0", file: Self.file))
        XCTAssertNil(appStore.lastHoldChange)

        XCTAssertTrue(appStore.holdDrop(app: "example", config: config))
        await waitUntilIdle(appStore, "example")

        XCTAssertEqual(cli.runs.filter { $0.contains(Flag.provideIPA) }.last,
                       [Flag.json, Flag.provideIPA, Self.file.path, Flag.app, "example", Flag.hold])
        XCTAssertEqual(appStore.lastHoldChange?.app, "example", "the app list is read again: Held at 21.16.2")
        XCTAssertNil(appStore.staged["example"]?.holdOffer, "held: builds use it now")
    }

    func test_a_drop_builds_use_offers_no_hold() async throws {
        let cli = try stub()
        let config = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())

        appStore.startProvide(app: "example", fileURL: Self.file, config: config)
        await waitUntilIdle(appStore, "example")

        XCTAssertNotNil(appStore.staged["example"], "premise: it staged")
        XCTAssertNil(appStore.staged["example"]?.holdOffer)
        XCTAssertFalse(appStore.holdDrop(app: "example", config: config))
        XCTAssertEqual(cli.runs.filter { $0.contains(Flag.provideIPA) }.count, 1)
    }

    // MARK: - Decisions

    func ipaInfo(
        bundleId: String = "com.example.app", version: String? = "21.16.2",
        displayName: String = "Example", nameSource: String = "display_name",
        suggestedName: String = "example", encrypted: Bool? = false, decryptReady: Bool? = nil,
        configuredAs: String? = nil, caseDiffers: Bool = false, buildsFromInstead: String? = nil
    ) -> IPAInfoRecord {
        IPAInfoRecord(
            ok: true, path: Self.file.path, filename: "Example.ipa", sizeBytes: 312_456_789,
            bundleId: bundleId, version: version, displayName: displayName, nameSource: nameSource,
            suggestedName: suggestedName, minimumIOS: "16.0", deviceFamily: ["iphone", "ipad"],
            encrypted: encrypted, decryptReady: decryptReady, configuredAs: configuredAs,
            bundleIdCaseDiffers: caseDiffers, buildsFromInstead: buildsFromInstead
        )
    }

    static let intelDownloadOnAppleSilicon = MacSupport(appleSiliconMac: true, build: .flavor(.x86_64))

    func test_the_button_follows_the_file_and_the_mac() {
        let silicon = MacSupport.appleSilicon, intel = MacSupport.intel
        XCTAssertEqual(FromIPA.action(ipaInfo(), mac: silicon, holdTicked: true), .add(hold: false))
        XCTAssertEqual(FromIPA.action(ipaInfo(encrypted: true, decryptReady: true), mac: silicon, holdTicked: true),
                       .add(hold: false))
        XCTAssertEqual(FromIPA.action(ipaInfo(encrypted: true, decryptReady: false), mac: silicon, holdTicked: true),
                       .addWithoutIPA)
        XCTAssertEqual(FromIPA.action(ipaInfo(encrypted: true, decryptReady: true), mac: intel, holdTicked: true),
                       .addWithoutIPA, "an Intel Mac never decrypts, whatever the CLI says")
        XCTAssertEqual(FromIPA.action(ipaInfo(encrypted: nil), mac: intel, holdTicked: true), .add(hold: false),
                       "an unjudged file is staged, and staging judges it")
        XCTAssertEqual(FromIPA.action(ipaInfo(configuredAs: "example"), mac: silicon, holdTicked: true),
                       .useFor(app: "example", hold: false))
        XCTAssertEqual(FromIPA.action(ipaInfo(encrypted: true, configuredAs: "example"), mac: intel, holdTicked: true),
                       .unavailable(app: "example"))
        XCTAssertEqual(FromIPA.action(ipaInfo(buildsFromInstead: "22.0.0"), mac: silicon, holdTicked: true),
                       .add(hold: true))
        XCTAssertEqual(FromIPA.action(ipaInfo(buildsFromInstead: "22.0.0"), mac: silicon, holdTicked: false),
                       .add(hold: false))
        XCTAssertEqual(FromIPA.action(ipaInfo(bundleId: "COM.Example.App", configuredAs: "example", caseDiffers: true),
                                      mac: silicon, holdTicked: true),
                       .unavailable(app: "example"), "--provide-ipa stages by the exact bundle id")
    }

    func test_the_hold_box_shows_only_when_builds_would_use_another_copy() {
        XCTAssertFalse(FromIPA.offersHold(ipaInfo(), mac: .appleSilicon))
        XCTAssertFalse(FromIPA.offersHold(ipaInfo(configuredAs: "example"), mac: .appleSilicon))
        XCTAssertTrue(FromIPA.offersHold(ipaInfo(buildsFromInstead: "22.0.0"), mac: .appleSilicon))
        XCTAssertFalse(FromIPA.offersHold(ipaInfo(encrypted: true, buildsFromInstead: "22.0.0"), mac: .intel),
                       "nothing to hold when the file won't be staged")
    }

    /// The reviewer's wording: a disabled "Use this IPA for …" with the line
    /// under it that says why.
    func test_a_disabled_use_this_ipa_says_why() {
        let encrypted = ipaInfo(encrypted: true, configuredAs: "example")
        XCTAssertEqual(FromIPA.action(encrypted, mac: .intel, holdTicked: true), .unavailable(app: "example"))
        XCTAssertEqual(FromIPA.encryptedLines(encrypted, mac: .intel), [FromIPAText.encryptedNeedsAppleSilicon])
        XCTAssertEqual(FromIPA.caseLine(ipaInfo(configuredAs: "example", caseDiffers: true), label: "Example"),
                       FromIPAText.caseDiffers("Example"))
        XCTAssertNil(FromIPA.caseLine(ipaInfo(configuredAs: "example"), label: "Example"))
    }

    /// The tab's words: sentence case for buttons, the page for where an app's
    /// IPA is added, and the hold said as the version change it is.
    func test_the_tabs_words() {
        XCTAssertEqual(FromIPAText.addWithoutIPA, "Add without IPA")
        XCTAssertEqual(FromIPAText.useFor("Example"), "Use this IPA for Example")
        XCTAssertEqual(FromIPAText.withoutIPA,
                       "Graft adds the app without this file. To build the app, add a decrypted IPA on its page.")
        XCTAssertEqual(FromIPAText.badLayout,
                       "This IPA's file layout isn't supported. Repack it, or download another copy.")
        XCTAssertEqual(FromIPAText.buildFrom("21.16.2", instead: "21.17.0"),
                       "Build from 21.16.2 instead of 21.17.0")
        XCTAssertEqual(FromIPAText.whileHeld, "While held, newer versions don't count as updates.")
    }

    func test_the_encrypted_lines_say_what_this_mac_can_do() {
        XCTAssertEqual(FromIPA.encryptedLines(ipaInfo(), mac: .appleSilicon), [])
        XCTAssertEqual(FromIPA.encryptedLines(ipaInfo(encrypted: true, decryptReady: true), mac: .appleSilicon),
                       [FromIPAText.encryptedWillDecrypt])
        XCTAssertEqual(
            FromIPAText.encryptedWillDecrypt,
            "Still encrypted. Graft decrypts it when you add the app, if it was downloaded with the Apple ID "
                + "set up for decryption.")
        XCTAssertEqual(FromIPA.encryptedLines(ipaInfo(encrypted: true, decryptReady: false), mac: .appleSilicon),
                       [FromIPAText.encryptedNotSetUp])
        XCTAssertEqual(FromIPA.encryptedLines(ipaInfo(encrypted: true), mac: .intel),
                       [FromIPAText.encryptedNeedsAppleSilicon])
        XCTAssertEqual(FromIPA.encryptedLines(ipaInfo(encrypted: true), mac: Self.intelDownloadOnAppleSilicon),
                       [FromIPAText.encryptedNeedsAppleSiliconDownload])
    }

    func test_the_summary_says_the_app_in_two_lines() {
        let record = ipaInfo()
        XCTAssertEqual(FromIPAText.title(record), "Example 21.16.2")
        XCTAssertEqual(FromIPAText.details(record), "com.example.app · iOS 16.0 or later · iPhone and iPad")
        XCTAssertEqual(FromIPAText.family(["iphone"]), "iPhone only")
        XCTAssertEqual(FromIPAText.family(["ipad"]), "iPad only")
        XCTAssertNil(FromIPAText.family(["iphone", "3"]))
        XCTAssertEqual(FromIPAText.title(ipaInfo(version: nil)), "Example")
        XCTAssertTrue(FromIPAText.file(record).hasPrefix("Example.ipa · "))
    }

    func test_each_reason_has_its_line_and_a_stall_reads_as_damaged() {
        XCTAssertEqual(FromIPA.outcome(.unusable(.notIPA), url: Self.file), .show(.refused("That file isn't an IPA.")))
        XCTAssertEqual(FromIPA.outcome(.unusable(.unknown), url: Self.file), .show(.refused(FromIPAText.damaged)))
        XCTAssertEqual(FromIPA.outcome(.timedOut, url: Self.file), .show(.refused(FromIPAText.damaged)))
        XCTAssertEqual(FromIPA.outcome(.olderCLI, url: Self.file), .manual(Self.file))
        XCTAssertEqual(FromIPA.outcome(.read(ipaInfo()), url: Self.file), .show(.read(ipaInfo(), Self.file)))
        XCTAssertEqual(FromIPAText.line(for: .unsafeLinks),
                       "This IPA has a link that points outside the app, so Graft won't use it.")
        XCTAssertEqual(FromIPAText.line(for: .notAllowed),
                       "macOS didn't let Graft read this file. Allow Graft in System Settings › Privacy & Security › "
                       + "Files and Folders, then try again.")
        for reason in [IPAInfoReason.missing, .notAllowed, .notIPA, .damaged, .noApp, .badInfo, .unsafeLinks,
                       .badLayout, .unknown] {
            XCTAssertFalse(FromIPAText.line(for: reason).contains("--"), "no CLI words in the app")
        }
    }

    /// The re-review of the intake fixes: a repack with two apps or a name
    /// twice isn't damaged, and saying so sent people looking in the wrong
    /// place. The CLI's line names what's wrong; the app shows it, and only
    /// for this reason: every other refusal keeps the app's own words.
    func test_a_bad_layout_shows_the_clis_own_line() throws {
        let said = "This IPA holds Payload/Example.app/Example twice, so Graft won't use it."
        let line = #"{"type":"ipa-info","ok":false,"path":"/Users/x/Example.ipa","filename":"Example.ipa","reason":"bad-layout","message":"\#(said)"}"#
        let inspection = ConfigStore.inspection(exitCode: 14, events: [try BuildEvent.decode(line: line)], stderr: "")
        XCTAssertEqual(inspection, .unusable(.badLayout, message: said))
        XCTAssertEqual(FromIPA.outcome(inspection, url: Self.file), .show(.refused(said)))

        // Without a message, or an empty one, the app's own line for it.
        XCTAssertEqual(FromIPA.outcome(.unusable(.badLayout), url: Self.file), .show(.refused(FromIPAText.badLayout)))
        XCTAssertEqual(FromIPA.outcome(.unusable(.badLayout, message: "  "), url: Self.file),
                       .show(.refused(FromIPAText.badLayout)))
        // Any other reason keeps the app's words, whatever the CLI said.
        XCTAssertEqual(FromIPA.outcome(.unusable(.damaged, message: "Example.ipa lists 9 entries"), url: Self.file),
                       .show(.refused(FromIPAText.damaged)))
    }

    // MARK: - What Add sends

    /// Review change 2: the stub's add answers a different name than the
    /// field's, as a race with another add would. The staging and the
    /// selection follow `app-added`, never the field.
    func test_from_ipa_stages_the_file_for_the_name_the_add_reports() async throws {
        let cli = try stub(added: "example_3")
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let request = try XCTUnwrap(FromIPA.request(
            ipaInfo(suggestedName: "example_2"), file: Self.file, action: .add(hold: false),
            name: "example_2", displayName: "Example", delivery: .sideload
        ))

        let added = try await AddAppSheet.add(request, store: store, appStore: appStore)
        await waitUntilIdle(appStore, "example_3")

        XCTAssertEqual(added, "example_3", "the sidebar selects what the add made")
        let add = try XCTUnwrap(cli.runs.first { $0.contains(Flag.addAppManual) })
        XCTAssertEqual(add.firstIndex(of: Flag.name).map { add[$0 + 1] }, "example_2")
        XCTAssertEqual(add.firstIndex(of: Flag.bundleId).map { add[$0 + 1] }, "com.example.app")
        XCTAssertEqual(cli.runs.first { $0.contains(Flag.provideIPA) },
                       [Flag.json, Flag.provideIPA, Self.file.path, Flag.app, "example_3"])
    }

    func test_use_this_ipa_stages_it_for_the_app_already_in_graft_and_nothing_else() async throws {
        let cli = try stub()
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let request = try XCTUnwrap(FromIPA.request(
            ipaInfo(configuredAs: "example", buildsFromInstead: "22.0.0"), file: Self.file,
            action: .useFor(app: "example", hold: true), name: "", displayName: nil, delivery: .sideload
        ))

        let selected = try await AddAppSheet.add(request, store: store, appStore: appStore)
        await waitUntilIdle(appStore, "example")

        XCTAssertEqual(selected, "example")
        XCTAssertFalse(cli.runs.contains { $0.contains(Flag.addAppManual) }, "no second entry")
        XCTAssertEqual(cli.runs.first { $0.contains(Flag.provideIPA) },
                       [Flag.json, Flag.provideIPA, Self.file.path, Flag.app, "example", Flag.hold])
        XCTAssertFalse(request.choosesDelivery)
    }

    func test_add_without_ipa_adds_the_app_and_stages_nothing() async throws {
        let cli = try stub()
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let request = try XCTUnwrap(FromIPA.request(
            ipaInfo(encrypted: true), file: Self.file, action: .addWithoutIPA,
            name: "example", displayName: "Example", delivery: .livecontainer
        ))

        _ = try await AddAppSheet.add(request, store: store, appStore: appStore)

        XCTAssertFalse(appStore.isBusy("example"), "no staging was started")
        XCTAssertTrue(cli.runs.contains { $0.contains(Flag.addAppManual) })
        XCTAssertFalse(cli.runs.contains { $0.contains(Flag.provideIPA) })
    }

    func test_nothing_is_sent_for_a_file_this_mac_cant_use_for_an_app_in_graft() {
        XCTAssertNil(FromIPA.request(
            ipaInfo(encrypted: true, configuredAs: "example"), file: Self.file,
            action: .unavailable(app: "example"), name: "", displayName: nil, delivery: .sideload
        ))
    }

    // MARK: - Reading, dropping

    /// Review change 4: a second file stops the first one's read, and its
    /// answer never lands. The stub's slow read takes 2 s, then writes
    /// `slowFinished`. The test waits well past that, so a read left running
    /// (the `task?.cancel()` mutant) both lands an answer and writes the marker.
    func test_a_newer_file_stops_the_read_of_an_older_one() async throws {
        let cli = try stub(inspect: Self.readLine)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let reader = FromIPAReader(timeout: .seconds(20))
        var outcomes: [FromIPA.Outcome] = []

        reader.read(Self.slowFile, with: store) { outcomes.append($0) }
        try await Task.sleep(nanoseconds: 300_000_000)
        reader.read(Self.file, with: store) { outcomes.append($0) }
        try await Task.sleep(nanoseconds: 3_500_000_000)  // past the slow read's 2 s

        XCTAssertEqual(outcomes.count, 1, "\(outcomes)")
        guard case .show(.read(_, Self.file)) = outcomes.first else { return XCTFail("\(outcomes)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.slowFinished.path),
                       "the older read's CLI was stopped before it finished")
    }

    func test_cancel_stops_a_read_and_drops_its_answer() async throws {
        let cli = try stub(inspect: Self.readLine)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let reader = FromIPAReader(timeout: .seconds(20))
        var outcomes: [FromIPA.Outcome] = []

        reader.read(Self.slowFile, with: store) { outcomes.append($0) }
        try await Task.sleep(nanoseconds: 300_000_000)
        reader.cancel()
        XCTAssertFalse(reader.isReading)
        try await Task.sleep(nanoseconds: 3_500_000_000)  // past the slow read's 2 s

        XCTAssertEqual(outcomes, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.slowFinished.path),
                       "the read's CLI was stopped before it finished")
    }

    func test_several_files_dropped_at_once_are_refused_before_any_is_read() async {
        var several = false
        var files: [URL] = []
        let providers = [Self.file, Self.slowFile].map { NSItemProvider(object: $0 as NSURL) }

        let accepted = FromIPADrop.accept(providers, onFile: { files.append($0) }, onSeveral: { several = true })
        try? await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertFalse(accepted)
        XCTAssertTrue(several)
        XCTAssertEqual(files, [])
    }

    func test_one_dropped_file_is_handed_on() async {
        var files: [URL] = []
        let accepted = FromIPADrop.accept([NSItemProvider(object: Self.file as NSURL)],
                                          onFile: { files.append($0) }, onSeveral: { XCTFail("one file") })
        let deadline = Date().addingTimeInterval(5)
        while files.isEmpty, Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }

        XCTAssertTrue(accepted)
        XCTAssertEqual(files.map(\.path), [Self.file.path])
    }

    // MARK: - The tab, hosted

    private func render(_ sheet: AddAppSheet, _ support: MacSupport) throws
        -> (nodes: [AccessibilityTree.Node], text: [String])
    {
        let box = hosted(sheet.environment(\.macSupport, support), width: 480)
        addTeardownBlock { takeDown(box) }
        settle(box, seconds: 0.3)
        let nodes = try AccessibilityTree.nodes(in: box.window)
        return (nodes, nodes.flatMap { [$0.name, ($0.value as? String) ?? ""] }.filter { !$0.isEmpty })
    }

    /// `mac` is what a presenter passes from its environment, for the mode
    /// the sheet opens on; `render` puts the same in the sheet's environment.
    private func sheet(
        _ cli: Stub, mode: AddAppSheet.Mode? = nil, outcome: FromIPA.Outcome? = nil,
        mac: MacSupport = .appleSilicon
    ) -> AddAppSheet {
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        return AddAppSheet(store: store, appStore: AppStoreStore(runner: cli.runner, shell: NoAdminShell()),
                           macSupport: mac, initialMode: mode, initialOutcome: outcome)
    }

    private func button(_ name: String, in nodes: [AccessibilityTree.Node]) throws -> AccessibilityTree.Node {
        try XCTUnwrap(nodes.first { $0.role == kAXButtonRole && $0.name == name }, "no \(name) in \(nodes.map(\.name))")
    }

    func test_a_mac_that_cant_get_from_the_app_store_opens_on_from_ipa() throws {
        try AccessibilityTree.requireServed()
        let cli = try stub()
        let (intelNodes, intelText) = try render(sheet(cli, mac: .intel), .intel)
        XCTAssertTrue(intelText.contains(FromIPAText.dropHere), "\(intelText)")
        XCTAssertEqual(try button(FromIPAText.choose, in: intelNodes).enabled, true)

        let (_, siliconText) = try render(sheet(cli), .appleSilicon)
        XCTAssertFalse(siliconText.contains(FromIPAText.dropHere), "Search first where gets work")
        XCTAssertEqual(AddAppSheet.openingMode(requested: nil, unavailable: nil), .search)
        XCTAssertEqual(AddAppSheet.openingMode(requested: .url, unavailable: "x"), .url)
    }

    func test_a_read_ipa_fills_in_the_tab() throws {
        try AccessibilityTree.requireServed()
        let (nodes, text) = try render(
            sheet(try stub(), outcome: .show(.read(ipaInfo(suggestedName: "example_2"), Self.file))), .appleSilicon
        )

        XCTAssertTrue(text.contains { $0.contains("Example 21.16.2") }, "\(text)")
        XCTAssertTrue(text.contains { $0.contains("com.example.app · iOS 16.0 or later · iPhone and iPad") }, "\(text)")
        XCTAssertTrue(text.contains("Command name: example_2"), "the name the add will make: \(text)")
        XCTAssertEqual(FromIPAText.chooseAnother, "Choose another IPA…")
        XCTAssertEqual(FromIPAText.choose, "Choose IPA…")
        XCTAssertEqual(try button("Add", in: nodes).enabled, true)
        XCTAssertNotNil(nodes.first { $0.role == kAXButtonRole && $0.name == FromIPAText.chooseAnother })
    }

    func test_an_encrypted_ipa_on_an_intel_mac_says_so_and_adds_without_it() throws {
        try AccessibilityTree.requireServed()
        let record = ipaInfo(encrypted: true, decryptReady: false)
        let (nodes, text) = try render(sheet(try stub(), outcome: .show(.read(record, Self.file))), .intel)

        XCTAssertTrue(text.contains(FromIPAText.encryptedNeedsAppleSilicon), "\(text)")
        XCTAssertTrue(text.contains(FromIPAText.withoutIPA), "\(text)")
        XCTAssertEqual(try button(FromIPAText.addWithoutIPA, in: nodes).enabled, true)
    }

    func test_an_app_already_in_graft_offers_its_ipa_and_the_hold() throws {
        try AccessibilityTree.requireServed()
        let record = ipaInfo(version: "21.9.0", configuredAs: "example", buildsFromInstead: "21.16.2")
        let (nodes, text) = try render(sheet(try stub(), outcome: .show(.read(record, Self.file))), .appleSilicon)

        XCTAssertTrue(text.contains(FromIPAText.alreadyInGraft("example")), "\(text)")
        XCTAssertEqual(try button(FromIPAText.useFor("example"), in: nodes).enabled, true)
        let hold = try XCTUnwrap(nodes.first {
            $0.role == kAXCheckBoxRole && $0.name == "Build from 21.9.0 instead of 21.16.2"
        })
        XCTAssertTrue(text.contains("While held, newer versions don't count as updates."), "\(text)")
        XCTAssertEqual((hold.value as? NSNumber)?.intValue, 1, "on by default")
        XCTAssertFalse(text.contains("Name in Graft"), "no fields for an app that's already there")
    }

    func test_a_refusal_shows_its_line_and_add_waits() throws {
        try AccessibilityTree.requireServed()
        let (nodes, text) = try render(
            sheet(try stub(), mode: .fromIPA, outcome: .show(.refused(FromIPAText.oneAtATime))), .appleSilicon
        )

        XCTAssertTrue(text.contains(FromIPAText.oneAtATime), "\(text)")
        XCTAssertEqual(try button("Add", in: nodes).enabled, false)
    }

    func test_manual_has_no_drop_zone_of_its_own() throws {
        try AccessibilityTree.requireServed()
        let (_, text) = try render(sheet(try stub(), mode: .manual), .appleSilicon)

        XCTAssertFalse(text.contains("Drop a .ipa here"), "\(text)")
        XCTAssertFalse(text.contains(FromIPAText.dropHere), "\(text)")
    }

    /// Both shapes, at the sheet: a CLI from before `--inspect-ipa` sends the
    /// file to Manual, as its Source IPA, with the fields left to type and no
    /// banner (`apply(.manual)`).
    func test_an_older_cli_leaves_the_file_on_manual_as_its_source_ipa() throws {
        try AccessibilityTree.requireServed()
        let (nodes, text) = try render(sheet(try stub(), outcome: .manual(Self.file)), .appleSilicon)

        let selected = nodes.first {
            $0.role == kAXRadioButtonRole && ($0.value as? NSNumber)?.boolValue == true
                && AddAppSheet.Mode.allCases.map(\.rawValue).contains($0.name)
        }?.name
        XCTAssertEqual(selected, AddAppSheet.Mode.manual.rawValue)
        XCTAssertTrue(text.contains("Example.ipa"), "the file, as Source IPA: \(text)")
        // Manual's drop zone, with the file on its "IPA:" line under it. Its
        // drop target says From IPA's words (one name, D§5.3), so those words
        // don't tell the tabs apart; the selected tab above does.
        XCTAssertTrue(text.contains("IPA:"), "\(text)")
        XCTAssertFalse(nodes.contains { $0.role == kAXButtonRole && $0.name == "Dismiss" }, "no error banner")
    }

    func test_the_hold_box_is_hidden_when_builds_would_use_this_file() throws {
        try AccessibilityTree.requireServed()
        let record = ipaInfo(configuredAs: "example", buildsFromInstead: nil)
        let (nodes, _) = try render(sheet(try stub(), outcome: .show(.read(record, Self.file))), .appleSilicon)

        XCTAssertFalse(nodes.contains { $0.role == kAXCheckBoxRole }, "\(nodes.map(\.name))")
        XCTAssertEqual(try button(FromIPAText.useFor("example"), in: nodes).enabled, true)
    }

    /// The reviewer's wording: encrypted, already in Graft, and this Mac
    /// can't decrypt it. A disabled "Use this IPA for …", with the encrypted
    /// line under it saying why.
    func test_an_app_in_graft_and_a_file_this_mac_cant_decrypt_disable_use_this_ipa() throws {
        try AccessibilityTree.requireServed()
        let record = ipaInfo(encrypted: true, decryptReady: false, configuredAs: "example")
        let (nodes, text) = try render(sheet(try stub(), outcome: .show(.read(record, Self.file))), .intel)

        XCTAssertEqual(try button(FromIPAText.useFor("example"), in: nodes).enabled, false)
        XCTAssertTrue(text.contains(FromIPAText.encryptedNeedsAppleSilicon), "\(text)")
        XCTAssertFalse(text.contains(FromIPAText.withoutIPA), "no app is added, so not that line: \(text)")
    }

    func test_a_bundle_id_that_differs_in_case_disables_use_this_ipa_and_says_why() throws {
        try AccessibilityTree.requireServed()
        let record = ipaInfo(bundleId: "COM.Example.App", configuredAs: "example", caseDiffers: true)
        let (nodes, text) = try render(sheet(try stub(), outcome: .show(.read(record, Self.file))), .appleSilicon)

        XCTAssertEqual(try button(FromIPAText.useFor("example"), in: nodes).enabled, false)
        XCTAssertTrue(text.contains(FromIPAText.caseDiffers("example")), "\(text)")
    }

    // MARK: - The sheet's own read, and its stop on close

    /// The verification of drop-an-IPA: closing the sheet (Cancel) stops a
    /// read still running, through the sheet's own `onDisappear`.
    func test_closing_the_sheet_stops_its_read() async throws {
        let cli = try stub(inspect: Self.readLine)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let sheet = AddAppSheet(store: store, appStore: AppStoreStore(runner: cli.runner, shell: NoAdminShell()),
                                initialFile: Self.slowFile)
        let box = hosted(sheet.environment(\.macSupport, .appleSilicon), width: 480)
        let deadline = Date().addingTimeInterval(3)
        // Suspending, not spinning the run loop: this test runs on the main
        // actor, and the sheet's read is a main-actor task that needs a turn.
        settle(box, seconds: 0.1)
        while cli.runs.filter({ $0.contains(Flag.inspectIPA) }).isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(cli.runs.filter { $0.contains(Flag.inspectIPA) }.count, 1, "premise: the read started")
        takeDown(box)
        try await Task.sleep(nanoseconds: 2_800_000_000)  // past the stub's 2 s
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.slowFinished.path),
                       "the read's CLI was stopped when the sheet closed")
    }

    func test_a_file_the_sheet_reads_fills_in_the_tab() throws {
        try AccessibilityTree.requireServed()
        let cli = try stub(inspect: Self.readLine)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let sheet = AddAppSheet(store: store, appStore: AppStoreStore(runner: cli.runner, shell: NoAdminShell()),
                                initialFile: Self.file)
        let box = hosted(sheet.environment(\.macSupport, .appleSilicon), width: 480)
        addTeardownBlock { takeDown(box) }
        let deadline = Date().addingTimeInterval(5)
        var text: [String] = []
        while Date() < deadline {
            settle(box, seconds: 0.2)
            let nodes = try AccessibilityTree.nodes(in: box.window)
            text = nodes.flatMap { [$0.name, ($0.value as? String) ?? ""] }
            if text.contains(where: { $0.contains("Example 21.16.2") }) { break }
        }
        XCTAssertTrue(text.contains { $0.contains("Example 21.16.2") }, "take, the read, apply: \(text)")
    }

    func test_voiceover_hears_each_state() {
        XCTAssertEqual(FromIPAText.announcement(for: .reading(Self.file)), "Reading Example.ipa…")
        XCTAssertEqual(FromIPAText.announcement(for: .refused(FromIPAText.oneAtATime)), FromIPAText.oneAtATime)
        XCTAssertEqual(FromIPAText.announcement(for: .read(ipaInfo(), Self.file)),
                       "Example 21.16.2. Check its name, then add it.")
        XCTAssertNil(FromIPAText.announcement(for: .empty))
    }

    func test_the_intel_download_on_macos_13_says_it_needs_macos_14_too() {
        let ventura = MacSupport(appleSiliconMac: true, build: .flavor(.x86_64), macOSMajorVersion: 13)
        XCTAssertEqual(FromIPA.encryptedLines(ipaInfo(encrypted: true), mac: ventura),
                       [FromIPAText.encryptedNeedsAppleSiliconDownloadAndMacOS14])
    }

    // MARK: - An Apple TV app's IPA (2.6, review S1)

    func tvInfo(encrypted: Bool? = false, configuredAs: String? = nil) -> IPAInfoRecord {
        var record = ipaInfo(bundleId: "com.example.tv", displayName: "Example TV", suggestedName: "example-tv",
                             encrypted: encrypted, decryptReady: true, configuredAs: configuredAs)
        record.minimumIOS = "17.0"
        record.deviceFamily = nil
        record.platform = .tvos
        return record
    }

    func test_ipa_info_staged_ipa_and_ipa_provided_decode_the_platform() throws {
        let info = #"{"type":"ipa-info","ok":true,"path":"/x/Example.ipa","filename":"Example.ipa","bundle_id":"com.example.tv","display_name":"Example","suggested_name":"example","platform":"tvos"}"#
        guard case let .ipaInfo(record) = try BuildEvent.decode(line: info) else { return XCTFail("ipa-info") }
        XCTAssertEqual(record.platform, .tvos)
        XCTAssertTrue(record.isAppleTV)
        let older = #"{"type":"ipa-info","ok":true,"path":"/x/Example.ipa","filename":"Example.ipa"}"#
        guard case let .ipaInfo(old) = try BuildEvent.decode(line: older) else { return XCTFail("ipa-info") }
        XCTAssertNil(old.platform, "an older CLI says nothing; the tab treats it as iPhone and iPad")
        let later = #"{"type":"ipa-info","ok":true,"path":"/x/Example.ipa","filename":"Example.ipa","platform":"visionos"}"#
        guard case let .ipaInfo(unknown) = try BuildEvent.decode(line: later) else { return XCTFail("ipa-info") }
        XCTAssertNil(unknown.platform, "a platform this copy doesn't know costs the field, not the line")

        let staged = #"{"type":"staged-ipa","bundle_id":"com.example.tv","version":"1.0","display_name":"Example","filename":"com.example.tv_1.0_tvos.ipa","path":"/c/com.example.tv_1.0_tvos.ipa","size_bytes":1,"preferred":true,"platform":"tvos"}"#
        guard case let .stagedIPA(file) = try BuildEvent.decode(line: staged) else { return XCTFail("staged-ipa") }
        XCTAssertEqual(file.platform, .tvos)

        let provided = #"{"type":"ipa-provided","app":"example-tv","bundle_id":"com.example.tv","version":"1.0","filename":"com.example.tv_1.0_tvos.ipa","path":"/c/com.example.tv_1.0_tvos.ipa","size_bytes":1,"platform":"tvos"}"#
        guard case let .ipaProvided(landed) = try BuildEvent.decode(line: provided) else { return XCTFail("ipa-provided") }
        XCTAssertEqual(landed.platform, .tvos)
    }

    func test_an_encrypted_tvos_ipa_is_refused_with_no_decrypt_offer_on_any_mac() {
        for mac in [MacSupport.appleSilicon, .intel, Self.intelDownloadOnAppleSilicon] {
            XCTAssertEqual(FromIPA.action(tvInfo(encrypted: true), mac: mac, holdTicked: false), .refusedTVOS)
            XCTAssertEqual(FromIPA.encryptedLines(tvInfo(encrypted: true), mac: mac), [FromIPAText.encryptedTVOS])
            XCTAssertFalse(FromIPA.stagesHere(tvInfo(encrypted: true), mac: mac))
        }
        XCTAssertEqual(FromIPA.action(tvInfo(encrypted: true, configuredAs: "example-tv"), mac: .appleSilicon,
                                      holdTicked: false), .refusedTVOS)
        XCTAssertNil(FromIPA.request(tvInfo(encrypted: true), file: Self.file, action: .refusedTVOS,
                                     name: "example-tv", displayName: "Example TV", delivery: .sideload),
                     "nothing is sent: an Apple TV app added without its IPA would be an iPhone one")
        XCTAssertFalse(FromIPAText.encryptedTVOS.contains("Set up decryption"))
    }

    func test_a_decrypted_tvos_ipa_adds_by_sideload_and_says_tvos() {
        XCTAssertEqual(FromIPA.action(tvInfo(), mac: .intel, holdTicked: false), .add(hold: false))
        XCTAssertEqual(FromIPAText.details(tvInfo()), "com.example.tv · tvOS 17.0 or later · Apple TV")
        XCTAssertEqual(FromIPA.encryptedLines(tvInfo(), mac: .intel), [])
        guard case let .fromIPA(_, _, _, delivery, _, _, platform) = FromIPA.request(
            tvInfo(), file: Self.file, action: .add(hold: false), name: "example-tv",
            displayName: "Example TV", delivery: .livecontainer
        ) else { return XCTFail("a From IPA add") }
        XCTAssertEqual(delivery, .sideload, "an Apple TV app is Sideload only")
        XCTAssertEqual(platform, .tvos)
    }

    func test_from_ipa_adds_an_apple_tv_app_with_its_platform() async throws {
        let cli = try stub(added: "example-tv", providedPlatform: "tvos")
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let request = try XCTUnwrap(FromIPA.request(
            tvInfo(), file: Self.file, action: .add(hold: false), name: "example-tv",
            displayName: "Example TV", delivery: .livecontainer
        ))
        XCTAssertFalse(request.choosesDelivery, "Sideload was forced, not chosen: the next sheet's default stays")

        _ = try await AddAppSheet.add(request, store: store, appStore: appStore)
        await waitUntilIdle(appStore, "example-tv")

        let add = try XCTUnwrap(cli.runs.first { $0.contains(Flag.addAppManual) })
        XCTAssertEqual(add.firstIndex(of: Flag.platform).map { add[$0 + 1] }, "tvos")
        XCTAssertEqual(add.firstIndex(of: Flag.delivery).map { add[$0 + 1] }, "sideload")
    }

    func test_an_iphone_ipa_adds_with_no_platform_flag() async throws {
        let cli = try stub()
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        let request = try XCTUnwrap(FromIPA.request(
            ipaInfo(), file: Self.file, action: .add(hold: false), name: "example",
            displayName: "Example", delivery: .sideload
        ))
        _ = try await AddAppSheet.add(request, store: store, appStore: appStore)
        await waitUntilIdle(appStore, "example")
        XCTAssertFalse(try XCTUnwrap(cli.runs.first { $0.contains(Flag.addAppManual) }).contains(Flag.platform),
                       "an older CLI refuses a flag it doesn't know")
    }

    func test_a_provide_that_changes_the_apps_platform_reloads_the_apps() async throws {
        // Manual's Source IPA: the app was added as an iPhone app, and its
        // first IPA, an Apple TV one, made it an Apple TV app.
        let cli = try stub(providedPlatform: "tvos")
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        XCTAssertTrue(appStore.startProvide(app: "example", fileURL: Self.file, config: store))
        await waitUntilIdle(appStore, "example")
        await eventually { cli.runs.contains { $0.contains(Flag.list) } }
        XCTAssertTrue(cli.runs.contains { $0.contains(Flag.list) },
                      "the app's page and Edit App read the platform the provide set")
    }

    func test_a_provide_that_keeps_the_platform_does_not_reload_for_it() async throws {
        let cli = try stub()
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        XCTAssertTrue(appStore.startProvide(app: "example", fileURL: Self.file, config: store))
        await waitUntilIdle(appStore, "example")
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(cli.runs.contains { $0.contains(Flag.list) })
    }

    // MARK: Replace IPA… stages, then builds (2.6, spec §2.5)

    func test_replace_ipa_builds_once_the_ipa_is_staged() async throws {
        let cli = try stub(providedPlatform: "tvos")
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        var built = 0
        XCTAssertTrue(appStore.startProvide(app: "example", fileURL: Self.file, config: store,
                                            then: { built += 1 }))
        XCTAssertEqual(built, 0, "not before the staging")
        await waitUntilIdle(appStore, "example")
        await eventually { built == 1 }
        XCTAssertTrue(AppDetailView.rebuildsAfterReplace(.tvos))
        XCTAssertFalse(AppDetailView.rebuildsAfterReplace(.ios), "an iPhone app's drop stages only, as before")
    }

    func test_replace_ipa_builds_nothing_when_the_staging_fails() async throws {
        let cli = try stub(refuseUnverifiedOnce: true)
        let store = ConfigStore(runner: cli.runner, notify: { _ in })
        let appStore = AppStoreStore(runner: cli.runner, shell: NoAdminShell())
        var built = 0
        XCTAssertTrue(appStore.startProvide(app: "example", fileURL: Self.file, config: store,
                                            then: { built += 1 }))
        await waitUntilIdle(appStore, "example")
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(built, 0)
        XCTAssertNotNil(appStore.errors["example"])
    }
}
