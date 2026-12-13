// OpenClaw Gateway Protocol v4 wire framing, connect-error classification, and lightweight server probe.

import Foundation

nonisolated struct OpenClawErrorPayload: Sendable, Hashable {
    var code: String
    var message: String
    var details: JSONValue?
    var retryable: Bool = false
    var retryAfterMs: Int? = nil

    var detailCode: String? { details?["code"]?.string }

    var pairingRequestId: String? {
        Self.safePairingRequestId(details?["requestId"]?.string ?? details?["pairingRequestId"]?.string)
    }

    /// Approval commands can be copied into a shell or chat. Accept one literal ID, never a flag or command.
    static func safePairingRequestId(_ raw: String?) -> String? {
        guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...128).contains(id.utf8.count), id.lowercased() != "latest",
              id.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]*$"#, options: .regularExpression) != nil else { return nil }
        return id
    }

    var isPairingRequired: Bool {
        if detailCode == "PAIRING_REQUIRED" { return true }
        let upper = code.uppercased()
        if upper == "NOT_PAIRED" || upper == "PAIRING_REQUIRED" { return true }
        let low = message.lowercased()
        return low.contains("not paired") || low.contains("pairing required")
    }

    var isRateLimited: Bool {
        detailCode == "AUTH_RATE_LIMITED" || code.uppercased() == "RATE_LIMITED"
    }

    var isBootstrapTokenInvalid: Bool {
        if let dc = detailCode {
            if dc == "AUTH_BOOTSTRAP_TOKEN_INVALID" || dc == "BOOTSTRAP_TOKEN_INVALID" { return true }
        }
        let upper = code.uppercased()
        if upper == "AUTH_BOOTSTRAP_TOKEN_INVALID" || upper == "BOOTSTRAP_TOKEN_INVALID" { return true }
        let low = message.lowercased()
        return low.contains("bootstrap token") && (low.contains("invalid") || low.contains("expired") || low.contains("used"))
    }

    var isAuthRejection: Bool {
        if let dc = detailCode {
            if dc.hasPrefix("AUTH_") && dc != "AUTH_RATE_LIMITED" { return true }
            if dc == "OPERATOR_ACCESS_DENIED" || dc.hasPrefix("DEVICE_AUTH_") { return true }
        }
        let upper = code.uppercased()
        if upper == "UNAUTHORIZED" || upper == "AUTH_FAILED" || upper == "FORBIDDEN" { return true }
        let low = message.lowercased()
        return low.contains("unauthorized") || low.contains("invalid token") || low.contains("invalid password")
    }

    func toGatewayFailure() -> GatewayFailure {
        if isPairingRequired { return .pairingRequired(pairingRequestId) }
        if isBootstrapTokenInvalid { return .bootstrapTokenInvalid }
        if isRateLimited { return .rateLimited }
        if isAuthRejection { return .authRejected }
        return .gatewayError(message.isEmpty ? code : message)
    }

    func toRPCError() -> RPCError {
        let upper = code.uppercased()
        let isUnknownMethod = upper == "NOT_FOUND" || upper == "UNKNOWN_METHOD"
            || (upper == "INVALID_REQUEST" && message.lowercased().hasPrefix("unknown method:"))
        let numericCode: Int = if isUnknownMethod {
            -32601
        } else {
            switch upper {
            case "INVALID_REQUEST": -32602
            case "UNAUTHORIZED", "FORBIDDEN": 4001
            default: 5000
            }
        }
        let meta = OpenClawErrorMeta(
            code: code.isEmpty ? nil : code,
            detailCode: detailCode,
            retryable: retryable,
            retryAfterMs: retryAfterMs
        )
        return RPCError(code: numericCode, message: message.isEmpty ? code : message, data: details, openClaw: meta)
    }
}

nonisolated enum OpenClawInboundFrame: Sendable {
    case event(name: String, payload: JSONValue, seq: Int?)
    case response(id: String, ok: Bool, payload: JSONValue?, error: OpenClawErrorPayload?)
    case unknown
}

nonisolated enum OpenClawFrame {
    static let protocolVersion = 4
    /// Maximum acceptable clock skew (5 minutes) between a gateway `connect.challenge` timestamp and local time.
    static let maxChallengeClockSkewMs: Int64 = 5 * 60 * 1000
    /// Upper bound for untrusted JSON millisecond timestamps (`1e15` ms) so `Double -> Int64` conversion can never trap.
    static let maxSafeTimestampMs: Double = 1e15

    enum ChallengeTimestampDecision: Equatable, Sendable {
        case accept(Int64)
        case useLocalClock(Int64)
        case reject(reason: String)
    }

    /// Safely converts an untrusted JSON `Double` challenge timestamp into `Int64` milliseconds without trapping.
    static func safeChallengeTimestampMs(from value: JSONValue?) -> Int64? {
        guard case .number(let raw)? = value, raw.isFinite, raw >= 0, raw <= maxSafeTimestampMs,
              let exact = SafeInt.exact(raw) else { return nil }
        return Int64(exact)
    }

    /// Validates an untrusted `connect.challenge` `ts` field against local time.
    /// Rejects non-finite / out-of-range / wildly future-dated timestamps so the client never crashes or signs future assertions.
    static func evaluateChallengeTimestamp(_ rawValue: JSONValue?, now: Date = Date(),
                                           maxSkewMs: Int64 = maxChallengeClockSkewMs) -> ChallengeTimestampDecision {
        let nowMs = Int64(SafeInt.clamped((now.timeIntervalSince1970 * 1000).rounded(), min: 0))
        guard let rawValue, rawValue != .null else {
            return .useLocalClock(nowMs)
        }
        guard let ts = safeChallengeTimestampMs(from: rawValue) else {
            return .reject(reason: "invalid connect challenge timestamp")
        }
        if ts > nowMs + maxSkewMs {
            return .reject(reason: "connect challenge timestamp is too far in the future")
        }
        if nowMs - ts > maxSkewMs {
            return .useLocalClock(nowMs)
        }
        return .accept(ts)
    }
    static let defaultScopes = [
        "operator.read",
        "operator.write",
        "operator.approvals",
        "operator.admin",
    ]
    /// The native mobile pairing profile issued for private LAN codes and `openclaw qr --limited`.
    static let limitedScopes = ["operator.read", "operator.write", "operator.approvals", "operator.questions", "operator.talk.secrets"]
    static let defaultCaps = [
        "agent-kind",
        "approvals",
        "exec-approvals",
        "tool-events",
        "usage-refreshing",
        "skill-curator-live-inventory",
        "terminal-offset-seq",
        "terminal-session-metadata",
        "terminal-upload-path-style",
    ]

    static func encodeRequest(id: String, method: String, params: JSONValue = .object([:])) throws -> String {
        let frame = JSONValue.object([
            "type": .string("req"),
            "id": .string(id),
            "method": .string(method),
            "params": params,
        ])
        let data = try frame.encoded()
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ text: String) -> OpenClawInboundFrame {
        decode(Data(text.utf8))
    }

    static func decode(_ data: Data) -> OpenClawInboundFrame {
        guard let root = try? JSONValue.parseFast(data), let type = root["type"]?.string else {
            return .unknown
        }
        switch type {
        case "event":
            guard let name = root["event"]?.string, !name.isEmpty else { return .unknown }
            return .event(name: name, payload: root["payload"] ?? .null, seq: root["seq"]?.int)
        case "res":
            guard let id = root["id"]?.string, !id.isEmpty else { return .unknown }
            let ok = root["ok"]?.bool == true
            if ok {
                return .response(id: id, ok: true, payload: root["payload"], error: nil)
            }
            let errObj = root["error"]
            let err = OpenClawErrorPayload(
                code: errObj?["code"]?.string ?? "ERROR",
                message: errObj?["message"]?.string ?? "OpenClaw request failed",
                details: errObj?["details"],
                retryable: errObj?["retryable"]?.bool ?? false,
                retryAfterMs: errObj?["retryAfterMs"]?.int
            )
            return .response(id: id, ok: false, payload: root["payload"], error: err)
        default:
            return .unknown
        }
    }

    /// Build `connect` RPC parameters for OpenClaw Protocol v4.
    static func connectParams(credentials: OpenClawCredentials, nonce: String, challengeTs: Int64?,
                              appVersion: String, platform: String = OpenClawDeviceIdentity.defaultPlatform(),
                              deviceFamily: String = OpenClawDeviceIdentity.defaultDeviceFamily(),
                              scopes override: [String]? = nil, caps: [String] = defaultCaps) throws -> JSONValue {
        let scopes = override ?? credentials.operatorScopes ?? defaultScopes
        let identity = try OpenClawDeviceIdentity(privateKeyData: credentials.devicePrivateKey)
        let nowMs = Int64(SafeInt.clamped((Date().timeIntervalSince1970 * 1000).rounded(), min: 0))
        let signedAtMs: Int64
        if let challengeTs, challengeTs >= 0, Double(challengeTs) <= maxSafeTimestampMs {
            signedAtMs = challengeTs
        } else {
            signedAtMs = nowMs
        }

        let trimmedToken = credentials.token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBootstrapToken = credentials.bootstrapToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPassword = credentials.password?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDeviceToken = credentials.deviceToken?.trimmingCharacters(in: .whitespacesAndNewlines)

        // Matches OpenClawKit `GatewayChannel.selectConnectAuth`:
        // 1. Explicit gateway token (`auth.token`, optionally paired with `auth.deviceToken`)
        // 2. Stored `deviceToken` (when no explicit token, password, or fresh bootstrapToken)
        // 3. Single-use `bootstrapToken` from `/pair qr` or `openclaw qr` (`auth.bootstrapToken`)
        // 4. Shared `password` (`auth.password`)
        let explicitToken = trimmedToken?.isEmpty == false ? trimmedToken : nil
        let explicitBootstrapToken = trimmedBootstrapToken?.isEmpty == false ? trimmedBootstrapToken : nil
        let explicitPassword = trimmedPassword?.isEmpty == false ? trimmedPassword : nil
        let storedDeviceToken = trimmedDeviceToken?.isEmpty == false ? trimmedDeviceToken : nil

        let authToken = explicitToken ?? (explicitPassword == nil && explicitBootstrapToken == nil ? storedDeviceToken : nil)
        let authBootstrapToken = authToken == nil ? explicitBootstrapToken : nil
        let signatureToken = authToken ?? authBootstrapToken

        var authObj: [String: JSONValue] = [:]
        if let authToken {
            authObj["token"] = .string(authToken)
            if let storedDeviceToken, explicitToken != nil {
                authObj["deviceToken"] = .string(storedDeviceToken)
            }
        } else if let authBootstrapToken {
            authObj["bootstrapToken"] = .string(authBootstrapToken)
        } else if let explicitPassword {
            authObj["password"] = .string(explicitPassword)
        }

        let clientMode = "ui"
        let role = "operator"
        let device = try identity.signConnectDevice(
            clientId: credentials.clientId,
            clientMode: clientMode,
            role: role,
            scopes: scopes,
            signedAtMs: signedAtMs,
            token: signatureToken,
            nonce: nonce,
            platform: platform,
            deviceFamily: deviceFamily
        )

        var clientObj: [String: JSONValue] = [
            "id": .string(credentials.clientId),
            "displayName": .string("HQ"),
            "version": .string(appVersion.isEmpty ? "1.0.0" : appVersion),
            "platform": .string(platform),
            "mode": .string(clientMode),
        ]
        if !deviceFamily.isEmpty { clientObj["deviceFamily"] = .string(deviceFamily) }

        var params: [String: JSONValue] = [
            "minProtocol": .number(Double(protocolVersion)),
            "maxProtocol": .number(Double(protocolVersion)),
            "client": .object(clientObj),
            "caps": .array(caps.map(JSONValue.string)),
            "role": .string(role),
            "scopes": .array(scopes.map(JSONValue.string)),
            "device": device,
        ]
        if !authObj.isEmpty { params["auth"] = .object(authObj) }
        return .object(params)
    }

    /// Extract the operator device token from `hello-ok.auth`, supporting both top-level `deviceToken`
    /// and bootstrap-handoff `deviceTokens: [{ role, deviceToken, scopes }]`.
    static func extractDeviceToken(from hello: JSONValue, role: String = "operator") -> String? {
        let directRole = hello["auth"]?["role"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        if directRole == role || directRole == nil,
           let direct = hello["auth"]?["deviceToken"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !direct.isEmpty {
            return direct
        }
        if let entries = hello["auth"]?["deviceTokens"]?.array {
            for entry in entries {
                let entryRole = entry["role"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
                if entryRole == role,
                   let token = entry["deviceToken"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !token.isEmpty {
                    return token
                }
            }
        }
        return nil
    }
}

/// Plugin-registered Control UI tab descriptor advertised in `hello-ok.controlUiTabs`.
nonisolated struct OpenClawControlUITab: Sendable, Equatable, Hashable {
    var pluginId: String
    var id: String
    var slug: String
    var title: String
    var url: String?
}

/// Complete parsed snapshot of OpenClaw `hello-ok` capabilities, scopes, policy limits, and URLs.
nonisolated struct OpenClawHandshakeInfo: Sendable, Equatable {
    var serverVersion: String = ""
    var connId: String = ""
    var authMethod: String = ""
    var authRole: String = "operator"
    var grantedScopes: Set<String> = []
    var advertisedMethods: Set<String> = []
    var advertisedEvents: Set<String> = []
    var serverCapabilities: Set<String> = []
    var maxPayload: Int? = nil
    var maxAttachmentBytes: Int? = nil
    var maxImageBytes: Int? = nil
    var maxBufferedBytes: Int? = nil
    var tickIntervalMs: Int? = nil
    var controlUiUrl: String? = nil
    var pluginSurfaceUrls: [String: String] = [:]
    var controlUiTabs: [OpenClawControlUITab] = []
    var isPopulated: Bool = false

    static let empty = OpenClawHandshakeInfo()

    var isAdmin: Bool {
        grantedScopes.contains("operator.admin")
    }

    /// Exact port of OpenClaw 2026.10.2 `operatorScopeSatisfied` (`src/shared/operator-scope-compat.ts`).
    static func operatorScopeSatisfied(_ requestedScope: String, granted: Set<String>) -> Bool {
        guard requestedScope.hasPrefix("operator.") else { return false }
        if granted.contains(requestedScope) || granted.contains("operator.admin") {
            return true
        }
        if (requestedScope == "operator.read"
            || requestedScope == "operator.talk"
            || requestedScope == "operator.sessions.read"
            || requestedScope == "operator.sessions.write")
            && granted.contains("operator.write") {
            return true
        }
        if requestedScope == "operator.sessions.read"
            && (granted.contains("operator.read") || granted.contains("operator.sessions.write")) {
            return true
        }
        return false
    }

    /// Exact OpenClaw 2026.10.2 `SESSION_READ_METHODS` (`dist/session-method-scopes-base-CcbSY8lP.mjs:4-41`).
    static let sessionReadMethods: Set<String> = [
        "agent.identity.get", "agents.list", "canvas.document.preview", "models.list", "progressCard.get",
        "projects.list", "session.suggestions.list", "session.reactions.list", "sessions.groups.list",
        "sessions.list", "sessions.subscribe", "sessions.messages.subscribe", "sessions.messages.unsubscribe",
        "sessions.viewers.set", "sessions.preview", "sessions.describe", "sessions.branches.list", "sessions.get",
        "sessions.github.options", "sessions.github.status", "sessions.resolve", "sessions.search",
        "sessions.files.list", "sessions.files.get", "sessions.files.assets", "sessions.setInvolvement",
        "chat.history", "chat.startup", "chat.metadata", "chat.message.get", "session.members.list",
        "session.members.listEvidence", "themes.get", "themes.list", "users.prefs.get", "users.self",
    ]

    /// Exact OpenClaw 2026.10.2 `SESSION_WRITE_METHODS` (`dist/session-method-scopes-base-CcbSY8lP.mjs:42-60`).
    static let sessionWriteMethods: Set<String> = [
        "question.request", "question.waitAnswer", "question.resolve", "question.get", "question.list",
        "chat.send", "chat.abort", "sessions.create", "sessions.patch", "sessions.patchMany", "sessions.fork",
        "sessions.recover", "sessions.send", "sessions.steer", "sessions.abort", "sessions.goal.update",
        "sessions.goal.clear",
    ]

    /// Checks whether this connection's granted scopes satisfy `requiredScope` (exact port of OpenClaw 2026.10.2
    /// `authorizeOperatorScopesForRequiredScope`, including `operator.sessions.read` for session-read methods and
    /// `operator.sessions.write` for session-write / `question.*` methods).
    /// When the gateway omitted `auth.scopes` on an older/legacy handshake (`grantedScopes.isEmpty`), returns `true`
    /// so we don't lock out valid connections.
    func hasScope(_ requiredScope: String, method: String? = nil) -> Bool {
        guard !grantedScopes.isEmpty else { return true }
        if Self.operatorScopeSatisfied(requiredScope, granted: grantedScopes) {
            return true
        }
        if let method {
            if requiredScope == "operator.read",
               Self.sessionReadMethods.contains(method),
               Self.operatorScopeSatisfied("operator.sessions.read", granted: grantedScopes) {
                return true
            }
            if (requiredScope == "operator.write" || (requiredScope == "operator.questions" && method.hasPrefix("question."))),
               Self.sessionWriteMethods.contains(method),
               Self.operatorScopeSatisfied("operator.sessions.write", granted: grantedScopes) {
                return true
            }
        }
        return false
    }

    /// True when the gateway advertised `method` in `hello-ok.features.methods` (or handshake hasn't populated yet).
    func supportsMethod(_ method: String) -> Bool {
        guard !advertisedMethods.isEmpty else { return true }
        return advertisedMethods.contains(method)
    }

    func hasCapability(_ capability: String) -> Bool {
        serverCapabilities.contains(capability)
    }

    static func parse(from hello: JSONValue) -> OpenClawHandshakeInfo {
        let serverVersion = hello["server"]?["version"]?.string ?? ""
        let connId = hello["server"]?["connId"]?.string ?? ""
        let auth = hello["auth"]
        let authMethod = auth?["method"]?.string ?? ""
        let authRole = auth?["role"]?.string ?? "operator"

        var scopes = Set(auth?["scopes"]?.array?.compactMap(\.string) ?? [])
        if scopes.isEmpty, let tokens = auth?["deviceTokens"]?.array {
            for entry in tokens where entry["role"]?.string == authRole {
                for s in entry["scopes"]?.array?.compactMap(\.string) ?? [] {
                    scopes.insert(s)
                }
            }
        }

        let features = hello["features"]
        let methods = Set(features?["methods"]?.array?.compactMap(\.string) ?? [])
        let events = Set(features?["events"]?.array?.compactMap(\.string) ?? [])
        let caps = Set(features?["capabilities"]?.array?.compactMap(\.string) ?? [])

        let policy = hello["policy"]
        let maxPayload = policy?["maxPayload"]?.int
        let maxBufferedBytes = policy?["maxBufferedBytes"]?.int
        let tickIntervalMs = policy?["tickIntervalMs"]?.int

        let controlUiUrl = hello["controlUiUrl"]?.string
            ?? hello["server"]?["controlUiUrl"]?.string
            ?? hello["urls"]?["controlUi"]?.string

        var surfaceUrls: [String: String] = [:]
        if let rawSurfaces = hello["pluginSurfaceUrls"]?.object {
            for (k, v) in rawSurfaces {
                if let str = v.string, !str.isEmpty { surfaceUrls[k] = str }
            }
        }

        let tabs: [OpenClawControlUITab] = (hello["controlUiTabs"]?.array ?? []).compactMap { row in
            guard let pluginId = row["pluginId"]?.string ?? row["plugin"]?.string,
                  let id = row["id"]?.string else { return nil }
            return OpenClawControlUITab(
                pluginId: pluginId,
                id: id,
                slug: row["slug"]?.string ?? id,
                title: row["title"]?.string ?? row["label"]?.string ?? id,
                url: row["url"]?.string
            )
        }

        let populated = !serverVersion.isEmpty || !connId.isEmpty || !methods.isEmpty || !scopes.isEmpty
        return OpenClawHandshakeInfo(
            serverVersion: serverVersion,
            connId: connId,
            authMethod: authMethod,
            authRole: authRole,
            grantedScopes: scopes,
            advertisedMethods: methods,
            advertisedEvents: events,
            serverCapabilities: caps,
            maxPayload: maxPayload,
            maxAttachmentBytes: policy?["attachments"]?["maxBytes"]?.positiveInt,
            maxImageBytes: policy?["attachments"]?["maxImageBytes"]?.positiveInt,
            maxBufferedBytes: maxBufferedBytes,
            tickIntervalMs: tickIntervalMs,
            controlUiUrl: controlUiUrl,
            pluginSurfaceUrls: surfaceUrls,
            controlUiTabs: tabs,
            isPopulated: populated
        )
    }
}

/// Result of a verified OpenClaw handshake (used during sign-in before saving to Keychain).
nonisolated struct OpenClawHandshakeResult: Sendable {
    var serverVersion: String
    var connId: String
    var deviceToken: String?
    var methods: Set<String>
    var events: Set<String>
    var rawHello: JSONValue
    var info: OpenClawHandshakeInfo { OpenClawHandshakeInfo.parse(from: rawHello) }
}

/// Lightweight probe to detect whether an address is an OpenClaw gateway (`GET /healthz`).
nonisolated enum OpenClawProbe {
    static func isOpenClaw(base: URL, headers: [String: String] = [:], timeout: TimeInterval = 4) async -> Bool {
        guard GatewayAddress.reachable(base),
              let url = try? GatewayAddress.endpoint(base: base, path: "/healthz") else { return false }
        let transport = HTTPTransport(cookies: false, headers: headers)
        defer { transport.invalidate() }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await transport.data(for: request, pool: .bulk, ceiling: 64 << 10),
              response.statusCode == 200,
              let json = try? JSONValue.parseFast(data) else { return false }
        return json["ok"]?.bool == true && json["status"]?.string != nil
    }
}
