// Wave 1 unit tests: error metadata without breaking Hermes LocalizedError copy (A1), OpenClawNativeRPC seam (A2),
// unknown-method -32601 mapping (A3), actor-level self-token rotation with immediate disconnect (A4),
// phased protocol caps/scopes (A5), event namespacing + terminal.data isolation + secret redaction (A6),
// hard denylist (A7), exact operatorScopeSatisfied + handshake parsing (A8), shared Wizard, ConfigPatcher, and Search/Nav.

import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
@testable import HermesHQNative

@Suite("OpenClaw Wave 1 Foundation")
struct OpenClawWave1Tests {

    // MARK: - A1 & A3: Error metadata, Hermes LocalizedError preservation, unknown-method mapping

    @Test("RPCError does NOT conform to LocalizedError so Hermes curated error copy stays intact")
    func rpcErrorNotLocalizedErrorPreservesHermesCopy() {
        let err: Error = RPCError(code: -32602, message: "invalid params: raw required", data: nil)
        #expect((err as? LocalizedError)?.errorDescription == nil)
        #expect(OpenClawErrors.message(for: err) == "invalid params: raw required")
    }

    @Test("OpenClawErrorPayload maps INVALID_REQUEST 'unknown method:' to -32601 and preserves retry hints")
    func errorPayloadUnknownMethodAndRetryMeta() {
        let raw = """
        {
          "type": "res",
          "id": "r1",
          "ok": false,
          "error": {
            "code": "INVALID_REQUEST",
            "message": "unknown method: wiki.overview",
            "retryable": true,
            "retryAfterMs": 500,
            "details": { "code": "MISSING_METHOD", "state": "compile-required" }
          }
        }
        """
        guard case .response(_, let ok, _, let payload) = OpenClawFrame.decode(raw) else {
            Issue.record("expected response frame"); return
        }
        #expect(ok == false)
        let rpc = payload!.toRPCError()
        #expect(rpc.code == -32601)
        #expect(rpc.openClaw?.code == "INVALID_REQUEST")
        #expect(rpc.openClaw?.detailCode == "MISSING_METHOD")
        #expect(rpc.openClaw?.retryable == true)
        #expect(rpc.openClaw?.retryAfterMs == 500)
        #expect(rpc.data?["state"]?.string == "compile-required")
        #expect(OpenClawErrors.isUnknownMethod(rpc) == true)
        #expect(OpenClawErrors.retryAfterMs(for: rpc) == 500)

        let normalInvalid = OpenClawErrorPayload(code: "INVALID_REQUEST", message: "missing field foo", details: .object(["code": .string("MISSING_SCOPE")]))
        let invalidRPC = normalInvalid.toRPCError()
        #expect(invalidRPC.code == -32602)
        #expect(OpenClawErrors.isUnknownMethod(invalidRPC) == false)
        #expect(OpenClawErrors.isMissingScope(invalidRPC) == true)

        // CLIENT_BLOCKED and NOT_FOUND must NOT be misclassified as unknown methods
        let blocked = RPCError(code: -32601, message: "blocked", data: nil, openClaw: OpenClawErrorMeta(code: "CLIENT_BLOCKED"))
        let notFound = OpenClawErrorPayload(code: "NOT_FOUND", message: "job missing", details: nil).toRPCError()
        #expect(OpenClawErrors.isUnknownMethod(blocked) == false)
        #expect(OpenClawErrors.isUnknownMethod(notFound) == false)
    }

    // MARK: - A5: Scopes & Wave 1 Caps unchanged

    @Test("Scopes remain unchanged and protocol caps track shipped waves")
    func scopesAndCapsUnchangedInWave1() {
        #expect(OpenClawFrame.defaultScopes == ["operator.read", "operator.write", "operator.approvals", "operator.admin"])
        #expect(OpenClawFrame.defaultCaps == [
            "agent-kind", "approvals", "exec-approvals", "tool-events",
            "usage-refreshing", "skill-curator-live-inventory",
            "terminal-offset-seq", "terminal-session-metadata", "terminal-upload-path-style",
        ])
    }

    // MARK: - A6: Secret redaction, event namespacing, terminal.data isolation

    @Test("OpenClawSafetyPolicy.redact scrubs all sensitive keys recursively")
    func recursiveSecretRedaction() {
        let input: JSONValue = .object([
            "ok": .bool(true),
            "vncPassword": .string("s3cr3t"),
            "nested": .object([
                "deviceToken": .string("dt-abc"),
                "accessToken": .string("at-1"),
                "refresh_token": .string("rt-2"),
                "viewTicket": .string("vt-xyz"),
                "apiKey": .string("sk-demo"),
                "api_key": .string("sk-snake"),
                "clientSecret": .string("cs-1"),
                "privateKey": .string("pk-1"),
                "authorization": .string("Bearer abc"),
                "cookie": .string("sid=1"),
                "credentials": .object(["u": .string("a")]),
                "bootstrapToken": .string("bt-123"),
                "setupCode": .string("qr-456"),
                "secret": .string("shh"),
                "password": .string("pw"),
                "token": .string("tok"),
                "inputTokens": .number(42),
                "totalTokens": .number(99),
                "safe": .string("visible"),
            ]),
            "list": .array([.object(["TOKEN": .string("upper"), "label": .string("ok")])]),
        ])
        let out = OpenClawSafetyPolicy.redact(input)
        #expect(out["ok"]?.bool == true)
        #expect(out["vncPassword"]?.string == "[REDACTED]")
        #expect(out["nested"]?["deviceToken"]?.string == "[REDACTED]")
        #expect(out["nested"]?["accessToken"]?.string == "[REDACTED]")
        #expect(out["nested"]?["refresh_token"]?.string == "[REDACTED]")
        #expect(out["nested"]?["viewTicket"]?.string == "[REDACTED]")
        #expect(out["nested"]?["apiKey"]?.string == "[REDACTED]")
        #expect(out["nested"]?["api_key"]?.string == "[REDACTED]")
        #expect(out["nested"]?["clientSecret"]?.string == "[REDACTED]")
        #expect(out["nested"]?["privateKey"]?.string == "[REDACTED]")
        #expect(out["nested"]?["authorization"]?.string == "[REDACTED]")
        #expect(out["nested"]?["cookie"]?.string == "[REDACTED]")
        #expect(out["nested"]?["credentials"]?.string == "[REDACTED]")
        #expect(out["nested"]?["bootstrapToken"]?.string == "[REDACTED]")
        #expect(out["nested"]?["setupCode"]?.string == "[REDACTED]")
        #expect(out["nested"]?["secret"]?.string == "[REDACTED]")
        #expect(out["nested"]?["password"]?.string == "[REDACTED]")
        #expect(out["nested"]?["token"]?.string == "[REDACTED]")
        #expect(out["nested"]?["inputTokens"]?.int == 42)
        #expect(out["nested"]?["totalTokens"]?.int == 99)
        #expect(out["nested"]?["safe"]?.string == "visible")
        #expect(out["list"]?.array?.first?["TOKEN"]?.string == "[REDACTED]")
        #expect(out["list"]?.array?.first?["label"]?.string == "ok")
    }

    @Test("terminal.data never enters recentEvents and skills.changed is namespaced")
    func terminalDataIsolationAndNamespacedEvents() async {
        let fake = FakeOpenClawNativeClient()
        let termStream = fake.terminalDataStream()
        let gwStream = fake.events()

        fake.emitOpenClawEvent(name: "terminal.data", payload: .object([
            "sessionId": .string("term-1"),
            "data": .string("hello 🚀"),
            "seq": .number(42),
        ]))
        fake.emitOpenClawEvent(name: "skills.changed", payload: .object(["token": .string("leak-me"), "skill": .string("demo")]))

        // terminal.data must NOT appear in recentEvents
        let recent = fake.openClawRecentEvents()
        #expect(recent.count == 1)
        #expect(recent.first?["event"]?.string == "skills.changed")
        #expect(recent.first?["payload"]?["token"]?.string == "[REDACTED]")

        var termIter = termStream.makeAsyncIterator()
        let chunk = await termIter.next()
        #expect(chunk?.sessionId == "term-1")
        #expect(chunk?.data == "hello 🚀")
        #expect(chunk?.seq == 42)
        #expect(chunk?.utf16Length == "hello 🚀".utf16.count) // emoji is 2 UTF-16 code units

        var gwIter = gwStream.makeAsyncIterator()
        let ev = await gwIter.next()
        #expect(ev?.type == "openclaw.event.skills.changed") // never bare "skills.changed"
        #expect(ev?.payload["token"]?.string == "[REDACTED]")
        fake.shutdown()
    }

    // MARK: - A7: Hard denylist

    @Test("Hard denylist blocks stop, suspend, push.web.*, and forced worker destroy while permitting plain destroy")
    func hardDenylistEnforcement() async throws {
        let fake = FakeOpenClawNativeClient()

        for (method, params) in [
            ("gateway.stop.request", JSONValue.object([:])),
            ("gateway.suspend.prepare", JSONValue.object([:])),
            ("gateway.suspend.handoff", JSONValue.object([:])),
            ("push.web.subscribe", JSONValue.object([:])),
            ("environments.destroy", JSONValue.object(["environmentId": .string("w-1"), "force": .bool(true)])),
        ] {
            do {
                _ = try await fake.openClawNativeRequest(method, params: params)
                Issue.record("Expected \(method) to be blocked")
            } catch let rpc as RPCError {
                #expect(rpc.code == -32601)
                #expect(rpc.openClaw?.code == "CLIENT_BLOCKED")
            }
            do {
                _ = try await fake.call(method, params, timeout: .seconds(5))
                Issue.record("Expected call(\(method)) to also be blocked")
            } catch let rpc as RPCError {
                #expect(rpc.openClaw?.code == "CLIENT_BLOCKED")
            }
        }

        // Plain non-forced destroy IS allowed
        let res = try await fake.openClawNativeRequest("environments.destroy", params: .object(["environmentId": .string("w-1")]))
        #expect(res["ok"]?.bool == true)
    }

    // MARK: - A8: Handshake info & exact operatorScopeSatisfied truth table

    @Test("OpenClawHandshakeInfo parses full hello-ok metadata and matches server operatorScopeSatisfied table")
    func handshakeParsingAndScopeRules() {
        let hello: JSONValue = .object([
            "server": .object(["version": .string("2026.10.2"), "connId": .string("c-99")]),
            "auth": .object([
                "method": .string("token"),
                "role": .string("operator"),
                "scopes": .array([.string("operator.write")]),
            ]),
            "features": .object([
                "methods": .array([.string("config.get"), .string("question.list")]),
                "events": .array([.string("presence")]),
                "capabilities": .array([.string("worktrees-remove-owner")]),
            ]),
            "policy": .object([
                "maxPayload": .number(16_777_216),
                "maxBufferedBytes": .number(67_108_864),
                "tickIntervalMs": .number(15_000),
            ]),
            "controlUiUrl": .string("https://gateway.example.com"),
            "pluginSurfaceUrls": .object(["workboard": .string("https://gateway.example.com/plugin/workboard")]),
            "controlUiTabs": .array([
                .object(["pluginId": .string("workboard"), "id": .string("workboard"), "slug": .string("workboard"), "title": .string("Workboard")]),
            ]),
        ])
        let info = OpenClawHandshakeInfo.parse(from: hello)
        #expect(info.isPopulated == true)
        #expect(info.serverVersion == "2026.10.2")
        #expect(info.connId == "c-99")
        #expect(info.authMethod == "token")
        #expect(info.maxPayload == 16_777_216)
        #expect(info.tickIntervalMs == 15_000)
        #expect(info.controlUiUrl == "https://gateway.example.com")
        #expect(info.pluginSurfaceUrls["workboard"] == "https://gateway.example.com/plugin/workboard")
        #expect(info.controlUiTabs.count == 1)
        #expect(info.hasCapability("worktrees-remove-owner") == true)
        #expect(info.supportsMethod("config.get") == true)
        #expect(info.supportsMethod("wiki.overview") == false)

        // Exact server scope implication table
        #expect(info.isAdmin == false)
        #expect(info.hasScope("operator.write") == true)
        #expect(info.hasScope("operator.read") == true)
        #expect(info.hasScope("operator.talk") == true)
        #expect(info.hasScope("operator.sessions.read") == true)
        #expect(info.hasScope("operator.sessions.write") == true)
        #expect(info.hasScope("operator.questions", method: "question.list") == true)
        #expect(info.hasScope("operator.admin") == false)
        #expect(info.hasScope("operator.approvals") == false)

        // Read-only operator
        let readOnly = OpenClawHandshakeInfo(grantedScopes: ["operator.read"], isPopulated: true)
        #expect(readOnly.hasScope("operator.read") == true)
        #expect(readOnly.hasScope("operator.sessions.read") == true)
        #expect(readOnly.hasScope("operator.talk") == false)
        #expect(readOnly.hasScope("operator.write") == false)
        #expect(readOnly.hasScope("operator.questions", method: "question.list") == false)

        // Sessions-write operator covers sessions.read, session-scoped reads/writes, and question.*
        let sessWrite = OpenClawHandshakeInfo(grantedScopes: ["operator.sessions.write"], isPopulated: true)
        #expect(sessWrite.hasScope("operator.sessions.read") == true)
        #expect(sessWrite.hasScope("operator.read", method: "sessions.list") == true)
        #expect(sessWrite.hasScope("operator.write", method: "sessions.patch") == true)
        #expect(sessWrite.hasScope("operator.write", method: "config.patch") == false)
        #expect(sessWrite.hasScope("operator.questions", method: "question.resolve") == true)
        #expect(sessWrite.hasScope("operator.admin") == false)

        // Sessions-read operator covers session-read methods only
        let sessRead = OpenClawHandshakeInfo(grantedScopes: ["operator.sessions.read"], isPopulated: true)
        #expect(sessRead.hasScope("operator.read", method: "sessions.list") == true)
        #expect(sessRead.hasScope("operator.read", method: "config.get") == false)
        #expect(sessRead.hasScope("operator.write", method: "sessions.patch") == false)

        // Admin covers every operator.* scope
        let admin = OpenClawHandshakeInfo(grantedScopes: ["operator.admin"], isPopulated: true)
        #expect(admin.hasScope("operator.approvals") == true)
        #expect(admin.hasScope("operator.questions") == true)
        #expect(admin.hasScope("operator.pairing") == true)
        #expect(admin.hasScope("node.exec") == false) // non-operator prefix rejected
    }

    // MARK: - ConfigPatcher

    @Test("OpenClawConfigPatcher reads sourceConfig ?? resolved ?? config and caps replacePaths")
    func configPatcherPrecedenceAndValidation() async throws {
        let fake = FakeOpenClawNativeClient()
        let rawCfg: JSONValue = .object([
            "hash": .string("h-1"),
            "parsed": .object(["k": .string("from-parsed")]),
            "config": .object(["k": .string("from-config")]),
            "resolved": .object(["k": .string("from-resolved")]),
            "sourceConfig": .object(["k": .string("from-source")]),
        ])
        #expect(OpenClawConfigPatcher.effectiveConfig(from: rawCfg)["k"]?.string == "from-source")
        #expect(OpenClawConfigPatcher.effectiveConfig(from: .object(["resolved": .object(["k": .string("r")]), "config": .object(["k": .string("c")])]))["k"]?.string == "r")
        #expect(OpenClawConfigPatcher.effectiveConfig(from: .object(["config": .object(["k": .string("c")])]))["k"]?.string == "c")

        fake.on("config.get") { _, _ in rawCfg }
        fake.on("config.patch") { params, _ in
            #expect(params["baseHash"]?.string == "h-1")
            #expect(params["raw"]?.string?.contains("null") == true)
            return .object(["ok": .bool(true)])
        }

        _ = try await OpenClawConfigPatcher.patch(
            client: fake,
            patchObject: .object(["tools": .object(["enabled": .null])]),
            note: "reset"
        )

        // > 256 replacePaths rejected before sending
        let tooMany = (0..<257).map { "a.\($0)" }
        do {
            _ = try await OpenClawConfigPatcher.patch(client: fake, patchObject: .object([:]), baseHash: "h-1", replacePaths: tooMany)
            Issue.record("Expected >256 replacePaths to throw")
        } catch let rpc as RPCError {
            #expect(rpc.code == -32602)
        }

        // Disconnect verification: hash changed by ANOTHER client without our patch applied must NOT report success
        #expect(OpenClawConfigPatcher.patchMatches(
            expectedPatch: .object(["tools": .object(["enabled": .bool(true), "oldKey": .null])]),
            in: .object(["tools": .object(["enabled": .bool(true)])])
        ) == true)
        #expect(OpenClawConfigPatcher.patchMatches(
            expectedPatch: .object(["tools": .object(["enabled": .bool(true)])]),
            in: .object(["tools": .object(["enabled": .bool(false)])])
        ) == false)
        #expect(OpenClawConfigPatcher.patchMatches(
            expectedPatch: .object(["tools": .object(["oldKey": .null])]),
            in: .object(["tools": .object(["oldKey": .string("still-here")])])
        ) == false)
    }

    // MARK: - Shared Wizard

    @Test("OpenClawWizardModel auto-polls gateway steps via wizard.next (never wizard.status), preserves drafts, and sends closeInput: true on cancel")
    @MainActor
    func sharedWizardLifecycle() async throws {
        let fake = FakeOpenClawNativeClient()
        let nextCount = Locked(0)

        fake.on("wizard.start") { _, _ in
            .object([
                "sessionId": .string("wiz-1"),
                "done": .bool(false),
                "step": .object([
                    "id": .string("step-select"),
                    "type": .string("select"),
                    "title": .string("Pick Provider"),
                    "initialValue": .string("b"),
                    "options": .array([
                        .object(["label": .string("Alpha"), "value": .string("a")]),
                        .object(["label": .string("Beta"), "value": .string("b")]),
                    ]),
                ]),
            ])
        }

        fake.on("wizard.next") { params, _ in
            let n = nextCount.mutate { v -> Int in v += 1; return v }
            if n == 1 {
                // Return a gateway-owned progress step
                #expect(params["answer"]?["value"]?.string == "b")
                return .object([
                    "sessionId": .string("wiz-1"),
                    "done": .bool(false),
                    "step": .object([
                        "id": .string("step-oauth"),
                        "type": .string("progress"),
                        "executor": .string("gateway"),
                        "title": .string("Authorizing"),
                        "externalUrl": .string("https://auth.example.com/start"),
                    ]),
                ])
            }
            // Auto-polled gateway step: MUST have NO `answer` key!
            #expect(params["answer"] == nil)
            if n == 2 {
                // Simulate >180s poll timeout; wizard must automatically keep polling instead of dead-ending!
                throw RPCError(code: RPCError.timeoutCode, message: "request timed out", data: nil)
            }
            return .object([
                "sessionId": .string("wiz-1"),
                "done": .bool(true),
                "status": .string("error"),
                "error": .string("Token rejected"),
            ])
        }

        let model = OpenClawWizardModel(client: fake, flow: "setup")
        await model.start()
        #expect(model.selectedOptionId == "1:b") // honors initialValue with unique index-prefixed id
        // Duplicate option values must get unique ForEach IDs
        let dupModel = OpenClawWizardModel(client: fake, flow: "setup")
        dupModel.applyResult(.object([
            "sessionId": .string("wiz-dup"),
            "done": .bool(false),
            "step": .object([
                "id": .string("s-dup"),
                "type": .string("select"),
                "title": .string("Dup"),
                "options": .array([
                    .object(["label": .string("First"), "value": .string("same")]),
                    .object(["label": .string("Second"), "value": .string("same")]),
                ]),
            ]),
        ]))
        #expect(Set((dupModel.step?.options ?? []).map(\.id)).count == 2)

        await model.submit()
        // Wait briefly for auto-poll task to complete
        for _ in 0..<40 where !model.done {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.done == true)
        #expect(model.isFinishedWithError == true)
        #expect(model.isFinishedWithSuccess == false)
        #expect(model.summaryMessage == "Token rejected")
        #expect(!fake.recordedCalls.contains(where: { $0.method == "wizard.status" }))

        // Verify cancel sends closeInput: true
        let fake2 = FakeOpenClawNativeClient()
        fake2.on("wizard.start") { _, _ in
            .object([
                "sessionId": .string("wiz-2"),
                "done": .bool(false),
                "step": .object(["id": .string("s1"), "type": .string("text"), "title": .string("Key"), "sensitive": .bool(true)]),
            ])
        }
        let model2 = OpenClawWizardModel(client: fake2, flow: "channels")
        await model2.start()
        model2.textDraft = "draft-kept"
        // Re-deliver same step id -> draft must be preserved
        model2.applyResult(.object([
            "sessionId": .string("wiz-2"),
            "done": .bool(false),
            "error": .string("Too short"),
            "step": .object(["id": .string("s1"), "type": .string("text"), "title": .string("Key"), "sensitive": .bool(true)]),
        ]))
        #expect(model2.textDraft == "draft-kept")

        await model2.cancel()
        let cancelCall = try #require(fake2.recordedCalls.last(where: { $0.method == "wizard.cancel" }))
        #expect(cancelCall.params["sessionId"]?.string == "wiz-2")
        #expect(cancelCall.params["closeInput"]?.bool == true)
    }

    // MARK: - Search & TabOrder

    @Test("OpenClaw SettingsSearch, MoreSearch keywords, and TabOrder fallbacks cover all OpenClaw pages")
    func searchAndTabOrderCoverage() {
        #expect(!SettingsSearch.results("dreaming", in: SettingsSearch.openClawPages).isEmpty)
        #expect(!SettingsSearch.results("workboard", in: SettingsSearch.openClawPages).isEmpty)
        #expect(!SettingsSearch.results("secrets", in: SettingsSearch.openClawPages).isEmpty)
        #expect(!SettingsSearch.results("soul", in: SettingsSearch.openClawPages).isEmpty)
        #expect(SettingsSearch.isAvailableOnOpenClaw(SettingsSearch.openClawPages[0]) == true)

        #expect(MoreSearch.pageKeywords["files"]?.contains("soul") == true)
        #expect(MoreSearch.pageKeywords["openclaw-dreaming"]?.contains("dream diary") == true)
        #expect(MoreSearch.pageKeywords["openclaw-workboard"]?.contains("kanban") == true)
        #expect(TabOrderPage.fallback("openclaw-dreaming").title == "Dreaming")
        #expect(TabOrderPage.fallback("openclaw-workboard").title == "Workboard")
    }

    // MARK: - A4: Self-token rotation updates actor credentials before disconnect so reconnect uses new token

    @Test("Self operator device.token.rotate updates live credentials before socket closes and ignores non-operator role")
    func selfTokenRotationSurvivesImmediateDisconnect() async throws {
        // Minimal in-process loopback WebSocket server verifying:
        // 1) Initial connect uses "tok-old"
        // 2) Non-operator rotate ("role":"node") does NOT overwrite operator token
        // 3) Operator in-band rotate returns "tok-new" and IMMEDIATELY closes the socket
        // 4) Reconnect authenticates with "tok-new"
        let server = try LoopbackRotateWSServer()
        defer { server.stop() }

        let persistedTokens = Locked<[String]>([])
        let readyCount = Locked(0)
        let creds = OpenClawCredentials(
            token: nil,
            bootstrapToken: "bt-stale",
            password: nil,
            deviceToken: "tok-old",
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: "openclaw-ios"
        )
        let conn = OpenClawConnection(
            base: URL(string: "http://127.0.0.1:\(server.port)")!,
            credentials: creds,
            timing: OpenClawConnection.Timing(handshakeTimeout: .seconds(5), pingInterval: .seconds(60), maxReconnectSeconds: 1, baseReconnectSeconds: 0.15, backgroundGrace: 60),
            callbacks: OpenClawConnection.Callbacks(
                onReady: { _ in readyCount.mutate { $0 += 1 } },
                onEvent: { _, _, _ in },
                onState: { _ in },
                onFailure: { _ in },
                onRetryDue: { _ in },
                onDeviceToken: { tok in persistedTokens.mutate { $0.append(tok) } }
            )
        )
        defer { Task { await conn.shutdown() } }
        await conn.start()

        // Wait for first ready
        for _ in 0..<60 where readyCount.value < 1 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(readyCount.value >= 1)
        #expect(server.seenAuthTokens.first == "bootstrap:bt-stale")

        let selfDeviceId = try OpenClawDeviceIdentity(privateKeyData: creds.devicePrivateKey).deviceId

        // 1. Rotate non-operator (node) token -> must NOT persist or overwrite operator token
        _ = try await conn.request("device.token.rotate", params: JSONValue.object(["deviceId": .string(selfDeviceId), "role": .string("node")]), timeout: .seconds(5))
        #expect(persistedTokens.value.isEmpty)

        // 2. Rotate self operator token -> server sends reply and immediately closes socket
        let res = try await conn.request("device.token.rotate", params: JSONValue.object(["deviceId": .string(selfDeviceId), "role": .string("operator")]), timeout: .seconds(5))
        #expect(res["token"]?.string == "tok-new")
        #expect(persistedTokens.value == ["tok-new"])

        // 3. Wait for automatic reconnect and confirm it cleared bootstrapToken and authenticates with "tok-new"
        for _ in 0..<80 where readyCount.value < 2 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(readyCount.value >= 2)
        #expect(server.seenAuthTokens.contains("token:tok-new"))
    }
}

/// Tiny loopback RFC6455 server for testing A4 self-token rotation + immediate disconnect in-process.
private nonisolated final class LoopbackRotateWSServer: @unchecked Sendable {
    var port: UInt16 = 0
    private let listener: NWListener
    private let queue = DispatchQueue(label: "openclaw.test.rotate")
    private let tokensLock = Mutex<[String]>([])
    private var connections: [NWConnection] = []

    var seenAuthTokens: [String] { tokensLock.withLock { $0 } }

    init() throws {
        let params = NWParameters.tcp
        listener = try NWListener(using: params, on: .any)
        let readySem = DispatchSemaphore(value: 0)
        let boundPort = Locked<UInt16>(0)
        listener.stateUpdateHandler = { [weak listener] state in
            if case .ready = state {
                boundPort.set(listener?.port?.rawValue ?? 0)
                readySem.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 5)
        self.port = boundPort.value
        if boundPort.value == 0 { throw GatewayFailure.offline }
    }

    func stop() {
        listener.cancel()
        queue.sync {
            connections.forEach { $0.cancel() }
            connections.removeAll()
        }
    }

    private func handle(_ conn: NWConnection) {
        connections.append(conn)
        conn.start(queue: queue)
        receiveHTTP(conn, buffer: Data())
    }

    private func receiveHTTP(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self, let data, error == nil else { conn.cancel(); return }
            var buf = buffer + data
            guard let range = buf.range(of: Data("\r\n\r\n".utf8)) else {
                if !isComplete { self.receiveHTTP(conn, buffer: buf) }
                return
            }
            let head = String(decoding: buf[..<range.lowerBound], as: UTF8.self)
            var wsKey = ""
            for line in head.split(separator: "\r\n") {
                if line.lowercased().hasPrefix("sec-websocket-key:") {
                    wsKey = line.split(separator: ":", maxSplits: 1)[1].trimmingCharacters(in: .whitespaces)
                }
            }
            let accept = Data(Insecure.SHA1.hash(data: Data((wsKey + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            let resp = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in
                self.sendWS(conn, text: #"{"type":"event","event":"connect.challenge","payload":{"nonce":"n-1","ts":1770000000000}}"#)
                buf.removeSubrange(..<range.upperBound)
                self.receiveWS(conn, buffer: buf)
            })
        }
    }

    private func receiveWS(_ conn: NWConnection, buffer: Data) {
        var buf = buffer
        while let (opcode, payload, consumed) = decodeFrame(buf) {
            buf.removeFirst(consumed)
            if opcode == 0x8 { conn.cancel(); return }
            if opcode == 0x1, let root = try? JSONValue.parseFast(payload), root["type"]?.string == "req" {
                let id = root["id"]?.string ?? ""
                let method = root["method"]?.string ?? ""
                let params = root["params"] ?? .object([:])
                if method == "connect" {
                    let entry: String
                    if let tok = params["auth"]?["token"]?.string, !tok.isEmpty {
                        entry = "token:\(tok)"
                    } else if let bt = params["auth"]?["bootstrapToken"]?.string, !bt.isEmpty {
                        entry = "bootstrap:\(bt)"
                    } else {
                        entry = "none"
                    }
                    tokensLock.withLock { $0.append(entry) }
                    let reply = #"{"type":"res","id":"\#(id)","ok":true,"payload":{"type":"hello-ok","protocol":4,"server":{"version":"2026.10.2","connId":"c1"},"features":{"methods":["device.token.rotate"],"events":[]},"auth":{"method":"token","role":"operator","scopes":["operator.admin"]}}}"#
                    sendWS(conn, text: reply)
                } else if method == "device.token.rotate" {
                    let role = params["role"]?.string ?? "operator"
                    if role == "node" {
                        let reply = #"{"type":"res","id":"\#(id)","ok":true,"payload":{"token":"node-tok","role":"node","tokenDelivery":"in-band"}}"#
                        sendWS(conn, text: reply)
                    } else {
                        let reply = #"{"type":"res","id":"\#(id)","ok":true,"payload":{"token":"tok-new","role":"operator","tokenDelivery":"in-band"}}"#
                        sendWS(conn, text: reply) {
                            // Immediately drop socket after self-rotation reply (matching real OpenClaw server!)
                            conn.cancel()
                        }
                        return
                    }
                }
            }
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self, let data, error == nil, !isComplete else { conn.cancel(); return }
            self.receiveWS(conn, buffer: buf + data)
        }
    }

    private func decodeFrame(_ data: Data) -> (UInt8, Data, Int)? {
        guard data.count >= 2 else { return nil }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let opcode = b0 & 0x0F
        let masked = (b1 & 0x80) != 0
        var len = Int(b1 & 0x7F)
        var offset = 2
        if len == 126 {
            guard data.count >= 4 else { return nil }
            len = (Int(data[data.startIndex + 2]) << 8) | Int(data[data.startIndex + 3])
            offset = 4
        } else if len == 127 {
            guard data.count >= 10 else { return nil }
            var acc: UInt64 = 0
            for i in 0..<8 { acc = (acc << 8) | UInt64(data[data.startIndex + 2 + i]) }
            len = Int(acc)
            offset = 10
        }
        let maskLen = masked ? 4 : 0
        guard data.count >= offset + maskLen + len else { return nil }
        var payload = Data(data[(data.startIndex + offset + maskLen)..<(data.startIndex + offset + maskLen + len)])
        if masked {
            let maskStart = data.startIndex + offset
            for i in 0..<payload.count {
                payload[i] ^= data[maskStart + (i % 4)]
            }
        }
        return (opcode, payload, offset + maskLen + len)
    }

    private func sendWS(_ conn: NWConnection, text: String, completion: (@Sendable () -> Void)? = nil) {
        let bytes = Data(text.utf8)
        var frame = Data([0x81])
        if bytes.count < 126 {
            frame.append(UInt8(bytes.count))
        } else {
            frame.append(126)
            frame.append(UInt8((bytes.count >> 8) & 0xFF))
            frame.append(UInt8(bytes.count & 0xFF))
        }
        frame.append(bytes)
        conn.send(content: frame, completion: .contentProcessed { _ in completion?() })
    }
}
