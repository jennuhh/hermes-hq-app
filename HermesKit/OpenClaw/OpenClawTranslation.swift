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
                               mainKey: String = "main", groupsPayload: JSONValue? = nil,
                               archivedOnly: Bool = false,
                               synthesizedMainAgentIds: [String] = []) -> JSONValue {
        let rows = sessionsPayload["sessions"]?.array ?? []
        let effectiveMainKey = RosterText.trimmed(sessionsPayload["defaults"]?["mainKey"] ?? sessionsPayload["mainKey"]) ?? mainKey
        var recents: [JSONValue] = []
        var cron: [JSONValue] = []
        var messaging: [JSONValue] = []

        // First pass: index keys & parents so running subagents bubble their active state to their nearest non-subagent ancestor.
        var parentByKey: [String: String] = [:]
        var isSubByKey: [String: Bool] = [:]
        for row in rows {
            guard let key = row["key"]?.string ?? row["sessionKey"]?.string, !key.isEmpty else { continue }
            isSubByKey[key] = OpenClawWorkspaceParser.isSubagentKey(key, row: row)
            if let parent = RosterText.trimmed(row["parentSessionKey"] ?? row["spawnedBy"]) {
                parentByKey[key] = parent
            }
        }
        func nearestNonSubagentAncestor(for key: String) -> String? {
            var seen: Set<String> = [key]
            var cursor = parentByKey[key]
            while let parent = cursor, !seen.contains(parent) {
                seen.insert(parent)
                if isSubByKey[parent] != true { return parent }
                cursor = parentByKey[parent]
            }
            return nil
        }
        var helpersWorkingFor: [String: Int] = [:]
        for row in rows {
            guard let key = row["key"]?.string ?? row["sessionKey"]?.string, !key.isEmpty,
                  isSubByKey[key] == true else { continue }
            let running = isRunningRow(row) || (row["subagentsWorking"]?.bool ?? false)
            if running, let ancestor = nearestNonSubagentAncestor(for: key) {
                helpersWorkingFor[ancestor, default: 0] += 1
            }
        }

        var seenMainKeys: Set<String> = []
        var seenMainAgentIds: Set<String> = []
        for row in rows {
            guard let key = row["key"]?.string ?? row["sessionKey"]?.string, !key.isEmpty else { continue }
            let aid = row["agentId"]?.string ?? agentId(fromSessionKey: key, fallback: defaultAgentId)
            let isMain = key == canonicalSessionKey(agentId: aid, mainKey: effectiveMainKey)
                || OpenClawWorkspaceParser.isMainSessionKey(key, mainKey: effectiveMainKey)
                || row["isMain"]?.bool == true
                || row["isPrimary"]?.bool == true
                || row["kind"]?.string?.lowercased() == "main"
            let archived = row["archived"]?.bool ?? row["isArchived"]?.bool
                ?? (row["status"]?.string?.lowercased() == "archived")
            if archivedOnly {
                guard archived && !isMain else { continue }
            }
            if isMain {
                seenMainKeys.insert(key)
                seenMainAgentIds.insert(aid)
            }
            let translated = sidebarRow(
                key: key,
                row: row,
                agentId: aid,
                defaultAgentId: defaultAgentId,
                isBotChat: isMain,
                helpersWorking: helpersWorkingFor[key] ?? 0
            )
            let kind = sessionBucket(key: key, row: row)
            switch kind {
            case .cron: cron.append(translated)
            case .messaging: messaging.append(translated)
            case .recents: recents.append(translated)
            }
        }

        // Guarantee every known agent always has a canonical Main chat row even before its first message.
        if !archivedOnly {
            for aid in synthesizedMainAgentIds where !aid.isEmpty {
                let canonical = canonicalSessionKey(agentId: aid, mainKey: effectiveMainKey)
                guard !seenMainKeys.contains(canonical), !seenMainAgentIds.contains(aid) else { continue }
                seenMainKeys.insert(canonical)
                seenMainAgentIds.insert(aid)
                recents.append(sidebarRow(
                    key: canonical,
                    row: .object([:]),
                    agentId: aid,
                    defaultAgentId: defaultAgentId,
                    isBotChat: true
                ))
            }
        }

        var payload: [String: JSONValue] = [
            "recents": .object(["sessions": .array(recents), "total": .number(Double(recents.count))]),
            "cron": .object(["sessions": .array(cron), "total": .number(Double(cron.count))]),
            "messaging": .object(["sessions": .array(messaging), "total": .number(Double(messaging.count))]),
        ]
        if let groupsPayload {
            payload["openclaw_groups"] = groupsPayload
        }
        return .object(payload)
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
                                   isBotChat: Bool, helpersWorking: Int = 0) -> JSONValue {
        let isSub = !isBotChat && OpenClawWorkspaceParser.isSubagentKey(key, row: row)
        let isPinned = !isBotChat && (row["pinned"]?.bool ?? row["isPinned"]?.bool ?? false)
        let isArchived = !isBotChat && (row["archived"]?.bool ?? row["isArchived"]?.bool
            ?? (row["status"]?.string?.lowercased() == "archived"))
        let zone = OpenClawWorkspaceParser.classifyZone(key: key, row: row)
        var out: [String: JSONValue] = [
            "id": .string(key),
            "profile": .string(agentId),
            "is_default_profile": .bool(agentId == defaultAgentId),
            "source": .string(isSub ? "subagent" : sessionSource(row, key: key)),
            "hidden": .bool(false),
            "pinned": .bool(isPinned),
            "archived": .bool(isArchived),
            "oc_main": .bool(isBotChat),
            "oc_zone": .string(zone.rawValue),
        ]
        if isBotChat {
            out["title"] = .string("Main chat")
        } else if zone == .messages, let person = personName(row) {
            out["title"] = .string(person)
        } else if let title = sessionTitle(row) {
            out["title"] = .string(title)
        } else {
            out["title"] = .string(OpenClawWorkspaceParser.fallbackDisplayName(forKey: key))
        }
        if let preview = sessionPreview(row) { out["preview"] = .string(preview) }
        if let started = unixSeconds(row["createdAt"] ?? row["startedAt"]) {
            out["started_at"] = .number(started)
        }
        if let active = unixSeconds(row["lastInteractionAt"] ?? row["updatedAt"] ?? row["createdAt"]) {
            out["last_active"] = .number(active)
        }
        if let unreadBool = row["unread"]?.bool {
            out["unread"] = .bool(unreadBool)
        } else if let unreadCount = row["unreadCount"]?.int {
            out["unread"] = .bool(unreadCount > 0)
        }
        if let model = RosterText.trimmed(row["model"]) { out["model"] = .string(model) }
        let worktree = row["worktree"]
        let cwd = RosterText.trimmed(row["worktreePath"])
            ?? RosterText.trimmed(worktree?["path"])
            ?? RosterText.trimmed(row["cwd"])
            ?? RosterText.trimmed(row["workspace"])
        if let cwd { out["cwd"] = .string(cwd) }
        if let branch = RosterText.trimmed(row["branch"] ?? worktree?["branch"]) {
            out["git_branch"] = .string(branch)
        }
        if let repo = RosterText.trimmed(row["repoName"] ?? worktree?["repo"])
            ?? (zone == .coding ? cwd.map { URL(fileURLWithPath: $0).lastPathComponent } : nil),
           !repo.isEmpty {
            out["oc_repo"] = .string(repo)
        }
        if let nodeHost = RosterText.trimmed(row["nodeHost"] ?? row["execNode"]) {
            out["oc_node_host"] = .string(nodeHost)
        }
        if let groupId = RosterText.trimmed(row["category"] ?? row["groupId"] ?? row["group"]) {
            out["oc_group_id"] = .string(groupId)
        }
        if let snoozed = unixSeconds(row["snoozedUntil"] ?? row["wakeAt"]) {
            out["oc_snoozed_until"] = .number(snoozed)
        }
        if let count = row["messageCount"]?.int { out["message_count"] = .number(Double(count)) }
        if let inputTokens = row["inputTokens"]?.int { out["input_tokens"] = .number(Double(inputTokens)) }
        if let outputTokens = row["outputTokens"]?.int { out["output_tokens"] = .number(Double(outputTokens)) }
        let running = isRunningRow(row)
        if running { out["is_active"] = .bool(true) }
        if helpersWorking > 0 || row["subagentsWorking"]?.bool == true {
            out["oc_subagents_working"] = .bool(true)
        }
        if helpersWorking > 0 { out["oc_helpers_working"] = .number(Double(helpersWorking)) }
        // [openclaw-from] A spawned side chat's parent, else the chat a fork was made from.
        if let parent = RosterText.trimmed(row["parentSessionKey"] ?? row["spawnedBy"])
            ?? RosterText.trimmed(row["forkedFrom"] ?? row["forkedFromSessionKey"] ?? row["forkOf"]) {
            out["parent_session_id"] = .string(parent)
        }
        return .object(out)
    }

    /// A turn is running: OpenClaw 2026.10+ says `hasActiveRun` (older builds and the stand-in, `isRunning`/`running`).
    static func isRunningRow(_ row: JSONValue) -> Bool {
        row["hasActiveRun"]?.bool ?? row["isRunning"]?.bool ?? row["running"]?.bool ?? false
    }

    /// [openclaw-messages] A channel's display name without its handle and id: "Alex Rivera (@alexr) id:5550100" →
    /// "Alex Rivera"; a name that is nothing but those keeps them.
    static func tidyPersonName(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: #"\s+id:\S+\s*$"#, with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\s*\(@[^)]*\)\s*$"#, with: "", options: .regularExpression)
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? raw : name
    }

    /// [openclaw-messages] Who a direct channel chat is with (Telegram, WhatsApp, iMessage…): the name the channel
    /// gives, never a derived first-message title or a raw peer id.
    private static func personName(_ row: JSONValue?) -> String? {
        guard let row else { return nil }
        let raw = RosterText.trimmed(row["customName"])
            ?? RosterText.trimmed(row["label"])
            ?? RosterText.trimmed(row["displayName"])
            ?? RosterText.trimmed(row["origin"]?["label"])
            ?? RosterText.trimmed(row["origin"]?["name"])
            ?? RosterText.trimmed(row["peerName"])
            ?? RosterText.trimmed(row["senderName"])
        return raw.map(tidyPersonName)
    }

    private static func sessionTitle(_ row: JSONValue?) -> String? {
        guard let row else { return nil }
        return RosterText.trimmed(row["customName"])
            ?? RosterText.trimmed(row["label"])
            ?? RosterText.trimmed(row["derivedTitle"])
            ?? RosterText.trimmed(row["displayName"])
            ?? RosterText.trimmed(row["subject"])
            ?? RosterText.trimmed(row["title"])
    }

    private static func sessionPreview(_ row: JSONValue?) -> String? {
        guard let row else { return nil }
        if let direct = RosterText.trimmed(row["lastMessagePreview"]) ?? RosterText.trimmed(row["preview"]) {
            return direct
        }
        for key in ["lastAssistantMessage", "lastMessage"] {
            guard let val = row[key] else { continue }
            if let text = RosterText.trimmed(val) { return text }
            let extracted = extractText(val["content"] ?? val["text"] ?? val).trimmingCharacters(in: .whitespacesAndNewlines)
            if !extracted.isEmpty { return extracted }
        }
        return nil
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
                            requestedLimit: Int?, requestedOffset: Int,
                            requestedOrder: String = "latest") -> JSONValue {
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
            "order": .string(requestedOrder == "oldest" ? "oldest" : "latest"),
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

    // MARK: Cron Jobs (cron.list / cron.add / cron.update / cron.runs)

    static func isoTimestamp(_ value: JSONValue?) -> String? {
        guard let sec = unixSeconds(value) else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso.string(from: Date(timeIntervalSince1970: sec))
    }

    static func cronJobObject(from j: JSONValue, defaultAgentId: String = "main") -> JSONValue? {
        guard let id = j["id"]?.string ?? j["jobId"]?.string, !id.isEmpty else { return nil }
        let enabled = j["enabled"]?.bool ?? true
        let stateObj = j["state"]?.object
        var out: [String: JSONValue] = [
            "id": .string(id),
            "name": .string(RosterText.trimmed(j["displayName"]) ?? RosterText.trimmed(j["name"]) ?? id),
            "enabled": .bool(enabled),
            "state": .string(enabled ? "active" : "paused"),
        ]

        // Schedule object matching HQ's CronSchedule ({kind, expr, display, minutes, run_at})
        if let sched = j["schedule"]?.object {
            let kind = sched["kind"]?.string ?? "cron"
            var schedOut: [String: JSONValue] = ["kind": .string(kind)]
            var display: String?
            switch kind {
            case "cron":
                if let expr = sched["expr"]?.string {
                    schedOut["expr"] = .string(expr)
                    display = expr
                }
            case "every":
                if let ms = sched["everyMs"]?.double, ms > 0 {
                    let mins = max(1, ms / 60_000.0)
                    schedOut["minutes"] = .number(mins)
                    display = mins >= 60 && mins.truncatingRemainder(dividingBy: 60) == 0
                        ? "Every \(Int(mins / 60))h"
                        : "Every \(Int(mins.rounded()))m"
                }
            case "at":
                if let at = sched["at"]?.string {
                    schedOut["run_at"] = .string(at)
                    display = at
                }
            default:
                if let cmd = sched["command"]?.string { display = cmd }
            }
            if let display {
                schedOut["display"] = .string(display)
                out["schedule_display"] = .string(display)
            }
            out["schedule"] = .object(schedOut)
        } else if let expr = j["schedule"]?.string, !expr.isEmpty {
            out["schedule"] = .object(["kind": .string("cron"), "expr": .string(expr), "display": .string(expr)])
            out["schedule_display"] = .string(expr)
        }

        // Payload (agentTurn / systemEvent / script / command)
        if let payload = j["payload"]?.object {
            let pKind = payload["kind"]?.string ?? "agentTurn"
            if let msg = payload["message"]?.string ?? payload["text"]?.string {
                out["prompt"] = .string(msg)
            } else if let script = payload["script"]?.string {
                out["script"] = .string(script)
                out["no_agent"] = .bool(true)
            } else if let argv = payload["argv"]?.array {
                out["script"] = .string(argv.compactMap(\.string).joined(separator: " "))
                out["no_agent"] = .bool(true)
            }
            if pKind == "command" || pKind == "script" { out["no_agent"] = .bool(true) }
            if let model = RosterText.trimmed(payload["model"]) {
                if let slash = model.firstIndex(of: "/") {
                    out["provider"] = .string(String(model[..<slash]))
                    out["model"] = .string(String(model[model.index(after: slash)...]))
                } else {
                    out["model"] = .string(model)
                }
            }
        } else if let prompt = j["prompt"]?.string {
            out["prompt"] = .string(prompt)
        }

        // Delivery
        if let delivery = j["delivery"]?.object {
            let mode = delivery["mode"]?.string ?? "none"
            if mode == "none" {
                out["deliver"] = .string("local")
            } else if let ch = RosterText.trimmed(delivery["channel"]) {
                out["deliver"] = .string(ch)
            } else if mode == "webhook", let to = RosterText.trimmed(delivery["to"]) {
                out["deliver"] = .string(to)
            } else {
                out["deliver"] = .string(mode)
            }
        } else {
            out["deliver"] = .string("local")
        }

        // Timestamps & execution state
        if let nextIso = isoTimestamp(stateObj?["nextRunAtMs"] ?? j["nextRunAtMs"] ?? j["next_run_at"]) {
            out["next_run_at"] = .string(nextIso)
        }
        if let lastIso = isoTimestamp(stateObj?["lastRunAtMs"] ?? j["lastRunAtMs"] ?? j["last_run_at"]) {
            out["last_run_at"] = .string(lastIso)
        }
        if let status = stateObj?["lastRunStatus"]?.string ?? stateObj?["lastStatus"]?.string ?? j["lastRunStatus"]?.string {
            out["last_status"] = .string(status)
        }
        if let err = stateObj?["lastError"]?.string ?? j["lastRunError"]?.string, !err.isEmpty {
            out["last_error"] = .string(err)
        }
        if let runningMs = stateObj?["runningAtMs"], let runningIso = isoTimestamp(runningMs) {
            out["latest_execution"] = .object([
                "status": .string("running"),
                "claimed_at": .string(runningIso),
            ])
        }

        let aid = RosterText.trimmed(j["effectiveAgentId"])
            ?? RosterText.trimmed(j["agentId"])
            ?? RosterText.trimmed(j["owner"]?["agentId"])
            ?? defaultAgentId
        out["profile"] = .string(aid)
        out["profile_name"] = .string(aid)
        return .object(out)
    }

    static func cronJobsPayload(from cronPayload: JSONValue, profileFilter: String? = nil,
                                defaultAgentId: String = "main") -> JSONValue {
        let jobs = cronPayload["jobs"]?.array ?? cronPayload.array ?? []
        let filter = profileFilter?.trimmingCharacters(in: .whitespacesAndNewlines)
        let mapped: [JSONValue] = jobs.compactMap { j in
            guard let obj = cronJobObject(from: j, defaultAgentId: defaultAgentId) else { return nil }
            if let filter, !filter.isEmpty, filter != "all",
               let owner = obj["profile"]?.string, owner != filter {
                return nil
            }
            return obj
        }
        return .object(["jobs": .array(mapped)])
    }

    /// Parses a HQ schedule string (cron expression, `every 30m` / `every 2h`, or ISO timestamp) into an OpenClaw `CronSchedule`.
    static func openClawCronSchedule(from raw: String) -> JSONValue {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let low = s.lowercased()
        if low.hasPrefix("every ") {
            let rest = low.dropFirst("every ".count).trimmingCharacters(in: .whitespaces)
            let digits = rest.prefix(while: { $0.isNumber || $0 == "." })
            let unit = rest.dropFirst(digits.count).trimmingCharacters(in: .whitespaces)
            if let value = Double(digits), value > 0 {
                let multiplier: Double = if unit.hasPrefix("d") { 86_400_000 }
                    else if unit.hasPrefix("h") { 3_600_000 }
                    else if unit.hasPrefix("s") { 1_000 }
                    else { 60_000 }
                return .object([
                    "kind": .string("every"),
                    "everyMs": .number(max(1000, (value * multiplier).rounded())),
                ])
            }
        }
        // ISO-8601 one-shot timestamp
        if s.contains("T"), s.count >= 16, s.first?.isNumber == true {
            return .object(["kind": .string("at"), "at": .string(s)])
        }
        return .object(["kind": .string("cron"), "expr": .string(s)])
    }

    /// Builds OpenClaw `cron.add` params from HQ's `POST /api/cron/jobs` JSON body.
    static func openClawCronAddParams(from body: JSONValue, profile: String?) -> JSONValue {
        let prompt = RosterText.trimmed(body["prompt"]) ?? ""
        let name = RosterText.trimmed(body["name"]) ?? (prompt.isEmpty ? "Scheduled Job" : String(prompt.prefix(48)))
        let scheduleRaw = RosterText.trimmed(body["schedule"]) ?? "0 9 * * *"
        let schedule = openClawCronSchedule(from: scheduleRaw)

        var payload: [String: JSONValue] = [
            "kind": .string("agentTurn"),
            "message": .string(prompt),
        ]
        if let model = RosterText.trimmed(body["model"]), !model.isEmpty {
            let provider = RosterText.trimmed(body["provider"])
            let ref = (provider != nil && !provider!.isEmpty && provider != "openclaw" && !model.contains("/"))
                ? "\(provider!)/\(model)" : model
            payload["model"] = .string(ref)
        }

        var params: [String: JSONValue] = [
            "name": .string(name),
            "schedule": schedule,
            "sessionTarget": .string("isolated"),
            "wakeMode": .string("now"),
            "payload": .object(payload),
            "enabled": .bool(true),
        ]
        if let profile, !profile.isEmpty, profile != "all" {
            params["agentId"] = .string(profile)
        }
        if let deliver = RosterText.trimmed(body["deliver"]), !deliver.isEmpty {
            let low = deliver.lowercased()
            if low == "local" || low == "none" {
                params["delivery"] = .object(["mode": .string("none")])
            } else if low.hasPrefix("http://") || low.hasPrefix("https://") {
                params["delivery"] = .object(["mode": .string("webhook"), "to": .string(deliver)])
            } else {
                let firstTarget = deliver.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? deliver
                params["delivery"] = .object(["mode": .string("announce"), "channel": .string(firstTarget)])
            }
        }
        return .object(params)
    }

    /// Builds OpenClaw `cron.update` patch from HQ's `PUT /api/cron/jobs/{id}` JSON body (`{updates: {...}}`).
    static func openClawCronUpdatePatch(from body: JSONValue) -> JSONValue {
        let updates = body["updates"] ?? body
        var patch: [String: JSONValue] = [:]
        if let name = RosterText.trimmed(updates["name"]) {
            patch["name"] = .string(name)
        }
        if let scheduleRaw = RosterText.trimmed(updates["schedule"]) {
            patch["schedule"] = openClawCronSchedule(from: scheduleRaw)
        }
        let prompt = RosterText.trimmed(updates["prompt"])
        let model = RosterText.trimmed(updates["model"])
        let provider = RosterText.trimmed(updates["provider"])
        if prompt != nil || model != nil {
            var payload: [String: JSONValue] = ["kind": .string("agentTurn")]
            if let prompt { payload["message"] = .string(prompt) }
            if let model, !model.isEmpty {
                let ref = (provider != nil && !provider!.isEmpty && provider != "openclaw" && !model.contains("/"))
                    ? "\(provider!)/\(model)" : model
                payload["model"] = .string(ref)
            }
            patch["payload"] = .object(payload)
        }
        if let deliver = RosterText.trimmed(updates["deliver"]) {
            let low = deliver.lowercased()
            if low == "local" || low == "none" {
                patch["delivery"] = .object(["mode": .string("none")])
            } else if low.hasPrefix("http://") || low.hasPrefix("https://") {
                patch["delivery"] = .object(["mode": .string("webhook"), "to": .string(deliver)])
            } else {
                let firstTarget = deliver.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? deliver
                patch["delivery"] = .object(["mode": .string("announce"), "channel": .string(firstTarget)])
            }
        }
        if let enabled = updates["enabled"]?.bool {
            patch["enabled"] = .bool(enabled)
        }
        return .object(patch)
    }

    /// Translates OpenClaw `cron.runs` (`{entries: [...]}`) into HQ's `{runs: [...]}`.
    static func cronRunsPayload(from runsPayload: JSONValue, defaultProfile: String? = nil) -> JSONValue {
        let entries = runsPayload["entries"]?.array ?? runsPayload["runs"]?.array ?? []
        let runs: [JSONValue] = entries.compactMap { e in
            let id = e["sessionKey"]?.string ?? e["runId"]?.string ?? e["id"]?.string ?? ""
            guard !id.isEmpty else { return nil }
            let status = e["status"]?.string ?? e["lastRunStatus"]?.string ?? ""
            let summary = RosterText.trimmed(e["summary"]) ?? RosterText.trimmed(e["error"]) ?? status
            var row: [String: JSONValue] = [
                "id": .string(id),
                "source": .string(e["sessionKey"]?.string != nil ? "cron" : "cron_output"),
                "title": .string(RosterText.trimmed(e["jobName"]) ?? "Job Run"),
                "preview": .string(summary),
            ]
            if let started = unixSeconds(e["startedAtMs"] ?? e["runAtMs"] ?? e["ts"]) {
                row["started_at"] = .number(started)
                row["last_active"] = .number(started)
            }
            if let ended = unixSeconds(e["endedAtMs"] ?? e["finishedAtMs"]) {
                row["ended_at"] = .number(ended)
                row["last_active"] = .number(ended)
            }
            if let profile = e["agentId"]?.string ?? defaultProfile {
                row["profile"] = .string(profile)
            }
            return .object(row)
        }
        return .object(["runs": .array(runs)])
    }

    /// Translates OpenClaw `channels.status` into HQ's `GET /api/cron/delivery-targets` payload.
    static func cronDeliveryTargetsPayload(fromChannelsStatus payload: JSONValue?) -> JSONValue {
        var targets: [JSONValue] = [
            .object(["id": .string("local"), "name": .string("Local only"), "home_target_set": .bool(true)]),
            .object(["id": .string("last"), "name": .string("Last active channel"), "home_target_set": .bool(true)]),
        ]
        let order = payload?["channelOrder"]?.array?.compactMap(\.string) ?? []
        let labels = payload?["channelLabels"]?.object ?? [:]
        let channels = payload?["channels"]?.object ?? [:]
        for cid in order {
            let label = labels[cid]?.string ?? cid.capitalized
            let configured = channels[cid]?["configured"]?.bool ?? true
            targets.append(.object([
                "id": .string(cid),
                "name": .string(label),
                "home_target_set": .bool(configured),
            ]))
        }
        return .object(["targets": .array(targets)])
    }

    // MARK: Skills (top-level array for CapabilitiesStore)

    static func skillsPayload(from skillsStatusPayload: JSONValue) -> JSONValue {
        let skills = skillsStatusPayload["skills"]?.array ?? skillsStatusPayload.array ?? []
        let mapped: [JSONValue] = skills.compactMap { s in
            guard let name = s["name"]?.string ?? s["skillKey"]?.string, !name.isEmpty else { return nil }
            var out: [String: JSONValue] = [
                "name": .string(name),
                "description": .string(s["description"]?.string ?? ""),
                "enabled": .bool(!(s["disabled"]?.bool ?? false)),
                "eligible": .bool(s["eligible"]?.bool ?? true),
                "category": .string(s["source"]?.string ?? "openclaw"),
                "provenance": .string(s["source"]?.string ?? "openclaw"),
            ]
            if let key = s["skillKey"]?.string { out["skill_key"] = .string(key) }
            return .object(out)
        }
        return .array(mapped)
    }

    // MARK: Usage Analytics (usage.cost + sessions.usage -> /api/analytics/usage)

    static func usageAnalyticsPayload(costPayload: JSONValue?, sessionsUsagePayload: JSONValue?, days: Int) -> JSONValue {
        let totalsSrc = costPayload?["totals"] ?? sessionsUsagePayload?["totals"]
        let totalInput = totalsSrc?["input"]?.int ?? 0
        let totalOutput = totalsSrc?["output"]?.int ?? 0
        let totalCost = totalsSrc?["totalCost"]?.double ?? 0
        let sessionCount = sessionsUsagePayload?["aggregates"]?["sessionCount"]?.int
            ?? sessionsUsagePayload?["sessions"]?.array?.count
            ?? 0

        // Index per-day session counts from sessions.usage aggregates.daily if present.
        var sessionsByDay: [String: Int] = [:]
        for row in sessionsUsagePayload?["aggregates"]?["daily"]?.array ?? [] {
            if let day = row["date"]?.string {
                sessionsByDay[day] = row["messages"]?.int ?? row["sessions"]?.int ?? 0
            }
        }

        let rawDaily = costPayload?["daily"]?.array
            ?? sessionsUsagePayload?["aggregates"]?["costDaily"]?.array
            ?? []
        let daily: [JSONValue] = rawDaily.compactMap { row in
            guard let day = row["date"]?.string, !day.isEmpty else { return nil }
            let input = row["input"]?.int ?? 0
            let output = row["output"]?.int ?? 0
            let count = sessionsByDay[day] ?? ((input + output) > 0 ? 1 : 0)
            return .object([
                "day": .string(day),
                "input_tokens": .number(Double(input)),
                "output_tokens": .number(Double(output)),
                "sessions": .number(Double(count)),
            ])
        }

        // Group model usage from sessions.usage aggregates.byModel or modelDaily.
        var byModel: [JSONValue] = []
        if let rawModels = sessionsUsagePayload?["aggregates"]?["byModel"]?.array, !rawModels.isEmpty {
            for row in rawModels {
                guard let model = RosterText.trimmed(row["model"]) else { continue }
                let totals = row["totals"] ?? row
                let input = totals["input"]?.int ?? row["inputTokens"]?.int ?? 0
                let output = totals["output"]?.int ?? row["outputTokens"]?.int ?? 0
                let totalTok = totals["totalTokens"]?.int ?? row["tokens"]?.int ?? (input + output)
                let estCost = totals["totalCost"]?.double ?? row["cost"]?.double
                var m: [String: JSONValue] = [
                    "model": .string(model),
                    "input_tokens": .number(Double(input > 0 ? input : totalTok)),
                    "output_tokens": .number(Double(output)),
                ]
                if let count = row["count"]?.int { m["sessions"] = .number(Double(count)) }
                if let estCost { m["estimated_cost"] = .number(estCost) }
                byModel.append(.object(m))
            }
        } else if let modelDaily = sessionsUsagePayload?["aggregates"]?["modelDaily"]?.array, !modelDaily.isEmpty {
            var aggTokens: [String: Int] = [:]
            var aggCost: [String: Double] = [:]
            var aggCount: [String: Int] = [:]
            var order: [String] = []
            for row in modelDaily {
                guard let model = RosterText.trimmed(row["model"]) else { continue }
                if aggTokens[model] == nil { order.append(model) }
                aggTokens[model, default: 0] += row["tokens"]?.int ?? 0
                aggCost[model, default: 0] += row["cost"]?.double ?? 0
                aggCount[model, default: 0] += row["count"]?.int ?? 0
            }
            for model in order {
                byModel.append(.object([
                    "model": .string(model),
                    "input_tokens": .number(Double(aggTokens[model] ?? 0)),
                    "output_tokens": .number(0),
                    "sessions": .number(Double(aggCount[model] ?? 0)),
                    "estimated_cost": .number(aggCost[model] ?? 0),
                ]))
            }
        }

        // Top tools from sessions.usage aggregates.tools.tools (shown in the Usage skills/tools card).
        let topTools: [JSONValue] = (sessionsUsagePayload?["aggregates"]?["tools"]?["tools"]?.array ?? []).prefix(12).compactMap { t in
            guard let name = RosterText.trimmed(t["name"]) else { return nil }
            return .object([
                "skill": .string(name),
                "total_count": .number(Double(t["count"]?.int ?? 0)),
            ])
        }

        return .object([
            "period_days": .number(Double(days)),
            "totals": .object([
                "total_input": .number(Double(totalInput)),
                "total_output": .number(Double(totalOutput)),
                "total_sessions": .number(Double(sessionCount)),
                "total_estimated_cost": .number(totalCost),
            ]),
            "daily": .array(daily),
            "by_model": .array(byModel),
            "skills": .object(["top_skills": .array(topTools)]),
        ])
    }

    // MARK: Logs (logs.tail -> /api/logs)

    static func logsPayload(from tailPayload: JSONValue, levelFilter: String? = nil) -> JSONValue {
        var lines = tailPayload["lines"]?.array?.compactMap(\.string) ?? []
        if let filter = levelFilter?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !filter.isEmpty {
            lines = lines.filter { line in
                let up = line.uppercased()
                if filter == "ERROR" { return up.contains("ERROR") || up.contains("FATAL") || up.contains("ERR ") }
                if filter == "WARNING" || filter == "WARN" { return up.contains("WARN") || up.contains("ERROR") }
                return up.contains(filter)
            }
        }
        return .object([
            "file": .string(tailPayload["file"]?.string ?? "openclaw-gateway.log"),
            "lines": .array(lines.map { .string($0) }),
        ])
    }

    // MARK: Agent Workspace Files (agents.workspace.* -> /api/fs/*)

    static func workspaceListPayload(from payload: JSONValue) -> JSONValue {
        let entries: [JSONValue] = (payload["entries"]?.array ?? []).compactMap { e in
            guard let name = e["name"]?.string, let path = e["path"]?.string else { return nil }
            let isDir = (e["kind"]?.string ?? "").lowercased() == "directory"
            return .object([
                "name": .string(name),
                "path": .string(path),
                "isDirectory": .bool(isDir),
            ])
        }
        return .object(["entries": .array(entries)])
    }

    static func workspaceReadTextPayload(from payload: JSONValue) -> JSONValue {
        let file = payload["file"] ?? payload
        let path = file["path"]?.string ?? ""
        let encoding = (file["encoding"]?.string ?? "utf8").lowercased()
        let content = file["content"]?.string ?? ""
        let isBinary = encoding != "utf8" && encoding != "utf-8"
        var out: [String: JSONValue] = [
            "path": .string(path),
            "text": .string(isBinary ? "" : content),
            "binary": .bool(isBinary),
        ]
        if let size = file["size"]?.int { out["byteSize"] = .number(Double(size)) }
        return .object(out)
    }

    // MARK: Session Catalog Import (sessions.catalog.list -> session.foreign.list)

    static func foreignSessionsListPayload(from catalogPayload: JSONValue) -> JSONValue {
        var sessions: [JSONValue] = []
        var firstHost: String?
        for catalog in catalogPayload["catalogs"]?.array ?? [] {
            let catalogId = catalog["id"]?.string ?? ""
            let catalogLabel = catalog["label"]?.string ?? catalogId
            for host in catalog["hosts"]?.array ?? [] {
                let hostId = host["hostId"]?.string ?? ""
                let hostLabel = host["label"]?.string ?? hostId
                if firstHost == nil, !hostLabel.isEmpty { firstHost = hostLabel }
                for item in host["sessions"]?.array ?? [] {
                    guard let threadId = item["threadId"]?.string, !threadId.isEmpty else { continue }
                    // Opaque handle encoding catalogId|hostId|threadId|sourceHomeId for import round-trip.
                    let sourceHome = item["sourceHomeId"]?.string ?? ""
                    let handle = "\(catalogId)|\(hostId)|\(threadId)|\(sourceHome)"
                    let title = RosterText.trimmed(item["name"]) ?? threadId
                    let source = item["source"]?.string ?? catalogId
                    var row: [String: JSONValue] = [
                        "id": .string(handle),
                        "source": .string(source),
                        "label": .string(catalogLabel),
                        "title": .string(title),
                        "turn_count": .number(0),
                        "excerpt": .string(item["gitBranch"]?.string ?? item["status"]?.string ?? ""),
                    ]
                    if let cwd = RosterText.trimmed(item["cwd"]) { row["cwd"] = .string(cwd) }
                    if let mtime = unixSeconds(item["updatedAt"] ?? item["recencyAt"] ?? item["createdAt"]) {
                        row["mtime"] = .number(mtime)
                    }
                    sessions.append(.object(row))
                }
            }
        }
        var out: [String: JSONValue] = [
            "sessions": .array(sessions),
            "unreadable": .number(0),
        ]
        if let firstHost { out["host"] = .string(firstHost) }
        return .object(out)
    }

    // MARK: Transcript Search (sessions.search -> /api/sessions/search)

    static func sessionSearchPayload(from searchPayload: JSONValue) -> JSONValue {
        let raw = searchPayload["results"]?.array ?? []
        let mapped: [JSONValue] = raw.compactMap { r in
            guard let key = r["sessionKey"]?.string ?? r["sessionId"]?.string, !key.isEmpty else { return nil }
            var row: [String: JSONValue] = [
                "session_id": .string(key),
                "id": .string(key),
                "snippet": .string(r["snippet"]?.string ?? ""),
                "role": .string(r["role"]?.string ?? "assistant"),
            ]
            if let mid = r["messageId"]?.string { row["message_id"] = .string(mid) }
            if let ts = unixSeconds(r["timestamp"]) { row["timestamp"] = .number(ts) }
            if let score = r["score"]?.double { row["score"] = .number(score) }
            return .object(row)
        }
        return .object(["results": .array(mapped)])
    }
}
