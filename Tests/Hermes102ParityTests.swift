// Hermes Agent v1.0.2 parity + stress tests across HermesKit & App (iOS & Mac Catalyst):
// Covers every v1.0.2 item from docs/hermes-upstream-parity.md:
//   1. Backend update channel selection (`POST /api/hermes/update/channel`, `channel_selectable`, `branch`,
//      404/405 unsupported handling, and check-generation fencing against out-of-order `check()` replies).
//   2. Plugin install capability inspection & consent (`PluginCapabilityDisclosure`, `PluginCapabilityConsent`,
//      `plugins.manage` `inspect` / `inspect_catalog` / `inspected_sha` / `capability_consent`, pre-v1.0.2 nil omission,
//      and RPC -32601 / 4000 graceful fallback).
//   3. Session `approval_mode` & `terminal_backend` live info (`LiveChatSession.applyModelInfo`).
//   4. MCP `ConnectionOperationTarget` diff, disable & remove cards (`ConnectionTargetAction.{disable,remove}`,
//      `ConnectionTargetLaunch.previous_target`, `tool_count`, `tools_listing`, `server_instructions`, `update`,
//      `disabled`, `removed`, and sparse broadcast preservation).
//   5. Multiplexed per-profile skins (`GatewayReadyPayload.{skin_profile,profile_skins}`, `SkinPayload.profile`,
//      eviction of siblings reverted to stock on reconnect).
//   6. Connection-level presence gating (`ClientCapabilitiesResult.{client_activity_connection,device_bridge_profiles,
//      device_bridge_connections}`, `ClientActivityReport.requiresConnectionPresence`).
//   7. Unfinished profile delete notices (`GET /api/profiles` `unfinished_deletes`).

import Foundation
import Testing
@testable import HermesHQNative

// MARK: - Helpers

private nonisolated final class V102FakeClient: GatewayClient, @unchecked Sendable {
    let account = GatewayAccount(id: "parity-102", baseURL: URL(string: "https://example.com")!, kind: .password, username: "demo", label: "Demo")
    private let lock = NSLock()
    private let eventHub = Broadcast<GatewayEvent>()

    var rpcHandler: (@Sendable (String, JSONValue) async throws -> JSONValue)?
    var restHandler: (@Sendable (String, String, [URLQueryItem], Data?) async throws -> Data)?
    var rpcCalls: [(method: String, params: JSONValue)] = []
    var restCalls: [(method: String, path: String, query: [URLQueryItem], body: Data?)] = []

    func recordedRPCs() -> [(method: String, params: JSONValue)] { lock.withLock { rpcCalls } }
    func recordedRESTs() -> [(method: String, path: String, query: [URLQueryItem], body: Data?)] { lock.withLock { restCalls } }
    func emit(_ event: GatewayEvent) { eventHub.yield(event) }

    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        let handler: (@Sendable (String, String, [URLQueryItem], Data?) async throws -> Data)? = lock.withLock {
            restCalls.append((method, path, query, body))
            return restHandler
        }
        if let handler { return try await handler(method, path, query, body) }
        return Data("{}".utf8)
    }

    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        let handler: (@Sendable (String, JSONValue) async throws -> JSONValue)? = lock.withLock {
            rpcCalls.append((method, params))
            return rpcHandler
        }
        if let handler { return try await handler(method, params) }
        return .object(["ok": true])
    }

    func events() -> AsyncStream<GatewayEvent> { eventHub.subscribe() }
    func connectionStates() -> AsyncStream<ConnectionState> {
        AsyncStream { $0.yield(.ready); $0.finish() }
    }
    var latestReady: JSONValue? { nil }
    func appDidBecomeActive() {}
    func appDidEnterBackground() {}
    func shutdown() { eventHub.finish() }
}

private nonisolated final class V102FakeUpdateEndpoint: HermesUpdateEndpoint, @unchecked Sendable {
    let handler: @Sendable (String, String, [URLQueryItem], JSONValue?) async throws -> JSONValue
    init(_ handler: @escaping @Sendable (String, String, [URLQueryItem], JSONValue?) async throws -> JSONValue) {
        self.handler = handler
    }
    func json(_ method: String, _ path: String, query: [URLQueryItem], body: JSONValue?, timeout: TimeInterval) async throws -> JSONValue {
        try await handler(method, path, query, body)
    }
    func finish() {}
}

private actor CheckGate {
    private var arrivedContinuation: CheckedContinuation<Void, Never>?
    private var hasArrived = false
    private var releaseContinuation: CheckedContinuation<JSONValue, Never>?
    private var pendingReply: JSONValue?

    func enterAndWait() async -> JSONValue {
        hasArrived = true
        arrivedContinuation?.resume()
        arrivedContinuation = nil
        if let pendingReply {
            self.pendingReply = nil
            return pendingReply
        }
        return await withCheckedContinuation { cont in
            releaseContinuation = cont
        }
    }

    func waitUntilEntered() async {
        if hasArrived { return }
        await withCheckedContinuation { cont in
            arrivedContinuation = cont
        }
    }

    func release(with reply: JSONValue) {
        if let cont = releaseContinuation {
            releaseContinuation = nil
            cont.resume(returning: reply)
        } else {
            pendingReply = reply
        }
    }
}

// MARK: - v1.0.2 Parity & Stress Tests

struct Hermes102ParityTests {

    // MARK: 1. Backend update channel selection & generation fencing

    @Test func updateCheckDecodesChannelSelectableAndBranchEvenWhenBehindIsNil() {
        let okCheck = HermesUpdateCheck(json: [
            "behind": 4,
            "update_available": true,
            "can_apply": true,
            "channel": "canary",
            "branch": "canary",
            "channel_selectable": true,
            "current_version": "1.0.0",
            "source_version": "1.0.2",
        ])
        #expect(okCheck.channel == "canary")
        #expect(okCheck.branch == "canary")
        #expect(okCheck.channelSelectable == true)
        #expect(okCheck.behind == 4)

        // When behind is null (offline/unreached remote), channel metadata must still be preserved
        let offlineCheck = HermesUpdateCheck(json: [
            "behind": .null,
            "update_available": false,
            "can_apply": false,
            "channel": "main",
            "branch": "main",
            "channel_selectable": true,
            "message": "Could not reach remote",
        ])
        #expect(offlineCheck.couldNotCheck)
        #expect(offlineCheck.channel == "main")
        #expect(offlineCheck.branch == "main")
        #expect(offlineCheck.channelSelectable == true)

        // Channel parser normalizes case & trims whitespace
        #expect(HermesUpdateChannel.parse(" STABLE ") == .stable)
        #expect(HermesUpdateChannel.parse("Canary") == .canary)
        #expect(HermesUpdateChannel.parse("main") == .main)
        #expect(HermesUpdateChannel.parse("nightly") == nil)
    }

    @Test func updateApiSetChannelPostsBodyAndHandles404And405() async throws {
        let recorded = Locked<[(String, String, [URLQueryItem], JSONValue?)]>([])
        let endpoint = V102FakeUpdateEndpoint { method, path, query, body in
            recorded.mutate { $0.append((method, path, query, body)) }
            if path == "/api/hermes/update/channel" && body?["channel"]?.string == "canary" {
                return [
                    "behind": 2,
                    "update_available": true,
                    "can_apply": true,
                    "channel": "canary",
                    "branch": "canary",
                    "channel_selectable": true,
                    "current_version": "1.0.0",
                    "source_version": "1.0.2-canary.1",
                ]
            }
            throw HTTPError(status: 404, body: #"{"detail":"Not Found"}"#)
        }
        let api = HermesUpdateAPI(endpoint: endpoint)
        let result = try await api.setChannel(.canary, profile: "otto")
        #expect(result.channel == "canary")
        #expect(result.branch == "canary")
        #expect(result.channelSelectable == true)
        #expect(result.behind == 2)

        let calls = recorded.value
        #expect(calls.count == 1)
        #expect(calls[0].0 == "POST")
        #expect(calls[0].1 == "/api/hermes/update/channel")
        #expect(calls[0].2.contains(URLQueryItem(name: "profile", value: "otto")))
        #expect(calls[0].3?["channel"]?.string == "canary")

        // Older gateways returning 404 or 405 surface a clean message error
        do {
            _ = try await api.setChannel(.main)
            Issue.record("Expected unsupported error on 404")
        } catch let err as PagesMessageError {
            #expect(err.errorDescription?.contains("update channels") == true)
        }

        let endpoint405 = V102FakeUpdateEndpoint { _, _, _, _ in
            throw HTTPError(status: 405, body: nil)
        }
        do {
            _ = try await HermesUpdateAPI(endpoint: endpoint405).setChannel(.stable)
            Issue.record("Expected unsupported error on 405")
        } catch let err as PagesMessageError {
            #expect(err.errorDescription?.contains("update channels") == true)
        }
    }

    @Test @MainActor func updateSelectChannelFencesStaleInFlightCheckReply() async throws {
        let gate = CheckGate()
        let endpoint = V102FakeUpdateEndpoint { method, path, _, body in
            if method == "GET" && path == "/api/hermes/update/check" {
                return await gate.enterAndWait()
            }
            if method == "POST" && path == "/api/hermes/update/channel" {
                #expect(body?["channel"]?.string == "canary")
                return [
                    "behind": 3,
                    "update_available": true,
                    "can_apply": true,
                    "channel": "canary",
                    "branch": "canary",
                    "channel_selectable": true,
                    "current_version": "1.0.0",
                    "source_version": "1.0.2",
                ]
            }
            if method == "GET" && path == "/api/hermes/update/active-work" {
                return ["active_work": [], "count": 0]
            }
            return [:]
        }
        let update = HermesUpdate(
            key: "parity-102-race",
            kind: .gateway,
            name: "Demo",
            place: "Gateway in use · example.com",
            api: HermesUpdateAPI(endpoint: endpoint)
        )

        // Start an initial check that hangs until released later
        update.check()
        await gate.waitUntilEntered()
        #expect(update.phase == .checking)

        // User switches channel while the older check is still in flight
        await update.selectChannel(.canary)
        #expect(update.channel == "canary")
        #expect(update.branch == "canary")
        #expect(update.channelSelectable == true)
        #expect(update.phase == .asking)
        #expect(update.to == "1.0.2")
        #expect(update.canSelectChannel == true)

        // Now release the stale check with outdated "stable" + up-to-date payload
        await gate.release(with: [
            "behind": 0,
            "update_available": false,
            "can_apply": true,
            "channel": "stable",
            "branch": "main",
            "channel_selectable": true,
            "current_version": "1.0.0",
        ])
        for _ in 0..<6 { await Task.yield() }

        // Generation fence must keep the newer canary state intact
        #expect(update.channel == "canary")
        #expect(update.branch == "canary")
        #expect(update.phase == .asking)
        #expect(update.to == "1.0.2")
    }

    // MARK: 2. Plugin install capability inspection & consent

    @Test func pluginCapabilityConsentWireAndPre102NilOmission() {
        // Without inspectedSha or capabilityConsent -> neither key is emitted (safe for pre-v1.0.2 gateways)
        let plainInstall = PluginAction.install(identifier: "acme/plugin-demo", force: false, enable: true, ref: nil)
            .params(profile: "otto")
        #expect(plainInstall["action"]?.string == "install")
        #expect(plainInstall["inspected_sha"] == nil)
        #expect(plainInstall["capability_consent"] == nil)

        let plainCatalog = PluginAction.installCatalog(name: "demo-plugin", enable: true).params(profile: "otto")
        #expect(plainCatalog["catalog_name"]?.string == "demo-plugin")
        #expect(plainCatalog["inspected_sha"] == nil)
        #expect(plainCatalog["capability_consent"] == nil)

        // With inspectedSha + capabilityConsent -> both keys are emitted verbatim
        let consent = PluginCapabilityConsent(sha: "abcdef1234567890", hash: "sha256-cap-hash-1")
        let consentedInstall = PluginAction.install(
            identifier: "acme/plugin-demo",
            force: false,
            enable: true,
            ref: "v1.2.0",
            inspectedSha: "abcdef1234567890",
            capabilityConsent: consent
        ).params(profile: "otto")
        #expect(consentedInstall["ref"]?.string == "v1.2.0")
        #expect(consentedInstall["inspected_sha"]?.string == "abcdef1234567890")
        #expect(consentedInstall["capability_consent"]?["sha"]?.string == "abcdef1234567890")
        #expect(consentedInstall["capability_consent"]?["hash"]?.string == "sha256-cap-hash-1")

        let consentedCatalog = PluginAction.installCatalog(
            name: "demo-plugin",
            enable: true,
            inspectedSha: "abcdef1234567890",
            capabilityConsent: consent
        ).params(profile: "otto")
        #expect(consentedCatalog["inspected_sha"]?.string == "abcdef1234567890")
        #expect(consentedCatalog["capability_consent"]?["hash"]?.string == "sha256-cap-hash-1")

        // Inspect actions encode exact wire shape
        let inspectParams = PluginAction.inspect(identifier: "acme/plugin-demo", ref: "main").params(profile: "otto")
        #expect(inspectParams["action"]?.string == "inspect")
        #expect(inspectParams["identifier"]?.string == "acme/plugin-demo")
        #expect(inspectParams["ref"]?.string == "main")

        let inspectCatParams = PluginAction.inspectCatalog(name: "demo-plugin").params(profile: "otto")
        #expect(inspectCatParams["action"]?.string == "inspect")
        #expect(inspectCatParams["catalog_name"]?.string == "demo-plugin")
    }

    @Test @MainActor func capabilitiesStoreInspectPluginAndOldGatewayFallback() async throws {
        let client = V102FakeClient()
        let store = CapabilitiesStore(client: client)

        client.rpcHandler = { method, params in
            #expect(method == "plugins.manage")
            #expect(params["action"]?.string == "inspect")
            return [
                "ok": true,
                "name": "demo-plugin",
                "sha": "1122334455667788",
                "capabilities": [
                    "declared": ["shell.exec", "fs.write"],
                    "hash": "cap-hash-99",
                    "descriptions": [
                        "shell.exec": "Runs local commands on the host",
                        "fs.write": "Writes workspace files",
                    ],
                ],
            ]
        }

        let inspected = try await store.inspectPlugin(identifier: "acme/demo-plugin", ref: nil, profile: "otto")
        #expect(inspected?.sha == "1122334455667788")
        #expect(inspected?.capabilities?.declared == ["shell.exec", "fs.write"])
        #expect(inspected?.capabilities?.hash == "cap-hash-99")
        #expect(inspected?.capabilities?.summaryLines() == [
            "shell.exec: Runs local commands on the host",
            "fs.write: Writes workspace files",
        ])
        #expect(inspected?.capabilityConsent == PluginCapabilityConsent(sha: "1122334455667788", hash: "cap-hash-99"))

        // Pre-v1.0.2 gateways rejecting action="inspect" with RPC 4000 or -32601 return nil cleanly
        client.rpcHandler = { _, _ in throw RPCError(code: 4000, message: "invalid action", data: nil) }
        #expect(try await store.inspectPlugin(identifier: "acme/demo-plugin", profile: "otto") == nil)

        client.rpcHandler = { _, _ in throw RPCError(code: -32601, message: "unknown method", data: nil) }
        #expect(try await store.inspectCatalogPlugin(name: "demo-plugin", profile: "otto") == nil)
    }

    // MARK: 3. Session approval_mode & terminal_backend live info

    @Test @MainActor func liveChatSessionAppliesApprovalModeAndTerminalBackend() {
        let client = V102FakeClient()
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("hermes-102-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let session = LiveChatSession(
            client: client,
            account: client.account,
            profile: "otto",
            storedSessionId: "s-102",
            title: "Demo Chat",
            head: nil,
            cache: TranscriptCache(root: tempRoot),
            resolveSessionId: nil,
            frameMode: .manual
        )
        session.applyModelInfo([
            "model": "hermes-4",
            "provider": "nous",
            "approval_mode": "SMART",
            "terminal_backend": "docker",
            "cwd": "/workspace/demo",
        ])
        #expect(session.modelState.approvalMode == "smart")
        #expect(session.menus.terminalBackend == "docker")
        #expect(session.menus.cwd == "/workspace/demo")

        // Sparse update carrying only approval_mode must preserve terminalBackend
        session.applyModelInfo(["approval_mode": "off"])
        #expect(session.modelState.approvalMode == "off")
        #expect(session.menus.terminalBackend == "docker")

        // Terminal backend update
        session.applyModelInfo(["terminal_backend": "ssh"])
        #expect(session.menus.terminalBackend == "ssh")
    }

    // MARK: 4. MCP ConnectionOperationTarget diff, disable & remove cards

    @Test func connectionOperationDecodesMcpDiffDisableRemoveAndPreservesAcrossSparseBroadcast() {
        let initial = ManagedWire.operation([
            "op_id": "op-mcp-1",
            "seq": 1,
            "deadline_at": 1_800_000_000,
            "settled": false,
            "targets": [
                [
                    "name": "acme-mcp",
                    "state": "initiated",
                    "action": "install",
                    "detail": "Updating server",
                    "connect_url": "https://example.com/oauth/1",
                    "connection_id": "conn-1",
                    "launch": [
                        "kind": "stdio",
                        "target": "npx @acme/mcp@2.0",
                        "previous_target": "npx @acme/mcp@1.0",
                        "env": ["API_KEY"],
                        "cwd": "/srv/mcp",
                    ],
                    "tools": ["search", "fetch"],
                    "tool_count": 12,
                    "tools_listing": "truncated",
                    "server_instructions": "Use search before fetch.",
                    "update": true,
                    "hint": "Review new binary version",
                ],
                [
                    "name": "old-mcp",
                    "state": "pending",
                    "action": "disable",
                    "disabled": true,
                ],
                [
                    "name": "gone-mcp",
                    "state": "pending",
                    "action": "remove",
                    "removed": true,
                ],
            ],
        ])
        #expect(initial != nil)
        let mcp = initial?.target("acme-mcp")
        #expect(mcp?.action == .install)
        #expect(mcp?.launch?.hasTargetDiff == true)
        #expect(mcp?.launch?.previousTarget == "npx @acme/mcp@1.0")
        #expect(mcp?.launch?.target == "npx @acme/mcp@2.0")
        #expect(mcp?.toolCount == 12)
        #expect(mcp?.effectiveToolCount == 12)
        #expect(mcp?.toolsListing == "truncated")
        #expect(mcp?.serverInstructions == "Use search before fetch.")
        #expect(mcp?.isUpdate == true)
        #expect(mcp?.hint == "Review new binary version")

        #expect(initial?.target("old-mcp")?.action == .disable)
        #expect(initial?.target("old-mcp")?.isDisabled == true)
        #expect(initial?.target("gone-mcp")?.action == .remove)
        #expect(initial?.target("gone-mcp")?.isRemoved == true)

        // Sparse broadcast with seq=2 omits launch/tools/instructions/connect_url -> held fields survive
        let sparseBroadcast = ManagedWire.operation([
            "op_id": "op-mcp-1",
            "seq": 2,
            "deadline_at": 1_800_000_000,
            "settled": false,
            "targets": [
                ["name": "acme-mcp", "state": "initiated", "detail": "Waiting"],
            ],
        ])!
        let merged = initial!.applying(sparseBroadcast, broadcast: true)
        let mergedMcp = merged?.target("acme-mcp")
        #expect(mergedMcp?.connectURL == "https://example.com/oauth/1")
        #expect(mergedMcp?.action == .install)
        #expect(mergedMcp?.launch?.previousTarget == "npx @acme/mcp@1.0")
        #expect(mergedMcp?.toolCount == 12)
        #expect(mergedMcp?.toolsListing == "truncated")
        #expect(mergedMcp?.serverInstructions == "Use search before fetch.")
    }

    // MARK: 5 & 6. Per-profile skins & connection-level presence gating

    @Test func capabilitiesAndConnectionPresenceGating() {
        let caps = ClientCapabilitiesSummary.parse([
            "server_requests": ["approval", "clarify"],
            "client_activity": true,
            "client_activity_connection": true,
            "device_bridge": true,
            "device_bridge_profiles": true,
            "device_bridge_connections": true,
        ])
        #expect(caps.clientActivity == true)
        #expect(caps.clientActivityConnection == true)
        #expect(caps.deviceBridgeProfiles == true)
        #expect(caps.deviceBridgeConnections == true)

        // Empty-session active heartbeat requires client_activity_connection
        let connHeartbeat = ClientActivityReport(sessions: [], idleSeconds: 5, basis: .page, canAlert: true, away: false)
        #expect(connHeartbeat.requiresConnectionPresence == true)

        // Active session report does NOT require connection-level presence
        let sessionReport = ClientActivityReport(sessions: ["s-1"], idleSeconds: 5, basis: .page, canAlert: true, away: false)
        #expect(sessionReport.requiresConnectionPresence == false)

        // Away withdrawal does NOT require connection-level presence
        let awayReport = ClientActivityReport(sessions: [], idleSeconds: 0, basis: .page, canAlert: false, away: true)
        #expect(awayReport.requiresConnectionPresence == false)

        // Apple still NEVER advertises `device` on client.hello
        let hello = ClientHelloWire.params(serverRequests: true, replayEpoch: "ep-1", watermarks: [:])
        #expect(hello["capabilities"]?["device"] == nil)
    }

    @Test func profileSkinRegistryReconcilesMultiplexedReadyEvictsStockAndAppliesLiveEvents() {
        var registry = ProfileSkinRegistry()
        registry.reconcileReady([
            "skin_etag": "etag-1",
            "skin_profile": "default",
            "skin": ["name": "obsidian", "display_name": "Obsidian", "colors": ["accent": "#112233"]],
            "profile_skins": [
                "otto": ["name": "forest", "display_name": "Forest", "colors": ["accent": "#224422"]],
                "ivy": ["name": "sunset", "display_name": "Sunset", "colors": ["accent": "#cc5500"]],
            ],
        ])
        #expect(registry.skinEtag == "etag-1")
        #expect(registry.skinProfile == "default")
        #expect(registry.skin(for: "default")?.name == "obsidian")
        #expect(registry.skin(for: "otto")?.name == "forest")
        #expect(registry.skin(for: "ivy")?.name == "sunset")

        // Reconnect: ivy reverted to stock so it is omitted from profile_skins -> must be evicted
        registry.reconcileReady([
            "skin_etag": "etag-2",
            "skin_profile": "default",
            "skin": ["name": "obsidian"],
            "profile_skins": [
                "otto": ["name": "forest"],
            ],
        ])
        #expect(registry.skinEtag == "etag-2")
        #expect(registry.skin(for: "otto")?.name == "forest")
        #expect(registry.skin(for: "ivy") == nil)

        // Live `skin` event targeting wren installs wren without disturbing otto
        registry.applySkinEvent(["name": "cobalt", "profile": "wren", "colors": ["accent": "#0044aa"]])
        #expect(registry.skin(for: "wren")?.name == "cobalt")
        #expect(registry.skin(for: "otto")?.name == "forest")

        // Live `skin` event reverting otto to default removes otto's entry
        registry.applySkinEvent(["name": "default", "profile": "otto"])
        #expect(registry.skin(for: "otto") == nil)
        #expect(registry.skin(for: "wren")?.name == "cobalt")
    }

    // MARK: 7. Unfinished profile delete notices

    @Test func profilesApiListDetailedDecodesUnfinishedDeletes() async throws {
        let client = V102FakeClient()
        client.restHandler = { method, path, _, _ in
            #expect(method == "GET")
            #expect(path == "/api/profiles")
            return Data(#"""
            {
              "profiles": [
                {"name": "default", "is_default": true, "model": "hermes-4"},
                {"name": "otto", "model": "hermes-4"}
              ],
              "unfinished_deletes": [
                {"name": "wren", "path": "/var/lib/hermes/profiles/wren", "message": "Previous delete interrupted; directory still exists."},
                {"name": "wren", "path": "/var/lib/hermes/profiles/wren", "message": "Duplicate entry should be ignored."},
                {"name": "", "message": "Malformed missing name"}
              ]
            }
            """#.utf8)
        }
        let api = ProfilesAPI(client: client)
        let detailed = try await api.listDetailed()
        #expect(detailed.profiles.map(\.name) == ["default", "otto"])
        #expect(detailed.unfinishedDeletes.count == 1)
        #expect(detailed.unfinishedDeletes[0].name == "wren")
        #expect(detailed.unfinishedDeletes[0].path == "/var/lib/hermes/profiles/wren")
        #expect(detailed.unfinishedDeletes[0].message == "Previous delete interrupted; directory still exists.")

        // Empty profiles list with non-empty unfinished_deletes still decodes cleanly
        client.restHandler = { _, _, _, _ in
            Data(#"{"profiles":[],"unfinished_deletes":[{"name":"ivy","message":"Cleanup incomplete."}]}"#.utf8)
        }
        let emptyProfiles = try await api.listDetailed()
        #expect(emptyProfiles.profiles.isEmpty)
        #expect(emptyProfiles.unfinishedDeletes.count == 1)
        #expect(emptyProfiles.unfinishedDeletes[0].name == "ivy")
    }
}
