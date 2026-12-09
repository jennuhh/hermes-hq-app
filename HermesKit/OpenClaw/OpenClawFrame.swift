// OpenClaw Gateway Protocol v4 wire framing, connect-error classification, and lightweight server probe.

import Foundation

nonisolated struct OpenClawErrorPayload: Sendable, Hashable {
    var code: String
    var message: String
    var details: JSONValue?

    var detailCode: String? { details?["code"]?.string }

    var pairingRequestId: String? {
        details?["requestId"]?.string ?? details?["pairingRequestId"]?.string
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
        let numericCode: Int = switch code.uppercased() {
        case "INVALID_REQUEST": -32602
        case "NOT_FOUND", "UNKNOWN_METHOD": -32601
        case "UNAUTHORIZED", "FORBIDDEN": 4001
        default: 5000
        }
        return RPCError(code: numericCode, message: message.isEmpty ? code : message, data: details)
    }
}

nonisolated enum OpenClawInboundFrame: Sendable {
    case event(name: String, payload: JSONValue, seq: Int?)
    case response(id: String, ok: Bool, payload: JSONValue?, error: OpenClawErrorPayload?)
    case unknown
}

nonisolated enum OpenClawFrame {
    static let protocolVersion = 4
    static let defaultScopes = [
        "operator.read",
        "operator.write",
        "operator.approvals",
        "operator.admin",
    ]
    static let defaultCaps = [
        "agent-kind",
        "approvals",
        "exec-approvals",
        "tool-events",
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
                details: errObj?["details"]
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
                              scopes: [String] = defaultScopes, caps: [String] = defaultCaps) throws -> JSONValue {
        let identity = try OpenClawDeviceIdentity(privateKeyData: credentials.devicePrivateKey)
        let signedAtMs = challengeTs ?? Int64((Date().timeIntervalSince1970 * 1000).rounded())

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
            "displayName": .string("Hermes HQ"),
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
        if let direct = hello["auth"]?["deviceToken"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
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

/// Result of a verified OpenClaw handshake (used during sign-in before saving to Keychain).
nonisolated struct OpenClawHandshakeResult: Sendable {
    var serverVersion: String
    var connId: String
    var deviceToken: String?
    var methods: Set<String>
    var events: Set<String>
    var rawHello: JSONValue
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
