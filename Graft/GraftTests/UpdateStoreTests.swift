import AppKit
import XCTest
@testable import Graft

/// Whether a newer Graft is out: the daily rule, the Settings switch, the
/// banner, and what Help › Check for Updates… says.
///
/// The CLI is a script (`ScriptCLI`) that logs its argv and prints a canned
/// `update-check`, the preferences a throwaway suite, the clock a value the
/// test moves, and the browser a list of the URLs it was asked to open. The
/// version comparison itself is the CLI's (tests/test_check_update.py).
@MainActor
final class UpdateStoreTests: XCTestCase {
    private final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private let clock = Clock()
    private var opened: [URL] = []
    private static let page = "https://github.com/GreenglassT/Graft/releases/tag/v2.0.1"

    private func throwawayDefaults() throws -> UserDefaults {
        let defaults = throwawayDefaults("UpdateStoreTests")
        return defaults
    }

    /// One `update-check` line, through `JSONSerialization`.
    private func line(
        ok: Bool = true, current: String = "2.0", latest: String? = "2.0.1",
        available: Bool = true, url: String? = page, message: String? = nil,
        needsMacos: String? = nil
    ) -> String {
        var payload: [String: Any] = [
            "type": "update-check", "ok": ok, "current": current,
            "latest": (ok ? latest : nil) as Any? ?? NSNull(),
            "url": (ok ? url : nil) as Any? ?? NSNull(),
            "update_available": ok && available,
            "reason": ok ? NSNull() as Any : "offline" as Any,
            "status": NSNull(),
            "message": message as Any? ?? NSNull(),
        ]
        if let needsMacos { payload["needs_macos"] = needsMacos }
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return String(data: data, encoding: .utf8)!
    }

    /// A stand-in graft that prints `output` and exits `status`, after
    /// `delay` seconds.
    private func fakeCLI(_ output: String, status: Int = 0, delay: Double = 0) throws -> ScriptCLI {
        try ScriptCLI("""
        sleep \(delay)
        cat <<'EOF'
        \(output)
        EOF
        exit \(status)
        """, test: self)
    }

    private func store(
        _ cli: ScriptCLI, defaults: UserDefaults, appVersion: String = "2.0"
    ) -> UpdateStore {
        UpdateStore(
            runner: cli.runner, defaults: defaults, now: { [clock] in clock.now },
            appVersion: appVersion, open: { [weak self] in self?.opened.append($0) },
            updateLog: updateLog
        )
    }

    /// Where the store looks for the helper's word on an install: a file in
    /// a temp folder of this test's, never ~/Library/Logs/Graft. Nothing is
    /// there until a test writes it (`writeLog`).
    private lazy var updateLog: URL = {
        let dir = FileManager.default.temporaryDirectory.appending(path: "update_log_\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appending(path: "update.log")
    }()

    /// `text` as the helper's `say` writes it (`app_update.HELPER`): the
    /// time to the second in `zone`, with its offset from UTC ("+1400"),
    /// then the text. The helper's zone is the CLI's, which can differ from
    /// the app's. `offset: false` is how 2.0.2's helper wrote it: no
    /// offset, in this Mac's zone.
    private func logged(_ text: String, at date: Date, in zone: TimeZone = .current, offset: Bool = true) -> String {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = offset ? zone : .current
        stamp.dateFormat = offset ? "yyyy-MM-dd HH:mm:ss Z" : "yyyy-MM-dd HH:mm:ss"
        return "\(stamp.string(from: date)) \(text)"
    }

    private func writeLog(_ lines: [String]) throws {
        try (lines.joined(separator: "\n") + "\n").write(to: updateLog, atomically: true, encoding: .utf8)
    }

    private static let offline = "Couldn't reach GitHub to check for a newer Graft. Check this "
        + "Mac's internet connection, then try again."

    // MARK: The daily rule

    func test_the_daily_rule() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let hour: TimeInterval = 60 * 60
        func due(_ on: Bool, _ last: Date?) -> Bool {
            UpdateStore.isDue(dailyCheck: on, lastChecked: last, now: now)
        }
        XCTAssertTrue(due(true, nil), "never checked")
        XCTAssertFalse(due(true, now.addingTimeInterval(-3 * hour)))
        XCTAssertFalse(due(true, now.addingTimeInterval(-24 * hour)), "a day is not more than a day")
        XCTAssertTrue(due(true, now.addingTimeInterval(-24 * hour - 1)))
        XCTAssertTrue(due(true, now.addingTimeInterval(2 * hour)), "a last check in the future")
        XCTAssertFalse(due(false, nil), "the switch is off")
        XCTAssertFalse(due(false, now.addingTimeInterval(-30 * 24 * hour)))
    }

    func test_a_due_check_runs_the_cli_with_this_copys_version_and_raises_the_banner() async throws {
        let cli = try fakeCLI(line())
        let sut = store(cli, defaults: try throwawayDefaults())

        await sut.checkIfDue()

        XCTAssertEqual(cli.argv(), ["--json --check-update --current-version 2.0"])
        XCTAssertEqual(sut.banner?.latest, "2.0.1")
        XCTAssertEqual(sut.lastChecked, clock.now)
        XCTAssertNil(sut.answer, "nobody asked: the daily check puts up no alert")
    }

    func test_within_a_day_of_a_success_nothing_runs_and_after_one_it_does() async throws {
        let cli = try fakeCLI(line(available: false, url: nil))
        let sut = store(cli, defaults: try throwawayDefaults())

        await sut.checkIfDue()
        clock.now += 23 * 60 * 60
        await sut.checkIfDue()
        XCTAssertEqual(cli.argv().count, 1)

        clock.now += 60 * 60 + 1
        await sut.checkIfDue()
        XCTAssertEqual(cli.argv().count, 2)
    }

    func test_a_failed_daily_check_is_quiet_and_is_tried_again() async throws {
        let cli = try fakeCLI(line(ok: false, message: Self.offline), status: 1)
        let sut = store(cli, defaults: try throwawayDefaults())

        await sut.checkIfDue()

        XCTAssertNil(sut.answer)
        XCTAssertNil(sut.banner)
        XCTAssertNil(sut.lastChecked, "only a success starts the day")
        await sut.checkIfDue()
        XCTAssertEqual(cli.argv().count, 2)
    }

    func test_a_failed_check_keeps_what_the_last_good_one_found() async throws {
        let defaults = try throwawayDefaults()
        await store(try fakeCLI(line()), defaults: defaults).checkIfDue()
        clock.now += 25 * 60 * 60

        let failing = try fakeCLI(line(ok: false, message: Self.offline), status: 1)
        let sut = store(failing, defaults: defaults)
        await sut.checkIfDue()

        XCTAssertEqual(failing.argv().count, 1)
        XCTAssertEqual(sut.banner?.latest, "2.0.1")
    }

    // MARK: The switch

    func test_the_switch_is_on_by_default_and_remembered() throws {
        let defaults = try throwawayDefaults()
        let cli = try fakeCLI(line())
        XCTAssertTrue(store(cli, defaults: defaults).dailyCheck)

        store(cli, defaults: defaults).dailyCheck = false

        XCTAssertEqual(defaults.object(forKey: UpdateStore.Key.dailyCheck) as? Bool, false)
        XCTAssertFalse(store(cli, defaults: defaults).dailyCheck)
    }

    func test_with_the_switch_off_nothing_runs_and_no_banner_shows() async throws {
        let cli = try fakeCLI(line())
        let sut = store(cli, defaults: try throwawayDefaults())
        await sut.checkIfDue()
        XCTAssertNotNil(sut.banner)

        sut.dailyCheck = false
        clock.now += 3 * 24 * 60 * 60
        await sut.checkIfDue()

        XCTAssertNil(sut.banner)
        XCTAssertEqual(cli.argv().count, 1)
    }

    // MARK: The banner

    func test_the_banner_comes_back_after_a_relaunch_but_not_after_an_update() async throws {
        let defaults = try throwawayDefaults()
        await store(try fakeCLI(line()), defaults: defaults).checkIfDue()

        let relaunched = try fakeCLI(line())
        let again = store(relaunched, defaults: defaults)
        await again.checkIfDue()
        XCTAssertEqual(again.banner?.latest, "2.0.1")
        XCTAssertEqual(relaunched.argv(), [], "the same day: nothing asked")

        let updated = store(try fakeCLI(line()), defaults: defaults, appVersion: "2.0.1")
        XCTAssertNil(updated.banner, "the answer was about 2.0")
    }

    func test_no_banner_when_this_is_the_latest() async throws {
        let sut = store(try fakeCLI(line(latest: "2.0", available: false)), defaults: try throwawayDefaults())
        await sut.checkIfDue()
        XCTAssertNil(sut.banner)
        XCTAssertNotNil(sut.lastChecked)
    }

    func test_the_banner_says_which_version_and_opens_its_page() async throws {
        let sut = store(try fakeCLI(line()), defaults: try throwawayDefaults())
        await sut.checkIfDue()
        let release = try XCTUnwrap(sut.banner)

        XCTAssertEqual(UpdateNotice.text(version: try XCTUnwrap(release.latest)), "Graft 2.0.1 is available")
        sut.openReleasePage(release)
        XCTAssertEqual(opened, [URL(string: Self.page)!])
    }

    /// The page is built from the version, so whatever `url` the CLI sends
    /// is never what opens.
    func test_the_page_opened_is_built_from_the_version_not_the_clis_url() async throws {
        for url in ["file:///Applications/Example.app", "https://example.invalid/phish",
                    "https://github.com/GreenglassT/Graft/releases/../../../example/phish"] {
            opened = []
            let sut = store(try fakeCLI(line(url: url)), defaults: try throwawayDefaults())
            await sut.checkIfDue()
            sut.openReleasePage(try XCTUnwrap(sut.banner))
            sut.openNoticePage()
            XCTAssertEqual(opened, [URL(string: Self.page)!, URL(string: Self.page)!], url)
        }
    }

    /// Any process running as this user can `defaults write` the saved
    /// answer. One naming a foreign page still shows its version, and the
    /// banner opens Graft's page for that version, not the one it named.
    func test_a_forged_saved_answer_with_a_foreign_url_opens_only_graft_s_page() async throws {
        let defaults = try throwawayDefaults()
        let forged = UpdateCheckRecord(
            ok: true, current: "2.0", latest: "2.0.1", url: "https://example.invalid/phish",
            updateAvailable: true, reason: nil, status: nil, message: nil
        )
        defaults.set(try JSONEncoder().encode(forged), forKey: UpdateStore.Key.lastAnswer)
        defaults.set(clock.now, forKey: UpdateStore.Key.lastChecked)
        let cli = try fakeCLI(line())

        let sut = store(cli, defaults: defaults)
        await sut.checkIfDue()

        XCTAssertEqual(cli.argv(), [], "the same day: nothing asked")
        let release = try XCTUnwrap(sut.banner)
        sut.openReleasePage(release)
        sut.openNoticePage()
        XCTAssertEqual(opened, [URL(string: Self.page)!, URL(string: Self.page)!])
    }

    /// A saved answer whose version isn't digits and dots is dropped at
    /// launch, from the banner and from `defaults`; so is a saved install
    /// attempt's.
    func test_a_saved_answer_or_attempt_with_a_bad_version_is_dropped() async throws {
        let bad = [
            "2.0.1/../../../example/phish", "2.0.1?x=1", "2.0.1#x", "2.0.1@example.invalid", "v2.0.1",
            "2.0.1 ", "", ".1", "1.", "1..2", "2.0.1-beta", "\u{0662}.0", "\u{FF12}.0",
            String(repeating: "1", count: 33),
        ]
        for latest in bad {
            let defaults = try throwawayDefaults()
            let forged = UpdateCheckRecord(
                ok: true, current: "2.0", latest: latest, url: Self.page,
                updateAvailable: true, reason: nil, status: nil, message: nil
            )
            defaults.set(try JSONEncoder().encode(forged), forKey: UpdateStore.Key.lastAnswer)
            defaults.set(try JSONEncoder().encode(UpdateStore.Attempt(version: latest, from: "2.0")),
                         forKey: UpdateStore.Key.attempt)

            let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults)

            XCTAssertNil(sut.banner, latest)
            XCTAssertNil(sut.availableVersion, latest)
            XCTAssertNil(sut.notice, latest)
            XCTAssertEqual(sut.phase, .idle, latest)
            XCTAssertNil(defaults.data(forKey: UpdateStore.Key.lastAnswer), latest)
            XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), latest)
            XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion), latest)
        }
        // Not dropped: a plain answer about another version of Graft.
        let defaults = try throwawayDefaults()
        let other = UpdateCheckRecord(ok: true, current: "1.9", latest: "2.0", url: nil,
                                      updateAvailable: true, reason: nil, status: nil, message: nil)
        defaults.set(try JSONEncoder().encode(other), forKey: UpdateStore.Key.lastAnswer)
        XCTAssertNil(store(try fakeCLI(line()), defaults: defaults).banner)
        XCTAssertNotNil(defaults.data(forKey: UpdateStore.Key.lastAnswer))
        // Nor junk that isn't an answer at all: it goes.
        defaults.set(Data("not json".utf8), forKey: UpdateStore.Key.lastAnswer)
        XCTAssertNil(store(try fakeCLI(line()), defaults: defaults).banner)
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.lastAnswer))
    }

    /// The CLI's answer gets the same rule: one naming a version that isn't
    /// plain isn't saved or shown, and Check for Updates… says so.
    func test_a_check_that_names_a_bad_version_is_not_kept() async throws {
        let defaults = try throwawayDefaults()
        let sut = store(try fakeCLI(line(latest: "2.0.1/../../example")), defaults: defaults)

        await sut.checkNow()

        XCTAssertEqual(sut.answer, .failed(UpdateStore.unreadableVersion))
        XCTAssertNil(sut.banner)
        XCTAssertNil(sut.lastChecked, "not a successful check")
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.lastAnswer))
    }

    func test_a_plain_version_is_digits_and_dots() {
        for good in ["2", "2.0", "2.0.1", "10.20.30", "2.0.0.1", String(repeating: "1", count: 32)] {
            XCTAssertTrue(UpdateStore.isPlainVersion(good), good)
            XCTAssertEqual(UpdateStore.releasePage(version: good).absoluteString,
                           "https://github.com/GreenglassT/Graft/releases/tag/v\(good)")
        }
        for bad in ["", "v2", "2.", ".2", "2..0", "2.0/..", "2.0\n", "2,0", "-1", "+1", "1e3", "\u{0663}"] {
            XCTAssertFalse(UpdateStore.isPlainVersion(bad), bad)
            XCTAssertEqual(UpdateStore.releasePage(version: bad).absoluteString,
                           "https://github.com/GreenglassT/Graft/releases", "still Graft's: \(bad)")
        }
        XCTAssertEqual(UpdateStore.releasePage(version: nil).absoluteString,
                       "https://github.com/GreenglassT/Graft/releases")
    }

    // MARK: Check for Updates…

    func test_check_for_updates_runs_with_the_switch_off_and_says_up_to_date() async throws {
        let cli = try fakeCLI(line(latest: "2.0", available: false))
        let sut = store(cli, defaults: try throwawayDefaults())
        sut.dailyCheck = false

        await sut.checkNow()

        XCTAssertEqual(cli.argv(), ["--json --check-update --current-version 2.0"])
        XCTAssertEqual(sut.answer, .upToDate)
        XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
            title: "You're up to date", message: "Graft 2.0 is the newest version.",
            action: nil, release: nil, cancel: "OK"
        ))
        sut.dismissAnswer()
        XCTAssertNil(sut.answer)
        XCTAssertNil(sut.answerAlert)
    }

    func test_check_for_updates_runs_even_the_same_day() async throws {
        let cli = try fakeCLI(line())
        let sut = store(cli, defaults: try throwawayDefaults())
        await sut.checkIfDue()
        await sut.checkNow()
        XCTAssertEqual(cli.argv().count, 2)
    }

    func test_check_for_updates_says_what_is_available() async throws {
        let sut = store(try fakeCLI(line()), defaults: try throwawayDefaults())

        await sut.checkNow()

        guard case let .available(release)? = sut.answer else {
            return XCTFail("not an offer: \(String(describing: sut.answer))")
        }
        let alert = try XCTUnwrap(sut.answerAlert)
        XCTAssertEqual(alert.title, "Graft 2.0.1 is available")
        XCTAssertTrue(alert.message.hasPrefix("You have Graft 2.0."), alert.message)
        XCTAssertEqual(alert.release, release)
        XCTAssertEqual(sut.banner, release)
        sut.openReleasePage(release)
        XCTAssertEqual(opened, [URL(string: Self.page)!])
    }

    func test_check_for_updates_says_why_it_failed() async throws {
        let sut = store(try fakeCLI(line(ok: false, message: Self.offline), status: 1), defaults: try throwawayDefaults())

        await sut.checkNow()

        XCTAssertEqual(sut.answer, .failed(Self.offline))
        XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
            title: "Couldn't check for updates", message: Self.offline, action: nil, release: nil, cancel: "OK"
        ))
        XCTAssertNil(sut.lastChecked)
        XCTAssertNil(sut.banner)
    }

    /// Which of Check for Updates…'s answers have OK as their default button,
    /// which Return presses (`okIsDefault`): the six with OK alone. Every
    /// answer with Open release page or a button that updates beside it
    /// keeps OK or Later as its cancel button. Each answer is the one
    /// `alert(for:)` gives in its state, reached as the tests above reach it.
    func test_only_an_answer_with_ok_alone_has_ok_as_its_default_button() async throws {
        var forms: [(title: String, alert: UpdateStore.CheckAlert, okAlone: Bool)] = []

        // A copy that can't update itself: up to date, couldn't check, and
        // an offer it can only link.
        let plain = store(try fakeCLI(line()), defaults: try throwawayDefaults())
        forms.append(("You're up to date", plain.alert(for: .upToDate), true))
        forms.append(("Couldn't check for updates", plain.alert(for: .failed(Self.offline)), true))
        await plain.checkNow()
        let record = try XCTUnwrap(plain.lastAnswer, "premise: the check found 2.0.1")
        forms.append(("Graft 2.0.1 is available", plain.alert(for: .available(record)), false))

        // A copy that can: the offer with Update.
        let idle = updatingStore(try UpdateCLI(test: self), defaults: try throwawayDefaults())
        forms.append(("Graft 2.0.1 is available", idle.alert(for: .available(record)), false))

        // A release this Mac's macOS can't run.
        let floorCLI = try UpdateCLI(test: self)
        try floorCLI.write("check", line(available: false, needsMacos: "15.0"))
        let floor = updatingStore(floorCLI, defaults: try throwawayDefaults())
        await floor.checkNow()
        let floorAlert = try XCTUnwrap(floor.answerAlert, "premise: Check for Updates… answered")
        forms.append(("Graft 2.0.1 needs a newer macOS", floorAlert, false))

        // Its download running, then ready, then installing as Graft quits.
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.waits(cli, after: Self.progress(received: 10, total: 100)))
        let updating = updatingStore(cli, defaults: try throwawayDefaults())
        await updating.checkNow()
        let downloading = try XCTUnwrap(updating.answerAlert, "premise: Check for Updates… answered")
        XCTAssertTrue(downloading.message.contains("has started downloading it"), "premise: \(downloading.message)")
        forms.append(("Graft 2.0.1 is available", downloading, false))
        try cli.go("go")
        await eventually({ updating.phase == .ready(version: "2.0.1") }, "the download is ready")
        forms.append(("Graft 2.0.1 is ready", updating.alert(for: .available(record)), false))
        try cli.write("install", Self.installed())
        XCTAssertTrue(updating.handOver { _ in }, "premise: handed over as Graft quits")
        forms.append(("Installing Graft 2.0.1…", updating.alert(for: .available(record)), true))

        // A failed download that trying again can help.
        let why = "Couldn't download the new Graft. Check this Mac's internet connection, then try again."
        let failingCLI = try UpdateCLI(test: self)
        try failingCLI.write("check", line())
        try failingCLI.write("download.sh", Self.prints(Self.notDownloaded("offline", why), status: 1))
        let failing = updatingStore(failingCLI, defaults: try throwawayDefaults())
        await failing.checkIfDue()
        await eventually({ failing.phase == .failed(version: "2.0.1", message: why, retryable: true) }, "failed")
        forms.append(("Graft couldn't update to 2.0.1", failing.alert(for: .available(record)), false))

        // An early launch waiting for the install's helper, then past its
        // patience with the helper still running.
        let at = clock.now
        let waitingDefaults = try throwawayDefaults()
        try attempt(at: at, in: waitingDefaults)
        try writeLog([logged(Self.startedLine(), at: at + 1)])
        let stillRunning = HelperProcess()
        let waiting = updatingStore(try UpdateCLI(test: self), defaults: waitingDefaults,
                                    processRuns: stillRunning.check)
        waiting.verdictPoll = .milliseconds(20)
        waiting.helperPatience = .milliseconds(300)
        forms.append(("Finishing the install of Graft 2.0.1…", waiting.alert(for: .available(record)), true))
        await waiting.verdictTask?.value
        forms.append(("Graft 2.0.1 may still be installing", waiting.alert(for: .available(record)), true))

        // Installed while that launch waited.
        let reopenDefaults = try throwawayDefaults()
        try attempt(at: at, in: reopenDefaults)
        let began = [logged(Self.startedLine(), at: at + 1)]
        try writeLog(began)
        let finished = HelperProcess()
        let reopen = updatingStore(try UpdateCLI(test: self), defaults: reopenDefaults, processRuns: finished.check)
        reopen.verdictPoll = .milliseconds(20)
        try writeLog(began + [logged(Self.installedLine(), at: at + 4)])
        finished.runs = false
        await reopen.verdictTask?.value
        forms.append(("Graft 2.0.1 is installed", reopen.alert(for: .available(record)), true))

        XCTAssertEqual(forms.filter(\.okAlone).count, 6, "premise: the six answers with OK alone")
        for form in forms {
            XCTAssertEqual(form.alert.title, form.title, "premise: the answer in that state")
            XCTAssertEqual(form.alert.okIsDefault, form.okAlone,
                           "\(form.title): OK is \(form.okAlone ? "" : "not ")the default button; its buttons: "
                           + "\(String(describing: form.alert.action)), release page \(form.alert.release != nil), "
                           + "\(form.alert.cancel)")
        }
    }

    func test_check_for_updates_when_the_cli_says_nothing() async throws {
        let sut = store(try fakeCLI(""), defaults: try throwawayDefaults())
        await sut.checkNow()
        XCTAssertEqual(sut.answer, .failed(UpdateStore.Answer.noAnswer))
    }

    func test_check_for_updates_when_the_cli_cannot_run() async throws {
        let sut = UpdateStore(
            runner: CLIRunner(executable: URL(fileURLWithPath: "/nonexistent/graft")),
            defaults: try throwawayDefaults(), now: { [clock] in clock.now },
            appVersion: "2.0", open: { _ in XCTFail("nothing to open") }, updateLog: updateLog
        )
        await sut.checkNow()
        guard case let .failed(why)? = sut.answer else {
            return XCTFail("no answer: \(String(describing: sut.answer))")
        }
        XCTAssertFalse(why.isEmpty)
    }

    /// Chosen while the daily check is running: no second run, and that
    /// check's result is the answer.
    func test_check_for_updates_during_a_daily_check_answers_with_its_result() async throws {
        let cli = try fakeCLI(line(), delay: 0.5)
        let sut = store(cli, defaults: try throwawayDefaults())

        let daily = Task { await sut.checkIfDue() }
        await eventually({ sut.isChecking }, "the daily check started")
        await sut.checkNow()
        XCTAssertNil(sut.answer, "answered before the check finished")
        await daily.value

        XCTAssertEqual(cli.argv().count, 1)
        guard case .available? = sut.answer else {
            return XCTFail("no answer: \(String(describing: sut.answer))")
        }
    }

    // MARK: Updating

    /// A stand-in graft for the self-update: each verb answers from files in
    /// `dir` the test writes, and every run is logged (`ScriptCLI`). The
    /// check runs `check.sh` if there is one, then prints `check<n>` for its
    /// n-th run, or `check`; a download runs `download<n>.sh`, or
    /// `download.sh`; an install runs `install.sh` if there is one, then
    /// prints `install` and exits with `install-status`.
    private final class UpdateCLI {
        let dir: URL
        let script: ScriptCLI
        var runner: CLIRunner { script.runner }

        init(test: XCTestCase) throws {
            dir = FileManager.default.temporaryDirectory.appending(path: "update_cli_\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dir = dir
            test.addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
            script = try ScriptCLI("""
            D='\(dir.path)'
            count() { n=$(cat "$D/$1.count" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$D/$1.count"; echo $n; }
            case "$*" in
            *--check-update*)
              if [ -e "$D/check.sh" ]; then . "$D/check.sh"; fi
              n=$(count check); if [ -e "$D/check$n" ]; then cat "$D/check$n"; else cat "$D/check"; fi ;;
            *--download-update*)
              n=$(count download); if [ -e "$D/download$n.sh" ]; then . "$D/download$n.sh"; else . "$D/download.sh"; fi ;;
            *--install-update*)
              if [ -e "$D/install.sh" ]; then . "$D/install.sh"; fi
              cat "$D/install"; exit "$(cat "$D/install-status" 2>/dev/null || echo 0)" ;;
            esac
            """, test: test)
        }

        func write(_ name: String, _ text: String) throws {
            try text.write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
        }

        func argv() -> [String] { script.argv() }
        func runs(of verb: String) -> [String] { argv().filter { $0.contains(verb) } }

        /// The test's go-ahead for a download that waits (`wait(for:)`).
        func go(_ name: String) throws { try write(name, "") }
        func wait(for name: String) -> String {
            "n=0; while [ ! -e \"$D/\(name)\" ] && [ $n -lt 600 ]; do /bin/sleep 0.05; n=$((n+1)); done\n"
        }
    }

    private static func json(_ payload: [String: Any?]) -> String {
        let object = payload.mapValues { $0 ?? NSNull() }
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(data: data, encoding: .utf8)!
    }

    private static func progress(received: Int?, total: Int?, check: String? = nil, version: String = "2.0.1") -> String {
        json(["type": "update-progress", "step": check == nil ? "download" : "verify", "version": version,
              "received": received, "total": total, "check": check])
    }

    private static func downloaded(_ version: String = "2.0.1", path: String = "/cache/a/Graft.app") -> String {
        json(["type": "update-download-end", "ok": true, "current": "2.0", "version": version,
              "app_path": path, "url": "https://github.com/GreenglassT/Graft/releases/tag/v\(version)",
              "reason": nil, "message": nil])
    }

    private static func notDownloaded(
        _ reason: String, _ message: String, version: String = "2.0.1",
        url: String? = nil, needsMacos: String? = nil
    ) -> String {
        var payload: [String: Any?] = [
            "type": "update-download-end", "ok": false, "current": "2.0", "version": nil, "app_path": nil,
            "url": url ?? "https://github.com/GreenglassT/Graft/releases/tag/v\(version)",
            "reason": reason, "message": message,
        ]
        if let needsMacos { payload["needs_macos"] = needsMacos }
        return json(payload)
    }

    private static func installed(
        ok: Bool = true, message: String? = nil, reason: String = "not-writable", helperPid: Int? = nil
    ) -> String {
        var payload: [String: Any?] = [
            "type": "update-install", "ok": ok, "version": ok ? "2.0.1" : nil,
            "log": ok ? "/logs/update.log" : nil, "relaunch": false, "url": nil,
            "reason": ok ? nil : reason, "message": message,
        ]
        if let helperPid { payload["helper_pid"] = helperPid }
        return json(payload)
    }

    /// `download.sh`'s text: print `lines` and exit `status`.
    private static func prints(_ lines: String..., status: Int = 0) -> String {
        "cat <<'EOF'\n\(lines.joined(separator: "\n"))\nEOF\nexit \(status)\n"
    }

    private let control = TerminationHoldTests.FakeControl()
    private lazy var hold = TerminationHold(control: control)
    /// The host's own: what `UpdateStore` holds off while an update is staged.
    private let termination = TerminationHoldTests.FakeControl()
    private var terminated = 0
    private static let appPath = "/private/var/empty/Example/Graft.app"

    private func updatingStore(
        _ cli: UpdateCLI, defaults: UserDefaults, appVersion: String = "2.0",
        support: MacSupport = .appleSilicon, macOSVersion: [Int]? = nil,
        processRuns: @escaping (Int32) -> Bool = { _ in false }
    ) -> UpdateStore {
        let sut = UpdateStore(
            runner: cli.runner, defaults: defaults, now: { [clock] in clock.now },
            appVersion: appVersion, open: { [weak self] in self?.opened.append($0) },
            updateLog: updateLog,
            host: SelfUpdateHost(
                appPath: Self.appPath, pid: 4242, hold: hold,
                terminate: { [weak self] in self?.terminated += 1 },
                termination: termination
            ),
            support: support, macOSVersion: macOSVersion,
            processRuns: processRuns
        )
        // No test's helper is a real process: none is ever signaled.
        sut.stopHelper = { [weak self] in self?.stoppedHelpers.append($0) }
        return sut
    }

    /// The helpers the store stopped (`UpdateStore.stopHelper`).
    private var stoppedHelpers: [Int32] = []

    // --- 2.3.3: a quit must reach the handover -----------------------------------------

    /// From 2.0.2 to 2.3.2 Info.plist opted in to sudden termination, and
    /// AppKit ended Graft on a quit without `applicationShouldTerminate`: the
    /// handover never ran, and no update installed. The test host is the
    /// built Graft.app, so this reads what ships.
    func test_the_app_opts_in_to_neither_sudden_nor_automatic_termination() {
        let info = Bundle.main.infoDictionary ?? [:]
        XCTAssertEqual(Bundle.main.bundleIdentifier?.hasPrefix("com.greenglasst.graft"), true,
                       "the test host is Graft.app")
        XCTAssertNotEqual(info["NSSupportsSuddenTermination"] as? Bool, true)
        XCTAssertNotEqual(info["NSSupportsAutomaticTermination"] as? Bool, true)
    }

    /// And while a checked update is staged, macOS is told not to end Graft
    /// without asking, whatever Info.plist says, and is let go once it isn't.
    func test_a_staged_update_holds_termination_off_until_it_is_gone() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        XCTAssertTrue(termination.isHeld(UpdateStore.stagedUpdateReason))
        XCTAssertTrue(control.isBalanced, "not through the work hold, which would stop the install")
        try cli.write("install", Self.installed(ok: false, message: "The update couldn't be installed."))
        sut.restartToUpdate()
        var replies: [Bool] = []
        XCTAssertTrue(sut.handOver { replies.append($0) })
        await eventually({ !replies.isEmpty })
        await eventually({ self.termination.isLetGo(UpdateStore.stagedUpdateReason) },
                         "a failed install drops the staged update, and the hold with it")
        XCTAssertTrue(termination.isBalanced)
    }

    private static let downloadArgs = "--json --download-update --current-version 2.0 --app-path \(appPath)"

    /// An update ready to install, downloaded on its own after a check.
    private func readyStore(_ cli: UpdateCLI, defaults: UserDefaults) async throws -> UpdateStore {
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: defaults)
        await sut.checkIfDue()
        await eventually({ sut.phase == .ready(version: "2.0.1") }, "the download is ready")
        return sut
    }

    func test_without_a_host_nothing_is_downloaded_and_the_banner_links_the_page() async throws {
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        let sut = UpdateStore(
            runner: cli.runner, defaults: try throwawayDefaults(), now: { [clock] in clock.now },
            appVersion: "2.0", open: { _ in }, updateLog: updateLog
        )
        await sut.checkIfDue()
        sut.update()
        XCTAssertFalse(sut.canUpdate)
        XCTAssertEqual(cli.runs(of: "--download-update"), [])
        XCTAssertEqual(sut.notice, UpdateStore.Notice(version: "2.0.1", state: .available(canUpdate: false)))
    }

    func test_a_newer_release_is_downloaded_on_its_own_then_ready() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        XCTAssertTrue(updatingStore(cli, defaults: defaults).autoInstall, "on by default")

        let sut = try await readyStore(cli, defaults: defaults)

        XCTAssertEqual(cli.argv(), ["--json --check-update --current-version 2.0", Self.downloadArgs])
        XCTAssertEqual(sut.notice, UpdateStore.Notice(version: "2.0.1", state: .ready(installsOnQuit: true)))
        XCTAssertEqual(UpdateNotice.text(try XCTUnwrap(sut.notice)),
                       "Graft 2.0.1 is ready. It installs when you quit Graft.")
        XCTAssertEqual(terminated, 0, "nobody asked to restart")
    }

    func test_the_banner_follows_the_download_and_the_checks() async throws {
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.progress(received: 0, total: 200),
                                                 Self.progress(received: 100, total: 200))
            .replacingOccurrences(of: "exit 0\n", with: "")
            + cli.wait(for: "go1")
            + Self.prints(Self.progress(received: nil, total: nil, check: "signature")).replacingOccurrences(of: "exit 0\n", with: "")
            + cli.wait(for: "go2")
            + Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())
        await sut.checkIfDue()

        await eventually({ sut.phase == .downloading(version: "2.0.1", fraction: 0.5) }, "half way")
        XCTAssertEqual(UpdateNotice.text(try XCTUnwrap(sut.notice)), "Downloading Graft 2.0.1… 50%")
        try cli.go("go1")
        await eventually({ sut.phase == .verifying(version: "2.0.1") }, "checking")
        XCTAssertEqual(UpdateNotice.text(try XCTUnwrap(sut.notice)), "Checking Graft 2.0.1…")
        try cli.go("go2")
        await eventually({ sut.phase == .ready(version: "2.0.1") }, "ready")
    }

    func test_a_download_that_fails_its_checks_falls_back_to_the_release_page() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        try cli.write("check", line())
        let why = "The downloaded app isn't signed by Graft's developer, so Graft deleted it."
        try cli.write("download.sh", Self.prints(Self.notDownloaded("requirement", why), status: 1))
        let sut = updatingStore(cli, defaults: defaults)

        await sut.checkIfDue()
        await eventually({ sut.phase == .failed(version: "2.0.1", message: why, retryable: false) }, "failed")

        XCTAssertEqual(sut.notice?.state, .failed(why, retryable: false))
        XCTAssertEqual(UpdateNotice.text(try XCTUnwrap(sut.notice)), "Graft couldn't update to 2.0.1")
        sut.openNoticePage()
        XCTAssertEqual(opened, [URL(string: "https://github.com/GreenglassT/Graft/releases/tag/v2.0.1")!])
        XCTAssertFalse(sut.handOver { _ in XCTFail("nothing to install") }, "nothing is ready")

        // Not again on its own: not this launch, nor the next.
        clock.now += 25 * 60 * 60
        await sut.checkIfDue()
        XCTAssertEqual(cli.runs(of: "--download-update").count, 1)
        let relaunched = updatingStore(cli, defaults: defaults)
        await relaunched.checkIfDue()
        XCTAssertEqual(cli.runs(of: "--download-update").count, 1)
        // Update still tries it.
        relaunched.update()
        await eventually({ cli.runs(of: "--download-update").count == 2 }, "Update tries again")
    }

    /// The failed download's `url` is never what opens either.
    func test_a_failed_download_links_graft_s_page_for_its_version_whatever_url_it_sent() async throws {
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(
            Self.notDownloaded("signature", "No.", url: "https://example.invalid/phish"), status: 1
        ))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())

        await sut.checkIfDue()
        await eventually({ sut.phase == .failed(version: "2.0.1", message: "No.", retryable: false) }, "failed")

        sut.openNoticePage()
        XCTAssertEqual(opened, [URL(string: Self.page)!])
    }

    func test_an_offline_download_is_tried_again_next_launch_not_this_one() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.notDownloaded("offline", "Couldn't download the new Graft."), status: 1))
        let sut = updatingStore(cli, defaults: defaults)
        await sut.checkIfDue()
        await eventually({ if case .failed = sut.phase { return true }; return false }, "failed")
        await sut.checkIfDue()
        XCTAssertEqual(cli.runs(of: "--download-update").count, 1)

        let relaunched = updatingStore(cli, defaults: defaults)
        await relaunched.checkIfDue()
        await eventually({ cli.runs(of: "--download-update").count == 2 }, "the next launch tries again")
    }

    func test_with_the_second_switch_off_update_downloads_then_restarts() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: defaults)
        sut.autoInstall = false
        XCTAssertEqual(defaults.object(forKey: UpdateStore.Key.autoInstall) as? Bool, false)

        await sut.checkIfDue()
        XCTAssertEqual(cli.runs(of: "--download-update"), [], "not on its own")
        XCTAssertEqual(sut.notice, UpdateStore.Notice(version: "2.0.1", state: .available(canUpdate: true)))

        sut.update()
        await eventually({ self.terminated == 1 }, "restarts once it's ready")
        XCTAssertEqual(sut.phase, .ready(version: "2.0.1"))
        XCTAssertEqual(cli.runs(of: "--download-update"), [Self.downloadArgs])
    }

    func test_update_while_work_runs_waits_for_restart_to_update() async throws {
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())
        sut.autoInstall = false
        await sut.checkIfDue()
        let ticket = hold.begin(TerminationHold.building, stop: nil)
        defer { hold.end(ticket) }

        await sut.startDownload(userAsked: true)?.value

        XCTAssertEqual(sut.phase, .ready(version: "2.0.1"))
        XCTAssertEqual(terminated, 0, "not while a build runs")
        XCTAssertEqual(sut.notice?.state, .ready(installsOnQuit: true), "asked for: a quit installs it")
        sut.restartToUpdate()
        XCTAssertEqual(terminated, 1, "the quit asks about the build, as every quit does")
    }

    func test_turning_the_second_switch_on_starts_the_download() async throws {
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())
        sut.autoInstall = false
        await sut.checkIfDue()
        XCTAssertEqual(cli.runs(of: "--download-update"), [])
        sut.autoInstall = true
        await eventually({ sut.phase == .ready(version: "2.0.1") }, "downloaded")
    }

    // MARK: Installing on the way out

    func test_a_quit_hands_the_ready_update_to_the_helper() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        let sut = try await readyStore(cli, defaults: defaults)
        try cli.write("install", Self.installed())
        var replies: [Bool] = []

        XCTAssertTrue(sut.handOver { replies.append($0) })

        XCTAssertTrue(sut.installPending)
        XCTAssertEqual(sut.phase, .installing(version: "2.0.1"))
        XCTAssertEqual(replies, [], "not from inside the call")
        await eventually({ replies == [true] }, "the quit goes on once the helper is started")
        XCTAssertEqual(cli.runs(of: "--install-update"), [
            "--json --install-update /cache/a/Graft.app --app-path \(Self.appPath) --wait-pid 4242",
        ])
        let attempt = try JSONDecoder().decode(
            UpdateStore.Attempt.self, from: try XCTUnwrap(defaults.data(forKey: UpdateStore.Key.attempt))
        )
        XCTAssertEqual(attempt, UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: clock.now))
    }

    func test_restart_to_update_quits_and_the_helper_reopens_graft() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        try cli.write("install", Self.installed())

        sut.restartToUpdate()
        XCTAssertEqual(terminated, 1)
        var replies: [Bool] = []
        XCTAssertTrue(sut.handOver { replies.append($0) })
        await eventually({ replies == [true] })
        XCTAssertEqual(cli.runs(of: "--install-update").first?.hasSuffix("--wait-pid 4242 --relaunch"), true)
    }

    func test_keep_working_takes_back_the_restart() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        try cli.write("install", Self.installed())
        sut.restartToUpdate()
        sut.quitCanceled()

        var replies: [Bool] = []
        XCTAssertTrue(sut.handOver { replies.append($0) }, "the switch still installs on quit")
        await eventually({ replies == [true] })
        XCTAssertFalse(cli.runs(of: "--install-update").first?.contains("--relaunch") ?? true,
                       "a later quit doesn't reopen")
    }

    func test_nothing_is_installed_while_work_runs() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        let ticket = hold.begin(TerminationHold.reinstalling, stop: nil)
        defer { hold.end(ticket) }

        XCTAssertFalse(sut.handOver { _ in XCTFail("nothing handed over") })
        XCTAssertFalse(sut.installPending)
        XCTAssertEqual(cli.runs(of: "--install-update"), [])
    }

    func test_with_the_switch_off_a_quit_installs_only_what_was_asked_for() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        sut.autoInstall = false
        XCTAssertEqual(sut.notice?.state, .ready(installsOnQuit: false))
        XCTAssertFalse(sut.handOver { _ in XCTFail("nothing handed over") })
        XCTAssertEqual(cli.runs(of: "--install-update"), [])
    }

    func test_while_an_install_is_pending_no_download_starts() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        try cli.write("install", Self.installed())
        try cli.write("check2", line(latest: "2.0.2"))
        XCTAssertTrue(sut.handOver { _ in })
        clock.now += 25 * 60 * 60
        await sut.checkNow()

        XCTAssertNil(sut.startDownload(userAsked: true))
        XCTAssertEqual(cli.runs(of: "--download-update").count, 1, "the helper's download is left alone")
        XCTAssertFalse(sut.handOver { _ in XCTFail("one handover") }, "and a second quit hands over nothing")
    }

    func test_a_helper_that_cannot_start_lets_a_quit_quit_and_says_why() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        let sut = try await readyStore(cli, defaults: defaults)
        let why = "Graft can't update itself in /Example: this account can't change that folder."
        try cli.write("install", Self.installed(ok: false, message: why))
        try cli.write("install-status", "1")

        var replies: [Bool] = []
        XCTAssertTrue(sut.handOver { replies.append($0) })
        await eventually({ replies == [true] }, "a quit still quits")

        XCTAssertFalse(sut.installPending)
        XCTAssertEqual(sut.phase, .failed(version: "2.0.1", message: why, retryable: false))
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt))
        XCTAssertEqual(defaults.string(forKey: UpdateStore.Key.failedVersion), "2.0.1")
    }

    func test_restart_to_update_that_cannot_start_the_helper_stays_open() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        try cli.write("install", Self.installed(ok: false, message: "No."))
        try cli.write("install-status", "1")
        sut.restartToUpdate()

        var replies: [Bool] = []
        XCTAssertTrue(sut.handOver { replies.append($0) })
        await eventually({ replies == [false] }, "the restart is canceled, to say why")
        XCTAssertEqual(sut.notice?.state, .failed("No.", retryable: false))
    }

    func test_an_install_that_never_answers_does_not_keep_graft_from_quitting() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        let sut = try await readyStore(cli, defaults: defaults)
        try cli.write("install", Self.installed(ok: false, message: "Too late to matter."))
        try cli.write("install-status", "1")
        // The stand-in install waits for a go-ahead that comes after the
        // timeout.
        try cli.write("install.sh", cli.wait(for: "go"))
        sut.handoverTimeout = .milliseconds(300)

        var replies: [Bool] = []
        let started = Date()
        XCTAssertTrue(sut.handOver { replies.append($0) })
        await eventually({ replies == [true] }, "quit after the timeout")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertNotNil(defaults.data(forKey: UpdateStore.Key.attempt), "the next launch still says")

        // Its late answer changes nothing: the quit already went ahead.
        try cli.go("go")
        await eventually({ cli.runs(of: "--install-update").count == 1 })
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(replies, [true])
        XCTAssertEqual(sut.phase, .installing(version: "2.0.1"))
    }

    func test_a_launch_still_on_the_old_version_says_the_install_did_not_take() throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        defaults.set(try JSONEncoder().encode(UpdateStore.Attempt(version: "2.0.1", from: "2.0")),
                     forKey: UpdateStore.Key.attempt)

        let sut = updatingStore(cli, defaults: defaults)

        XCTAssertEqual(sut.phase, .failed(version: "2.0.1", message: UpdateStore.installDidNotTake(.appleSilicon), retryable: false))
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), "said once")
        XCTAssertEqual(defaults.string(forKey: UpdateStore.Key.failedVersion), "2.0.1")
    }

    func test_a_launch_of_the_new_version_forgets_the_attempt() throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        defaults.set(try JSONEncoder().encode(UpdateStore.Attempt(version: "2.0.1", from: "2.0")),
                     forKey: UpdateStore.Key.attempt)

        let sut = updatingStore(cli, defaults: defaults, appVersion: "2.0.1")

        XCTAssertEqual(sut.phase, .idle)
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt))
        XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion))
    }

    // MARK: The helper's log

    /// The helper's line for an install that worked, as `app_update.HELPER`
    /// writes it after its time (tests/test_app_update_helper.py pins it).
    private static func installedLine(_ version: String = "2.0.1") -> String {
        "installed Graft \(version) at \(appPath); the old one is in the Trash at /private/var/empty/Example/Trash/Graft.app"
    }

    /// Its first line, with its pid (2.4.1).
    private static func startedLine(pid: Int32 = 4321, _ version: String = "2.0.1") -> String {
        "started installing Graft \(version) as pid \(pid)"
    }

    /// What its trap says once it has put back what it moved (2.4.1).
    private static func interruptedLine(_ version: String = "2.0.1") -> String {
        "interrupted installing Graft \(version): the download is back where it was"
    }

    private static func waitingLine(_ version: String = "2.0.1") -> String {
        "waiting for Graft (pid 4242) to quit, to install Graft \(version) at \(appPath)"
    }

    /// The helper's pid, as the store asks after it: running until a test
    /// says otherwise, or for `looksBeforeItEnds` looks, and each pid asked
    /// about.
    private final class HelperProcess {
        var runs = true
        var looksBeforeItEnds = Int.max
        private(set) var looks = 0
        private(set) var asked: Set<Int32> = []
        func check(_ pid: Int32) -> Bool {
            asked.insert(pid)
            looks += 1
            return runs && looks <= looksBeforeItEnds
        }
    }

    // MARK: Ended partway

    /// A logout, restart or shutdown ended the helper partway, and its trap
    /// put back what it had moved: no failure, nothing marked as failed, and
    /// the update is downloaded again on its own, to install at a later quit.
    /// Its word decides, even when its pid has come to be another running
    /// process's since: nothing waits on that.
    func test_an_interrupted_install_is_tried_again_not_called_a_failure() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let at = clock.now
        try attempt(at: at, in: defaults)
        try writeLog([
            logged(Self.startedLine(), at: at + 1),
            logged(Self.waitingLine(), at: at + 1),
            logged(Self.interruptedLine(), at: at + 3),
        ])

        let sut = updatingStore(cli, defaults: defaults, processRuns: { _ in true })

        XCTAssertEqual(sut.phase, .idle)
        XCTAssertNil(sut.verdictTask, "nothing waited on")
        XCTAssertNil(sut.notice)
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), "read once")
        XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion), "not marked as failed")
        await sut.checkIfDue()
        await eventually({ sut.phase == .ready(version: "2.0.1") }, "downloaded again on its own")
    }

    /// Killed outright, by a SIGKILL no trap catches: it began, said
    /// nothing since, and its pid is gone. An interruption too.
    func test_a_helper_killed_without_a_word_is_tried_again() throws {
        let defaults = try throwawayDefaults()
        let at = clock.now
        try attempt(at: at, in: defaults)
        try writeLog([logged(Self.startedLine(), at: at + 1), logged(Self.waitingLine(), at: at + 1)])
        let helper = HelperProcess()
        helper.runs = false

        let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults, processRuns: helper.check)

        XCTAssertEqual(helper.asked, [4321])
        XCTAssertEqual(sut.phase, .idle)
        XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion))
    }

    /// Only this attempt's helper counts: a start or an interruption before
    /// the attempt, or for another version, says nothing about it, and a
    /// refusal after its start is a refusal. Each is still a failure, and no
    /// launch waits on it, however long its pid runs.
    func test_only_this_attempt_s_start_or_interruption_counts() throws {
        let at = clock.now
        let refused = "not installed: it has no notarization ticket"
        let logs: [(String, [String])] = [
            ("a start before the attempt", [logged(Self.startedLine(), at: at - 1)]),
            ("another version's start", [logged(Self.startedLine("2.0.10"), at: at + 1)]),
            ("an interruption before the attempt", [logged(Self.interruptedLine(), at: at - 1)]),
            ("another version's interruption", [logged(Self.interruptedLine("2.0.10"), at: at + 1)]),
            ("refused after it began", [logged(Self.startedLine(), at: at + 1), logged(refused, at: at + 2)]),
            ("a start with no pid", [logged("started installing Graft 2.0.1 as pid x1", at: at + 1)]),
            ("not the helper's line", ["x started installing Graft 2.0.1 as pid 4321",
                                       "x interrupted installing Graft 2.0.1: nothing was moved"]),
        ]
        for (name, lines) in logs {
            let defaults = try throwawayDefaults()
            try attempt(at: at, in: defaults)
            try writeLog(lines)

            let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults, processRuns: { _ in true })

            XCTAssertEqual(sut.phase, .failed(version: "2.0.1", message: UpdateStore.installDidNotTake(.appleSilicon),
                                              retryable: false), name)
            XCTAssertEqual(defaults.string(forKey: UpdateStore.Key.failedVersion), "2.0.1", name)
            XCTAssertNil(sut.verdictTask, name)
        }
    }

    // MARK: Opened again within seconds

    /// Opened again within seconds of an installing quit: the helper is
    /// still checking or swapping, so nothing is said, and nothing is
    /// downloaded, until it ends. Then what it said: installed (under this
    /// copy, so not downloaded again this launch, and quit and reopen to
    /// finish), or a refusal.
    func test_a_launch_while_the_helper_still_runs_waits_for_its_word() async throws {
        for (name, outcome, fails) in [
            ("installed", Self.installedLine(), false),
            ("refused", "not installed: it has no notarization ticket", true),
        ] {
            let defaults = try throwawayDefaults()
            let cli = try UpdateCLI(test: self)
            try cli.write("check", line())
            try cli.write("download.sh", Self.prints(Self.downloaded()))
            let at = clock.now
            try attempt(at: at, in: defaults)
            let began = [logged(Self.startedLine(), at: at + 1), logged(Self.waitingLine(), at: at + 1)]
            try writeLog(began)
            let helper = HelperProcess()

            let sut = updatingStore(cli, defaults: defaults, processRuns: helper.check)
            sut.verdictPoll = .milliseconds(20)

            XCTAssertEqual(sut.phase, .finishing(version: "2.0.1"), name)
            XCTAssertEqual(sut.notice?.state, .finishing, name)
            XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion), "\(name): no false failure")
            XCTAssertNotNil(defaults.data(forKey: UpdateStore.Key.attempt), "\(name): kept until it's settled")
            await sut.checkIfDue()
            XCTAssertEqual(cli.runs(of: "--download-update"), [], "\(name): nothing downloaded while it installs")
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(sut.phase, .finishing(version: "2.0.1"), "\(name): still waiting")

            try writeLog(began + [logged(outcome, at: at + 4)])
            helper.runs = false
            await eventually({ sut.phase != .finishing(version: "2.0.1") }, "\(name): settled once it ends")

            XCTAssertEqual(helper.asked, [4321], name)
            XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), name)
            if fails {
                XCTAssertEqual(sut.phase, .failed(version: "2.0.1", message: UpdateStore.installDidNotTake(.appleSilicon),
                                                  retryable: false), name)
                XCTAssertEqual(defaults.string(forKey: UpdateStore.Key.failedVersion), "2.0.1", name)
            } else {
                XCTAssertEqual(sut.phase, .reopenToFinish(version: "2.0.1"), name)
                XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion), name)
                sut.startDownloadIfWanted()
                XCTAssertEqual(sut.phase, .reopenToFinish(version: "2.0.1"),
                               "\(name): it's in place: not downloaded again")
                try await Task.sleep(for: .milliseconds(200))
                XCTAssertEqual(cli.runs(of: "--download-update"), [], name)
            }
        }
    }

    /// Installed while an early launch waited (the 2.4.1 review): this
    /// process is the old copy, now in the Trash, so the banner says to quit
    /// and reopen, and nothing is downloaded, not even by Update. Check for
    /// Updates… says the same. No Restart button: there is no checked
    /// download, and no helper left to reopen Graft.
    func test_an_install_that_ends_under_an_early_launch_says_to_quit_and_reopen() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let at = clock.now
        try attempt(at: at, in: defaults)
        let began = [logged(Self.startedLine(), at: at + 1)]
        try writeLog(began)
        let helper = HelperProcess()
        let sut = updatingStore(cli, defaults: defaults, processRuns: helper.check)
        sut.verdictPoll = .milliseconds(20)

        try writeLog(began + [logged(Self.installedLine(), at: at + 4)])
        helper.runs = false
        await sut.verdictTask?.value

        XCTAssertEqual(sut.phase, .reopenToFinish(version: "2.0.1"))
        let notice = try XCTUnwrap(sut.notice)
        XCTAssertEqual(notice, UpdateStore.Notice(version: "2.0.1", state: .reopenToFinish))
        XCTAssertEqual(UpdateNotice.text(notice), "Graft 2.0.1 is installed. Quit and reopen Graft to finish.")
        XCTAssertFalse(UpdateCheckingNotice.shows(checking: true, over: notice))
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), "settled")
        XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion))

        await sut.checkNow()
        XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
            title: "Graft 2.0.1 is installed", message: "Quit and reopen Graft to finish.",
            action: nil, release: nil, cancel: "OK"
        ))
        sut.update()
        sut.restartToUpdate()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(cli.runs(of: "--download-update"), [], "nothing downloaded over it")
        XCTAssertEqual(sut.phase, .reopenToFinish(version: "2.0.1"))
        XCTAssertEqual(terminated, 0, "nothing quits on its own")
    }

    /// A launch that wasn't early never says to reopen: the new version's
    /// own, or the old version's after a logged install (put back by hand),
    /// with the helper long gone.
    func test_a_launch_after_an_install_that_was_not_early_does_not_say_to_reopen() throws {
        for (name, version) in [("the new version's launch", "2.0.1"), ("the old version's, put back", "2.0")] {
            let defaults = try throwawayDefaults()
            let at = clock.now
            try attempt(at: at, in: defaults)
            try writeLog([logged(Self.startedLine(), at: at + 1), logged(Self.installedLine(), at: at + 4)])
            let helper = HelperProcess()
            helper.runs = false

            let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults, appVersion: version,
                                    processRuns: helper.check)

            XCTAssertEqual(sut.phase, .idle, name)
            XCTAssertNil(sut.notice, name)
            XCTAssertNil(sut.verdictTask, "\(name): nothing waited on")
            XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), name)
        }
    }

    /// An early launch's wait has its own line (the 2.4.1 review). It reused
    /// the quit's: "Installing…", and Check for Updates…'s "Graft installs it
    /// as it quits", which this process isn't doing. The quit's own banner
    /// and alert are as they were.
    func test_an_early_launch_s_wait_says_it_is_finishing_the_install() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        let at = clock.now
        try attempt(at: at, in: defaults)
        try writeLog([logged(Self.startedLine(), at: at + 1)])

        let sut = updatingStore(cli, defaults: defaults, processRuns: { _ in true })

        XCTAssertEqual(sut.phase, .finishing(version: "2.0.1"))
        let notice = try XCTUnwrap(sut.notice)
        XCTAssertEqual(notice, UpdateStore.Notice(version: "2.0.1", state: .finishing))
        XCTAssertEqual(UpdateNotice.text(notice), "Finishing the install of Graft 2.0.1…")
        XCTAssertFalse(UpdateCheckingNotice.shows(checking: true, over: notice))
        await sut.checkNow()
        XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
            title: "Finishing the install of Graft 2.0.1…", message: "Graft reports the result when the install finishes.",
            action: nil, release: nil, cancel: "OK"
        ))
        XCTAssertEqual(cli.runs(of: "--download-update"), [], "nothing downloaded while it waits")

        // The quit's own: unchanged.
        let quitCLI = try UpdateCLI(test: self)
        let quitting = try await readyStore(quitCLI, defaults: try throwawayDefaults())
        try quitCLI.write("install", Self.installed())
        XCTAssertTrue(quitting.handOver { _ in })
        XCTAssertEqual(quitting.phase, .installing(version: "2.0.1"))
        let installing = try XCTUnwrap(quitting.notice)
        XCTAssertEqual(installing, UpdateStore.Notice(version: "2.0.1", state: .installing))
        XCTAssertEqual(UpdateNotice.text(installing), "Installing Graft 2.0.1…")
        XCTAssertEqual(quitting.alert(for: .available(try XCTUnwrap(quitting.lastAnswer))), UpdateStore.CheckAlert(
            title: "Installing Graft 2.0.1…", message: "Graft installs it as it quits.",
            action: nil, release: nil, cancel: "OK"
        ))
    }

    /// A pid that still runs when the patience is up (the helper is slow
    /// or hung, or the number is another process's by now) is waited for
    /// only so long, and isn't ruled interrupted (the 2.4.1 review): that
    /// downloaded the update again over the copy the helper may still be
    /// installing. Nothing is decided: no failure, no download, not even by
    /// Update, and the attempt is kept. The next launch decides: the helper
    /// gone without a word by then is an interruption, tried again.
    func test_a_helper_still_running_past_the_patience_is_left_to_the_next_launch() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let at = clock.now
        try attempt(at: at, in: defaults)
        try writeLog([logged(Self.startedLine(), at: at + 1)])
        let helper = HelperProcess()

        let sut = updatingStore(cli, defaults: defaults, processRuns: helper.check)
        sut.verdictPoll = .milliseconds(20)
        sut.helperPatience = .milliseconds(300)
        XCTAssertEqual(sut.phase, .finishing(version: "2.0.1"))
        await sut.checkIfDue()
        await sut.verdictTask?.value

        XCTAssertTrue(helper.runs, "premise: it still runs")
        XCTAssertEqual(sut.phase, .undecided(version: "2.0.1"))
        let notice = try XCTUnwrap(sut.notice)
        XCTAssertEqual(notice, UpdateStore.Notice(version: "2.0.1", state: .undecided))
        XCTAssertEqual(UpdateNotice.text(notice),
                       "Graft 2.0.1 may still be installing. Graft checks again the next time it opens.")
        XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion), "no failure")
        XCTAssertNotNil(defaults.data(forKey: UpdateStore.Key.attempt), "kept for the next launch")
        sut.startDownloadIfWanted()
        sut.update()
        await sut.checkNow()
        XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
            title: "Graft 2.0.1 may still be installing", message: "Graft checks again the next time it opens.",
            action: nil, release: nil, cancel: "OK"
        ))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(cli.runs(of: "--download-update"), [], "nothing downloaded over its copy")
        XCTAssertEqual(sut.phase, .undecided(version: "2.0.1"))

        // The next launch: gone without a word since.
        helper.runs = false
        let next = updatingStore(cli, defaults: defaults, processRuns: helper.check)
        XCTAssertEqual(next.phase, .idle)
        XCTAssertNil(next.verdictTask, "nothing waited on")
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), "decided")
        XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion), "not marked as failed")
        await next.checkIfDue()
        await eventually({ next.phase == .ready(version: "2.0.1") }, "downloaded again on its own")
    }

    /// The patience is up, and the helper is gone without a word by the
    /// wait's next look: an interruption, tried again, as before. Only a
    /// helper that still runs is left undecided, not one the wait outlasted.
    func test_a_helper_gone_without_a_word_after_the_patience_is_tried_again() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let at = clock.now
        try attempt(at: at, in: defaults)
        try writeLog([logged(Self.startedLine(), at: at + 1)])
        let helper = HelperProcess()
        // The launch's look, and the wait's first; gone by its next, which
        // comes a poll later, after the patience.
        helper.looksBeforeItEnds = 2

        let sut = updatingStore(cli, defaults: defaults, processRuns: helper.check)
        sut.verdictPoll = .milliseconds(400)
        sut.helperPatience = .milliseconds(100)
        XCTAssertEqual(sut.phase, .finishing(version: "2.0.1"))
        await sut.checkIfDue()
        await sut.verdictTask?.value

        XCTAssertEqual(helper.looks, 3, "premise: gone at the look after the patience")
        XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion))
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt))
        await eventually({ sut.phase == .ready(version: "2.0.1") }, "downloaded again on its own")
    }

    private func attempt(at: Date?, in defaults: UserDefaults) throws {
        defaults.set(try JSONEncoder().encode(UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: at)),
                     forKey: UpdateStore.Key.attempt)
    }

    /// The install worked and the old version was put back by hand since
    /// (a downgrade): the helper's log says it installed 2.0.1 after the
    /// attempt was written down. Not a failure, and 2.0.1 isn't marked as
    /// one, so it still downloads on its own.
    func test_a_launch_on_the_old_version_after_a_logged_install_is_not_a_failure() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let at = clock.now
        try attempt(at: at, in: defaults)
        try writeLog([
            logged("waiting for Graft (pid 4242) to quit, to install Graft 2.0.1 at \(Self.appPath)", at: at + 1),
            logged(Self.installedLine(), at: at + 2),
        ])

        let sut = updatingStore(cli, defaults: defaults)

        XCTAssertEqual(sut.phase, .idle)
        XCTAssertNil(sut.notice)
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), "read once")
        XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion))
        await sut.checkIfDue()
        await eventually({ sut.phase == .ready(version: "2.0.1") }, "2.0.1 still downloads on its own")
    }

    /// The helper's times are whole seconds: an install in the same second
    /// as the attempt is logged with that second, which counts.
    func test_an_install_logged_in_the_attempt_s_own_second_counts() throws {
        let defaults = try throwawayDefaults()
        try attempt(at: clock.now + 0.7, in: defaults)
        try writeLog([logged(Self.installedLine(), at: clock.now)])

        let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults)

        XCTAssertEqual(sut.phase, .idle)
    }

    /// A line whose time has an offset (the helper's since 2.1) is read in
    /// that offset, whatever this Mac's zone is: the helper's zone is the
    /// CLI's, which has any TZ the user's shell profile sets. Here zones a
    /// day apart, and one half an hour off the hour: an install two seconds
    /// after the attempt counts, one two seconds before doesn't, and one in
    /// the attempt's own second does.
    func test_an_install_logged_in_another_zone_is_read_by_its_offset() throws {
        let attempt = UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: clock.now + 0.7)
        for name in ["Pacific/Kiritimati", "Etc/GMT+12", "Asia/Kolkata", "UTC"] {
            let zone = try XCTUnwrap(TimeZone(identifier: name))
            func counts(at date: Date) throws -> Bool {
                try writeLog([logged(Self.installedLine(), at: date, in: zone)])
                return UpdateStore.installLogged(attempt, in: updateLog)
            }
            XCTAssertTrue(try counts(at: clock.now + 2), name)
            XCTAssertTrue(try counts(at: clock.now), "the attempt's own second: \(name)")
            XCTAssertFalse(try counts(at: clock.now - 2), name)
        }
        XCTAssertTrue(logged("x", at: clock.now, in: TimeZone(identifier: "Pacific/Kiritimati")!).hasSuffix(" +1400 x"),
                      "the form tested is the helper's")
    }

    /// A line whose time has no offset never counts. Only 2.0.2's helper
    /// wrote those, for an update its own app started, whose attempt has no
    /// time and is never compared (`test_an_attempt_with_no_time_does_not_
    /// read_the_log`). Every attempt with a time is a 2.1 or later app's,
    /// whose helper writes the offset. Read in this Mac's zone, which needn't
    /// be the one it was written in, a 2.0.2 line could land after a later
    /// attempt: 2.0.2's "installed Graft 2.2", then 2.1 put back by hand and
    /// its own update to 2.2 failing, would read as installed (the 2.1
    /// review). So whenever it was written, it doesn't count; the helper's
    /// own form, from the attempt's second on, does.
    func test_an_install_logged_without_an_offset_never_counts_for_an_attempt_with_a_time() throws {
        let attempt = UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: clock.now + 0.7)
        func counts(at date: Date, offset: Bool) throws -> Bool {
            try writeLog([logged(Self.installedLine(), at: date, offset: offset)])
            return UpdateStore.installLogged(attempt, in: updateLog)
        }

        for later in [0, 2, 60 * 60, 14 * 60 * 60] as [TimeInterval] {
            XCTAssertFalse(try counts(at: clock.now + later, offset: false), "\(later) s after, with no offset")
            XCTAssertTrue(try counts(at: clock.now + later, offset: true), "\(later) s after, with its offset")
        }
        XCTAssertFalse(logged("x", at: clock.now, offset: false).contains("+"), "the form tested is 2.0.2's")
    }

    /// The 2.1 review's case, through a launch: an old "installed" line
    /// with no offset, from 2.0.2's helper, written later in this Mac's
    /// digits than the attempt, then this attempt's own helper saying no.
    /// The launch still on the old version says the install didn't take.
    func test_an_old_install_line_without_an_offset_does_not_hide_a_failed_install() throws {
        let defaults = try throwawayDefaults()
        try attempt(at: clock.now, in: defaults)
        try writeLog([
            logged(Self.installedLine(), at: clock.now + 9 * 60 * 60, offset: false),
            logged("not installed: couldn't move Graft 2.0.1 to \(Self.appPath)", at: clock.now + 2),
        ])

        let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults)

        XCTAssertEqual(sut.phase, .failed(version: "2.0.1", message: UpdateStore.installDidNotTake(.appleSilicon), retryable: false))
    }

    /// A line the helper wrote right after a tool's output that ended with
    /// no newline: 2.3's helper kept lsregister's "failed to scan …: -10814
    /// from spotlight" so, and its "installed" line ran on from it (the
    /// 2.3.1 review). The helper's time and line still count where they
    /// begin, and only as they would at a line's start: after the attempt,
    /// in the helper's own form, for the attempt's version.
    func test_an_install_logged_after_a_tool_s_unended_line_still_counts() throws {
        let attempt = UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: clock.now + 0.7)
        let spotlight = "failed to scan /private/var/empty/Example/Trash/Graft.app: -10814 from spotlight"
        func counts(_ line: String) throws -> Bool {
            try writeLog([logged("waiting for Graft (pid 4242) to quit", at: clock.now), line])
            return UpdateStore.installLogged(attempt, in: updateLog)
        }

        XCTAssertTrue(try counts(spotlight + logged(Self.installedLine(), at: clock.now + 2)))
        XCTAssertTrue(try counts("-10814" + logged(Self.installedLine(), at: clock.now + 2)), "after digits")
        XCTAssertFalse(try counts(spotlight + logged(Self.installedLine(), at: clock.now - 2)), "before the attempt")
        XCTAssertFalse(try counts(spotlight + logged(Self.installedLine("2.0.2"), at: clock.now + 2)), "another version")
        XCTAssertFalse(try counts(spotlight + logged(Self.installedLine(), at: clock.now + 2, offset: false)),
                       "a time with no offset")
        XCTAssertFalse(try counts(spotlight + " " + Self.installedLine()), "no time at all")
    }

    /// A time with anything but a plain ±hhmm after it isn't the helper's,
    /// so the line doesn't count. Each line's time is half an hour before
    /// the attempt in UTC's digits: read with an offset of -0100, it's half
    /// an hour after, and counts (the first line); read with any of the
    /// others, as an offset or as anything, it would count too.
    func test_a_time_with_a_malformed_offset_is_not_read() throws {
        let attempt = UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: clock.now)
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let time = String(logged("x", at: clock.now - 30 * 60, in: utc).prefix(19))
        try writeLog(["\(time) -0100 \(Self.installedLine())"])
        XCTAssertTrue(UpdateStore.installLogged(attempt, in: updateLog), "a well-formed -0100")

        for offset in ["-01:00", "0100", "-010", "-01000", "-\u{FF10}\u{FF11}\u{FF10}\u{FF10}", "~0100", "-01a0",
                       "-2400", "-0060", " -0100"] {
            try writeLog(["\(time) \(offset) \(Self.installedLine())"])
            XCTAssertFalse(UpdateStore.installLogged(attempt, in: updateLog), offset)
        }
    }

    /// A genuine failure still says so, whatever else the log holds: the
    /// helper's own "not installed", no log at all, an install of the same
    /// version from before the attempt, or of another version.
    func test_a_launch_on_the_old_version_with_no_install_logged_since_says_it_did_not_take() throws {
        let at = clock.now
        let refused = "not installed: couldn't move Graft 2.0.1 to \(Self.appPath)"
        let logs: [(String, [String]?)] = [
            ("the helper said no", [logged(refused, at: at + 2)]),
            ("no log", nil),
            ("an empty log", []),
            ("an earlier install of 2.0.1", [logged(Self.installedLine(), at: at - 1), logged(refused, at: at + 2)]),
            ("another version", [logged(Self.installedLine("2.0.2"), at: at + 2)]),
            ("a version 2.0.1 begins", [logged(Self.installedLine("2.0.10"), at: at + 2)]),
            ("not the helper's line", [logged("waiting for Graft (pid 4242) to quit, to install Graft 2.0.1 at "
                                              + Self.appPath, at: at + 2),
                                       "x installed Graft 2.0.1 at \(Self.appPath)",
                                       Self.installedLine()]),
        ]
        for (name, lines) in logs {
            let defaults = try throwawayDefaults()
            try attempt(at: at, in: defaults)
            try? FileManager.default.removeItem(at: updateLog)
            if let lines { try writeLog(lines) }

            let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults)

            XCTAssertEqual(sut.phase, .failed(version: "2.0.1", message: UpdateStore.installDidNotTake(.appleSilicon), retryable: false), name)
            XCTAssertEqual(defaults.string(forKey: UpdateStore.Key.failedVersion), "2.0.1", name)
        }
    }

    /// An attempt with no time (2.0.2 wrote them so) can't be placed in the
    /// log: as before, a launch still on the old version says it didn't
    /// take.
    func test_an_attempt_with_no_time_does_not_read_the_log() throws {
        let defaults = try throwawayDefaults()
        try attempt(at: nil, in: defaults)
        try writeLog([logged(Self.installedLine(), at: clock.now)])

        let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults)

        XCTAssertEqual(sut.phase, .failed(version: "2.0.1", message: UpdateStore.installDidNotTake(.appleSilicon), retryable: false))
    }

    /// Only the log's last stretch is read: the helper appends to it on
    /// every update, so the newest lines are at its end.
    func test_an_install_logged_after_a_long_log_still_counts() throws {
        let defaults = try throwawayDefaults()
        try attempt(at: clock.now, in: defaults)
        let filler = Array(repeating: logged("not installed: an older try", at: clock.now - 86_400), count: 40_000)
        try writeLog(filler + [logged(Self.installedLine(), at: clock.now + 2)])

        let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults)

        XCTAssertEqual(sut.phase, .idle)
    }

    /// Something that isn't a file where the log goes (here a FIFO, whose
    /// open would wait for a writer forever) isn't read: the launch doesn't
    /// hang on it, and can't tell, so it says the install didn't take.
    func test_a_log_that_is_not_a_file_is_not_read() async throws {
        try? FileManager.default.removeItem(at: updateLog)
        XCTAssertEqual(mkfifo(updateLog.path, 0o600), 0)
        let attempt = UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: clock.now)
        let log = updateLog
        final class Reply: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Bool?
            func set(_ new: Bool) { lock.withLock { value = new } }
            func get() -> Bool? { lock.withLock { value } }
        }
        let reply = Reply()
        let read = Task.detached { reply.set(UpdateStore.installLogged(attempt, in: log)) }
        let deadline = Date() + 3
        while reply.get() == nil, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let answered = reply.get()
        if answered == nil {
            // A reader stuck in open() goes once the FIFO's other end opens.
            let fd = open(log.path, O_WRONLY | O_NONBLOCK)
            if fd >= 0 { close(fd) }
        }
        await read.value
        XCTAssertEqual(answered, false, "read the FIFO, or hung on it")
    }

    /// A symlink where the log goes isn't followed, even to a file that
    /// says it installed: one open that refuses it (`O_NOFOLLOW`), so
    /// nothing can be swapped in between a look at the path and the read.
    func test_a_symlink_at_the_log_path_is_not_followed() throws {
        let elsewhere = updateLog.deletingLastPathComponent().appending(path: "elsewhere.log")
        try (logged(Self.installedLine(), at: clock.now + 2) + "\n").write(to: elsewhere, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: updateLog)
        try FileManager.default.createSymbolicLink(at: updateLog, withDestinationURL: elsewhere)
        let attempt = UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: clock.now)

        XCTAssertTrue(UpdateStore.installLogged(attempt, in: elsewhere), "the file itself says so")
        XCTAssertFalse(UpdateStore.installLogged(attempt, in: updateLog), "read through a symlink")
    }

    /// The read is the log's last MiB, to the byte: a line that starts
    /// exactly a MiB from the end is read whole; one a byte further back
    /// loses its first byte, and isn't the helper's line any more.
    func test_only_the_log_s_last_mib_is_read() throws {
        let mib = 1 << 20
        let installed = logged(Self.installedLine(), at: clock.now + 2) + "\n"
        let attempt = UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: clock.now)
        // Before the line, a stretch that says nothing, so the log is longer
        // than a MiB either way; after it, `after` bytes that say nothing.
        func log(after: Int) throws {
            let before = String(repeating: "y", count: 99) + "\n"
            let filler = String(repeating: "x", count: after - 1) + "\n"
            try (before + installed + filler).write(to: updateLog, atomically: true, encoding: .utf8)
        }

        try log(after: mib - installed.utf8.count)
        XCTAssertTrue(UpdateStore.installLogged(attempt, in: updateLog), "starts a MiB from the end")
        try log(after: mib - installed.utf8.count + 1)
        XCTAssertFalse(UpdateStore.installLogged(attempt, in: updateLog), "starts a MiB and a byte from the end")
    }

    // MARK: Reading the log: interrupted and short reads

    /// A `pread` stand-in over the real one: the reads it was asked for, as
    /// (offset, count), and its answers, decided per call by `answer`, which
    /// gets the call's index and may set `errno` and return -1, return 0, or
    /// pass a byte count to read for real (capped at what was asked).
    private final class Reads: @unchecked Sendable {
        var asked: [(offset: off_t, count: Int)] = []
        let answer: (Int) -> Int?

        init(answer: @escaping (Int) -> Int?) { self.answer = answer }

        func read(_ fd: Int32, _ buffer: UnsafeMutableRawPointer, _ count: Int, _ offset: off_t) -> Int {
            let call = asked.count
            asked.append((offset, count))
            guard let most = answer(call) else { return Darwin.pread(fd, buffer, count, offset) }
            if most <= 0 { return most }
            return Darwin.pread(fd, buffer, min(count, most), offset)
        }
    }

    /// Each read interrupted once before it's answered (EINTR), then
    /// answered short, 7 bytes at a time: the tail is still the whole file,
    /// each read asked for where the last one stopped.
    func test_an_interrupted_or_short_read_is_carried_on_where_it_stopped() throws {
        let text = (0..<40).map { "line \($0)" }.joined(separator: "\n") + "\n"
        try text.write(to: updateLog, atomically: true, encoding: .utf8)
        let reads = Reads { call in
            if call % 2 == 0 { errno = EINTR; return -1 }
            return 7
        }

        let tail = try XCTUnwrap(UpdateStore.tail(of: updateLog, read: reads.read))

        XCTAssertEqual(String(decoding: tail, as: UTF8.self), text)
        var expected: off_t = 0
        for (index, asked) in reads.asked.enumerated() {
            XCTAssertEqual(asked.offset, expected, "read \(index) asked at the byte the last one stopped")
            XCTAssertEqual(asked.count, text.utf8.count - Int(expected), "read \(index) asked for the rest")
            if index % 2 == 1 { expected += off_t(min(7, asked.count)) }
        }
        XCTAssertEqual(Int(expected), text.utf8.count)
    }

    /// Past a MiB, the reads start a MiB from the end, and short ones still
    /// add up to exactly that MiB.
    func test_short_reads_of_a_long_log_add_up_to_its_last_mib() throws {
        let mib = UpdateStore.tailLimit
        var bytes = Data(count: mib + 1234)
        for index in bytes.indices { bytes[index] = UInt8(index % 251) }
        try bytes.write(to: updateLog)
        let reads = Reads { _ in 100_000 }

        let tail = try XCTUnwrap(UpdateStore.tail(of: updateLog, read: reads.read))

        XCTAssertEqual(tail, bytes.suffix(mib))
        XCTAssertEqual(reads.asked.first?.offset, 1234)
        XCTAssertEqual(reads.asked.count, (mib + 99_999) / 100_000)
    }

    /// A read that fails for anything but an interruption: nothing to read.
    /// One that finds the end early (the log got shorter since its size
    /// was read): what was read.
    func test_a_failed_read_reads_nothing_and_an_early_end_keeps_what_was_read() throws {
        try "0123456789abcdef\n".write(to: updateLog, atomically: true, encoding: .utf8)

        let failing = Reads { call in
            if call == 0 { return 5 }
            errno = EIO
            return -1
        }
        XCTAssertNil(UpdateStore.tail(of: updateLog, read: failing.read))

        let ending = Reads { call in call == 0 ? 5 : 0 }
        let tail = try XCTUnwrap(UpdateStore.tail(of: updateLog, read: ending.read))
        XCTAssertEqual(String(decoding: tail, as: UTF8.self), "01234")
        XCTAssertEqual(ending.asked.count, 2)
    }

    // MARK: Offsets behind UTC by a half hour

    /// Zones behind UTC on the half hour are read exactly: Marquesas,
    /// -0930, and Newfoundland, -0330. The minutes are behind UTC as the
    /// hours are, never added back.
    func test_a_negative_half_hour_offset_is_read_exactly() throws {
        let said = " installed Graft 2.0.1 at "
        let utc = ISO8601DateFormatter()
        let cases: [(String, String)] = [
            ("2026-11-24 09:30:15 -0930", "2026-11-24T19:00:15Z"),
            ("2026-11-24 09:30:15 -0330", "2026-11-24T13:00:15Z"),
            ("2026-11-24 23:45:00 -0930", "2026-11-25T09:15:00Z"),
            ("2026-11-24 09:30:15 +0530", "2026-11-24T04:00:15Z"),
            ("2026-11-24 09:30:15 +1345", "2026-11-23T19:45:15Z"),
        ]
        for (stamp, instant) in cases {
            let line = stamp + said + "/Applications/Graft.app; the old one is in the Trash"
            XCTAssertEqual(UpdateStore.loggedTime(of: line, saying: said), utc.date(from: instant), stamp)
        }
    }

    /// The same, as the helper writes them, in those zones' own rules:
    /// Marquesas all year, Newfoundland in November (standard time, -0330)
    /// and in May (daylight time, -0230). An install two seconds after the
    /// attempt counts, in its own second counts, and two seconds before
    /// doesn't.
    func test_installs_logged_in_marquesas_and_newfoundland_are_placed_exactly() throws {
        let utc = ISO8601DateFormatter()
        let cases = [
            ("Pacific/Marquesas", "2026-11-24T12:00:00Z", "-0930"),
            ("America/St_Johns", "2026-11-24T12:00:00Z", "-0330"),
            ("America/St_Johns", "2026-05-09T12:00:00Z", "-0230"),
        ]
        for (name, instant, mark) in cases {
            let zone = try XCTUnwrap(TimeZone(identifier: name))
            let at = try XCTUnwrap(utc.date(from: instant))
            let attempt = UpdateStore.Attempt(version: "2.0.1", from: "2.0", at: at)
            let written = logged("x", at: at, in: zone)
            XCTAssertTrue(written.hasSuffix(" \(mark) x"), "\(name): \(written)")
            for (shift, counts) in [(2.0, true), (-2.0, false), (0.0, true)] {
                try writeLog([logged(Self.installedLine(), at: at + shift, in: zone)])
                XCTAssertEqual(UpdateStore.installLogged(attempt, in: updateLog), counts, "\(name) \(instant) \(shift)")
            }
        }
    }

    /// A log whose lines end CRLF (an editor saved it so) is still read a
    /// line at a time: the helper's line after another one counts.
    func test_a_log_with_crlf_lines_is_read_line_by_line() throws {
        let defaults = try throwawayDefaults()
        try attempt(at: clock.now, in: defaults)
        let lines = [
            logged("waiting for Graft (pid 4242) to quit, to install Graft 2.0.1 at \(Self.appPath)", at: clock.now + 1),
            logged(Self.installedLine(), at: clock.now + 2),
        ]
        try (lines.joined(separator: "\r\n") + "\r\n").write(to: updateLog, atomically: true, encoding: .utf8)

        let sut = updatingStore(try UpdateCLI(test: self), defaults: defaults)

        XCTAssertEqual(sut.phase, .idle)
    }

    /// The log's lines: split at LF bytes, with a CR dropped only where it
    /// ends a line (CRLF), one at most.
    func test_the_log_s_lines_split_at_lf_and_drop_a_crlf_s_cr() {
        XCTAssertEqual(UpdateStore.lines(of: Data("a\r\nb\nc\r\n".utf8)), ["a", "b", "c", ""])
        XCTAssertEqual(UpdateStore.lines(of: Data("a\rb\r\r\n\n".utf8)), ["a\rb\r", "", ""])
        XCTAssertEqual(UpdateStore.lines(of: Data()), [""])
    }

    /// The helper's line for an install that worked, word for word as
    /// `app_update.HELPER` writes it, but for its second and the folder it
    /// ran in (here /private/var/empty/Example). Its offset is the one the
    /// helper writes in the zone that test runs it in (+1400). A plain
    /// literal: tests/test_app_update_helper.py reads it from this file,
    /// runs the real helper, and checks the two match.
    static let helperInstalledLine = "2026-11-24 09:30:15 +1400 installed Graft 2.0.2 at /private/var/empty/Example/Applications/Graft.app; the old one is in the Trash at /private/var/empty/Example/Trash/Graft.app"

    /// As `helperInstalledLine`, the helper's first line (2.4.1), with its
    /// pid, and what its trap says when a logout ends it while it waits;
    /// tests/test_app_update_helper.py checks both against the real helper.
    static let helperStartedLine = "2026-11-24 09:30:15 +1400 started installing Graft 2.0.2 as pid 4321"
    static let helperInterruptedLine = "2026-11-24 09:30:15 +1400 interrupted installing Graft 2.0.2: nothing was moved"

    /// The round trip for those two: read by the app's verdict, for an
    /// attempt written down before them.
    func test_the_helper_s_own_start_and_interruption_are_read() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let then = try XCTUnwrap(utc.date(from: DateComponents(
            year: 2026, month: 11, day: 23, hour: 19, minute: 30, second: 15
        )))
        let attempt = UpdateStore.Attempt(version: "2.0.2", from: "2.0.1", at: then - 1)

        try writeLog([Self.helperStartedLine])
        XCTAssertEqual(UpdateStore.verdict(attempt, in: updateLog, running: { $0 == 4321 }), .running(4321))
        XCTAssertEqual(UpdateStore.verdict(attempt, in: updateLog, running: { _ in false }), .interrupted)

        try writeLog([Self.helperStartedLine, Self.helperInterruptedLine])
        XCTAssertEqual(UpdateStore.verdict(attempt, in: updateLog, running: { _ in true }), .interrupted)

        let later = UpdateStore.Attempt(version: "2.0.2", from: "2.0.1", at: then + 1)
        XCTAssertEqual(UpdateStore.verdict(later, in: updateLog, running: { _ in true }), .failed,
                       "both before the attempt")
    }

    /// The round trip: the helper's own line, read by the app. It counts for
    /// an attempt written down before it, or in its second, and not for one
    /// after it, nor for another version's. Its time, 09:30:15 at +1400,
    /// is 19:30:15 UTC the day before, whatever this Mac's zone is.
    func test_the_helper_s_own_line_is_read_as_its_install() throws {
        try writeLog([Self.helperInstalledLine])
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let then = try XCTUnwrap(utc.date(from: DateComponents(
            year: 2026, month: 11, day: 23, hour: 19, minute: 30, second: 15
        )))
        XCTAssertTrue(Self.helperInstalledLine.hasPrefix("2026-11-24 09:30:15 +1400 "))
        func counts(_ version: String, at: Date) -> Bool {
            UpdateStore.installLogged(UpdateStore.Attempt(version: version, from: "2.0.1", at: at), in: updateLog)
        }

        XCTAssertTrue(counts("2.0.2", at: then - 1))
        XCTAssertTrue(counts("2.0.2", at: then + 0.5), "the same second")
        XCTAssertFalse(counts("2.0.2", at: then + 1), "an install before the attempt")
        XCTAssertFalse(counts("2.0.3", at: then - 1), "another version")
    }

    // MARK: The generation counter

    /// A download superseded by a newer release's: its late success can't
    /// grant install rights over the newer one, nor its late failure take
    /// them back. The first stand-in ignores the cancel's SIGTERM and
    /// finishes when told, after the second is ready.
    func test_a_superseded_download_neither_grants_nor_revokes() async throws {
        for late in [Self.downloaded("2.0.1", path: "/cache/old/Graft.app"),
                     Self.notDownloaded("signature", "Late failure.")] {
            let cli = try UpdateCLI(test: self)
            try cli.write("check1", line())
            try cli.write("check2", line(latest: "2.0.2"))
            try cli.write("download1.sh", "trap '' TERM\n" + Self.prints(Self.progress(received: 1, total: 10))
                .replacingOccurrences(of: "exit 0\n", with: "")
                + cli.wait(for: "go") + Self.prints(late))
            try cli.write("download2.sh", Self.prints(Self.downloaded("2.0.2", path: "/cache/new/Graft.app")))
            try cli.write("install", Self.installed())
            let sut = updatingStore(cli, defaults: try throwawayDefaults())

            await sut.checkIfDue()
            await eventually({ sut.phase == .downloading(version: "2.0.1", fraction: 0.1) }, "the first runs")
            let first = sut.generation
            await sut.checkNow()
            await eventually({ sut.phase == .ready(version: "2.0.2") }, "the second is ready")
            XCTAssertEqual(sut.generation, first + 1)

            try cli.go("go")
            // Long enough for the first to finish and be read.
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(sut.phase, .ready(version: "2.0.2"), "late: \(late)")

            var replies: [Bool] = []
            XCTAssertTrue(sut.handOver { replies.append($0) })
            await eventually({ replies == [true] })
            XCTAssertEqual(cli.runs(of: "--install-update").first?.contains("/cache/new/Graft.app"), true)
        }
    }

    // MARK: Through the quit

    func test_a_quit_with_an_update_ready_waits_for_the_helper_then_quits() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        try cli.write("install", Self.installed())
        var replies: [Bool] = []
        let quitGuard = QuitGuard(
            hold: hold,
            present: { _, _ in XCTFail("nothing is held: nothing to ask"); return { $0() } },
            reply: { replies.append($0) },
            schedule: { _, _ in },
            notice: { _ in }
        )
        quitGuard.handover = sut

        XCTAssertEqual(quitGuard.shouldTerminate(), .terminateLater)
        XCTAssertEqual(quitGuard.shouldTerminate(), .terminateCancel, "a second quit can't skip the install")
        await eventually({ replies == [true] })
        XCTAssertEqual(cli.runs(of: "--install-update").count, 1)
        XCTAssertEqual(quitGuard.shouldTerminate(), .terminateNow,
                       "the helper is started: a later quit has nothing more to hand over")
    }

    /// A logout's quit, as loginwindow sends it, with an update
    /// ready: Graft quits at once, and no helper is started for the session's
    /// end to kill partway, so nothing is left hidden beside the app and no
    /// attempt waits for a verdict. The update stays ready.
    func test_a_logout_with_an_update_ready_starts_no_helper_and_leaves_nothing_to_judge() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        let sut = try await readyStore(cli, defaults: defaults)
        try cli.write("install", Self.installed(helperPid: 31337))
        let logout = TerminationHoldTests.quitEvent(OSType(kAEReallyLogOut))
        let quitGuard = QuitGuard(
            hold: hold,
            present: { _, _ in XCTFail("nothing is held: nothing to ask"); return { $0() } },
            reply: { _ in XCTFail("terminateNow needs no reply") },
            schedule: { _, _ in },
            notice: { _ in },
            endsSession: { SessionEndingQuit.ends(logout) }
        )
        quitGuard.handover = sut

        XCTAssertEqual(quitGuard.shouldTerminate(), .terminateNow)

        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(cli.runs(of: "--install-update"), [], "no helper")
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), "no attempt")
        XCTAssertFalse(sut.installPending)
        XCTAssertEqual(sut.phase, .ready(version: "2.0.1"), "still ready")
    }

    // MARK: Work begun during the handover

    /// The CLI takes seconds to start the helper, and a build begun in that
    /// time was cut off by the quit. Now the quit is taken back, the helper
    /// stopped, and the update is ready again; once the work is done, the
    /// next quit installs it.
    func test_work_begun_while_the_helper_starts_takes_the_quit_back() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        let sut = try await readyStore(cli, defaults: defaults)
        try cli.write("install", Self.installed(helperPid: 31337))
        try cli.write("install.sh", cli.wait(for: "go"))
        var replies: [Bool] = []

        XCTAssertTrue(sut.handOver { replies.append($0) })
        await eventually({ cli.runs(of: "--install-update").count == 1 }, "the CLI is starting the helper")
        let ticket = hold.begin(TerminationHold.building, stop: nil)
        try cli.go("go")
        await eventually({ !replies.isEmpty }, "the handover answers")

        XCTAssertEqual(replies, [false], "the quit is taken back: the build isn't cut off")
        XCTAssertEqual(stoppedHelpers, [31337], "and the helper the CLI started is stopped")
        XCTAssertFalse(sut.installPending)
        XCTAssertEqual(sut.phase, .ready(version: "2.0.1"), "ready again")
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.attempt), "no launch needs a verdict")
        XCTAssertNil(defaults.string(forKey: UpdateStore.Key.failedVersion))

        hold.end(ticket)
        try FileManager.default.removeItem(at: cli.dir.appending(path: "install.sh"))
        var later: [Bool] = []
        XCTAssertTrue(sut.handOver { later.append($0) }, "a later quit hands it over again")
        await eventually({ later == [true] })
        XCTAssertEqual(stoppedHelpers, [31337], "that helper is left to install")
    }

    /// The same when the wait for the CLI runs out with work held: the quit
    /// is taken back then, and the helper the CLI names after it is stopped.
    func test_work_held_when_the_wait_runs_out_takes_the_quit_back_and_stops_the_late_helper() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        try cli.write("install", Self.installed(helperPid: 31337))
        try cli.write("install.sh", cli.wait(for: "go"))
        sut.handoverTimeout = .milliseconds(300)
        var replies: [Bool] = []

        XCTAssertTrue(sut.handOver { replies.append($0) })
        let ticket = hold.begin(TerminationHold.building, stop: nil)
        defer { hold.end(ticket) }
        await eventually({ replies == [false] }, "taken back at the timeout")
        XCTAssertEqual(stoppedHelpers, [], "no helper named yet")
        XCTAssertEqual(sut.phase, .ready(version: "2.0.1"))

        try cli.go("go")
        await eventually({ self.stoppedHelpers == [31337] }, "the helper the CLI started late is stopped")
        XCTAssertEqual(replies, [false])
    }

    /// With nothing begun, the helper is left to install, as before.
    func test_with_no_work_begun_the_helper_is_left_to_install() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        try cli.write("install", Self.installed(helperPid: 31337))
        var replies: [Bool] = []
        XCTAssertTrue(sut.handOver { replies.append($0) })
        await eventually({ replies == [true] })
        XCTAssertEqual(stoppedHelpers, [])
        XCTAssertEqual(sut.phase, .installing(version: "2.0.1"))
    }

    // MARK: Settings and the alert

    func test_the_alert_offers_update_only_to_a_copy_that_can() async throws {
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        let can = updatingStore(cli, defaults: try throwawayDefaults())
        can.autoInstall = false
        await can.checkNow()
        XCTAssertEqual(can.answerAlert?.action, .update)
        XCTAssertTrue(can.answerAlert?.message.contains("Update downloads") == true)

        let cannot = store(try fakeCLI(line()), defaults: try throwawayDefaults())
        await cannot.checkNow()
        XCTAssertNil(cannot.answerAlert?.action)
        XCTAssertEqual(cannot.answerAlert?.cancel, "Later")
        XCTAssertNotNil(cannot.answerAlert?.release, "Open Release Page")
        XCTAssertTrue(cannot.answerAlert?.message.contains(
            "Download the new version from its release page (Graft.zip, or Graft-Intel.zip for an Intel Mac)"
        ) == true)

        XCTAssertEqual(UpdatesSection.toggleTitle, "Check for Graft updates automatically")
        XCTAssertEqual(UpdatesSection.installToggleTitle, "Download and install updates automatically")
    }

    /// Downloading the update by hand names the download that opens on this
    /// Mac. An Intel Mac's is Graft-Intel.zip, on any macOS. Graft.zip needs
    /// macOS 14, so an Apple silicon Mac before it gets Graft-Intel.zip, and
    /// why. On an Apple silicon Mac from macOS 14 the words are as they were.
    func test_a_by_hand_update_names_the_download_for_this_macs_macos() async throws {
        let appleSiliconBefore14 = [
            MacSupport(appleSiliconMac: true, build: .flavor(.x86_64), macOSMajorVersion: 13),
        ]
        let intelMac = [
            MacSupport(appleSiliconMac: false, build: .flavor(.x86_64), macOSMajorVersion: 13),
            MacSupport(appleSiliconMac: false, build: .flavor(.x86_64), macOSMajorVersion: 15),
        ]
        let appleSiliconFrom14 = [
            MacSupport.appleSilicon,
            MacSupport(appleSiliconMac: true, build: .flavor(.x86_64), macOSMajorVersion: 14),
        ]
        let intelOnly = "(Graft-Intel.zip, since Graft.zip needs macOS 14 or later)"
        let intel = "(Graft-Intel.zip)"
        let either = "(Graft.zip, or Graft-Intel.zip for an Intel Mac)"
        XCTAssertEqual(UpdateStore.installDidNotTake(.appleSilicon),
                       "Graft couldn't install the update; the current version remains. Download the "
                       + "new version from the release page (Graft.zip, or Graft-Intel.zip for an Intel "
                       + "Mac) and replace Graft.app in Applications. The update log is in "
                       + "~/Library/Logs/Graft/update.log.",
                       "on macOS 14 and later, word for word as before")

        for (supports, words, other) in [
            (appleSiliconBefore14, intelOnly, either), (intelMac, intel, "Graft.zip,"),
            (appleSiliconFrom14, either, intelOnly),
        ] {
            for support in supports {
                let name = "\(support)"
                // An install that didn't take, read at launch.
                let defaults = try throwawayDefaults()
                defaults.set(try JSONEncoder().encode(UpdateStore.Attempt(version: "2.0.1", from: "2.0")),
                             forKey: UpdateStore.Key.attempt)
                let relaunched = UpdateStore(
                    runner: try fakeCLI(line()).runner, defaults: defaults, now: { [clock] in clock.now },
                    appVersion: "2.0", open: { _ in }, updateLog: updateLog, support: support
                )
                guard case let .failed(_, message, _) = relaunched.phase else {
                    XCTFail("the attempt didn't read as failed: \(name)")
                    continue
                }
                XCTAssertEqual(message, UpdateStore.installDidNotTake(support), name)
                XCTAssertTrue(message.contains(words), "\(message) — \(name)")
                XCTAssertFalse(message.contains(other), "\(message) — \(name)")

                // Check for Updates… in a copy that can't update itself.
                let cannot = UpdateStore(
                    runner: try fakeCLI(line()).runner, defaults: try throwawayDefaults(),
                    now: { [clock] in clock.now }, appVersion: "2.0", open: { _ in },
                    updateLog: updateLog, support: support
                )
                await cannot.checkNow()
                let alert = try XCTUnwrap(cannot.answerAlert?.message, name)
                XCTAssertTrue(alert.contains("Download the new version from its release page \(words)"),
                              "\(alert) — \(name)")
                XCTAssertFalse(alert.contains(other), "\(alert) — \(name)")
            }
        }
    }

    // MARK: Check for Updates… while updating

    /// A stand-in download that says how far it got (`first`), then waits
    /// for the test's "go" before it's done.
    private static func waits(_ cli: UpdateCLI, after first: String) -> String {
        prints(first).replacingOccurrences(of: "exit 0\n", with: "") + cli.wait(for: "go") + prints(downloaded())
    }

    /// The bug: the alert said "available" and offered Update while the
    /// download the check had just started ran, and still did once the
    /// banner said Restart to Update. It now says the download has started,
    /// offers only OK and Open Release Page, and stays as it was (true, and
    /// in step with the banner) when the download is done. With the daily
    /// check off too: the banner shows a download whatever that switch says.
    func test_check_for_updates_while_its_download_runs_offers_nothing_to_start() async throws {
        for daily in [true, false] {
            let cli = try UpdateCLI(test: self)
            try cli.write("check", line())
            try cli.write("download.sh", Self.waits(cli, after: Self.progress(received: 10, total: 100)))
            let sut = updatingStore(cli, defaults: try throwawayDefaults())
            sut.dailyCheck = daily

            await sut.checkNow()

            guard case let .downloading(version, _) = sut.phase, version == "2.0.1" else {
                return XCTFail("not downloading: \(sut.phase)")
            }
            let alert = try XCTUnwrap(sut.answerAlert)
            XCTAssertEqual(alert.title, "Graft 2.0.1 is available")
            XCTAssertNil(alert.action, "nothing to start: it's downloading")
            XCTAssertEqual(alert.cancel, "OK")
            XCTAssertEqual(alert.release?.latest, "2.0.1", "Open Release Page")
            XCTAssertTrue(alert.message.hasPrefix("You have Graft 2.0. Graft has started downloading it"), alert.message)
            XCTAssertTrue(alert.message.contains("The banner at the bottom of the window shows its progress."))
            XCTAssertEqual(sut.notice?.version, "2.0.1", "the banner it points to is there")

            try cli.go("go")
            await eventually({ sut.phase == .ready(version: "2.0.1") }, "ready")
            XCTAssertEqual(sut.answerAlert, alert, "fixed while it's open: no button changes under the pointer")
            XCTAssertEqual(sut.notice?.state, .ready(installsOnQuit: true))
            XCTAssertEqual(cli.runs(of: "--download-update").count, 1)
            XCTAssertEqual(terminated, 0, "nobody asked to restart")
        }
    }

    /// Being checked is the same: the download is under way.
    func test_check_for_updates_while_the_download_is_checked_offers_nothing_to_start() async throws {
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.waits(cli, after: Self.progress(received: nil, total: nil, check: "signature")))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())
        await sut.checkIfDue()
        await eventually({ sut.phase == .verifying(version: "2.0.1") }, "checking")

        await sut.checkNow()

        XCTAssertNil(sut.answerAlert?.action)
        XCTAssertEqual(sut.answerAlert?.cancel, "OK")
        XCTAssertTrue(sut.answerAlert?.message.contains("has started downloading it") == true)
        try cli.go("go")
        await eventually({ sut.phase == .ready(version: "2.0.1") }, "ready")
        XCTAssertEqual(cli.runs(of: "--download-update").count, 1)
    }

    /// Check for Updates… chosen while the daily check runs gets that
    /// check's answer (`checkIfDue`), built once the download that check
    /// starts has started: it offers nothing to start, as when Check for
    /// Updates… runs the check itself.
    func test_check_for_updates_during_a_daily_check_that_starts_the_download_offers_nothing_to_start() async throws {
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("check.sh", cli.wait(for: "checked"))
        try cli.write("download.sh", Self.waits(cli, after: Self.progress(received: 10, total: 100)))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())

        let daily = Task { await sut.checkIfDue() }
        await eventually({ sut.isChecking }, "the daily check started")
        await sut.checkNow()
        XCTAssertNil(sut.answerAlert, "answered before the check finished")
        try cli.go("checked")
        await daily.value

        guard case .downloading(version: "2.0.1", _) = sut.phase else {
            return XCTFail("not downloading: \(sut.phase)")
        }
        let alert = try XCTUnwrap(sut.answerAlert)
        XCTAssertNil(alert.action, "nothing to start: it's downloading")
        XCTAssertEqual(alert.cancel, "OK")
        XCTAssertTrue(alert.message.contains("Graft has started downloading it"), alert.message)
        XCTAssertEqual(cli.runs(of: "--check-update").count, 1)
        try cli.go("go")
        await eventually({ sut.phase == .ready(version: "2.0.1") }, "ready")
    }

    /// Ready: the banner's Restart to Update, and the banner's words. The
    /// button restarts into the download it has: no second one.
    func test_check_for_updates_when_it_is_ready_offers_restart_to_update() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())

        await sut.checkNow()

        let alert = try XCTUnwrap(sut.answerAlert)
        XCTAssertEqual(alert.title, "Graft 2.0.1 is ready")
        XCTAssertEqual(alert.action, .restartToUpdate)
        XCTAssertEqual(alert.cancel, "Later")
        XCTAssertNotNil(alert.release)
        XCTAssertEqual(alert.message, "You have Graft 2.0. Graft 2.0.1 is downloaded and checked, and installs "
            + "when you quit Graft. Restart to Update installs it now.")
        sut.perform(.restartToUpdate)
        XCTAssertEqual(terminated, 1, "restarts into it")
        XCTAssertEqual(cli.runs(of: "--download-update").count, 1, "no second download")

        // With the second switch off, a quit doesn't install it, so the
        // alert doesn't say it does, nor does the banner.
        let other = try UpdateCLI(test: self)
        let off = try await readyStore(other, defaults: try throwawayDefaults())
        off.autoInstall = false
        await off.checkNow()
        XCTAssertEqual(off.notice?.state, .ready(installsOnQuit: false))
        XCTAssertEqual(off.answerAlert?.action, .restartToUpdate)
        XCTAssertEqual(off.answerAlert?.message, "You have Graft 2.0. Graft 2.0.1 is downloaded and checked. "
            + "Restart to Update quits Graft, replaces this copy with Graft 2.0.1, and reopens it.")
    }

    /// Failed: what the banner says, and Try Again, which downloads it
    /// again (the banner's Release Page is there too).
    func test_check_for_updates_after_a_failed_download_says_why_and_offers_try_again() async throws {
        let cli = try UpdateCLI(test: self)
        let why = "Couldn't download the new Graft. Check this Mac's internet connection, then try again."
        try cli.write("check", line())
        try cli.write("download1.sh", Self.prints(Self.notDownloaded("offline", why), status: 1))
        try cli.write("download2.sh", Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())
        await sut.checkIfDue()
        await eventually({ sut.phase == .failed(version: "2.0.1", message: why, retryable: true) }, "failed")

        await sut.checkNow()

        XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
            title: "Graft couldn't update to 2.0.1", message: why, action: .tryAgain,
            release: sut.lastAnswer, cancel: "Later"
        ))
        XCTAssertEqual(UpdateNotice.text(try XCTUnwrap(sut.notice)), "Graft couldn't update to 2.0.1")
        XCTAssertEqual(cli.runs(of: "--download-update").count, 1, "not again on its own")
        sut.perform(.tryAgain)
        await eventually({ self.terminated == 1 }, "tried again, and restarts into it")
        XCTAssertEqual(cli.runs(of: "--download-update").count, 2)
    }

    /// The banner offers Try Again too, after a background download that
    /// failed where trying again can help, and it downloads again (2.4.2):
    /// before, the strip had only Release Page, and nothing tried again that
    /// session.
    func test_the_banner_offers_try_again_after_a_retryable_failed_download() async throws {
        let cli = try UpdateCLI(test: self)
        let why = "Couldn't download the new Graft. Check this Mac's internet connection, then try again."
        try cli.write("check", line())
        try cli.write("download1.sh", Self.prints(Self.notDownloaded("offline", why), status: 1))
        try cli.write("download2.sh", Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())
        await sut.checkIfDue()
        await eventually({ sut.phase == .failed(version: "2.0.1", message: why, retryable: true) }, "failed")

        XCTAssertTrue(UpdateNotice.offersTryAgain(try XCTUnwrap(sut.notice).state))
        sut.update()  // the banner's Try Again
        await eventually({ cli.runs(of: "--download-update").count == 2 }, "downloaded again")
    }

    /// On screen: the strip after a retryable failure shows a Try Again
    /// button beside Release Page, and after one that can't be helped it
    /// doesn't (2.4.2 review).
    func test_the_strip_shows_try_again_on_screen_only_when_it_can_help() throws {
        try AccessibilityTree.requireServed()
        func buttons(_ state: UpdateStore.Notice.State) throws -> [String] {
            let shown = hosted(UpdateNotice(
                notice: UpdateStore.Notice(version: "2.0.1", state: state),
                onUpdate: {}, onRestart: {}, onOpenPage: {}
            ), width: 640)
            settle(shown)
            return try AccessibilityTree.nodes(in: shown.window)
                .filter { $0.role == kAXButtonRole }.map(\.name)
        }

        let retryable = try buttons(.failed("GitHub didn't answer in time.", retryable: true))
        XCTAssertTrue(retryable.contains(UpdateNotice.tryAgainTitle), "\(retryable)")
        XCTAssertTrue(retryable.contains(UpdateNotice.buttonTitle), "Release Page stays: \(retryable)")

        let final = try buttons(.failed("No.", retryable: false))
        XCTAssertFalse(final.contains(UpdateNotice.tryAgainTitle), "\(final)")
        XCTAssertTrue(final.contains(UpdateNotice.buttonTitle), "\(final)")
    }

    /// Not where trying again can't help, and not on any other strip.
    func test_the_banner_offers_try_again_only_after_a_retryable_failure() {
        XCTAssertFalse(UpdateNotice.offersTryAgain(.failed("No.", retryable: false)))
        XCTAssertFalse(UpdateNotice.offersTryAgain(.available(canUpdate: true)))
        XCTAssertFalse(UpdateNotice.offersTryAgain(.ready(installsOnQuit: true)))
        XCTAssertTrue(UpdateNotice.offersTryAgain(.failed("GitHub didn't answer in time.", retryable: true)))
    }

    /// Try Again only where trying again can help. Not after a download
    /// refused for what it is (this copy having no team to trust, a
    /// signature that doesn't check out), nor for where this copy is
    /// (translocated, a folder it can't change): the same try meets the
    /// same refusal. After one that went offline, ran out of space or got
    /// no answer at all, Try Again is offered; and after bytes that didn't
    /// match GitHub's SHA-256, since the next transfer can be whole. Not
    /// after a zip that wouldn't unpack: that comes after the bytes matched,
    /// so the same bytes would fail the same way. And after a release with
    /// no zip of this build yet, which can be added at any time. Either way
    /// the alert says why, and links the release page.
    func test_check_for_updates_offers_try_again_only_when_it_can_help() async throws {
        let cases: [(reason: String?, retryable: Bool)] = [
            ("no-team", false), ("signature", false), ("translocated", false),
            ("not-writable", false), ("not-graft", false), ("offline", true), ("http", true),
            ("disk", true), ("busy", true), ("digest", true), ("archive", false), ("not-for-this-mac", true), (nil, true),
        ]
        for (reason, retryable) in cases {
            let name = reason ?? "no answer"
            let cli = try UpdateCLI(test: self)
            try cli.write("check", line())
            try cli.write("download.sh", reason.map { Self.prints(Self.notDownloaded($0, "No."), status: 1) }
                ?? "echo 'Traceback' >&2\nexit 1\n")
            let sut = updatingStore(cli, defaults: try throwawayDefaults())
            await sut.checkIfDue()
            await eventually({ if case .failed = sut.phase { return true }; return false }, name)
            guard case let .failed(_, message, got) = sut.phase else { return XCTFail(name) }
            XCTAssertEqual(got, retryable, name)

            await sut.checkNow()

            XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
                title: "Graft couldn't update to 2.0.1", message: message, action: retryable ? .tryAgain : nil,
                release: sut.lastAnswer, cancel: "Later"
            ), name)
        }
    }

    // MARK: A release this Mac's macOS can't run

    private static let floorLine = "Graft 2.0.1 needs macOS 15.0 or later; this Mac stays on Graft 2.0."

    /// The check says the latest release needs a newer macOS than this
    /// Mac's (`needs_macos`, with `update_available` false). Check for
    /// Updates… said "You're up to date"; it says what the release needs,
    /// with its page and nothing to update with. The banner says it too, as
    /// information, until it's dismissed for that release; a newer release
    /// that needs it too is said again.
    func test_a_release_that_needs_a_newer_macos_is_said_and_not_offered() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line(available: false, needsMacos: "15.0"))
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: defaults)

        await sut.checkNow()

        XCTAssertEqual(sut.lastAnswer?.needsMacos, "15.0", "decoded")
        XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
            title: "Graft 2.0.1 needs a newer macOS", message: Self.floorLine, action: nil,
            release: sut.lastAnswer, cancel: "OK"
        ))
        XCTAssertEqual(sut.notice, UpdateStore.Notice(version: "2.0.1", state: .needsNewerMacOS(Self.floorLine)))
        XCTAssertEqual(UpdateNotice.text(try XCTUnwrap(sut.notice)), Self.floorLine)
        sut.update()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(cli.runs(of: "--download-update"), [], "nothing this Mac can run to download")

        sut.dismissAnswer()
        sut.dismissMacOSFloor()
        XCTAssertNil(sut.notice, "dismissed")
        let relaunched = updatingStore(cli, defaults: defaults)
        XCTAssertNil(relaunched.notice, "dismissed for that release, across a launch")
        await relaunched.checkNow()
        XCTAssertEqual(relaunched.answerAlert?.title, "Graft 2.0.1 needs a newer macOS", "asked, it still says")

        try cli.write("check", line(latest: "2.0.2", available: false, needsMacos: "15.0"))
        await relaunched.checkNow()
        XCTAssertEqual(relaunched.notice?.version, "2.0.2", "a newer release is said again")
        XCTAssertEqual(cli.runs(of: "--download-update"), [])
    }

    /// A download the CLI refused because this Mac's macOS is older than
    /// the release needs (`not-for-this-mac`, with `needs_macos`, or saying
    /// so in its sentence). Not a failure: no warning and no Try Again, and
    /// no later launch downloads it again (each did, with automatic install
    /// on, and put up a warning that couldn't be dismissed). It's said once,
    /// as information. The CLI's next check names the floor it now knows.
    func test_a_download_refused_for_this_macos_is_said_once_and_not_tried_again() async throws {
        let sentence = "Graft 2.0.1 needs macOS 15.0 or later, and this Mac has macOS 14.6, so there's no "
            + "update for this Mac. It stays on Graft 2.0."
        for (name, end) in [
            ("field", Self.notDownloaded("not-for-this-mac", sentence, needsMacos: "15.0")),
            ("sentence", Self.notDownloaded("not-for-this-mac", sentence)),
        ] {
            let defaults = try throwawayDefaults()
            let cli = try UpdateCLI(test: self)
            try cli.write("check", line())
            try cli.write("download.sh", Self.prints(end, status: 1))
            let sut = updatingStore(cli, defaults: defaults)
            await sut.checkIfDue()
            await eventually({ sut.notice?.state == .needsNewerMacOS(Self.floorLine) }, name)
            XCTAssertEqual(sut.phase, .idle, "\(name): not a failure")

            try cli.write("check", line(available: false, needsMacos: "15.0"))
            await sut.checkNow()
            XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
                title: "Graft 2.0.1 needs a newer macOS", message: Self.floorLine, action: nil,
                release: sut.lastAnswer, cancel: "OK"
            ), "\(name): no Try Again")

            let relaunched = updatingStore(cli, defaults: defaults)
            await relaunched.checkIfDue()
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(cli.runs(of: "--download-update").count, 1, "\(name): a launch downloaded it again")
            XCTAssertEqual(relaunched.notice?.state, .needsNewerMacOS(Self.floorLine), name)
            relaunched.dismissMacOSFloor()
            XCTAssertNil(relaunched.notice, name)
            XCTAssertNil(updatingStore(cli, defaults: defaults).notice, "\(name): dismissed stays dismissed")
        }
    }

    /// The refusal is kept for the macOS it was made on: once this Mac is
    /// on a newer one, the release is offered and downloaded again.
    func test_a_macos_refusal_lapses_on_a_newer_macos() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download1.sh", Self.prints(
            Self.notDownloaded("not-for-this-mac", "Graft 2.0.1 needs macOS 15.0 or later.", needsMacos: "15.0"),
            status: 1))
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: defaults,
                                support: MacSupport(appleSiliconMac: true, build: .flavor(.arm64), macOSMajorVersion: 14))
        await sut.checkIfDue()
        await eventually({ sut.notice?.state == .needsNewerMacOS(Self.floorLine) })

        let upgraded = updatingStore(cli, defaults: defaults,
                                     support: MacSupport(appleSiliconMac: true, build: .flavor(.arm64), macOSMajorVersion: 15))
        XCTAssertNil(upgraded.floorRefusal)
        XCTAssertNil(upgraded.macOSFloor)
        await upgraded.checkIfDue()
        await eventually({ upgraded.phase == .ready(version: "2.0.1") }, "downloaded on the newer macOS")
        XCTAssertEqual(cli.runs(of: "--download-update").count, 2)
    }

    /// A floor can be a minor version: 2.0.1 needs macOS 15.4, refused on
    /// 15.2. After 15.3 it's still refused; after 15.5 it's offered and
    /// downloaded, without waiting for macOS 16 or a newer release.
    func test_a_macos_refusal_lapses_on_a_minor_upgrade_that_meets_it() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download1.sh", Self.prints(
            Self.notDownloaded("not-for-this-mac", "Graft 2.0.1 needs macOS 15.4 or later.", needsMacos: "15.4"),
            status: 1))
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let line154 = "Graft 2.0.1 needs macOS 15.4 or later; this Mac stays on Graft 2.0."
        let refused = updatingStore(cli, defaults: defaults, macOSVersion: [15, 2])
        await refused.checkIfDue()
        await eventually({ refused.notice?.state == .needsNewerMacOS(line154) }, "refused on 15.2")

        let stillOlder = updatingStore(cli, defaults: defaults, macOSVersion: [15, 3, 1])
        await stillOlder.checkIfDue()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(stillOlder.notice?.state, .needsNewerMacOS(line154), "15.3.1 is still older than 15.4")
        XCTAssertEqual(cli.runs(of: "--download-update").count, 1)

        let upgraded = updatingStore(cli, defaults: defaults, macOSVersion: [15, 5])
        XCTAssertNil(upgraded.floorRefusal, "15.5 meets 15.4")
        XCTAssertNil(upgraded.macOSFloor)
        await upgraded.checkIfDue()
        await eventually({ upgraded.phase == .ready(version: "2.0.1") }, "downloaded on 15.5")
        XCTAssertEqual(cli.runs(of: "--download-update").count, 2)
    }

    /// A check that offers the refused release and names no floor drops the
    /// refusal, so it's offered and, on the next launch, downloaded again:
    /// the CLI, which reads the release, knows better than a refusal kept
    /// from before.
    func test_a_check_offering_the_refused_release_drops_the_refusal() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download1.sh", Self.prints(
            Self.notDownloaded("not-for-this-mac", "Graft 2.0.1 needs macOS 15.4 or later.", needsMacos: "15.4"),
            status: 1))
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let sut = updatingStore(cli, defaults: defaults, macOSVersion: [15, 2])
        await sut.checkIfDue()
        await eventually({ sut.floorRefusal != nil }, "premise: refused")

        await sut.checkNow()

        XCTAssertNil(sut.floorRefusal)
        XCTAssertNil(defaults.data(forKey: UpdateStore.Key.floorRefusal), "and not kept for the next launch")
        XCTAssertEqual(sut.answerAlert?.action, .update, "offered again")
        let relaunched = updatingStore(cli, defaults: defaults, macOSVersion: [15, 2])
        await relaunched.checkIfDue()
        await eventually({ relaunched.phase == .ready(version: "2.0.1") }, "downloaded on the next launch")
        XCTAssertEqual(cli.runs(of: "--download-update").count, 2)
    }

    /// A check's "needs macOS 15.4" kept from 15.2 doesn't outlast an upgrade
    /// to 15.5: the launch drops it and checks again at once, rather than
    /// the banner saying it needs a newer macOS until the day is up.
    func test_a_saved_needs_macos_answer_lapses_once_this_mac_meets_it() async throws {
        let defaults = try throwawayDefaults()
        let cli = try UpdateCLI(test: self)
        try cli.write("check1", line(available: false, needsMacos: "15.4"))
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.downloaded()))
        let before = updatingStore(cli, defaults: defaults, macOSVersion: [15, 2])
        await before.checkIfDue()
        XCTAssertEqual(before.notice?.state,
                       .needsNewerMacOS("Graft 2.0.1 needs macOS 15.4 or later; this Mac stays on Graft 2.0."))
        XCTAssertEqual(updatingStore(cli, defaults: defaults, macOSVersion: [15, 2]).macOSFloor?.version, "2.0.1",
                       "kept across a launch on the same macOS")

        let upgraded = updatingStore(cli, defaults: defaults, macOSVersion: [15, 5])
        XCTAssertNil(upgraded.lastAnswer, "the saved answer is dropped")
        XCTAssertNil(upgraded.notice)
        await upgraded.checkIfDue()
        XCTAssertEqual(cli.runs(of: "--check-update").count, 2, "checked again at once, not in a day")
        await eventually({ upgraded.phase == .ready(version: "2.0.1") }, "and the release downloaded")
    }

    func test_a_macos_meets_a_floor_number_by_number() {
        XCTAssertTrue(UpdateStore.macOS([15, 5], meets: "15.4"))
        XCTAssertTrue(UpdateStore.macOS([15, 4], meets: "15.4"))
        XCTAssertTrue(UpdateStore.macOS([15, 4, 0], meets: "15.4"))
        XCTAssertTrue(UpdateStore.macOS([16], meets: "15.4"))
        XCTAssertFalse(UpdateStore.macOS([15, 3, 9], meets: "15.4"))
        XCTAssertFalse(UpdateStore.macOS([15], meets: "15.0.1"))
        XCTAssertFalse(UpdateStore.macOS([14, 9], meets: "15"))
    }

    /// `not-for-this-mac` for a release with no zip of this build yet keeps
    /// its old meaning: a failure Try Again can help, as the zip can be added
    /// at any time.
    func test_a_release_with_no_zip_for_this_mac_is_still_a_retryable_failure() async throws {
        let missing = "The latest release has no Graft.zip, the download for Macs with Apple silicon, so "
            + "there's no update for this Mac yet."
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.prints(Self.notDownloaded("not-for-this-mac", missing), status: 1))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())
        await sut.checkIfDue()
        await eventually({ if case .failed = sut.phase { return true }; return false })
        XCTAssertEqual(sut.phase, .failed(version: "2.0.1", message: missing, retryable: true))
        XCTAssertNil(sut.floorRefusal)
        await sut.checkNow()
        XCTAssertEqual(sut.answerAlert?.action, .tryAgain)
    }

    /// What tells the two meanings of `not-for-this-mac` apart: the field
    /// first, then the sentence, and only plain versions.
    func test_a_macos_floor_is_read_from_the_field_then_the_sentence() throws {
        func end(_ reason: String, _ message: String, needsMacos: String? = nil) throws -> UpdateDownloadRecord {
            let json = Self.notDownloaded(reason, message, needsMacos: needsMacos)
            guard case let .updateDownloadEnd(record)? = json.buildEvents().first else {
                XCTFail("fixture did not decode: \(json)")
                throw FixtureError()
            }
            return record
        }
        XCTAssertEqual(UpdateStore.macOSFloor(of: try end("not-for-this-mac", "No.", needsMacos: "15.0")), "15.0")
        XCTAssertEqual(UpdateStore.macOSFloor(of: try end("not-for-this-mac", "It needs macOS 15.2 or later.")), "15.2")
        XCTAssertNil(UpdateStore.macOSFloor(of: try end("not-for-this-mac", "No zip for this Mac yet.")))
        XCTAssertNil(UpdateStore.macOSFloor(of: try end("signature", "It needs macOS 15.0 or later.")))
        XCTAssertNil(UpdateStore.macOSFloor(of: try end("not-for-this-mac", "No.", needsMacos: "15/../x")))
    }

    /// An install that didn't take (the next launch is still the old
    /// version) says to download it by hand: no Try Again. An install the
    /// helper couldn't start is the same as a download: Try Again unless
    /// its reason says no try can help.
    func test_check_for_updates_after_a_failed_install_offers_try_again_only_when_it_can_help() async throws {
        let defaults = try throwawayDefaults()
        try attempt(at: nil, in: defaults)
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        let relaunched = updatingStore(cli, defaults: defaults)

        await relaunched.checkNow()

        XCTAssertEqual(relaunched.answerAlert, UpdateStore.CheckAlert(
            title: "Graft couldn't update to 2.0.1", message: UpdateStore.installDidNotTake(.appleSilicon), action: nil,
            release: relaunched.lastAnswer, cancel: "Later"
        ))

        for (reason, retryable) in [("not-writable", false), ("no-team", false), ("helper", true)] {
            let cli = try UpdateCLI(test: self)
            let sut = try await readyStore(cli, defaults: try throwawayDefaults())
            try cli.write("install", Self.installed(ok: false, message: "No.", reason: reason))
            try cli.write("install-status", "1")
            var replies: [Bool] = []
            XCTAssertTrue(sut.handOver { replies.append($0) }, reason)
            await eventually({ replies == [true] }, reason)
            XCTAssertEqual(sut.phase, .failed(version: "2.0.1", message: "No.", retryable: retryable), reason)

            await sut.checkNow()

            XCTAssertEqual(sut.answerAlert?.action, retryable ? .tryAgain : nil, reason)
        }
    }

    /// Restart to Update in the alert is the banner's Restart to Update
    /// (`restartToUpdate`): it asks for this quit, and Keep Working takes
    /// that back. With the second switch off, a later quit then installs
    /// nothing, after either; with it on, a later quit installs it without
    /// reopening, after either. (The alert's was `update()`, which asked
    /// for every later quit to install it, so after a canceled quit each
    /// one did, whatever the switch said.)
    func test_restart_to_update_in_the_alert_is_the_banner_s() async throws {
        struct Outcome: Equatable {
            let quits: Int
            let afterKeepWorking: UpdateStore.Notice.State?
            let laterQuitInstalls: [String]
        }
        func press(fromAlert: Bool, autoInstall: Bool) async throws -> Outcome {
            let cli = try UpdateCLI(test: self)
            let sut = try await readyStore(cli, defaults: try throwawayDefaults())
            sut.autoInstall = autoInstall
            try cli.write("install", Self.installed())
            let before = terminated
            if fromAlert {
                await sut.checkNow()
                let alert = try XCTUnwrap(sut.answerAlert)
                XCTAssertEqual(alert.action, .restartToUpdate)
                sut.perform(try XCTUnwrap(alert.action))
                sut.dismissAnswer()
            } else {
                sut.restartToUpdate()
            }
            let quits = terminated - before
            sut.quitCanceled()
            let state = sut.notice?.state
            var replies: [Bool] = []
            if sut.handOver({ replies.append($0) }) {
                await eventually({ replies == [true] }, "the later quit")
            }
            return Outcome(quits: quits, afterKeepWorking: state, laterQuitInstalls: cli.runs(of: "--install-update"))
        }

        for autoInstall in [false, true] {
            let banner = try await press(fromAlert: false, autoInstall: autoInstall)
            let alert = try await press(fromAlert: true, autoInstall: autoInstall)
            XCTAssertEqual(alert, banner, "switch \(autoInstall)")
            XCTAssertEqual(banner, Outcome(
                quits: 1, afterKeepWorking: .ready(installsOnQuit: autoInstall),
                laterQuitInstalls: autoInstall
                    ? ["--json --install-update /cache/a/Graft.app --app-path \(Self.appPath) --wait-pid 4242"]
                    : []
            ), "switch \(autoInstall)")
        }
    }

    /// The alert's buttons are named as the banner's are.
    func test_the_alert_s_buttons_are_named_as_the_banner_s() {
        XCTAssertEqual(UpdateStore.CheckAlert.Action.update.title, UpdateNotice.updateTitle)
        XCTAssertEqual(UpdateStore.CheckAlert.Action.restartToUpdate.title, UpdateNotice.restartTitle)
        XCTAssertEqual(UpdateStore.CheckAlert.Action.tryAgain.title, "Try again")
    }

    /// With the second switch on, a version that failed in an earlier
    /// launch isn't downloaded on its own: nothing is under way, and the
    /// alert offers Update, as the banner does.
    func test_check_for_updates_for_a_version_that_failed_before_offers_update() async throws {
        let cli = try UpdateCLI(test: self)
        let defaults = try throwawayDefaults()
        defaults.set("2.0.1", forKey: UpdateStore.Key.failedVersion)
        try cli.write("check", line())
        let sut = updatingStore(cli, defaults: defaults)

        await sut.checkNow()

        XCTAssertEqual(sut.phase, .idle)
        XCTAssertEqual(sut.notice?.state, .available(canUpdate: true))
        XCTAssertEqual(sut.answerAlert?.action, .update)
        XCTAssertTrue(sut.answerAlert?.message.contains("Update downloads") == true)
        XCTAssertEqual(cli.runs(of: "--download-update"), [])
    }

    /// An alert that offered Update before any download ran (the second
    /// switch off), pressed after the switch went on and its download
    /// started: Update joins that download, and restarts into it. No
    /// second one.
    func test_update_from_an_alert_shown_before_the_download_started_joins_it() async throws {
        let cli = try UpdateCLI(test: self)
        try cli.write("check", line())
        try cli.write("download.sh", Self.waits(cli, after: Self.progress(received: 10, total: 100)))
        let sut = updatingStore(cli, defaults: try throwawayDefaults())
        sut.autoInstall = false
        await sut.checkNow()
        XCTAssertEqual(sut.answerAlert?.action, .update)

        sut.autoInstall = true
        await eventually({ cli.runs(of: "--download-update").count == 1 }, "the switch started it")
        sut.perform(.update)
        try cli.go("go")

        await eventually({ self.terminated == 1 }, "restarts into it: Update was asked for")
        XCTAssertEqual(cli.runs(of: "--download-update").count, 1)
    }

    /// Installing, as Graft quits: nothing to offer.
    func test_check_for_updates_while_it_installs_offers_nothing() async throws {
        let cli = try UpdateCLI(test: self)
        let sut = try await readyStore(cli, defaults: try throwawayDefaults())
        try cli.write("install", Self.installed())
        XCTAssertTrue(sut.handOver { _ in })

        await sut.checkNow()

        XCTAssertEqual(sut.answerAlert, UpdateStore.CheckAlert(
            title: "Installing Graft 2.0.1…", message: "Graft installs it as it quits.",
            action: nil, release: nil, cancel: "OK"
        ))
    }
}

// MARK: - Check for Updates… shows progress, and the banner is said (2.4)

extension UpdateStoreTests {
    /// Up to a minute went by with nothing on screen. Now the banner says
    /// Graft is checking from the moment it's chosen, VoiceOver hears it, and
    /// both stop when the answer is in.
    func test_check_for_updates_says_it_is_checking_until_the_answer() async throws {
        let cli = try fakeCLI(line(), delay: 0.5)
        let updates = store(cli, defaults: try throwawayDefaults())
        var said: [String] = []
        updates.announce = { said.append($0) }

        let check = Task { await updates.checkNow() }
        await eventually({ updates.isChecking }, "premise: the check started")
        XCTAssertTrue(updates.checkingByHand)
        XCTAssertTrue(UpdateCheckingNotice.shows(checking: updates.checkingByHand, over: updates.notice))
        XCTAssertEqual(said.first, UpdateStore.checkingLine)
        XCTAssertEqual(UpdateStore.checkingLine, "Checking for Graft updates…")

        await check.value
        XCTAssertFalse(updates.checkingByHand, "the answer is in")
        XCTAssertNotNil(updates.answerAlert)
        await eventually({ said.contains("Graft 2.0.1 is available") }, "the banner's news: \(said)")
    }

    /// The daily check is quiet: no "checking" on the banner, nothing said
    /// until the banner has news.
    func test_the_daily_check_says_it_is_checking_to_nobody() async throws {
        let cli = try fakeCLI(line(available: false, url: nil))
        let updates = store(cli, defaults: try throwawayDefaults())
        var said: [String] = []
        updates.announce = { said.append($0) }

        await updates.checkIfDue()
        XCTAssertFalse(updates.checkingByHand)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(said, [])
    }

    /// The banner's news, once per step: not each percent of a download,
    /// and nothing when it goes away.
    func test_the_banners_news_is_said_once_per_step() {
        typealias N = UpdateStore.Notice
        let offer = N(version: "2.5", state: .available(canUpdate: true))
        let tenth = N(version: "2.5", state: .downloading(0.1))
        let half = N(version: "2.5", state: .downloading(0.5))
        let ready = N(version: "2.5", state: .ready(installsOnQuit: true))
        let failed = N(version: "2.5", state: .failed("GitHub didn't answer in time.", retryable: true))
        XCTAssertEqual(UpdateStore.announcement(from: nil, to: offer), "Graft 2.5 is available")
        XCTAssertEqual(UpdateStore.announcement(from: offer, to: tenth), "Downloading Graft 2.5…")
        XCTAssertNil(UpdateStore.announcement(from: tenth, to: half), "a percent isn't news")
        XCTAssertEqual(UpdateStore.announcement(from: half, to: ready), "Graft 2.5 is ready. It installs when you quit Graft.")
        XCTAssertEqual(UpdateStore.announcement(from: ready, to: failed),
                       "Graft couldn't update to 2.5. GitHub didn't answer in time.")
        XCTAssertNil(UpdateStore.announcement(from: ready, to: nil))
        XCTAssertNil(UpdateStore.announcement(from: offer, to: offer))
    }

    /// The checking line stands in for an offer, but not for a download or
    /// an install under way, which say more.
    func test_checking_shows_over_an_offer_and_not_over_a_download() {
        typealias N = UpdateStore.Notice
        XCTAssertFalse(UpdateCheckingNotice.shows(checking: false, over: nil))
        XCTAssertTrue(UpdateCheckingNotice.shows(checking: true, over: nil))
        XCTAssertTrue(UpdateCheckingNotice.shows(checking: true, over: N(version: "2.5", state: .available(canUpdate: true))))
        XCTAssertFalse(UpdateCheckingNotice.shows(checking: true, over: N(version: "2.5", state: .downloading(nil))))
        XCTAssertFalse(UpdateCheckingNotice.shows(checking: true, over: N(version: "2.5", state: .installing)))
    }
}
