// [v1.0.0] Gateway-backed Hermes Cloud machines & agent bridge (`/api/cloud/machines*`,
// `/api/cloud/agents/{agent_id}/{start,connect,token}`). Additive alongside direct `CloudGatewayFlow`.

import Foundation

/// Structured error returned by `/api/cloud/*` (`{ detail: { code, message } }`).
nonisolated struct GatewayCloudError: Error, LocalizedError, Sendable, Equatable {
    var status: Int
    var code: String?
    var message: String

    var errorDescription: String? { message }

    static func from(_ error: Error) -> GatewayCloudError? {
        guard let http = error as? HTTPError else { return nil }
        if let body = http.body, let data = body.data(using: .utf8), let json = try? JSONValue.parse(data) {
            if let detailObj = json["detail"]?.object {
                let code = RosterText.trimmed(detailObj["code"])
                let message = RosterText.trimmed(detailObj["message"]) ?? http.plainWords
                return GatewayCloudError(status: http.status, code: code, message: message)
            }
            if let detailStr = RosterText.trimmed(json["detail"]) {
                return GatewayCloudError(status: http.status, code: nil, message: detailStr)
            }
        }
        return GatewayCloudError(status: http.status, code: nil, message: http.plainWords)
    }
}

/// One Hermes Cloud machine / agent row returned by `/api/cloud/machines` or `/api/cloud/agents`.
nonisolated struct CloudMachineAgent: Sendable, Hashable, Identifiable {
    var id: String
    var name: String
    var status: String
    var url: String?
    var accountId: String?
    var orgId: String?

    static func read(_ value: JSONValue) -> CloudMachineAgent? {
        guard let id = RosterText.trimmed(value["agent_id"]) ?? RosterText.trimmed(value["id"]) else { return nil }
        return CloudMachineAgent(
            id: id,
            name: RosterText.trimmed(value["name"]) ?? RosterText.trimmed(value["label"]) ?? id,
            status: RosterText.trimmed(value["status"]) ?? RosterText.trimmed(value["state"]) ?? "unknown",
            url: RosterText.trimmed(value["url"]) ?? RosterText.trimmed(value["gateway_url"]),
            accountId: RosterText.trimmed(value["account_id"]) ?? RosterText.trimmed(value["accountId"]),
            orgId: RosterText.trimmed(value["org_id"]) ?? RosterText.trimmed(value["orgId"])
        )
    }
}

/// Snapshot returned by `GET /api/cloud/machines` and `POST /api/cloud/machines/refresh`.
nonisolated struct CloudMachinesSnapshot: Sendable, Equatable {
    var accountId: String?
    var loggedIn: Bool
    var machines: [CloudMachineAgent]
    var stale: Bool

    static func read(_ value: JSONValue) -> CloudMachinesSnapshot {
        let rows = (value["machines"]?.array ?? value["agents"]?.array ?? []).compactMap(CloudMachineAgent.read)
        return CloudMachinesSnapshot(
            accountId: RosterText.trimmed(value["account_id"]) ?? RosterText.trimmed(value["accountId"]),
            loggedIn: value["logged_in"]?.bool ?? value["loggedIn"]?.bool ?? !rows.isEmpty,
            machines: rows,
            stale: value["stale"]?.bool ?? false
        )
    }
}

/// Result of `POST /api/cloud/agents/{agent_id}/start` or `.../connect`.
nonisolated struct CloudAgentConnectResult: Sendable, Equatable {
    var status: String
    var url: String?
    var ready: Bool

    static func read(_ value: JSONValue) -> CloudAgentConnectResult {
        let status = RosterText.trimmed(value["status"]) ?? RosterText.trimmed(value["state"]) ?? "ok"
        return CloudAgentConnectResult(
            status: status,
            url: RosterText.trimmed(value["url"]) ?? RosterText.trimmed(value["gateway_url"]),
            ready: value["ready"]?.bool ?? (status == "running" || status == "connected" || status == "ok")
        )
    }
}

/// Machine pass returned by `POST /api/cloud/agents/{agent_id}/token`.
nonisolated struct CloudAgentMachineToken: Sendable, Equatable {
    var token: String
    var expiresAt: Double?
    var url: String?

    static func read(_ value: JSONValue) -> CloudAgentMachineToken? {
        guard let token = RosterText.trimmed(value["token"]) ?? RosterText.trimmed(value["access_token"]) else { return nil }
        return CloudAgentMachineToken(
            token: token,
            expiresAt: value["expires_at"]?.double ?? value["expiresAt"]?.double,
            url: RosterText.trimmed(value["url"]) ?? RosterText.trimmed(value["gateway_url"])
        )
    }
}

/// Gateway-backed Cloud bridge client (`/api/cloud/machines*`, `/api/cloud/agents/{id}/{start,connect,token}`).
nonisolated struct GatewayCloudAPI: Sendable {
    let client: any GatewayClient

    private func call(_ method: String, _ path: String, query: [URLQueryItem] = [], body: JSONValue? = nil) async throws -> JSONValue {
        do {
            let data = try await client.rest(method, path, query: query, body: body.flatMap { try? $0.encoded() })
            return data.isEmpty ? .object([:]) : try JSONValue.parseFast(data)
        } catch {
            if let cloudError = GatewayCloudError.from(error) { throw cloudError }
            throw error
        }
    }

    func machines() async throws -> CloudMachinesSnapshot {
        CloudMachinesSnapshot.read(try await call("GET", "/api/cloud/machines"))
    }

    func refreshMachines(accountId: String? = nil) async throws -> CloudMachinesSnapshot {
        let body: JSONValue? = accountId.flatMap { $0.isEmpty ? nil : .object(["accountId": .string($0)]) }
        return CloudMachinesSnapshot.read(try await call("POST", "/api/cloud/machines/refresh", body: body))
    }

    func discoverAgents(org: String? = nil, account: String? = nil) async throws -> [CloudMachineAgent] {
        var q: [URLQueryItem] = []
        if let org, !org.isEmpty { q.append(URLQueryItem(name: "org", value: org)) }
        if let account, !account.isEmpty { q.append(URLQueryItem(name: "account", value: account)) }
        let json = try await call("GET", "/api/cloud/agents", query: q)
        return (json["agents"]?.array ?? json["machines"]?.array ?? json.array ?? []).compactMap(CloudMachineAgent.read)
    }

    func startAgent(_ agentId: String, account: String? = nil) async throws -> CloudAgentConnectResult {
        let q = account.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "account", value: $0)] } ?? []
        let encoded = HistoryRequest.encodePathSegment(agentId)
        return CloudAgentConnectResult.read(try await call("POST", "/api/cloud/agents/\(encoded)/start", query: q))
    }

    func connectAgent(_ agentId: String, account: String? = nil) async throws -> CloudAgentConnectResult {
        let q = account.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "account", value: $0)] } ?? []
        let encoded = HistoryRequest.encodePathSegment(agentId)
        return CloudAgentConnectResult.read(try await call("POST", "/api/cloud/agents/\(encoded)/connect", query: q))
    }

    /// Mints or retrieves a cached agent-audience machine token (`POST /api/cloud/agents/{agent_id}/token`).
    /// Pass `rejectedToken` after a 401 from the remote agent to force re-minting.
    func mintAgentToken(_ agentId: String, account: String? = nil, rejectedToken: String? = nil) async throws -> CloudAgentMachineToken? {
        let q = account.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "account", value: $0)] } ?? []
        let body: JSONValue? = rejectedToken.flatMap { $0.isEmpty ? nil : .object(["rejectedToken": .string($0)]) }
        let encoded = HistoryRequest.encodePathSegment(agentId)
        return CloudAgentMachineToken.read(try await call("POST", "/api/cloud/agents/\(encoded)/token", query: q, body: body))
    }
}
