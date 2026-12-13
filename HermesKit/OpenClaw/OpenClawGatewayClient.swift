// `GatewayClient` implementation for an OpenClaw Gateway (Protocol v4).
// Connects directly to any stock OpenClaw gateway (no server plugin required) and translates HQ's core
// REST/RPC/event calls into OpenClaw WebSocket RPCs (`agents.list`, `sessions.*`, `chat.*`, `exec.approval.*`,
// `models.list`, `cron.*`, `skills.status`, `config.get`).

import Foundation
import Synchronization

nonisolated final class OpenClawGatewayClient: OpenClawNativeRPC, ServerRequestAnswering, Sendable {
    let account: GatewayAccount
    let capabilities: GatewayCapabilities = .openClawStock

    private let connection: OpenClawConnection
    private let eventHub = Broadcast<GatewayEvent>()
    private let openClawEventHub = Broadcast<OpenClawServerEvent>()
    private let terminalDataHub = OpenClawTerminalDataHub()
    private let handshakeInfo = Locked<OpenClawHandshakeInfo>(.empty)
    private let handshakeHub = Broadcast<OpenClawHandshakeInfo>()
    private let stateHub = StateHub(.connecting)
    private let readyPayload = Locked<JSONValue?>(nil)
    private let failure = Locked<GatewayFailure?>(nil)
    private let retryDue = Locked<Date?>(nil)
    private let retryHub = Broadcast<Date?>()
    private let closed = Locked(false)
    private let vault: AccountVault
    private let storedKey: String
    private let storedAccessHeaders: [String: String]
    private let selfDeviceId: String

    /// Mutable runtime translation state protected by a Mutex (active runs, seq counters, pending approvals,
    /// inline attachments staged by `image.attach_bytes`, default agent metadata).
    private struct BridgeState {
        var defaultAgentId: String = "main"
        var mainKey: String = "main"
        var knownAgentIds: [String] = []
        /// Highest compatible `sessions.list` parameter tier supported by this gateway (0 = rich, 1 = standard+previews, 2 = compact, 3 = minimal).
        var sessionsListTier: [Bool: Int] = [:]
        var lists: [Bool: (id: UUID, task: Task<JSONValue, Error>)] = [:]
        var listGeneration = 0
        var seqBySession: [String: Int] = [:]
        var chat = OpenClawChatRuns()
        /// requestId -> pending OpenClaw approval (exec / plugin / system-agent)
        var pendingApprovals: [String: PendingApproval] = [:]
        /// questionId -> pending OpenClaw question bridged to HQ's native Clarify dock
        var pendingQuestions: [String: PendingQuestion] = [:]
        /// sessionKey -> pending inline image attachments staged before `prompt.submit`
        var stagedAttachments: [String: [StagedAttachment]] = [:]
        /// Bounded ring buffer of recent raw OpenClaw WS events for the Debug console.
        var recentEvents: [JSONValue] = []
        /// agentId -> last read `SOUL.md` optimistic concurrency version (for `PUT /api/profiles/{name}/soul`).
        var soulFileVersions: [String: (hash: String?, missing: Bool)] = [:]
        /// agentId -> workspace absolute path cached from `agents.list`.
        var workspaceByAgent: [String: String] = [:]
    }

    private struct PendingApproval {
        var id: String
        var sessionKey: String
        var kind: String // "exec" | "plugin" | "system-agent"
        var createdAtMs: Double
        var row: JSONValue
    }

    private struct PendingQuestion {
        var id: String
        var sessionKey: String
        var questionIds: [String]
        var multiSelectIds: Set<String>
        var optionValueByLabel: [String: [String: String]]
        var bufferedAnswers: [String: [String]] = [:]
    }

    private struct StagedAttachment {
        var id: String
        var mimeType: String
        var base64: String
        var filename: String?
    }

    private let bridge = Mutex(BridgeState())

    init(stored: StoredAccount, vault: AccountVault = .app, timing: OpenClawConnection.Timing = .standard) {
        let base = URL(string: stored.url) ?? URL(string: "https://invalid.invalid")!
        self.account = stored.gatewayAccount ?? GatewayAccount(
            id: stored.url + "|" + stored.username,
            baseURL: base,
            kind: .openclaw,
            username: nil,
            label: stored.label ?? (base.host(percentEncoded: false) ?? stored.url),
            engine: .openclaw
        )
        self.vault = vault
        self.storedKey = stored.key
        self.storedAccessHeaders = stored.accessHeaders

        let creds = stored.openclaw ?? OpenClawCredentials(
            devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
            clientId: OpenClawDeviceIdentity.defaultClientId()
        )
        self.selfDeviceId = (try? OpenClawDeviceIdentity(privateKeyData: creds.devicePrivateKey))?.deviceId ?? ""

        let events = eventHub
        let handshakeLock = handshakeInfo
        let handshakes = handshakeHub
        let states = stateHub
        let readyLock = readyPayload
        let failureLock = failure
        let retryLock = retryDue
        let retries = retryHub

        // Weak-ref box so connection callbacks never retain the client in a cycle.
        final class WeakClient: @unchecked Sendable { weak var value: OpenClawGatewayClient? }
        let box = WeakClient()

        let callbacks = OpenClawConnection.Callbacks(
            onReady: { hello in
                let info = hello.info
                handshakeLock.set(info)
                handshakes.yield(info)
                let syntheticReady = JSONValue.object([
                    "engine": .string("openclaw"),
                    "version": .string(hello.serverVersion),
                    "replay_epoch": .string(hello.connId.isEmpty ? UUID().uuidString : hello.connId),
                    "heartbeat": .bool(true),
                ])
                box.value?.resetListFlights()
                readyLock.set(syntheticReady)
                events.yield(GatewayEvent(type: "gateway.ready", sessionId: "", seq: nil, payload: syntheticReady))
                Task { await box.value?.hydratePendingApprovalsAndQuestions() }
            },
            onEvent: { name, payload, seq in
                box.value?.handleOpenClawEvent(name: name, payload: payload, seq: seq)
            },
            onState: { state in
                states.set(state)
            },
            onFailure: { err in
                failureLock.set(err)
            },
            onRetryDue: { due in
                retryLock.set(due)
                retries.yield(due)
            },
            onDeviceToken: { token in
                box.value?.persistDeviceToken(token)
            }
        )

        self.connection = OpenClawConnection(
            base: base,
            credentials: creds,
            accessHeaders: stored.accessHeaders,
            timing: timing,
            callbacks: callbacks
        )
        box.value = self

        Task { await self.connection.start() }
    }

    deinit {
        if !closed.value {
            let conn = connection
            Task { await conn.shutdown() }
        }
    }

    // MARK: GatewayClient lifecycle & state

    var openClawAccessHeaders: [String: String] { storedAccessHeaders }

    var openClawDefaultSessionKey: String {
        bridge.withLock { "agent:\($0.defaultAgentId):\($0.mainKey)" }
    }

    var openClawSelfDeviceId: String { selfDeviceId }

    var state: ConnectionState { stateHub.value }
    var connectionState: ConnectionState { stateHub.value }
    var isShutDown: Bool { closed.value }
    var latestReady: JSONValue? { readyPayload.value }
    var lastFailure: GatewayFailure? { failure.value }
    var nextRetry: Date? { retryDue.value }

    func events() -> AsyncStream<GatewayEvent> { eventHub.subscribe() }
    func events(matching types: Set<String>) -> AsyncStream<GatewayEvent> {
        eventHub.subscribe(where: { types.contains($0.type) })
    }
    func events(where predicate: @escaping @Sendable (GatewayEvent) -> Bool) -> AsyncStream<GatewayEvent> {
        eventHub.subscribe(where: predicate)
    }
    func connectionStates() -> AsyncStream<ConnectionState> { stateHub.subscribe() }
    func retryChanges() -> AsyncStream<Date?> { retryHub.subscribe() }

    func reconnectNow() {
        guard !closed.value else { return }
        Task { await connection.reconnectNow() }
    }

    func appDidBecomeActive() {
        guard !closed.value else { return }
        Task { await connection.becameActive() }
    }

    func appDidEnterBackground() {
        guard !closed.value else { return }
        Task { await connection.enteredBackground() }
    }

    func holdThroughBackground(_ on: Bool) {
        guard !closed.value else { return }
        Task { await connection.setHoldBackground(on) }
    }

    func compatibility() async -> GatewayCompatibility { .compatible }

    func shutdown() {
        let already = closed.mutate { was -> Bool in
            if was { return true }
            was = true
            return false
        }
        guard !already else { return }
        resetListFlights()
        eventHub.finish()
        openClawEventHub.finish()
        terminalDataHub.finish()
        handshakeHub.finish()
        stateHub.finish()
        retryHub.finish()
        Task { await connection.shutdown() }
    }

    // MARK: OpenClawNativeRPC

    var openClawHandshake: OpenClawHandshakeInfo { handshakeInfo.value }

    func handshakeUpdates() -> AsyncStream<OpenClawHandshakeInfo> {
        handshakeHub.subscribe(first: handshakeInfo.value)
    }

    func openClawEvents(matching names: Set<String>) -> AsyncStream<OpenClawServerEvent> {
        if names.isEmpty {
            return openClawEventHub.subscribe()
        }
        return openClawEventHub.subscribe(where: { names.contains($0.name) })
    }

    func terminalDataStream() -> AsyncStream<OpenClawTerminalDataChunk> {
        terminalDataHub.subscribe()
    }

    func openClawRecentEvents() -> [JSONValue] {
        bridge.withLock { $0.recentEvents }
    }

    /// Sends a raw OpenClaw Protocol v4 WebSocket RPC directly (used by OpenClaw-native screens).
    func openClawRequest(_ method: String, params: JSONValue = .object([:]),
                         timeout: Duration = .seconds(30), requestId: String? = nil) async throws -> JSONValue {
        if closed.value { throw RPCError.notSent(.connectionChanged) }
        return try await connection.request(method, params: params, timeout: timeout, requestId: requestId)
    }

    // MARK: ServerRequestAnswering (bridges OpenClaw `question.*` into HQ's native QuestionDockView)

    var declinesNotShown: Bool { false }

    @discardableResult
    func respond(serverRequest id: String, result: JSONValue) async throws -> Int {
        if closed.value { throw RPCError.notSent(.connectionChanged) }
        guard id.hasPrefix("ocq:") else { return 0 }
        let qid = String(id.dropFirst(4))
        // Empty result object `{}` is HQ's `skipClarify` signal -> cancel the OpenClaw question.
        if (result.object ?? [:]).isEmpty {
            _ = try await connection.request("question.resolve", params: .object([
                "id": .string(qid),
                "cancel": .bool(true),
            ]), timeout: .seconds(20))
            bridge.withLock { _ = $0.pendingQuestions.removeValue(forKey: qid) }
        }
        return 0
    }

    @discardableResult
    func fail(serverRequest id: String, code: Int, message: String) async throws -> Int {
        if closed.value { throw RPCError.notSent(.connectionChanged) }
        guard id.hasPrefix("ocq:") else { return 0 }
        let qid = String(id.dropFirst(4))
        _ = try? await connection.request("question.resolve", params: .object([
            "id": .string(qid),
            "cancel": .bool(true),
        ]), timeout: .seconds(15))
        bridge.withLock { _ = $0.pendingQuestions.removeValue(forKey: qid) }
        return 0
    }

    private func defaultAgent() -> String {
        bridge.withLock { $0.defaultAgentId }
    }

    private func resolveAgentId(from query: [URLQueryItem], explicit: String? = nil) -> String {
        if let explicit, !explicit.isEmpty, explicit != "all", explicit != "default" { return explicit }
        if let q = query.first(where: { $0.name == "profile" })?.value,
           !q.isEmpty, q != "all", q != "default" {
            return q
        }
        return defaultAgent()
    }

    // MARK: REST translation

    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        try await rest(method, path, query: query, body: body, timeout: 30)
    }

    func rest(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data?,
              timeout: TimeInterval) async throws -> Data {
        if closed.value { throw GatewayFailure.connectionChanged }
        let dur = Duration.seconds(min(max(timeout, 1), 120))
        let verb = method.uppercased()

        // GET /api/profiles
        if verb == "GET", path == "/api/profiles" {
            let result = try await fetchProfilesList(timeout: dur)
            return try result.encoded()
        }

        // GET / PUT /api/profiles/{name}/soul
        if path.hasPrefix("/api/profiles/"), path.hasSuffix("/soul") {
            let rawName = String(path.dropFirst("/api/profiles/".count).dropLast("/soul".count))
            let agentId = resolveAgentId(from: query, explicit: rawName.removingPercentEncoding ?? rawName)
            if verb == "GET" {
                let res = try await connection.request("agents.files.get", params: .object([
                    "agentId": .string(agentId),
                    "name": .string("SOUL.md"),
                ]), timeout: dur)
                let file = res["file"] ?? res
                let missing = file["missing"]?.bool ?? false
                let hash = RosterText.trimmed(file["hash"])
                bridge.withLock { $0.soulFileVersions[agentId] = (hash: hash, missing: missing) }
                return try JSONValue.object([
                    "content": .string(file["content"]?.string ?? ""),
                    "exists": .bool(!missing),
                ]).encoded()
            }
            if verb == "PUT" {
                let bodyJSON = body.flatMap { try? JSONValue.parseFast($0) }
                let content = bodyJSON?["content"]?.string ?? ""
                var version = bridge.withLock { $0.soulFileVersions[agentId] }
                if version == nil {
                    if let current = try? await connection.request("agents.files.get", params: .object([
                        "agentId": .string(agentId),
                        "name": .string("SOUL.md"),
                    ]), timeout: .seconds(15)) {
                        let f = current["file"] ?? current
                        version = (hash: RosterText.trimmed(f["hash"]), missing: f["missing"]?.bool ?? false)
                    }
                }
                var setParams: [String: JSONValue] = [
                    "agentId": .string(agentId),
                    "name": .string("SOUL.md"),
                    "content": .string(content),
                ]
                if let version {
                    // `AgentsFilesSetParamsSchema` forbids sending both `expectedHash` and `expectedMissing`.
                    if version.missing {
                        setParams["expectedMissing"] = .bool(true)
                    } else if let h = version.hash, h.count >= 64 {
                        setParams["expectedHash"] = .string(h)
                    }
                }
                let saved = try await connection.request("agents.files.set", params: .object(setParams), timeout: dur)
                let savedFile = saved["file"] ?? saved
                if let newHash = RosterText.trimmed(savedFile["hash"]) {
                    bridge.withLock { $0.soulFileVersions[agentId] = (hash: newHash, missing: false) }
                }
                return Data("{\"ok\":true}".utf8)
            }
        }

        // DELETE /api/profiles/{name}
        if verb == "DELETE", path.hasPrefix("/api/profiles/"), !path.dropFirst("/api/profiles/".count).contains("/") {
            let rawName = String(path.dropFirst("/api/profiles/".count))
            let agentId = rawName.removingPercentEncoding ?? rawName
            var delParams: [String: JSONValue] = ["agentId": .string(agentId)]
            let bodyJSON = body.flatMap { try? JSONValue.parseFast($0) }
            if let df = bodyJSON?["delete_files"]?.bool ?? bodyJSON?["deleteFiles"]?.bool {
                delParams["deleteFiles"] = .bool(df)
            } else if let q = query.first(where: { $0.name == "delete_files" || $0.name == "deleteFiles" })?.value {
                delParams["deleteFiles"] = .bool(q != "false" && q != "0")
            }
            let res = try await connection.request("agents.delete", params: .object(delParams), timeout: dur)
            bridge.withLock {
                _ = $0.soulFileVersions.removeValue(forKey: agentId)
                _ = $0.workspaceByAgent.removeValue(forKey: agentId)
            }
            eventHub.yield(GatewayEvent(type: "profiles.changed", sessionId: "", seq: nil, payload: .object([:])))
            var out: [String: JSONValue] = ["ok": .bool(true), "agentId": .string(agentId)]
            if let bindings = res["removedBindings"] { out["removedBindings"] = bindings }
            if let failed = res["failed"] { out["failed"] = failed }
            if let purgeFailed = res["purgeFailed"] { out["purgeFailed"] = purgeFailed }
            return try JSONValue.object(out).encoded()
        }

        // PATCH /api/profiles/{name} (display name update — OpenClaw `agents.update` NEVER renames `agentId`)
        if verb == "PATCH", path.hasPrefix("/api/profiles/"), !path.dropFirst("/api/profiles/".count).contains("/") {
            let rawName = String(path.dropFirst("/api/profiles/".count))
            let agentId = rawName.removingPercentEncoding ?? rawName
            let bodyJSON = body.flatMap { try? JSONValue.parseFast($0) }
            let newDisplayName = bodyJSON?["new_name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !newDisplayName.isEmpty else {
                throw HTTPError(status: 400, body: "Agent name cannot be empty.")
            }
            _ = try await connection.request("agents.update", params: .object([
                "agentId": .string(agentId),
                "name": .string(newDisplayName),
            ]), timeout: dur)
            eventHub.yield(GatewayEvent(type: "profiles.changed", sessionId: "", seq: nil, payload: .object([:])))
            // Return `name: agentId` (preserving the immutable agent ID!) alongside the updated `display_name`.
            return try JSONValue.object([
                "name": .string(agentId),
                "display_name": .string(newDisplayName),
                "ok": .bool(true),
            ]).encoded()
        }

        // GET /api/profiles/sessions/sidebar or /api/profiles/sessions
        if verb == "GET", path == "/api/profiles/sessions/sidebar" || path == "/api/profiles/sessions" {
            let archivedOnly = query.first(where: { $0.name == "archived" })?.value == "only"
            let needsAgents = bridge.withLock { $0.knownAgentIds.isEmpty }
            async let agentsTask: JSONValue? = needsAgents
                ? (try? await connection.request("agents.list", params: .object([:]), timeout: .seconds(6)))
                : nil
            async let sessionsTask = fetchOpenClawSessions(archivedOnly: archivedOnly, timeout: dur)
            async let groupsTask: JSONValue? = path == "/api/profiles/sessions/sidebar"
                ? (try? await connection.request("sessions.groups.list", params: .object([:]), timeout: .seconds(6)))
                : nil
            if let agentsPayload = await agentsTask {
                recordAgentsMetadata(from: agentsPayload)
            }
            let sessions = try await sessionsTask
            let groups = await groupsTask
            let (defId, mainKey, knownAgents) = bridge.withLock { ($0.defaultAgentId, $0.mainKey, $0.knownAgentIds) }
            let sidebar = OpenClawTranslation.sidebarPayload(
                sessionsPayload: sessions,
                defaultAgentId: defId,
                mainKey: mainKey,
                groupsPayload: groups,
                archivedOnly: archivedOnly,
                synthesizedMainAgentIds: archivedOnly ? [] : knownAgents
            )
            if path == "/api/profiles/sessions" {
                return try (sidebar["recents"] ?? .object(["sessions": .array([])])).encoded()
            }
            return try sidebar.encoded()
        }

        // GET /api/sessions/search?q=<q>&profile=<p>
        if verb == "GET", path == "/api/sessions/search" {
            let q = query.first(where: { $0.name == "q" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !q.isEmpty else { return Data("{\"results\":[]}".utf8) }
            var params: [String: JSONValue] = ["query": .string(q), "limit": .number(25)]
            if let profile = query.first(where: { $0.name == "profile" })?.value,
               !profile.isEmpty, profile != "all", profile != "default" {
                params["agentId"] = .string(profile)
            }
            let res = try await connection.request("sessions.search", params: .object(params), timeout: dur)
            return try OpenClawTranslation.sessionSearchPayload(from: res).encoded()
        }

        // GET /api/sessions/{id}/messages
        if verb == "GET", path.hasPrefix("/api/sessions/"), path.hasSuffix("/messages") {
            let rawId = String(path.dropFirst("/api/sessions/".count).dropLast("/messages".count))
            let sessionKey = rawId.removingPercentEncoding ?? rawId
            let limit = query.first(where: { $0.name == "limit" })?.value.flatMap(Int.init)
            let offset = query.first(where: { $0.name == "offset" })?.value.flatMap(Int.init) ?? 0
            let order = query.first(where: { $0.name == "order" })?.value ?? "latest"
            let profile = query.first(where: { $0.name == "profile" })?.value
            var params: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
            if let limit { params["limit"] = .number(Double(min(limit, 1000))) }
            if offset > 0 { params["offset"] = .number(Double(offset)) }
            if sessionKey == "global", let profile, !profile.isEmpty { params["agentId"] = .string(profile) }
            let history = try await connection.request("chat.history", params: .object(params), timeout: dur)
            let page = OpenClawTranslation.historyPage(
                sessionKey: sessionKey,
                profile: profile,
                payload: history,
                requestedLimit: limit,
                requestedOffset: offset,
                requestedOrder: order
            )
            return try page.encoded()
        }

        // PATCH /api/sessions/{id} (rename / pin / archive / unread / snooze / custom group)
        if verb == "PATCH", path.hasPrefix("/api/sessions/") {
            let rawId = String(path.dropFirst("/api/sessions/".count))
            let sessionKey = rawId.removingPercentEncoding ?? rawId
            let bodyJSON = body.flatMap { try? JSONValue.parseFast($0) }
            var params: [String: JSONValue] = ["key": .string(sessionKey)]
            if let title = bodyJSON?["title"] {
                params["label"] = title.isNull ? .null : .string(title.string ?? "")
            }
            if let pinned = bodyJSON?["pinned"]?.bool { params["pinned"] = .bool(pinned) }
            if let archived = bodyJSON?["archived"]?.bool { params["archived"] = .bool(archived) }
            if let unread = bodyJSON?["unread"]?.bool { params["unread"] = .bool(unread) }
            if let snoozed = bodyJSON?["snoozed_until"] {
                if snoozed.isNull {
                    params["snoozedUntil"] = .null
                } else if let secs = snoozed.double {
                    let ms = max(1, Int((secs * 1000.0).rounded()))
                    params["snoozedUntil"] = .number(Double(ms))
                }
            }
            if let category = bodyJSON?["category"] {
                params["category"] = category.isNull ? .null : .string(category.string ?? "")
            }
            _ = try await connection.request("sessions.patch", params: .object(params), timeout: dur)
            eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
            return Data("{\"ok\":true}".utf8)
        }

        // DELETE /api/sessions/{id}
        if verb == "DELETE", path.hasPrefix("/api/sessions/") {
            let rawId = String(path.dropFirst("/api/sessions/".count))
            let sessionKey = rawId.removingPercentEncoding ?? rawId
            _ = try await connection.request("sessions.delete", params: .object(["key": .string(sessionKey)]), timeout: dur)
            eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
            return Data("{\"ok\":true}".utf8)
        }

        // GET /api/status
        if verb == "GET", path == "/api/status" {
            let version = readyPayload.value?["version"]?.string ?? "openclaw"
            return try JSONValue.object([
                "ok": .bool(true),
                "engine": .string("openclaw"),
                "version": .string(version),
            ]).encoded()
        }

        // GET /api/config
        if verb == "GET", path == "/api/config" {
            if let cfg = try? await connection.request("config.get", params: .object([:]), timeout: dur) {
                return try cfg.encoded()
            }
            return Data("{}".utf8)
        }

        // GET /api/model/options
        if verb == "GET", path == "/api/model/options" {
            let models = try await connection.request("models.list", params: .object([:]), timeout: dur)
            return try OpenClawTranslation.modelOptionsPayload(from: models).encoded()
        }

        // POST /api/model/set (set or clear agent default model; empty/null clears override to inherit default)
        if verb == "POST", path == "/api/model/set" {
            let bodyJSON = body.flatMap { try? JSONValue.parseFast($0) }
            let agentId = resolveAgentId(from: query)
            let model = RosterText.trimmed(bodyJSON?["model"]) ?? ""
            let provider = RosterText.trimmed(bodyJSON?["provider"]) ?? ""
            let modelValue: JSONValue
            if model.isEmpty || bodyJSON?["model"]?.isNull == true {
                modelValue = .null
            } else {
                let modelRef = (!provider.isEmpty && provider != "openclaw" && !model.contains("/"))
                    ? "\(provider)/\(model)" : model
                modelValue = .string(modelRef)
            }
            var updateParams: [String: JSONValue] = [
                "agentId": .string(agentId),
                "model": modelValue,
            ]
            if let runtime = RosterText.trimmed(bodyJSON?["agentRuntime"] ?? bodyJSON?["agent_runtime"]), !runtime.isEmpty {
                updateParams["agentRuntime"] = .string(runtime)
            }
            _ = try await connection.request("agents.update", params: .object(updateParams), timeout: dur)
            eventHub.yield(GatewayEvent(type: "profiles.changed", sessionId: "", seq: nil, payload: .object([:])))
            return try JSONValue.object([
                "ok": .bool(true),
                "model": modelValue,
                "provider": .string(provider),
            ]).encoded()
        }

        // Cron Jobs CRUD + runs + delivery targets + blueprints
        if verb == "GET", path == "/api/cron/jobs" {
            let jobs = try await openClawCronJobs(timeout: dur)
            let filter = query.first(where: { $0.name == "profile" })?.value
            return try OpenClawTranslation.cronJobsPayload(from: .array(jobs), profileFilter: filter, defaultAgentId: defaultAgent()).encoded()
        }

        if verb == "POST", path == "/api/cron/jobs" {
            let bodyJSON = body.flatMap { try? JSONValue.parseFast($0) } ?? .object([:])
            let profile = query.first(where: { $0.name == "profile" })?.value
            let addParams = OpenClawTranslation.openClawCronAddParams(from: bodyJSON, profile: profile)
            let created = try await connection.request("cron.add", params: addParams, timeout: dur)
            let rawJob = created["job"] ?? created
            eventHub.yield(GatewayEvent(type: "cron.changed", sessionId: "", seq: nil, payload: .object([:])))
            if let mapped = OpenClawTranslation.cronJobObject(from: rawJob, defaultAgentId: defaultAgent()) {
                return try mapped.encoded()
            }
            return try rawJob.encoded()
        }

        if verb == "GET", path == "/api/cron/delivery-targets" {
            let ch = try? await connection.request("channels.status", params: .object(["probe": .bool(false)]), timeout: dur)
            return try OpenClawTranslation.cronDeliveryTargetsPayload(fromChannelsStatus: ch).encoded()
        }

        if verb == "GET", path == "/api/cron/blueprints" {
            return Data("{\"blueprints\":[]}".utf8)
        }

        if path.hasPrefix("/api/cron/jobs/") {
            let tail = String(path.dropFirst("/api/cron/jobs/".count))
            let parts = tail.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if let rawId = parts.first, !rawId.isEmpty {
                let jobId = rawId.removingPercentEncoding ?? rawId
                let action = parts.count > 1 ? parts[1] : nil

                if verb == "GET", action == nil {
                    do {
                        let res = try await connection.request("cron.get", params: .object(["id": .string(jobId)]), timeout: dur)
                        let rawJob = res["job"] ?? res
                        if let mapped = OpenClawTranslation.cronJobObject(from: rawJob, defaultAgentId: defaultAgent()) {
                            return try mapped.encoded()
                        }
                    } catch let err where OpenClawErrors.isUnknownMethod(err) {
                        let jobs = try await openClawCronJobs(timeout: dur, through: jobId)
                        if let match = jobs.first(where: { ($0["id"]?.string ?? $0["jobId"]?.string) == jobId }),
                           let mapped = OpenClawTranslation.cronJobObject(from: match, defaultAgentId: defaultAgent()) {
                            return try mapped.encoded()
                        }
                    }
                    throw HTTPError(status: 404, body: "Job not found: \(jobId)")
                }

                if verb == "GET", action == "runs" {
                    let limit = query.first(where: { $0.name == "limit" })?.value.flatMap(Int.init) ?? 20
                    let runs = try await connection.request("cron.runs", params: .object([
                        "scope": .string("job"),
                        "id": .string(jobId),
                        "limit": .number(Double(min(max(limit, 1), 200))),
                    ]), timeout: dur)
                    let profile = query.first(where: { $0.name == "profile" })?.value
                    return try OpenClawTranslation.cronRunsPayload(from: runs, jobId: jobId, defaultProfile: profile).encoded()
                }

                if verb == "PUT", action == nil {
                    let bodyJSON = body.flatMap { try? JSONValue.parseFast($0) } ?? .object([:])
                    let (patch, expectedRev) = OpenClawTranslation.openClawCronUpdatePatch(from: bodyJSON)
                    var reqParams: [String: JSONValue] = [
                        "id": .string(jobId),
                        "patch": patch,
                    ]
                    if let expectedRev, !expectedRev.isEmpty {
                        reqParams["expectedConfigRevision"] = .string(expectedRev)
                    }
                    let updated = try await connection.request("cron.update", params: .object(reqParams), timeout: dur)
                    let rawJob = updated["job"] ?? updated
                    eventHub.yield(GatewayEvent(type: "cron.changed", sessionId: "", seq: nil, payload: .object([:])))
                    if let mapped = OpenClawTranslation.cronJobObject(from: rawJob, defaultAgentId: defaultAgent()) {
                        return try mapped.encoded()
                    }
                    return try rawJob.encoded()
                }

                if verb == "POST", action == "pause" || action == "resume" {
                    let enabled = action == "resume"
                    let updated = try await connection.request("cron.update", params: .object([
                        "id": .string(jobId),
                        "patch": .object(["enabled": .bool(enabled)]),
                    ]), timeout: dur)
                    let rawJob = updated["job"] ?? updated
                    eventHub.yield(GatewayEvent(type: "cron.changed", sessionId: "", seq: nil, payload: .object([:])))
                    if let mapped = OpenClawTranslation.cronJobObject(from: rawJob, defaultAgentId: defaultAgent()) {
                        return try mapped.encoded()
                    }
                    return try rawJob.encoded()
                }

                if verb == "POST", action == "trigger" {
                    _ = try await connection.request("cron.run", params: .object([
                        "id": .string(jobId),
                        "mode": .string("force"),
                    ]), timeout: dur)
                    eventHub.yield(GatewayEvent(type: "cron.changed", sessionId: "", seq: nil, payload: .object([:])))
                    if let res = try? await connection.request("cron.get", params: .object(["id": .string(jobId)]), timeout: dur) {
                        let rawJob = res["job"] ?? res
                        if let mapped = OpenClawTranslation.cronJobObject(from: rawJob, defaultAgentId: defaultAgent()) {
                            return try mapped.encoded()
                        }
                    }
                    return try JSONValue.object(["id": .string(jobId), "ok": .bool(true)]).encoded()
                }

                if verb == "DELETE", action == nil {
                    _ = try await connection.request("cron.remove", params: .object(["id": .string(jobId)]), timeout: dur)
                    eventHub.yield(GatewayEvent(type: "cron.changed", sessionId: "", seq: nil, payload: .object([:])))
                    return Data("{\"ok\":true}".utf8)
                }
            }
        }

        // GET /api/skills & PUT /api/skills/toggle
        if verb == "GET", path == "/api/skills" {
            let aid = query.first(where: { $0.name == "profile" })?.value
            var params: [String: JSONValue] = [:]
            if let aid, !aid.isEmpty, aid != "all", aid != "default" { params["agentId"] = .string(aid) }
            let skills = try await connection.request("skills.status", params: .object(params), timeout: dur)
            return try OpenClawTranslation.skillsPayload(from: skills).encoded()
        }

        if verb == "PUT", path == "/api/skills/toggle" {
            let bodyJSON = body.flatMap { try? JSONValue.parseFast($0) }
            let skillKey = bodyJSON?["skill_key"]?.string ?? bodyJSON?["name"]?.string ?? ""
            let enabled = bodyJSON?["enabled"]?.bool ?? true
            _ = try await connection.request("skills.update", params: .object([
                "skillKey": .string(skillKey),
                "enabled": .bool(enabled),
            ]), timeout: dur)
            return Data("{\"ok\":true}".utf8)
        }

        // GET /api/analytics/usage (usage.cost + sessions.usage)
        if verb == "GET", path == "/api/analytics/usage" {
            let days = query.first(where: { $0.name == "days" })?.value.flatMap(Int.init) ?? 30
            let range = days <= 7 ? "7d" : (days <= 30 ? "30d" : (days <= 90 ? "90d" : "1y"))
            let explicitAgent = query.first(where: { $0.name == "profile" })?.value
                .flatMap { ($0.isEmpty || $0 == "all" || $0 == "default") ? nil : $0 }

            var costParams: [String: JSONValue] = ["days": .number(Double(days))]
            var sessionsParams: [String: JSONValue] = ["range": .string(range), "limit": .number(1000)]
            if let explicitAgent {
                costParams["agentId"] = .string(explicitAgent)
                sessionsParams["agentId"] = .string(explicitAgent)
            } else {
                // Only send `agentScope: "all"` when neither `agentId` nor `key` is set (2026.10.2 rule).
                costParams["agentScope"] = .string("all")
                sessionsParams["agentScope"] = .string("all")
            }

            var cost: JSONValue?
            var costError: Error?
            var sessions: JSONValue?
            var sessionsError: Error?

            do {
                sessions = try await connection.request("sessions.usage", params: .object(sessionsParams), timeout: dur)
            } catch {
                sessionsError = error
            }
            do {
                cost = try await connection.request("usage.cost", params: .object(costParams), timeout: dur)
            } catch {
                costError = error
            }

            // Never silently return zeroed stats when the gateway failed or refused both RPCs.
            if sessions == nil && cost == nil {
                throw sessionsError ?? costError ?? RPCError(code: -32603, message: "Usage unavailable", data: nil)
            }
            return try OpenClawTranslation.usageAnalyticsPayload(costPayload: cost, sessionsUsagePayload: sessions, days: days).encoded()
        }

        // GET /api/logs (logs.tail)
        if verb == "GET", path == "/api/logs" {
            let limit = query.first(where: { $0.name == "lines" })?.value.flatMap(Int.init) ?? 200
            let level = query.first(where: { $0.name == "level" })?.value
            let tail = try await connection.request("logs.tail", params: .object([
                "limit": .number(Double(min(max(limit, 1), 5000))),
            ]), timeout: dur)
            return try OpenClawTranslation.logsPayload(from: tail, levelFilter: level).encoded()
        }

        // Agent Workspace Files (/api/fs/default-cwd, /api/fs/list, /api/fs/read-text)
        // Note: OpenClaw `agents.workspace.*` is intentionally read-only; `/api/fs/write-text` falls through to 404.
        if verb == "GET", path == "/api/fs/default-cwd" {
            let agentId = resolveAgentId(from: query)
            var cwd = bridge.withLock { $0.workspaceByAgent[agentId] }
            if cwd == nil {
                if let agents = try? await connection.request("agents.list", params: .object([:]), timeout: .seconds(8)) {
                    recordAgentsMetadata(from: agents)
                    cwd = bridge.withLock { $0.workspaceByAgent[agentId] }
                }
            }
            return try JSONValue.object(["cwd": .string(cwd ?? "")]).encoded()
        }

        if verb == "GET", path == "/api/fs/list" {
            let agentId = resolveAgentId(from: query)
            let dir = query.first(where: { $0.name == "path" })?.value ?? ""
            var params: [String: JSONValue] = ["agentId": .string(agentId), "limit": .number(200)]
            if !dir.isEmpty, dir != "/" { params["path"] = .string(dir) }
            let listing = try await connection.request("agents.workspace.list", params: .object(params), timeout: dur)
            return try OpenClawTranslation.workspaceListPayload(from: listing).encoded()
        }

        if verb == "GET", path == "/api/fs/read-text" {
            let agentId = resolveAgentId(from: query)
            let filePath = query.first(where: { $0.name == "path" })?.value ?? ""
            let file = try await connection.request("agents.workspace.get", params: .object([
                "agentId": .string(agentId),
                "path": .string(filePath),
            ]), timeout: dur)
            return try OpenClawTranslation.workspaceReadTextPayload(from: file).encoded()
        }

        if verb == "POST", path == "/api/fs/write-text" {
            throw HTTPError(status: 404, body: "Workspace writes are not supported on OpenClaw gateway")
        }

        // Local no-op preferences sync (OpenClaw doesn't host HQ UI prefs).
        if path == "/api/ui-preferences" {
            return Data("{}".utf8)
        }

        // Unsupported Hermes-only REST routes return 404 so callers degrade gracefully.
        throw HTTPError(status: 404, body: "Not supported on OpenClaw gateway: \(path)")
    }

    func configData(_ query: [URLQueryItem], maxAge: TimeInterval) async throws -> Data {
        try await rest("GET", "/api/config", query: query, body: nil)
    }

    // MARK: JSON-RPC translation

    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        if closed.value { throw RPCError.notSent(.connectionChanged) }

        switch method {
        case "profiles.list":
            let includeSessions = params["include_sessions"]?.bool != false
            return try await fetchProfilesList(includeSessions: includeSessions, timeout: timeout)

        case "profiles.get_asset":
            return try await OpenClawBotPicture.get(params, on: self, timeout: timeout)

        case "profiles.set_asset":
            let result = try await OpenClawBotPicture.set(params, on: self, timeout: timeout)
            eventHub.yield(GatewayEvent(type: "profiles.changed", sessionId: "", seq: nil, payload: .object([:])))
            return result

        case "profiles.create":
            guard let name = RosterText.trimmed(params["name"]), !name.isEmpty else {
                throw RPCError(code: -32602, message: "missing name", data: nil)
            }
            var createParams: [String: JSONValue] = ["name": .string(name)]
            if let workspace = RosterText.trimmed(params["workspace"]), !workspace.isEmpty {
                createParams["workspace"] = .string(workspace)
            }
            if let model = RosterText.trimmed(params["model"]), !model.isEmpty {
                createParams["model"] = .string(model)
            }
            if let emoji = RosterText.trimmed(params["emoji"]), !emoji.isEmpty {
                createParams["emoji"] = .string(emoji)
            }
            if let avatar = RosterText.trimmed(params["avatar"]), !avatar.isEmpty {
                createParams["avatar"] = .string(avatar)
            }
            let created = try await connection.request("agents.create", params: .object(createParams), timeout: timeout)
            let agentId = created["agentId"]?.string ?? name
            var soulWarning: String?
            if let soul = params["soul"]?.string, !soul.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                do {
                    _ = try await connection.request("agents.files.set", params: .object([
                        "agentId": .string(agentId),
                        "name": .string("SOUL.md"),
                        "content": .string(soul),
                    ]), timeout: timeout)
                } catch {
                    soulWarning = OpenClawErrors.message(for: error)
                }
            }
            eventHub.yield(GatewayEvent(type: "profiles.changed", sessionId: "", seq: nil, payload: .object([:])))
            var out: [String: JSONValue] = [
                "ok": .bool(true),
                "name": .string(agentId),
                "profile": .string(agentId),
            ]
            if let ws = RosterText.trimmed(created["workspace"]) { out["workspace"] = .string(ws) }
            if let soulWarning { out["soul_warning"] = .string(soulWarning) }
            return .object(out)

        case "profiles.configure":
            if let agentId = RosterText.trimmed(params["name"]), !agentId.isEmpty {
                var updateParams: [String: JSONValue] = ["agentId": .string(agentId)]
                var hasRemoteChange = false
                if let displayName = RosterText.trimmed(params["ui_meta"]?["hermes-bots"]?["name"] ?? params["display_name"]), !displayName.isEmpty {
                    updateParams["name"] = .string(displayName)
                    hasRemoteChange = true
                }
                if let emoji = RosterText.trimmed(params["emoji"]), !emoji.isEmpty {
                    updateParams["emoji"] = .string(emoji)
                    hasRemoteChange = true
                }
                if let avatar = RosterText.trimmed(params["avatar"]), !avatar.isEmpty {
                    updateParams["avatar"] = .string(avatar)
                    hasRemoteChange = true
                }
                if let workspace = RosterText.trimmed(params["workspace"]), !workspace.isEmpty {
                    updateParams["workspace"] = .string(workspace)
                    hasRemoteChange = true
                }
                if let runtime = RosterText.trimmed(params["agentRuntime"] ?? params["agent_runtime"]), !runtime.isEmpty {
                    updateParams["agentRuntime"] = .string(runtime)
                    hasRemoteChange = true
                }
                if hasRemoteChange {
                    _ = try await connection.request("agents.update", params: .object(updateParams), timeout: timeout)
                    eventHub.yield(GatewayEvent(type: "profiles.changed", sessionId: "", seq: nil, payload: .object([:])))
                }
            }
            // Keep `"ui_meta": true` for meta-only writes (pin/move/alert/group) because local state is the sole
            // metadata store on OpenClaw (`BotWriteOutcome.meta` and `GroupSync.publish` require `ui_meta == true`).
            return .object([
                "ok": .bool(true),
                "applied": .object([
                    "ui_meta": .bool(true),
                    "description": .bool(false),
                ]),
            ])

        case "setup.runtime_check":
            return .object(["ok": .bool(true)])

        case "session.list":
            let sessions = try await fetchOpenClawSessions(archivedOnly: false, timeout: timeout)
            let (defId, mainKey) = bridge.withLock { ($0.defaultAgentId, $0.mainKey) }
            return OpenClawTranslation.sessionListRPC(
                sessionsPayload: sessions,
                profileFilter: params["profile"]?.string,
                titleFilter: params["title"]?.string,
                defaultAgentId: defId,
                mainKey: mainKey
            )

        case "session.create":
            let profile = params["profile"]?.string ?? bridge.withLock { $0.defaultAgentId }
            let title = params["title"]?.string
            let mainKey = bridge.withLock { $0.mainKey }
            var key: String
            if title == RosterRules.botChatTitle {
                key = OpenClawTranslation.canonicalSessionKey(agentId: profile, mainKey: mainKey)
            } else {
                let category = RosterText.trimmed(params["category"])
                var defaults: JSONValue?
                // Group defaults are write-scoped. Read them on demand, never into the shared sidebar cache.
                if let category, openClawHandshake.supportsMethod("sessions.groups.defaults"),
                   openClawHandshake.hasScope("operator.write") {
                    do {
                        let result = try await connection.request("sessions.groups.defaults", params: .object([:]), timeout: timeout)
                        defaults = result["defaults"]?.array?.first { $0["name"]?.string == category }
                    } catch where OpenClawErrors.isUnknownMethod(error) || OpenClawErrors.isMissingScope(error) {
                        // The group itself is still usable on a connection that cannot read its defaults.
                    }
                }
                let createParams = Self.newSessionParams(profile: profile, params: params, groupDefaults: defaults)
                key = createParams["key"]?.string ?? ""
                do {
                    let res = try await connection.request("sessions.create", params: .object(createParams), timeout: timeout)
                    if let returnedKey = RosterText.trimmed(res["key"] ?? res["sessionKey"]), !returnedKey.isEmpty {
                        key = returnedKey
                    }
                    eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
                } catch let err where OpenClawErrors.isUnknownMethod(err) {
                    // A legacy implicit chat cannot honor a requested group or isolated workspace.
                    if category != nil { throw err }
                    if let title, !title.isEmpty {
                        _ = try? await connection.request("sessions.patch", params: .object([
                            "key": .string(key),
                            "label": .string(title),
                        ]), timeout: timeout)
                    }
                }
            }
            return .object([
                "session_id": .string(key),
                "stored_session_id": .string(key),
                "profile": .string(profile),
            ])

        case "session.resume", "session.activate":
            let sessionKey = params["session_id"]?.string ?? ""
            guard !sessionKey.isEmpty else {
                throw RPCError(code: -32602, message: "missing session_id", data: nil)
            }
            let (active, seq, defId) = bridge.withLock {
                ($0.chat.active[sessionKey], $0.seqBySession[sessionKey] ?? 0, $0.defaultAgentId)
            }
            // A turn may have ended while the socket was offline. Check the gateway
            // before reserving Stop for it or trimming its final answer out of history.
            var state: JSONValue = ["running": .bool(active != nil)]
            if method == "session.activate", let active {
                var query: [String: JSONValue] = ["sessionKey": .string(sessionKey), "limit": 1]
                if sessionKey == "global", let profile = params["profile"]?.nonEmptyString { query["agentId"] = .string(profile) }
                let history = try? await connection.request("chat.history", params: .object(query), timeout: min(timeout, .seconds(5)))
                state = bridge.withLock { bridge in
                    guard bridge.chat.active[sessionKey] == active, (bridge.seqBySession[sessionKey] ?? 0) == seq else {
                        return ["running": .bool(bridge.chat.active[sessionKey] != nil)]
                    }
                    return bridge.chat.restore(history.flatMap(OpenClawTranslation.activeRun), session: sessionKey)
                }
            }
            emitOpenRequestsSnapshot(for: sessionKey, method: method)
            let profile = params["profile"]?.string ?? OpenClawTranslation.agentId(fromSessionKey: sessionKey, fallback: defId)
            var result = state.object ?? [:]
            result["session_id"] = .string(sessionKey)
            result["stored_session_id"] = .string(sessionKey)
            result["profile"] = .string(profile)
            result["seq"] = .number(Double(seq))
            return .object(result)

        case "session.title":
            guard let sessionKey = params["session_id"]?.string, let title = params["title"]?.string else {
                throw RPCError(code: -32602, message: "missing session_id or title", data: nil)
            }
            _ = try await connection.request("sessions.patch", params: .object([
                "key": .string(sessionKey),
                "label": .string(title),
            ]), timeout: timeout)
            eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
            return .object(["ok": .bool(true)])

        case "session.close":
            return .object(["ok": .bool(true)])

        case "image.attach_bytes":
            guard let sessionKey = params["session_id"]?.string,
                  let b64 = params["content_base64"]?.string, !b64.isEmpty else {
                throw RPCError(code: -32602, message: "missing image bytes", data: nil)
            }
            let id = "att-\(UUID().uuidString.prefix(8).lowercased())"
            let mime = params["mime_type"]?.string ?? "image/jpeg"
            let name = params["filename"]?.string ?? params["name"]?.string
            bridge.withLock {
                $0.stagedAttachments[sessionKey, default: []].append(
                    StagedAttachment(id: id, mimeType: mime, base64: b64, filename: name)
                )
            }
            return .object(["id": .string(id), "attachment_id": .string(id), "ok": .bool(true)])

        case "image.detach":
            if let sessionKey = params["session_id"]?.string {
                let targetId = params["id"]?.string ?? params["attachment_id"]?.string
                bridge.withLock {
                    if let targetId {
                        $0.stagedAttachments[sessionKey]?.removeAll { $0.id == targetId }
                    } else {
                        $0.stagedAttachments.removeValue(forKey: sessionKey)
                    }
                }
            }
            return .object(["ok": .bool(true)])

        case "prompt.submit":
            guard let sessionKey = params["session_id"]?.string, !sessionKey.isEmpty else {
                throw RPCError(code: -32602, message: "missing session_id", data: nil)
            }
            var attachments = params["attachments"]?.array ?? []
            let staged = bridge.withLock { $0.stagedAttachments.removeValue(forKey: sessionKey) ?? [] }
            for photo in staged {
                var attachment: [String: JSONValue] = [
                    "type": "image", "mimeType": .string(photo.mimeType), "content": .string(photo.base64)
                ]
                if let name = photo.filename { attachment["fileName"] = .string(name) }
                attachments.append(.object(attachment))
            }
            let send = OpenClawTranslation.chatSendParams(session: sessionKey, prompt: params, attachments: attachments)
            let res = try await connection.request("chat.send", params: send, timeout: timeout)
            if let runId = res["runId"]?.nonEmptyString {
                bridge.withLock { $0.chat.acknowledge(runId, session: sessionKey) }
            }
            return .object([
                "ok": .bool(true),
                "session_id": .string(sessionKey),
                "run_id": res["runId"] ?? .null,
            ])

        case "session.interrupt", "prompt.cancel":
            guard let sessionKey = params["session_id"]?.string, !sessionKey.isEmpty else {
                throw RPCError(code: -32602, message: "missing session_id", data: nil)
            }
            let runId = bridge.withLock { $0.chat.active[sessionKey] }
            var abortParams: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
            if let runId { abortParams["runId"] = .string(runId) }
            if sessionKey == "global", let profile = params["profile"]?.nonEmptyString { abortParams["agentId"] = .string(profile) }
            _ = try await connection.request("chat.abort", params: .object(abortParams), timeout: timeout)
            return .object(["ok": .bool(true)])

        case "approval.pending":
            let sessionKey = params["session_id"]?.string ?? ""
            let approvals: [JSONValue] = bridge.withLock { state in
                state.pendingApprovals.values
                    .filter { sessionKey.isEmpty || $0.sessionKey == sessionKey }
                    .map(\.row)
            }
            return .object(["approvals": .array(approvals)])

        case "approval.received":
            return .object(["ok": .bool(true)])

        case "approval.respond":
            guard let requestId = params["request_id"]?.string, !requestId.isEmpty else {
                throw RPCError(code: -32602, message: "missing request_id", data: nil)
            }
            let choice = params["choice"]?.string ?? "deny"
            let decision = OpenClawTranslation.openClawApprovalDecision(from: choice)
            let pending = bridge.withLock { $0.pendingApprovals[requestId] }
            let kind = pending?.kind ?? "exec"
            var resolveParams: [String: JSONValue] = [
                "id": .string(requestId),
                "kind": .string(kind),
                "decision": .string(decision),
            ]
            if let days = params["grantExpiresInDays"]?.int, days >= 1, days <= 3650 {
                resolveParams["grantExpiresInDays"] = .number(Double(days))
            }
            let res: JSONValue
            do {
                res = try await connection.request("approval.resolve", params: .object(resolveParams), timeout: timeout)
            } catch let err where OpenClawErrors.isUnknownMethod(err) {
                let fallbackMethod = kind == "plugin" ? "plugin.approval.resolve" : "exec.approval.resolve"
                res = try await connection.request(fallbackMethod, params: .object([
                    "id": .string(requestId),
                    "decision": .string(decision),
                ]), timeout: timeout)
            }
            let removed = bridge.withLock { $0.pendingApprovals.removeValue(forKey: requestId) }
            let applied = res["applied"]?.bool ?? true
            if !applied {
                eventHub.yield(GatewayEvent(
                    type: "approval.cancelled",
                    sessionId: removed?.sessionKey ?? "",
                    seq: nil,
                    payload: .object(["request_ids": .array([.string(requestId)])])
                ))
            }
            return .object(["ok": .bool(true), "applied": .bool(applied)])

        case "clarify.lock":
            guard let rawReqId = params["request_id"]?.string, rawReqId.hasPrefix("ocq:"),
                  let qid = params["question_id"]?.string, !qid.isEmpty else {
                throw RPCError(code: -32602, message: "invalid clarify.lock request", data: nil)
            }
            let openClawId = String(rawReqId.dropFirst(4))
            let answerStr: String? = params["answer"]?.isNull == true ? nil : params["answer"]?.string
            enum LockAction {
                case missing
                case buffered
                case readyToResolve([String: JSONValue])
            }
            let action: LockAction = bridge.withLock { b in
                guard var pending = b.pendingQuestions[openClawId] else { return .missing }
                let arr = OpenClawTranslation.openClawQuestionAnswerArray(
                    rawAnswer: answerStr,
                    isMultiSelect: pending.multiSelectIds.contains(qid),
                    valueByLabel: pending.optionValueByLabel[qid] ?? [:]
                )
                pending.bufferedAnswers[qid] = arr
                b.pendingQuestions[openClawId] = pending
                let allDone = pending.questionIds.allSatisfy { pending.bufferedAnswers[$0] != nil }
                if allDone {
                    var answersObj: [String: JSONValue] = [:]
                    for (k, vals) in pending.bufferedAnswers {
                        answersObj[k] = .array(vals.map(JSONValue.string))
                    }
                    return .readyToResolve(answersObj)
                }
                return .buffered
            }
            switch action {
            case .missing:
                return .object(["status": .string("expired")])
            case .buffered:
                return .object(["status": .string("locked")])
            case .readyToResolve(let answersObj):
                do {
                    _ = try await connection.request("question.resolve", params: .object([
                        "id": .string(openClawId),
                        "answers": .object(["answers": .object(answersObj)]),
                    ]), timeout: timeout)
                    bridge.withLock { _ = $0.pendingQuestions.removeValue(forKey: openClawId) }
                    return .object(["status": .string("resolved")])
                } catch {
                    bridge.withLock { $0.pendingQuestions[openClawId]?.bufferedAnswers.removeAll() }
                    throw error
                }
            }

        case "config.get":
            return (try? await connection.request("config.get", params: .object([:]), timeout: timeout)) ?? .object([:])

        case "model.options":
            let models = try await connection.request("models.list", params: .object([:]), timeout: timeout)
            return OpenClawTranslation.modelOptionsPayload(from: models)

        case "config.set":
            let key = params["key"]?.string?.lowercased() ?? ""
            let value = params["value"]?.string ?? ""
            let sessionKey = params["session_id"]?.string ?? ""
            if key == "model", !sessionKey.isEmpty, !value.isEmpty {
                let modelRef = OpenClawTranslation.openClawModelRef(fromConfigValue: value)
                _ = try await connection.request("sessions.patch", params: .object([
                    "key": .string(sessionKey),
                    "model": .string(modelRef),
                ]), timeout: timeout)
                eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
                return .object(["ok": .bool(true), "model": .string(modelRef)])
            }
            if key == "reasoning", !sessionKey.isEmpty {
                let level = OpenClawTranslation.openClawThinkingLevel(from: value)
                _ = try await connection.request("sessions.patch", params: .object([
                    "key": .string(sessionKey),
                    "thinkingLevel": .string(level),
                ]), timeout: timeout)
                return .object(["ok": .bool(true), "reasoning": .string(level)])
            }
            // Other Hermes-specific session config keys (e.g. "fast") are no-ops on stock OpenClaw.
            return .object(["ok": .bool(true)])

        case "session.reset":
            guard let sessionKey = params["session_id"]?.string, !sessionKey.isEmpty else {
                throw RPCError(code: -32602, message: "missing session_id", data: nil)
            }
            _ = try await connection.request("sessions.reset", params: .object([
                "key": .string(sessionKey),
            ]), timeout: timeout)
            eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
            return .object(["ok": .bool(true)])

        case "session.compress":
            guard let sessionKey = params["session_id"]?.string, !sessionKey.isEmpty else {
                throw RPCError(code: -32602, message: "missing session_id", data: nil)
            }
            let res = try await connection.request("sessions.compact", params: .object([
                "key": .string(sessionKey),
            ]), timeout: timeout)
            eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
            let compacted = res["compacted"]?.bool ?? true
            let headline = compacted ? "Session compacted on OpenClaw." : (res["reason"]?.string ?? "Nothing to compact.")
            return .object([
                "status": .string("ok"),
                "summary": .object([
                    "headline": .string(headline),
                    "noop": .bool(!compacted),
                ]),
            ])

        case "slash.exec":
            let rawCommand = (params["command"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let args = (params["args"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let command = rawCommand.lowercased()
            let sessionKey = params["session_id"]?.string ?? ""
            if (command == "reset" || command == "clear"), !sessionKey.isEmpty {
                _ = try await connection.request("sessions.reset", params: .object([
                    "key": .string(sessionKey),
                ]), timeout: timeout)
                eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
                return .object(["output": .string("Session reset on OpenClaw.")])
            }
            if (command == "compact" || command == "compress"), !sessionKey.isEmpty {
                _ = try await connection.request("sessions.compact", params: .object([
                    "key": .string(sessionKey),
                ]), timeout: timeout)
                eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
                return .object(["output": .string("Session compacted on OpenClaw.")])
            }
            if (command == "steer" || command == "redirect"), !sessionKey.isEmpty, !args.isEmpty {
                let queueMode = command == "redirect" ? "interrupt" : "steer"
                _ = try await connection.request("chat.send", params: .object([
                    "sessionKey": .string(sessionKey),
                    "message": .string(args),
                    "queueMode": .string(queueMode),
                    "idempotencyKey": .string(UUID().uuidString),
                ]), timeout: timeout)
                return .object(["output": .string(command == "redirect" ? "Redirected active run." : "Steered active run.")])
            }
            // Forward other native OpenClaw slash commands (/btw, /fast, /verbose, /usage, /agents, etc.) through chat.send.
            if !sessionKey.isEmpty, !rawCommand.isEmpty {
                let fullSlash = args.isEmpty ? "/\(rawCommand)" : "/\(rawCommand) \(args)"
                _ = try await connection.request("chat.send", params: .object([
                    "sessionKey": .string(sessionKey),
                    "message": .string(fullSlash),
                    "idempotencyKey": .string(UUID().uuidString),
                ]), timeout: timeout)
                return .object(["output": .string("Sent \(fullSlash) to OpenClaw.")])
            }
            throw RPCError(code: -32601, message: "slash command not supported on OpenClaw: /\(command)", data: nil)

        case "openclaw.debug.events":
            let events = bridge.withLock { $0.recentEvents }
            return .object(["events": .array(events)])

        case "session.foreign.list":
            var listParams: [String: JSONValue] = ["allowPartialResults": .bool(true)]
            if let limit = params["limit"]?.int, limit >= 1 { listParams["limitPerHost"] = .number(Double(limit)) }
            if let catalogId = RosterText.trimmed(params["catalogId"]), !catalogId.isEmpty {
                listParams["catalogId"] = .string(catalogId)
            }
            if let search = RosterText.trimmed(params["search"] ?? params["query"]), !search.isEmpty {
                listParams["search"] = .string(search)
            }
            if let profile = RosterText.trimmed(params["profile"]), !profile.isEmpty, profile != "all" {
                listParams["agentId"] = .string(profile)
            }
            if let cursors = params["cursors"], cursors.object != nil {
                listParams["cursors"] = cursors
            }
            let sourceFilter = RosterText.trimmed(params["source"])?.lowercased()
            let includeArchived = params["include_archived"]?.bool ?? false
            let catalog = try await connection.request("sessions.catalog.list", params: .object(listParams), timeout: timeout)
            return OpenClawTranslation.foreignSessionsListPayload(
                from: catalog,
                sourceFilter: sourceFilter,
                includeArchived: includeArchived
            )

        case "session.foreign.preview":
            let rawHandle = params["id"]?.string ?? ""
            guard let handle = OpenClawTranslation.CatalogHandle.decode(rawHandle) else {
                throw RPCError(code: -32602, message: "invalid catalog session id", data: nil)
            }
            var readParams: [String: JSONValue] = [
                "catalogId": .string(handle.catalogId),
                "hostId": .string(handle.hostId),
                "threadId": .string(handle.threadId),
                "limit": .number(100),
            ]
            if let sourceHome = handle.sourceHomeId, !sourceHome.isEmpty {
                readParams["sourceHomeId"] = .string(sourceHome)
            }
            if let profile = RosterText.trimmed(params["profile"]), !profile.isEmpty, profile != "all" {
                readParams["agentId"] = .string(profile)
            }
            if let cursor = RosterText.trimmed(params["cursor"]), !cursor.isEmpty {
                readParams["cursor"] = .string(cursor)
            }
            let readRes = try await connection.request("sessions.catalog.read", params: .object(readParams), timeout: timeout)
            return OpenClawTranslation.foreignSessionPreviewPayload(from: readRes, handle: handle)

        case "session.foreign.import":
            let rawHandle = params["id"]?.string ?? ""
            guard let handle = OpenClawTranslation.CatalogHandle.decode(rawHandle) else {
                throw RPCError(code: -32602, message: "invalid catalog session id", data: nil)
            }
            var imp: [String: JSONValue] = [
                "catalogId": .string(handle.catalogId),
                "hostId": .string(handle.hostId),
                "threadId": .string(handle.threadId),
            ]
            if let sourceHome = handle.sourceHomeId, !sourceHome.isEmpty { imp["sourceHomeId"] = .string(sourceHome) }
            if let profile = RosterText.trimmed(params["profile"]), !profile.isEmpty, profile != "all" {
                imp["agentId"] = .string(profile)
            }
            let res = try await connection.request("sessions.catalog.import", params: .object(imp), timeout: timeout)
            let sessionKey = res["sessionKey"]?.string ?? ""
            let created = res["created"]?.bool ?? true
            eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: .object([:])))
            return .object([
                "session_id": .string(sessionKey),
                "already_imported": .bool(!created),
            ])

        case "session.active_list":
            let active: [JSONValue] = bridge.withLock { state in
                state.chat.active.keys.map { .object(["session_id": .string($0), "running": .bool(true)]) }
            }
            return .object(["sessions": .array(active)])

        case "session.events.since":
            if let sessionKey = params["session_id"]?.string, !sessionKey.isEmpty {
                emitOpenRequestsSnapshot(for: sessionKey, method: "session.events.since")
            }
            // v4 has no replay ring for HQ's locally assigned event numbers. Ask the
            // existing reconnect path to read the authoritative transcript.
            return .object(["events": .array([]), "truncated": .bool(true)])

        case "subagent.list", "subagent.roster", "delegation.status", "bot_delivery.list", "process.list", "projects.tree":
            return .object([:])

        default:
            if Self.isNativeOpenClawMethod(method) {
                return try await connection.request(method, params: params, timeout: timeout)
            }
            throw RPCError(code: -32601, message: "method not supported on OpenClaw: \(method)", data: nil)
        }
    }

    /// Native OpenClaw Protocol v4 RPC namespaces passed directly to `connection.request`.
    static func isNativeOpenClawMethod(_ method: String) -> Bool {
        if method == "plugins.manage" { return false } // Hermes-only RPC
        if method == "health" || method == "status" || method == "system-presence" || method == "last-heartbeat"
            || method == "set-heartbeats" || method == "system-event" || method == "wake" || method == "presence.activity" {
            return true
        }
        let prefixes = [
            "agents.", "agent.", "channels.", "chat.", "skills.", "tools.", "logs.", "update.",
            "device.", "node.", "exec.", "secrets.", "tts.", "talk.", "voicewake.",
            "usage.", "cron.", "sessions.", "session.", "web.login.", "models.",
            "plugins.", "plugin.", "mcp.", "memory.", "doctor.", "wiki.", "migrations.",
            "webSearch.", "approval.", "question.", "openclaw.", "diagnostics.", "system.",
            "worktrees.", "projects.", "environments.", "crabbox.", "backup.", "storage.",
            "portal.", "board.", "progressCard.", "workboard.", "canvas.", "transcripts.", "logbook.", "users.",
            "audit.", "artifacts.", "terminal.", "browser.", "desktop.", "wizard.",
            "commands.", "codex.", "taskSuggestions.", "themes.", "controlUi.",
            "claws.", "fs.", "a2a.", "geolocation.", "reef.", "policy.",
            "gateway.", "computer.", "worker.",
        ]
        if prefixes.contains(where: { method.hasPrefix($0) }) { return true }
        return method == "config.schema" || method == "config.schema.lookup" || method == "config.patch" || method == "config.apply" || method == "config.set" || method == "config.openFile"
    }

    // MARK: Internal helpers

    private func recordAgentsMetadata(from agents: JSONValue) {
        let defId = agents["defaultId"]?.string ?? bridge.withLock { $0.defaultAgentId }
        let visibleAgents: [String] = (agents["agents"]?.array ?? []).compactMap { raw in
            guard let id = raw["id"]?.string, !id.isEmpty else { return nil }
            if raw["kind"]?.string == "system", id != defId { return nil }
            return id
        }
        var workspaces: [String: String] = [:]
        for raw in agents["agents"]?.array ?? [] {
            if let id = raw["id"]?.string, !id.isEmpty,
               let ws = RosterText.trimmed(raw["workspace"]), !ws.isEmpty {
                workspaces[id] = ws
            }
        }
        bridge.withLock {
            if let d = agents["defaultId"]?.string, !d.isEmpty { $0.defaultAgentId = d }
            if let m = agents["mainKey"]?.string, !m.isEmpty { $0.mainKey = m }
            if !visibleAgents.isEmpty { $0.knownAgentIds = visibleAgents }
            for (k, v) in workspaces { $0.workspaceByAgent[k] = v }
        }
    }

    /// Retries of the same new chat must name the same session and operation.
    static func newSessionParams(profile: String, params: JSONValue, groupDefaults: JSONValue?) -> [String: JSONValue] {
        let operation = RosterText.trimmed(params["idempotency_key"]) ?? UUID().uuidString
        let suffix = (UUID(uuidString: operation) ?? UUID()).uuidString.lowercased()
        var result: [String: JSONValue] = [
            "key": .string("agent:\(profile):hq-\(suffix)"),
            "agentId": .string(profile),
            "idempotencyKey": .string(operation),
        ]
        if let title = RosterText.trimmed(params["title"]) { result["displayName"] = .string(title) }
        if let model = RosterText.trimmed(params["model"]) { result["model"] = .string(model) }
        if let category = RosterText.trimmed(params["category"]) {
            result["category"] = .string(category)
            if let worktree = groupDefaults?["worktree"]?.bool { result["worktree"] = .bool(worktree) }
        }
        if let cwd = RosterText.trimmed(groupDefaults?["cwd"]) ?? RosterText.trimmed(params["cwd"]) {
            result["cwd"] = .string(cwd)
        }
        return result
    }

    /// Builds `sessions.list` parameters for compatibility tier 0..4. OpenClaw 2026.10.2 `SessionsListParamsSchema`
    /// uses `additionalProperties: false` (`closedObject`) with `archived: boolean | "all"` (never `includeArchived`).
    /// Includes `archived: true` in EVERY tier when `archivedOnly` is set so sticky tier fallback never drops archived rows.
    static func sessionsListParams(tier: Int, archivedOnly: Bool) -> JSONValue {
        var p: [String: JSONValue]
        switch tier {
        case 0:
            p = [
                "rowMode": .string("compact"),
                "limit": .number(300),
                "includeGlobal": .bool(true),
                "includeDerivedTitles": .bool(true),
                "includeLastMessage": .bool(true),
            ]
        case 1:
            p = [
                "rowMode": .string("compact"),
                "limit": .number(200),
                "includeDerivedTitles": .bool(true),
                "includeLastMessage": .bool(true),
            ]
        case 2:
            p = [
                "limit": .number(200),
                "includeDerivedTitles": .bool(true),
                "includeLastMessage": .bool(true),
            ]
        case 3:
            p = [
                "rowMode": .string("compact"),
                "limit": .number(200),
            ]
        default:
            p = [
                "limit": .number(200),
            ]
        }
        if archivedOnly { p["archived"] = .bool(true) }
        return .object(p)
    }

    private func resetListFlights() {
        let tasks = bridge.withLock { state in
            let previous = state.lists.values.map(\.task)
            state.lists.removeAll()
            state.sessionsListTier.removeAll()
            state.listGeneration &+= 1
            return previous
        }
        for task in tasks { task.cancel() }
    }

    static func shouldRetryList(_ error: RPCError) -> Bool {
        guard !error.isTimeout, !error.isConnectionLost else { return false }
        if error.code == -32602 { return true }
        let reason = error.message.lowercased()
        return reason.contains("invalid params") || reason.contains("invalid parameters")
            || reason.contains("unexpected property") || reason.contains("additional properties")
            || reason.contains("unknown parameter") || error.data?["reason"]?.string == "invalid_params"
    }

    private func fetchOpenClawSessions(archivedOnly: Bool, timeout: Duration) async throws -> JSONValue {
        try Task.checkCancellation()
        let flight = bridge.withLock { state -> (id: UUID, task: Task<JSONValue, Error>) in
            if let existing = state.lists[archivedOnly] { return existing }
            let id = UUID()
            let generation = state.listGeneration
            let startTier = state.sessionsListTier[archivedOnly] ?? 0
            let task = Task {
                try await readList(archivedOnly: archivedOnly, timeout: timeout,
                                   startTier: startTier, generation: generation)
            }
            state.lists[archivedOnly] = (id, task)
            return (id, task)
        }
        defer {
            bridge.withLock { state in
                if state.lists[archivedOnly]?.id == flight.id { state.lists[archivedOnly] = nil }
            }
        }
        let result = try await flight.task.value
        try Task.checkCancellation()
        return result
    }

    private func readList(archivedOnly: Bool, timeout: Duration, startTier: Int, generation: Int) async throws -> JSONValue {
        var lastError: Error?
        for tier in startTier...4 {
            try Task.checkCancellation()
            do {
                let params = Self.sessionsListParams(tier: tier, archivedOnly: archivedOnly)
                let res = try await connection.request("sessions.list", params: params, timeout: timeout)
                try Task.checkCancellation()
                guard bridge.withLock({ state in
                    guard state.listGeneration == generation else { return false }
                    state.sessionsListTier[archivedOnly] = tier
                    return true
                }) else { throw CancellationError() }
                return res
            } catch let error as RPCError where Self.shouldRetryList(error) && tier < 4 {
                lastError = error
                continue
            } catch {
                throw error
            }
        }
        throw lastError ?? RPCError(code: -32602, message: "sessions.list rejected", data: nil)
    }

    private func fetchProfilesList(includeSessions: Bool = true, timeout: Duration) async throws -> JSONValue {
        let agents = try await connection.request("agents.list", params: .object([:]), timeout: timeout)
        recordAgentsMetadata(from: agents)
        let sessions: JSONValue? = includeSessions
            ? (try? await fetchOpenClawSessions(archivedOnly: false, timeout: timeout))
            : nil
        return OpenClawTranslation.profilesList(agentsPayload: agents, sessionsPayload: sessions)
    }

    /// A cold open already read chat.history in parallel with session.resume.
    func restoreChat(_ run: JSONValue?, session: String) -> JSONValue {
        bridge.withLock { $0.chat.restore(run, session: session) }
    }

    private func nextSeq(for sessionKey: String) -> Int {
        bridge.withLock { state in
            let next = (state.seqBySession[sessionKey] ?? 0) + 1
            state.seqBySession[sessionKey] = next
            return next
        }
    }

    /// Active native OpenClaw server event names forwarded onto `eventHub` under the `openclaw.event.<name>`
    /// namespace (never colliding with Hermes bare event names like `skills.changed`).
    private static let forwardedOpenClawEvents: Set<String> = [
        "config.changed",
        "plugin.approval.requested",
        "plugin.approval.resolved",
        "openclaw.approval.requested",
        "openclaw.approval.resolved",
        "question.requested",
        "question.resolved",
        "skills.changed",
        "plugins.changed",
        "plugins.install.progress",
        "plugins.controlUi.changed",
        "mcp.app.hostContextChanged",
        "mcp.app.resourceUpdated",
        "plugin.workboard.changed",
        "board.changed",
        "board.command",
        "progressCard.changed",
        "task.suggestion",
        "terminal.exit",
        "portal.changed",
        "device.pair.requested",
        "device.pair.resolved",
        "device.pair.changed",
        "device.pair.setup.completed",
        "device.pair.setup.deliveryUncertain",
        "node.pair.requested",
        "node.pair.resolved",
        "node.presence",
        "node.hostStats",
        "node.runnerInventory.changed",
        "update.available",
        "update.run.changed",
        "models.snapshot",
        "talk.mode",
        "talk.event",
        "talk.voice.change",
        "voicewake.changed",
        "voicewake.routing.changed",
        "users.prefs.changed",
        "shutdown",
        "gateway.suspension",
    ]

    private func handleOpenClawEvent(name: String, payload: JSONValue, seq: Int?) {
        // A6: High-volume `terminal.data` goes ONLY to the dedicated bounded terminal sink — never into
        // the 100-entry Debug ring, `openclaw.raw_event`, or AppLog.
        if name == "terminal.data" {
            let sid = payload["sessionId"]?.string ?? payload["id"]?.string ?? ""
            let text = payload["data"]?.string ?? payload["chunk"]?.string ?? ""
            let chunkSeq = payload["seq"]?.int ?? seq
            if !sid.isEmpty || !text.isEmpty {
                terminalDataHub.yield(OpenClawTerminalDataChunk(sessionId: sid, data: text, seq: chunkSeq))
            }
            return
        }

        // A6: Redact sensitive keys BEFORE storing in the Debug ring or broadcasting to subscribers.
        let safePayload = OpenClawSafetyPolicy.redact(payload)
        let now = Date()
        let debugEntry: JSONValue = .object([
            "ts": .number(now.timeIntervalSince1970 * 1000),
            "event": .string(name),
            "seq": seq.map { .number(Double($0)) } ?? .null,
            "payload": safePayload,
        ])
        bridge.withLock { b in
            b.recentEvents.append(debugEntry)
            if b.recentEvents.count > 100 {
                b.recentEvents.removeFirst(b.recentEvents.count - 100)
            }
        }
        eventHub.yield(GatewayEvent(type: "openclaw.raw_event", sessionId: "", seq: seq, payload: debugEntry))
        openClawEventHub.yield(OpenClawServerEvent(name: name, payload: safePayload, seq: seq, receivedAt: now))

        if Self.forwardedOpenClawEvents.contains(name) {
            let sessionKey = safePayload["sessionKey"]?.string ?? ""
            eventHub.yield(GatewayEvent(type: "openclaw.event.\(name)", sessionId: sessionKey, seq: seq, payload: safePayload))
        }

        switch name {
        case "chat":
            handleChatEvent(payload)
        case "agent":
            handleAgentEvent(payload)
        case "exec.approval.requested":
            handleApprovalRequested(payload, defaultKind: "exec")
        case "exec.approval.resolved":
            handleApprovalResolved(payload)
        case "plugin.approval.requested":
            handleApprovalRequested(payload, defaultKind: "plugin")
        case "plugin.approval.resolved", "plugin.approval.removed":
            handleApprovalResolved(payload)
        case "openclaw.approval.requested":
            handleApprovalRequested(payload, defaultKind: "system-agent")
        case "openclaw.approval.resolved":
            handleApprovalResolved(payload)
        case "session.approval":
            let phase = (payload["phase"]?.string ?? "").lowercased()
            let nested = payload["approval"]?.object != nil ? payload["approval"]! : payload
            var enriched = nested.object ?? [:]
            if enriched["sessionKey"] == nil, let sk = payload["sessionKey"]?.string {
                enriched["sessionKey"] = .string(sk)
            }
            if phase == "pending" {
                handleApprovalRequested(.object(enriched), defaultKind: enriched["kind"]?.string ?? "exec")
            } else if phase == "terminal" {
                handleApprovalResolved(.object(enriched))
            }
        case "question.requested":
            handleQuestionRequested(payload)
        case "question.resolved":
            handleQuestionResolved(payload)
        case "sessions.changed":
            eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: safePayload))
        case "cron", "cron.changed":
            eventHub.yield(GatewayEvent(type: "cron.changed", sessionId: "", seq: nil, payload: safePayload))
        case "channels", "channel", "channels.changed":
            eventHub.yield(GatewayEvent(type: "platforms.changed", sessionId: "", seq: nil, payload: safePayload))
        case "agents", "agents.changed", "config.changed":
            eventHub.yield(GatewayEvent(type: "profiles.changed", sessionId: "", seq: nil, payload: safePayload))
        default:
            break
        }
    }

    private func handleChatEvent(_ payload: JSONValue) {
        guard let session = payload["sessionKey"]?.nonEmptyString else { return }
        let updates = bridge.withLock { $0.chat.receive(payload, session: session) }
        for update in updates {
            eventHub.yield(GatewayEvent(type: update.type, sessionId: session, seq: nextSeq(for: session), payload: update.payload))
            if update.type == "message.complete" || update.type == "error" {
                eventHub.yield(GatewayEvent(type: "sessions.changed", sessionId: "", seq: nil, payload: [:]))
            }
        }
    }

    private func handleAgentEvent(_ payload: JSONValue) {
        let runId = payload["runId"]?.string ?? ""
        let stream = (payload["stream"]?.string ?? "").lowercased()
        let data = payload["data"] ?? .object([:])
        let sessionKey = data["sessionKey"]?.string
            ?? payload["sessionKey"]?.string
            ?? bridge.withLock { $0.chat.session(for: runId) }
            ?? ""
        guard !sessionKey.isEmpty else { return }

        switch stream {
        case "tool":
            let phase = (data["phase"]?.string ?? "").lowercased()
            let toolId = data["toolCallId"]?.string ?? data["id"]?.string ?? "\(runId)-\(payload["seq"]?.int ?? 0)"
            let toolName = data["name"]?.string ?? data["toolName"]?.string ?? "tool"
            if phase == "start" {
                var p: [String: JSONValue] = [
                    "tool_id": .string(toolId),
                    "name": .string(toolName),
                ]
                if let args = data["args"] ?? data["arguments"] ?? data["input"] {
                    p["args"] = args
                }
                eventHub.yield(GatewayEvent(type: "tool.start", sessionId: sessionKey, seq: nextSeq(for: sessionKey), payload: .object(p)))
            } else if phase == "result" || phase == "end" || phase == "complete" {
                var p: [String: JSONValue] = [
                    "tool_id": .string(toolId),
                    "name": .string(toolName),
                ]
                if let result = OpenClawTranslation.toolResult(data) {
                    p["result"] = result
                    if result["success"]?.bool == false { p["error"] = result["error"] ?? true }
                }
                if let ms = data["durationMs"]?.double, ms.isFinite, ms >= 0 { p["duration_s"] = .number(ms / 1000) }
                if let summary = data["summary"]?.nonEmptyString { p["summary"] = .string(summary) }
                eventHub.yield(GatewayEvent(type: "tool.complete", sessionId: sessionKey, seq: nextSeq(for: sessionKey), payload: .object(p)))
            }

        case "thinking", "reasoning":
            let text = data["delta"]?.string ?? data["text"]?.string ?? ""
            if !text.isEmpty {
                eventHub.yield(GatewayEvent(
                    type: "reasoning.delta",
                    sessionId: sessionKey,
                    seq: nextSeq(for: sessionKey),
                    payload: .object(["text": .string(text)])
                ))
            }

        default:
            break
        }
    }

    private func hydratePendingApprovalsAndQuestions() async {
        guard !closed.value else { return }
        async let execRes: JSONValue? = try? await connection.request("exec.approval.list", params: .object([:]), timeout: .seconds(10))
        async let pluginRes: JSONValue? = try? await connection.request("plugin.approval.list", params: .object([:]), timeout: .seconds(10))
        async let sysRes: JSONValue? = try? await connection.request("openclaw.approval.list", params: .object([:]), timeout: .seconds(10))
        async let qRes: JSONValue? = try? await connection.request("question.list", params: .object([:]), timeout: .seconds(10))

        let (execList, pluginList, sysList, questionsList) = await (execRes, pluginRes, sysRes, qRes)
        guard !closed.value else { return }

        func extractArray(_ v: JSONValue?, keys: [String]) -> [JSONValue] {
            guard let v else { return [] }
            if let arr = v.array { return arr }
            for k in keys {
                if let arr = v[k]?.array { return arr }
            }
            return []
        }

        var seenByKind: [String: Set<String>] = [:]
        if let execList {
            var ids = Set<String>()
            for row in extractArray(execList, keys: ["approvals", "items", "pending"]) {
                if let id = row["id"]?.string ?? row["request"]?["id"]?.string { ids.insert(id) }
                handleApprovalRequested(row, defaultKind: "exec")
            }
            seenByKind["exec"] = ids
        }
        if let pluginList {
            var ids = Set<String>()
            for row in extractArray(pluginList, keys: ["approvals", "items", "pending"]) {
                if let id = row["id"]?.string ?? row["request"]?["id"]?.string { ids.insert(id) }
                handleApprovalRequested(row, defaultKind: "plugin")
            }
            seenByKind["plugin"] = ids
        }
        if let sysList {
            var ids = Set<String>()
            for row in extractArray(sysList, keys: ["approvals", "items", "pending"]) {
                if let id = row["id"]?.string ?? row["request"]?["id"]?.string { ids.insert(id) }
                handleApprovalRequested(row, defaultKind: "system-agent")
            }
            seenByKind["system-agent"] = ids
        }
        // Reconcile stale approvals whose list RPC succeeded and no longer includes them (answered while offline).
        let staleApprovals: [(id: String, sessionKey: String)] = bridge.withLock { b in
            var removed: [(String, String)] = []
            for (id, entry) in b.pendingApprovals {
                if let liveIds = seenByKind[entry.kind], !liveIds.contains(id) {
                    removed.append((id, entry.sessionKey))
                }
            }
            for (id, _) in removed { b.pendingApprovals.removeValue(forKey: id) }
            return removed
        }
        for (id, sessionKey) in staleApprovals {
            eventHub.yield(GatewayEvent(
                type: "approval.cancelled",
                sessionId: sessionKey,
                seq: nil,
                payload: .object(["request_ids": .array([.string(id)])])
            ))
        }

        if let questionsList {
            var liveQIds = Set<String>()
            for q in extractArray(questionsList, keys: ["questions", "items"]) {
                if let id = q["id"]?.string ?? q["question"]?["id"]?.string { liveQIds.insert(id) }
                handleQuestionRequested(q)
            }
            let staleQuestions: [(id: String, sessionKey: String)] = bridge.withLock { b in
                var removed: [(String, String)] = []
                for (id, entry) in b.pendingQuestions where !liveQIds.contains(id) {
                    removed.append((id, entry.sessionKey))
                }
                for (id, _) in removed { b.pendingQuestions.removeValue(forKey: id) }
                return removed
            }
            for (id, sessionKey) in staleQuestions {
                eventHub.yield(GatewayEvent(
                    type: "request.cancel",
                    sessionId: sessionKey,
                    seq: nil,
                    payload: .object(["id": .string("ocq:\(id)"), "reason": .string("resolved")])
                ))
            }
        }
    }

    private func emitOpenRequestsSnapshot(for sessionKey: String, method: String) {
        let (qIds, firstApproval) = bridge.withLock { state -> ([JSONValue], JSONValue?) in
            let ids = state.pendingQuestions.values
                .filter { $0.sessionKey == sessionKey }
                .map { JSONValue.string("ocq:\($0.id)") }
            let pendingApproval = state.pendingApprovals.values
                .filter { $0.sessionKey == sessionKey }
                .min(by: { lhs, rhs in
                    if lhs.createdAtMs != rhs.createdAtMs { return lhs.createdAtMs < rhs.createdAtMs }
                    return lhs.id < rhs.id
                })?.row
            return (ids, pendingApproval)
        }
        var payload: [String: JSONValue] = [
            "session_id": .string(sessionKey),
            "ids": .array(qIds),
            "method": .string(method),
        ]
        if let firstApproval {
            payload["pending_approval"] = firstApproval
        }
        eventHub.yield(GatewayEvent(
            type: LocalEvent.openRequests,
            sessionId: sessionKey,
            seq: nil,
            payload: .object(payload)
        ))
    }

    private func handleApprovalRequested(_ payload: JSONValue, defaultKind: String) {
        guard let mapped = OpenClawTranslation.pendingApprovalRow(from: payload, defaultKind: defaultKind) else { return }
        let createdAtMs = payload["createdAtMs"]?.double
            ?? payload["request"]?["createdAtMs"]?.double
            ?? (Date().timeIntervalSince1970 * 1000.0)
        bridge.withLock {
            $0.pendingApprovals[mapped.requestId] = PendingApproval(
                id: mapped.requestId,
                sessionKey: mapped.sessionKey,
                kind: mapped.kind,
                createdAtMs: createdAtMs,
                row: mapped.row
            )
        }
        eventHub.yield(GatewayEvent(
            type: "approval.request",
            sessionId: mapped.sessionKey,
            seq: nextSeq(for: mapped.sessionKey),
            payload: mapped.row
        ))
    }

    private func handleApprovalResolved(_ payload: JSONValue) {
        guard let id = payload["id"]?.string ?? payload["requestId"]?.string, !id.isEmpty else { return }
        let removed = bridge.withLock { $0.pendingApprovals.removeValue(forKey: id) }
        let sessionKey = payload["sessionKey"]?.string ?? removed?.sessionKey ?? ""
        eventHub.yield(GatewayEvent(
            type: "approval.cancelled",
            sessionId: sessionKey,
            seq: nil,
            payload: .object(["request_ids": .array([.string(id)])])
        ))
    }

    private func handleQuestionRequested(_ payload: JSONValue) {
        let record = payload["question"]?.object != nil ? payload["question"]! : payload
        guard let mapped = OpenClawTranslation.clarifyParams(fromQuestionRecord: record) else { return }
        bridge.withLock {
            $0.pendingQuestions[mapped.id] = PendingQuestion(
                id: mapped.id,
                sessionKey: mapped.sessionKey,
                questionIds: mapped.questionIds,
                multiSelectIds: mapped.multiSelectIds,
                optionValueByLabel: mapped.optionValueByLabel
            )
        }
        eventHub.yield(GatewayEvent(
            type: LocalEvent.serverRequest,
            sessionId: mapped.sessionKey,
            seq: nextSeq(for: mapped.sessionKey),
            payload: .object([
                "id": .string("ocq:\(mapped.id)"),
                "method": .string("clarify"),
                "params": mapped.params,
                "epoch": .number(0),
            ])
        ))
    }

    private func handleQuestionResolved(_ payload: JSONValue) {
        guard let id = payload["id"]?.string ?? payload["question"]?["id"]?.string, !id.isEmpty else { return }
        let removed = bridge.withLock { $0.pendingQuestions.removeValue(forKey: id) }
        let sessionKey = payload["sessionKey"]?.string ?? removed?.sessionKey ?? ""
        let reason = payload["status"]?.string ?? "resolved"
        eventHub.yield(GatewayEvent(
            type: "request.cancel",
            sessionId: sessionKey,
            seq: nil,
            payload: .object([
                "id": .string("ocq:\(id)"),
                "reason": .string(reason),
            ])
        ))
    }

    private func persistDeviceToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !selfDeviceId.isEmpty else { return }
        let expectedDeviceId = selfDeviceId
        vault.updateLater(storedKey) { account in
            guard let key = account.openclaw?.devicePrivateKey,
                  let currentDeviceId = (try? OpenClawDeviceIdentity(privateKeyData: key))?.deviceId,
                  currentDeviceId == expectedDeviceId else { return }
            account.openclaw?.deviceToken = trimmed
            account.openclaw?.bootstrapToken = nil
        }
    }
}
