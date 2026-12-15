import XCTest
@testable import Graft

/// The device page's Developer Mode cell (D§6.2), in the stat strip: On or
/// Off on any phone with a reading, orange with one line under the cells when
/// an app the page lists is signed with a development profile
/// (`needs_developer_mode`, the CLI's `developer_mode.needed`).
final class DeviceDeveloperModeRowTests: XCTestCase {
    private typealias Strip = DeviceStatStrip

    /// `AppRecord` exists only as decoded CLI output, so it is built that way.
    /// `needs` is the event's `needs_developer_mode`: true, false, nil (null),
    /// or absent, from a CLI before 2.3.
    private func app(
        _ name: String, delivery: DeliveryMode = .sideload, needs: Bool?, absent: Bool = false
    ) throws -> AppRecord {
        let value = needs.map { $0 ? "true" : "false" } ?? "null"
        let field = absent ? "" : #","needs_developer_mode":\#(value)"#
        let line = #"{"type":"app","name":"\#(name)","bundle_id":"com.example.\#(name)","preferred_version":"latest","tweaks":[],"display_name":null,"delivery":"\#(delivery.rawValue)","auto_profile":false,"keep_bundle_id":true,"strip_extensions":false,"strip_supported_devices":true,"compression_level":6\#(field)}"#
        guard case let .app(record) = try BuildEvent.decode(line: line) else {
            throw XCTSkip("fixture is not an app event")
        }
        return record
    }

    func test_the_cell_says_on_off_or_nothing() {
        XCTAssertEqual(Strip.developerModeValue(true), "On")
        XCTAssertEqual(Strip.developerModeValue(false), "Off")
        XCTAssertEqual(Strip.developerModeValue(nil), "—", "before iOS 16, or no reading")
    }

    /// D§6.2's line, word for word, with the device's kind.
    func test_off_says_where_the_switch_is_and_what_to_do_when_it_isnt_listed() {
        XCTAssertEqual(
            Strip.developerModeOffLine(kind: "iPhone"),
            "Turn on Developer Mode in Settings › Privacy & Security › Developer Mode, then restart this iPhone. "
                + "If it isn't listed, use Build & Install on any app's page once to show it."
        )
        XCTAssertTrue(Strip.developerModeOffLine(kind: "iPad").contains("restart this iPad."))
    }

    /// The not-listed sentence is the CLI's (`preflight.DEVELOPER_MODE_NOT_LISTED`,
    /// which `tests/test_free_account_check.py` holds to this file's source).
    func test_the_not_listed_sentence_is_the_clis() {
        XCTAssertEqual(Strip.notListed,
                       "If it isn't listed, use Build & Install on any app's page once to show it.")
        XCTAssertTrue(Strip.developerModeOffLine(kind: "iPhone").hasSuffix(Strip.notListed))
    }

    /// The app page's card says the CLI's own hint (`developer_mode.TURN_ON`),
    /// word for word: the device page's line is D§6.2's.
    func test_the_app_pages_card_says_the_clis_hint() {
        XCTAssertEqual(
            BuildNextStep.turnOnDeveloperMode,
            "Turn on Developer Mode on your iPhone or iPad in Settings › Privacy & Security › "
                + "Developer Mode, then restart it."
        )
        XCTAssertTrue(AppDetailView.developerModeLines(device: "iPhone 15 Pro")
            .contains(BuildNextStep.turnOnDeveloperMode))
    }

    func test_an_app_that_needs_it_makes_off_a_warning() throws {
        let apps = [try app("one", delivery: .livecontainer, needs: false), try app("two", needs: true)]
        XCTAssertTrue(Strip.developerModeMatters(apps))
        XCTAssertTrue(Strip.developerModeWarns(developerMode: false, matters: true))
        XCTAssertFalse(Strip.developerModeWarns(developerMode: true, matters: true))
        XCTAssertFalse(Strip.developerModeWarns(developerMode: nil, matters: true), "no reading, no warning")
    }

    /// LiveContainer, an ad hoc or enterprise profile (false), a profile the
    /// CLI couldn't read (null), an older CLI (absent), and no apps at all.
    func test_no_app_that_needs_it_warns_of_nothing() throws {
        let apps = [
            try app("lc", delivery: .livecontainer, needs: false),
            try app("adhoc", needs: false),
            try app("unread", needs: nil),
            try app("old", needs: nil, absent: true),
        ]
        XCTAssertFalse(Strip.developerModeMatters(apps))
        XCTAssertFalse(Strip.developerModeMatters([]))
        XCTAssertFalse(Strip.developerModeWarns(developerMode: false, matters: false))
    }

    /// The strip, hosted, has exactly three cells: Storage, Battery and
    /// Developer Mode (the UDID and LiveContainer cells are gone), and the
    /// line under them only when Off matters.
    @MainActor
    func test_the_strip_is_storage_battery_and_developer_mode() throws {
        try AccessibilityTree.requireServed()
        let udid = "00008030-0000000000000001"
        let device = #"{"type":"device","udid":"\#(udid)","name":"Example Phone","model":"iPhone16,1","ios_version":"26.1","connection_type":"USB","livecontainer_bundle_id":"com.kdt.livecontainer.ABCDE12345","is_default":false}"#
        let info = #"{"type":"device-info","udid":"\#(udid)","reachable":true,"total_bytes":128000000000,"free_bytes":64000000000,"battery_percent":80,"battery_charging":false,"developer_mode":false}"#
        guard case let .device(record)? = device.buildEvents().first,
              case let .deviceInfo(reading)? = info.buildEvents().first else {
            return XCTFail("fixtures did not decode")
        }
        for matters in [false, true] {
            let box = hosted(DeviceStatStrip(device: record, info: reading, developerModeMatters: matters), width: 700)
            settle(box)
            // The window's own untitled text is no cell.
            let shown = try AccessibilityTree.texts(in: box.window).filter { !$0.isEmpty }
            let line = Strip.developerModeOffLine(kind: "iPhone")
            // The accessibility tree reads the cells' labels before their
            // values, so the order is no guide: the set is.
            XCTAssertEqual(
                shown.sorted(),
                (["STORAGE", "64 of 128 GB free", "BATTERY", "80%", "DEVELOPER MODE", "Off"]
                    + (matters ? [line] : [])).sorted(),
                "matters: \(matters)"
            )
            box.window.orderOut(nil)
        }
    }
}
