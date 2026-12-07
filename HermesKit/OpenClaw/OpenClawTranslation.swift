// Pure translation between OpenClaw Gateway Protocol v4 payloads and Hermes HQ wire shapes
// (profiles.list, /api/profiles/sessions/sidebar, /api/sessions/{id}/messages, chat/agent events, exec approvals).

import Foundation

nonisolated enum OpenClawTranslation {
    // MARK: Timestamp & session key helpers

    /// Converts OpenClaw timestamps (epoch milliseconds, seconds, or ISO-8601 strings) to unix seconds.
    static func unixSeconds(_ value: JSONValue?) -> Double? {
        guard let value else { return nil }
        if let n = value.double, n.isFinite, n > 0 {
            return n > 1e11 ? n / 1000.0 : n
        }
        if let s = value.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = iso.date(from: s) { return d.timeIntervalSince1970 }
            iso.formatOptions = [.withInternetDateTime]
            if let d = iso.date(from: s) { return d.timeIntervalSince1970 }
        }
        return nil
    }

    /// Extracts the OpenClaw agent id from a session row or `agent:<agentId>:...` key.
    static func agentId(fromSessionKey key: String, fallback: String = "main") -> String {
        let parts = key.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count >= 3, parts[0] == "agent", !parts[1].isEmpty {
            return String(parts[1])
        }
        return fallback
    }

    /// Builds an agent's canonical main session key (`agent:<agentId>:<mainKey>`).
    static func canonicalSessionKey(agentId: String, mainKey: String = "main") -> String {
        let trimmedMain = mainKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = trimmedMain.isEmpty ? "main" : trimmedMain
        if suffix.hasPrefix("agent:") { return suffix }
        return "agent:\(agentId):\(suffix)"
    }

    // MARK: agents.list + sessions.list -> profiles.list

    /// Translates OpenClaw's `agents.list` (and optional `sessions.list` summary rows) into HQ's `profiles.list` payload.
    static func profilesList(agentsPayload: JSONValue, sessionsPayload: JSONValue? = nil) -> JSONValue {
        let defaultId = agentsPayload["defaultId"]?.string ?? "main"
        let mainKey = agentsPayload["mainKey"]?.string ?? "main"
        let rawAgents = agentsPayload["agents"]?.array ?? []
        let rawSessions = sessionsPayload?["sessions"]?.array ?? []

        // Index sessions by key and newest per agentId so each bot gets canonical + last session metadata.
        var sessionByKey: [String: JSONValue] = [:]
        var newestByAgent: [String: (ts: Double, row: JSONValue)] = [:]
        for row in rawSessions {
            guard let key = row["key"]?.string ?? row["sessionKey"]?.string, !key.isEmpty else { continue }
            sessionByKey[key] = row
            let aid = row["agentId"]?.string ?? agentId(fromSessionKey: key, fallback: defaultId)
            let ts = unixSeconds(row["lastInteractionAt"] ?? row["updatedAt"] ?? row["createdAt"]) ?? 0
            if newestByAgent[aid] == nil || ts > newestByAgent[aid]!.ts {
                newestByAgent[aid] = (ts, row)
            }
        }

        var profiles: [JSONValue] = []
        for agent in rawAgents {
            guard let id = agent["id"]?.string, !id.isEmpty else { continue }
            // Hide internal system agents unless they are the default.
            if agent["kind"]?.string == "system", id != defaultId { continue }

            let identity = agent["identity"]?.object
            let displayName = RosterText.trimmed(identity?["name"])
                ?? RosterText.trimmed(agent["name"])
                ?? id
            let description = RosterText.trimmed(identity?["theme"])
                ?? RosterText.trimmed(agent["description"])
            let model = RosterText.trimmed(agent["model"]?["primary"])
                ?? RosterText.trimmed(agent["model"])

            let mainSessionKey = canonicalSessionKey(agentId: id, mainKey: mainKey)
            let canonicalRow = sessionByKey[mainSessionKey]
            let canonicalRef = rosterSessionRef(key: mainSessionKey, row: canonicalRow, isBotChat: true)

            var obj: [String: JSONValue] = [
                "name": .string(id),
                "is_default": .bool(id == defaultId),
                "display_name": .string(displayName),
                "canonical_session": canonicalRef,
                "has_avatar": .bool(false),
                "ui_meta": .object([:]),
            ]
            if let description { obj["description"] = .string(description) }
            if let model { obj["model"] = .string(model) }
            if let newest = newestByAgent[id],
               let key = newest.row["key"]?.string ?? newest.row["sessionKey"]?.string {
                obj["last_session"] = rosterSessionRef(key: key, row: newest.row, isBotChat: key == mainSessionKey)
            } else {
                obj["last_session"] = canonicalRef
            }
            profiles.append(.object(obj))
        }

        return .object([
            "profiles": .array(profiles),
            "bot_mode_protocol": .bool(true),
        ])
    }

    private static func rosterSessionRef(key: String, row: JSONValue?, isBotChat: Bool) -> JSONValue {
        var ref: [String: JSONValue] = [
            "id": .string(key),
            "resolved_id": .string(key),
            "title": .string(isBotChat ? RosterRules.botChatTitle : (sessionTitle(row) ?? key)),
            "source": .string(sessionSource(row, key: key)),
        ]
        if isBotChat { ref["root_title"] = .string(RosterRules.botChatTitle) }
        if let preview = sessionPreview(row) { ref["preview"] = .string(preview) }
        if let started = unixSeconds(row?["createdAt"] ?? row?["startedAt"]) {
            ref["started_at"] = .number(started)
        }
        if let active = unixSeconds(row?["lastInteractionAt"] ?? row?["updatedAt"] ?? row?["createdAt"]) {
            ref["last_active"] = .number(active)
        }
        if let count = row?["messageCount"]?.int {
            ref["message_count"] = .number(Double(count))
        }
        return .object(ref)
    }

    // MARK: sessions.list -> /api/profiles/sessions/sidebar & session.list

    /// Translates OpenClaw's `sessions.list` payload into HQ's `/api/profiles/sessions/sidebar` JSON structure.
    static func sidebarPayload(sessionsPayload: JSONValue, defaultAgentId: String = "main",
                               mainKey: String = "main") -> JSONValue {
        let rows = sessionsPayload["sessions"]?.array ?? []
        var recents: [JSONValue] = []
        var cron: [JSONValue] = []
        var messaging: [JSONValue] = []

        for row in rows {
            guard let key = row["key"]?.string ?? row["sessionKey"]?.string, !key.isEmpty else { continue }
            let aid = row["agentId"]?.string ?? agentId(fromSessionKey: key, fallback: defaultAgentId)
            let isMain = key == canonicalSessionKey(agentId: aid, mainKey: mainKey)
            let translated = sidebarRow(key: key, row: row, agentId: aid, defaultAgentId: defaultAgentId, isBotChat: isMain)
            let kind = sessionBucket(key: key, row: row)
            switch kind {
            case .cron: cron.append(translated)
            case .messaging: messaging.append(translated)
            case .recents: recents.append(translated)
            }
        }

        return .object([
            "recents": .object(["sessions": .array(recents), "total": .number(Double(recents.count))]),
            "cron": .object(["sessions": .array(cron), "total": .number(Double(cron.count))]),
            "messaging": .object(["sessions": .array(messaging), "total": .number(Double(messaging.count))]),
        ])
    }

    /// Translates OpenClaw's `sessions.list` payload into HQ's `session.list` RPC response (`{sessions: [...]}`).
    static func sessionListRPC(sessionsPayload: JSONValue, profileFilter: String?, titleFilter: String?,
                               defaultAgentId: String = "main", mainKey: String = "main") -> JSONValue {
        let rows = sessionsPayload["sessions"]?.array ?? []
        var out: [JSONValue] = []
        for row in rows {
            guard let key = row["key"]?.string ?? row["sessionKey"]?.string, !key.isEmpty else { continue }
            let aid = row["agentId"]?.string ?? agentId(fromSessionKey: key, fallback: defaultAgentId)
            if let profileFilter, !profileFilter.isEmpty, aid != profileFilter { continue }
            let isMain = key == canonicalSessionKey(agentId: aid, mainKey: mainKey)
            let title = isMain ? RosterRules.botChatTitle : (sessionTitle(row) ?? key)
            if let titleFilter, !titleFilter.isEmpty, title != titleFilter { continue }
            out.append(rosterSessionRef(key: key, row: row, isBotChat: isMain))
        }
        return .object(["sessions": .array(out)])
    }

    private enum SidebarBucket { case recents, cron, messaging }

    private static func sessionBucket(key: String, row: JSONValue) -> SidebarBucket {
        let kind = row["kind"]?.string?.lowercased() ?? ""
        if kind == "cron" || key.contains(":cron:") { return .cron }
        // On OpenClaw, channel sessions (Telegram, WhatsApp, Discord, Slack, iMessage, etc.) are first-class chats,
        // so surface them directly in `recents` (keeping their platform `source`) rather than hiding them behind
        // Hermes's "Outside Chats" toggle.
        return .recents
    }

    private static func sidebarRow(key: String, row: JSONValue, agentId: String, defaultAgentId: String,
                                   isBotChat: Bool) -> JSONValue {
        var out: [String: JSONValue] = [
            "id": .string(key),
            "profile": .string(agentId),
            "is_default_profile": .bool(agentId == defaultAgentId),
            "source": .string(sessionSource(row, key: key)),
            "hidden": .bool(isBotChat),
        ]
        if isBotChat {
            out["title"] = .string(RosterRules.botChatTitle)
        } else if let title = sessionTitle(row) {
            out["title"] = .string(title)
        }
        if let preview = sessionPreview(row) { out["preview"] = .string(preview) }
        if let started = unixSeconds(row["createdAt"] ?? row["startedAt"]) {
            out["started_at"] = .number(started)
        }
        if let active = unixSeconds(row["lastInteractionAt"] ?? row["updatedAt"] ?? row["createdAt"]) {
            out["last_active"] = .number(active)
        }
        if let model = RosterText.trimmed(row["model"]) { out["model"] = .string(model) }
        if let cwd = RosterText.trimmed(row["cwd"] ?? row["workspace"]) { out["cwd"] = .string(cwd) }
        if let count = row["messageCount"]?.int { out["message_count"] = .number(Double(count)) }
        if let inputTokens = row["inputTokens"]?.int { out["input_tokens"] = .number(Double(inputTokens)) }
        if let outputTokens = row["outputTokens"]?.int { out["output_tokens"] = .number(Double(outputTokens)) }
        if let active = row["isRunning"]?.bool ?? row["running"]?.bool { out["is_active"] = .bool(active) }
        if let parent = RosterText.trimmed(row["spawnedBy"]) { out["parent_session_id"] = .string(parent) }
        return .object(out)
    }

    private static func sessionTitle(_ row: JSONValue?) -> String? {
        guard let row else { return nil }
        return RosterText.trimmed(row["derivedTitle"])
            ?? RosterText.trimmed(row["label"])
            ?? RosterText.trimmed(row["displayName"])
            ?? RosterText.trimmed(row["subject"])
            ?? RosterText.trimmed(row["title"])
    }

    private static func sessionPreview(_ row: JSONValue?) -> String? {
        guard let row else { return nil }
        return RosterText.trimmed(row["lastMessagePreview"])
            ?? RosterText.trimmed(row["preview"])
    }

    private static func sessionSource(_ row: JSONValue?, key: String) -> String {
        if let kind = row?["kind"]?.string?.lowercased(), kind == "cron" || key.contains(":cron:") {
            return "cron"
        }
        if let ch = RosterText.trimmed(row?["channel"] ?? row?["lastChannel"] ?? row?["origin"]?["provider"]) {
            let low = ch.lowercased()
            if low != "webchat" && low != "ui" && low != "gateway" && low != "cli" { return low }
        }
        return "desktop"
    }

    // MARK: chat.history -> /api/sessions/{id}/messages

    /// Translates OpenClaw's `chat.history` result into HQ's `/api/sessions/{id}/messages` page shape.
    static func historyPage(sessionKey: String, profile: String?, payload: JSONValue,
                            requestedLimit: Int?, requestedOffset: Int) -> JSONValue {
        let rawMessages = payload["messages"]?.array ?? []
        var rows: [JSONValue] = []
        var nextRowId = 1

        for raw in rawMessages {
            guard let msg = raw.object else { continue }
            let role = (msg["role"]?.string ?? "assistant").lowercased()
            let ts = unixSeconds(msg["timestamp"] ?? msg["ts"] ?? msg["createdAt"])

            if role == "toolresult" || role == "tool_result" || role == "tool" {
                let text = extractText(msg["content"] ?? msg["text"])
                var row: [String: JSONValue] = [
                    "row_id": .number(Double(nextRowId)),
                    "role": .string("tool"),
                    "content": .string(text),
                ]
                nextRowId += 1
                if let toolId = msg["toolCallId"]?.string ?? msg["tool_call_id"]?.string ?? msg["id"]?.string {
                    row["tool_call_id"] = .string(toolId)
                }
                if let name = msg["toolName"]?.string ?? msg["tool_name"]?.string ?? msg["name"]?.string {
                    row["tool_name"] = .string(name)
                }
                if let ts { row["timestamp"] = .number(ts) }
                rows.append(.object(row))
                continue
            }

            // Content may be plain string OR an array of blocks (text, thinking, toolCall/tool_use, toolResult/tool_result, image).
            var textParts: [String] = []
            var thinkingParts: [String] = []
            var toolCalls: [JSONValue] = []
            var inlineToolResults: [JSONValue] = []

            if let blocks = msg["content"]?.array {
                for block in blocks {
                    guard let b = block.object else {
                        if let s = block.string, !s.isEmpty { textParts.append(s) }
                        continue
                    }
                    let bType = (b["type"]?.string ?? "").lowercased()
                    switch bType {
                    case "text", "output_text", "input_text":
                        if let t = b["text"]?.string, !t.isEmpty { textParts.append(t) }
                    case "thinking", "reasoning":
                        if let t = b["thinking"]?.string ?? b["text"]?.string, !t.isEmpty { thinkingParts.append(t) }
                    case "toolcall", "tool_call", "tool_use":
                        let cid = b["id"]?.string ?? b["toolCallId"]?.string ?? "oc-tool-\(nextRowId)-\(toolCalls.count)"
                        let name = b["name"]?.string ?? "tool"
                        let args = b["arguments"] ?? b["input"] ?? b["args"] ?? .object([:])
                        toolCalls.append(.object([
                            "id": .string(cid),
                            "name": .string(name),
                            "arguments": args,
                        ]))
                    case "toolresult", "tool_result":
                        var tr: [String: JSONValue] = [
                            "role": .string("tool"),
                            "content": .string(extractText(b["content"] ?? b["output"] ?? b["text"])),
                        ]
                        if let cid = b["tool_use_id"]?.string ?? b["toolCallId"]?.string ?? b["id"]?.string {
                            tr["tool_call_id"] = .string(cid)
                        }
                        if let name = b["name"]?.string ?? b["toolName"]?.string {
                            tr["tool_name"] = .string(name)
                        }
                        if let ts { tr["timestamp"] = .number(ts) }
                        inlineToolResults.append(.object(tr))
                    default:
                        if let t = b["text"]?.string, !t.isEmpty { textParts.append(t) }
                    }
                }
            } else {
                let s = extractText(msg["content"] ?? msg["text"])
                if !s.isEmpty { textParts.append(s) }
            }

            // Also pick up OpenAI-style top-level tool_calls if present.
            if let existingCalls = msg["tool_calls"]?.array {
                toolCalls.append(contentsOf: existingCalls)
            }

            let joinedText = textParts.joined(separator: "\n")
            let joinedThinking = thinkingParts.joined(separator: "\n")
            let normalizedRole: String = switch role {
            case "user", "human": "user"
            case "system", "developer": "system"
            default: "assistant"
            }

            if !joinedText.isEmpty || !joinedThinking.isEmpty || !toolCalls.isEmpty {
                var row: [String: JSONValue] = [
                    "row_id": .number(Double(nextRowId)),
                    "role": .string(normalizedRole),
                    "content": .string(joinedText),
                ]
                nextRowId += 1
                if !joinedThinking.isEmpty { row["reasoning"] = .string(joinedThinking) }
                if !toolCalls.isEmpty { row["tool_calls"] = .array(toolCalls) }
                if let ts { row["timestamp"] = .number(ts) }
                rows.append(.object(row))
            }

            for tr in inlineToolResults {
                if var obj = tr.object {
                    obj["row_id"] = .number(Double(nextRowId))
                    nextRowId += 1
                    rows.append(.object(obj))
                }
            }
        }

        let hasMore = payload["hasMore"]?.bool ?? (payload["nextCursor"]?.string?.isEmpty == false)
        var pagination: [String: JSONValue] = [
            "offset": .number(Double(requestedOffset)),
            "order": .string("latest"),
            "returned": .number(Double(rows.count)),
            "has_more": .bool(hasMore),
            "next_offset": .number(Double(requestedOffset + rows.count)),
        ]
        if let requestedLimit { pagination["limit"] = .number(Double(requestedLimit)) }

        var out: [String: JSONValue] = [
            "session_id": .string(sessionKey),
            "messages": .array(rows),
            "pagination": .object(pagination),
        ]
        if let profile { out["profile"] = .string(profile) }
        return .object(out)
    }

    static func extractText(_ value: JSONValue?) -> String {
        guard let value else { return "" }
        if let s = value.string { return s }
        if let arr = value.array {
            return arr.compactMap { item -> String? in
                if let s = item.string { return s }
                if let t = item["text"]?.string { return t }
                return nil
            }.joined(separator: "\n")
        }
        if let obj = value.object, let t = obj["text"]?.string { return t }
        if case .null = value { return "" }
        if let data = try? value.encoded() { return String(decoding: data, as: UTF8.self) }
        return ""
    }

    // MARK: Exec Approvals

    /// Converts an OpenClaw `exec.approval.requested` event payload into HQ's `approval.pending` entry shape.
    static func pendingApprovalRow(from payload: JSONValue) -> (sessionKey: String, requestId: String, row: JSONValue)? {
        let reqObj = payload["request"]?.object ?? payload.object ?? [:]
        guard let id = payload["id"]?.string ?? reqObj["id"]?.string, !id.isEmpty else { return nil }
        let sessionKey = payload["sessionKey"]?.string
            ?? reqObj["sessionKey"]?.string
            ?? ""
        let command = reqObj["command"]?.string ?? payload["command"]?.string ?? ""
        let description = reqObj["description"]?.string
            ?? reqObj["reason"]?.string
            ?? payload["description"]?.string
            ?? (command.isEmpty ? "Approve command execution" : "Run shell command")
        let cwd = reqObj["cwd"]?.string ?? payload["cwd"]?.string
        let host = reqObj["host"]?.string ?? payload["host"]?.string
        let expiresAt = unixSeconds(payload["expiresAtMs"] ?? payload["expiresAt"] ?? reqObj["expiresAtMs"])

        var row: [String: JSONValue] = [
            "request_id": .string(id),
            "session_id": .string(sessionKey),
            "command": .string(command),
            "description": .string(description),
            "kind": .string("command"),
        ]
        if let cwd, !cwd.isEmpty { row["path"] = .string(cwd) }
        if let host, !host.isEmpty { row["host"] = .string(host) }
        if let expiresAt { row["expires_at"] = .number(expiresAt) }
        return (sessionKey, id, .object(row))
    }

    /// Maps HQ's `approval.respond` choice (`once`, `session`, `always`, `deny`) to OpenClaw's `exec.approval.resolve` decision.
    static func openClawApprovalDecision(from choice: String) -> String {
        switch choice.lowercased() {
        case "once", "allow", "allow_once", "allow-once": "allow-once"
        case "session", "always", "allow_always", "allow-always": "allow-always"
        default: "deny"
        }
    }

    // MARK: Tier-2 helpers (models.list, sessions.patch, cron.list, skills.status)

    /// Translates OpenClaw's `models.list` payload into HQ's `ModelOptions` JSON shape (`{ model, provider, providers: [...] }`).
    static func modelOptionsPayload(from modelsPayload: JSONValue, currentModel: String? = nil,
                                    currentProvider: String? = nil) -> JSONValue {
        let models = modelsPayload["models"]?.array ?? modelsPayload.array ?? []
        var order: [String] = []
        var modelsByProvider: [String: [String]] = [:]
        var capsByProvider: [String: [String: JSONValue]] = [:]
        var firstModel = ""
        var firstProvider = ""

        for m in models {
            guard let rawId = RosterText.trimmed(m["id"] ?? m["name"]), !rawId.isEmpty else { continue }
            var provider = RosterText.trimmed(m["provider"]) ?? ""
            var modelId = rawId
            if provider.isEmpty, let slash = rawId.firstIndex(of: "/") {
                provider = String(rawId[..<slash])
                modelId = String(rawId[rawId.index(after: slash)...])
            }
            if provider.isEmpty { provider = "openclaw" }
            if firstModel.isEmpty {
                firstModel = modelId
                firstProvider = provider
            }
            if modelsByProvider[provider] == nil {
                order.append(provider)
                modelsByProvider[provider] = []
                capsByProvider[provider] = [:]
            }
            if !(modelsByProvider[provider]?.contains(modelId) ?? false) {
                modelsByProvider[provider]?.append(modelId)
            }
            let reasoning = m["reasoning"]?.bool ?? m["supportsThinking"]?.bool ?? true
            capsByProvider[provider]?[modelId] = .object([
                "fast": .bool(false),
                "reasoning": .bool(reasoning),
                "can_disable_reasoning": .bool(true),
            ])
        }

        let providers: [JSONValue] = order.map { slug in
            .object([
                "slug": .string(slug),
                "name": .string(ModelNames.readableProviderName(slug: slug, catalogName: nil)),
                "models": .array((modelsByProvider[slug] ?? []).map { .string($0) }),
                "aliases": .array([]),
                "authenticated": .bool(true),
                "capabilities": .object(capsByProvider[slug] ?? [:]),
            ])
        }
        return .object([
            "model": .string(currentModel?.isEmpty == false ? currentModel! : firstModel),
            "provider": .string(currentProvider?.isEmpty == false ? currentProvider! : firstProvider),
            "providers": .array(providers),
        ])
    }

    /// Parses HQ's `config.set` model string (`"<model> --provider <provider>"`) into OpenClaw's `"provider/model"` ref.
    static func openClawModelRef(fromConfigValue value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = parts.first, !first.isEmpty else { return trimmed }
        var provider: String?
        if let idx = parts.firstIndex(of: "--provider"), idx + 1 < parts.count {
            let p = parts[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty, p != "openclaw" { provider = p }
        }
        if let provider, !first.hasPrefix(provider + "/") {
            return "\(provider)/\(first)"
        }
        return first
    }

    /// Maps HQ's reasoning effort strings (`none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`) to OpenClaw `thinkingLevel`.
    static func openClawThinkingLevel(from effort: String) -> String {
        switch effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "none", "off", "disabled": "off"
        case "minimal": "minimal"
        case "low": "low"
        case "medium": "medium"
        case "high": "high"
        case "xhigh", "max", "ultra": "xhigh"
        default: effort.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    static func cronJobsPayload(from cronPayload: JSONValue) -> JSONValue {
        let jobs = cronPayload["jobs"]?.array ?? cronPayload.array ?? []
        let mapped: [JSONValue] = jobs.compactMap { j in
            guard let id = j["id"]?.string ?? j["jobId"]?.string, !id.isEmpty else { return nil }
            var out: [String: JSONValue] = [
                "id": .string(id),
                "name": .string(j["name"]?.string ?? id),
                "enabled": .bool(j["enabled"]?.bool ?? true),
            ]
            if let schedule = j["schedule"]?["expr"]?.string ?? j["schedule"]?.string {
                out["schedule"] = .string(schedule)
            }
            if let prompt = j["payload"]?["message"]?.string ?? j["prompt"]?.string {
                out["prompt"] = .string(prompt)
            }
            if let aid = j["agentId"]?.string { out["profile"] = .string(aid) }
            return .object(out)
        }
        return .object(["jobs": .array(mapped)])
    }

    static func skillsPayload(from skillsStatusPayload: JSONValue) -> JSONValue {
        let skills = skillsStatusPayload["skills"]?.array ?? skillsStatusPayload.array ?? []
        let mapped: [JSONValue] = skills.compactMap { s in
            guard let name = s["name"]?.string ?? s["skillKey"]?.string, !name.isEmpty else { return nil }
            return .object([
                "name": .string(name),
                "description": .string(s["description"]?.string ?? ""),
                "enabled": .bool(!(s["disabled"]?.bool ?? false)),
                "eligible": .bool(s["eligible"]?.bool ?? true),
                "source": .string(s["source"]?.string ?? "openclaw"),
            ])
        }
        return .object(["skills": .array(mapped)])
    }
}
