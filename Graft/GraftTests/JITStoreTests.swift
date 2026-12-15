import XCTest
@testable import Graft

/// `JITStore` (spec §7): the argv it sends, where the action shows, why it's
/// disabled, and both CLI shapes — a graft with `--jit-check`, and an older
/// one without it, where Open with JIT isn't offered at all.
@MainActor
final class JITStoreTests: XCTestCase {
    private final class InertControl: TerminationControl, @unchecked Sendable {
        func disableSuddenTermination() {}
        func enableSuddenTermination() {}
        func disableAutomaticTermination(_ reason: String) {}
        func enableAutomaticTermination(_ reason: String) {}
    }

    /// Nonisolated: `device(_:)`'s default argument reads it outside the
    /// main actor.
    nonisolated static let udid = "0000XXXX-XXXXXXXXXXXXJIT1"

    static func checkLine(txm: String = "true", seen: String = "null", tested: String = "null",
                          opened: Bool = false, connection: String = "usb", installed: String = "true",
                          gta: String = "true", ios: String = "26.1", iosOK: Bool = true,
                          ddi: String = "not-mounted", persists: String = "until-restart",
                          ours: Bool = false, untested: Bool = false, reachable: Bool = true,
                          setUpAt: String? = nil) -> String {
        let at = setUpAt.map { "\"" + $0 + "\"" } ?? "null"
        return """
        {"type":"jit-check","udid":"\(udid)","device_name":"Example iPhone","reachable":\(reachable),"ios_version":"\(ios)","product_type":"iPhone16,1","connection":"\(connection)","developer_mode":true,"ddi":"\(ddi)","ddi_persists":"\(persists)","ddi_ours":\(ours),"ddi_set_up_at":\(at),"txm":\(txm),"txm_source":"table","ios_untested":\(untested),"ready":true,"summary":"Ready","checks":[{"key":"ios","label":"iOS 17.4 or later","ok":\(iosOK),"detail":"iOS \(ios)","fix":null,"blocking":true}],"app":{"name":"example","bundle_id":"com.example.app","delivery":"sideload","installed":\(installed),"get_task_allow":\(gta),"get_task_allow_source":"profile","protocol_seen":\(seen),"protocol_tested":\(tested),"opened_before":\(opened),"lc_bundle_id":null}}
        """
    }

    static func record(_ line: String) throws -> JITCheckRecord {
        guard case let .jitCheck(r) = try BuildEvent.decode(line: line) else { throw CocoaError(.coderReadCorrupt) }
        return r
    }

    /// A `device` record, decoded as `BuildsViewTests.deviceLine`'s shape is.
    static func device(_ udid: String = udid, isDefault: Bool = false) throws -> DeviceRecord {
        let line = #"{"type":"device","udid":"\#(udid)","name":"Example iPhone","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":null,"is_default":\#(isDefault)}"#
        guard case let .device(record)? = line.buildEvents().first else { throw CocoaError(.coderReadCorrupt) }
        return record
    }

    private func store(_ body: String) throws -> (JITStore, ScriptCLI) {
        let cli = try ScriptCLI(body, test: self)
        return (JITStore(runner: cli.runner, hold: TerminationHold(control: InertControl()), stopGrace: 1), cli)
    }

    func test_the_argv_it_sends() {
        XCTAssertEqual(JITStore.checkArgs(app: "example", udid: Self.udid),
                       ["--json", "--jit-check", "--app", "example", "--device", Self.udid])
        XCTAssertEqual(JITStore.checkArgs(app: nil, udid: Self.udid),
                       ["--json", "--jit-check", "--device", Self.udid])
        XCTAssertEqual(JITStore.runArgs(app: "example", udid: Self.udid),
                       ["--json", "--jit", "--app", "example", "--device", Self.udid])
        XCTAssertEqual(JITStore.removeArgs(udid: Self.udid),
                       ["--json", "--jit-remove-ddi", "--device", Self.udid])
    }

    func test_where_the_action_shows() throws {
        func place(_ line: String) throws -> JITStore.Placement { JITStore.placement(check: try Self.record(line)) }
        XCTAssertEqual(JITStore.placement(check: nil), .hidden)
        XCTAssertEqual(try place(Self.checkLine(txm: "false")), .header)                       // no TXM
        XCTAssertEqual(try place(Self.checkLine(seen: #""legacy""#, tested: "true")), .header)  // tested signal
        XCTAssertEqual(try place(Self.checkLine(seen: #""both""#, tested: "true")), .header)
        XCTAssertEqual(try place(Self.checkLine(opened: true)), .header)                        // asked before
        // The owner's decision: the universal protocol alone waits for its phone test.
        XCTAssertEqual(try place(Self.checkLine(seen: #""universal""#, tested: "false")), .buildOptions)
        XCTAssertEqual(try place(Self.checkLine(seen: #""universal""#, tested: "true")), .header)
        XCTAssertEqual(try place(Self.checkLine(seen: #""none""#)), .buildOptions)
        XCTAssertEqual(try place(Self.checkLine(txm: "null")), .buildOptions)
    }

    /// A session that runs, as `disabledReason` is handed it.
    static func running(app: String = "example", appName: String = "Example", udid: String = JITStoreTests.udid,
                        deviceName: String = "Example iPhone") -> JITStore.Session {
        JITStore.Session(key: .init(app: app, udid: udid), appName: appName, deviceName: deviceName,
                         livecontainer: false)
    }

    func test_why_it_s_disabled() throws {
        func why(_ line: String, running: JITStore.Session? = nil, removing: Bool = false,
                 building: Bool = false) throws -> String? {
            JITStore.disabledReason(check: try Self.record(line), appName: "Example", deviceName: "Example iPhone",
                                    livecontainer: false, running: running, removing: removing,
                                    building: building)
        }
        XCTAssertNil(try why(Self.checkLine()))
        // S4: a device Graft couldn't read says so, not "isn't on it yet".
        XCTAssertEqual(try why(Self.checkLine(reachable: false)),
                       "Graft can't read Example iPhone. Unlock it, and tap Trust if it asks.")
        XCTAssertEqual(try why(Self.checkLine(connection: "network")),
                       "Connect Example iPhone with a USB cable to open Example with JIT.")
        XCTAssertEqual(try why(Self.checkLine(installed: "false")),
                       "Example isn't on Example iPhone yet. Build & Install it first.")
        XCTAssertEqual(try why(Self.checkLine(gta: "false")),
                       "Example's profile doesn't allow debugging, so it can't use JIT. Sign it with a "
                       + "development profile in Edit App, then Build & Install.")
        XCTAssertEqual(try why(Self.checkLine(ios: "17.2", iosOK: false)),
                       "Example iPhone needs iOS 17.4 or later to use JIT.")
        XCTAssertEqual(try why(Self.checkLine(), running: Self.running()),
                       "Graft is already opening Example with JIT on Example iPhone. Stop it first; "
                       + "Graft opens one app with JIT at a time.")
        XCTAssertEqual(try why(Self.checkLine(), removing: true),
                       "Graft is removing the developer disk image from Example iPhone. Wait for it to finish.")
        XCTAssertEqual(try why(Self.checkLine(), building: true), "Wait for the build to finish.")
    }

    /// LiveContainer not signed for debugging: the way on is the device
    /// page's LiveContainer button, named by where it is. There it reads Set
    /// up LiveContainer… or Update LiveContainer…, by account and release,
    /// so no one label is right on every account.
    func test_livecontainer_not_signed_for_debugging_names_the_button_by_where_it_is() throws {
        let reason = JITStore.disabledReason(
            check: try Self.record(Self.checkLine(gta: "false")), appName: "Example", deviceName: "iPhone 15 Pro",
            livecontainer: true, running: nil, building: false
        )
        XCTAssertEqual(reason, "LiveContainer on iPhone 15 Pro wasn't signed for debugging. Use the LiveContainer "
                       + "button on iPhone 15 Pro's page to install it again.")
    }

    /// The release review's first should-fix: with one app open with JIT,
    /// another app's button (or this app's, with another device picked)
    /// waits, naming the session that runs, rather than answering a press
    /// with that session's sheet. The app runs one session at a time.
    func test_while_a_session_runs_every_other_app_and_device_waits_naming_it() throws {
        let other = Self.running(app: "bravo", appName: "Bravo", udid: "0000XXXX-XXXXXXXXXXXXJIT2",
                                 deviceName: "Example iPad")
        let said = "Graft is already opening Bravo with JIT on Example iPad. Stop it first; "
            + "Graft opens one app with JIT at a time."
        XCTAssertEqual(JITStore.oneAtATime(other), said)
        for (app, device) in [("Example", "Example iPhone"), ("Bravo", "Example iPhone"), ("Example", "Example iPad")] {
            XCTAssertEqual(JITStore.disabledReason(check: try Self.record(Self.checkLine()), appName: app,
                                                   deviceName: device, livecontainer: false, running: other,
                                                   building: false), said, "\(app) on \(device)")
        }
    }

    /// `jit-check` for a device on the cable that Graft can't read, as the
    /// CLI now writes it (J2, `readiness.UNREAD`): the cable kept, and why in
    /// its `reachable` row, whose `fix` is `fix`. `connection: "null"` is an
    /// older CLI's record instead: no cable, its cable row failing, and no
    /// `reachable` row.
    static func unreadLine(connection: String = #""usb""#, fix: String = "Unlock it, then try again.") -> String {
        let rows = connection == "null"
            ? #"{"key":"usb","label":"USB cable","ok":false,"detail":"not connected","fix":"Connect Example iPhone with a USB cable.","blocking":true}"#
            : #"{"key":"usb","label":"USB cable","ok":true,"detail":"connected with a USB cable","fix":null,"blocking":true},{"key":"reachable","label":"Unlocked and trusted","ok":false,"detail":"locked","fix":"\#(fix)","blocking":true}"#
        return #"{"type":"jit-check","udid":"\#(udid)","device_name":null,"reachable":false,"ios_version":null,"product_type":null,"connection":\#(connection),"developer_mode":null,"ddi":null,"ddi_persists":null,"ddi_ours":false,"ddi_set_up_at":null,"txm":null,"txm_source":null,"ios_untested":false,"ready":false,"summary":"Unlocked and trusted: \#(fix)","checks":[\#(rows)],"app":{"name":"example","bundle_id":"com.example.app","delivery":"sideload","installed":null,"get_task_allow":null,"get_task_allow_source":null,"protocol_seen":null,"protocol_tested":null,"opened_before":false,"lc_bundle_id":null}}"#
    }

    /// J2: a device on the cable that Graft can't read is told what to do,
    /// as the CLI's `reachable` row says it (unlock it; after a refused
    /// Trust, plug it back in), not to connect a cable. From an older CLI's
    /// record, which can't say how it's connected, the device list's cable
    /// (`connectionType`) tells the two apart, and the app's own words say
    /// what to do.
    func test_a_device_on_the_cable_graft_can_t_read_is_told_what_to_do() throws {
        let unlock = "Graft can't read Example iPhone. Unlock it, then try again."
        let refused = "Unplug it and plug it back in, then tap Trust when it asks."
        let older = "Graft can't read Example iPhone. Unlock it, and tap Trust if it asks."
        let connect = "Connect Example iPhone with a USB cable to open Example with JIT."
        func why(_ line: String, cable: DeviceRecord.ConnectionType?) throws -> String? {
            JITStore.disabledReason(check: try Self.record(line), appName: "Example", deviceName: "Example iPhone",
                                    connectionType: cable, livecontainer: false, running: nil, building: false)
        }
        let unread = try Self.record(Self.unreadLine())
        XCTAssertEqual(unread.connection, "usb", "premise")
        XCTAssertFalse(unread.reachable, "premise")
        XCTAssertEqual(JITStore.placement(check: unread), .buildOptions, "premise: it's offered, in Build options")
        XCTAssertEqual(try why(Self.unreadLine(), cable: nil), unlock)
        XCTAssertEqual(try why(Self.unreadLine(fix: refused), cable: nil), "Graft can't read Example iPhone. " + refused)
        XCTAssertEqual(try why(Self.unreadLine(), cable: .network), unlock, "the check's own reading comes first")
        XCTAssertEqual(try why(Self.unreadLine(connection: "null"), cable: .usb), older)
        XCTAssertEqual(try why(Self.unreadLine(connection: "null"), cable: .network), connect)
        XCTAssertEqual(try why(Self.unreadLine(connection: "null"), cable: nil), connect)
        XCTAssertEqual(try why(Self.checkLine(connection: "network"), cable: .usb), connect,
                       "a check that says Wi-Fi is believed")
    }

    func test_a_check_is_kept_by_app_and_device() async throws {
        let (jit, cli) = try store("echo '\(Self.checkLine())'")
        await jit.refresh(app: "example", udid: Self.udid)
        XCTAssertEqual(cli.argv(), ["--json --jit-check --app example --device \(Self.udid)"])
        XCTAssertEqual(jit.check(app: "example", udid: Self.udid)?.ready, true)
        XCTAssertNil(jit.check(app: "other", udid: Self.udid))
        XCTAssertFalse(jit.unsupported)
    }

    /// The CLI shape before 2.5: no `--jit-check`. Click refuses the option
    /// (exit 2), and the app offers nothing rather than a button that fails.
    func test_an_older_cli_without_the_verb_hides_the_action() async throws {
        let (jit, _) = try store("echo 'Error: No such option: --jit-check' >&2; exit 2")
        await jit.refresh(app: "example", udid: Self.udid)
        XCTAssertTrue(jit.unsupported)
        XCTAssertEqual(JITStore.placement(check: jit.check(app: "example", udid: Self.udid)), .hidden)
    }

    /// An older graft isn't remembered until relaunch: each check asks
    /// again, and once the graft under the app answers, its check is used.
    func test_an_older_cli_is_asked_again_and_a_newer_one_is_heard() async throws {
        let marker = FileManager.default.temporaryDirectory.appending(path: "jit_newer_\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: marker) }
        let (jit, cli) = try store("""
            if [ -f '\(marker.path)' ]; then
              echo '\(Self.checkLine())'
            else
              echo 'Error: No such option: --jit-check' >&2; exit 2
            fi
            """)
        await jit.refresh(app: "example", udid: Self.udid)
        XCTAssertTrue(jit.unsupported, "premise: an older graft")
        await jit.refresh(app: "example", udid: Self.udid)
        XCTAssertEqual(cli.argv().count, 2, "asked again")
        try Data().write(to: marker)
        await jit.refresh(app: "example", udid: Self.udid)
        XCTAssertFalse(jit.unsupported)
        XCTAssertEqual(jit.check(app: "example", udid: Self.udid)?.ready, true)
        XCTAssertEqual(JITStore.placement(check: jit.check(app: "example", udid: Self.udid)), .buildOptions)
    }

    func test_a_failed_check_of_a_cli_that_has_the_verb_isn_t_read_as_an_older_cli() async throws {
        let (jit, _) = try store("echo 'error: app example is not configured' >&2; exit 2")
        await jit.refresh(app: "example", udid: Self.udid)
        XCTAssertFalse(jit.unsupported)
        XCTAssertNil(jit.check(app: "example", udid: Self.udid))
    }

    func test_the_device_on_the_build_bar() throws {
        let a = try Self.device("0000XXXX-XXXXXXXXXXXXXXXA")
        let b = try Self.device("0000XXXX-XXXXXXXXXXXXXXXB", isDefault: true)
        let c = try Self.device("0000XXXX-XXXXXXXXXXXXXXXC")
        XCTAssertEqual(JITStore.device(pick: a.udid, devices: [a, b])?.udid, a.udid)
        XCTAssertEqual(JITStore.device(pick: nil, devices: [a, b])?.udid, b.udid)
        XCTAssertEqual(JITStore.device(pick: nil, devices: [a])?.udid, a.udid)
        XCTAssertNil(JITStore.device(pick: nil, devices: [a, c]))
        XCTAssertNil(JITStore.device(pick: "0000XXXX-XXXXXXXXXXXXXXXZ", devices: [a, b]))
    }

    /// S6, S7: an update or a re-install of an app open with JIT waits, as
    /// Build & Install does; the install would close it. The reason names
    /// the app as the sidebar does.
    func test_build_and_install_updates_and_re_installs_wait_while_its_app_is_open_with_jit() async throws {
        XCTAssertEqual(JITStore.buildWait(appName: "Example", running: true),
                       "Graft is opening Example with JIT. Stop it first; an install would close it.")
        XCTAssertNil(JITStore.buildWait(appName: "Example", running: false))
        let (jit, _) = try store("echo '{\"type\":\"jit-waiting\",\"for\":\"request\"}'; /bin/sleep 5")
        jit.start(app: "example", appName: "Example", device: try Self.device(), livecontainer: false)
        XCTAssertTrue(jit.isRunning(app: "example"))
        XCTAssertFalse(jit.isRunning(app: "other"))
        XCTAssertEqual(jit.waitReason(apps: ["other", "example"]),
                       "Graft is opening Example with JIT. Stop it first; an install would close it.")
        XCTAssertNil(jit.waitReason(apps: ["other"]))
        jit.quitStop()
        await jit.waitForEnd()
        XCTAssertNil(jit.waitReason(apps: ["example"]))
    }

    /// A refusal the CLI writes (`command.CANT_TELL`, for an image Graft has no record of).
    static let cantTell = "Graft can't tell whether the developer disk image on this device is the one it set up: "
        + "it has no record of setting one up here, so Graft leaves it"

    func test_remove_runs_holds_a_quit_and_says_why_it_didn_t() async throws {
        let refused = #"{"type":"jit-ddi-removed","udid":"\#(Self.udid)","removed":false,"reason":"\#(Self.cantTell)"}"#
        let hold = TerminationHold(control: InertControl())
        // A heredoc, not `echo '…'`: the reason's "didn't" would end the quote.
        let cli = try ScriptCLI("""
            /bin/sleep 0.3
            cat <<'EOF'
            \(refused)
            EOF
            """, test: self)
        let jit = JITStore(runner: cli.runner, hold: hold, stopGrace: 1)
        let removal = Task { await jit.removeDDI(udid: Self.udid) }
        await eventually({ jit.removing == Self.udid }, "in flight")
        XCTAssertEqual(hold.reasonsWithoutStop, [TerminationHold.removingDiskImage])
        XCTAssertEqual(jit.removeRefusal(udid: Self.udid), "Graft is already removing the developer disk image.")
        await removal.value
        XCTAssertNil(jit.removing)
        XCTAssertEqual(hold.reasons, [])
        XCTAssertEqual(jit.removeErrors[Self.udid], Self.cantTell)
        XCTAssertTrue(cli.argv().contains("--json --jit-remove-ddi --device \(Self.udid)"))

        let failing = try ScriptCLI("echo 'error: the device went away' >&2; exit 1", test: self)
        let other = JITStore(runner: failing.runner, hold: hold, stopGrace: 1)
        await other.removeDDI(udid: Self.udid)
        XCTAssertEqual(other.removeErrors[Self.udid], CLIFailure.summary(exitCode: 1, stderr: "error: the device went away\n"))
    }

    func test_remove_waits_for_a_session_on_the_device() async throws {
        let (jit, cli) = try store("echo '{\"type\":\"jit-waiting\",\"for\":\"request\"}'; /bin/sleep 5")
        jit.start(app: "example", appName: "Example", device: try Self.device(), livecontainer: false)
        XCTAssertEqual(jit.removeRefusal(udid: Self.udid), "Stop Open with JIT on this device first.")
        XCTAssertNil(jit.removeRefusal(udid: "0000XXXX-XXXXXXXXXXXXXXXB"))
        await jit.removeDDI(udid: Self.udid)
        XCTAssertFalse(cli.argv().contains { $0.contains("--jit-remove-ddi") })
        jit.quitStop()
        await jit.waitForEnd()
    }

    /// A stand-in graft: `--jit-check` answers `checkLine()`; `--jit` waits
    /// for the app to ask until a Stop (SIGTERM).
    static var checksAndWaits: String {
        """
        case "$*" in
          *--jit-check*) echo '\(checkLine())'; exit 0 ;;
        esac
        trap 'kill $! 2>/dev/null; exit 143' TERM
        echo '{"type":"jit-waiting","for":"request"}'
        /bin/sleep 30 & wait $!
        """
    }

    /// The release review: a second press, for another app or another
    /// device, while a session runs, is refused: it neither shows the
    /// running session's sheet in its place nor takes its session line
    /// away. A press for the running session's own app and device brings
    /// its sheet back.
    func test_a_press_for_another_app_or_device_while_one_runs_is_refused() async throws {
        let (jit, _) = try store(Self.checksAndWaits)
        let device = try Self.device()
        let other = try Self.device("0000XXXX-XXXXXXXXXXXXJIT2")
        XCTAssertTrue(jit.start(app: "example", appName: "Example", device: device, livecontainer: false))
        jit.hide()
        XCTAssertFalse(jit.open(app: "bravo", appName: "Bravo", device: device, livecontainer: false))
        XCTAssertFalse(jit.open(app: "example", appName: "Example", device: other, livecontainer: false))
        XCTAssertNil(jit.sheetFor, "no sheet came up for either press")
        XCTAssertEqual(jit.session?.hidden, true, "the session line stays")
        XCTAssertEqual(jit.session?.key, JITStore.Key(app: "example", udid: Self.udid))
        XCTAssertTrue(jit.open(app: "example", appName: "Example", device: device, livecontainer: false))
        XCTAssertEqual(jit.sheetFor, JITStore.Key(app: "example", udid: Self.udid))
        XCTAssertEqual(jit.session?.hidden, false)
        jit.quitStop()
        await jit.waitForEnd()
    }

    /// The release review: no `--jit-check` reaches the session's device
    /// while the session runs (one racing its disk image can forget Graft's
    /// record of it); another device is checked as ever, and the session's
    /// once it ends.
    func test_no_check_runs_on_the_session_s_device_while_it_runs() async throws {
        let (jit, cli) = try store(Self.checksAndWaits)
        let other = "0000XXXX-XXXXXXXXXXXXJIT2"
        XCTAssertTrue(jit.start(app: "example", appName: "Example", device: try Self.device(), livecontainer: false))
        await eventually({ jit.session?.phase == .waiting }, "waiting")
        await jit.refresh(app: "example", udid: Self.udid)
        await jit.refresh(app: "bravo", udid: Self.udid)
        await jit.refresh(app: nil, udid: Self.udid)
        await jit.refresh(app: "example", udid: other)
        XCTAssertEqual(cli.argv().filter { $0.contains("--jit-check") },
                       ["--json --jit-check --app example --device \(other)"])
        jit.quitStop()
        await jit.waitForEnd()
        await eventually({ cli.argv().contains("--json --jit-check --device \(Self.udid)") },
                         "the session's device is checked once it ends")
    }
}
