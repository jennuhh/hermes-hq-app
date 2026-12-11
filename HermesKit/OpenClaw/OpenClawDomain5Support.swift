// Pure, unit-testable OpenClaw 2026.10.2 Domain 5 wire parsers, builders, and safety guards
// (Gateway Control, Devices/Nodes/SetupCode, Updates, Structured Logs, Backup/Storage, Systems/Workers/Crabbox,
// Worktrees/Projects, Portals, Live Terminal UTF-16 seq tracker, Browser Screencast binary decoder, Desktop, Diagnostics).

import Foundation

// MARK: - Connection Latency & Vitals

nonisolated enum OpenClawGatewayVitalsSupport {
    struct LatencyStats: Equatable, Sendable {
        var latestMs: Double
        var avgMs: Double
        var p50Ms: Double
        var p95Ms: Double
        var p99Ms: Double
        var count: Int
    }

    static func computeLatencyStats(_ samplesMs: [Double]) -> LatencyStats? {
        guard !samplesMs.isEmpty else { return nil }
        let sorted = samplesMs.sorted()
        let latest = samplesMs.last ?? 0
        let avg = samplesMs.reduce(0, +) / Double(samplesMs.count)
        func percentile(_ q: Double) -> Double {
            let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * q).rounded())))
            return sorted[idx]
        }
        return LatencyStats(
            latestMs: latest,
            avgMs: avg,
            p50Ms: percentile(0.50),
            p95Ms: percentile(0.95),
            p99Ms: percentile(0.99),
            count: samplesMs.count
        )
    }
}

// MARK: - Structured Gateway Logs (`logs.tail`)

nonisolated enum OpenClawLogSupport {
    enum Level: String, CaseIterable, Identifiable, Hashable, Sendable {
        case trace, debug, info, warn, error, fatal
        var id: String { rawValue }
        var label: String { rawValue.uppercased() }
    }

    struct LogEntry: Identifiable, Hashable, Sendable {
        var id: Int
        var timestamp: String?
        var level: Level
        var subsystem: String?
        var message: String
        var raw: String
    }

    static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{1b}") else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "\u{1b}" {
                let next = text.index(after: i)
                if next < text.endIndex && text[next] == "[" {
                    var j = text.index(after: next)
                    while j < text.endIndex {
                        let s = text[j].unicodeScalars.first?.value ?? 0
                        j = text.index(after: j)
                        if s >= 0x40 && s <= 0x7E { break }
                    }
                    i = j
                    continue
                }
            }
            out.append(text[i])
            i = text.index(after: i)
        }
        return out
    }

    static func parseLogLine(_ raw: String, id: Int) -> LogEntry {
        let cleaned = stripANSI(raw)
        if let data = cleaned.data(using: .utf8),
           let json = try? JSONDecoder().decode(JSONValue.self, from: data),
           let obj = json.object {
            let meta = obj["_meta"]?.object
            let rawLevel = (meta?["logLevelName"]?.string ?? obj["level"]?.string ?? "info").lowercased()
            let level = mapLevel(rawLevel)
            let ts = RosterText.trimmed(obj["time"]) ?? RosterText.trimmed(meta?["date"]) ?? RosterText.trimmed(obj["ts"])
            let subsystem = RosterText.trimmed(meta?["name"]) ?? RosterText.trimmed(obj["subsystem"]) ?? RosterText.trimmed(obj["module"])

            var parts: [String] = []
            for key in ["0", "1", "2", "3"] {
                if let val = obj[key] {
                    if let s = val.string, !s.isEmpty {
                        parts.append(stripANSI(s))
                    } else if val != .null, let d = try? val.encoded() {
                        parts.append(String(decoding: d, as: UTF8.self))
                    }
                }
            }
            let message = parts.isEmpty
                ? (RosterText.trimmed(obj["msg"]) ?? RosterText.trimmed(obj["message"]) ?? cleaned)
                : parts.joined(separator: " ")
            return LogEntry(id: id, timestamp: ts, level: level, subsystem: subsystem, message: message, raw: cleaned)
        }

        // Plain-text fallback: detect leading or bracketed severity tag rather than arbitrary payload text.
        let level = detectTextLevel(cleaned)
        return LogEntry(id: id, timestamp: nil, level: level, subsystem: nil, message: cleaned, raw: cleaned)
    }

    private static func mapLevel(_ raw: String) -> Level {
        switch raw {
        case "trace", "silly": .trace
        case "debug": .debug
        case "warn", "warning": .warn
        case "error", "err": .error
        case "fatal", "crit", "critical": .fatal
        default: .info
        }
    }

    private static func detectTextLevel(_ line: String) -> Level {
        let head = String(line.prefix(64)).uppercased()
        if head.contains("FATAL") || head.contains("[FATAL]") { return .fatal }
        if head.contains("ERROR") || head.contains("[ERR]") || head.contains(" ERR ") { return .error }
        if head.contains("WARN") || head.contains("[WRN]") { return .warn }
        if head.contains("DEBUG") || head.contains("[DBG]") { return .debug }
        if head.contains("TRACE") || head.contains("[TRC]") { return .trace }
        return .info
    }
}

// MARK: - Devices, Setup Code & Updates Support

nonisolated enum OpenClawDevicesUpdatesSupport {
    enum SetupProfile: String, CaseIterable, Identifiable, Sendable {
        case fullAdmin = "full"
        case limited = "limited"
        case node = "node"
        case voiceNode = "voice-node"

        var id: String { rawValue }
        var label: String {
            switch self {
            case .fullAdmin: "Full Admin Operator"
            case .limited: "Limited Operator"
            case .node: "Companion Node"
            case .voiceNode: "Voice Node"
            }
        }
        var warning: String? {
            switch self {
            case .fullAdmin: "Grants full operator.admin access to the paired device."
            case .limited: "Grants read/write access without operator.admin."
            case .node: "Pairs a host/device node runner."
            case .voiceNode: "Pairs a voice-only companion node."
            }
        }
    }

    struct DeviceTokenRow: Identifiable, Hashable, Sendable {
        var id: String { role }
        var role: String
        var scopes: [String]
        var createdAtMs: Int?
        var rotatedAtMs: Int?
        var revokedAtMs: Int?
        var lastUsedAtMs: Int?
        var isRevoked: Bool { (revokedAtMs ?? 0) > 0 }
    }

    struct SetupStatusState: Equatable, Sendable {
        var completed: Bool
        var deliveryUncertain: Bool
        var deviceId: String?
        var displayName: String?
    }

    struct UpdateOutcome: Equatable, Sendable {
        var ok: Bool
        var runId: String?
        var status: String
        var message: String
    }

    /// Builds `device.pair.setupCode` params.
    /// - Omits `bootstrapProfile` only when `.fullAdmin` is explicitly chosen.
    /// - Sends `joinUrl: true` ONLY when `profile == .node` (runtime rejects `joinUrl: true` with non-node profiles
    ///   and silently coerces omitted profile + `joinUrl: true` to node-only access!).
    static func buildSetupCodeParams(
        profile: SetupProfile,
        includeQr: Bool = true,
        preferRemoteUrl: Bool = false,
        joinUrl: Bool = true
    ) -> JSONValue {
        var p: [String: JSONValue] = [
            "includeQr": .bool(includeQr),
            "preferRemoteUrl": .bool(preferRemoteUrl),
        ]
        if joinUrl && profile == .node {
            p["joinUrl"] = .bool(true)
        }
        if profile != .fullAdmin {
            p["bootstrapProfile"] = .string(profile.rawValue)
        }
        return .object(p)
    }

    /// Parses exact 2026.10.2 `device.pair.setupStatus` reply (`{ completion?, deliveryUncertain? }`).
    static func parseSetupStatus(_ payload: JSONValue) -> SetupStatusState {
        if let comp = payload["completion"]?.object {
            return SetupStatusState(
                completed: true,
                deliveryUncertain: false,
                deviceId: RosterText.trimmed(comp["deviceId"]),
                displayName: RosterText.trimmed(comp["deviceName"]) ?? RosterText.trimmed(comp["displayName"])
            )
        }
        if let unc = payload["deliveryUncertain"]?.object {
            return SetupStatusState(
                completed: false,
                deliveryUncertain: true,
                deviceId: RosterText.trimmed(unc["deviceId"]),
                displayName: RosterText.trimmed(unc["deviceName"]) ?? RosterText.trimmed(unc["displayName"])
            )
        }
        return SetupStatusState(completed: false, deliveryUncertain: false, deviceId: nil, displayName: nil)
    }

    /// Reads `operatorLabel` first (the persisted field written by `device.pair.rename`), then `displayName`, then `id`.
    static func resolvedDeviceLabel(_ raw: JSONValue, fallbackId: String) -> String {
        RosterText.trimmed(raw["operatorLabel"])
            ?? RosterText.trimmed(raw["displayName"])
            ?? RosterText.trimmed(raw["clientId"])
            ?? fallbackId
    }

    static func parseDeviceTokens(_ raw: JSONValue?) -> [DeviceTokenRow] {
        (raw?.array ?? []).compactMap { t in
            guard let role = RosterText.trimmed(t["role"]) else { return nil }
            return DeviceTokenRow(
                role: role,
                scopes: t["scopes"]?.array?.compactMap(\.string) ?? [],
                createdAtMs: t["createdAtMs"]?.int,
                rotatedAtMs: t["rotatedAtMs"]?.int,
                revokedAtMs: t["revokedAtMs"]?.int,
                lastUsedAtMs: t["lastUsedAtMs"]?.int
            )
        }
    }

    /// Evaluates `update.run` reply strictly checking `ok == true` (never reporting false success on `ok: false`).
    static func evaluateUpdateRunResult(_ res: JSONValue) -> UpdateOutcome {
        let ok = res["ok"]?.bool ?? false
        let runId = RosterText.trimmed(res["runId"])
        let resultStatus = RosterText.trimmed(res["result"]?["status"]) ?? (ok ? "ok" : "error")
        let reason = RosterText.trimmed(res["result"]?["reason"])
            ?? RosterText.trimmed(res["message"])
            ?? RosterText.trimmed(res["acknowledgement"])
        if ok && resultStatus != "error" {
            let msg = reason ?? (runId.map { "Update started (run \($0)). Gateway may restart shortly." } ?? "OpenClaw update started.")
            return UpdateOutcome(ok: true, runId: runId, status: resultStatus, message: msg)
        }
        let errMsg = reason ?? "Update did not succeed (status: \(resultStatus))."
        return UpdateOutcome(ok: false, runId: runId, status: resultStatus, message: errMsg)
    }

    /// Evaluates `update.hold` reply strictly checking `ok == true`.
    static func evaluateUpdateHoldResult(_ res: JSONValue) -> Bool {
        res["ok"]?.bool == true
    }

    static func buildUpdateReportParams(action: String, attemptId: String, previewDigest: String? = nil) -> JSONValue? {
        let aid = attemptId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !aid.isEmpty else { return nil }
        if action == "preview" {
            return .object(["action": .string("preview"), "attemptId": .string(aid)])
        }
        if action == "submit", let digest = previewDigest?.trimmingCharacters(in: .whitespacesAndNewlines), digest.count == 64 {
            return .object(["action": .string("submit"), "attemptId": .string(aid), "previewDigest": .string(digest)])
        }
        return nil
    }
}

// MARK: - Backup, Storage, Environments, Crabbox, Worktrees & Portals Support

nonisolated enum OpenClawSystemsSupport {
    struct BackupTarget: Identifiable, Hashable, Sendable {
        var id: String
        var kind: String // archive | sqlite-snapshot | git | external
        var target: String
        var namespace: String?
        var status: String // ok | failed
        var createdAtMs: Int?
        var pushFailed: Bool
        var error: String?
        var bytes: Int?
        var storedBytes: Int?
        var latestOkAtMs: Int?

        var hasWarningOrFailure: Bool { status != "ok" || pushFailed || (error != nil && !(error?.isEmpty ?? true)) }
    }

    struct BackupSchedule: Identifiable, Hashable, Sendable {
        var id: String
        var mode: String // git | offsite
        var target: String
        var namespace: String?
        var enabled: Bool
        var everyMs: Int?
        var nextRunAtMs: Int?
    }

    struct StorageLocation: Identifiable, Hashable, Sendable {
        var id: String { name }
        var name: String
        var provider: String
        var displayTarget: String?
        var encrypted: Bool
    }

    struct BackupSnapshot: Sendable {
        var targets: [BackupTarget]
        var schedules: [BackupSchedule]
        var locations: [StorageLocation]
    }

    struct WorktreeRecord: Identifiable, Hashable, Sendable {
        var id: String
        var name: String
        var branch: String
        var path: String
        var ownerKind: String
        var ownerId: String?
        var repoRoot: String?
        var baseRef: String?
        var repoFingerprint: String?
        var gcProtection: String?
        var removedAtMs: Int?
        var snapshotRef: String?
        var snapshotOid: String?

        var isRemoved: Bool { (removedAtMs ?? 0) > 0 }
    }

    struct WorktreeRemoveOutcome: Equatable, Sendable {
        var removed: Bool
        var snapshotRef: String?
        var snapshotError: String?
    }

    struct WorktreeGcSummary: Equatable, Sendable {
        var removedCount: Int
        var orphansDeleted: Int
        var orphansRetired: Int
        var snapshotsPruned: Int
        var protectedCount: Int
        var limitsSatisfied: Bool
        var outcome: String?
        var issues: [String]
    }

    struct PortalRecord: Identifiable, Hashable, Sendable {
        var id: String
        var title: String
        var port: Int
        var listenPort: Int?
        var description: String?
        var path: String?
        /// Stripped safe URL for display/copying (NEVER contains `openclaw_portal` token!).
        var displayUrl: String
        /// Full authenticated URL (`url`) containing `openclaw_portal=<token>` — ONLY used inside in-app WKWebView!
        var authenticatedUrl: String?
        var hasWriteAccess: Bool
    }

    static func parseBackupStatus(_ payload: JSONValue) -> BackupSnapshot {
        let targets: [BackupTarget] = (payload["targets"]?.array ?? []).enumerated().compactMap { idx, t in
            guard let target = RosterText.trimmed(t["target"]) else { return nil }
            let latest = t["latest"]
            // `createdAt` is a numeric epoch-ms integer on OpenClaw 2026.10.2!
            let createdAtMs = latest?["createdAt"]?.int
            // `storedBytes` sits under `latest.location.storedBytes` (fallback `latest.storedBytes`).
            let storedBytes = latest?["location"]?["storedBytes"]?.int ?? latest?["storedBytes"]?.int
            return BackupTarget(
                id: "\(idx)-\(target)-\(t["namespace"]?.string ?? "")",
                kind: t["kind"]?.string ?? "archive",
                target: target,
                namespace: RosterText.trimmed(t["namespace"]),
                status: latest?["status"]?.string ?? "unknown",
                createdAtMs: createdAtMs,
                pushFailed: latest?["pushFailed"]?.bool ?? false,
                error: RosterText.trimmed(latest?["error"]),
                bytes: latest?["bytes"]?.int,
                storedBytes: storedBytes,
                latestOkAtMs: t["latestOk"]?["createdAt"]?.int
            )
        }
        let schedules: [BackupSchedule] = (payload["schedules"]?.array ?? []).compactMap { s in
            guard let id = RosterText.trimmed(s["id"]), let target = RosterText.trimmed(s["target"]) else { return nil }
            return BackupSchedule(
                id: id,
                mode: s["mode"]?.string ?? "git",
                target: target,
                namespace: RosterText.trimmed(s["namespace"]),
                enabled: s["enabled"]?.bool ?? false,
                everyMs: s["everyMs"]?.int,
                nextRunAtMs: s["nextRunAtMs"]?.int
            )
        }
        let locations: [StorageLocation] = (payload["locations"]?.array ?? []).compactMap { l in
            guard let name = RosterText.trimmed(l["name"]) else { return nil }
            return StorageLocation(
                name: name,
                provider: l["provider"]?.string ?? "local",
                displayTarget: RosterText.trimmed(l["displayTarget"]),
                encrypted: l["encrypted"]?.bool ?? false
            )
        }
        return BackupSnapshot(targets: targets, schedules: schedules, locations: locations)
    }

    /// Gate Destroy strictly on `type == "worker"` (NEVER `"node"` or `"local"`!).
    static func canDestroyEnvironment(type: String) -> Bool {
        type == "worker"
    }

    /// Always plain destroy (NEVER `force: true`, which is hard-denylisted by `OpenClawSafetyPolicy`!).
    static func buildDestroyEnvironmentParams(environmentId: String) -> JSONValue {
        .object(["environmentId": .string(environmentId)])
    }

    static func buildCrabboxPinParams(checkpointId: String, pinned: Bool) -> JSONValue {
        .object(["checkpointId": .string(checkpointId), "pinned": .bool(pinned)])
    }

    static func buildCrabboxCheckpointParams(checkpointId: String) -> JSONValue {
        .object(["checkpointId": .string(checkpointId)])
    }

    static func buildCrabboxRecoverParams(selector: String) -> JSONValue {
        .object(["selector": .string(selector), "acknowledgeProviderCleanup": .bool(true)])
    }

    static func parseWorktrees(_ payload: JSONValue) -> [WorktreeRecord] {
        (payload["worktrees"]?.array ?? []).compactMap { w in
            guard let id = RosterText.trimmed(w["id"]) else { return nil }
            return WorktreeRecord(
                id: id,
                name: RosterText.trimmed(w["name"]) ?? id,
                branch: w["branch"]?.string ?? "",
                path: w["path"]?.string ?? "",
                ownerKind: w["ownerKind"]?.string ?? "manual",
                ownerId: RosterText.trimmed(w["ownerId"]),
                repoRoot: RosterText.trimmed(w["repoRoot"]),
                baseRef: RosterText.trimmed(w["baseRef"]),
                repoFingerprint: RosterText.trimmed(w["repoFingerprint"]),
                gcProtection: RosterText.trimmed(w["gcProtection"]),
                removedAtMs: w["removedAt"]?.int,
                snapshotRef: RosterText.trimmed(w["snapshotRef"]),
                snapshotOid: RosterText.trimmed(w["snapshotOid"])
            )
        }
    }

    static func evaluateWorktreeRemoveResult(_ res: JSONValue) -> WorktreeRemoveOutcome {
        WorktreeRemoveOutcome(
            removed: res["removed"]?.bool ?? false,
            snapshotRef: RosterText.trimmed(res["snapshotRef"]),
            snapshotError: RosterText.trimmed(res["snapshotError"])
        )
    }

    static func parseWorktreesGcResult(_ res: JSONValue) -> WorktreeGcSummary {
        let issues = (res["issues"]?.array ?? []).compactMap { item -> String? in
            if let s = item.string, !s.isEmpty { return s }
            return RosterText.trimmed(item["message"]) ?? RosterText.trimmed(item["error"])
        }
        return WorktreeGcSummary(
            removedCount: res["removed"]?.array?.count ?? 0,
            orphansDeleted: res["orphansDeleted"]?.int ?? 0,
            orphansRetired: res["orphansRetired"]?.int ?? 0,
            snapshotsPruned: res["snapshotsPruned"]?.int ?? 0,
            protectedCount: res["protectedCount"]?.int ?? 0,
            limitsSatisfied: res["limitsSatisfied"]?.bool ?? true,
            outcome: RosterText.trimmed(res["outcome"]),
            issues: issues
        )
    }

    /// Parses portals keeping the tokened `url` strictly separated from the stripped `displayUrl`.
    static func parsePortals(_ payload: JSONValue) -> [PortalRecord] {
        (payload["portals"]?.array ?? []).compactMap { p in
            guard let id = RosterText.trimmed(p["id"]) else { return nil }
            let authUrl = RosterText.trimmed(p["url"])
            let pubUrl = RosterText.trimmed(p["publicUrl"])
            let rawForDisplay = pubUrl ?? authUrl ?? ""
            let safeDisplay = stripPortalToken(rawForDisplay)
            let hasWrite = authUrl != nil && RosterText.trimmed(p["tokenQuery"]) != nil
            return PortalRecord(
                id: id,
                title: RosterText.trimmed(p["title"]) ?? id,
                port: p["port"]?.int ?? 0,
                listenPort: p["listenPort"]?.int,
                description: RosterText.trimmed(p["description"]),
                path: RosterText.trimmed(p["path"]),
                displayUrl: safeDisplay,
                authenticatedUrl: authUrl,
                hasWriteAccess: hasWrite
            )
        }
    }

    static func stripPortalToken(_ raw: String) -> String {
        guard let url = URL(string: raw), var comps = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return raw
        }
        if let items = comps.queryItems {
            let filtered = items.filter { item in
                let lower = item.name.lowercased()
                return lower != "openclaw_portal" && lower != "token" && lower != "bt"
            }
            comps.queryItems = filtered.isEmpty ? nil : filtered
        }
        return comps.url?.absoluteString ?? raw
    }
}

// MARK: - Live Terminal UTF-16 `seq` Gap Tracker, Screencast Frame Decoder, Desktop & Diagnostics Support

nonisolated struct OpenClawTerminalSeqTracker: Sendable {
    enum Action: Equatable, Sendable {
        case emit(String)
        case duplicate
        case needsReattach
    }

    private(set) var expectedSeq: Int?

    init(attachSeq: Int?) {
        self.expectedSeq = attachSeq
    }

    mutating func reset(attachSeq: Int?) {
        self.expectedSeq = attachSeq
    }

    /// Processes an incoming `terminal.data` chunk using JS UTF-16 cumulative END offsets (`src-l2dWvEsN.mjs:1000`).
    /// On OpenClaw 2026.10.2, `seq` is the cumulative UTF-16 code-unit offset AFTER appending `data` (`start = seq - len`),
    /// and `attach.seq` is the buffer's end offset. Because `terminal.data` uses `dropIfSlow: true`, any forward gap
    /// (`start > expected`) triggers `.needsReattach`!
    mutating func receive(data: String, seq: Int?) -> Action {
        let len = data.utf16.count
        guard let seq else {
            if let cur = expectedSeq { expectedSeq = cur + len }
            return data.isEmpty ? .duplicate : .emit(data)
        }
        guard let expected = expectedSeq else {
            expectedSeq = seq
            return data.isEmpty ? .duplicate : .emit(data)
        }
        if seq <= expected {
            return .duplicate
        }
        let start = seq - len
        if start > expected {
            // Dropped chunk (`dropIfSlow: true`): caller must re-attach to recover exact PTY state.
            return .needsReattach
        }
        if start < expected {
            // Partial overlap with replay buffer: slice from UTF-16 offset `(expected - start)`.
            let skip = expected - start
            let utf16 = data.utf16
            if let cutIdx = utf16.index(utf16.startIndex, offsetBy: skip, limitedBy: utf16.endIndex) {
                let tail = String(data[cutIdx...])
                expectedSeq = seq
                return tail.isEmpty ? .duplicate : .emit(tail)
            }
            expectedSeq = seq
            return .duplicate
        }
        // Exact continuation (`start == expected`).
        expectedSeq = seq
        return data.isEmpty ? .duplicate : .emit(data)
    }
}

nonisolated enum OpenClawLiveSupport {
    struct ScreencastFrame: Sendable {
        var url: String?
        var cssWidth: Double
        var cssHeight: Double
        var scrollX: Double
        var scrollY: Double
        var ts: Double?
        var jpeg: Data
    }

    /// Decodes OpenClaw binary screencast frame: `[uint32be headerLen][UTF-8 JSON header][JPEG bytes]`.
    static func parseScreencastBinaryFrame(_ data: Data) -> ScreencastFrame? {
        guard data.count >= 4 else { return nil }
        let b0 = UInt32(data[data.startIndex])
        let b1 = UInt32(data[data.index(data.startIndex, offsetBy: 1)])
        let b2 = UInt32(data[data.index(data.startIndex, offsetBy: 2)])
        let b3 = UInt32(data[data.index(data.startIndex, offsetBy: 3)])
        let headerLen = Int((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
        guard headerLen >= 2, headerLen <= 65_536, 4 + headerLen < data.count else { return nil }

        let headerStart = data.index(data.startIndex, offsetBy: 4)
        let headerEnd = data.index(headerStart, offsetBy: headerLen)
        let headerData = data[headerStart..<headerEnd]
        let jpegData = Data(data[headerEnd...])
        guard !jpegData.isEmpty else { return nil }

        let header = (try? JSONDecoder().decode(JSONValue.self, from: headerData)) ?? .object([:])
        let cssWidth = header["cssWidth"]?.double ?? 1280
        let cssHeight = header["cssHeight"]?.double ?? 720
        return ScreencastFrame(
            url: RosterText.trimmed(header["url"]),
            cssWidth: cssWidth > 0 ? cssWidth : 1280,
            cssHeight: cssHeight > 0 ? cssHeight : 720,
            scrollX: header["scrollX"]?.double ?? 0,
            scrollY: header["scrollY"]?.double ?? 0,
            ts: header["ts"]?.double,
            jpeg: jpegData
        )
    }

    /// Builds `desktop.observe` params matching OpenClaw 2026.10.2 `DesktopObserveParamsSchema`:
    /// `credentials` is a closed object `{ username?, password? }` (NEVER includes `kind`!) and is only sent on `host`/`node`.
    static func buildDesktopObserveParams(
        sourceKind: String,
        nodeId: String? = nil,
        environmentId: String? = nil,
        control: Bool,
        username: String? = nil,
        password: String? = nil
    ) -> JSONValue? {
        var sourceObj: [String: JSONValue] = ["kind": .string(sourceKind)]
        switch sourceKind {
        case "host":
            break
        case "node":
            guard let nodeId = nodeId?.trimmingCharacters(in: .whitespacesAndNewlines), !nodeId.isEmpty else { return nil }
            sourceObj["nodeId"] = .string(nodeId)
        case "environment":
            guard let envId = environmentId?.trimmingCharacters(in: .whitespacesAndNewlines), !envId.isEmpty else { return nil }
            sourceObj["environmentId"] = .string(envId)
        default:
            return nil
        }

        var params: [String: JSONValue] = [
            "source": .object(sourceObj),
            "control": .bool(control),
        ]
        if sourceKind != "environment" {
            var creds: [String: JSONValue] = [:]
            if let u = username?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty { creds["username"] = .string(u) }
            if let p = password, !p.isEmpty { creds["password"] = .string(p) }
            if !creds.isEmpty {
                params["credentials"] = .object(creds)
            }
        }
        return .object(params)
    }

    static func desktopCredentialsRequirement(from error: Error) -> (required: Bool, authHint: String?) {
        let dc = OpenClawErrors.detailCode(for: error)?.uppercased()
        if dc == "DESKTOP_CREDENTIALS_REQUIRED" {
            let hint = (error as? RPCError)?.data?["auth"]?.string
            return (true, hint)
        }
        return (false, nil)
    }

    /// Guards `diagnostics.heapSnapshot` against gateway max-payload limits (warns when gateway policy maxPayload < 64 MB).
    static func heapSnapshotPayloadWarning(maxPayloadBytes: Int?) -> String? {
        let minSafe = 64 * 1024 * 1024
        if let maxPayload = maxPayloadBytes, maxPayload > 0, maxPayload < minSafe {
            let mb = maxPayload / (1024 * 1024)
            return "Gateway maxPayload is \(mb) MB (< 64 MB); heap snapshots can stall the event loop and trigger memory pressure."
        }
        return nil
    }
}
