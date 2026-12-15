import Combine
import XCTest
@testable import Graft

/// Graft 2.4 B1 (spec §3): the switch, the read-only jailbreak probe kept per
/// device with its time, when the device page shows the Decrypt card, what
/// the card leads with, and the setup sheet's rows.
@MainActor
final class JailbreakDumpingTests: XCTestCase {
    /// The offer points to the switch by the Settings row it's in, never by
    /// the switch's own label, which is no place in Settings.
    func testTheOfferNamesTheJailbreakSection() {
        XCTAssertTrue(DeviceDetailView.offerHelp.contains("Settings › \(JailbreakDumpingSection.sectionTitle)"),
                      DeviceDetailView.offerHelp)
        XCTAssertFalse(DeviceDetailView.offerHelp.contains(JailbreakDumpingSection.title), DeviceDetailView.offerHelp)
        XCTAssertEqual(DeviceDetailView.offerLine(kind: "iPhone"), "This iPhone appears to be jailbroken.")
    }

    func testTheSwitchIsOffByDefaultAndRemembered() {
        let defaults = throwawayDefaults("JailbreakDumpingTests")
        XCTAssertFalse(DumpSetting.isOn(defaults))
        DumpSetting.set(true, defaults)
        XCTAssertTrue(DumpSetting.isOn(defaults))
    }

    // MARK: Detection (Task 8)

    private static func probeLine(_ jailbroken: String, reason: String = "null",
                                  banner: String = "null", at: String = "2026-11-28T21:00:00Z") -> String {
        #"{"type":"jailbreak-probe","device":"U","ssh_banner":\#(banner),"jailbroken":\#(jailbroken),"reason":\#(reason),"checked_at":"\#(at)"}"#
    }

    /// `sh -c` printing a probe's answer, after `sleep` seconds.
    private static func answering(_ line: String, after sleep: Double = 0) -> [String] {
        ["-c", (sleep > 0 ? "sleep \(sleep); " : "") + "printf '%s\\n' '\(line)'"]
    }

    private static func time(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// A stand-in `graft` that prints `line`, and logs its argv.
    private func printing(_ line: String) throws -> ScriptCLI {
        try ScriptCLI("printf '%s\\n' '\(line)'", test: self)
    }

    func testAProbeIsCachedWithItsTime() async throws {
        let cli = try printing(Self.probeLine("true", banner: #""SSH-2.0-OpenSSH_9.7""#))
        let store = DeviceAppsStore(runner: cli.runner)
        await store.detectJailbreak(udid: "U")
        let seen = store.sightings["U"]
        XCTAssertEqual(seen?.jailbroken, true)
        XCTAssertEqual(seen?.checkedAt, ISO8601DateFormatter().date(from: "2026-11-28T21:00:00Z"))
        XCTAssertEqual(cli.argv(), [[Flag.json, Flag.jailbreakProbe, Flag.device, "U"].joined(separator: " ")])
    }

    func testAStockDeviceIsKeptAsNotJailbroken() async throws {
        let store = DeviceAppsStore(runner: try printing(Self.probeLine("false")).runner)
        await store.detectJailbreak(udid: "U")
        XCTAssertEqual(store.sightings["U"]?.jailbroken, false)
    }

    func testAFailedProbeKeepsNothing() async throws {
        let store = DeviceAppsStore(runner: try ScriptCLI("exit 1", test: self).runner)
        await store.detectJailbreak(udid: "U")
        XCTAssertNil(store.sightings["U"], "unknown, not 'not jailbroken'")
    }

    func testAProbeThatCouldntAskKeepsNothing() async throws {
        let store = DeviceAppsStore(runner: try printing(Self.probeLine("null", reason: #""no_tunnel""#)).runner)
        await store.detectJailbreak(udid: "U")
        XCTAssertNil(store.sightings["U"], "a nil answer is unknown, not 'not jailbroken'")
    }

    /// A probe that fails or couldn't ask says nothing new about the device,
    /// so the last definite answer stands: a jailbroken device whose tunnel
    /// didn't come up once keeps its card.
    func testAFailedOrUnknownProbeKeepsTheLastAnswer() async throws {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = DeviceAppsStore(runner: sh)
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(Self.probeLine("true")))
        XCTAssertEqual(store.sightings["U"]?.jailbroken, true, "premise")
        await store.detectJailbreak(udid: "U", argsOverride: ["-c", "exit 1"])
        XCTAssertEqual(store.sightings["U"]?.jailbroken, true, "a failed probe")
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(
            Self.probeLine("null", reason: #""no_tunnel""#, at: "2026-11-28T21:05:00Z")))
        XCTAssertEqual(store.sightings["U"]?.jailbroken, true, "a probe that couldn't ask")
        XCTAssertEqual(store.sightings["U"]?.checkedAt, Self.time("2026-11-28T21:00:00Z"),
                       "still the answer's own time")
    }

    /// A definite answer seen later replaces the last one, yes or no.
    func testALaterAnswerReplacesTheLastOne() async throws {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = DeviceAppsStore(runner: sh)
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(Self.probeLine("true")))
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(
            Self.probeLine("false", at: "2026-11-28T21:00:10Z")))
        XCTAssertEqual(store.sightings["U"], JailbreakSighting(
            jailbroken: false, checkedAt: Self.time("2026-11-28T21:00:10Z")))
    }

    /// The answer seen last wins, not the probe that finished last: one seen
    /// earlier, arriving after, doesn't replace it.
    func testAnEarlierAnswerDoesNotReplaceALaterOne() async throws {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = DeviceAppsStore(runner: sh)
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(
            Self.probeLine("true", at: "2026-11-28T21:00:10Z")))
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(Self.probeLine("false")))
        XCTAssertEqual(store.sightings["U"]?.jailbroken, true)
    }

    /// Two probes of one device overlap (on connect, and as its page opens):
    /// the slower one, with the earlier answer, doesn't overwrite the newer.
    func testAnOlderProbeFinishingLastDoesNotOverwriteANewerOne() async throws {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = DeviceAppsStore(runner: sh)
        async let older: Void = store.detectJailbreak(
            udid: "U", argsOverride: Self.answering(Self.probeLine("false"), after: 0.6))
        try await Task.sleep(nanoseconds: 100_000_000)
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(
            Self.probeLine("true", at: "2026-11-28T21:00:05Z")))
        await older
        XCTAssertEqual(store.sightings["U"]?.jailbroken, true)
    }

    /// The newest probe canceled (its page closed) costs the answer an older
    /// one brings back: it was asked, and nothing newer was learned.
    func testACanceledNewerProbeDoesNotCostAnOlderOnesAnswer() async throws {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = DeviceAppsStore(runner: sh)
        async let older: Void = store.detectJailbreak(
            udid: "U", argsOverride: Self.answering(Self.probeLine("true"), after: 0.5))
        try await Task.sleep(nanoseconds: 100_000_000)
        let newer = Task {
            await store.detectJailbreak(udid: "U", argsOverride: Self.answering(
                Self.probeLine("false", at: "2026-11-28T21:00:10Z"), after: 5))
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        newer.cancel()
        await newer.value
        await older
        XCTAssertEqual(store.sightings["U"]?.jailbroken, true)
    }

    /// `sightings` is published only when an answer changes it: a probe that
    /// learns nothing redraws no page.
    func testAProbeThatChangesNothingPublishesNothing() async throws {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = DeviceAppsStore(runner: sh)
        var published = 0
        let watch = store.$sightings.dropFirst().sink { _ in published += 1 }
        defer { watch.cancel() }
        await store.detectJailbreak(udid: "U", argsOverride: ["-c", "exit 1"])
        XCTAssertEqual(published, 0, "a failed probe with nothing to keep")
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(Self.probeLine("true")))
        XCTAssertEqual(published, 1, "premise: an answer is published")
        await store.detectJailbreak(udid: "U", argsOverride: ["-c", "exit 1"])
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(
            Self.probeLine("null", reason: #""no_tunnel""#)))
        await store.detectJailbreak(udid: "U", argsOverride: Self.answering(Self.probeLine("true")))
        XCTAssertEqual(published, 1, "a failed, an unknown and the same answer again")
    }

    /// The clock a case moves (`DeviceAppsStore`'s `now`).
    private final class Clock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    /// A device dropping in and out over Wi-Fi isn't asked again each time it
    /// comes back: the connect probe waits five minutes after an answer.
    func testTheConnectProbeSkipsADeviceCheckedWithinFiveMinutes() async throws {
        let cli = try printing(Self.probeLine("true"))
        let clock = Clock(Self.time("2026-11-28T21:04:00Z"))
        let store = DeviceAppsStore(runner: cli.runner, now: { clock.now })
        await store.detectJailbreakOnConnect(udid: "U")
        XCTAssertEqual(cli.argv().count, 1, "no answer yet: asked")
        XCTAssertEqual(store.sightings["U"]?.jailbroken, true, "premise: answered at 21:00:00")
        await store.detectJailbreakOnConnect(udid: "U")
        XCTAssertEqual(cli.argv().count, 1, "answered four minutes ago: not asked")
        clock.now = Self.time("2026-11-28T21:05:00Z")
        await store.detectJailbreakOnConnect(udid: "U")
        XCTAssertEqual(cli.argv().count, 2, "five minutes on: asked again")
    }

    /// A no cools down as a yes does: both are answers.
    func testTheConnectProbeWaitsAfterANoToo() async throws {
        let cli = try printing(Self.probeLine("false"))
        let store = DeviceAppsStore(runner: cli.runner, now: { Self.time("2026-11-28T21:01:00Z") })
        await store.detectJailbreakOnConnect(udid: "U")
        await store.detectJailbreakOnConnect(udid: "U")
        XCTAssertEqual(cli.argv().count, 1)
    }

    /// The connect probe that couldn't ask leaves nothing to wait on: the
    /// next connect asks again.
    func testAConnectProbeThatCouldntAskIsTriedAgain() async throws {
        let cli = try printing(Self.probeLine("null", reason: #""no_tunnel""#))
        let store = DeviceAppsStore(runner: cli.runner, now: { Self.time("2026-11-28T21:01:00Z") })
        await store.detectJailbreakOnConnect(udid: "U")
        await store.detectJailbreakOnConnect(udid: "U")
        XCTAssertEqual(cli.argv().count, 2)
    }

    /// Opening the page always asks: the person is looking.
    func testThePageOpenProbeAlwaysAsks() async throws {
        let cli = try printing(Self.probeLine("true"))
        let store = DeviceAppsStore(runner: cli.runner, now: { Self.time("2026-11-28T21:00:30Z") })
        await store.detectJailbreak(udid: "U")
        await store.detectJailbreak(udid: "U")
        XCTAssertEqual(cli.argv().count, 2)
    }

    func testWhenTheConnectProbeIsDue() {
        let seen = JailbreakSighting(jailbroken: true, checkedAt: Self.time("2026-11-28T21:00:00Z"))
        XCTAssertTrue(DeviceAppsStore.connectProbeIsDue(nil, now: Self.time("2026-11-28T21:00:00Z")))
        XCTAssertFalse(DeviceAppsStore.connectProbeIsDue(seen, now: Self.time("2026-11-28T21:04:59Z")))
        XCTAssertTrue(DeviceAppsStore.connectProbeIsDue(seen, now: Self.time("2026-11-28T21:05:00Z")))
        XCTAssertTrue(DeviceAppsStore.connectProbeIsDue(seen, now: Self.time("2026-11-28T20:59:00Z")),
                      "an answer from the future: the clock was set back")
        XCTAssertEqual(DeviceAppsStore.connectCooldown, 300)
    }

    /// Each device's answer is its own.
    func testTwoDevicesKeepTheirOwnAnswers() async throws {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let store = DeviceAppsStore(runner: sh)
        await store.detectJailbreak(udid: "A", argsOverride: ["-c", "printf '%s\\n' '\(Self.probeLine("true"))'"])
        await store.detectJailbreak(udid: "B", argsOverride: ["-c", "printf '%s\\n' '\(Self.probeLine("false"))'"])
        XCTAssertEqual(store.sightings["A"]?.jailbroken, true)
        XCTAssertEqual(store.sightings["B"]?.jailbroken, false)
    }

    // MARK: The card on the device page (Task 9)

    func testWhenTheCardShows() {
        let seen = JailbreakSighting(jailbroken: true, checkedAt: .now)
        let stock = JailbreakSighting(jailbroken: false, checkedAt: .now)
        XCTAssertEqual(DeviceDetailView.decryptCard(switchOn: false, sighting: nil), .hidden)
        XCTAssertEqual(DeviceDetailView.decryptCard(switchOn: false, sighting: stock), .hidden)
        XCTAssertEqual(DeviceDetailView.decryptCard(switchOn: false, sighting: seen), .shownWithOffer)
        XCTAssertEqual(DeviceDetailView.decryptCard(switchOn: true, sighting: nil), .shown)
        XCTAssertEqual(DeviceDetailView.decryptCard(switchOn: true, sighting: seen), .shown)
        XCTAssertEqual(DeviceDetailView.decryptCard(switchOn: true, sighting: stock), .shown)
    }

    // MARK: The card (Task 10)

    func testADumpNeverNamesABackend() {
        for bundleId in ["com.example.app", nil] {
            let argv = DeviceAppsStore.decryptArgs(bundleId: bundleId, device: "U",
                                                   extensions: .automatic, verbose: false)
            XCTAssertFalse(argv.contains(Flag.decryptBackend), "\(argv)")
        }
    }

    func testTheCardLeadsWithTheCLIsSummary() {
        XCTAssertEqual(DeviceDecryptSection.headline(summary: "Ready to try with bagbak — untested against frida-server 17",
                                                     canDumpFromList: true),
                       "Ready to try with bagbak — untested against frida-server 17")
        XCTAssertEqual(DeviceDecryptSection.headline(summary: nil, canDumpFromList: true), "Ready")
        XCTAssertEqual(DeviceDecryptSection.headline(summary: nil, canDumpFromList: false), "Not ready")
    }

    func testNoPasswordPutsTheButtonUpFront() {
        XCTAssertTrue(DeviceDecryptSection.offersPasswordUpFront(
            [.testing(key: "ssh", ok: false, reason: "no_password")]))
        XCTAssertFalse(DeviceDecryptSection.offersPasswordUpFront(
            [.testing(key: "ssh", ok: false, reason: "login_rejected")]), "the header's button does")
        XCTAssertFalse(DeviceDecryptSection.offersPasswordUpFront(
            [.testing(key: "frida", ok: false, reason: "no_password")]), "the ssh check's reason only")
        XCTAssertFalse(DeviceDecryptSection.offersPasswordUpFront([]))
    }

    /// Set root password… is offered for the two failures it fixes, and
    /// never for a refused key, whose fix is the key (`key_rejected`).
    func testWhereTheCardOffersAPassword() {
        func button(_ reason: String?, ok: Bool = false) -> DeviceDecryptSection.PasswordButton {
            DeviceDecryptSection.passwordButton([.testing(key: "ssh", ok: ok, reason: reason)])
        }
        XCTAssertEqual(button("no_password"), .upFront)
        XCTAssertEqual(button("login_rejected"), .header)
        XCTAssertEqual(button("key_rejected"), .notOffered)
        XCTAssertEqual(button("no_server"), .notOffered)
        XCTAssertEqual(button(nil), .header, "a CLI older than `reason`")
        XCTAssertEqual(button(nil, ok: true), .details, "logged in: how the password is changed (spec §7.8)")
        XCTAssertEqual(DeviceDecryptSection.passwordButton([]), .details, "no answer yet")
    }

    func testARefusedKeysRowOffersNoPassword() {
        let rows = SetupJailbreakDumpingSheet.rows(
            checks: [.testing(key: "ssh", ok: false, reason: "key_rejected", label: "SSH login",
                              fix: "check GRAFT_SSH_KEY names the key")],
            setup: nil)
        XCTAssertEqual(rows.map(\.title), ["SSH login"])
        XCTAssertEqual(rows.first?.detail, "check GRAFT_SSH_KEY names the key")
        XCTAssertEqual(rows.first?.offersPassword, false)
    }

    /// Set root password…'s Save stores it, closes the sheet, then asks the
    /// device again: the card's answer is the one that asked for a password.
    func testSavingThePasswordChecksTheDeviceAgain() async throws {
        // Reads stdin only where the password comes in: a run given no input
        // inherits the test host's stdin.
        let cli = try ScriptCLI(#"case "$*" in *--set-ssh-password*) cat > /dev/null ;; esac"#, test: self)
        let devices = DevicesStore(runner: cli.runner)
        let apps = DeviceAppsStore(runner: cli.runner)
        var closed = 0
        await DeviceDetailView.saveSSHPassword("example-password", udid: "U", devices: devices,
                                               deviceApps: apps, close: { closed += 1 })
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(cli.argv(), [
            [Flag.setSSHPassword, Flag.device, "U"].joined(separator: " "),
            [Flag.json, Flag.decryptCheck, Flag.device, "U"].joined(separator: " "),
        ])
        XCTAssertNil(devices.lastError)
    }

    /// A save that failed changed nothing on the device: the sheet closes on
    /// the error, and nothing is asked.
    func testAFailedSaveChecksNothing() async throws {
        let cli = try ScriptCLI(
            #"case "$*" in *--set-ssh-password*) cat > /dev/null; echo 'could not store it' >&2; exit 1 ;; esac"#,
            test: self)
        let devices = DevicesStore(runner: cli.runner)
        let apps = DeviceAppsStore(runner: cli.runner)
        var closed = 0
        await DeviceDetailView.saveSSHPassword("example-password", udid: "U", devices: devices,
                                               deviceApps: apps, close: { closed += 1 })
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(cli.argv(), [[Flag.setSSHPassword, Flag.device, "U"].joined(separator: " ")])
        XCTAssertNotNil(devices.lastError)
    }

    func testLastCheckedReadsAsTimeAgo() {
        let line = DeviceDecryptSection.lastChecked(JailbreakSighting(jailbroken: true,
                                                    checkedAt: Date(timeIntervalSinceNow: -3600)))
        XCTAssertTrue(line.hasPrefix("Jailbreak checked "), line)
        XCTAssertFalse(line.contains("just now"), line)
        XCTAssertTrue(DeviceDecryptSection.lastChecked(
            JailbreakSighting(jailbroken: false, checkedAt: .now)).hasPrefix("Jailbreak checked just now"))
    }

    // MARK: Set up jailbreak dumping (Task 11)

    func testTheCardOffersSetUpWhileNothingCanDumpOrThereAreSteps() throws {
        func record(canDump: Bool, setup: Bool) throws -> DecryptCheckRecord {
            let steps = setup ? #","frida_server_setup":{"deb":"d","sha256":"s","tested":true,"steps":["x"]}"# : ""
            let json = #"{"type":"decrypt-check","ready":false,"can_dump_from_list":\#(canDump),"checks":[],"backends":[]\#(steps)}"#
            return try JSONDecoder().decode(DecryptCheckRecord.self, from: Data(json.utf8))
        }
        XCTAssertTrue(DeviceDecryptSection.offersSetup(try record(canDump: false, setup: false)))
        XCTAssertTrue(DeviceDecryptSection.offersSetup(try record(canDump: true, setup: true)),
                      "Ready to try, on a frida-server that hasn't dumped")
        XCTAssertFalse(DeviceDecryptSection.offersSetup(try record(canDump: true, setup: false)))
    }

    func testTheRowsComeFromTheCheckAndTheSetup() {
        let setup = FridaServerSetup(deb: "frida_16.6.6_iphoneos-arm.deb", sha256: "e0a5", tested: false,
                                     steps: ["curl -fLO x", "echo 'e0a5  f' | shasum -a 256 -c -"])
        let rows = SetupJailbreakDumpingSheet.rows(
            checks: [.testing(key: "ssh", ok: false, reason: "no_password")], setup: setup)
        XCTAssertEqual(rows.map(\.title), ["frida-server 16.6.6", "Root password"])
        XCTAssertEqual(rows.first?.caveat, "untested on a rootful device")
        XCTAssertEqual(rows.first?.commands, setup.steps)
        XCTAssertEqual(rows.map(\.offersPassword), [false, true])
    }

    func testATestedDebHasNoCaveat() {
        let setup = FridaServerSetup(deb: "frida_16.6.6_iphoneos-arm64.deb", sha256: "2049", tested: true, steps: ["x"])
        XCTAssertNil(SetupJailbreakDumpingSheet.rows(checks: [], setup: setup).first?.caveat)
    }

    /// The release session's review of the steps: what a failed `dpkg -i`
    /// leaves, and the two ways out.
    func testTheFridaRowSaysWhatToDoWhenDpkgFails() {
        let setup = FridaServerSetup(deb: "frida_16.6.6_iphoneos-arm64.deb", sha256: "2049", tested: true, steps: ["x"])
        let row = SetupJailbreakDumpingSheet.rows(checks: [], setup: setup, deviceName: "iPhone XS").first
        // The line above the commands (spec §7.8): short, and it keeps the
        // SHA-256 check and the root install.
        XCTAssertEqual(row?.detail, "Run these in Terminal on this Mac, in order. They check the file's SHA-256, "
                       + "then install it as root on iPhone XS.")
        // The recovery sits behind the disclosure "If dpkg -i fails".
        XCTAssertEqual(row?.recoveryTitle, "If dpkg -i fails")
        let recovery = row?.recovery ?? ""
        XCTAssertEqual(recovery, "The old frida-server stays installed and running, but unheld. Fix apt (often "
                       + "apt-get -f install), then run the last step again, or hold it again with "
                       + "apt-mark hold re.frida.server.")
        XCTAssertFalse(row?.detail.contains("apt-mark") ?? true, "the recovery is not in the line")
        XCTAssertEqual(row?.commands, ["x"])
        XCTAssertNil(SetupJailbreakDumpingSheet.rows(
            checks: [.testing(key: "ssh", ok: false, reason: "no_password")], setup: nil).first?.recovery,
                     "only the frida row has a disclosure")
    }

    /// Spec §7.8: the sheet's intro, its empty answer and its heading.
    func testTheSheetsWords() throws {
        XCTAssertEqual(SetupJailbreakDumpingSheet.title, "Set up jailbreak dumping")
        XCTAssertEqual(SetupJailbreakDumpingSheet.intro,
                       "Graft doesn't run these steps. Run them in Terminal, then click Check again.")
        XCTAssertEqual(SetupJailbreakDumpingSheet.noAnswer, "The check returned no result. Click Check again.")
        XCTAssertEqual(SetupJailbreakDumpingSheet.notReadyTitle, "No dump tool is ready")
        let r = try Self.readiness(canDump: false)
        XCTAssertEqual(SetupJailbreakDumpingSheet.rows(for: r).map(\.title), ["No dump tool is ready"])
    }

    /// Spec §7.8: the root password sheet's title, body and note.
    func testTheRootPasswordSheetsWords() {
        XCTAssertEqual(SSHPasswordSheet.title, "Root password")
        XCTAssertEqual(SSHPasswordSheet.body(deviceName: "iPhone XS"),
                       "Graft uses this password to copy apps from iPhone XS over SSH. The stock jailbreak "
                       + "default is alpine.")
        XCTAssertEqual(SSHPasswordSheet.note, "Saved in your login keychain for this device only.")
    }

    func testSettingsCaptionForTheDumpSwitch() {
        XCTAssertEqual(JailbreakDumpingSection.note,
                       "Adds Dump an app to device pages. Graft also checks each device for an SSH server, "
                       + "without logging in.")
    }

    /// With no type known (nothing stored to log in with), the root password
    /// comes first; the check names no other failure the sheet leaves out.
    func testWithNoSetupThePasswordComesFirst() {
        let rows = SetupJailbreakDumpingSheet.rows(
            checks: [.testing(key: "ssh", ok: false, reason: "no_password"),
                     .testing(key: "foreground", ok: false, reason: nil),
                     .testing(key: "frida", ok: false, reason: nil, label: "frida", fix: "start it")],
            setup: nil)
        XCTAssertEqual(rows.map(\.title), ["Root password", "frida"])
        XCTAssertEqual(rows.last?.detail, "start it")
    }

    /// The SSH check's other failures keep their own words, and a refused
    /// password offers the same button.
    func testOtherSSHFailuresAreRowsInTheCLIsWords() {
        let rejected = SetupJailbreakDumpingSheet.rows(
            checks: [.testing(key: "ssh", ok: false, reason: "login_rejected", label: "SSH login", fix: "set it again")],
            setup: nil)
        XCTAssertEqual(rejected.map(\.title), ["SSH login"])
        XCTAssertEqual(rejected.first?.detail, "set it again")
        XCTAssertEqual(rejected.first?.offersPassword, true)
        let noServer = SetupJailbreakDumpingSheet.rows(
            checks: [.testing(key: "ssh", ok: false, reason: "no_server", label: "SSH login", fix: "install OpenSSH")],
            setup: nil)
        XCTAssertEqual(noServer.first?.offersPassword, false)
        XCTAssertTrue(SetupJailbreakDumpingSheet.rows(
            checks: [.testing(key: "ssh", ok: true, reason: nil)], setup: nil).isEmpty)
    }

    private static func readiness(canDump: Bool, backends: String = "[]",
                                  checks: String = #"[{"key":"ssh","label":"SSH login","ok":true,"detail":"authenticated as root","fix":null}]"#,
                                  summary: String = "null") throws -> DecryptCheckRecord {
        let json = #"{"type":"decrypt-check","ready":false,"can_dump_from_list":\#(canDump),"checks":\#(checks),"backends":\#(backends),"summary":\#(summary)}"#
        return try JSONDecoder().decode(DecryptCheckRecord.self, from: Data(json.utf8))
    }

    /// Every check passes and there are no frida-server steps, yet nothing
    /// can dump: each tool's own reason is what's missing, and the sheet
    /// doesn't say "Nothing is missing.".
    func testWhileNothingCanDumpTheToolsSayWhy() throws {
        let r = try Self.readiness(canDump: false, backends: #"[{"name":"frida-ios-dump","usable":false,"reason":"is not set up","note":"run these to set it up"},{"name":"bagbak","usable":false,"reason":"needs Node","note":null}]"#)
        XCTAssertTrue(SetupJailbreakDumpingSheet.rows(checks: r.checks, setup: nil).isEmpty,
                      "premise: the checks and the setup name nothing")
        let rows = SetupJailbreakDumpingSheet.rows(for: r)
        XCTAssertEqual(rows.map(\.title), [SetupJailbreakDumpingSheet.toolsTitle])
        XCTAssertEqual(rows.first?.detail,
                       "frida-ios-dump: is not set up\nrun these to set it up\nbagbak: needs Node")
        XCTAssertEqual(rows.first?.detail,
                       DeviceDecryptSection.backendLines(r.backends).map(\.text).joined(separator: "\n"),
                       "the card's own lines")
        XCTAssertFalse(SetupJailbreakDumpingSheet.saysNothingIsMissing(r))
    }

    /// Nothing can dump and no tool says why: the CLI's summary, rather than
    /// a sheet that reads as done.
    func testWithNoReasonAtAllTheSummaryIsTheRow() throws {
        let r = try Self.readiness(canDump: false, summary: #""frida-server is not reachable""#)
        XCTAssertEqual(SetupJailbreakDumpingSheet.rows(for: r).map(\.detail), ["frida-server is not reachable"])
        XCTAssertFalse(SetupJailbreakDumpingSheet.saysNothingIsMissing(r))
    }

    /// Something can dump: the tools' caveats are the card's, not missing
    /// pieces, and with nothing else to do the sheet says so.
    func testNothingIsMissingOnlyWhenSomethingCanDump() throws {
        let r = try Self.readiness(canDump: true, backends: #"[{"name":"frida-ios-dump","usable":true,"reason":null,"note":null},{"name":"bagbak","usable":false,"reason":"needs Node","note":null}]"#)
        XCTAssertTrue(SetupJailbreakDumpingSheet.rows(for: r).isEmpty)
        XCTAssertTrue(SetupJailbreakDumpingSheet.saysNothingIsMissing(r))
        let blocked = try Self.readiness(
            canDump: true, checks: #"[{"key":"ssh","label":"SSH login","ok":false,"detail":"d","fix":"f","reason":"login_rejected"}]"#)
        XCTAssertFalse(SetupJailbreakDumpingSheet.saysNothingIsMissing(blocked), "a row is left")
    }

    func testTheTitleIsTheDebsOwnVersion() {
        XCTAssertEqual(SetupJailbreakDumpingSheet.fridaTitle(deb: "frida_16.6.6_iphoneos-arm64.deb"),
                       "frida-server 16.6.6")
        XCTAssertEqual(SetupJailbreakDumpingSheet.fridaTitle(deb: "server.deb"), "frida-server")
    }

    /// The line beside the retry button states what the built app lacks. A
    /// literal in the view, so the source is the only place to read it.
    func test_the_retry_button_is_followed_by_the_built_app_line() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Graft/Views/Devices/DeviceDecryptSection.swift")
        guard let source = try? String(contentsOf: file, encoding: .utf8) else {
            throw XCTSkip("app sources not found at \(file.path)")
        }
        XCTAssertTrue(source.contains(#"Text("The built app won't include them.")"#))
        XCTAssertFalse(source.contains("the built app will not have them"))
    }
}

private typealias Flag = CLIContract.Flag

extension DecryptCheckRecord.Check {
    /// A check as the CLI would send it. Decoded rather than built, since the
    /// type has only its decoding initializer.
    static func testing(key: String, ok: Bool, reason: String?, label: String? = nil,
                        detail: String = "detail", fix: String? = nil) -> Self {
        var fields: [String: Any] = ["key": key, "label": label ?? key, "ok": ok, "detail": detail,
                                     "blocking": true]
        if let reason { fields["reason"] = reason }
        if let fix { fields["fix"] = fix }
        let data = try! JSONSerialization.data(withJSONObject: fields)
        return try! JSONDecoder().decode(Self.self, from: data)
    }
}

/// The device page with Settings' switch off (spec 2.4 §3.1), hosted whole,
/// with a stand-in `graft` for the dump store that logs every argv
/// (`ScriptCLI`): what the page asks the device, and what it shows for the
/// answer.
///
/// The argv is the evidence that matters most. With the card hidden the page
/// must never run `--decrypt-check`, which logs in to the device as root;
/// only the card's own `.task` runs it, so its absence is the card's absence
/// too. The accessibility cases read what's on screen (the offer, the list's
/// Dump), and skip when macOS isn't serving the tree.
@MainActor
final class JailbreakDumpingPageTests: XCTestCase {
    private static let udid = "00008030-0000000000000003"

    private static let deviceJSON = #"{"type":"device","udid":"\#(udid)","name":"Example Phone","model":"iPhone14,2","ios_version":"16.3.1","connection_type":"USB","livecontainer_bundle_id":null,"is_default":false}\n{"type":"devices-end","count":1,"failed":0}\n"#

    private static func probe(jailbroken: Bool) -> String {
        let banner = jailbroken ? #""SSH-2.0-OpenSSH_9.7""# : "null"
        return #"{"type":"jailbreak-probe","device":"\#(udid)","ssh_banner":\#(banner),"jailbroken":\#(jailbroken),"reason":null,"checked_at":"2026-11-28T21:00:00Z"}"#
    }
    private static let app = #"{"type":"device-app","bundle_id":"com.example.app","name":"Example App","version":"1.0","encrypted":true,"frontmost":false}"#
    private static let appsEnd = #"{"type":"device-apps-end","count":1,"encrypted":1}"#
    private static let ready = #"{"type":"decrypt-check","device":"\#(udid)","ready":true,"can_dump_from_list":true,"checks":[],"backends":[]}"#

    /// The dump store's `graft`: answers the probe, the listing and the
    /// readiness check as the real one would, and logs each run's argv.
    private func cli(jailbroken: Bool) throws -> ScriptCLI {
        try ScriptCLI("""
        case "$*" in
          *\(Flag.jailbreakProbe)*) printf '%s\\n' '\(Self.probe(jailbroken: jailbroken))' ;;
          *\(Flag.deviceApps)*) printf '%s\\n' '\(Self.app)' '\(Self.appsEnd)' ;;
          *\(Flag.decryptCheck)*) printf '%s\\n' '\(Self.ready)' ;;
        esac
        """, test: self)
    }

    /// A suite of this test's own, the switch off unless `switchOn`, removed
    /// when it ends: the page reads `DumpSetting.key` through `@AppStorage`.
    private func throwawayDefaults(switchOn: Bool = false) -> UserDefaults {
        let defaults = throwawayDefaults("JailbreakDumpingPageTests")
        if switchOn { DumpSetting.set(true, defaults) }
        return defaults
    }

    /// The page, on screen, every store but the dump store's on `/bin/sh`,
    /// which fails each `--json` run at once.
    private func page(_ deviceApps: DeviceAppsStore, switchOn: Bool = false) async throws -> Hosted {
        let sh = CLIRunner(executable: URL(fileURLWithPath: "/bin/sh"))
        let devices = DevicesStore(runner: sh)
        _ = try? await devices.load(argsOverride: ["-c", "printf '\(Self.deviceJSON)'"])
        let device = try XCTUnwrap(devices.devices.first, "premise: the fixture's device decoded")
        let view = DeviceDetailView(
            device: device, store: devices, deviceInfo: DeviceInfoStore(runner: sh),
            config: ConfigStore(runner: sh, cliArgs: ["-c", "true"], notify: { _ in }),
            delivery: DeviceDeliveryStore(runner: sh), artwork: ArtworkStore(runner: sh),
            deviceApps: deviceApps, staged: StagedIPAStore(runner: sh),
            liveContainer: LiveContainerStore(runner: sh),
            appStore: AppStoreStore(runner: sh, shell: NoAdminShell()),
            onSelectApp: { _ in }, onSetUpLiveContainer: { _ in }, pasteboard: nil
        )
        .defaultAppStorage(throwawayDefaults(switchOn: switchOn))
        let pane = hosted(view, size: NSSize(width: 1100, height: 900))
        settle(pane)
        return pane
    }

    private func runs(_ cli: ScriptCLI, of flag: String) -> [String] {
        cli.argv().filter { $0.split(separator: " ").contains(Substring(flag)) }
    }

    /// Switch off, and the page's own probe says no SSH server answered: the
    /// card stays hidden, and nothing logs in to the device.
    func test_with_the_switch_off_a_stock_device_is_never_asked_to_log_in() async throws {
        try await stockDeviceAsksNoLogin()
    }

    private func stockDeviceAsksNoLogin() async throws {
        let cli = try cli(jailbroken: false)
        let apps = DeviceAppsStore(runner: cli.runner)
        let pane = try await page(apps)
        await eventually({ apps.sightings[Self.udid] != nil }, timeout: 10, "the page's own probe answered")
        XCTAssertEqual(apps.sightings[Self.udid]?.jailbroken, false, "premise: a stock device")
        settle(pane, seconds: 1)
        XCTAssertEqual(runs(cli, of: Flag.jailbreakProbe),
                       [[Flag.json, Flag.jailbreakProbe, Flag.device, Self.udid].joined(separator: " ")],
                       "the page asked, once, read only")
        XCTAssertEqual(runs(cli, of: Flag.decryptCheck), [],
                       "the hidden card's check ran: it logs in to the device as root")
        withExtendedLifetime(pane) {}
    }

    /// The same, on screen: no card, and the list draws no lock and no Dump
    /// (D§6.2: they show only with dumping on).
    func test_with_the_switch_off_a_stock_devices_list_offers_no_dump() async throws {
        try await stockDeviceListOffersNoDump()
    }

    private func stockDeviceListOffersNoDump() async throws {
        try AccessibilityTree.requireServed()
        let cli = try cli(jailbroken: false)
        let apps = DeviceAppsStore(runner: cli.runner)
        await apps.load(udid: Self.udid)
        XCTAssertEqual(apps.apps[Self.udid]?.map(\.bundleId), ["com.example.app"],
                       "premise: one encrypted app is listed, so its row has a Dump")
        let pane = try await page(apps)
        await eventually({ apps.sightings[Self.udid] != nil }, timeout: 10, "the page's own probe answered")
        settle(pane, seconds: 1)
        let nodes = try AccessibilityTree.nodes(in: pane.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        XCTAssertFalse(texts.contains("Dump an app"), "the card is on the page: \(texts)")
        XCTAssertTrue(texts.contains("Example App"), "premise: the encrypted app's row is listed: \(texts)")
        let buttons = nodes.filter { $0.role == kAXButtonRole }
        XCTAssertFalse(buttons.contains { $0.name == "Dump" }, "\(buttons.map(\.name))")
        XCTAssertFalse(nodes.contains { ($0.help ?? "").hasPrefix("FairPlay-encrypted") },
                       "the lock: \(nodes.compactMap(\.help))")
        XCTAssertFalse(buttons.contains { $0.name == DeviceDetailView.offerButton })
        XCTAssertEqual(runs(cli, of: Flag.decryptCheck), [])
        withExtendedLifetime(pane) {}
    }

    /// The page's own probe hears an SSH server: the card shows, and asks
    /// whether a dump could run, with the switch still off.
    func test_a_device_that_looks_jailbroken_shows_the_card() async throws {
        try await jailbrokenDeviceShowsTheCard()
    }

    private func jailbrokenDeviceShowsTheCard() async throws {
        let cli = try cli(jailbroken: true)
        let apps = DeviceAppsStore(runner: cli.runner)
        let pane = try await page(apps)
        await eventually({ apps.sightings[Self.udid]?.jailbroken == true }, timeout: 10,
                         "the page's own probe, on opening, found an SSH server")
        await eventually({ !self.runs(cli, of: Flag.decryptCheck).isEmpty }, timeout: 10,
                         "the card, shown, asks whether a dump could run")
        XCTAssertEqual(runs(cli, of: Flag.decryptCheck),
                       [[Flag.json, Flag.decryptCheck, Flag.device, Self.udid].joined(separator: " ")])
        withExtendedLifetime(pane) {}
    }

    /// The same, on screen: one line saying so, and the offer to turn the
    /// switch on.
    func test_a_device_that_looks_jailbroken_gets_the_offer() async throws {
        try await jailbrokenDeviceGetsTheOffer()
    }

    private func jailbrokenDeviceGetsTheOffer() async throws {
        try AccessibilityTree.requireServed()
        let cli = try cli(jailbroken: true)
        let apps = DeviceAppsStore(runner: cli.runner)
        let pane = try await page(apps)
        await eventually({ apps.sightings[Self.udid]?.jailbroken == true }, timeout: 10,
                         "the page's own probe found an SSH server")
        settle(pane, seconds: 1)
        let nodes = try AccessibilityTree.nodes(in: pane.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        XCTAssertTrue(texts.contains(DeviceDetailView.offerLine(kind: "iPhone")), "\(texts)")
        XCTAssertTrue(nodes.contains { $0.role == kAXButtonRole && $0.name == DeviceDetailView.offerButton },
                      "\(nodes.filter { $0.role == kAXButtonRole }.map(\.name))")
        XCTAssertTrue(texts.contains("Dump an app"), "the card: \(texts)")
        withExtendedLifetime(pane) {}
    }

    /// The rows' lock and Dump, on a listed encrypted app, as the page draws
    /// them: whether a "Dump" button and the lock are there.
    private func rowDump(_ pane: Hosted) throws -> (dump: Bool, lock: Bool, texts: [String]) {
        let nodes = try AccessibilityTree.nodes(in: pane.window)
        let texts = nodes.filter { $0.role == kAXStaticTextRole }.compactMap { $0.value as? String }
        return (nodes.contains { $0.role == kAXButtonRole && $0.name == "Dump" },
                nodes.contains { ($0.help ?? "").hasPrefix("FairPlay-encrypted") }, texts)
    }

    /// D§6.2: the lock and Dump show only with dumping on. A device that
    /// appears jailbroken, with the switch off, gets the offer and the card,
    /// and its listed apps no lock and no Dump until the switch is on.
    func test_a_device_that_looks_jailbroken_with_the_switch_off_lists_no_dump() async throws {
        try AccessibilityTree.requireServed()
        let cli = try cli(jailbroken: true)
        let apps = DeviceAppsStore(runner: cli.runner)
        await apps.load(udid: Self.udid)
        XCTAssertEqual(apps.apps[Self.udid]?.map(\.bundleId), ["com.example.app"], "premise: an encrypted app is listed")
        let pane = try await page(apps)
        await eventually({ apps.sightings[Self.udid]?.jailbroken == true }, timeout: 10,
                         "the page's own probe found an SSH server")
        settle(pane, seconds: 1)
        let row = try rowDump(pane)
        XCTAssertTrue(row.texts.contains(DeviceDetailView.offerLine(kind: "iPhone")), "premise: the offer: \(row.texts)")
        XCTAssertTrue(row.texts.contains("Example App"), "premise: the row: \(row.texts)")
        XCTAssertFalse(row.dump, "Dump on a row with the switch off")
        XCTAssertFalse(row.lock, "the lock on a row with the switch off")
        withExtendedLifetime(pane) {}
    }

    /// The control: with the switch on, the same row has its lock and Dump.
    func test_with_the_switch_on_a_listed_encrypted_app_has_its_lock_and_dump() async throws {
        try AccessibilityTree.requireServed()
        let cli = try cli(jailbroken: true)
        let apps = DeviceAppsStore(runner: cli.runner)
        await apps.load(udid: Self.udid)
        let pane = try await page(apps, switchOn: true)
        settle(pane, seconds: 1)
        let row = try rowDump(pane)
        XCTAssertTrue(row.texts.contains("Example App"), "premise: the row: \(row.texts)")
        XCTAssertTrue(row.dump, "no Dump with the switch on")
        XCTAssertTrue(row.lock, "no lock with the switch on")
        withExtendedLifetime(pane) {}
    }
}
