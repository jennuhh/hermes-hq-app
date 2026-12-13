// The gateway calls behind Settings' gateway pages, exactly as the web app makes them (`vendor/.../api/config.ts`,
// `api/models.ts`, `settings/vault-settings.tsx`, `settings/billing/api.ts`):
//   GET  /api/config            the record (defaults filled in)        GET /api/config/schema    the field schema
//   GET  /api/config/defaults   Hermes' defaults                        PUT /api/config {config}  a sparse patch (deep-merged)
//   GET  /api/env               keys, redacted                          PUT /api/env {key,value}  DELETE /api/env {key}
//   POST /api/env/reveal {key}  one key's value (rate limited, audited)
//   GET  /api/model/info, /api/model/options, /api/model/auxiliary, /api/model/moa;  POST /api/model/set;  PUT /api/model/moa
//        (each with `?profile=` for one bot's own, as the desktop app scopes them; every Hermes with `profiles.list` takes it)
//   GET  /api/providers/oauth   provider sign-ins          DELETE /api/providers/oauth/{id}   [provider-add] sign out of one
//   GET  /api/credentials/pool  multi-account pools        POST/DELETE /api/credentials/pool  [credential-pool] add/remove pooled keys
//   GET/POST /api/providers/custom-endpoints (+ /validate, /{id}/activate, DELETE /{id})   your own providers
//   RPC  vault.list / vault.add / vault.remove / vault.sources / vault.source.set / vault.unlock / vault.lock, billing.state
// Nothing here logs a value: only which call failed and its status.

import Foundation

nonisolated struct GatewaySettingsAPI: Sendable {
    let client: any GatewayClient
    /// [talk] One bot's own settings (`?profile=`, which Hermes' config and model routes take): the iPhone-voice notice's
    /// Fix… opens that bot's Text to Speech page (docs/spec/3x-talk.md §7.7), and a bot's Default Model is its own.
    /// nil: the gateway's own settings.
    var profile: String? = nil

    init(client: any GatewayClient, profile: String? = nil) {
        self.client = client
        self.profile = profile
    }

    private var profileQuery: [URLQueryItem] { VoiceWire.profileQuery(profile) }

    // MARK: REST plumbing

    @concurrent
    private func json(_ method: String, _ path: String, query: [URLQueryItem] = [], body: JSONValue? = nil) async throws -> JSONValue {
        let data = try await client.rest(method, path, query: query, body: try body?.encoded())
        if data.isEmpty { return .object([:]) }
        return try JSONValue.parseFast(data)
    }

    // MARK: Config

    func config() async throws -> JSONValue { try await json("GET", "/api/config", query: profileQuery) }

    /// Is `path` a folder on the gateway computer (`GET /api/fs/list`: an `entries` array and no `error`)? [settings]
    func folderExists(_ path: String) async throws -> Bool {
        DefaultProjectFolder.isFolder(try await json("GET", "/api/fs/list", query: [URLQueryItem(name: "path", value: path)]))
    }
    func schema() async throws -> [String: ConfigFieldSchema] { ConfigFieldSchema.fields(try await json("GET", "/api/config/schema", query: profileQuery)) }
    func defaults() async throws -> JSONValue { try await json("GET", "/api/config/defaults", query: profileQuery) }

    /// `PUT /api/config` with `{config: patch}`. A gateway answer without `ok: true` is a refusal.
    func saveConfig(_ patch: JSONValue) async throws {
        let answer = try await json("PUT", "/api/config", query: profileQuery, body: ["config": patch])
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
        // [talk] Live voice keeps the voice settings for a minute: a save is read again at once.
        VoiceGateway.forgetConfig()
    }

    // MARK: Keys

    func env() async throws -> [EnvVarInfo] { EnvVarInfo.list(try await json("GET", "/api/env", query: profileQuery)) }

    func setEnv(_ key: String, value: String, providerSetup: Bool = false) async throws {
        var body: [String: JSONValue] = ["key": .string(key), "value": .string(value)]
        if providerSetup { body["provider_setup"] = true }
        let answer = try await json("PUT", "/api/env", query: profileQuery, body: .object(body))
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
    }

    func deleteEnv(_ key: String) async throws {
        let answer = try await json("DELETE", "/api/env", query: profileQuery, body: ["key": .string(key)])
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
    }

    /// The real value: shown, never stored or logged.
    func revealEnv(_ key: String) async throws -> String {
        try await json("POST", "/api/env/reveal", query: profileQuery, body: ["key": .string(key)])["value"]?.string ?? ""
    }

    // MARK: Models

    func modelInfo() async throws -> JSONValue { try await json("GET", "/api/model/info", query: profileQuery) }

    func modelOptions() async throws -> [ModelProviderOption] {
        let answer = try await json("GET", "/api/model/options", query: [URLQueryItem(name: "explicit_only", value: "1")] + profileQuery)
        return (answer["providers"]?.array ?? []).compactMap(ModelProviderOption.init)
    }

    /// [sidebar-usage] The same catalog as the chat's model menu reads it (`model.options`): each row's plan usage and
    /// limits too, with no chat open. The gateway answers from what it last heard and asks the providers again behind
    /// the read, so a second read a few seconds on often knows more (`UsageLimitsModel.worthAskingAgain`).
    func modelCatalog() async throws -> ModelOptions {
        ModelOptions(json: try await json("GET", "/api/model/options", query: [URLQueryItem(name: "explicit_only", value: "1")] + profileQuery))
    }

    func auxiliary() async throws -> [AuxiliaryAssignment] {
        try await json("GET", "/api/model/auxiliary", query: profileQuery)["tasks"]?.array?.compactMap(AuxiliaryAssignment.init) ?? []
    }

    /// `POST /api/model/set`. A `confirm_required` answer throws `.confirm(message)`; send again with `confirm: true`.
    @discardableResult
    func setModel(scope: String, provider: String, model: String, task: String? = nil, baseURL: String? = nil,
                  confirm: Bool = false) async throws -> JSONValue {
        var body: [String: JSONValue] = ["scope": .string(scope), "provider": .string(provider), "model": .string(model)]
        if let task { body["task"] = .string(task) }
        if let baseURL, !baseURL.isEmpty { body["base_url"] = .string(baseURL) }
        if confirm { body["confirm_expensive_model"] = true }
        let answer = try await json("POST", "/api/model/set", query: profileQuery, body: .object(body))
        if answer["confirm_required"]?.bool == true {
            throw ModelSetError.confirm(ModelSwitchWording.plain(answer["confirm_message"]?.string ?? "This model costs more than most. Use it anyway?"))
        }
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
        return answer
    }

    func moa() async throws -> JSONValue { try await json("GET", "/api/model/moa", query: profileQuery) }

    func saveMoa(_ body: JSONValue) async throws -> JSONValue {
        let answer = try await json("PUT", "/api/model/moa", query: profileQuery, body: body)
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
        return answer
    }

    private static func checkRefused(_ answer: JSONValue) throws {
        if answer["ok"]?.bool == false {
            if let message = RosterText.trimmed(answer["error"]) ?? RosterText.trimmed(answer["detail"]) ?? RosterText.trimmed(answer["message"]) {
                throw SettingsSaveError.message(message)
            }
            throw SettingsSaveError.refused
        }
    }

    // MARK: Delegation routing (`DelegationRouting.swift`, `?profile=` scoped)

    func delegationRouting() async throws -> DelegationRoutingState {
        DelegationRoutingState(routingJSON: try await json("GET", "/api/delegation/routing", query: profileQuery))
    }

    @discardableResult
    func selectDelegationBackend(_ backend: String) async throws -> String {
        let normalized = DelegationMode.normalized(backend)
        let answer = try await json("PUT", "/api/delegation/backend", query: profileQuery, body: ["backend": .string(normalized)])
        try Self.checkRefused(answer)
        return DelegationMode.normalized(answer["backend"]?.string ?? normalized)
    }

    @discardableResult
    func saveDelegationModelRoutes(_ map: DelegationModelMap) async throws -> DelegationModelMap {
        let answer = try await json("PUT", "/api/delegation/backends/model_map", query: profileQuery, body: map.wireJSON(includeOriginalName: true))
        try Self.checkRefused(answer)
        return DelegationModelMap(answer[DelegationMode.modelMap])
    }

    @discardableResult
    func saveDelegationProfileRoutes(_ routes: DelegationProfileRoutes) async throws -> DelegationProfileRoutes {
        let answer = try await json("PUT", "/api/delegation/backends/profile_routes", query: profileQuery, body: routes.wireJSON)
        try Self.checkRefused(answer)
        return DelegationProfileRoutes(answer[DelegationMode.profileRoutes])
    }

    // MARK: Advanced Delegation presets (`/api/plugins/advanced-delegation/presets`, `?profile=` scoped)

    func delegationPresets() async throws -> DelegationPresetsState {
        DelegationPresetsState(try await json("GET", "/api/plugins/advanced-delegation/presets", query: profileQuery))
    }

    @discardableResult
    func saveDelegationPreset(_ name: String, overwrite: Bool = false) async throws -> DelegationPresetsState {
        let answer = try await json("POST", "/api/plugins/advanced-delegation/presets", query: profileQuery,
                                    body: ["action": "save", "name": .string(name), "overwrite": .bool(overwrite)])
        try Self.checkRefused(answer)
        return DelegationPresetsState(answer)
    }

    @discardableResult
    func useDelegationPreset(_ name: String) async throws -> DelegationPresetsState {
        let answer = try await json("POST", "/api/plugins/advanced-delegation/presets", query: profileQuery,
                                    body: ["action": "use", "name": .string(name)])
        try Self.checkRefused(answer)
        return DelegationPresetsState(answer)
    }

    @discardableResult
    func renameDelegationPreset(from name: String, to newName: String) async throws -> DelegationPresetsState {
        let answer = try await json("POST", "/api/plugins/advanced-delegation/presets", query: profileQuery,
                                    body: ["action": "rename", "name": .string(name), "new_name": .string(newName)])
        try Self.checkRefused(answer)
        return DelegationPresetsState(answer)
    }

    @discardableResult
    func deleteDelegationPreset(_ name: String) async throws -> DelegationPresetsState {
        let answer = try await json("POST", "/api/plugins/advanced-delegation/presets", query: profileQuery,
                                    body: ["action": "delete", "name": .string(name)])
        try Self.checkRefused(answer)
        return DelegationPresetsState(answer)
    }

    // MARK: Provider sign-ins

    func oauthProviders() async throws -> [OAuthProviderRow] {
        try await json("GET", "/api/providers/oauth", query: profileQuery)["providers"]?.array?.compactMap(OAuthProviderRow.init) ?? []
    }

    /// [v0.23.6] Initiate an OAuth browser/PKCE or device-code sign-in (`POST /api/providers/oauth/{id}/start`).
    func startOAuthLogin(_ id: String) async throws -> OAuthStartSession {
        let answer = try await json("POST", "/api/providers/oauth/\(HistoryRequest.encodePathSegment(id))/start",
                                    query: profileQuery, body: .object([:]))
        guard let session = OAuthStartSession(answer) else { throw SettingsSaveError.refused }
        return session
    }

    /// [v0.23.6] Poll a pending OAuth session (`GET /api/providers/oauth/{id}/poll/{session_id}`).
    func pollOAuthLogin(_ id: String, sessionId: String) async throws -> OAuthPollResult {
        let answer = try await json(
            "GET",
            "/api/providers/oauth/\(HistoryRequest.encodePathSegment(id))/poll/\(HistoryRequest.encodePathSegment(sessionId))",
            query: profileQuery
        )
        return OAuthPollResult(answer)
    }

    /// [v0.23.6] Submit a pasted PKCE authorization code or callback URL (`POST /api/providers/oauth/{id}/submit`).
    func submitOAuthCode(_ id: String, sessionId: String, code: String) async throws -> OAuthPollResult {
        let answer = try await json(
            "POST",
            "/api/providers/oauth/\(HistoryRequest.encodePathSegment(id))/submit",
            query: profileQuery,
            body: .object(["session_id": .string(sessionId), "code": .string(code)])
        )
        return OAuthPollResult(answer)
    }

    /// [v0.23.6] Cancel a pending OAuth session (`DELETE /api/providers/oauth/sessions/{session_id}`).
    func cancelOAuthLogin(sessionId: String) async {
        _ = try? await json("DELETE", "/api/providers/oauth/sessions/\(HistoryRequest.encodePathSegment(sessionId))", query: profileQuery)
    }

    /// [provider-add] [v0.23.6] Signs the gateway out of a provider (`DELETE /api/providers/oauth/{id}`), optionally
    /// passing `mode` (`"sign_out"` keeps the grant; `"disconnect"` revokes it) and `sub` (specific account).
    @discardableResult
    func signOutOAuthProvider(_ id: String, mode: String? = nil, sub: String? = nil) async throws -> OAuthDisconnectResult {
        var query = profileQuery
        if let mode, !mode.isEmpty { query.append(URLQueryItem(name: "mode", value: mode)) }
        if let sub, !sub.isEmpty { query.append(URLQueryItem(name: "sub", value: sub)) }
        let answer = try await json("DELETE", "/api/providers/oauth/\(HistoryRequest.encodePathSegment(id))", query: query)
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
        return OAuthDisconnectResult(answer, fallbackProvider: id, fallbackMode: mode ?? "disconnect")
    }

    // MARK: Credential pools (`CredentialPool.swift`)

    func credentialPools() async throws -> [CredentialPoolProvider] {
        CredentialPoolProvider.list(try await json("GET", "/api/credentials/pool", query: profileQuery))
    }

    @discardableResult
    func addCredentialPoolKey(provider: String, apiKey: String, label: String? = nil) async throws -> CredentialPoolAddResult {
        var body: [String: JSONValue] = [
            "provider": .string(provider),
            "api_key": .string(apiKey),
        ]
        if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            body["label"] = .string(label.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let answer = try await json("POST", "/api/credentials/pool", query: profileQuery, body: .object(body))
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
        return CredentialPoolAddResult(answer)
    }

    @discardableResult
    func removeCredentialPoolEntry(provider: String, index: Int) async throws -> CredentialPoolRemoveResult {
        let answer = try await json(
            "DELETE",
            "/api/credentials/pool/\(HistoryRequest.encodePathSegment(provider))/\(index)",
            query: profileQuery
        )
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
        return CredentialPoolRemoveResult(answer)
    }

    // MARK: Your own providers (`CustomProviders.swift`)

    func customProviders() async throws -> [CustomProvider] {
        CustomProvider.list(try await json("GET", "/api/providers/custom-endpoints", query: profileQuery))
    }

    /// Adds or edits one; answers the list as it now stands.
    func saveCustomProvider(_ draft: CustomProviderDraft) async throws -> [CustomProvider] {
        let answer = try await json("POST", "/api/providers/custom-endpoints", query: profileQuery, body: draft.body)
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
        return CustomProvider.list(answer)
    }

    func testCustomProvider(_ draft: CustomProviderDraft) async throws -> CustomProviderTest {
        CustomProviderTest(try await json("POST", "/api/providers/custom-endpoints/validate", body: draft.body))
    }

    /// Makes it the gateway's default model (its own default model).
    func activateCustomProvider(_ id: String) async throws {
        let answer = try await json("POST", "/api/providers/custom-endpoints/\(HistoryRequest.encodePathSegment(id))/activate",
                                    query: profileQuery)
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
    }

    func deleteCustomProvider(_ id: String) async throws -> [CustomProvider] {
        let answer = try await json("DELETE", "/api/providers/custom-endpoints/\(HistoryRequest.encodePathSegment(id))",
                                    query: profileQuery)
        if answer["ok"]?.bool == false { throw SettingsSaveError.refused }
        return CustomProvider.list(answer)
    }

    // MARK: Config validation issues (v1.0.0)

    /// [v1.0.0] `GET /api/config/issues?profile=...`: startup `config.yaml` warnings/errors.
    /// Returns `[]` cleanly on pre-v1.0.0 gateways (HTTP 404).
    func configIssues() async throws -> [ConfigIssue] {
        do {
            return ConfigIssue.list(try await json("GET", "/api/config/issues", query: profileQuery))
        } catch let error as HTTPError where error.status == 404 {
            return []
        }
    }

    // MARK: RPC (vault, billing)

    func rpc(_ method: String, _ params: JSONValue = .object([:])) async throws -> JSONValue {
        try await client.call(method, params, timeout: .seconds(30))
    }

    /// [v1.0.0] Edits a local vault item in place (`vault.update`). Fields left out (including `password` inside
    /// `secret`) preserve their stored values on the gateway.
    @discardableResult
    func updateVaultItem(id: String?, label: String? = nil, origin: String? = nil, secret: [String: JSONValue]? = nil) async throws -> String {
        var params: [String: JSONValue] = [:]
        if let profile, !profile.isEmpty { params["profile"] = .string(profile) }
        if let id, !id.isEmpty { params["id"] = .string(id) }
        if let label { params["label"] = .string(label) }
        if let origin { params["origin"] = .string(origin) }
        if let secret { params["secret"] = .object(secret) }
        let answer = try await rpc("vault.update", .object(params))
        return RosterText.trimmed(answer["id"]) ?? id ?? ""
    }
}

// MARK: - Answers

nonisolated enum SettingsSaveError: Error, LocalizedError, Equatable {
    case refused
    case message(String)
    var errorDescription: String? {
        switch self {
        case .refused: "Your gateway didn’t accept the change."
        case .message(let text): text
        }
    }
}

nonisolated enum ModelSetError: Error, LocalizedError, Equatable {
    case confirm(String)
    var errorDescription: String? {
        if case .confirm(let message) = self { return message }
        return nil
    }
}

/// A provider row of `/api/model/options` (`ModelOptionProvider`).
nonisolated struct ModelProviderOption: Sendable, Hashable, Identifiable {
    var slug: String
    var name: String
    var models: [String]
    var capabilities: [String: ModelCapabilities] = [:]
    var authenticated: Bool?
    var authType: String?
    var keyEnv: String?
    var apiURL: String?
    var isCurrent: Bool
    var usage: ProviderUsage? = nil
    var limit: ProviderLimit? = nil
    var id: String { slug }

    init(slug: String, name: String, models: [String], capabilities: [String: ModelCapabilities] = [:],
         authenticated: Bool? = nil, authType: String? = nil, keyEnv: String? = nil,
         apiURL: String? = nil, isCurrent: Bool = false, usage: ProviderUsage? = nil, limit: ProviderLimit? = nil) {
        self.slug = slug; self.name = name; self.models = models; self.capabilities = capabilities
        self.authenticated = authenticated; self.authType = authType
        self.keyEnv = keyEnv; self.apiURL = apiURL; self.isCurrent = isCurrent; self.usage = usage; self.limit = limit
    }

    init?(_ value: JSONValue) {
        guard let slug = value["slug"]?.string else { return nil }
        var caps: [String: ModelCapabilities] = [:]
        for (id, entry) in value["capabilities"]?.object ?? [:] {
            caps[id] = ModelCapabilities(fast: entry["fast"]?.bool, reasoning: entry["reasoning"]?.bool,
                                         canDisableReasoning: entry["can_disable_reasoning"]?.bool,
                                         daybreak: entry["daybreak"]?.bool,
                                         ultrafast: entry["ultrafast"]?.bool,
                                         contextWindow: entry["context_window"]?.int.flatMap { $0 > 0 ? $0 : nil },
                                         reasoningEfforts: entry["reasoning_efforts"]?.array?.compactMap(\.string))
        }
        self.init(slug: slug, name: RosterText.trimmed(value["name"]) ?? slug, models: value["models"]?.array?.compactMap(\.string) ?? [],
                  capabilities: caps,
                  authenticated: value["authenticated"]?.bool, authType: value["auth_type"]?.string,
                  keyEnv: RosterText.trimmed(value["key_env"]), apiURL: RosterText.trimmed(value["api_url"]),
                  isCurrent: value["is_current"]?.bool ?? false,
                  usage: ProviderUsage(json: value["usage"]),
                  limit: ProviderLimit(json: value["limit"]))
    }

    /// Signed in or has models (`isProviderReady`).
    var isReady: Bool { authenticated != false || !models.isEmpty }
}

/// One auxiliary task's model (`AuxiliaryTaskAssignment`).
nonisolated struct AuxiliaryAssignment: Sendable, Hashable, Identifiable {
    var task: String
    var provider: String
    var model: String
    var baseURL: String
    var id: String { task }

    init(task: String, provider: String, model: String, baseURL: String = "") {
        self.task = task; self.provider = provider; self.model = model; self.baseURL = baseURL
    }

    init?(_ value: JSONValue) {
        guard let task = value["task"]?.string else { return nil }
        self.init(task: task, provider: value["provider"]?.string ?? "", model: value["model"]?.string ?? "",
                  baseURL: value["base_url"]?.string ?? "")
    }

    /// "auto" / "main" / empty: it follows the main model.
    var followsMain: Bool { ["", "auto", "main"].contains(provider.lowercased()) }

    static let titles: [String: String] = [
        "vision": "Vision", "compression": "Compression", "skills_hub": "Skills Hub", "approval": "Approvals", "mcp": "Connectors",   /* Stress test 2026-10-28 #59, round 2 (both) */
        "title_generation": "Chat Titles", "review": "Review", "triage_specifier": "Triage", "kanban_decomposer": "Kanban Planning",
        "profile_describer": "Bot Descriptions", "curator": "Curator",
    ]

    static func title(_ task: String) -> String { titles[task] ?? ConfigText.pretty(task) }
}

/// Validates external OAuth URLs (`auth_url`, `connections_url`, `docs_url`, `account_card.links`).
/// Requires `https://`, a non-empty host, and no embedded userinfo (`user == nil && password == nil`).
nonisolated enum OAuthURLPolicy {
    static func validatedURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
              let parts = URLComponents(string: trimmed),
              let url = parts.url,
              parts.user == nil, parts.password == nil,
              url.user == nil, url.password == nil,
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty else { return nil }
        return url
    }

    static func validatedString(_ raw: String?) -> String? {
        validatedURL(raw)?.absoluteString
    }
}

/// [v0.23.6] External link declared by a provider profile's `account_card.links`.
nonisolated struct OAuthAccountLink: Sendable, Hashable, Identifiable {
    var label: String
    var url: String
    var id: String { "\(label)|\(url)" }

    init(label: String, url: String) {
        self.label = label; self.url = url
    }

    init?(_ value: JSONValue) {
        guard let label = RosterText.trimmed(value["label"]),
              let url = OAuthURLPolicy.validatedString(RosterText.trimmed(value["url"])) else { return nil }
        self.label = label
        self.url = url
    }
}

/// [v0.23.6] Response from `POST /api/providers/oauth/{id}/start`.
nonisolated struct OAuthStartSession: Sendable, Hashable {
    var sessionId: String
    var flow: String
    var authURL: String?
    var userCode: String?
    var expiresIn: Int?

    init?(_ value: JSONValue) {
        guard let sessionId = RosterText.trimmed(value["session_id"]) else { return nil }
        self.sessionId = sessionId
        self.flow = RosterText.trimmed(value["flow"]) ?? "pkce"
        let rawAuthURL = RosterText.trimmed(value["auth_url"])
            ?? RosterText.trimmed(value["verification_uri_complete"])
            ?? RosterText.trimmed(value["verification_uri"])
        if let rawAuthURL {
            guard let safe = OAuthURLPolicy.validatedString(rawAuthURL) else { return nil }
            self.authURL = safe
        } else {
            self.authURL = nil
        }
        self.userCode = RosterText.trimmed(value["user_code"])
        self.expiresIn = value["expires_in"]?.int
    }
}

/// [v0.23.6] Response from `GET /api/providers/oauth/{id}/poll/{session_id}` or `POST .../submit`.
nonisolated struct OAuthPollResult: Sendable, Hashable {
    var status: String
    var error: String?
    var message: String?

    var isApproved: Bool { status == "approved" || status == "ok" }
    var isPending: Bool { status == "pending" }

    init(_ value: JSONValue) {
        if let s = RosterText.trimmed(value["status"])?.lowercased() {
            status = s
        } else if value["ok"]?.bool == true {
            status = "approved"
        } else {
            status = "error"
        }
        error = RosterText.trimmed(value["error"])
        message = RosterText.trimmed(value["message"]) ?? RosterText.trimmed(value["detail"])
    }
}

/// [v0.23.6] Response from `DELETE /api/providers/oauth/{id}` (supports `mode=sign_out|disconnect`, `sub=...`).
nonisolated struct OAuthDisconnectResult: Sendable, Hashable {
    var provider: String
    var mode: String
    var revoked: Bool
    var revokeError: String?
    var connectionsURL: String?
    var removedSubs: [String]

    init(_ value: JSONValue, fallbackProvider: String, fallbackMode: String) {
        provider = RosterText.trimmed(value["provider"]) ?? fallbackProvider
        mode = RosterText.trimmed(value["mode"]) ?? fallbackMode
        revoked = value["revoked"]?.bool ?? false
        revokeError = RosterText.trimmed(value["revoke_error"])
        connectionsURL = OAuthURLPolicy.validatedString(RosterText.trimmed(value["connections_url"]))
        removedSubs = (value["removed_subs"]?.array ?? []).compactMap(\.string)
    }
}

/// A provider sign-in row of `/api/providers/oauth` (Hermes v0.23.6: PKCE, inherited status, disconnect hints,
/// saved_model completion, and provider-driven account_card extras).
nonisolated struct OAuthProviderRow: Sendable, Hashable, Identifiable {
    var id: String
    var name: String
    var connected: Bool
    var detail: String?
    /// [provider-add] Hermes can sign it out itself (`disconnectable`; false for a sign-in another app owns, like Claude
    /// Code's, or one that is really an API key). An older Hermes without the field offers no Sign Out.
    var canSignOut: Bool
    /// [v0.23.6] `"pkce"`, `"device_code"`, `"external"`, etc.
    var flow: String = "external"
    var cliCommand: String? = nil
    var docsURL: String? = nil
    var disconnectHint: String? = nil
    var disconnectCommand: String? = nil
    /// [v0.23.6] True when a named profile inherits this login from the default profile (`status.inherited`).
    var inherited: Bool = false
    /// [v0.23.6] `"saved_model"` when OAuth sign-in is discontinued (e.g. Qwen) and the saved model remains usable via key.
    var completion: String? = nil
    /// [v0.23.6] Provider-driven account_card presentation extras (`oauth_pkce.py`).
    var splitSignOut: Bool = false
    var subtitle: String? = nil
    var planNotice: String? = nil
    var connectionsLabel: String? = nil
    var connectionsURL: String? = nil
    var links: [OAuthAccountLink] = []
    var signInLabel: String? = nil
    var signOutLabel: String? = nil
    var signOutConfirm: String? = nil
    var disconnectLabel: String? = nil
    var disconnectConfirm: String? = nil

    var isPKCE: Bool { flow.lowercased() == "pkce" }
    var isSavedModelCompletion: Bool { completion?.lowercased() == "saved_model" }
    var effectiveSignInLabel: String { signInLabel ?? "Sign In" }
    var effectiveSignOutLabel: String { signOutLabel ?? "Sign Out" }
    var effectiveDisconnectLabel: String { disconnectLabel ?? "Disconnect" }

    init(id: String, name: String, connected: Bool, detail: String? = nil, canSignOut: Bool = false,
         flow: String = "external", cliCommand: String? = nil, docsURL: String? = nil,
         disconnectHint: String? = nil, disconnectCommand: String? = nil, inherited: Bool = false,
         completion: String? = nil, splitSignOut: Bool = false, subtitle: String? = nil,
         planNotice: String? = nil, connectionsLabel: String? = nil, connectionsURL: String? = nil,
         links: [OAuthAccountLink] = [], signInLabel: String? = nil, signOutLabel: String? = nil,
         signOutConfirm: String? = nil, disconnectLabel: String? = nil, disconnectConfirm: String? = nil) {
        self.id = id; self.name = name; self.connected = connected; self.detail = detail; self.canSignOut = canSignOut
        self.flow = flow; self.cliCommand = cliCommand; self.docsURL = docsURL
        self.disconnectHint = disconnectHint; self.disconnectCommand = disconnectCommand; self.inherited = inherited
        self.completion = completion; self.splitSignOut = splitSignOut; self.subtitle = subtitle
        self.planNotice = planNotice; self.connectionsLabel = connectionsLabel; self.connectionsURL = connectionsURL
        self.links = links; self.signInLabel = signInLabel; self.signOutLabel = signOutLabel
        self.signOutConfirm = signOutConfirm; self.disconnectLabel = disconnectLabel; self.disconnectConfirm = disconnectConfirm
    }

    init?(_ value: JSONValue) {
        guard let id = value["id"]?.string ?? value["provider"]?.string else { return nil }
        self.id = id
        name = RosterText.trimmed(value["name"]) ?? RosterText.trimmed(value["label"]) ?? ConfigText.pretty(id)
        let status = value["status"]
        connected = value["logged_in"]?.bool ?? value["connected"]?.bool ?? status?["logged_in"]?.bool ?? false
        detail = RosterText.trimmed(value["account"]) ?? RosterText.trimmed(status?["account_tier"]) ?? RosterText.trimmed(value["description"])
        canSignOut = connected && value["disconnectable"]?.bool == true
        flow = RosterText.trimmed(value["flow"]) ?? "external"
        cliCommand = RosterText.trimmed(value["cli_command"])
        docsURL = OAuthURLPolicy.validatedString(RosterText.trimmed(value["docs_url"]))
        disconnectHint = RosterText.trimmed(value["disconnect_hint"])
        disconnectCommand = RosterText.trimmed(value["disconnect_command"])
        inherited = status?["inherited"]?.bool ?? value["inherited"]?.bool ?? false
        completion = RosterText.trimmed(value["completion"])
        splitSignOut = value["split_sign_out"]?.bool == true
        subtitle = RosterText.trimmed(value["subtitle"])
        planNotice = RosterText.trimmed(value["plan_notice"])
        connectionsLabel = RosterText.trimmed(value["connections_label"])
        connectionsURL = OAuthURLPolicy.validatedString(RosterText.trimmed(value["connections_url"]))
        links = (value["links"]?.array ?? []).compactMap(OAuthAccountLink.init)
        signInLabel = RosterText.trimmed(value["sign_in_label"])
        signOutLabel = RosterText.trimmed(value["sign_out_label"])
        signOutConfirm = RosterText.trimmed(value["sign_out_confirm"])
        disconnectLabel = RosterText.trimmed(value["disconnect_label"])
        disconnectConfirm = RosterText.trimmed(value["disconnect_confirm"])
    }
}

// MARK: - Failure words (`loadErrorText` / `saveFailureText`)

nonisolated enum SettingsErrorText {
    private static func raw(_ error: Error) -> String {
        if let http = error as? HTTPError {
            if let body = http.body, let data = body.data(using: .utf8), let json = try? JSONValue.parse(data),
               let detail = json["detail"]?.string ?? json["error"]?.string ?? json["message"]?.string {
                return detail
            }
            return "HTTP \(http.status)"
        }
        if let rpc = error as? RPCError { return rpc.message }
        return (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    private static func network(_ text: String) -> Bool {
        text.range(of: #"not connected|not open|offline|can.t reach|could not connect|network connection|internet connection|-100[3459]\b|socket"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func timeout(_ text: String) -> Bool {
        text.range(of: #"timed?\s*out|timeout|took too long|-1001\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Why a Settings list didn't load, in words (never the transport string).
    static func load(_ error: Error) -> String {
        if let failure = error as? GatewayFailure { return failure.localizedDescription }
        if let rpc = error as? RPCError, rpc.isNotConnected { return "HQ can’t reach your gateway right now. It tries again when the connection is back." }
        let text = raw(error)
        if timeout(text) { return "Your gateway didn’t answer in time. It may be busy; try again in a moment." }
        if network(text) { return "HQ can’t reach your gateway right now. It tries again when the connection is back." }
        if (error as? HTTPError)?.status == 404 { return MoreWire.olderHermes }   // Mac UX stress test #10
        return text.count <= 180 && text.range(of: "[{}<>]", options: .regularExpression) == nil && !text.hasPrefix("HTTP ")
            ? text : "Your gateway couldn’t send this list. Try again in a moment."
    }

    /// Why a save didn't reach the gateway, in words.
    static func save(_ error: Error) -> String {
        if let failure = error as? GatewayFailure { return failure.localizedDescription }
        let text = raw(error)
        if timeout(text) { return "Your gateway didn’t answer in time. Try again in a moment." }
        if network(text) || (error as? RPCError)?.isNotConnected == true { return "HQ can’t reach your gateway right now. Try again when it’s back." }
        return text.count <= 180 && text.range(of: "[{}<>]", options: .regularExpression) == nil && !text.hasPrefix("HTTP ")
            ? text : "Your gateway didn’t accept the change."
    }
}
