// [v1.0.0] Live link previews (`GET /api/git/github-pr`, `GET /api/linear/issue`) and bulk session cleanup
// (`session.prune` with `ids`, `empty`, and `skipped_ids`).

import Foundation

/// [v1.0.0] Live GitHub pull-request preview returned by `GET /api/git/github-pr`.
nonisolated struct GitHubPRPreview: Sendable, Hashable {
    var owner: String
    var repo: String
    var number: Int
    var title: String
    var state: String
    var draft: Bool
    var merged: Bool
    var url: String?
    var author: String?
    var headBranch: String?
    var baseBranch: String?
    var additions: Int?
    var deletions: Int?
    var changedFiles: Int?
    var reviewDecision: String?

    static func read(_ value: JSONValue, fallbackOwner: String = "", fallbackRepo: String = "", fallbackNumber: Int = 0) -> GitHubPRPreview? {
        guard value.object != nil else { return nil }
        let number = value["number"]?.int ?? fallbackNumber
        let owner = RosterText.trimmed(value["owner"]) ?? fallbackOwner
        let repo = RosterText.trimmed(value["repo"]) ?? fallbackRepo
        let title = RosterText.trimmed(value["title"]) ?? ""
        guard number > 0 || !title.isEmpty else { return nil }
        return GitHubPRPreview(
            owner: owner,
            repo: repo,
            number: number,
            title: title,
            state: RosterText.trimmed(value["state"]) ?? "open",
            draft: value["draft"]?.bool ?? value["is_draft"]?.bool ?? false,
            merged: value["merged"]?.bool ?? (RosterText.trimmed(value["state"])?.lowercased() == "merged"),
            url: RosterText.trimmed(value["url"]) ?? RosterText.trimmed(value["html_url"]),
            author: RosterText.trimmed(value["author"]) ?? RosterText.trimmed(value["author"]?["login"]),
            headBranch: RosterText.trimmed(value["head_branch"]) ?? RosterText.trimmed(value["head"]),
            baseBranch: RosterText.trimmed(value["base_branch"]) ?? RosterText.trimmed(value["base"]),
            additions: value["additions"]?.int,
            deletions: value["deletions"]?.int,
            changedFiles: value["changed_files"]?.int,
            reviewDecision: RosterText.trimmed(value["review_decision"]) ?? RosterText.trimmed(value["reviewDecision"])
        )
    }
}

/// [v1.0.0] Live Linear issue preview returned by `GET /api/linear/issue`.
nonisolated struct LinearIssuePreview: Sendable, Hashable {
    var workspace: String
    var identifier: String
    var title: String
    var state: String
    var stateType: String?
    var priority: Int?
    var priorityLabel: String?
    var assignee: String?
    var team: String?
    var url: String?
    var labels: [String]

    static func read(_ value: JSONValue, fallbackWorkspace: String = "", fallbackIdentifier: String = "") -> LinearIssuePreview? {
        guard value.object != nil else { return nil }
        let identifier = RosterText.trimmed(value["identifier"]) ?? fallbackIdentifier
        let title = RosterText.trimmed(value["title"]) ?? ""
        guard !identifier.isEmpty || !title.isEmpty else { return nil }
        let state = RosterText.trimmed(value["state"]) ?? RosterText.trimmed(value["state"]?["name"]) ?? ""
        let stateType = RosterText.trimmed(value["state_type"]) ?? RosterText.trimmed(value["state"]?["type"])
        let labels = (value["labels"]?.array ?? []).compactMap { RosterText.trimmed($0) ?? RosterText.trimmed($0["name"]) }
        return LinearIssuePreview(
            workspace: RosterText.trimmed(value["workspace"]) ?? fallbackWorkspace,
            identifier: identifier,
            title: title,
            state: state,
            stateType: stateType,
            priority: value["priority"]?.int,
            priorityLabel: RosterText.trimmed(value["priority_label"]) ?? RosterText.trimmed(value["priorityLabel"]),
            assignee: RosterText.trimmed(value["assignee"]) ?? RosterText.trimmed(value["assignee"]?["name"]),
            team: RosterText.trimmed(value["team"]) ?? RosterText.trimmed(value["team"]?["name"]),
            url: RosterText.trimmed(value["url"]),
            labels: labels
        )
    }
}

/// REST client for v1.0.0 inline link preview routes (`/api/git/github-pr`, `/api/linear/issue`).
nonisolated enum LinkPreviewAPI {
    /// Returns nil on HTTP 404 (not found, no credentials, or pre-v1.0.0 gateway).
    static func githubPR(client: any GatewayClient, owner: String, repo: String, number: Int, profile: String? = nil) async throws -> GitHubPRPreview? {
        var q = [
            URLQueryItem(name: "owner", value: owner),
            URLQueryItem(name: "repo", value: repo),
            URLQueryItem(name: "number", value: String(number)),
        ]
        if let profile, !profile.isEmpty { q.append(URLQueryItem(name: "profile", value: profile)) }
        do {
            let data = try await client.rest("GET", "/api/git/github-pr", query: q, body: nil)
            return GitHubPRPreview.read(try ChatJSON.parse(data), fallbackOwner: owner, fallbackRepo: repo, fallbackNumber: number)
        } catch let http as HTTPError where http.status == 404 {
            return nil
        }
    }

    /// Returns nil on HTTP 404 (not found, Linear not connected, or pre-v1.0.0 gateway).
    static func linearIssue(client: any GatewayClient, workspace: String, identifier: String, profile: String? = nil) async throws -> LinearIssuePreview? {
        var q = [
            URLQueryItem(name: "workspace", value: workspace),
            URLQueryItem(name: "identifier", value: identifier),
        ]
        if let profile, !profile.isEmpty { q.append(URLQueryItem(name: "profile", value: profile)) }
        do {
            let data = try await client.rest("GET", "/api/linear/issue", query: q, body: nil)
            return LinearIssuePreview.read(try ChatJSON.parse(data), fallbackWorkspace: workspace, fallbackIdentifier: identifier)
        } catch let http as HTTPError where http.status == 404 {
            return nil
        }
    }
}

/// [v1.0.0] Result of `session.prune` (`SessionPruneResult`), including `skipped_ids`.
nonisolated struct SessionPruneResult: Sendable, Equatable {
    var deleted: Int
    var routingDeleted: Int?
    var skipped: Int?
    var skippedIds: [String]

    static func read(_ value: JSONValue) -> SessionPruneResult {
        SessionPruneResult(
            deleted: max(0, value["deleted"]?.int ?? 0),
            routingDeleted: value["routing_deleted"]?.int,
            skipped: value["skipped"]?.int,
            skippedIds: (value["skipped_ids"]?.array ?? []).compactMap(\.string)
        )
    }
}

/// [v1.0.0] Bulk session cleanup via `session.prune` (`ids`, `empty`, `never_active_days`, `filters`).
nonisolated enum SessionPruneAPI {
    static func prune(client: any GatewayClient, ids: [String]? = nil, empty: Bool? = nil,
                      neverActiveDays: Double? = nil, filters: JSONValue? = nil) async throws -> SessionPruneResult {
        var params: [String: JSONValue] = [:]
        if let ids { params["ids"] = .array(ids.map(JSONValue.string)) }
        if let empty { params["empty"] = .bool(empty) }
        if let neverActiveDays { params["never_active_days"] = .number(neverActiveDays) }
        if let filters { params["filters"] = filters }
        let answer = try await client.call("session.prune", .object(params), timeout: .seconds(60))
        return SessionPruneResult.read(answer)
    }
}
