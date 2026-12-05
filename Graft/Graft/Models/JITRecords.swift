import Foundation

// Open with JIT's events (`graft_ipa/jit/command.py`, spec §4.1), decoded.
// Strict where a field is the answer — whether the device is ready, whether
// the run worked — and tolerant where it's detail: a malformed detail costs
// only itself.

fileprivate extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}

/// One row of `jit-check`'s `checks`.
struct JITCheckRow: Decodable, Hashable {
    let key: String
    let label: String
    let ok: Bool
    let detail: String
    let fix: String?
    let blocking: Bool
}

/// `jit-check`'s `app`: the app the check was for.
struct JITAppReadiness: Decodable, Hashable {
    let name: String?
    let bundleId: String?
    let delivery: String?
    let installed: Bool?
    let getTaskAllow: Bool?
    /// "universal", "legacy", "both", "none", or nil with no build to scan.
    let protocolSeen: String?
    /// Whether that way of asking has passed a phone test; nil with no signal.
    let protocolTested: Bool?
    /// It asked for JIT on this device before (the CLI's history).
    let openedBefore: Bool
    let lcBundleId: String?

    enum CodingKeys: String, CodingKey {
        case name, delivery, installed
        case bundleId = "bundle_id"
        case getTaskAllow = "get_task_allow"
        case protocolSeen = "protocol_seen"
        case protocolTested = "protocol_tested"
        case openedBefore = "opened_before"
        case lcBundleId = "lc_bundle_id"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.lenient(.name)
        bundleId = c.lenient(.bundleId)
        delivery = c.lenient(.delivery)
        installed = c.lenient(.installed)
        getTaskAllow = c.lenient(.getTaskAllow)
        protocolSeen = c.lenient(.protocolSeen)
        protocolTested = c.lenient(.protocolTested)
        openedBefore = c.lenient(.openedBefore) ?? false
        lcBundleId = c.lenient(.lcBundleId)
    }
}

/// `--jit-check`: whether a device, and an app on it, is ready for Open with JIT.
struct JITCheckRecord: Decodable, Hashable {
    let udid: String?
    let deviceName: String?
    let reachable: Bool
    let iosVersion: String?
    let connection: String?
    let developerMode: Bool?
    /// "mounted", "not-mounted", or nil when it couldn't be read.
    let ddi: String?
    /// "until-restart" or "until-removed".
    let ddiPersists: String?
    /// Graft's record says Graft put the image there: what offers Remove.
    let ddiOurs: Bool
    /// When Graft set up that image (`ddi_ours`), from its record: an ISO
    /// 8601 time in UTC; nil otherwise.
    let ddiSetUpAt: String?
    /// Whether apps must ask for JIT here; nil for "can't tell".
    let txm: Bool?
    let iosUntested: Bool
    let ready: Bool
    /// One line, at most 150 characters: "Ready" or what's in the way.
    let summary: String
    let checks: [JITCheckRow]
    let app: JITAppReadiness?

    enum CodingKeys: String, CodingKey {
        case udid, reachable, connection, ddi, txm, ready, summary, checks, app
        case deviceName = "device_name"
        case iosVersion = "ios_version"
        case developerMode = "developer_mode"
        case ddiPersists = "ddi_persists"
        case ddiOurs = "ddi_ours"
        case ddiSetUpAt = "ddi_set_up_at"
        case iosUntested = "ios_untested"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        reachable = try c.decode(Bool.self, forKey: .reachable)
        ready = try c.decode(Bool.self, forKey: .ready)
        udid = c.lenient(.udid)
        deviceName = c.lenient(.deviceName)
        iosVersion = c.lenient(.iosVersion)
        connection = c.lenient(.connection)
        developerMode = c.lenient(.developerMode)
        ddi = c.lenient(.ddi)
        ddiPersists = c.lenient(.ddiPersists)
        ddiOurs = c.lenient(.ddiOurs) ?? false
        ddiSetUpAt = c.lenient(.ddiSetUpAt)
        txm = c.lenient(.txm)
        iosUntested = c.lenient(.iosUntested) ?? false
        summary = c.lenient(.summary) ?? (ready ? "Ready" : "")
        checks = c.lenient(.checks) ?? []
        app = c.lenient(.app)
    }
}

/// `jit-step`: a step's start, end, skip, or the download's progress.
struct JITStepRecord: Decodable, Hashable {
    /// connect, ddi, launch, watch, attach, wait, detach.
    let step: String
    /// start, progress, end, skipped.
    let status: String
    let detail: String?
    /// For `ddi`: download, approve, mount.
    let phase: String?
    let bytes: Int?
    let totalBytes: Int?

    enum CodingKeys: String, CodingKey {
        case step, status, detail, phase, bytes
        case totalBytes = "total_bytes"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        step = try c.decode(String.self, forKey: .step)
        status = try c.decode(String.self, forKey: .status)
        detail = c.lenient(.detail)
        phase = c.lenient(.phase)
        bytes = c.lenient(.bytes)
        totalBytes = c.lenient(.totalBytes)
    }
}

struct JITAttachedRecord: Decodable, Hashable {
    let pid: Int?
    /// app or liveprocess.
    let process: String
    /// attach or wait.
    let mode: String
    let txm: Bool?

    enum CodingKeys: String, CodingKey { case pid, process, mode, txm }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        process = try c.decode(String.self, forKey: .process)
        mode = try c.decode(String.self, forKey: .mode)
        pid = c.lenient(.pid)
        txm = c.lenient(.txm)
    }
}

struct JITRequestRecord: Decodable, Hashable {
    /// prepare, detach, legacy, script, unknown.
    let kind: String
    let size: Int?
    let ok: Bool

    enum CodingKeys: String, CodingKey { case kind, size, ok }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        ok = try c.decode(Bool.self, forKey: .ok)
        size = c.lenient(.size)
    }
}

struct JITRegionRecord: Decodable, Hashable {
    let size: Int
    let pages: Int
    let pagesDone: Int

    enum CodingKeys: String, CodingKey {
        case size, pages
        case pagesDone = "pages_done"
    }
}

struct JITStoppingRecord: Decodable, Hashable {
    let waitingForRequest: Bool

    enum CodingKeys: String, CodingKey { case waitingForRequest = "waiting_for_request" }
}

/// `jit-end`: exactly once, last.
struct JITEndRecord: Decodable, Hashable {
    let app: String?
    let udid: String?
    let ok: Bool
    let stopped: Bool
    let txm: Bool?
    let mode: String?
    let asked: Bool
    let regions: Int
    let preparedBytes: Int
    /// app, graft, stop, link or exit.
    let letGoBy: String?
    let error: String?
    let hint: String?
    /// The failure table's key (`jit/diagnose.py`).
    let failure: String?
    /// "developer-mode" when the person has a step to take.
    let nextStep: String?

    enum CodingKeys: String, CodingKey {
        case app, udid, ok, stopped, txm, mode, asked, regions, error, hint, failure
        case preparedBytes = "prepared_bytes"
        case letGoBy = "let_go_by"
        case nextStep = "next_step"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        stopped = c.lenient(.stopped) ?? false
        app = c.lenient(.app)
        udid = c.lenient(.udid)
        txm = c.lenient(.txm)
        mode = c.lenient(.mode)
        asked = c.lenient(.asked) ?? false
        regions = c.lenient(.regions) ?? 0
        preparedBytes = c.lenient(.preparedBytes) ?? 0
        letGoBy = c.lenient(.letGoBy)
        error = c.lenient(.error)
        hint = c.lenient(.hint)
        failure = c.lenient(.failure)
        nextStep = c.lenient(.nextStep)
    }
}

/// `--jit-remove-ddi`'s answer.
struct JITDDIRemovedRecord: Decodable, Hashable {
    let udid: String?
    let removed: Bool
    let reason: String?
}
