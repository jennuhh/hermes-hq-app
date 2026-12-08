// Hermes Agent v1.0.0 parity + stress tests across HermesKit (iOS & Mac Catalyst):
// Covers all 16 items from docs/hermes-upstream-parity.md:
//   P0: #1 Removed MCP catalog (410/empty), #2 Stop-hold queue & prompt.resume_queue,
//       #3 Single-RTT client.hello + skin_etag (and verifying Apple never advertises `device`),
//       #4 Structured ErrorSurface & SubscriptionStateResult.paid_plan (with APP_STORE URL gating).
//   P1: #5 Atomic MCP tool filters + refresh probe + tool annotations + path-safe OAuth,
//       #6 Structured update active-work / cancel / force-escalate & action status,
//       #7 Delta sessions.changed / projects.changed, gated projects.tree / projects.project_sessions paging,
//          project_id & project_membership,
//       #8 ModelCapabilities (context_window, reasoning_efforts) & custom endpoint context_length: null clear,
//       #9 plugins.manage action="check" (PluginCheckRow),
//       #10 groups.members.update & vault.update,
//       #11 GET /api/config/issues.
//   P2: #12 SubagentRosterEntry.tasks, fork_after_row_id, single-message fetch & before_cursor,
//       #13 session.worktrees, /api/fs/{rename,stat}, status.fs_rename, profile export download,
//       #14 GitHub PR & Linear previews, bulk session.prune, Cron blueprint prefill & 409 pause,
//       #15 Gateway Cloud machines/agents bridge.

import Foundation
import Testing
@testable import HermesHQNative

// MARK: - Helpers

private nonisolated final class V100FakeClient: GatewayClient, ProjectSessionsPagingCapable, @unchecked Sendable {
    let account = GatewayAccount(id: "parity-100", baseURL: URL(string: "https://example.com")!, kind: .password, username: "demo", label: "Demo")
    private let lock = NSLock()
    private let eventHub = Broadcast<GatewayEvent>()
    private var _pagingSupported = false
    var supportsProjectSessionsPaging: Bool { lock.withLock { _pagingSupported } }
    func setPagingSupported(_ on: Bool) { lock.withLock { _pagingSupported = on } }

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

private nonisolated final class FakeUpdateEndpoint: HermesUpdateEndpoint, @unchecked Sendable {
    let handler: @Sendable (String, String, [URLQueryItem], JSONValue?) async throws -> JSONValue
    init(_ handler: @escaping @Sendable (String, String, [URLQueryItem], JSONValue?) async throws -> JSONValue) {
        self.handler = handler
    }
    func json(_ method: String, _ path: String, query: [URLQueryItem], body: JSONValue?, timeout: TimeInterval) async throws -> JSONValue {
        try await handler(method, path, query, body)
    }
    func finish() {}
}

// MARK: - P0: #1 Removed MCP Catalog, #2 Stop-Hold Queue, #3 client.hello, #4 ErrorSurface & paid_plan

struct Hermes100P0WireTests {
    @Test @MainActor func removedMcpCatalog410AndEmptyEntriesReturnNil() async throws {
        let client = V100FakeClient()
        let store = CapabilitiesStore(client: client)

        // v1.0.0 GET /api/mcp/catalog returns {entries: []}
        client.restHandler = { _, path, _, _ in
            if path == "/api/mcp/catalog" { return Data(#"{"entries":[],"diagnostics":[]}"#.utf8) }
            throw HTTPError(status: 404, body: nil)
        }
        let empty = try await store.mcpCatalog("otto")
        #expect(empty == nil)

        // Explicit 410 Gone on GET /api/mcp/catalog
        client.restHandler = { _, path, _, _ in
            if path == "/api/mcp/catalog" { throw HTTPError(status: 410, body: #"{"detail":"The MCP catalog was removed."}"#) }
            throw HTTPError(status: 404, body: nil)
        }
        let gone = try await store.mcpCatalog("otto")
        #expect(gone == nil)

        // POST /api/mcp/catalog/install returns 410 Gone -> structured BotWriteError("Catalog Removed", ...)
        client.restHandler = { method, path, _, _ in
            if method == "POST" && path == "/api/mcp/catalog/install" {
                throw HTTPError(status: 410, body: #"{"detail":"The MCP catalog was removed."}"#)
            }
            return Data("{}".utf8)
        }
        do {
            try await store.installCatalog("github", env: [:], profile: "otto", builtIn: false)
            Issue.record("Expected 410 catalog removal error")
        } catch let err as BotWriteError {
            #expect(err.title == "Catalog Removed")
            #expect(err.reason == McpCatalog.catalogRemovedReason)
        }
    }

    @Test func authorityWireHandlesHoldQueueCorrectly() {
        let params: JSONValue = ["session_id": "s1", "hold_queue": true]
        // Plain sidecar must strip hold_queue (prevents RPC 4000)
        let (_, stripped) = AuthorityWire.adapt("session.interrupt", params, authority: false, generation: 2)
        #expect(stripped["hold_queue"] == nil)
        #expect(stripped["execution_generation"] == nil)

        // Authority gateway keeps hold_queue and injects execution_generation
        let (_, kept) = AuthorityWire.adapt("session.interrupt", ["session_id": "s1", "hold_queue": true], authority: true, generation: 7)
        #expect(kept["hold_queue"]?.bool == true)
        #expect(kept["execution_generation"]?.int == 7)
    }

    @Test func clientHelloBuildsWireParamsWithoutDeviceOnAppleAndDecodesResult() {
        let params = ClientHelloWire.params(
            serverRequests: true,
            replayEpoch: "ep-1",
            watermarks: ["s1": 12, "s2": 4],
            sessionEpochs: ["s1": "ep-1"],
            sessionProfiles: ["s1": "otto"]
        )
        // iOS & Mac Catalyst MUST NEVER advertise `device`!
        #expect(params["capabilities"]?["device"] == nil)
        #expect(params["capabilities"]?["server_requests"]?.bool == true)
        #expect(params["replay_epoch"]?.string == "ep-1")
        #expect(params["watermarks"]?["s1"]?.int == 12)
        #expect(params["session_profiles"]?["s1"]?.string == "otto")

        let raw: JSONValue = [
            "capabilities_result": [
                "server_requests": ["approval", "clarify"],
                "declines_not_shown": true,
                "canonical_clarify_batch": true,
                "client_activity": true,
                "project_sessions_paging": true,
                "device_bridge": false,
            ],
            "skin_etag": "etag-abc",
            "per_session_replay": [
                [
                    "session_id": "s1",
                    "events": [["type": "message.delta", "seq": 13, "payload": ["text": "hi"]]],
                    "latest_seq": 13,
                    "truncated": false,
                    "snapshot_required": false,
                ],
            ],
            "open_requests": [
                ["id": "req-1", "method": "approval", "params": ["session_id": "s1"]],
            ],
        ]
        let parsed = ClientHelloResult.parse(raw)
        #expect(parsed != nil)
        #expect(parsed?.capabilities.projectSessionsPaging == true)
        #expect(parsed?.capabilities.clientActivity == true)
        #expect(parsed?.capabilities.deviceBridge == false)
        #expect(parsed?.skinEtag == "etag-abc")
        #expect(parsed?.perSessionReplay.count == 1)
        #expect(parsed?.perSessionReplay.first?.latestSeq == 13)
        #expect(parsed?.openRequests.count == 1)
    }

    @Test func errorSurfaceAndSubscriptionPaidPlanParseAndGateAppStore() {
        let payload: JSONValue = [
            "message": "Monthly usage quota reached.",
            "code": "free_plan_limit",
            "error_surface": [
                "layer": "billing",
                "code": "free_plan_limit",
                "retryable": false,
                "provider": "nous",
                "model": "hermes-4",
                "resets_at": 1_800_000_000,
                "billing_url": "https://portal.example.com/billing",
                "org_id": "org-acme",
            ],
        ]
        let surface = ChatErrorSurface.fromErrorPayload(payload)
        #expect(surface != nil)
        #expect(surface?.layer == "billing")
        #expect(surface?.code == "free_plan_limit")
        #expect(surface?.isFreePlanLimit == true)
        #expect(surface?.retryable == false)
        #expect(surface?.orgId == "org-acme")
        #expect(surface?.recoveryNote?.isEmpty == false)
        #if APP_STORE
        #expect(surface?.recoveryBillingURL == nil)
        #else
        #expect(surface?.recoveryBillingURL?.absoluteString == "https://portal.example.com/billing")
        #endif

        let sub = SubscriptionPlanState.parse([
            "ok": true,
            "logged_in": true,
            "paid_plan": true,
            "org_name": "Acme Labs",
            "org_id": "org-acme",
            "portal_url": "https://portal.example.com/manage",
        ])
        #expect(sub?.paidPlan == true)
        #expect(sub?.orgName == "Acme Labs")
        #if APP_STORE
        #expect(sub?.visiblePortalURL == nil)
        #else
        #expect(sub?.visiblePortalURL?.absoluteString == "https://portal.example.com/manage")
        #endif
    }
}

// MARK: - P1: #5 MCP, #6 Update, #7 Delta Sync & Paging, #8 Models, #9 Plugins Check, #10 Groups/Vault, #11 Config Issues

struct Hermes100P1Tests {
    @Test @MainActor func mcpAtomicToolFilterRefreshProbeAnnotationsAndPathSafeOAuth() async throws {
        let client = V100FakeClient()
        let store = CapabilitiesStore(client: client)

        // 1. McpServerSummary.description + McpProbeTool annotations/schema_chars + refresh=true + 4000 fallback
        client.rpcHandler = { method, params in
            if method == "mcp.servers.list" {
                return ["servers": [[
                    "name": "acme/tools",
                    "transport": "http",
                    "enabled": true,
                    "source": "plugin",
                    "plugin": "acme",
                    "description": "Acme plugin MCP tools",
                ]]]
            }
            if method == "mcp.servers.test" {
                if params["refresh"]?.bool == true && params["name"]?.string == "legacy-srv" {
                    throw RPCError(code: 4000, message: "unexpected field refresh", data: nil)
                }
                return [
                    "ok": true,
                    "oauth_needed": false,
                    "prompts": 2,
                    "resources": 3,
                    "tools": [[
                        "name": "delete_item",
                        "description": "Deletes an item",
                        "schema_chars": 412,
                        "annotations": [
                            "readOnlyHint": false,
                            "destructiveHint": true,
                            "idempotentHint": false,
                            "openWorldHint": true,
                        ],
                    ]],
                ]
            }
            return ["ok": true]
        }

        let servers = try await store.mcpServers("otto")
        #expect(servers.first?.description == "Acme plugin MCP tools")

        let probe = try await store.mcpTest("acme/tools", profile: "otto", refresh: true)
        #expect(probe.ok)
        #expect(probe.prompts == 2)
        #expect(probe.resources == 3)
        #expect(probe.tools.first?.schemaChars == 412)
        #expect(probe.tools.first?.annotations?.destructiveHint == true)
        #expect(probe.tools.first?.annotations?.readOnlyHint == false)

        // Legacy RPC 4000 fallback retries without refresh
        let legacyProbe = try await store.mcpTest("legacy-srv", profile: "otto", refresh: true)
        #expect(legacyProbe.ok)
        let testCalls = client.recordedRPCs().filter { $0.method == "mcp.servers.test" && $0.params["name"]?.string == "legacy-srv" }
        #expect(testCalls.count == 2)
        #expect(testCalls[0].params["refresh"]?.bool == true)
        #expect(testCalls[1].params["refresh"] == nil)

        // 2. Atomic PUT /api/mcp/servers/{name}/tools works even for plugin MCP servers absent from config.yaml
        client.restHandler = { method, path, query, body in
            if method == "GET" && path == "/api/config" { return Data(#"{"mcp_servers":{}}"#.utf8) }
            if method == "PUT" && path == "/api/mcp/servers/plugin-srv/tools" {
                let parsed = try JSONValue.parse(body ?? Data())
                #expect(parsed["exclude"]?.array?.compactMap(\.string) == ["danger"])
                #expect(query.contains(where: { $0.name == "profile" && $0.value == "otto" }))
                return Data(#"{"ok":true,"name":"plugin-srv","tools":{"exclude":["danger"]}}"#.utf8)
            }
            if method == "POST" && path == "/api/mcp/servers/acme/my%20tool/auth" {
                return Data(#"{"flow_id":"fl-9","status":"authorization_required","authorization_url":"https://auth.example.com/start"}"#.utf8)
            }
            if method == "GET" && path == "/api/mcp/oauth/flows/fl-9" {
                #expect(query.contains(where: { $0.name == "profile" && $0.value == "otto" }))
                return Data(#"{"flow_id":"fl-9","status":"completed","tools":["search"]}"#.utf8)
            }
            if method == "DELETE" && path == "/api/mcp/oauth/flows/fl-9" {
                #expect(query.contains(where: { $0.name == "profile" && $0.value == "otto" }))
                return Data(#"{"ok":true,"status":"cancelled"}"#.utf8)
            }
            throw HTTPError(status: 404, body: nil)
        }
        let outcome = try await store.saveToolRules("plugin-srv", disabled: ["danger"], discovered: ["read", "danger"], profile: "otto")
        #expect(outcome == .saved)

        // 3. Path-safe plugin OAuth preserving `/` separator + profile-scoped flow poll & cancel
        let started = try await store.mcpDashboardAuthStart("acme/my tool", profile: "otto")
        #expect(started.flowId == "fl-9")
        #expect(started.authorizationURL == "https://auth.example.com/start")
        let polled = try await store.mcpDashboardAuthStatus("fl-9", profile: "otto")
        #expect(polled.status == "completed")
        #expect(polled.tools == ["search"])
        await store.mcpDashboardAuthCancel("fl-9", profile: "otto")
    }

    @Test func structuredBackendUpdateFlowActiveWorkCancelAndForceEscalate() async throws {
        let ep = FakeUpdateEndpoint { method, path, _, body in
            switch (method, path) {
            case ("GET", "/api/hermes/update/active-work"):
                return ["active_work": [["profile": "otto", "label": "Running build", "kind": "turn", "session_id": "s-42"]], "count": 1]
            case ("POST", "/api/hermes/update"):
                return ["ok": true, "name": "hermes-update", "action_id": "act-99",
                        "forced": .bool(body?["force"]?.bool ?? false),
                        "already_running": .bool(body?["escalate"]?.bool ?? false)]
            case ("POST", "/api/hermes/update/cancel"):
                #expect(body?["action_id"]?.string == "act-99")
                return ["ok": true, "cancelled": true, "pending_exit": true]
            case ("GET", "/api/actions/hermes-update/status"):
                return [
                    "name": "hermes-update",
                    "running": true,
                    "action_id": "act-99",
                    "waiting_for_idle": true,
                    "can_cancel": true,
                    "cancelling": false,
                    "cancelled": false,
                    "wait_remaining_s": 120,
                    "active_work": [["profile": "otto", "label": "Running build"]],
                    "lines": ["Checking…"],
                ]
            default:
                throw HTTPError(status: 404, body: nil)
            }
        }
        let api = HermesUpdateAPI(endpoint: ep)
        let work = try await api.activeWork()
        #expect(work.isBusy)
        #expect(work.count == 1)
        #expect(work.items.first?.profile == "otto")

        let started = try await api.startDetailed(force: false)
        #expect(started.actionId == "act-99")
        #expect(!started.forced)

        let status = try await api.status(actionId: "act-99")
        var progress = HermesUpdateProgress()
        progress.read(status)
        #expect(progress.waitingForIdle)
        #expect(progress.canCancel)
        #expect(progress.actionId == "act-99")
        #expect(progress.stage == .drain)
        #expect(progress.activeWork.count == 1)

        let escalated = try await api.startDetailed(force: true, escalate: true, actionId: "act-99")
        #expect(escalated.forced)
        #expect(escalated.alreadyRunning)

        let cancelled = try await api.cancel(actionId: "act-99")
        #expect(cancelled.cancelled)
        #expect(cancelled.pendingExit)
    }

    @Test @MainActor func deltaSyncAndGatedProjectSessionsPaging() async throws {
        let client = V100FakeClient()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hermes100-\(UUID().uuidString)")
        let store = SessionStore(client: client, account: client.account, cacheDirectory: dir, autoStart: false)

        // Legacy empty sessions.changed payload stays valid
        #expect(store.handleSessionsChanged(.object([:])) == true)

        // Rich delta deduplicates identical broadcast_id
        let delta: JSONValue = [
            "profiles": ["otto"],
            "broadcast_id": "bc-100",
            "changes": [[
                "profile": "otto",
                "seq": 5,
                "deleted_ids": ["s-old"],
                "full_refresh": false,
                "tree_changed": true,
            ]],
        ]
        #expect(store.handleSessionsChanged(delta) == true)
        #expect(store.handleSessionsChanged(delta) == false)

        // projects.changed deduplicates broadcast_id
        let projDelta: JSONValue = ["profiles": ["otto"], "profile_seqs": ["otto": 3], "broadcast_id": "pbc-1"]
        #expect(store.handleProjectsChanged(projDelta) == true)
        #expect(store.handleProjectsChanged(projDelta) == false)

        // Paging params omitted when capability is false, sent when capability is true
        client.rpcHandler = { method, _ in
            if method == "projects.tree" {
                return ["projects": [[
                    "id": "proj-1", "label": "Demo", "path": "/tmp/demo",
                    "hasMore": true, "nextCursor": "cur-2", "sessionCount": 14,
                    "shelfSessions": [["id": "s-pin"]],
                    "repos": [],
                ]]]
            }
            if method == "projects.project_sessions" {
                return [
                    "project": ["id": "proj-1", "repos": [[
                        "id": "repo-1", "label": "demo", "path": "/tmp/demo", "sessionCount": 1,
                        "groups": [[
                            "id": "main", "label": "main", "isMain": true, "sessionCount": 1,
                            "sessions": [["id": "s-99", "title": "Paged chat", "project_id": "proj-1"]],
                        ]],
                    ]]],
                    "hasMore": false,
                    "nextCursor": .null,
                    "sessionCount": 1,
                ]
            }
            if method == "session.create" {
                return ["stored_session_id": "s-new", "session_id": "rt-new"]
            }
            return ["ok": true]
        }

        client.setPagingSupported(false)
        let unpaged = try await store.projects(for: "otto", refresh: true, perProjectLimit: 5, pinnedIds: ["s-pin"])
        #expect(unpaged.first?.hasMore == true)
        #expect(unpaged.first?.nextCursor == "cur-2")
        #expect(unpaged.first?.shelfSessionIds == ["s-pin"])
        #expect(unpaged.first?.sessionCount == 14)
        let firstTree = client.recordedRPCs().last(where: { $0.method == "projects.tree" })
        #expect(firstTree?.params["per_project_limit"] == nil)
        #expect(firstTree?.params["pinned_ids"] == nil)

        client.setPagingSupported(true)
        _ = try await store.projects(for: "otto", refresh: true, perProjectLimit: 5, pinnedIds: ["s-pin"])
        let secondTree = client.recordedRPCs().last(where: { $0.method == "projects.tree" })
        #expect(secondTree?.params["per_project_limit"]?.int == 5)
        #expect(secondTree?.params["pinned_ids"]?.array?.compactMap(\.string) == ["s-pin"])

        let page = try await store.projectSessions(profile: "otto", projectId: "proj-1", limit: 10, cursor: "cur-2", pinnedIds: ["s-pin"])
        #expect(page.projectId == "proj-1")
        #expect(page.sessions.first?.id == "s-99")
        #expect(page.sessions.first?.projectId == "proj-1")

        let created = try await store.newChat(profile: "otto", folder: "/tmp/demo", projectId: "proj-1")
        #expect(created.storedId == "s-new")
        let createCall = client.recordedRPCs().last(where: { $0.method == "session.create" })
        #expect(createCall?.params["project_id"]?.string == "proj-1")
    }

    @Test func modelCapabilitiesAndCustomEndpointContextLengthNullClear() {
        let opts = ModelOptions(json: [
            "model": "m-1", "provider": "acme",
            "providers": [[
                "slug": "acme", "name": "Acme AI", "models": ["m-1"],
                "capabilities": [
                    "m-1": [
                        "fast": true, "ultrafast": true, "daybreak": false,
                        "reasoning": true, "can_disable_reasoning": false,
                        "context_window": 200_000,
                        "reasoning_efforts": ["low", "high", "max"],
                    ],
                ],
            ]],
        ])
        let caps = opts.capabilities(provider: "acme", model: "m-1")
        #expect(caps?.contextWindow == 200_000)
        #expect(caps?.ultrafast == true)
        #expect(caps?.supportedReasoningEfforts == ["low", "high", "max"])

        // Editing an endpoint that had a context pin and clearing the field emits explicit `"context_length": null`
        let existing = CustomProvider(id: "ep-1", name: "Local", baseURL: "https://api.example.com/v1", model: "m-1", contextLength: 65_536)
        var draft = CustomProviderDraft(existing)
        #expect(draft.body["context_length"]?.int == 65_536)
        draft.contextLength = ""
        #expect(draft.body["context_length"] == .null)

        // A brand-new endpoint with empty context omits `context_length`
        var fresh = CustomProviderDraft()
        fresh.name = "Fresh"; fresh.baseURL = "https://api.example.com/v1"; fresh.model = "m-1"
        #expect(fresh.body["context_length"] == nil)
    }

    @Test @MainActor func pluginsCheckVaultUpdateAndConfigIssues() async throws {
        let client = V100FakeClient()
        let store = CapabilitiesStore(client: client)
        let settings = GatewaySettingsAPI(client: client, profile: "otto")

        client.rpcHandler = { method, params in
            if method == "plugins.manage" && params["action"]?.string == "check" {
                return ["ok": true, "check_results": [[
                    "name": "kanban", "class": "catalog", "current": "1.0.0", "latest": "1.1.0",
                    "update_available": true, "needs_fixing": .null, "min_hermes": "1.0.0", "reason": "New release available",
                ]]]
            }
            if method == "vault.update" {
                #expect(params["id"]?.string == "v-1")
                #expect(params["label"]?.string == "Example Login")
                #expect(params["secret"]?["username"]?.string == "demo")
                #expect(params["secret"]?["password"] == nil) // omitted password preserved on gateway
                return ["id": "v-1"]
            }
            return ["ok": true]
        }
        client.restHandler = { method, path, _, _ in
            if method == "GET" && path == "/api/config/issues" {
                return Data(#"{"issues":[{"severity":"warning","message":"Unknown timezone","hint":"Set timezone to UTC"}]}"#.utf8)
            }
            throw HTTPError(status: 404, body: nil)
        }

        let rows = try await store.checkPlugins("otto")
        #expect(rows.count == 1)
        #expect(rows[0].name == "kanban")
        #expect(rows[0].updateAvailable == true)
        #expect(rows[0].latest == "1.1.0")

        let updatedId = try await settings.updateVaultItem(id: "v-1", label: "Example Login", origin: "https://example.com", secret: ["username": "demo"])
        #expect(updatedId == "v-1")

        let issues = try await settings.configIssues()
        #expect(issues.count == 1)
        #expect(issues[0].isWarning)
        #expect(issues[0].hint == "Set timezone to UTC")
    }
}

// MARK: - P2: #12 Transcript/Roster, #13 Worktrees/FS/Export, #14 Previews/Prune/Cron, #15 Gateway Cloud

struct Hermes100P2Tests {
    @Test func subagentRosterTasksForkMarkerFullMessageAndBeforeCursor() async throws {
        let roster = WorkingLedgerWatch.rosterCounts([
            "sessions": [[
                "session_id": "s-1",
                "subagents": 1,
                "background": 0,
                "tasks": [[
                    "subagent_id": "sub-9",
                    "goal": "Run unit tests",
                    "status": "running",
                    "started_at": 1_700_000_000,
                ]],
            ]],
        ])
        #expect(roster["s-1"]?.tasks.count == 1)
        #expect(roster["s-1"]?.tasks.first?.goal == "Run unit tests")

        let req = HistoryRequest(storedSessionId: "s-1", profile: "otto", limit: 40, offset: 99, order: "oldest", beforeCursor: "cur-abc")
        let (_, query) = req.core()
        #expect(query.contains(where: { $0.name == "before_cursor" && $0.value == "cur-abc" }))
        #expect(!query.contains(where: { $0.name == "offset" }))
        #expect(query.contains(where: { $0.name == "order" && $0.value == "latest" }))

        let hist = HistoryAPI.decodeSessionHistory(["count": 3, "messages": [], "fork_after_row_id": 42])
        #expect(hist.forkAfterRowId == 42)

        let client = V100FakeClient()
        client.restHandler = { _, path, _, _ in
            if path == "/api/sessions/s-1/messages/77" {
                return Data(#"{"session_id":"s-1","profile":"otto","message":{"id":77,"role":"assistant","content":"FULL_UNTRUNCATED"}}"#.utf8)
            }
            throw HTTPError(status: 404, body: nil)
        }
        let full = try await HistoryAPI.fetchMessage(client: client, storedSessionId: "s-1", messageId: 77, profile: "otto")
        #expect(full?["content"]?.string == "FULL_UNTRUNCATED")
    }

    @Test func worktreesFsRenameStatAndProfileExportDownload() async throws {
        let client = V100FakeClient()
        client.rpcHandler = { method, _ in
            if method == "session.worktrees" {
                return ["worktrees": [["path": "/tmp/wt-1", "branch": "feat/demo", "repo": "/tmp/repo", "subagent_id": "sub-1", "goal": "Fix build"]]]
            }
            return ["ok": true]
        }
        client.restHandler = { method, path, _, body in
            switch (method, path) {
            case ("GET", "/api/status"):
                return Data(#"{"fs_rename":true,"fs_rename_pending":false}"#.utf8)
            case ("POST", "/api/fs/rename"):
                let parsed = try JSONValue.parse(body ?? Data())
                #expect(parsed["name"]?.string == "renamed.txt")
                return Data(#"{"ok":true,"path":"/tmp/renamed.txt"}"#.utf8)
            case ("GET", "/api/fs/stat"):
                return Data(#"{"path":"/tmp/renamed.txt","size":128,"stamp":"s-1","mtimeMs":1700000000000}"#.utf8)
            case ("POST", "/api/profiles/otto/export/download"):
                return Data([0x1F, 0x8B, 0x08, 0x00]) // gzip header bytes
            default:
                throw HTTPError(status: 404, body: nil)
            }
        }

        let wts = try await SessionWorktreesAPI.fetch(client: client, sessionId: "s-1", profile: "otto")
        #expect(wts.count == 1)
        #expect(wts[0].branch == "feat/demo")

        let ws = ChatWorkspace(client: client, profile: "otto")
        let cap = await ws.renameCapability()
        #expect(cap.supported && !cap.pending)
        let moved = try await ws.rename(path: "/tmp/old.txt", to: "renamed.txt")
        #expect(moved == "/tmp/renamed.txt")
        let stat = try await ws.stat("/tmp/renamed.txt")
        #expect(stat?.size == 128 && stat?.stamp == "s-1")

        let archive = try await ProfileExportAPI.download(client: client, profileName: "otto")
        #expect(archive.filename == "otto-export.tar.gz")
        #expect(archive.data.starts(with: [0x1F, 0x8B]))
    }

    @Test func previewsPruneCronPrefillAndGatewayCloudBridge() async throws {
        let client = V100FakeClient()
        client.rpcHandler = { method, params in
            if method == "session.prune" {
                #expect(params["empty"]?.bool == true)
                return ["deleted": 3, "routing_deleted": 1, "skipped": 1, "skipped_ids": ["s-pinned"]]
            }
            return ["ok": true]
        }
        client.restHandler = { method, path, _, body in
            switch (method, path) {
            case ("GET", "/api/git/github-pr"):
                return Data(#"{"owner":"acme","repo":"demo","number":42,"title":"Ship v1","state":"open","draft":false,"additions":10,"deletions":2}"#.utf8)
            case ("GET", "/api/linear/issue"):
                return Data(#"{"workspace":"acme","identifier":"ENG-101","title":"Fix sync","state":"In Progress","labels":["parity"]}"#.utf8)
            case ("GET", "/api/cloud/machines"):
                return Data(#"{"accountId":"acc-1","loggedIn":true,"machines":[{"id":"ag-1","name":"Cloud Demo","status":"running","url":"https://cloud.example.com"}]}"#.utf8)
            case ("POST", "/api/cloud/agents/ag-1/token"):
                let parsed = try JSONValue.parse(body ?? Data())
                #expect(parsed["rejectedToken"]?.string == "old-tok")
                return Data(#"{"token":"fresh-tok","expiresAt":1800000000}"#.utf8)
            default:
                throw HTTPError(status: 404, body: nil)
            }
        }

        let pr = try await LinkPreviewAPI.githubPR(client: client, owner: "acme", repo: "demo", number: 42, profile: "otto")
        #expect(pr?.title == "Ship v1" && pr?.additions == 10)
        let issue = try await LinkPreviewAPI.linearIssue(client: client, workspace: "acme", identifier: "ENG-101", profile: "otto")
        #expect(issue?.identifier == "ENG-101" && issue?.labels == ["parity"])

        let pruned = try await SessionPruneAPI.prune(client: client, ids: ["s-1", "s-2", "s-3", "s-pinned"], empty: true)
        #expect(pruned.deleted == 3 && pruned.skippedIds == ["s-pinned"])

        let bp = Blueprint(json: [
            "key": "daily-digest", "title": "Daily Digest",
            "fields": [["name": "time", "type": "time", "default": "09:00"], ["name": "deliver", "type": "enum", "default": "origin"]],
            "prefill": ["time": "07:30", "deliver": "origin"],
        ])!
        let initial = JobBlueprints.initialValues(bp)
        #expect(initial["time"] == "07:30")
        #expect(initial["deliver"] == "local")

        let cloud = GatewayCloudAPI(client: client)
        let machines = try await cloud.machines()
        #expect(machines.loggedIn && machines.machines.first?.id == "ag-1")
        let token = try await cloud.mintAgentToken("ag-1", rejectedToken: "old-tok")
        #expect(token?.token == "fresh-tok")
    }
}
