import XCTest
@testable import Graft

/// "LAST BUILD in 0s": right after a build the tile read in the *future*,
/// because the CLI stamps the record with its own clock a moment after — or,
/// rounded, a moment ahead of — the app's `now`. Within a minute either way
/// the honest answer is "just now".
final class DateHelpersTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func test_a_timestamp_a_moment_in_the_future_is_just_now() {
        XCTAssertEqual(DateHelpers.relativeToNow(now.addingTimeInterval(0.4), now: now), "just now")
        XCTAssertEqual(DateHelpers.relativeToNow(now.addingTimeInterval(45), now: now), "just now")
    }

    func test_a_timestamp_a_moment_ago_is_just_now() {
        XCTAssertEqual(DateHelpers.relativeToNow(now, now: now), "just now")
        XCTAssertEqual(DateHelpers.relativeToNow(now.addingTimeInterval(-59), now: now), "just now")
    }

    /// Past the minute it is the ordinary relative phrase, in the past tense.
    func test_older_timestamps_keep_the_relative_phrase() {
        let twoMinutes = DateHelpers.relativeToNow(now.addingTimeInterval(-120), now: now)
        XCTAssertNotEqual(twoMinutes, "just now")
        XCTAssertEqual(
            twoMinutes,
            DateHelpers.relative.localizedString(for: now.addingTimeInterval(-120), relativeTo: now)
        )
        XCTAssertFalse(twoMinutes.hasPrefix("in "), twoMinutes)
    }

    /// The status line, not only the helper: a build that failed a second
    /// after the app's clock reads "just now". One that succeeded dates no
    /// failure.
    func test_the_status_says_just_now_for_a_build_that_just_failed() throws {
        func record(_ timestamp: Date, success: Bool) throws -> BuildRecord {
            let stamp = DateHelpers.iso8601.string(from: timestamp)
            let line = "{\"type\":\"build-record\",\"id\":1,\"timestamp\":\"\(stamp)\","
                + "\"app\":\"example\",\"bundle_id\":\"com.example.app\",\"version\":\"1.0\","
                + "\"tweaks\":[],\"ipa_path\":null,\"ipa_sha256\":null,\"signing_team\":null,"
                + "\"udid\":null,\"target\":\"device\",\"success\":\(success),\"error\":null}"
            guard case let .buildRecord(r)? = line.buildEvents().first else {
                throw XCTSkip("fixture did not decode: \(line)")
            }
            return r
        }
        let failed = AppStatusRow.failedAt(try record(now.addingTimeInterval(1), success: false))
        XCTAssertEqual(AppStatusLine.text(.failed(at: failed), now: now), "Build failed just now")
        XCTAssertNil(AppStatusRow.failedAt(try record(now.addingTimeInterval(-5), success: true)))
        XCTAssertNil(AppStatusRow.failedAt(nil))
    }

    /// The build log's header gave the CLI's stamp as it came,
    /// "2026-11-24T02:49:06.035089+00:00". It is the local date and time, as
    /// the Builds list gives it.
    func test_the_build_log_header_gives_a_readable_local_time() throws {
        let stamp = "2026-11-24T02:49:06.035089+00:00"
        let date = try XCTUnwrap(DateHelpers.parseISO8601(stamp), "microseconds and an offset, as Python writes")
        XCTAssertEqual(date.timeIntervalSince1970, 1_795_488_546.035, accuracy: 0.001)
        let shown = DateHelpers.mediumDateShortTime.string(from: date)
        XCTAssertEqual(DateHelpers.readable(stamp), shown)
        XCTAssertEqual(DateHelpers.readable("not a time"), "not a time", "as it came, rather than nothing")

        let line = "{\"type\":\"build-record\",\"id\":2,\"timestamp\":\"\(stamp)\","
            + "\"app\":\"example\",\"bundle_id\":\"com.example.app\",\"version\":\"1.0\","
            + "\"tweaks\":[],\"ipa_path\":null,\"ipa_sha256\":null,\"log_path\":null,\"signing_team\":null,"
            + "\"udid\":null,\"target\":\"device\",\"success\":true,\"error\":null}"
        guard case let .buildRecord(record)? = line.buildEvents().first else {
            return XCTFail("fixture did not decode: \(line)")
        }
        XCTAssertEqual(BuildLogView.subtitle(for: record), "com.example.app · 1.0 · \(shown)")
        XCTAssertFalse(BuildLogView.subtitle(for: record).contains("T02:49"))
    }

    /// The screenshots' delivery date is computed from the clock, so the
    /// placeholder apps read "3w ago" on any day the pictures are drawn.
    func test_the_screenshot_delivery_date_reads_three_weeks_ago_on_any_day() throws {
        let parse = ISO8601DateFormatter()
        for days in [0.0, 1, 30, 100, 400] {
            let clock = now.addingTimeInterval(days * 86_400 + 12_345)
            let pushed = try XCTUnwrap(parse.date(from: ScreenshotTests.pushedAt(now: clock)))
            XCTAssertEqual(DateHelpers.relativeToNow(pushed, now: clock), "3w ago", "\(days) days on")
        }
    }

    /// With no clock given it is the one the views read: `.now`.
    func test_the_screenshot_delivery_date_defaults_to_the_views_clock() throws {
        let before = Date.now
        let pushed = try XCTUnwrap(ISO8601DateFormatter().date(from: ScreenshotTests.pushedAt()))
        let after = Date.now
        let age = before.timeIntervalSince(pushed)
        XCTAssertEqual(age, 24 * 86_400, accuracy: after.timeIntervalSince(before) + 1.5)
        XCTAssertEqual(DateHelpers.relativeToNow(pushed), "3w ago")
    }
}
