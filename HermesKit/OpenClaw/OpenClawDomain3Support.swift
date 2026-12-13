// Pure, unit-testable OpenClaw 2026.10.2 Domain 3 wire builders, parsers, and state engines
// (Workboard, Dashboards & Progress Cards, Activity/Audit/Task Suggestions/Artifacts, Labs, Logbook, Profile/GitHub).

import Foundation

// MARK: - Workboard Support

nonisolated enum OpenClawWorkboardSupport {
    /// Canonical OpenClaw 2026.10.2 `WORKBOARD_STATUSES` (`dist/src-C_j7E0TD.mjs:27-43`). Never includes `"in_progress"`.
    static let canonicalStatuses: [String] = [
        "triage", "backlog", "todo", "scheduled", "ready", "running", "review", "blocked", "done",
    ]

    static let canonicalPriorities: [String] = ["low", "normal", "high", "urgent"]

    struct BoardSummary: Identifiable, Hashable, Sendable {
        var id: String
        var name: String
        var kind: String // "cards" | "sessions"
        var description: String
        var icon: String?
        var color: String?
        var archived: Bool
        var archivedAt: Double?
        var totalCount: Int
        var activeCount: Int
        var archivedCount: Int
        var automationJobId: String?
        var defaultWorkspace: String?
    }

    struct CardComment: Identifiable, Hashable, Sendable {
        var id: String
        var author: String
        var body: String
        var createdAtMs: Double?
    }

    struct CardLink: Identifiable, Hashable, Sendable {
        var id: String
        var type: String
        var targetCardId: String?
        var title: String?
        var url: String?
    }

    struct CardProof: Identifiable, Hashable, Sendable {
        var id: String
        var status: String
        var label: String
        var command: String?
        var url: String?
        var note: String?
    }

    struct CardDiagnostic: Identifiable, Hashable, Sendable {
        var id: String
        var severity: String
        var message: String
    }

    struct Card: Identifiable, Hashable, Sendable {
        var id: String
        var boardId: String
        var title: String
        var notes: String
        var status: String
        var priority: String
        var assignee: String?
        var sessionKey: String?
        var runId: String?
        var executionStatus: String?
        var updatedAt: Double?
        var createdAt: Double?
        var archived: Bool
        var archivedAt: Double?
        var labels: [String]
        var comments: [CardComment]
        var commentCount: Int
        var attemptCount: Int
        var failureCount: Int
        var links: [CardLink]
        var proofs: [CardProof]
        var diagnostics: [CardDiagnostic]
        var hasClaim: Bool
        var claimOwner: String?
        var templateId: String?
        var workspace: String?
    }

    struct SessionTile: Identifiable, Hashable, Sendable {
        var id: String { key }
        var key: String
        var columnId: String
        var title: String
        var agentId: String
        var runState: String
        var reason: String
        var headline: String?
        var source: String?
        var prSummary: String?
        var lastActivityAt: Double?
    }

    struct SessionsColumn: Identifiable, Hashable, Sendable {
        var id: String
        var label: String
        var description: String
        var color: String?
        var sessions: [SessionTile]
        // sessionsBoard.update replaces the complete column list. Keep both a single
        // match object and an ordered array of match rules intact during edits.
        var match: JSONValue?
        var fallback: Bool?

        var updatePayload: JSONValue {
            var fields: [String: JSONValue] = [
                "id": .string(id),
                "label": .string(label.trimmingCharacters(in: .whitespacesAndNewlines)),
                "description": .string(description.trimmingCharacters(in: .whitespacesAndNewlines)),
            ]
            if let color, !color.isEmpty { fields["color"] = .string(color) }
            if let match { fields["match"] = match }
            if let fallback { fields["fallback"] = .bool(fallback) }
            return .object(fields)
        }
    }

    struct SessionsBoardSnapshot: Sendable {
        var columns: [SessionsColumn]
        var people: [(id: String, label: String)]
        var warning: String?
        var agentSessionKey: String?
    }

    /// OpenClaw 2026.10.2 board ID rule: `^[a-z0-9][a-z0-9._-]{0,79}$`.
    static func isValidBoardId(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 80 else { return false }
        let scalars = Array(id.unicodeScalars)
        guard let first = scalars.first,
              (first.value >= 97 && first.value <= 122) || (first.value >= 48 && first.value <= 57) else {
            return false
        }
        return scalars.allSatisfy { s in
            (s.value >= 97 && s.value <= 122) ||
            (s.value >= 48 && s.value <= 57) ||
            s == "." || s == "_" || s == "-"
        }
    }

    /// Generates a valid, unique board ID (`<= 80` chars) that NEVER collides with an existing board ID
    /// (preventing `workboard.boards.upsert` from silently overwriting an existing board).
    static func uniqueBoardId(fromName name: String, existingIds: Set<String>) -> String {
        let lower = name.lowercased()
        var slug = ""
        var lastDash = false
        for scalar in lower.unicodeScalars {
            let isAlphaNum = (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
            if isAlphaNum {
                slug.unicodeScalars.append(scalar)
                lastDash = false
            } else if !slug.isEmpty && !lastDash {
                slug.append("-")
                lastDash = true
            }
        }
        slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if slug.count > 68 { slug = String(slug.prefix(68)).trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
        let base = isValidBoardId(slug) ? slug : "board-\(UUID().uuidString.prefix(8).lowercased())"
        if !existingIds.contains(base) && isValidBoardId(base) {
            return base
        }
        for i in 2...999 {
            let candidate = "\(String(base.prefix(74)))-\(i)"
            if !existingIds.contains(candidate) && isValidBoardId(candidate) {
                return candidate
            }
        }
        return "board-\(UUID().uuidString.prefix(8).lowercased())"
    }

    /// Detects `workboard_conflict` / `workboard_card_conflict` structurally (NEVER by English message substring).
    static func isCardConflict(_ error: Error) -> Bool {
        if OpenClawErrors.detailType(for: error) == "workboard_card_conflict" { return true }
        if OpenClawErrors.code(for: error) == "workboard_conflict" { return true }
        return false
    }

    /// Extracts the server's latest card payload attached to a `workboard_card_conflict` error if present.
    static func conflictCard(from error: Error) -> Card? {
        guard let rpc = error as? RPCError,
              let cardObj = rpc.data?["card"],
              cardObj.object != nil else { return nil }
        return parseCard(cardObj)
    }

    /// Builds `workboard.sessionsBoard.read` params matching OpenClaw 2026.10.2 strict `sessionsBoardView()` allowlist
    /// (ONLY `involvingMe`, `includePeople`, `involvingProfileId` — NEVER `includeAll`).
    static func sessionsBoardReadParams(
        boardId: String,
        includePeople: Bool = true,
        involvingMe: Bool = false,
        involvingProfileId: String? = nil
    ) -> JSONValue {
        var view: [String: JSONValue] = [:]
        if includePeople { view["includePeople"] = .bool(true) }
        if involvingMe { view["involvingMe"] = .bool(true) }
        if let profile = involvingProfileId?.trimmingCharacters(in: .whitespacesAndNewlines), !profile.isEmpty {
            view["involvingProfileId"] = .string(profile)
        }
        var params: [String: JSONValue] = ["boardId": .string(boardId)]
        if !view.isEmpty { params["view"] = .object(view) }
        return .object(params)
    }

    /// Parses `workboard.boards.list` / `workboard.cards.list` `boards[]`:
    /// `archived` is an integer count of archived cards; board archive state is `archivedAt` (epoch ms).
    static func parseBoards(_ rawBoards: [JSONValue]) -> [BoardSummary] {
        rawBoards.compactMap { b in
            guard let id = b["id"]?.string, !id.isEmpty else { return nil }
            let archivedAt = b["archivedAt"]?.double
            let isArchived = (archivedAt ?? 0) > 0
            return BoardSummary(
                id: id,
                name: b["name"]?.string ?? id,
                kind: b["kind"]?.string ?? "cards",
                description: b["description"]?.string ?? "",
                icon: RosterText.trimmed(b["icon"]),
                color: RosterText.trimmed(b["color"]) ?? RosterText.trimmed(b["appearance"]?["color"]),
                archived: isArchived,
                archivedAt: archivedAt,
                totalCount: b["total"]?.int ?? 0,
                activeCount: b["active"]?.int ?? 0,
                archivedCount: b["archived"]?.int ?? 0,
                automationJobId: RosterText.trimmed(b["automationJobId"]),
                defaultWorkspace: RosterText.trimmed(b["defaultWorkspace"])
            )
        }
    }

    /// Parses a single `WorkboardCard` using authoritative 2026.10.2 paths:
    /// - `boardId`: `metadata.automation.boardId ?? "default"`
    /// - `archived`: `(metadata.archivedAt ?? 0) > 0`
    /// - `labels`: top-level `labels[]`
    /// - `comments`: `metadata.comments[]` with numeric `createdAt`
    /// - `attemptCount`: `metadata.attempts.count`
    /// - `failureCount`: `metadata.failureCount`
    /// - `sessionKey`: `sessionKey ?? execution.sessionKey ?? metadata.sessionKey`
    static func parseCard(_ c: JSONValue) -> Card? {
        guard let id = c["id"]?.string, !id.isEmpty else { return nil }
        let meta = c["metadata"]
        let automation = meta?["automation"]
        let boardId = RosterText.trimmed(automation?["boardId"])
            ?? RosterText.trimmed(c["boardId"])
            ?? "default"
        let archivedAt = meta?["archivedAt"]?.double
        let archived = (archivedAt ?? 0) > 0
        let labels = (c["labels"]?.array ?? []).compactMap(\.string)
        let sessionKey = RosterText.trimmed(c["sessionKey"])
            ?? RosterText.trimmed(c["execution"]?["sessionKey"])
            ?? RosterText.trimmed(meta?["sessionKey"])
        let runId = RosterText.trimmed(c["runId"]) ?? RosterText.trimmed(c["execution"]?["runId"])

        let rawComments = meta?["comments"]?.array ?? []
        let comments: [CardComment] = rawComments.enumerated().compactMap { idx, cm in
            let body = cm["body"]?.string ?? cm["text"]?.string ?? ""
            guard !body.isEmpty else { return nil }
            let cid = cm["id"]?.string ?? "\(id)-c-\(idx)"
            let author = RosterText.trimmed(cm["author"]) ?? RosterText.trimmed(cm["actor"]) ?? "Operator"
            return CardComment(id: cid, author: author, body: body, createdAtMs: cm["createdAt"]?.double)
        }

        let links: [CardLink] = (meta?["links"]?.array ?? []).enumerated().compactMap { idx, lk in
            let lid = lk["id"]?.string ?? "\(id)-l-\(idx)"
            let type = lk["type"]?.string ?? "link"
            return CardLink(
                id: lid,
                type: type,
                targetCardId: RosterText.trimmed(lk["targetCardId"]),
                title: RosterText.trimmed(lk["title"]),
                url: RosterText.trimmed(lk["url"])
            )
        }

        let proofs: [CardProof] = (meta?["proof"]?.array ?? []).enumerated().compactMap { idx, pf in
            let pid = pf["id"]?.string ?? "\(id)-p-\(idx)"
            return CardProof(
                id: pid,
                status: pf["status"]?.string ?? "recorded",
                label: RosterText.trimmed(pf["label"]) ?? RosterText.trimmed(pf["command"]) ?? "Proof",
                command: RosterText.trimmed(pf["command"]),
                url: RosterText.trimmed(pf["url"]),
                note: RosterText.trimmed(pf["note"])
            )
        }

        let diagnostics: [CardDiagnostic] = (meta?["diagnostics"]?.array ?? []).enumerated().compactMap { idx, d in
            let msg = RosterText.trimmed(d["message"]) ?? RosterText.trimmed(d["summary"]) ?? d.string ?? ""
            guard !msg.isEmpty else { return nil }
            return CardDiagnostic(id: "\(id)-d-\(idx)", severity: d["severity"]?.string ?? "warning", message: msg)
        }

        let attempts = meta?["attempts"]?.array?.count ?? 0
        let failures = meta?["failureCount"]?.int ?? 0
        let claimObj = meta?["claim"]?.object
        let claimOwner = RosterText.trimmed(meta?["claim"]?["ownerId"])

        return Card(
            id: id,
            boardId: boardId,
            title: c["title"]?.string ?? id,
            notes: c["notes"]?.string ?? "",
            status: c["status"]?.string ?? "todo",
            priority: c["priority"]?.string ?? "normal",
            assignee: RosterText.trimmed(c["agentId"]),
            sessionKey: sessionKey,
            runId: runId,
            executionStatus: RosterText.trimmed(c["execution"]?["status"]),
            updatedAt: c["updatedAt"]?.double,
            createdAt: c["createdAt"]?.double,
            archived: archived,
            archivedAt: archivedAt,
            labels: labels,
            comments: comments,
            commentCount: comments.count,
            attemptCount: attempts,
            failureCount: failures,
            links: links,
            proofs: proofs,
            diagnostics: diagnostics,
            hasClaim: claimObj != nil,
            claimOwner: claimOwner,
            templateId: RosterText.trimmed(meta?["templateId"]),
            workspace: RosterText.trimmed(automation?["workspace"])
        )
    }

    /// Parses `workboard.sessionsBoard.read` / `.move` response where `sessions[]` is a flat top-level array
    /// and each session carries `columnId`.
    static func parseSessionsBoard(_ res: JSONValue) -> SessionsBoardSnapshot {
        let rawCols = res["columns"]?.array ?? res["board"]?["sessions"]?["columns"]?.array ?? []
        let rawFlatSessions = res["sessions"]?.array ?? []

        let fallback = rawCols.first { $0["fallback"]?.bool == true }?["id"]?.string ?? rawCols.last?["id"]?.string ?? "done"
        var tilesByColumn: [String: [SessionTile]] = [:]
        for s in rawFlatSessions {
            guard let key = RosterText.trimmed(s["key"]) ?? RosterText.trimmed(s["sessionKey"]), !key.isEmpty else { continue }
            let colId = RosterText.trimmed(s["columnId"]) ?? fallback
            let title = OpenClawActivitySupport.sessionTitle(s, key: key)
            let agentId = RosterText.trimmed(s["agentId"]) ?? OpenClawTranslation.agentId(fromSessionKey: key)
            let run = RosterText.trimmed(s["run"]) ?? RosterText.trimmed(s["status"]) ?? "idle"
            let reason = s["reason"]?.string ?? ""
            let headline = RosterText.trimmed(s["observerDigest"]?["headline"])
            let source = RosterText.trimmed(s["source"])
            let prs = s["pullRequests"]?.array ?? []
            let prSummary: String? = prs.isEmpty ? nil : prs.compactMap { pr -> String? in
                guard let num = pr["number"]?.int else { return nil }
                let st = RosterText.trimmed(pr["state"]) ?? ""
                return st.isEmpty ? "#\(num)" : "#\(num) · \(st)"
            }.joined(separator: ", ")
            let tile = SessionTile(
                key: key,
                columnId: colId,
                title: title,
                agentId: agentId,
                runState: run,
                reason: reason,
                headline: headline,
                source: source,
                prSummary: prSummary,
                lastActivityAt: s["lastActivityAt"]?.double ?? s["updatedAt"]?.double
            )
            tilesByColumn[colId, default: []].append(tile)
        }

        let columns: [SessionsColumn] = rawCols.compactMap { col in
            guard let id = col["id"]?.string, !id.isEmpty else { return nil }
            return SessionsColumn(
                id: id,
                label: col["label"]?.string ?? id,
                description: col["description"]?.string ?? "",
                color: RosterText.trimmed(col["color"]),
                sessions: tilesByColumn[id] ?? [],
                match: col["match"],
                fallback: col["fallback"]?.bool
            )
        }

        return SessionsBoardSnapshot(
            columns: columns,
            people: OpenClawActivitySupport.sessionPeople(res),
            warning: RosterText.trimmed(res["warning"]),
            agentSessionKey: RosterText.trimmed(res["board"]?["sessions"]?["agentSessionKey"])
        )
    }

    /// Formats a `workboard.cards.dispatch` result including `started`, `promoted`, `reclaimed`, `blocked`, `orchestrated`, and `startFailures`.
    static func formatDispatchBanner(_ res: JSONValue) -> String {
        let started = res["started"]?.array?.count ?? 0
        let promoted = res["promoted"]?.array?.count ?? 0
        let reclaimed = res["reclaimed"]?.array?.count ?? 0
        let blocked = res["blocked"]?.array?.count ?? 0
        let orchestrated = res["orchestrated"]?.array?.count ?? 0
        let failures = res["startFailures"]?.array ?? []

        var parts: [String] = []
        if started > 0 { parts.append("\(started) started") }
        if promoted > 0 { parts.append("\(promoted) promoted") }
        if reclaimed > 0 { parts.append("\(reclaimed) reclaimed") }
        if orchestrated > 0 { parts.append("\(orchestrated) orchestrated") }
        if blocked > 0 { parts.append("\(blocked) blocked") }
        if !failures.isEmpty {
            let firstReason = RosterText.trimmed(failures.first?["error"]) ?? RosterText.trimmed(failures.first?["reason"])
            if let firstReason {
                parts.append("\(failures.count) failed (\(firstReason))")
            } else {
                parts.append("\(failures.count) failed")
            }
        }
        return parts.isEmpty ? "Dispatch checked (no ready cards started)." : "Dispatch: \(parts.joined(separator: ", "))."
    }
}

// MARK: - Dashboards & Widget Sandbox Support

nonisolated enum OpenClawDashboardsSupport {
    struct ValidationError: Error, Equatable, Sendable {
        var message: String
    }

    /// Builds `board.widget.grant` params strictly conforming to `BoardWidgetGrantParamsSchema`:
    /// `decision: "granted" | "rejected"`, `revision >= 1`, `instanceId: NonEmptyString`.
    static func buildGrantParams(
        sessionKey: String,
        agentId: String?,
        widgetName: String,
        allow: Bool,
        revision: Int,
        instanceId: String?
    ) -> Result<JSONValue, ValidationError> {
        guard !sessionKey.isEmpty else { return .failure(ValidationError(message: "Session key is required.")) }
        guard !widgetName.isEmpty else { return .failure(ValidationError(message: "Widget name is required.")) }
        guard revision >= 1 else { return .failure(ValidationError(message: "Widget revision must be >= 1.")) }
        guard let inst = instanceId?.trimmingCharacters(in: .whitespacesAndNewlines), !inst.isEmpty else {
            return .failure(ValidationError(message: "Widget instanceId is missing; refresh the board before granting."))
        }
        var p: [String: JSONValue] = [
            "sessionKey": .string(sessionKey),
            "name": .string(widgetName),
            "decision": .string(allow ? "granted" : "rejected"),
            "revision": .number(Double(revision)),
            "instanceId": .string(inst),
        ]
        if let agentId, !agentId.isEmpty { p["agentId"] = .string(agentId) }
        return .success(.object(p))
    }

    /// Resolves a widget `frameUrl` strictly against the active gateway origin (rejecting cross-origin URLs).
    static func resolveSameOriginFrameURL(frameUrl: String, gatewayBaseURL: URL) -> URL? {
        let trimmed = frameUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        guard let resolved = URL(string: trimmed, relativeTo: gatewayBaseURL)?.absoluteURL else { return nil }
        guard resolved.user == nil, resolved.password == nil else { return nil }
        let scheme = (resolved.scheme ?? "").lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }
        guard sameOrigin(resolved, gatewayBaseURL) else { return nil }
        return resolved
    }

    /// Resolves optional `sandboxOrigin` / `sandboxPort` + `sandboxUrl` into a probeable URL.
    /// Security: `sandboxUrl` must be a safe relative path (leading `/`, not `//`, no scheme/host/userinfo);
    /// `sandboxOrigin` must match `gatewayBaseURL` scheme and host (never downgrading `https` -> `http` or
    /// targeting a different host); `sandboxPort` and any explicit origin port must be in `1...65535`.
    static func resolveSandboxProbeURL(
        sandboxUrl: String?,
        sandboxOrigin: String?,
        sandboxPort: Int?,
        gatewayBaseURL: URL
    ) -> URL? {
        guard let sandboxUrl, !sandboxUrl.isEmpty else { return nil }
        guard isSafeRelativeProbePath(sandboxUrl) else { return nil }

        guard let gwScheme = gatewayBaseURL.scheme?.lowercased(),
              gwScheme == "http" || gwScheme == "https",
              let gwHost = gatewayBaseURL.host?.lowercased(), !gwHost.isEmpty else {
            return nil
        }

        if let originStr = sandboxOrigin?.trimmingCharacters(in: .whitespacesAndNewlines), !originStr.isEmpty {
            guard let originURL = URL(string: originStr),
                  let originComps = URLComponents(url: originURL, resolvingAgainstBaseURL: false),
                  originComps.user == nil, originComps.password == nil,
                  let originScheme = originComps.scheme?.lowercased(), originScheme == gwScheme,
                  let originHost = originComps.host?.lowercased(), originHost == gwHost else {
                return nil
            }
            if let port = originComps.port, !(1...65535).contains(port) {
                return nil
            }
            guard let resolved = URL(string: sandboxUrl, relativeTo: originURL)?.absoluteURL,
                  resolved.scheme?.lowercased() == gwScheme,
                  resolved.host?.lowercased() == gwHost,
                  resolved.user == nil, resolved.password == nil else {
                return nil
            }
            return resolved
        }
        if let port = sandboxPort {
            guard (1...65535).contains(port),
                  var comps = URLComponents(url: gatewayBaseURL, resolvingAgainstBaseURL: false) else {
                return nil
            }
            comps.port = port
            comps.path = ""
            comps.query = nil
            comps.fragment = nil
            comps.user = nil
            comps.password = nil
            guard let originURL = comps.url,
                  let resolved = URL(string: sandboxUrl, relativeTo: originURL)?.absoluteURL,
                  resolved.scheme?.lowercased() == gwScheme,
                  resolved.host?.lowercased() == gwHost,
                  resolved.user == nil, resolved.password == nil else {
                return nil
            }
            return resolved
        }
        return nil
    }

    private static func isSafeRelativeProbePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\") else { return false }
        guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return false }
        guard let comps = URLComponents(string: path) else { return false }
        return comps.scheme == nil && comps.host == nil && comps.user == nil && comps.password == nil && comps.port == nil
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        let sa = (a.scheme ?? "").lowercased()
        let sb = (b.scheme ?? "").lowercased()
        guard !sa.isEmpty, sa == sb else { return false }
        guard let ha = a.host?.lowercased(), !ha.isEmpty,
              let hb = b.host?.lowercased(), ha == hb else { return false }
        let pa = a.port ?? ((sa == "https" || sa == "wss") ? 443 : 80)
        let pb = b.port ?? ((sb == "https" || sb == "wss") ? 443 : 80)
        return pa == pb
    }

    /// Sanitizes tab IDs for `BoardTabIdSchema` (`^[a-z0-9-]{1,40}$`).
    static func makeTabId(fromTitle title: String, existing: Set<String>) -> String {
        let raw = title.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = raw.isEmpty ? "tab-\(UUID().uuidString.prefix(6).lowercased())" : String(raw.prefix(34))
        if !existing.contains(base) { return base }
        for i in 2...99 {
            let candidate = "\(String(base.prefix(36)))-\(i)"
            if !existing.contains(candidate) { return candidate }
        }
        return "tab-\(UUID().uuidString.prefix(6).lowercased())"
    }

    /// Validates an external URL requested by a widget via `host.open` (strictly `http://` or `https://`).
    static func isAllowedExternalWidgetLink(_ raw: String) -> Bool {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}

// MARK: - Activity, Audit, Task Suggestions & Artifacts Support

nonisolated enum OpenClawActivitySupport {
    /// Workboard forwards the sessions.list people facet unchanged.
    static func sessionPeople(_ response: JSONValue) -> [(id: String, label: String)] {
        var seen = Set<String>()
        return (response["people"]?.array ?? []).compactMap { p in
            guard let id = RosterText.trimmed(p["identity"]?["id"]) ?? RosterText.trimmed(p["profileId"]) ?? RosterText.trimmed(p["id"]),
                  seen.insert(id).inserted else { return nil }
            let label = RosterText.trimmed(p["label"]) ?? RosterText.trimmed(p["displayName"]) ?? id
            return (id: id, label: label)
        }
    }

    static func sessionTitle(_ row: JSONValue, key: String) -> String {
        for field in ["customName", "label", "derivedTitle", "displayName", "subject", "title"] {
            if let text = RosterText.trimmed(row[field]), text != key { return text }
        }
        return OpenClawWorkspaceParser.fallbackDisplayName(forKey: key)
    }

    /// Match sessions.list sortBy=activity. Renaming a session can update its metadata
    /// without changing the day of its last conversation.
    static func activityTimeMs(_ row: JSONValue) -> Double {
        let activity = OpenClawTranslation.unixSeconds(row["lastActivityAt"]) ?? 0
        let interaction = OpenClawTranslation.unixSeconds(row["lastInteractionAt"]) ?? 0
        if max(activity, interaction) > 0 { return max(activity, interaction) * 1000 }
        return (OpenClawTranslation.unixSeconds(row["updatedAt"]) ?? OpenClawTranslation.unixSeconds(row["createdAt"]) ?? 0) * 1000
    }

    struct AuditEventRow: Identifiable, Hashable, Sendable {
        var id: String
        var kind: String // agent_run | tool_action | message
        var eventType: String
        var action: String
        var title: String
        var detail: String
        var status: String
        var outcome: String?
        var toolName: String?
        var channel: String?
        var direction: String?
        var errorCode: String?
        var reasonCode: String?
        var failureStage: String?
        var actorLabel: String?
        var durationMs: Int?
        var agentId: String?
        var runId: String?
        var sessionKey: String?
        var occurredAtMs: Double?
    }

    struct TaskSuggestionRow: Identifiable, Hashable, Sendable {
        var id: String
        var title: String
        var tldr: String
        var prompt: String
        var cwd: String
        var sessionKey: String
        var agentId: String?
        var createdAtMs: Double?
    }

    struct ArtifactSummaryRow: Identifiable, Hashable, Sendable {
        var id: String
        var title: String
        var type: String
        var mimeType: String?
        var sizeBytes: Int?
        var sessionKey: String?
        var runId: String?
        var downloadMode: String?
        var filename: String?
        var agentId: String?
    }

    /// Parses OpenClaw 2026.10.2 `AuditActivityEventV1Schema` accurately (reading `eventId`, `occurredAt`,
    /// `toolName`, `channel`, `direction`, `outcome`, `errorCode`, `reasonCode`, `failureStage`, `actor`, `durationMs`).
    static func parseAuditEvent(_ e: JSONValue, fallbackIndex: Int) -> AuditEventRow {
        let id = RosterText.trimmed(e["eventId"]) ?? RosterText.trimmed(e["id"]) ?? "ev-\(fallbackIndex)"
        let kind = e["kind"]?.string ?? e["eventType"]?.string ?? "event"
        let eventType = e["eventType"]?.string ?? kind
        let action = e["action"]?.string ?? kind
        let toolName = RosterText.trimmed(e["toolName"])
        let channel = RosterText.trimmed(e["channel"])
        let direction = RosterText.trimmed(e["direction"])
        let status = e["status"]?.string ?? e["outcome"]?.string ?? ""
        let outcome = RosterText.trimmed(e["outcome"])
        let errorCode = RosterText.trimmed(e["errorCode"])
        let reasonCode = RosterText.trimmed(e["reasonCode"])
        let failureStage = RosterText.trimmed(e["failureStage"])
        let actorId = RosterText.trimmed(e["actor"]?["id"])
        let actorType = RosterText.trimmed(e["actor"]?["type"])
        let actorLabel: String? = [actorType, actorId].compactMap { $0 }.isEmpty
            ? nil
            : [actorType, actorId].compactMap { $0 }.joined(separator: ":")

        let title: String
        if let toolName {
            title = "\(toolName) · \(action)"
        } else if let channel {
            let dirPrefix = direction.map { "\($0) " } ?? ""
            title = "\(dirPrefix)\(channel) · \(action)"
        } else {
            title = action
        }

        let detailParts: [String] = [
            errorCode.map { "Error: \($0)" },
            reasonCode.map { "Reason: \($0)" },
            failureStage.map { "Stage: \($0)" },
            RosterText.trimmed(e["sessionKey"]),
        ].compactMap { $0 }

        return AuditEventRow(
            id: id,
            kind: kind,
            eventType: eventType,
            action: action,
            title: title,
            detail: detailParts.joined(separator: " · "),
            status: status,
            outcome: outcome,
            toolName: toolName,
            channel: channel,
            direction: direction,
            errorCode: errorCode,
            reasonCode: reasonCode,
            failureStage: failureStage,
            actorLabel: actorLabel,
            durationMs: e["durationMs"]?.int,
            agentId: RosterText.trimmed(e["agentId"]),
            runId: RosterText.trimmed(e["runId"]),
            sessionKey: RosterText.trimmed(e["sessionKey"]),
            occurredAtMs: e["occurredAt"]?.double ?? e["createdAt"]?.double
        )
    }

    static func parseTaskSuggestion(_ s: JSONValue) -> TaskSuggestionRow? {
        guard let id = RosterText.trimmed(s["id"]) ?? RosterText.trimmed(s["taskId"]) else { return nil }
        return TaskSuggestionRow(
            id: id,
            title: RosterText.trimmed(s["title"]) ?? id,
            tldr: s["tldr"]?.string ?? "",
            prompt: s["prompt"]?.string ?? "",
            cwd: s["cwd"]?.string ?? "",
            sessionKey: s["sessionKey"]?.string ?? "",
            agentId: RosterText.trimmed(s["agentId"]),
            createdAtMs: s["createdAt"]?.double
        )
    }

    static func buildTaskAcceptParams(
        taskId: String,
        mode: String = "worktree",
        cloudProfileId: String? = nil,
        cwd: String? = nil
    ) -> JSONValue {
        var p: [String: JSONValue] = [
            "taskId": .string(taskId),
            "mode": .string(mode),
        ]
        if let cp = cloudProfileId?.trimmingCharacters(in: .whitespacesAndNewlines), !cp.isEmpty, mode == "cloud" {
            p["cloudProfileId"] = .string(cp)
        }
        if let c = cwd?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty, c.hasPrefix("/") {
            p["cwd"] = .string(c)
        }
        return .object(p)
    }

    static func buildTaskDismissParams(taskId: String, reason: String? = nil) -> JSONValue {
        var p: [String: JSONValue] = ["taskId": .string(taskId)]
        if let r = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            p["reason"] = .string(String(r.prefix(1024)))
        }
        return .object(p)
    }

    /// Builds strictly schema-valid `artifacts.list` params:
    /// - REQUIRES `sessionKey` OR `runId` (returns nil if neither is supplied — `agentId` alone is rejected by server!).
    /// - ONLY includes `limit` (clamped 1...4) and `cursor` when `imagesOnly == true` (`type: "image"`).
    static func buildArtifactsListParams(
        sessionKey: String?,
        runId: String?,
        agentId: String? = nil,
        imagesOnly: Bool = false,
        limit: Int? = nil,
        cursor: String? = nil
    ) -> JSONValue? {
        let sk = sessionKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rid = runId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !sk.isEmpty || !rid.isEmpty else { return nil }
        var p: [String: JSONValue] = [:]
        if !sk.isEmpty { p["sessionKey"] = .string(sk) }
        if !rid.isEmpty { p["runId"] = .string(rid) }
        if let aid = agentId?.trimmingCharacters(in: .whitespacesAndNewlines), !aid.isEmpty {
            p["agentId"] = .string(aid)
        }
        if imagesOnly {
            p["type"] = .string("image")
            if let limit {
                p["limit"] = .number(Double(min(4, max(1, limit))))
            }
            if let cursor = cursor?.trimmingCharacters(in: .whitespacesAndNewlines), !cursor.isEmpty {
                p["cursor"] = .string(cursor)
            }
        }
        return .object(p)
    }

    static func parseArtifact(_ a: JSONValue, fallbackSessionKey: String? = nil, fallbackRunId: String? = nil,
                              fallbackAgentId: String? = nil) -> ArtifactSummaryRow? {
        guard let id = RosterText.trimmed(a["id"]) ?? RosterText.trimmed(a["artifactId"]) else { return nil }
        return ArtifactSummaryRow(
            id: id,
            title: RosterText.trimmed(a["title"]) ?? RosterText.trimmed(a["filename"]) ?? RosterText.trimmed(a["name"]) ?? id,
            type: RosterText.trimmed(a["type"]) ?? "file",
            mimeType: RosterText.trimmed(a["mimeType"]),
            sizeBytes: a["sizeBytes"]?.int,
            sessionKey: RosterText.trimmed(a["sessionKey"]) ?? fallbackSessionKey,
            runId: RosterText.trimmed(a["runId"]) ?? fallbackRunId,
            downloadMode: RosterText.trimmed(a["download"]?["mode"]),
            filename: RosterText.trimmed(a["filename"]),
            agentId: RosterText.trimmed(a["agentId"]) ?? fallbackAgentId
        )
    }
}

// MARK: - Labs Engine (1:1 Port of OpenClaw `ui/src/pages/labs/labs-registry.ts`)

nonisolated enum OpenClawLabsEngine {
    enum ResetScope: Sendable, Equatable {
        case gate
        case parent
        case none
    }

    enum FeatureID: String, CaseIterable, Identifiable, Sendable {
        case decisionAssistance
        case codeMode
        case toolSearch
        case customPluginUi
        case hostDesktop
        case workerDesktop

        var id: String { rawValue }

        var title: String {
            switch self {
            case .decisionAssistance: "Decision Assistance"
            case .codeMode: "Code Mode"
            case .toolSearch: "Tool Search"
            case .customPluginUi: "Custom Plugin UI"
            case .hostDesktop: "Host Desktop Control"
            case .workerDesktop: "Cloud Worker Desktop"
            }
        }

        var description: String {
            switch self {
            case .decisionAssistance:
                "Allow agents to ask structured follow-up questions when requirements are ambiguous."
            case .codeMode:
                "Let capable models execute short local tool-composition scripts instead of serial tool calls."
            case .toolSearch:
                "Load large tool catalogs dynamically on demand instead of injecting every schema into context."
            case .customPluginUi:
                "Enable experimental plugin-provided custom Control UI surfaces and dashboard widgets."
            case .hostDesktop:
                "Allow interactive observation and control of the gateway host desktop session."
            case .workerDesktop:
                "Provision interactive desktop views on managed cloud worker environments."
            }
        }

        var docsURL: String {
            switch self {
            case .decisionAssistance: "https://docs.openclaw.ai/concepts/experimental-features#decision-assistance"
            case .codeMode: "https://docs.openclaw.ai/tools/code-mode"
            case .toolSearch: "https://docs.openclaw.ai/tools/tool-search"
            case .customPluginUi: "https://docs.openclaw.ai/plugins/feature-plugins"
            case .hostDesktop: "https://docs.openclaw.ai/gateway/configuration-reference#desktop"
            case .workerDesktop: "https://docs.openclaw.ai/gateway/cloud-workers#desktop-interactive"
            }
        }

        var configPath: [String] {
            switch self {
            case .decisionAssistance: ["agents", "defaults", "experimental", "decisionAssistance"]
            case .codeMode: ["tools", "codeMode", "enabled"]
            case .toolSearch: ["tools", "toolSearch", "enabled"]
            case .customPluginUi: ["gateway", "controlUi", "experimental", "customPlugins"]
            case .hostDesktop: ["desktop", "host", "enabled"]
            case .workerDesktop: ["cloudWorkers", "desktop"]
            }
        }

        var onValue: JSONValue {
            self == .codeMode ? .string("auto") : .bool(true)
        }

        var offValue: JSONValue { .bool(false) }

        var resetScope: ResetScope {
            switch self {
            case .toolSearch: .parent
            case .hostDesktop: .none
            default: .gate
            }
        }
    }

    struct FeatureState: Equatable, Sendable {
        var enabled: Bool
        var defaultEnabled: Bool
        var overridden: Bool
    }

    private static func valueAtPath(_ root: JSONValue, _ path: [String]) -> JSONValue? {
        var cur: JSONValue = root
        for seg in path {
            guard let dict = cur.object, let next = dict[seg] else { return nil }
            cur = next
        }
        return cur
    }

    private static func readConfiguredFeatureEnabled(_ raw: JSONValue?, activeBools: [Bool], activeStrings: [String]) -> Bool {
        guard let raw else { return false }
        if let b = raw.bool { return activeBools.contains(b) }
        if let s = raw.string { return activeStrings.contains(s) }
        guard let dict = raw.object else { return false }
        if let en = dict["enabled"] {
            if let b = en.bool { return activeBools.contains(b) }
            if let s = en.string { return activeStrings.contains(s) }
        }
        return dict.keys.contains(where: { $0 != "enabled" })
    }

    private static func readEnabledFromParent(_ feature: FeatureID, parent: JSONValue?) -> Bool {
        switch feature {
        case .codeMode:
            // Absence inherits "auto"; `{}` without `enabled: true | "auto"` is FALSE (`labs-registry.ts:83-87`).
            guard let parent else { return true }
            if parent.bool == true || parent.string == "auto" { return true }
            if let dict = parent.object {
                return dict["enabled"]?.bool == true || dict["enabled"]?.string == "auto"
            }
            return false
        case .toolSearch:
            // Unauthored is ON; `{}` empty object is FALSE; object with non-enabled keys is TRUE (`labs-registry.ts:50, 98`).
            guard let parent else { return true }
            return readConfiguredFeatureEnabled(parent, activeBools: [true], activeStrings: [])
        default:
            let key = feature.configPath.last ?? ""
            if key == "enabled", let parent, (parent.bool != nil || parent.string != nil) {
                return parent.bool == true
            }
            guard let dict = parent?.object else { return false }
            return dict[key]?.bool == true
        }
    }

    private static func overridePath(in config: JSONValue, feature: FeatureID) -> [String]? {
        let parentPath = Array(feature.configPath.dropLast())
        guard let key = feature.configPath.last else { return nil }
        let parent = valueAtPath(config, parentPath)
        if feature.resetScope == .parent {
            return parent == nil ? nil : parentPath
        }
        if key == "enabled", let parent, parent.object == nil {
            return parentPath
        }
        if let dict = parent?.object, dict.keys.contains(key) {
            return feature.configPath
        }
        return nil
    }

    static func resolveState(config: JSONValue, feature: FeatureID) -> FeatureState {
        let parentPath = Array(feature.configPath.dropLast())
        let key = feature.configPath.last ?? ""
        let parent = valueAtPath(config, parentPath)
        let ovPath = overridePath(in: config, feature: feature)

        let defaultParent: JSONValue?
        if ovPath?.count == parentPath.count {
            defaultParent = nil
        } else if ovPath != nil, var dict = parent?.object {
            dict.removeValue(forKey: key)
            defaultParent = .object(dict)
        } else {
            defaultParent = parent
        }

        return FeatureState(
            enabled: readEnabledFromParent(feature, parent: parent),
            defaultEnabled: readEnabledFromParent(feature, parent: defaultParent),
            overridden: ovPath != nil
        )
    }

    /// Computes the exact JSON Merge Patch when toggling `feature` to `targetEnabled`:
    /// - If returning to `defaultEnabled` and `resetScope != .none`, sends a `null` reset patch!
    /// - For `toolSearch`, writes `mode: "tools"` ONLY when enabling (NEVER when disabling!).
    static func togglePatch(config: JSONValue, feature: FeatureID, targetEnabled: Bool) -> JSONValue {
        let state = resolveState(config: config, feature: feature)
        if targetEnabled == state.defaultEnabled, feature.resetScope != .none,
           let reset = resetPatch(config: config, feature: feature) {
            return reset
        }
        return mergePatch(feature: feature, enabled: targetEnabled)
    }

    static func mergePatch(feature: FeatureID, enabled: Bool) -> JSONValue {
        let key = feature.configPath.last ?? "enabled"
        var leaf: [String: JSONValue] = [key: enabled ? feature.onValue : feature.offValue]
        if feature == .toolSearch && enabled {
            leaf["mode"] = .string("tools")
        }
        return wrap(path: Array(feature.configPath.dropLast()), leaf: .object(leaf))
    }

    static func resetPatch(config: JSONValue, feature: FeatureID) -> JSONValue? {
        guard feature.resetScope != .none, let path = overridePath(in: config, feature: feature), !path.isEmpty else {
            return nil
        }
        return wrap(path: path, leaf: .null)
    }

    /// Reads `tools.codeMode.executor` ("node" default or "quickjs").
    static func resolveCodeModeExecutor(config: JSONValue) -> String {
        guard let cm = valueAtPath(config, ["tools", "codeMode"]),
              let exec = cm["executor"]?.string else { return "node" }
        return exec == "quickjs" ? "quickjs" : "node"
    }

    /// Builds a merge patch for `tools.codeMode.executor` while PRESERVING any existing `tools.codeMode`
    /// shorthand (`true`, `"auto"`, `false`) or explicit `enabled` field instead of clobbering `enabled: true`!
    /// When `tools.codeMode` is unset (`nil`), explicitly writes `enabled: "auto"` so switching to QuickJS
    /// does not create an object `{ executor: "quickjs" }` without `enabled` (which OpenClaw reads as OFF!).
    static func codeModeExecutorPatch(config: JSONValue, executor: String) -> JSONValue {
        let cm = valueAtPath(config, ["tools", "codeMode"])
        let execVal: JSONValue = (executor == "node") ? .null : .string(executor)
        var obj: [String: JSONValue] = ["executor": execVal]
        if let cm {
            if let b = cm.bool {
                obj["enabled"] = .bool(b)
            } else if let s = cm.string, s == "auto" {
                obj["enabled"] = .string(s)
            }
            // If `cm` is already an object, omit `enabled` so JSON Merge Patch preserves existing `enabled` untouched!
        } else {
            obj["enabled"] = .string("auto")
        }
        return .object(["tools": .object(["codeMode": .object(obj)])])
    }

    private static func wrap(path: [String], leaf: JSONValue) -> JSONValue {
        var out = leaf
        for seg in path.reversed() {
            out = .object([seg: out])
        }
        return out
    }
}

// MARK: - Logbook Support

nonisolated enum OpenClawLogbookSupport {
    enum EmptyDiagnostic: Equatable, Sendable {
        case none
        case pluginDisabled
        case serviceNotRunning
        case noCaptureNode
    }

    struct DayRow: Identifiable, Hashable, Sendable {
        var id: String { day }
        var day: String
        var cards: Int
        var firstMs: Double?
        var lastMs: Double?
    }

    struct TimelineCard: Identifiable, Hashable, Sendable {
        var id: String
        var day: String
        var startMs: Double?
        var endMs: Double?
        var title: String
        var summary: String
        var detail: String
        var category: String
        var appPrimary: String?
        var appSecondary: String?
        var distractions: [String]
        var keyframeId: Int?
    }

    struct TimelineStats: Equatable, Sendable {
        var trackedMs: Double
        var distractionMs: Double
        var categories: [(category: String, ms: Double)]
        var apps: [(domain: String, ms: Double)]

        static func == (lhs: TimelineStats, rhs: TimelineStats) -> Bool {
            lhs.trackedMs == rhs.trackedMs && lhs.distractionMs == rhs.distractionMs &&
            lhs.categories.count == rhs.categories.count && lhs.apps.count == rhs.apps.count
        }
    }

    /// Parses SQLite integer `id` OR string `id` (`dist/extensions/logbook/src/store.worker.js:84, 145`).
    static func parseTimelineCards(_ raw: [JSONValue]) -> [TimelineCard] {
        raw.compactMap { c in
            let id: String? = c["id"]?.int.map(String.init)
                ?? c["id"]?.double.map { String(Int($0)) }
                ?? RosterText.trimmed(c["id"])
            guard let id, !id.isEmpty, let title = RosterText.trimmed(c["title"]) else { return nil }
            let distractions: [String] = (c["distractions"]?.array ?? []).compactMap { d in
                d.string ?? RosterText.trimmed(d["title"]) ?? RosterText.trimmed(d["app"])
            }
            return TimelineCard(
                id: id,
                day: c["day"]?.string ?? "",
                startMs: c["startMs"]?.double,
                endMs: c["endMs"]?.double,
                title: title,
                summary: c["summary"]?.string ?? "",
                detail: c["detail"]?.string ?? "",
                category: c["category"]?.string ?? "",
                appPrimary: RosterText.trimmed(c["appPrimary"]),
                appSecondary: RosterText.trimmed(c["appSecondary"]),
                distractions: distractions,
                keyframeId: c["keyframeId"]?.int
            )
        }
    }

    /// Parses `logbook.days` returning `{ day, cards, firstMs, lastMs }` (`store.worker.js:463-468`).
    static func parseDays(_ raw: [JSONValue]) -> [DayRow] {
        raw.compactMap { row in
            if let s = row.string, !s.isEmpty {
                return DayRow(day: s, cards: 0, firstMs: nil, lastMs: nil)
            }
            guard let day = RosterText.trimmed(row["day"]) else { return nil }
            return DayRow(
                day: day,
                cards: row["cards"]?.int ?? row["cardCount"]?.int ?? 0,
                firstMs: row["firstMs"]?.double,
                lastMs: row["lastMs"]?.double
            )
        }
    }

    static func parseStats(_ raw: JSONValue?) -> TimelineStats? {
        guard let raw, raw.object != nil else { return nil }
        let cats: [(category: String, ms: Double)] = (raw["categories"]?.array ?? []).compactMap { c in
            guard let name = RosterText.trimmed(c["category"]) else { return nil }
            return (category: name, ms: c["ms"]?.double ?? 0)
        }
        let apps: [(domain: String, ms: Double)] = (raw["apps"]?.array ?? []).compactMap { a in
            guard let name = RosterText.trimmed(a["domain"]) ?? RosterText.trimmed(a["app"]) else { return nil }
            return (domain: name, ms: a["ms"]?.double ?? 0)
        }
        return TimelineStats(
            trackedMs: raw["trackedMs"]?.double ?? 0,
            distractionMs: raw["distractionMs"]?.double ?? 0,
            categories: cats,
            apps: apps
        )
    }

    static func classifyEmptyState(
        statusError: Error?,
        captureEnabled: Bool,
        nodeId: String?,
        nodeName: String?,
        cardsCount: Int
    ) -> EmptyDiagnostic {
        if let err = statusError {
            if OpenClawErrors.isUnknownMethod(err) { return .pluginDisabled }
            let lower = OpenClawErrors.message(for: err).lowercased()
            if lower.contains("not running") || lower.contains("service is not running") {
                return .serviceNotRunning
            }
            if lower.contains("disabled") || lower.contains("plugin") {
                return .pluginDisabled
            }
        }
        if cardsCount == 0 && (nodeId?.isEmpty != false) && (nodeName?.isEmpty != false) && !captureEnabled {
            return .noCaptureNode
        }
        return .none
    }
}

// MARK: - Profile & GitHub Support

nonisolated enum OpenClawProfileSupport {
    static let personalFileMaxLength = 4000
    static let avatarMaxBase64Chars = 700_000

    struct PendingGitHubDeviceFlow: Equatable, Sendable {
        var requestId: String
        var userCode: String
        var verificationUri: String
        var pollAfterMs: Int
    }

    struct PersonalGitHubState: Equatable, Sendable {
        var state: String // "connected" | "disconnected" | "unavailable"
        var connected: Bool { state == "connected" }
        var login: String?
        var profileUrl: String?
        var refreshState: String
        var accessExpiresAtMs: Double?
        var pending: PendingGitHubDeviceFlow?
    }

    struct SystemGitHubState: Equatable, Sendable {
        var login: String?
        var source: String
        var credentialKind: String
        var credentialState: String
        var refreshState: String
        var authorName: String?
        var authorEmail: String?
    }

    /// Parses `users.github.status` strictly matching `PersonalGitHubStatusSchema` (`users-COu0fYQz.mjs:469`):
    /// `{ state: "connected"|"disconnected"|"unavailable", generation, account, accessExpiresAtMs, refreshState, pending }`.
    /// NEVER falls back to `system.account.login` AND never uses `users.self.githubIdentity` to decide `connected`!
    static func parseGitHubStatus(_ res: JSONValue, selfProfile: JSONValue?) -> (personal: PersonalGitHubState, system: SystemGitHubState?) {
        let p = res["personal"]
        let state = RosterText.trimmed(p?["state"]) ?? "unavailable"
        let personalLogin = RosterText.trimmed(p?["account"]?["login"])
        var pendingFlow: PendingGitHubDeviceFlow?
        if let pend = p?["pending"], pend.object != nil,
           let reqId = RosterText.trimmed(pend["requestId"]),
           let code = RosterText.trimmed(pend["userCode"]) {
            pendingFlow = PendingGitHubDeviceFlow(
                requestId: reqId,
                userCode: code,
                verificationUri: RosterText.trimmed(pend["verificationUri"]) ?? "https://github.com/login/device",
                pollAfterMs: pend["pollAfterMs"]?.int ?? 5000
            )
        }
        let personal = PersonalGitHubState(
            state: state,
            login: personalLogin,
            profileUrl: RosterText.trimmed(selfProfile?["githubIdentity"]?["profileUrl"]),
            refreshState: p?["refreshState"]?.string ?? "not_applicable",
            accessExpiresAtMs: p?["accessExpiresAtMs"]?.double,
            pending: pendingFlow
        )

        var systemState: SystemGitHubState?
        if let sys = res["system"], sys.object != nil {
            systemState = SystemGitHubState(
                login: RosterText.trimmed(sys["account"]?["login"]),
                source: sys["source"]?.string ?? "system-detected",
                credentialKind: sys["credentialKind"]?.string ?? "native",
                credentialState: sys["credentialState"]?.string ?? "unavailable",
                refreshState: sys["refreshState"]?.string ?? "not_applicable",
                authorName: RosterText.trimmed(sys["gitAuthor"]?["name"]),
                authorEmail: RosterText.trimmed(sys["gitAuthor"]?["email"])
            )
        }
        return (personal, systemState)
    }

    static func isPersonalFileConflict(_ error: Error) -> Bool {
        if OpenClawErrors.detailCode(for: error) == "personal_file_conflict" { return true }
        if OpenClawErrors.code(for: error) == "personal_file_conflict" { return true }
        return OpenClawErrors.isConflict(error)
    }
}
