// [v1.0.0] Single-round-trip reconnect handshake (`client.hello` / `SessionResumedResult` / `gateway.ready.resumed_handshake`).
// Folds `client.capabilities`, per-session `session.events.since` watermarks, `skin_etag`, and deduped `open_requests`
// into one first frame on gateways advertising `resumed_handshake: true`, with same-socket `-32601` fallback.

import Foundation

nonisolated struct ClientCapabilitiesSummary: Equatable, Sendable {
    var serverRequests: [String] = []
    var declinesNotShown = false
    var canonicalClarifyBatch = false
    var clientActivity = false
    /// [v1.0.2] Connection-level presence (`sessions: []`, `can_alert: true`) is supported.
    var clientActivityConnection = false
    var projectSessionsPaging = false
    var deviceBridge = false
    /// [v1.0.2] Backend reads `UserDeviceDescriptor.off_profiles`.
    var deviceBridgeProfiles = false
    /// [v1.0.2] Backend reads `UserDeviceDescriptor.connection_id`.
    var deviceBridgeConnections = false

    static func parse(_ json: JSONValue?) -> ClientCapabilitiesSummary {
        guard let obj = json?.object else { return ClientCapabilitiesSummary() }
        return ClientCapabilitiesSummary(
            serverRequests: (obj["server_requests"]?.array ?? []).compactMap(\.string),
            declinesNotShown: obj["declines_not_shown"]?.bool == true,
            canonicalClarifyBatch: obj["canonical_clarify_batch"]?.bool == true,
            clientActivity: obj["client_activity"]?.bool == true,
            clientActivityConnection: obj["client_activity_connection"]?.bool == true,
            projectSessionsPaging: obj["project_sessions_paging"]?.bool == true,
            deviceBridge: obj["device_bridge"]?.bool == true,
            deviceBridgeProfiles: obj["device_bridge_profiles"]?.bool == true,
            deviceBridgeConnections: obj["device_bridge_connections"]?.bool == true
        )
    }
}

/// [v1.0.2] Parsed `SkinPayload` (including host-scoped multiplexed `profile`).
nonisolated struct GatewaySkinPayload: Equatable, Sendable {
    var name: String
    var displayName: String?
    var profile: String?
    var colors: [String: String]
    var raw: JSONValue

    var isStock: Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.isEmpty || lower == "default" || lower == "stock"
    }

    static func parse(_ json: JSONValue?, fallbackProfile: String? = nil) -> GatewaySkinPayload? {
        guard let obj = json?.object else { return nil }
        let name = obj["name"]?.nonEmptyString ?? ""
        let displayName = obj["display_name"]?.nonEmptyString
        let profile = obj["profile"]?.nonEmptyString ?? fallbackProfile
        var colors: [String: String] = [:]
        for (k, v) in obj["colors"]?.object ?? [:] {
            if let hex = v.nonEmptyString { colors[k] = hex }
        }
        return GatewaySkinPayload(name: name, displayName: displayName, profile: profile, colors: colors, raw: .object(obj))
    }
}

/// [v1.0.2] Tracks per-profile skins across host-scoped multiplexed `gateway.ready` (`skin_profile`, `profile_skins`)
/// and live `skin` events (`SkinPayload.profile`). Sibling profiles omitted from `profile_skins` on reconnect have
/// reverted to stock and are evicted.
nonisolated struct ProfileSkinRegistry: Equatable, Sendable {
    var skinProfile: String? = nil
    var skinEtag: String? = nil
    var skinsByProfile: [String: GatewaySkinPayload] = [:]

    func skin(for profile: String) -> GatewaySkinPayload? {
        skinsByProfile[profile]
    }

    /// Reconciles `GatewayReadyPayload` (`skin_etag`, `skin_profile`, `skin`, `profile_skins`).
    mutating func reconcileReady(_ payload: JSONValue) {
        if let etag = payload["skin_etag"]?.nonEmptyString { skinEtag = etag }
        if let sp = payload["skin_profile"]?.nonEmptyString { skinProfile = sp }
        let activeProfile = payload["skin_profile"]?.nonEmptyString ?? skinProfile ?? "default"

        if let siblingObj = payload["profile_skins"]?.object {
            // Host-scoped multiplexed ready: `profile_skins` is the complete set of active non-default sibling skins.
            var next: [String: GatewaySkinPayload] = [:]
            for (profile, rawSkin) in siblingObj {
                if let parsed = GatewaySkinPayload.parse(rawSkin, fallbackProfile: profile), !parsed.isStock {
                    next[profile] = parsed
                }
            }
            if let mainSkin = GatewaySkinPayload.parse(payload["skin"], fallbackProfile: activeProfile), !mainSkin.isStock {
                next[mainSkin.profile ?? activeProfile] = mainSkin
            }
            skinsByProfile = next
            return
        }

        if let mainSkin = GatewaySkinPayload.parse(payload["skin"], fallbackProfile: activeProfile) {
            let key = mainSkin.profile ?? activeProfile
            if mainSkin.isStock {
                skinsByProfile.removeValue(forKey: key)
            } else {
                skinsByProfile[key] = mainSkin
            }
        }
    }

    /// Applies a live `skin` broadcast (`SkinPayload` with optional `profile`).
    mutating func applySkinEvent(_ payload: JSONValue, defaultProfile: String? = nil) {
        guard let parsed = GatewaySkinPayload.parse(payload, fallbackProfile: defaultProfile ?? skinProfile ?? "default") else { return }
        let key = parsed.profile ?? defaultProfile ?? skinProfile ?? "default"
        if parsed.isStock {
            skinsByProfile.removeValue(forKey: key)
        } else {
            skinsByProfile[key] = parsed
        }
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
