// The capabilities stream's calls (docs/spec/3x-capabilities.md §12): tools and their setup, connector add / remove /
// test / sign-in / tool rules / entry / logs, plugins, per-bot env. REST is scoped with `?profile=`, RPC with a
// `profile` param, writes go through the per-bot serial queue, and only the params each method lists are ever sent
// (an unknown param is refused with 4000).

import Foundation

extension CapabilitiesStore {
    private func refuse(_ title: String) throws {
        if readOnlyGateway { throw BotWriteError(title: title, reason: BotWriteError.readOnlyReason) }
    }

    nonisolated static func encode(_ segment: String) -> String {
        segment.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))) ?? segment
    }

    /// Encodes a slash-delimited server path segment by segment so plugin MCP names containing `/` match
    /// FastAPI `{name:path}` routes (`POST /api/mcp/servers/{name:path}/auth`).
    nonisolated static func encodePath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { encode(String($0)) }.joined(separator: "/")
    }

    private func rest(_ method: String, _ path: String, _ profile: String, extra: [URLQueryItem] = [], body: JSONValue? = nil) async throws -> JSONValue {
        let data = try await client.rest(method, path, query: query(profile, extra), body: body.flatMap { try? $0.encoded() })
        return data.isEmpty ? .null : try JSONValue.parseFast(data)
    }

    nonisolated static func isNotFound(_ error: Error) -> Bool { (error as? HTTPError)?.status == 404 }
    /// JSON-RPC "method not found": an older Hermes without this method.
    nonisolated static func isUnknownMethod(_ error: Error) -> Bool {
        guard let rpc = error as? RPCError else { return false }
        return rpc.code == -32601 || rpc.message.lowercased().contains("method not found") || rpc.message.lowercased().contains("unknown method")
    }

    // MARK: Tools (§4)

    func toolsets(_ profile: String) async throws -> [Toolset] {
        (try await rest("GET", "/api/tools/toolsets", profile).array ?? []).compactMap(Toolset.read)
    }

    func setToolset(_ name: String, enabled: Bool, profile: String) async throws {
        try refuse("Couldn’t Update \(name)")
        try await serial(profile) { [self] in
            _ = try await rest("PUT", "/api/tools/toolsets/\(Self.encode(name))", profile, body: ["enabled": .bool(enabled)])
        }
    }

    /// Calls per tool name over the last year. Best effort: the caller ignores a failure.
    func toolUsage(_ profile: String) async throws -> [String: Int] {
        let value = try await rest("GET", "/api/analytics/usage", profile, extra: [URLQueryItem(name: "days", value: "365")])
        var out: [String: Int] = [:]
        for row in value["tools"]?.array ?? [] {
            guard let tool = RosterText.trimmed(row["tool"]), let count = SkillUsage.read(row["count"]) else { continue }
            out[tool] = count
        }
        return out
    }

    /// nil: this gateway's Hermes has no tool setup routes (404).
    func toolsetConfig(_ name: String, profile: String) async throws -> ToolsetConfig? {
        do { return ToolsetConfig.read(try await rest("GET", "/api/tools/toolsets/\(Self.encode(name))/config", profile)) }
        catch where Self.isNotFound(error) { return nil }
    }

    /// True when the gateway says the provider needs a Nous sign-in before it works.
    func selectProvider(_ toolset: String, provider: String, capability: String?, profile: String) async throws -> Bool {
        try refuse("Couldn’t Select \(provider)")
        return try await serial(profile) { [self] in
            var body: [String: JSONValue] = ["provider": .string(provider)]
            if let capability { body["capability"] = .string(capability) }
            return try await rest("PUT", "/api/tools/toolsets/\(Self.encode(toolset))/provider", profile, body: .object(body))["needs_nous_auth"]?.bool ?? false
        }
    }

    func toolModels(_ toolset: String, provider: String, profile: String) async throws -> ToolModels? {
        do {
            return ToolModels.read(try await rest("GET", "/api/tools/toolsets/\(Self.encode(toolset))/models", profile,
                                                  extra: [URLQueryItem(name: "provider", value: provider)]))
        } catch where Self.isNotFound(error) { return nil }
    }

    func setToolModel(_ toolset: String, model: String, provider: String, profile: String) async throws {
        try refuse("Couldn’t Select \(model)")
        try await serial(profile) { [self] in
            _ = try await rest("PUT", "/api/tools/toolsets/\(Self.encode(toolset))/model", profile, body: ["model": .string(model), "provider": .string(provider)])
        }
    }

    func terminalBackends(_ profile: String) async throws -> [TerminalBackend] {
        let value = try await rest("GET", "/api/tools/terminal/backends", profile)
        let active = RosterText.trimmed(value["active"])
        return (value["backends"]?.array ?? []).compactMap { row in
            guard let name = RosterText.trimmed(row["name"]) else { return nil }
            return TerminalBackend(name: name, label: RosterText.trimmed(row["label"]) ?? name, description: RosterText.text(row["description"]),
                                   active: row["active"]?.bool ?? (name == active), status: RosterText.trimmed(row["status"]) ?? "ready",
                                   detail: RosterText.text(row["detail"]))
        }
    }

    func setTerminalBackend(_ name: String, profile: String) async throws {
        try refuse("Couldn’t Select \(name)")
        try await serial(profile) { [self] in
            _ = try await rest("PUT", "/api/tools/terminal/backend", profile, body: ["backend": .string(name)])
        }
    }

    /// `POST …/post-setup {key}` then the action's status every 1.2 s until it ends, or for `ceiling` (STRESS D14).
    func postSetup(_ toolset: String, key: String, profile: String, ceiling: Duration = .seconds(600)) -> AsyncThrowingStream<ActionStatus, Error> {
        let client = self.client, interval = pollInterval, readOnly = readOnlyGateway
        let scope = [URLQueryItem(name: "profile", value: profile)]
        return AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    if readOnly { throw BotWriteError(title: "", reason: BotWriteError.readOnlyReason) }
                    let started = try JSONValue.parse(try await client.rest("POST", "/api/tools/toolsets/\(Self.encode(toolset))/post-setup", query: scope,
                                                                            body: try? JSONValue.object(["key": .string(key)]).encoded()))
                    let name = RosterText.trimmed(started["name"]) ?? "tools-post-setup"
                    let deadline = ContinuousClock.now + ceiling
                    while !Task.isCancelled {
                        let raw = try await client.rest("GET", "/api/actions/\(Self.encode(name))/status",
                                                        query: [URLQueryItem(name: "lines", value: "300")] + scope, body: nil)
                        let status = Self.status(try JSONValue.parse(raw), name: name)
                        continuation.yield(status)
                        if !status.running { break }
                        if ContinuousClock.now >= deadline { throw BotWriteError(title: "", reason: "The setup is taking too long. Check \(HostWord.phrase).") }
                        try await Task.sleep(for: interval)
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Per-bot env (tool keys, plugin secrets, the Composio key)

    func setEnv(_ key: String, value: String, profile: String) async throws {
        try refuse("Couldn’t Save \(key)")
        try await serial(profile) { [self] in
            _ = try await rest("PUT", "/api/env", profile, body: ["key": .string(key), "value": .string(value)])
        }
    }

    /// A key that is already gone (404) counts as removed.
    func deleteEnv(_ key: String, profile: String) async throws {
        try refuse("Couldn’t Remove \(key)")
        try await serial(profile) { [self] in
            do { _ = try await rest("DELETE", "/api/env", profile, body: ["key": .string(key)]) }
            catch where Self.isNotFound(error) {}
        }
    }

    /// The stored value, or nil when this bot has none. Hermes allows 5 of these per 30 s (429).
    func revealEnv(_ key: String, profile: String) async throws -> String? {
        do { return RosterText.trimmed(try await rest("POST", "/api/env/reveal", profile, body: ["key": .string(key)])["value"]) }
        catch where Self.isNotFound(error) { return nil }
    }

    // MARK: Connectors (§5)

    func reloadMcp() async {
        _ = try? await client.call("reload.mcp", ["confirm": true], timeout: .seconds(30))
    }

    /// `mcp.servers.add`. `bearer` goes in `bearer_token`, never inside `config`.
    func mcpAdd(_ name: String, config: JSONValue, bearer: String?, profile: String) async throws {
        try refuse("Couldn’t Add \(name)")
        try await serial(profile) { [client] in
            var params: [String: JSONValue] = ["profile": .string(profile), "name": .string(name), "config": config]
            if let bearer, !bearer.isEmpty { params["bearer_token"] = .string(bearer) }
            _ = try await client.call("mcp.servers.add", .object(params), timeout: .seconds(30))
        }
    }

    /// `mcp.servers.remove`; a server that is already gone (4064) counts as removed.
    func mcpRemove(_ name: String, profile: String) async throws {
        try refuse("Couldn’t Remove \(name)")
        try await serial(profile) { [client] in
            do { _ = try await client.call("mcp.servers.remove", ["profile": .string(profile), "name": .string(name)], timeout: .seconds(30)) }
            catch let error as RPCError where error.code == 4064 {}
        }
    }

    /// Probes an MCP server (`mcp.servers.test`). When `refresh == true` (Hermes v1.0.0+), forces a live re-probe
    /// instead of returning cached live tools; falls back cleanly without `refresh` on older gateways that reject unknown keys.
    func mcpTest(_ name: String, profile: String, refresh: Bool = false) async throws -> McpProbe {
        var params: [String: JSONValue] = ["profile": .string(profile), "name": .string(name)]
        if refresh { params["refresh"] = .bool(true) }
        do {
            return McpProbe.read(try await client.call("mcp.servers.test", .object(params), timeout: .seconds(60)))
        } catch let error as RPCError where refresh && error.code == 4000 {
            return McpProbe.read(try await client.call("mcp.servers.test", ["profile": .string(profile), "name": .string(name)], timeout: .seconds(60)))
        }
    }

    /// The server's own entry from `GET /api/config` (`mcp_servers[name]`); the rest of the body is dropped at once.
    /// nil: not in the gateway's configuration. Throws when the answer is not a configuration.
    func mcpEntry(_ name: String, profile: String) async throws -> JSONValue? {
        let data = try await client.rest("GET", "/api/config", query: query(profile), body: nil)
        guard data.count <= 4 * 1024 * 1024, let value = try? JSONValue.parse(data), value.object != nil else {
            throw BotWriteError(title: "", reason: "Your gateway’s answer wasn’t a configuration.")
        }
        guard let servers = value["mcp_servers"] else { return nil }
        guard let map = servers.object else { throw BotWriteError(title: "", reason: "Your gateway’s answer wasn’t a configuration.") }
        guard let entry = map[name], entry.object != nil else { return nil }
        return entry
    }

    /// [v1.0.0] Atomic per-server include/exclude tool filter (`PUT /api/mcp/servers/{name}/tools`), supported for both
    /// config and plugin MCP servers.
    @discardableResult
    func setMcpToolFilter(_ name: String, include: [String]?, exclude: [String]?, profile: String) async throws -> JSONValue {
        try refuse("Couldn’t Save")
        return try await serial(profile) { [self] in
            var body: [String: JSONValue] = ["profile": .string(profile)]
            if let include { body["include"] = .array(include.map(JSONValue.string)) }
            if let exclude { body["exclude"] = .array(exclude.map(JSONValue.string)) }
            let result = try await rest("PUT", "/api/mcp/servers/\(Self.encode(name))/tools", profile, body: .object(body))
            await reloadMcp()
            return result
        }
    }

    /// §5.5-b: tries atomic `PUT /api/mcp/servers/{name}/tools` first (v1.0.0, supports both config and plugin MCP
    /// servers without risking a dropped connector), falling back to legacy remove-then-add only on HTTP 404/405.
    func saveToolRules(_ name: String, disabled: [String], discovered: [String], profile: String) async throws -> ToolRulesOutcome {
        try refuse("Couldn’t Save")
        return try await serial(profile) { [self] in
            let old = try await mcpEntry(name, profile: profile)
            let filter: (include: [String]?, exclude: [String]?)
            if let old {
                let new = McpToolFilter.setDisabled(old, disabled: disabled, discovered: discovered)
                if new == old { return .unchanged }
                filter = McpToolFilter.read(new)
            } else {
                filter = (nil, disabled.isEmpty ? nil : disabled)
            }
            var body: [String: JSONValue] = ["profile": .string(profile)]
            if let include = filter.include { body["include"] = .array(include.map(JSONValue.string)) }
            if let exclude = filter.exclude { body["exclude"] = .array(exclude.map(JSONValue.string)) }
            do {
                _ = try await rest("PUT", "/api/mcp/servers/\(Self.encode(name))/tools", profile, body: .object(body))
                await reloadMcp()
                return .saved
            } catch let error as HTTPError where error.status == 404 || error.status == 405 {
                guard let old else { return .gone }
                return try await saveToolEntryLocked(name, old: old, profile: profile) { current in
                    McpToolFilter.setDisabled(current, disabled: disabled, discovered: discovered)
                }
            }
        }
    }

    /// Whether the add-on on this computer puts an approval in front of a tool set to ask (`toolPermissions` in its
    /// status, hermes-hq-push 0.9.86). Without it the levels would be saved and do nothing, so the page offers
    /// only on and off. False when the status can't be read.
    func addOnEnforcesToolLevels() async -> Bool { await addOnToolLevels().enforced }

    /// `enforced` as above; `asks` is false when that computer's Hermes is too old to ask, so a tool set to ask is
    /// refused there until Hermes is updated (`PushPolicy.toolPermissionsAsk`).
    func addOnToolLevels() async -> (enforced: Bool, asks: Bool) {
        guard let data = try? await PagesREST.send(client, "GET", PushPolicy.route + "/status", timeout: 15),
              let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (false, true) }
        return (PushPolicy.toolPermissions(body), PushPolicy.toolPermissionsAsk(body))
    }

    /// Saves granular per-tool connector permissions (Always allow / Auto-review / Needs approval / Blocked) atomically.
    /// For plugin MCP servers (absent from `config.yaml` `mcp_servers`) with only on/blocked states, delegates to v1.0.0
    /// `PUT /api/mcp/servers/{name}/tools`.
    func saveToolPolicies(_ name: String, permissions: [String: McpToolPermission], discovered: [String], profile: String) async throws -> ToolRulesOutcome {
        try refuse("Couldn’t Save")
        return try await serial(profile) { [self] in
            if let old = try await mcpEntry(name, profile: profile) {
                return try await saveToolEntryLocked(name, old: old, profile: profile) { current in
                    McpToolFilter.setPermissions(current, permissions: permissions, discovered: discovered)
                }
            }
            let blocked = discovered.filter { permissions[$0] == .blocked }
            var body: [String: JSONValue] = ["profile": .string(profile)]
            if !blocked.isEmpty { body["exclude"] = .array(blocked.map(JSONValue.string)) }
            do {
                _ = try await rest("PUT", "/api/mcp/servers/\(Self.encode(name))/tools", profile, body: .object(body))
                await reloadMcp()
                return .saved
            } catch let error as HTTPError where error.status == 404 || error.status == 405 {
                return .gone
            }
        }
    }

    private func saveToolEntryLocked(_ name: String, old: JSONValue, profile: String, transform: @Sendable @escaping (JSONValue) -> JSONValue) async throws -> ToolRulesOutcome {
        guard !McpToolFilter.looksRedacted(old) else {
            throw BotWriteError(title: "Couldn’t Save", reason: "This connector’s tool list can be changed on \(HostWord.phrase).")
        }
        let new = transform(old)
        if new == old { return .unchanged }
        // Kept until the connector is known to be back, so a save cut off between the two calls is repaired on
        // the next Connectors read (`recoverConnectors`).
        toolRuleVault?.put(ToolRuleMarker(profile: profile, name: name, entry: old, at: Date()))
        do {
            _ = try await client.call("mcp.servers.remove", ["profile": .string(profile), "name": .string(name)], timeout: .seconds(30))
        } catch let error as RPCError {
            toolRuleVault?.remove(profile: profile, name: name)   // the gateway answered no: nothing was removed
            throw error
        }
        do {
            _ = try await client.call("mcp.servers.add", ["profile": .string(profile), "name": .string(name), "config": new], timeout: .seconds(30))
        } catch {
            let reason = Self.detail(error)
            do {
                _ = try await client.call("mcp.servers.add", ["profile": .string(profile), "name": .string(name), "config": old], timeout: .seconds(30))
            } catch { return .lost(reason) }   // the marker stays: the next read tries again
            toolRuleVault?.remove(profile: profile, name: name)
            await reloadMcp()
            return .rolledBack(reason)
        }
        toolRuleVault?.remove(profile: profile, name: name)
        await reloadMcp()
        return .saved
    }

    /// Lines of a gateway log file. Throws `HTTPError` 400/404 when the gateway keeps no such file.
    func logs(file: String, lines: Int, search: String?, profile: String) async throws -> [String] {
        var extra = [URLQueryItem(name: "file", value: file), URLQueryItem(name: "lines", value: String(lines))]
        if let search, !search.isEmpty { extra.append(URLQueryItem(name: "search", value: search)) }
        return (try await rest("GET", "/api/logs", profile, extra: extra)["lines"]?.array ?? []).map { RosterText.text($0) }
    }

    func oauthStart(_ name: String, redirect: String, profile: String) async throws -> McpOAuthStart {
        let value = try await client.call("mcp.servers.oauth.start", ["profile": .string(profile), "name": .string(name),
                                                                       "client_redirect_uri": .string(redirect)], timeout: .seconds(30))
        return McpOAuthStart(sessionId: RosterText.text(value["session_id"]), authURL: RosterText.text(value["auth_url"]))
    }

    /// Sends `code`/`state` or `error`; `iss` only when present.
    func oauthCallback(_ name: String, session: String, callback: LoopbackRelay.Callback, profile: String) async throws {
        var params: [String: JSONValue] = ["profile": .string(profile), "name": .string(name), "session_id": .string(session)]
        if let error = callback.error, !error.isEmpty { params["error"] = .string(error) } else if let code = callback.code { params["code"] = .string(code) }
        if let state = callback.state { params["state"] = .string(state) }
        if let iss = callback.iss, !iss.isEmpty { params["iss"] = .string(iss) }
        _ = try await client.call("mcp.servers.oauth.callback", .object(params), timeout: .seconds(30))
    }

    func oauthPoll(_ name: String, session: String, profile: String) async throws -> McpOAuthPoll {
        let value = try await client.call("mcp.servers.oauth.poll", ["profile": .string(profile), "name": .string(name),
                                                                      "session_id": .string(session)], timeout: .seconds(10))
        return McpOAuthPoll(status: RosterText.trimmed(value["status"]) ?? "pending", errorMessage: RosterText.text(value["error_message"]),
                            tools: value["tools"]?.array?.count ?? 0)
    }

    func oauthCancel(_ name: String, session: String, profile: String) async {
        _ = try? await client.call("mcp.servers.oauth.cancel", ["profile": .string(profile), "name": .string(name),
                                                                "session_id": .string(session)], timeout: .seconds(10))
    }

    /// [v1.0.0] Starts a REST dashboard MCP OAuth flow (`POST /api/mcp/servers/{name:path}/auth?profile=...`),
    /// preserving `/` separators for plugin MCP server names.
    func mcpDashboardAuthStart(_ name: String, profile: String) async throws -> McpDashboardOAuthFlow {
        McpDashboardOAuthFlow.read(try await rest("POST", "/api/mcp/servers/\(Self.encodePath(name))/auth", profile))
    }

    /// [v1.0.0] Polls a profile-scoped REST MCP OAuth flow (`GET /api/mcp/oauth/flows/{flow_id}?profile=...`).
    func mcpDashboardAuthStatus(_ flowId: String, profile: String) async throws -> McpDashboardOAuthFlow {
        McpDashboardOAuthFlow.read(try await rest("GET", "/api/mcp/oauth/flows/\(Self.encode(flowId))", profile))
    }

    /// [v1.0.0] Cancels a profile-scoped REST MCP OAuth flow (`DELETE /api/mcp/oauth/flows/{flow_id}?profile=...`).
    func mcpDashboardAuthCancel(_ flowId: String, profile: String) async {
        _ = try? await rest("DELETE", "/api/mcp/oauth/flows/\(Self.encode(flowId))", profile)
    }

    // MARK: Plugins (§9)

    /// How long automatic background sweeps back off after a `plugins.manage list` timeout on this gateway.
    nonisolated static let pluginListTimeoutBackoff: TimeInterval = 15 * 60

    func pluginListTimedOutRecently(within window: TimeInterval = pluginListTimeoutBackoff) -> Bool {
        guard let at = pluginListTimedOutAt else { return false }
        let age = pluginListNow().timeIntervalSince(at)
        return age >= 0 && age < window
    }

    func invalidatePluginListFlight(_ profile: String) {
        pluginListGeneration[profile, default: 0] &+= 1
        pluginListFlights[profile] = nil
        recentPluginLists[profile] = nil
    }

    /// Returns the most recently read full plugin list for `profile` if it is still within `maxAge` and no mutation
    /// has invalidated it.
    func recentPlugins(_ profile: String, maxAge: TimeInterval = PluginUpdateReminder.keep) -> [PluginInfo]? {
        guard let cached = recentPluginLists[profile] else { return nil }
        let age = pluginListNow().timeIntervalSince(cached.at)
        return age >= 0 && age < maxAge ? cached.list : nil
    }

    /// Every list read here is kept for the launch's add-on check ([load-cache] PluginListCache).
    /// Concurrent reads for the same profile join one in-flight RPC; background reads (`concurrent == false`) run
    /// one at a time across profiles so a slow backend cannot saturate Hermes's shared RPC pool, while user-initiated
    /// foreground checks (`concurrent == true`) run without waiting on the background serial tail.
    func plugins(_ profile: String, concurrent: Bool = false) async throws -> [PluginInfo] {
        try Task.checkCancellation()
        let flight: PluginListFlight
        if let existing = pluginListFlights[profile], !concurrent || existing.concurrent {
            flight = existing
        } else {
            nextPluginListFlightId &+= 1
            let id = nextPluginListFlightId
            let generation = pluginListGeneration[profile, default: 0]
            let created = PluginListFlight(id: id, generation: generation, concurrent: concurrent)
            let previous = concurrent ? nil : pluginListTail
            created.task = Task { @MainActor [weak self] () async throws -> [PluginInfo] in
                await previous?.value
                try Task.checkCancellation()
                guard let self else { throw CancellationError() }
                defer {
                    if self.pluginListFlights[profile]?.id == id { self.pluginListFlights[profile] = nil }
                }
                do {
                    let value = try await self.client.call("plugins.manage", ["action": "list", "profile": .string(profile)], timeout: .seconds(30))
                    // A missing list is not evidence that the bot has no plugins. Do not offer installation on a bad reply.
                    guard let rows = value["plugins"]?.array else { throw URLError(.cannotParseResponse) }
                    let list = rows.compactMap(PluginInfo.read)
                    self.pluginListTimedOutAt = nil
                    if self.pluginListGeneration[profile, default: 0] == generation {
                        self.recentPluginLists[profile] = (self.pluginListNow(), list)
                        self.pluginLists.store(list, account: self.client.account, profile: profile)
                        // [plugin-updates] Every list read says which of the bot's plugins have an update (none to make on a
                        // gateway this phone only reads).
                        PluginUpdateReminder.shared.report(account: self.client.account.id, profile: profile, list: self.readOnlyGateway ? [] : list)
                    }
                    return list
                } catch {
                    if QueryRetry.timedOut(error) { self.pluginListTimedOutAt = self.pluginListNow() }
                    throw error
                }
            }
            if !concurrent {
                pluginListTail = Task { @MainActor in _ = try? await created.task.value }
            }
            pluginListFlights[profile] = created
            flight = created
        }
        let waiter = UUID()
        flight.waiters.insert(waiter)
        let detach: @MainActor () -> Void = { [weak self] in
            guard flight.waiters.remove(waiter) != nil, flight.waiters.isEmpty else { return }
            if self?.pluginListFlights[profile]?.id == flight.id { self?.pluginListFlights[profile] = nil }
            flight.task.cancel()
        }
        return try await withTaskCancellationHandler {
            defer { detach() }
            return try await flight.task.value
        } onCancel: {
            Task { @MainActor in detach() }
        }
    }

    func plugin(_ action: PluginAction, profile: String) async throws -> PluginResult {
        try refuse("")
        invalidatePluginListFlight(profile)
        // [load-cache] Whatever the answer, the kept list may be wrong now.
        defer {
            invalidatePluginListFlight(profile)
            pluginLists.forget(account: client.account, profile: profile)
        }
        return try await serial(profile) { [client] in
            PluginResult.read(try await client.call("plugins.manage", action.params(profile: profile), timeout: action.timeout))
        }
    }

    /// [v1.0.0] Checks installed plugins for available updates & compatibility notices (`plugins.manage { action: "check" }`).
    /// Read-only check; returns `[]` cleanly when the gateway lacks `check` (RPC -32601 / 4000).
    func checkPlugins(_ profile: String) async throws -> [PluginCheckRow] {
        do {
            let value = try await client.call("plugins.manage", PluginAction.check.params(profile: profile), timeout: .seconds(60))
            return (value["check_results"]?.array ?? []).compactMap(PluginCheckRow.read)
        } catch let error as RPCError where error.code == -32601 || error.code == 4000 {
            return []
        }
    }

    /// [v1.0.2] Read-only pre-install inspection (`plugins.manage { action: "inspect" }`), returning commit `sha` and
    /// declared `capabilities` (`PluginCapabilityDisclosure`) without mutating installed plugins. Returns `nil` when
    /// an older gateway lacks `inspect` (RPC -32601 / 4000).
    func inspectPlugin(identifier: String, ref: String? = nil, profile: String) async throws -> PluginResult? {
        do {
            let action = PluginAction.inspect(identifier: identifier, ref: ref)
            return PluginResult.read(try await client.call("plugins.manage", action.params(profile: profile), timeout: action.timeout))
        } catch let error as RPCError where error.code == -32601 || error.code == 4000 {
            return nil
        }
    }

    /// [v1.0.2] Read-only pre-install inspection for a curated catalog plugin (`catalog_name`).
    func inspectCatalogPlugin(name: String, profile: String) async throws -> PluginResult? {
        do {
            let action = PluginAction.inspectCatalog(name: name)
            return PluginResult.read(try await client.call("plugins.manage", action.params(profile: profile), timeout: action.timeout))
        } catch let error as RPCError where error.code == -32601 || error.code == 4000 {
            return nil
        }
    }
}
