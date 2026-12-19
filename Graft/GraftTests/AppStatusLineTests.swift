import XCTest
@testable import Graft

/// The one wording for an app's delivery status.
final class AppStatusLineTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var twoMinutesAgo: Date { now.addingTimeInterval(-120) }
    private var rel: String { DateHelpers.relativeToNow(twoMinutesAgo, now: now) }

    func test_current_with_a_time() {
        XCTAssertEqual(
            AppStatusLine.text(.idle(.current, deliveredAt: twoMinutesAgo), now: now),
            "Up to date · delivered \(rel)")
    }

    func test_stale_with_a_time() {
        XCTAssertEqual(
            AppStatusLine.text(.idle(.stale, deliveredAt: twoMinutesAgo), now: now),
            "Out of date · delivered \(rel)")
    }

    func test_never_unknown_and_missing_kind() {
        XCTAssertEqual(AppStatusLine.text(.idle(.never, deliveredAt: nil), now: now), "Not delivered")
        XCTAssertEqual(AppStatusLine.text(.idle(.unknown, deliveredAt: nil), now: now), "Status unknown")
        // No delivery state at all is no answer, as on the device page:
        // Status unknown, never "Not delivered".
        XCTAssertEqual(AppStatusLine.text(.idle(nil, deliveredAt: nil), now: now), "Status unknown")
    }

    func test_current_without_a_time() {
        XCTAssertEqual(AppStatusLine.text(.idle(.current, deliveredAt: nil), now: now), "Up to date")
    }

    func test_building_names_the_stage() {
        XCTAssertEqual(AppStatusLine.text(.building(stage: "Signing"), now: now), "Signing…")
    }

    func test_built_for_livecontainer() {
        XCTAssertEqual(
            AppStatusLine.text(.builtLiveContainer(app: "Photos", device: "iPhone 15 Pro"), now: now),
            "Delivered to LiveContainer on iPhone 15 Pro. Import Photos in LiveContainer to finish.")
    }

    func test_built_for_sideload() {
        XCTAssertEqual(
            AppStatusLine.text(.builtSideload(device: "iPhone 15 Pro"), now: now),
            "Delivered to iPhone 15 Pro")
    }

    func test_failed() {
        XCTAssertEqual(
            AppStatusLine.text(.failed(at: twoMinutesAgo), now: now), "Build failed \(rel)")
        XCTAssertEqual(AppStatusLine.text(.failed(at: nil), now: now), "Build failed")
    }

    // MARK: An up to date delivery an update has overtaken

    /// It says when it was delivered, never Up to date, as the device
    /// page's rows say it (`delivered`); with no date, Delivered.
    func test_an_overtaken_delivery_says_when_it_was_delivered() {
        let said = AppStatusLine.text(.overtaken(deliveredAt: twoMinutesAgo), now: now)
        XCTAssertEqual(said, "Delivered \(rel)")
        XCTAssertEqual(AppStatusLine.delivered(at: twoMinutesAgo, now: now), said, "the device page's words")
        XCTAssertEqual(AppStatusLine.text(.overtaken(deliveredAt: nil), now: now), "Delivered")
    }

    /// An up to date delivery something has overtaken is its own moment,
    /// dated by its `pushed_at`, with a dim dot where Up to date has a
    /// green one; an out-of-date one stays Out of date; with nothing
    /// overtaking it, it's as it was.
    @MainActor
    func test_an_overtaken_delivery_is_its_own_moment_with_a_dim_dot() {
        func record(_ kind: DeliveryKind) -> DeliveryStateRecord {
            DeliveryStateRecord(app: "example", kind: kind, summary: "Up to date with the last delivery.",
                                reasons: [], pushedAt: "2026-05-13T16:20:00+00:00")
        }
        func moment(_ kind: DeliveryKind, overtaken: Bool) -> AppStatusLine.Moment {
            AppStatusRow.moment(stage: nil, delivered: nil, failed: false, lastBuild: nil, delivery: record(kind),
                                overtaken: overtaken)
        }
        let at = record(.current).pushedDate
        XCTAssertNotNil(at, "premise: the record is dated")
        XCTAssertEqual(moment(.current, overtaken: true), .overtaken(deliveredAt: at))
        XCTAssertEqual(moment(.current, overtaken: false), .idle(.current, deliveredAt: at))
        XCTAssertEqual(moment(.stale, overtaken: true), .idle(.stale, deliveredAt: at), "Out of date says so itself")
        XCTAssertEqual(AppStatusRow.dotColor(.idle(.current, deliveredAt: at)), Palette.success,
                       "premise: Up to date's dot is green")
        XCTAssertEqual(AppStatusRow.dotColor(.overtaken(deliveredAt: at)), Palette.textDim, "an overtaken one's is dim")
    }

    // MARK: Why Build & Install waits

    /// Each wait in the line's words: the button's tooltip, shorter, in the
    /// shape "what's in the way: what to do".
    func test_each_wait_in_the_lines_words() {
        XCTAssertEqual(AppStatusLine.text(.noIPA(use: AppStoreSourceRow.getLatestButton)),
                       "Needs an IPA: drop one below or use Get latest from App Store.")
        XCTAssertEqual(AppStatusLine.text(.noIPA(use: AppStoreSourceRow.getFreeButton)),
                       "Needs an IPA: drop one below or use Get (free).")
        XCTAssertEqual(AppStatusLine.text(.noIPA(use: nil)), "Needs an IPA: drop one below.",
                       "no button to name")
        XCTAssertEqual(AppStatusLine.text(.building(app: "Bravo")), "Bravo is building: wait for it to finish.")
        XCTAssertEqual(AppStatusLine.text(.updating), "An update is running: wait for it to finish.")
        XCTAssertEqual(AppStatusLine.text(.resigning(app: "Bravo")), "Re-signing Bravo: wait for it to finish.")
        XCTAssertEqual(AppStatusLine.text(.openWithJIT(app: "Example+")),
                       "Open with JIT is running: stop it first; an install would close Example+.")
        XCTAssertEqual(AppStatusLine.text(.addingIPA), "An IPA is being added: wait for it to finish.")
    }

    /// The wait the line says: in the button's tooltip's order (Open with
    /// JIT, another app's build, an update), then an IPA being added before
    /// a missing one. None while the app itself builds or updates, which the
    /// line already says, and none with nothing in the way.
    func test_the_wait_follows_the_tooltips_order() {
        func wait(building: String? = nil, updating: [String]? = nil, resigning: String? = nil, jit: Bool = false,
                  adding: Bool = false, missing: Bool = false,
                  use: String? = AppStoreSourceRow.getLatestButton) -> AppStatusLine.Wait? {
            AppStatusLine.wait(
                app: "example", appName: "Example+",
                building: building.map { (app: $0, name: $0.capitalized) }, updating: updating,
                resigning: resigning, openWithJIT: jit, addingIPA: adding, missingIPA: missing, use: use
            )
        }
        XCTAssertNil(wait(), "nothing in the way")
        XCTAssertEqual(wait(missing: true), .noIPA(use: AppStoreSourceRow.getLatestButton))
        XCTAssertEqual(wait(missing: true, use: "Get (free)"), .noIPA(use: "Get (free)"))
        XCTAssertEqual(wait(missing: true, use: nil), .noIPA(use: nil))
        XCTAssertEqual(wait(adding: true, missing: true), .addingIPA, "the IPA on its way answers the missing one")
        XCTAssertEqual(wait(updating: ["bravo"], adding: true, missing: true), .updating)
        XCTAssertEqual(wait(building: "bravo", adding: true, missing: true), .building(app: "Bravo"),
                       "named as the sidebar names it")
        XCTAssertEqual(wait(building: "bravo", jit: true, missing: true), .openWithJIT(app: "Example+"))
        XCTAssertEqual(wait(resigning: "Bravo", adding: true, missing: true), .resigning(app: "Bravo"),
                       "a re-sign holds the slot as an update does")
        XCTAssertEqual(wait(resigning: "Example+", missing: true), .resigning(app: "Example+"),
                       "this app's own re-sign too: its build waits for it")
        XCTAssertEqual(wait(building: "bravo", updating: ["bravo"], resigning: "Bravo"), .building(app: "Bravo"))
        XCTAssertEqual(wait(updating: ["bravo"], resigning: "Bravo"), .updating)
        XCTAssertNil(wait(building: "example", jit: true, missing: true), "its own build: the line says so")
        XCTAssertNil(wait(updating: ["bravo", "example"], adding: true, missing: true),
                     "its own update: the line says so")
    }

    /// While the line says the app needs an IPA, its dot is the attention
    /// color, whatever the status; every other wait keeps the status's dot.
    @MainActor
    func test_the_no_ipa_line_has_the_attention_dot() {
        let current = AppStatusLine.Moment.idle(.current, deliveredAt: twoMinutesAgo)
        XCTAssertEqual(AppStatusRow.dotColor(current, wait: .noIPA(use: AppStoreSourceRow.getLatestButton)),
                       Palette.warn)
        XCTAssertEqual(AppStatusRow.dotColor(.idle(nil, deliveredAt: nil), wait: .noIPA(use: nil)), Palette.warn)
        XCTAssertEqual(AppStatusRow.dotColor(current, wait: nil), Palette.success)
    }

    /// While the line says a wait, a green dot would read as "go": every wait
    /// but a missing IPA has the dim dot, whatever the status; with no wait
    /// the status's colors stand.
    @MainActor
    func test_every_wait_but_a_missing_ipa_has_the_dim_dot() {
        let waits: [AppStatusLine.Wait] = [
            .openWithJIT(app: "Example+"), .building(app: "Bravo"), .updating, .resigning(app: "Bravo"),
            .reinstalling(app: "Bravo"), .addingIPA,
        ]
        let moments: [AppStatusLine.Moment] = [
            .idle(.current, deliveredAt: twoMinutesAgo), .idle(.stale, deliveredAt: twoMinutesAgo),
            .idle(.never, deliveredAt: nil), .overtaken(deliveredAt: twoMinutesAgo),
        ]
        for wait in waits {
            for moment in moments {
                XCTAssertEqual(AppStatusRow.dotColor(moment, wait: wait), Palette.textDim, "\(wait) over \(moment)")
            }
        }
        for use in [nil, "Get (free)"] {
            XCTAssertEqual(AppStatusRow.dotColor(.idle(.current, deliveredAt: twoMinutesAgo), wait: .noIPA(use: use)),
                           Palette.warn)
        }
        XCTAssertEqual(AppStatusRow.dotColor(.idle(.stale, deliveredAt: twoMinutesAgo)), Palette.warn)
        XCTAssertEqual(AppStatusRow.dotColor(.idle(.never, deliveredAt: nil)), Palette.textDim)
        XCTAssertEqual(AppStatusRow.dotColor(.failed(at: nil)), Palette.danger)
    }

    /// A Reinstall… holds the slot like a re-sign: the line says so, after an
    /// update and a re-sign (`ConfigStore.busy`'s order), and says nothing
    /// while this app's own build or update is the one running.
    func test_the_line_says_a_reinstall_wait() {
        XCTAssertEqual(AppStatusLine.text(.reinstalling(app: "Bravo")), "Reinstalling Bravo: wait for it to finish.")
        func wait(building: String? = nil, updating: [String]? = nil, resigning: String? = nil,
                  reinstalling: String? = nil, missing: Bool = false) -> AppStatusLine.Wait? {
            AppStatusLine.wait(
                app: "example", appName: "Example+",
                building: building.map { (app: $0, name: $0.capitalized) }, updating: updating,
                resigning: resigning, reinstalling: reinstalling,
                openWithJIT: false, addingIPA: false, missingIPA: missing, use: nil
            )
        }
        XCTAssertEqual(wait(reinstalling: "Bravo", missing: true), .reinstalling(app: "Bravo"))
        XCTAssertEqual(wait(resigning: "Bravo", reinstalling: "Bravo"), .resigning(app: "Bravo"))
        XCTAssertEqual(wait(updating: ["bravo"], reinstalling: "Bravo"), .updating)
        XCTAssertEqual(wait(building: "bravo", reinstalling: "Bravo"), .building(app: "Bravo"))
        XCTAssertNil(wait(building: "example", reinstalling: "Bravo"), "its own build: the line says so")
        XCTAssertNil(wait(updating: ["example"], reinstalling: "Bravo"), "its own update: the line says so")
        XCTAssertNil(wait(), "nothing in the way")
    }

    /// While a wait stands in for the status, the status is the line's
    /// tooltip, with the file a LiveContainer build left under it; with no
    /// wait, the tooltip is that file alone, or none.
    @MainActor
    func test_the_status_a_wait_replaces_is_the_lines_tooltip() {
        let status = "Up to date · delivered \(rel)"
        let file = AppStatusRow.fileHelp("com.example.app.ipa")
        XCTAssertEqual(AppStatusRow.tooltip(status: status, wait: .updating, help: nil), status)
        XCTAssertEqual(AppStatusRow.tooltip(status: status, wait: .updating, help: file), status + "\n" + file)
        XCTAssertEqual(AppStatusRow.tooltip(status: status, wait: nil, help: file), file)
        XCTAssertNil(AppStatusRow.tooltip(status: status, wait: nil, help: nil))
    }
}
