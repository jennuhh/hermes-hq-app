// [v1.0.0] Single-round-trip reconnect handshake (`client.hello` / `SessionResumedResult` / `gateway.ready.resumed_handshake`).
// Folds `client.capabilities`, per-session `session.events.since` watermarks, `skin_etag`, and deduped `open_requests`
// into one first frame on gateways advertising `resumed_handshake: true`, with same-socket `-32601` fallback.

import Foundation

nonisolated struct ClientCapabilitiesSummary: Equatable, Sendable {
    var serverRequests: [String] = []
    var declinesNotShown = false
    var canonicalClarifyBatch = false
    var clientActivity = false
    var projectSessionsPaging = false
    var deviceBridge = false

    static func parse(_ json: JSONValue?) -> ClientCapabilitiesSummary {
        guard let obj = json?.object else { return ClientCapabilitiesSummary() }
        return ClientCapabilitiesSummary(
            serverRequests: (obj["server_requests"]?.array ?? []).compactMap(\.string),
            declinesNotShown: obj["declines_not_shown"]?.bool == true,
            canonicalClarifyBatch: obj["canonical_clarify_batch"]?.bool == true,
            clientActivity: obj["client_activity"]?.bool == true,
            projectSessionsPaging: obj["project_sessions_paging"]?.bool == true,
            deviceBridge: obj["device_bridge"]?.bool == true
        )
    }
}

nonisolated struct SessionReplayWindow: Equatable, Sendable {
    var sessionId: String
    var events: [JSONValue]
    var latestSeq: Int
    var lastSequence: Int
    var epoch: String
    var replayEpoch: String
    var truncated: Bool
    var snapshotRequired: Bool
    var error: String?

    static func parse(_ json: JSONValue) -> SessionReplayWindow? {
        guard let obj = json.object, let sid = obj["session_id"]?.nonEmptyString else { return nil }
        return SessionReplayWindow(
            sessionId: sid,
            events: obj["events"]?.array ?? [],
            latestSeq: obj["latest_seq"]?.int ?? 0,
            lastSequence: obj["last_sequence"]?.int ?? obj["latest_seq"]?.int ?? 0,
            epoch: obj["epoch"]?.string ?? obj["replay_epoch"]?.string ?? "",
            replayEpoch: obj["replay_epoch"]?.string ?? obj["epoch"]?.string ?? "",
            truncated: obj["truncated"]?.bool == true,
            snapshotRequired: obj["snapshot_required"]?.bool == true,
            error: obj["error"]?.nonEmptyString
        )
    }
}

nonisolated struct ClientHelloResult: Equatable, Sendable {
    var capabilities: ClientCapabilitiesSummary
    var skinEtag: String?
    var perSessionReplay: [SessionReplayWindow]
    var openRequests: [JSONValue]

    static func parse(_ json: JSONValue) -> ClientHelloResult? {
        guard let obj = json.object, obj["capabilities_result"] != nil else { return nil }
        let caps = ClientCapabilitiesSummary.parse(obj["capabilities_result"])
        let replay = (obj["per_session_replay"]?.array ?? []).compactMap(SessionReplayWindow.parse)
        return ClientHelloResult(
            capabilities: caps,
            skinEtag: obj["skin_etag"]?.nonEmptyString,
            perSessionReplay: replay,
            openRequests: obj["open_requests"]?.array ?? []
        )
    }
}

nonisolated enum ClientHelloWire {
    /// Builds `ClientHelloParams` (`capabilities`, `replay_epoch`, `watermarks`, `session_epochs`, `session_profiles`).
    /// Note: iOS & sandboxed Mac Catalyst never declare `device` (not supported on iOS/Catalyst).
    static func params(
        serverRequests: Bool,
        client: ClientIdentity = .current(),
        replayEpoch: String?,
        watermarks: [String: Int],
        sessionEpochs: [String: String] = [:],
        sessionProfiles: [String: String] = [:]
    ) -> JSONValue {
        var caps: [String: JSONValue] = [
            "server_requests": .bool(serverRequests),
            "client": client.json,
        ]
        var wmObj: [String: JSONValue] = [:]
        for (sid, seq) in watermarks { wmObj[sid] = .number(Double(seq)) }
        var epObj: [String: JSONValue] = [:]
        for (sid, ep) in sessionEpochs where !ep.isEmpty { epObj[sid] = .string(ep) }
        var prObj: [String: JSONValue] = [:]
        for (sid, pr) in sessionProfiles where !pr.isEmpty { prObj[sid] = .string(pr) }
        var out: [String: JSONValue] = [
            "capabilities": .object(caps),
            "watermarks": .object(wmObj),
            "session_epochs": .object(epObj),
            "session_profiles": .object(prObj),
        ]
        if let replayEpoch, !replayEpoch.isEmpty {
            out["replay_epoch"] = .string(replayEpoch)
        }
        return .object(out)
    }
}
