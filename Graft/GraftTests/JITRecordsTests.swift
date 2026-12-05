import XCTest
@testable import Graft

/// Open with JIT's events, decoded (spec §4.1): strict where a field is the
/// answer, tolerant where it's detail, and the shapes the CLI writes today.
final class JITRecordsTests: XCTestCase {
    private func decode(_ line: String) throws -> BuildEvent {
        try BuildEvent.decode(line: line)
    }

    static let check = #"""
    {"type":"jit-check","udid":"0000XXXX-XXXXXXXXXXXXJIT1","device_name":"Example iPhone","reachable":true,"ios_version":"26.1","product_type":"iPhone16,1","connection":"usb","developer_mode":true,"ddi":"not-mounted","ddi_persists":"until-restart","ddi_ours":false,"ddi_set_up_at":null,"txm":true,"txm_source":"table","ios_untested":false,"ready":true,"summary":"Ready","checks":[{"key":"usb","label":"USB cable","ok":true,"detail":"connected with a USB cable","fix":null,"blocking":true}],"app":{"name":"example","bundle_id":"com.example.app","delivery":"sideload","installed":true,"get_task_allow":true,"get_task_allow_source":"profile","protocol_seen":"universal","protocol_tested":false,"opened_before":false,"lc_bundle_id":null}}
    """#

    func test_a_check_decodes_with_its_app() throws {
        guard case let .jitCheck(record) = try decode(Self.check) else { return XCTFail("not a jit-check") }
        XCTAssertTrue(record.reachable && record.ready)
        XCTAssertEqual(record.txm, true)
        XCTAssertEqual(record.ddi, "not-mounted")
        XCTAssertEqual(record.ddiPersists, "until-restart")
        XCTAssertEqual(record.checks.first?.key, "usb")
        XCTAssertEqual(record.app?.protocolSeen, "universal")
        XCTAssertEqual(record.app?.protocolTested, false)
        XCTAssertEqual(record.app?.openedBefore, false)
        XCTAssertNil(record.ddiSetUpAt)
    }

    /// iOS 27's disk image Graft set up: when, from Graft's record, under
    /// the key `CLIContract.JIT.ddiSetUpAt` pins to the CLI's.
    func test_a_check_says_when_graft_set_up_its_disk_image() throws {
        let ours = Self.check
            .replacingOccurrences(of: #""ddi_ours":false,"ddi_set_up_at":null"#,
                                  with: #""ddi_ours":true,"ddi_set_up_at":"2026-01-02T03:04:05Z""#)
        guard case let .jitCheck(record) = try decode(ours) else { return XCTFail("not a jit-check") }
        XCTAssertTrue(record.ddiOurs)
        XCTAssertEqual(record.ddiSetUpAt, "2026-01-02T03:04:05Z")
        XCTAssertEqual(JITCheckRecord.CodingKeys.ddiSetUpAt.rawValue, CLIContract.JIT.ddiSetUpAt)
        let odd = ours.replacingOccurrences(of: #""2026-01-02T03:04:05Z""#, with: "5")
        guard case let .jitCheck(malformed) = try decode(odd) else { return XCTFail("not a jit-check") }
        XCTAssertNil(malformed.ddiSetUpAt, "a malformed detail costs only itself")
    }

    func test_a_malformed_detail_costs_only_itself_but_a_missing_answer_is_no_event() throws {
        let odd = Self.check.replacingOccurrences(of: #""connection":"usb""#, with: #""connection":5"#)
        guard case let .jitCheck(record) = try decode(odd) else { return XCTFail("not a jit-check") }
        XCTAssertNil(record.connection)
        let unanswered = Self.check.replacingOccurrences(of: #""ready":true,"#, with: "")
        XCTAssertThrowsError(try decode(unanswered))
    }

    func test_the_session_s_events_decode() throws {
        guard case let .jitStep(step) = try decode(
            #"{"type":"jit-step","step":"ddi","status":"progress","detail":null,"phase":"download","bytes":4100000,"total_bytes":17886923}"#
        ) else { return XCTFail() }
        XCTAssertEqual(step.step, "ddi")
        XCTAssertEqual(step.phase, "download")
        XCTAssertEqual(step.totalBytes, 17_886_923)

        guard case let .jitAttached(attached) = try decode(
            #"{"type":"jit-attached","pid":4242,"process":"liveprocess","mode":"wait","txm":null}"#
        ) else { return XCTFail() }
        XCTAssertEqual(attached.process, "liveprocess")
        XCTAssertNil(attached.txm)

        guard case .jitWaiting = try decode(#"{"type":"jit-waiting","for":"request"}"#) else { return XCTFail() }

        guard case let .jitRequest(request) = try decode(
            #"{"type":"jit-request","kind":"legacy","address":4904189952,"size":134217728,"ok":true}"#
        ) else { return XCTFail() }
        XCTAssertEqual(request.size, 134_217_728)

        guard case let .jitRegion(region) = try decode(
            #"{"type":"jit-region","address":4904189952,"size":134217728,"pages":8192,"pages_done":4096,"seconds":0.31}"#
        ) else { return XCTFail() }
        XCTAssertEqual(region.pagesDone, 4096)

        guard case let .jitStopping(stopping) = try decode(
            #"{"type":"jit-stopping","waiting_for_request":true}"#
        ) else { return XCTFail() }
        XCTAssertTrue(stopping.waitingForRequest)

        guard case let .jitDDIRemoved(removed) = try decode(
            #"{"type":"jit-ddi-removed","udid":"0000XXXX-XXXXXXXXXXXXJIT1","removed":true,"reason":null}"#
        ) else { return XCTFail() }
        XCTAssertTrue(removed.removed)
    }

    func test_an_end_decodes_with_or_without_its_detail() throws {
        guard case let .jitEnd(full) = try decode(
            #"{"type":"jit-end","app":"example","bundle_id":"com.example.app","udid":"0000XXXX-XXXXXXXXXXXXJIT1","device_name":"Example iPhone","ok":false,"stopped":false,"txm":true,"mode":"wait","asked":false,"regions":0,"prepared_bytes":0,"let_go_by":null,"elapsed_seconds":3.2,"error":"Example closed before it asked for JIT","hint":"If it closed…","failure":"app-exited","next_step":null}"#
        ) else { return XCTFail() }
        XCTAssertEqual(full.failure, "app-exited")
        XCTAssertFalse(full.ok || full.stopped || full.asked)

        guard case let .jitEnd(bare) = try decode(#"{"type":"jit-end","ok":true,"stopped":false}"#)
        else { return XCTFail() }
        XCTAssertTrue(bare.ok)
        XCTAssertEqual(bare.regions, 0)
        XCTAssertNil(bare.letGoBy)
    }
}
