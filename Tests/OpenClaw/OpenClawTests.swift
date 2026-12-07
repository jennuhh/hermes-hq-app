// Unit tests for OpenClaw gateway support: Ed25519 device identity & v3 challenge signing,
// Protocol v4 framing & error classification, payload translation into HQ models, backward-compatible
// Keychain account decoding, address normalization, and optional live fixture round-trip.

import CryptoKit
import Foundation
import Testing
@testable import HermesHQNative

@Suite("OpenClaw Gateway")
struct OpenClawTests {

    // MARK: - Device identity & v3 challenge signing

    @Test("Ed25519 device id, base64url encoding, and v3 challenge signature verify cleanly")
    func deviceIdentitySigning() throws {
        let privData = OpenClawDeviceIdentity.generatePrivateKey()
        #expect(privData.count == 32)

        let id1 = try OpenClawDeviceIdentity(privateKeyData: privData)
        let id2 = try OpenClawDeviceIdentity(privateKeyData: privData)
        #expect(id1.deviceId == id2.deviceId)
        #expect(id1.deviceId.count == 64)
        #expect(!id1.publicKeyBase64URL.contains("="))
        #expect(!id1.publicKeyBase64URL.contains("+"))
        #expect(!id1.publicKeyBase64URL.contains("/"))

        let payload = id1.buildAuthPayloadV3(
            clientId: "openclaw-ios",
            clientMode: "ui",
            role: "operator",
            scopes: ["operator.read", "operator.write"],
            signedAtMs: 1_774_221_083_526,
            token: "tok-123",
            nonce: "nonce-abc",
            platform: "iOS",
            deviceFamily: "Mobile"
        )
        #expect(payload == "v3|\(id1.deviceId)|openclaw-ios|ui|operator|operator.read,operator.write|1774221083526|tok-123|nonce-abc|ios|mobile")

        let deviceObj = try id1.signConnectDevice(
            clientId: "openclaw-ios",
            clientMode: "ui",
            role: "operator",
            scopes: ["operator.read", "operator.write"],
            signedAtMs: 1_774_221_083_526,
            token: "tok-123",
            nonce: "nonce-abc",
            platform: "iOS",
            deviceFamily: "Mobile"
        )
        #expect(deviceObj["id"]?.string == id1.deviceId)
        #expect(deviceObj["publicKey"]?.string == id1.publicKeyBase64URL)
        #expect(deviceObj["nonce"]?.string == "nonce-abc")
        #expect(deviceObj["signedAt"]?.double == 1_774_221_083_526)

        // Verify signature directly using CryptoKit public key.
        let sigB64URL = try #require(deviceObj["signature"]?.string)
        var padded = sigB64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded.append("=") }
        let sigData = try #require(Data(base64Encoded: padded))
        let pubKey = try Curve25519.Signing.PublicKey(rawRepresentation: id1.publicKeyData)
        #expect(pubKey.isValidSignature(sigData, for: Data(payload.utf8)))
    }

    // MARK: - Protocol v4 framing & error classification

    @Test("OpenClaw frames encode/decode and classify pairing and auth errors")
    func framesAndErrors() throws {
        let reqText = try OpenClawFrame.encodeRequest(id: "r1", method: "agents.list", params: .object([:]))
        let reqJSON = try JSONValue.parse(Data(reqText.utf8))
        #expect(reqJSON["type"]?.string == "req")
        #expect(reqJSON["id"]?.string == "r1")
        #expect(reqJSON["method"]?.string == "agents.list")

        let ev = OpenClawFrame.decode(#"{"type":"event","event":"connect.challenge","payload":{"nonce":"n1","ts":1700000000000}}"#)
        guard case .event(let name, let payload, _) = ev else {
            Issue.record("expected event frame")
            return
        }
        #expect(name == "connect.challenge")
        #expect(payload["nonce"]?.string == "n1")

        let pairRes = OpenClawFrame.decode(#"{"type":"res","id":"c1","ok":false,"error":{"code":"NOT_PAIRED","message":"device pairing required","details":{"code":"PAIRING_REQUIRED","requestId":"req-99"}}}"#)
        guard case .response(let id, let ok, _, let err) = pairRes else {
            Issue.record("expected response frame")
            return
        }
        #expect(id == "c1")
        #expect(!ok)
        #expect(err?.isPairingRequired == true)
        #expect(err?.pairingRequestId == "req-99")
        #expect(err?.toGatewayFailure() == .pairingRequired("req-99"))

        let authErr = OpenClawErrorPayload(code: "UNAUTHORIZED", message: "bad token", details: .object(["code": .string("AUTH_TOKEN_MISMATCH")]))
        #expect(authErr.isAuthRejection)
        #expect(authErr.toGatewayFailure() == .authRejected)

        let rateErr = OpenClawErrorPayload(code: "UNAUTHORIZED", message: "slow down", details: .object(["code": .string("AUTH_RATE_LIMITED")]))
        #expect(rateErr.isRateLimited)
        #expect(rateErr.toGatewayFailure() == .rateLimited)
    }

    @Test("connectParams builds valid OpenClaw Protocol v4 payload")
    func connectParamsShape() throws {
        let creds = OpenClawCredentials(
            token: "secret-tok",
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: "openclaw-ios"
        )
        let params = try OpenClawFrame.connectParams(
            credentials: creds,
            nonce: "nonce-xyz",
            challengeTs: 1_774_000_000_000,
            appVersion: "1.0.7"
        )
        #expect(params["minProtocol"]?.int == 4)
        #expect(params["maxProtocol"]?.int == 4)
        #expect(params["role"]?.string == "operator")
        #expect(params["client"]?["id"]?.string == "openclaw-ios")
        #expect(params["client"]?["mode"]?.string == "ui")
        #expect(params["auth"]?["token"]?.string == "secret-tok")
        #expect(params["device"]?["nonce"]?.string == "nonce-xyz")
        #expect(params["caps"]?.array?.compactMap(\.string).contains("tool-events") == true)
    }

    // MARK: - Account & address compatibility

    @Test("Legacy Keychain JSON without engine decodes as Hermes; OpenClaw accounts round-trip")
    func accountBackwardCompatibility() throws {
        let legacyJSON = #"{"url":"https://example.com","username":"demo","cookies":[{"name":"sid","value":"v","domain":"example.com","path":"/","secure":true}]}"#
        let legacy = try JSONDecoder().decode(StoredAccount.self, from: Data(legacyJSON.utf8))
        #expect(legacy.resolvedEngine == .hermes)
        #expect(!legacy.isOpenClaw)
        #expect(legacy.hasSession)
        #expect(legacy.gatewayAccount?.engine == .hermes)
        #expect(legacy.gatewayAccount?.kind == .password)

        let creds = OpenClawCredentials(
            token: "demo-tok",
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: "openclaw-macos"
        )
        let oc = StoredAccount(
            url: "http://127.0.0.1:18789",
            username: StoredAccount.openClawUsername,
            label: "Local Claw",
            engine: .openclaw,
            openclaw: creds
        )
        let data = try JSONEncoder().encode(oc)
        let decoded = try JSONDecoder().decode(StoredAccount.self, from: data)
        #expect(decoded.isOpenClaw)
        #expect(decoded.hasSession)
        #expect(decoded.gatewayAccount?.kind == .openclaw)
        #expect(decoded.gatewayAccount?.engine == .openclaw)
        #expect(decoded.gatewayAccount?.isOpenClaw == true)
    }

    @Test("GatewayAddress normalizes ws/wss URLs and builds OpenClaw socket URLs")
    func addressNormalization() throws {
        let wsNorm = GatewayAddress.normalizeOpenClawTyped("ws://127.0.0.1:18789/")
        let base = try GatewayAddress.validated(wsNorm)
        #expect(base.absoluteString == "http://127.0.0.1:18789")
        let sock = try GatewayAddress.openClawSocketURL(base: base)
        #expect(sock.absoluteString == "ws://127.0.0.1:18789/")

        let wssNorm = GatewayAddress.normalizeOpenClawTyped("wss://claw.example.com:18789")
        let secureBase = try GatewayAddress.validated(wssNorm)
        let secureSock = try GatewayAddress.openClawSocketURL(base: secureBase)
        #expect(secureSock.absoluteString == "wss://claw.example.com:18789/")
    }

    // MARK: - Translation into HQ wire models

    @Test("agents.list + sessions.list translates into valid RosterSnapshot")
    func translateProfilesList() throws {
        let agents: JSONValue = [
            "defaultId": "otto",
            "mainKey": "main",
            "agents": [
                [
                    "id": "otto",
                    "name": "Otto",
                    "identity": ["name": "Otto", "theme": "Daily driver"],
                    "model": ["primary": "anthropic/claude-sonnet-4"],
                ],
                [
                    "id": "wren",
                    "name": "Wren",
                    "kind": "agent",
                ],
                [
                    "id": "sys",
                    "kind": "system",
                ],
            ],
        ]
        let sessions: JSONValue = [
            "sessions": [
                [
                    "key": "agent:otto:main",
                    "agentId": "otto",
                    "lastMessagePreview": "Ready to roll",
                    "updatedAt": 1_774_000_000_000,
                    "messageCount": 4,
                ],
            ],
        ]

        let raw = OpenClawTranslation.profilesList(agentsPayload: agents, sessionsPayload: sessions)
        let snapshot = try RosterSnapshot.decode(raw)
        #expect(snapshot.profiles.count == 2) // system agent excluded
        let otto = try #require(snapshot.profiles.first { $0.name == "otto" })
        #expect(otto.isDefault)
        #expect(otto.displayName == "Otto")
        #expect(otto.description == "Daily driver")
        #expect(otto.model == "anthropic/claude-sonnet-4")
        #expect(otto.canonicalSession?.openId == "agent:otto:main")
        #expect(otto.canonicalSession?.preview == "Ready to roll")
        #expect(otto.canonicalSession?.lastActive == 1_774_000_000)
    }

    @Test("sessions.list translates into valid SidebarPayload with recents/cron/messaging buckets")
    func translateSidebar() throws {
        let sessions: JSONValue = [
            "sessions": [
                ["key": "agent:otto:main", "agentId": "otto", "updatedAt": 1_774_000_100_000],
                ["key": "agent:otto:hq-1", "agentId": "otto", "label": "Fix Build", "updatedAt": 1_774_000_200_000],
                ["key": "agent:wren:cron:daily", "agentId": "wren", "kind": "cron", "label": "Daily", "updatedAt": 1_774_000_300_000],
                ["key": "agent:otto:tg-1", "agentId": "otto", "channel": "telegram", "label": "Telegram DM", "updatedAt": 1_774_000_400_000],
            ],
        ]
        let raw = OpenClawTranslation.sidebarPayload(sessionsPayload: sessions, defaultAgentId: "otto")
        let sidebar = try SidebarPayload.decode(raw)
        #expect(sidebar.recents.rows?.count == 2)
        #expect(sidebar.cron.rows?.count == 1)
        #expect(sidebar.messaging.rows?.count == 1)
        #expect(sidebar.recents.rows?.first(where: { $0.id == "agent:otto:main" })?.hidden == true)
        #expect(sidebar.recents.rows?.first(where: { $0.id == "agent:otto:hq-1" })?.title == "Fix Build")
    }

    @Test("chat.history translates text, thinking, toolCall, and toolResult blocks cleanly for HistoryAPI")
    func translateHistory() throws {
        let payload: JSONValue = [
            "messages": [
                ["role": "user", "content": "Run tests", "timestamp": 1_774_000_001_000],
                [
                    "role": "assistant",
                    "content": [
                        ["type": "thinking", "thinking": "Checking test suite"],
                        ["type": "toolCall", "id": "tc-1", "name": "exec", "arguments": ["command": "swift test"]],
                        ["type": "text", "text": "All tests passed."],
                    ],
                    "timestamp": 1_774_000_002_000,
                ],
                ["role": "toolResult", "toolCallId": "tc-1", "toolName": "exec", "content": "OK", "timestamp": 1_774_000_003_000],
            ],
            "hasMore": false,
        ]
        let pageJSON = OpenClawTranslation.historyPage(
            sessionKey: "agent:otto:main",
            profile: "otto",
            payload: payload,
            requestedLimit: 50,
            requestedOffset: 0
        )
        let data = try pageJSON.encoded()
        let page = try HistoryAPI.decodePage(data, request: HistoryRequest(storedSessionId: "agent:otto:main", profile: "otto", limit: 50))
        #expect(page.rows.count == 3)
        #expect(page.rows[0]["role"]?.string == "user")
        #expect(page.rows[1]["role"]?.string == "assistant")
        #expect(page.rows[1]["reasoning"]?.string == "Checking test suite")
        #expect(page.rows[1]["tool_calls"]?.array?.count == 1)
        #expect(page.rows[2]["role"]?.string == "tool")
        #expect(page.rows[2]["tool_call_id"]?.string == "tc-1")
        #expect(page.possiblyTruncated == false)
    }

    @Test("Exec approval request & decision mapping")
    func translateExecApproval() throws {
        let eventPayload: JSONValue = [
            "id": "appr-7",
            "sessionKey": "agent:otto:main",
            "request": [
                "command": "rm -rf build",
                "cwd": "/Users/me/app",
                "description": "Remove build folder",
            ],
            "expiresAtMs": 1_774_000_999_000,
        ]
        let mapped = try #require(OpenClawTranslation.pendingApprovalRow(from: eventPayload))
        #expect(mapped.sessionKey == "agent:otto:main")
        #expect(mapped.requestId == "appr-7")
        #expect(mapped.row["command"]?.string == "rm -rf build")
        #expect(mapped.row["path"]?.string == "/Users/me/app")
        #expect(mapped.row["expires_at"]?.double == 1_774_000_999)

        #expect(OpenClawTranslation.openClawApprovalDecision(from: "once") == "allow-once")
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "session") == "allow-always")
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "always") == "allow-always")
        #expect(OpenClawTranslation.openClawApprovalDecision(from: "deny") == "deny")
    }

    // MARK: - Live fixture end-to-end test (runs when HQN_OPENCLAW_PORT is set)

    @Test("Live OpenClaw fixture round-trip: handshake, roster, sidebar, history, streaming turn, and approval")
    func liveFixtureRoundTrip() async throws {
        guard let portStr = ProcessInfo.processInfo.environment["HQN_OPENCLAW_PORT"],
              let port = Int(portStr) else {
            return // skipped unless fixture is running
        }
        let token = ProcessInfo.processInfo.environment["HQN_OPENCLAW_TOKEN"] ?? "demo-token-123"
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))

        // 1. Probe detects OpenClaw
        let isOC = await OpenClawProbe.isOpenClaw(base: base)
        #expect(isOC)

        // 2. Verify handshake
        let creds = OpenClawCredentials(
            token: token,
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: "openclaw-ios"
        )
        let hello = try await OpenClawConnection.verifyHandshake(base: base, credentials: creds)
        #expect(!hello.serverVersion.isEmpty)
        #expect(hello.deviceToken != nil)

        // 3. Connect client and exercise core HQ calls
        let stored = StoredAccount(
            url: base.absoluteString,
            username: StoredAccount.openClawUsername,
            label: "Fixture Claw",
            engine: .openclaw,
            openclaw: creds
        )
        let client = OpenClawGatewayClient(stored: stored, vault: AccountVault(service: "test.openclaw.\(UUID().uuidString)", signedOutKey: "test.openclaw.signedOut.\(UUID().uuidString)"))
        defer { client.shutdown() }

        let profilesJSON = try await client.call("profiles.list", .object([:]), timeout: .seconds(10))
        let roster = try RosterSnapshot.decode(profilesJSON)
        #expect(roster.profiles.contains { $0.name == "otto" })

        let sidebarData = try await client.rest("GET", "/api/profiles/sessions/sidebar", query: [], body: nil)
        let sidebar = try SidebarPayload.decode(try JSONValue.parse(sidebarData))
        #expect((sidebar.recents.rows?.count ?? 0) >= 1)

        let historyData = try await client.rest("GET", "/api/sessions/agent%3Aotto%3Amain/messages", query: [URLQueryItem(name: "limit", value: "20")], body: nil)
        let page = try HistoryAPI.decodePage(historyData, request: HistoryRequest(storedSessionId: "agent:otto:main", limit: 20))
        #expect(page.rows.count == 3)

        // 4. Stream a turn with tool call + approval
        let stream = client.events()
        let collector = Task<[String], Never> {
            var seen: [String] = []
            for await ev in stream {
                if ev.sessionId == "agent:otto:main" {
                    seen.append(ev.type)
                    if ev.type == "approval.request" {
                        _ = try? await client.call("approval.respond", .object(["request_id": .string("appr-1"), "choice": .string("once")]), timeout: .seconds(5))
                    }
                    if ev.type == "message.complete" { break }
                }
            }
            return seen
        }

        let submitParams: JSONValue = [
            "session_id": "agent:otto:main",
            "profile": "otto",
            "text": "APPROVE_ME hello",
        ]
        _ = try await client.call("prompt.submit", submitParams, timeout: .seconds(10))

        let seenTypes = await collector.value
        #expect(seenTypes.contains("approval.request"))
        #expect(seenTypes.contains("tool.start"))
        #expect(seenTypes.contains("tool.complete"))
        #expect(seenTypes.contains("message.delta"))
        #expect(seenTypes.contains("message.complete"))
    }

    @Test("Read-only live OpenClaw gateway smoke test (runs when HQN_OPENCLAW_LIVE_PORT is set)")
    func liveReadOnlySmokeTest() async throws {
        guard let portStr = ProcessInfo.processInfo.environment["HQN_OPENCLAW_LIVE_PORT"],
              let port = Int(portStr),
              let token = ProcessInfo.processInfo.environment["HQN_OPENCLAW_LIVE_TOKEN"], !token.isEmpty else {
            return
        }
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
        #expect(await OpenClawProbe.isOpenClaw(base: base))

        let creds = OpenClawCredentials(
            token: token,
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: OpenClawDeviceIdentity.defaultClientId()
        )
        let hello = try await OpenClawConnection.verifyHandshake(base: base, credentials: creds)
        #expect(!hello.serverVersion.isEmpty)

        var savedCreds = creds
        if let dt = hello.deviceToken, !dt.isEmpty { savedCreds.deviceToken = dt }
        let stored = StoredAccount(
            url: base.absoluteString,
            username: StoredAccount.openClawUsername,
            label: "Smoke Claw",
            engine: .openclaw,
            openclaw: savedCreds
        )
        let client = OpenClawGatewayClient(
            stored: stored,
            vault: AccountVault(service: "test.openclaw.smoke.\(UUID().uuidString)",
                                signedOutKey: "test.openclaw.smoke.so.\(UUID().uuidString)")
        )
        defer { client.shutdown() }

        let profilesJSON = try await client.call("profiles.list", .object([:]), timeout: .seconds(15))
        let roster = try RosterSnapshot.decode(profilesJSON)
        #expect(!roster.profiles.isEmpty)

        let sidebarData = try await client.rest("GET", "/api/profiles/sessions/sidebar", query: [], body: nil)
        let sidebar = try SidebarPayload.decode(try JSONValue.parse(sidebarData))
        #expect(sidebar.recents.rows != nil)
    }

    @Test("Live OpenClaw challenge + v4 schema compatibility check (no secrets, runs when HQN_OPENCLAW_CHALLENGE_PORT is set)")
    func liveChallengeCompatibility() async throws {
        guard let portStr = ProcessInfo.processInfo.environment["HQN_OPENCLAW_CHALLENGE_PORT"],
              let port = Int(portStr) else {
            return
        }
        let base = try #require(URL(string: "http://127.0.0.1:\(port)"))
        #expect(await OpenClawProbe.isOpenClaw(base: base))

        // Send a deliberately invalid token: a real OpenClaw 2026.10.2 gateway must send connect.challenge,
        // accept our Protocol v4 connect schema + Ed25519 device block, and reject specifically on auth.
        let creds = OpenClawCredentials(
            token: "intentionally-invalid-probe-token",
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: OpenClawDeviceIdentity.defaultClientId()
        )
        do {
            _ = try await OpenClawConnection.verifyHandshake(base: base, credentials: creds)
            Issue.record("expected auth rejection for deliberately invalid token")
        } catch let failure as GatewayFailure {
            #expect(failure == .authRejected || failure == .rateLimited)
        }
    }
}
