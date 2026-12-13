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
            let rawModel = RosterText.trimmed(agent["model"]?["primary"])
                ?? RosterText.trimmed(agent["model"])
            let (provider, model): (String?, String?) = {
                guard let rawModel, !rawModel.isEmpty else { return (nil, nil) }
                if let slash = rawModel.firstIndex(of: "/") {
                    let p = String(rawModel[..<slash])
                    let m = String(rawModel[rawModel.index(after: slash)...])
                    return (p.isEmpty ? nil : p, m.isEmpty ? rawModel : m)
                }
                return (nil, rawModel)
            }()
            let workspace = RosterText.trimmed(agent["workspace"])
            let emoji = RosterText.trimmed(identity?["emoji"])
            let avatarUrl = RosterText.nonBlank(identity?["avatarUrl"]?.string)
            let avatar = RosterText.nonBlank(identity?["avatar"]?.string)
            // An OpenClaw avatar can also be just an initial or emoji.
            let hasAvatar = avatarUrl != nil || (avatar?.prefix(2).count ?? 0) > 1

            let mainSessionKey = canonicalSessionKey(agentId: id, mainKey: mainKey)
            let canonicalRow = sessionByKey[mainSessionKey]
            let canonicalRef = rosterSessionRef(key: mainSessionKey, row: canonicalRow, isBotChat: true)

            var obj: [String: JSONValue] = [
                "name": .string(id),
                "is_default": .bool(id == defaultId),
                "display_name": .string(displayName),
                "canonical_session": canonicalRef,
                "has_avatar": .bool(hasAvatar),
                "ui_meta": .object([:]),
            ]
            if let workspace { obj["path"] = .string(workspace) }
            if let description { obj["description"] = .string(description) }
            if let rawModel { obj["model"] = .string(rawModel) }
            if let provider { obj["provider"] = .string(provider) }
            if let emoji { obj["emoji"] = .string(emoji) }
            // Keep inline images out of the disk roster. OpenClaw has no ui_meta revisions, so compare the
            // image's fingerprint with the photo store's copy to notice replacements from other devices.
            if let dataURL = OpenClawBotPicture.imageDataURL(agent["identity"]) {
                if let bytes = BotPicture.bytes(of: dataURL) {
                    obj["avatar_fingerprint"] = .string(BotPicture.fingerprint(bytes))
                }
            } else if let avatarUrl {
                obj["avatar_url"] = .string(avatarUrl)
            }
            if let fallbacks = agent["model"]?["fallbacks"]?.array, !fallbacks.isEmpty {
                obj["fallbacks"] = .array(fallbacks)
            }
            if let thinking = RosterText.trimmed(agent["thinkingDefault"]) {
                obj["thinking_default"] = .string(thinking)
            }
            if let utility = RosterText.trimmed(agent["utilityModel"]) {
                obj["utility_model"] = .string(utility)
            }
            if let status = RosterText.trimmed(agent["status"]) {
                obj["status"] = .string(status)
            }
            if let model, obj["model"] == nil { obj["model"] = .string(model) }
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
        if let preview = sessionPreview(row) {
            out["preview"] = .string(preview)
            // Only a structured, eligible last message establishes both authorship and text.
            if let last = row["lastMessage"], let latest = SessionLatestRules.latestMessage([last]),
               latest.text == preview { out["oc_preview_role"] = .string(latest.role) }
        }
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
        // A v4 history offset counts physical transcript records. One record can project
        // multiple messages, include inline tool results, or be hidden entirely. Give each
        // visible row a stable identity across the 1-, 24- and 120-row reads and their joins.
        let total = payload["totalMessages"]?.positiveInt
        let offset = min(max(0, requestedOffset), Int.max - rawMessages.count)
        // Older gateways without a sequence or total can still supply stable millisecond
        // timestamps. As a last resort count backwards from the tail across offset reads.
        let fallbackEnd = max(rawMessages.count, (total ?? 2_000_000_000_000) - offset)
        let legacy = total == nil && !rawMessages.contains { $0["__openclaw"]?["seq"]?.positiveInt != nil }
        var nextBySequence: [Int: Int] = [:]
        var used: Set<Int> = []

        for (index, raw) in rawMessages.enumerated() {
            guard let msg = raw.object else { continue }
            let ts = unixSeconds(msg["timestamp"] ?? msg["ts"] ?? msg["createdAt"])
            let timestampID = legacy ? ts.flatMap { Int(exactly: ($0 * 1000).rounded()) } : nil
            let fallback = fallbackEnd - rawMessages.count + index + 1
            let sequence = msg["__openclaw"]?["seq"]?.positiveInt ?? timestampID.flatMap { $0 > 0 ? $0 : nil } ?? fallback
            // Keep projected ids within JSON's exact integer range.
            let base = sequence < 2_190_000_000_000 ? sequence * 4096 : index + 1
            var nextRowId = nextBySequence[sequence] ?? base
            func allocateRowId() -> JSONValue {
                while !used.insert(nextRowId).inserted { nextRowId += 1 }
                defer { nextRowId += 1 }
                return .number(Double(nextRowId))
            }
            defer { nextBySequence[sequence] = nextRowId }
            let role = (msg["role"]?.string ?? "assistant").lowercased()

            if role == "toolresult" || role == "tool_result" || role == "tool" {
                var row: [String: JSONValue] = [
                    "row_id": allocateRowId(),
                    "role": .string("tool"),
                    "content": toolResult(raw) ?? "",
                ]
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
            var images: [JSONValue] = []

            let display = role == "assistant" ? msg["openclawDisplayContent"] : nil
            if let shown = display?.string {
                textParts.append(shown)
            } else if let blocks = display?.array ?? msg["content"]?.array {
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
                    case "image", "input_image", "image_url":
                        if let url = imageURL(block) {
                            if role == "user" || role == "human" {
                                images.append(["type": "image_url", "image_url": ["url": .string(url)]])
                            } else if !url.contains(")"), !url.contains("\n") {
                                textParts.append("![Photo](\(url))")
                            }
                        } else {
                            textParts.append(b["fileName"]?.nonEmptyString ?? "Photo")
                        }
                    case "attachment", "audio", "video":
                        let file = b["attachment"] ?? block
                        textParts.append(file["fileName"]?.nonEmptyString ?? file["name"]?.nonEmptyString ?? bType.capitalized)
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
                            "content": toolResult(block) ?? "",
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

            var joinedText = textParts.joined(separator: "\n")
            let joinedThinking = thinkingParts.joined(separator: "\n")
            let normalizedRole: String = switch role {
            case "user", "human": "user"
            case "system", "developer": "system"
            default: "assistant"
            }
            // [openclaw-chat] Which message a reply answers (its text's reply tags, which never show, or the gateway's
            // own field) and the channel a message came in on: `MessageThreading` reads them from the row.
            var replyRef: MessageReplyRef?
            if normalizedRole == "assistant" {
                let tagged = MessageThreading.strippingReplyTags(joinedText)
                joinedText = tagged.text
                replyRef = tagged.reply ?? MessageThreading.reply(ofOpenClaw: msg)
            }
            let source = normalizedRole == "user" ? MessageThreading.source(ofOpenClaw: msg) : nil
            let externalIds = normalizedRole == "system" ? [] : MessageThreading.ids(ofOpenClaw: msg)

            if !joinedText.isEmpty || !joinedThinking.isEmpty || !toolCalls.isEmpty || !images.isEmpty {
                var row: [String: JSONValue] = [
                    "row_id": allocateRowId(),
                    "role": .string(normalizedRole),
                    "content": .string(joinedText),
                ]
                if !images.isEmpty {
                    let words: [JSONValue] = joinedText.isEmpty ? [] : [["type": "text", "text": .string(joinedText)]]
                    row["content"] = .array(words + images)
                }
                if !joinedThinking.isEmpty { row["reasoning"] = .string(joinedThinking) }
                if !toolCalls.isEmpty { row["tool_calls"] = .array(toolCalls) }
                if let ts { row["timestamp"] = .number(ts) }
                if let source {
                    var record: [String: JSONValue] = ["channel": .string(source.channel)]
                    if let name = source.name { record["name"] = .string(name) }
                    row[Hydration.sourceKey] = .object(record)
                }
                switch replyRef {
                case .current?: row[Hydration.replyKey] = .string("current")
                case .id(let id)?: row[Hydration.replyKey] = .string("id:" + id)
                case nil: break
                }
                if !externalIds.isEmpty { row[Hydration.idsKey] = .array(externalIds.map(JSONValue.string)) }
                rows.append(.object(row))
            }

            for tr in inlineToolResults {
                if var obj = tr.object {
                    obj["row_id"] = allocateRowId()
                    rows.append(.object(obj))
                }
            }
        }

        let next = payload["nextOffset"]?.positiveInt.flatMap { $0 > offset ? $0 : nil }
        let covered = next ?? (payload["hasMore"]?.bool == false ? total : nil) ?? (offset + rawMessages.count)
        let hasMore = payload["hasMore"]?.bool ?? (next != nil || (total ?? 0) > covered)
        var pagination: [String: JSONValue] = [
            "offset": .number(Double(offset)),
            "order": .string(requestedOrder == "oldest" ? "oldest" : "latest"),
            "returned": .number(Double(rows.count)),
            "has_more": .bool(hasMore),
            "next_offset": .number(Double(covered)),
        ]
        if let total { pagination["total"] = .number(Double(total)) }
        if let requestedLimit { pagination["limit"] = .number(Double(requestedLimit)) }

        var out: [String: JSONValue] = [
            "session_id": .string(sessionKey),
            "messages": .array(rows),
            "pagination": .object(pagination),
        ]
        if let profile { out["profile"] = .string(profile) }
        if offset == 0 { out["openclaw_run"] = activeRun(payload) }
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

    // MARK: Unified Approvals & Questions

    /// Converts an OpenClaw approval payload (`exec`, `plugin`, or `system-agent`) into HQ's `approval.pending` entry shape.
    /// - Never offers `"session"` (`allow_session: false`) on OpenClaw (OpenClaw has no session-only grant; mapping `"session"`
    ///   to `"allow-always"` would silently create a persistent allow rule!).
    /// - Filters `"always"` strictly by the approval's `allowedDecisions` and hides it on `system-agent` approvals.
    static func pendingApprovalRow(from payload: JSONValue, defaultKind: String = "exec") -> (sessionKey: String, requestId: String, kind: String, row: JSONValue)? {
        let reqObj = payload["request"]?.object ?? payload.object ?? [:]
        guard let id = payload["id"]?.string ?? reqObj["id"]?.string ?? payload["requestId"]?.string, !id.isEmpty else { return nil }
        let kind = RosterText.trimmed(payload["kind"] ?? reqObj["kind"]) ?? defaultKind
        let sessionKey = payload["sessionKey"]?.string
            ?? reqObj["sessionKey"]?.string
            ?? payload["session"]?["key"]?.string
            ?? ""
        let presentation = payload["presentation"]?.object ?? reqObj["presentation"]?.object
        let command = reqObj["commandText"]?.string
            ?? reqObj["commandPreview"]?.string
            ?? reqObj["command"]?.string
            ?? presentation?["commandText"]?.string
            ?? payload["commandText"]?.string
            ?? payload["command"]?.string
            ?? ""
        let title = presentation?["title"]?.string
            ?? reqObj["title"]?.string
            ?? payload["title"]?.string
        let descBase = presentation?["description"]?.string
            ?? reqObj["description"]?.string
            ?? reqObj["reason"]?.string
            ?? payload["description"]?.string
            ?? payload["reason"]?.string
        let description: String = {
            if let title, !title.isEmpty, let descBase, !descBase.isEmpty, title != descBase {
                return "\(title): \(descBase)"
            }
            if let descBase, !descBase.isEmpty { return descBase }
            if let title, !title.isEmpty { return title }
            if kind == "system-agent" { return "Approve OpenClaw system change" }
            if kind == "plugin" { return "Approve plugin action" }
            return command.isEmpty ? "Approve command execution" : "Run shell command"
        }()
        let cwd = reqObj["cwd"]?.string ?? payload["cwd"]?.string
        let host = reqObj["host"]?.string ?? reqObj["nodeId"]?.string ?? payload["host"]?.string
        let expiresAt = unixSeconds(payload["expiresAtMs"] ?? payload["expiresAt"] ?? reqObj["expiresAtMs"])
        let warningLines = (reqObj["commandAnalysis"]?["warningLines"]?.array
            ?? payload["commandAnalysis"]?["warningLines"]?.array
            ?? []).compactMap(\.string).filter { !$0.isEmpty }
        let allowed = (payload["allowedDecisions"]?.array ?? reqObj["allowedDecisions"]?.array)?.compactMap(\.string)

        let allowAlways: Bool = {
            if kind == "system-agent" { return false }
            if let allowed, !allowed.isEmpty {
                return allowed.contains("allow-always")
            }
            return true
        }()
        let choices: [JSONValue] = allowAlways
            ? [.string("once"), .string("always"), .string("deny")]
            : [.string("once"), .string("deny")]

        var row: [String: JSONValue] = [
            "request_id": .string(id),
            "session_id": .string(sessionKey),
            "command": .string(command),
            "description": .string(description),
            "kind": .string("command"),
            "oc_kind": .string(kind),
            "allow_session": .bool(false),
            "allow_permanent": .bool(allowAlways),
            "choices": .array(choices),
        ]
        if let cwd, !cwd.isEmpty { row["path"] = .string(cwd) }
        if let host, !host.isEmpty { row["host"] = .string(host) }
        if let expiresAt { row["expires_at"] = .number(expiresAt) }
        if !warningLines.isEmpty { row["risk"] = .string(warningLines.joined(separator: "\n")) }
        return (sessionKey, id, kind, .object(row))
    }

    /// Maps HQ's `approval.respond` choice (`once`, `always`, `deny`) to OpenClaw's `approval.resolve` decision.
    /// Never upgrades `"session"` to persistent `"allow-always"`.
    static func openClawApprovalDecision(from choice: String) -> String {
        switch choice.lowercased() {
        case "once", "allow", "allow_once", "allow-once", "session": "allow-once"
        case "always", "allow_always", "allow-always": "allow-always"
        default: "deny"
        }
    }

    /// Translates an OpenClaw `QuestionRecord` into a `clarify` server-request params object when it can be
    /// answered in HQ's native QuestionDockView (non-secret-store questions with a `sessionKey`).
    static func clarifyParams(fromQuestionRecord record: JSONValue) -> (id: String, sessionKey: String, questionIds: [String], multiSelectIds: Set<String>, optionValueByLabel: [String: [String: String]], params: JSONValue)? {
        guard let id = record["id"]?.string, !id.isEmpty else { return nil }
        let status = record["status"]?.string?.lowercased() ?? "pending"
        guard status == "pending" else { return nil }
        let sessionKey = record["sessionKey"]?.string ?? ""
        guard !sessionKey.isEmpty else { return nil }
        let rawQuestions = record["questions"]?.array ?? []
        guard !rawQuestions.isEmpty else { return nil }
        // Secret-store, secret-flagged, form, resource-picker, or strict closed-option questions must be answered
        // in the full native OpenClaw Questions screen (HQ's plain Clarify dock allows arbitrary free text).
        let recordPresentation = record["presentation"]?.string?.lowercased()
        if recordPresentation == "form" { return nil }
        if rawQuestions.contains(where: { q in
            if q["isSecret"]?.bool == true || q["secretStore"]?.object != nil { return true }
            if q["presentation"]?.string?.lowercased() == "form" { return true }
            if q["resource"]?.object != nil { return true }
            let opts = q["options"]?.array ?? []
            if !opts.isEmpty && q["isOther"]?.bool != true { return true }
            return false
        }) {
            return nil
        }

        var questionIds: [String] = []
        var multiSelectIds: Set<String> = []
        var optionValueByLabel: [String: [String: String]] = [:]
        var outQuestions: [JSONValue] = []

        for q in rawQuestions {
            guard let qid = q["questionId"]?.string, !qid.isEmpty,
                  let text = q["question"]?.string, !text.isEmpty else { continue }
            questionIds.append(qid)
            let multi = q["multiSelect"]?.bool == true
            if multi { multiSelectIds.insert(qid) }
            var labelMap: [String: String] = [:]
            let choices: [JSONValue] = (q["options"]?.array ?? []).compactMap { opt in
                guard let label = opt["label"]?.string, !label.isEmpty else { return nil }
                if let val = opt["value"]?.string, !val.isEmpty {
                    labelMap[label] = val
                }
                return .string(label)
            }
            if !labelMap.isEmpty { optionValueByLabel[qid] = labelMap }
            let header = RosterText.trimmed(q["header"])
            let promptText = (header != nil && !text.hasPrefix(header!)) ? "\(header!): \(text)" : text
            outQuestions.append(.object([
                "qid": .string(qid),
                "question": .string(promptText),
                "choices": .array(choices),
                "multi_select": .bool(multi && !choices.isEmpty),
            ]))
        }
        guard !outQuestions.isEmpty else { return nil }
        let params: JSONValue = .object([
            "session_id": .string(sessionKey),
            "questions": .array(outQuestions),
        ])
        return (id, sessionKey, questionIds, multiSelectIds, optionValueByLabel, params)
    }

    /// Converts a single HQ `clarify.lock` answer string (which encodes multi-select as a JSON string array)
    /// into OpenClaw `question.resolve` `answers.answers[qid]: [String]`.
    static func openClawQuestionAnswerArray(
        rawAnswer: String?,
        isMultiSelect: Bool,
        valueByLabel: [String: String]
    ) -> [String] {
        guard let rawAnswer else { return [] }
        let trimmed = rawAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if isMultiSelect, let data = trimmed.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
            return arr.map { valueByLabel[$0] ?? $0 }
        }
        return [valueByLabel[trimmed] ?? trimmed]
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

        // Schedule object matching HQ's CronSchedule ({kind, expr, display, minutes, run_at}) plus OpenClaw metadata
        if let sched = j["schedule"]?.object {
            let kind = sched["kind"]?.string ?? "cron"
            out["oc_schedule_kind"] = .string(kind)
            var schedOut: [String: JSONValue] = ["kind": .string(kind)]
            var display: String?
            switch kind {
            case "cron":
                if let expr = sched["expr"]?.string {
                    schedOut["expr"] = .string(expr)
                    display = expr
                }
                if let tz = RosterText.trimmed(sched["tz"]) {
                    out["oc_schedule_tz"] = .string(tz)
                    if let d = display { display = "\(d) (\(tz))" }
                }
                if let stagger = sched["staggerMs"]?.int { out["oc_schedule_stagger_ms"] = .number(Double(stagger)) }
            case "every":
                if let ms = sched["everyMs"]?.double, ms > 0 {
                    out["oc_schedule_every_ms"] = .number(ms.rounded())
                    let mins = max(1, ms / 60_000.0)
                    schedOut["minutes"] = .number(mins)
                    if ms < 60_000 {
                        display = "Every \(max(1, Int((ms / 1000.0).rounded())))s"
                    } else {
                        display = mins >= 60 && mins.truncatingRemainder(dividingBy: 60) == 0
                            ? "Every \(Int(mins / 60))h"
                            : "Every \(Int(mins.rounded()))m"
                    }
                }
                if let anchor = sched["anchorMs"]?.int { out["oc_schedule_anchor_ms"] = .number(Double(anchor)) }
            case "at":
                if let at = sched["at"]?.string {
                    schedOut["run_at"] = .string(at)
                    display = at
                } else if let atIso = isoTimestamp(sched["at"]) {
                    schedOut["run_at"] = .string(atIso)
                    display = atIso
                }
            case "on-exit":
                if let cmd = sched["command"]?.string, !cmd.isEmpty {
                    display = "On exit: \(cmd)"
                } else {
                    display = "On process exit"
                }
            case "stream":
                if let arr = sched["command"]?.array {
                    let joined = arr.compactMap(\.string).joined(separator: " ")
                    display = joined.isEmpty ? "Stream trigger" : "Stream: \(joined)"
                } else if let cmd = sched["command"]?.string, !cmd.isEmpty {
                    display = "Stream: \(cmd)"
                } else {
                    display = "Stream trigger"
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
            out["oc_schedule_kind"] = .string("cron")
            out["schedule"] = .object(["kind": .string("cron"), "expr": .string(expr), "display": .string(expr)])
            out["schedule_display"] = .string(expr)
        }

        if let st = RosterText.trimmed(j["sessionTarget"]) { out["oc_session_target"] = .string(st) }
        if let wm = RosterText.trimmed(j["wakeMode"]) { out["oc_wake_mode"] = .string(wm) }
        if let desc = RosterText.trimmed(j["description"]) { out["oc_description"] = .string(desc) }
        if let delAfter = j["deleteAfterRun"]?.bool { out["oc_delete_after_run"] = .bool(delAfter) }
        if let rev = RosterText.trimmed(j["configRevision"]) ?? j["configRevision"]?.int.map(String.init) {
            out["oc_config_revision"] = .string(rev)
        }

        // Payload (agentTurn / systemEvent / script / command)
        if let payload = j["payload"]?.object {
            let pKind = payload["kind"]?.string ?? "agentTurn"
            out["oc_payload_kind"] = .string(pKind)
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
            if let thinking = RosterText.trimmed(payload["thinking"]) { out["oc_thinking"] = .string(thinking) }
            if let timeoutSec = payload["timeoutSeconds"]?.int { out["oc_timeout_seconds"] = .number(Double(timeoutSec)) }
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
            out["oc_delivery_mode"] = .string(mode)
            if let to = RosterText.trimmed(delivery["to"]) { out["oc_delivery_to"] = .string(to) }
            if let accountId = RosterText.trimmed(delivery["accountId"]) { out["oc_delivery_account_id"] = .string(accountId) }
            if let threadId = RosterText.trimmed(delivery["threadId"]) { out["oc_delivery_thread_id"] = .string(threadId) }
            if let bestEffort = delivery["bestEffort"]?.bool { out["oc_delivery_best_effort"] = .bool(bestEffort) }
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
        if let errs = stateObj?["consecutiveErrors"]?.int { out["oc_consecutive_errors"] = .number(Double(errs)) }
        if let autoDisabled = RosterText.trimmed(stateObj?["autoDisabledReason"]) { out["oc_auto_disabled_reason"] = .string(autoDisabled) }
        if let runningMs = stateObj?["runningAtMs"], let runningIso = isoTimestamp(runningMs) {
            out["latest_execution"] = .object([
                "status": .string("running"),
                "claimed_at": .string(runningIso),
            ])
        }

        let aid = cronAgentID(for: j, defaultAgentId: defaultAgentId)
        out["profile"] = .string(aid)
        out["profile_name"] = .string(aid)
        return .object(out)
    }

    static func cronAgentID(for job: JSONValue, defaultAgentId: String) -> String {
        RosterText.trimmed(job["effectiveAgentId"]) ?? RosterText.trimmed(job["agentId"])
            ?? RosterText.trimmed(job["owner"]?["agentId"]) ?? defaultAgentId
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

    /// Parses a HQ schedule string (cron expression, `every 30m` / `every 2h`, or ISO timestamp) into an OpenClaw `CronSchedule`,
    /// preserving optional `tz`, `staggerMs`, and `anchorMs`.
    static func openClawCronSchedule(from raw: String, tz: String? = nil, staggerMs: Int? = nil, anchorMs: Int? = nil) -> JSONValue {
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
                var obj: [String: JSONValue] = [
                    "kind": .string("every"),
                    "everyMs": .number(max(1000, (value * multiplier).rounded())),
                ]
                if let anchorMs, anchorMs >= 0 { obj["anchorMs"] = .number(Double(anchorMs)) }
                return .object(obj)
            }
        }
        // ISO-8601 one-shot timestamp
        if s.contains("T"), s.count >= 16, s.first?.isNumber == true {
            return .object(["kind": .string("at"), "at": .string(s)])
        }
        var obj: [String: JSONValue] = ["kind": .string("cron"), "expr": .string(s)]
        if let tz = tz?.trimmingCharacters(in: .whitespacesAndNewlines), !tz.isEmpty {
            obj["tz"] = .string(tz)
        }
        if let staggerMs, staggerMs >= 0 {
            obj["staggerMs"] = .number(Double(staggerMs))
        }
        return .object(obj)
    }

    private static func buildOpenClawCronDelivery(
        deliver: String?,
        explicitMode: String?,
        to: String?,
        accountId: String?,
        threadId: String?,
        bestEffort: Bool?
    ) -> JSONValue? {
        var out: [String: JSONValue] = [:]
        if let explicitMode, !explicitMode.isEmpty {
            out["mode"] = .string(explicitMode)
            if explicitMode == "announce", let deliver, !deliver.isEmpty, deliver.lowercased() != "local", deliver.lowercased() != "none" {
                let firstTarget = deliver.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? deliver
                if !firstTarget.hasPrefix("http://"), !firstTarget.hasPrefix("https://"), !firstTarget.hasPrefix("bot-chat:") {
                    out["channel"] = .string(firstTarget)
                }
            }
        } else if let deliver, !deliver.isEmpty {
            let low = deliver.lowercased()
            if low == "local" || low == "none" || low.hasPrefix("bot-chat:") {
                out["mode"] = .string("none")
            } else if low.hasPrefix("http://") || low.hasPrefix("https://") {
                out["mode"] = .string("webhook")
                out["to"] = .string(deliver)
            } else {
                let firstTarget = deliver.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? deliver
                out["mode"] = .string("announce")
                out["channel"] = .string(firstTarget)
            }
        } else {
            return nil
        }
        if let to, !to.isEmpty { out["to"] = .string(to) }
        if let accountId, !accountId.isEmpty { out["accountId"] = .string(accountId) }
        if let threadId, !threadId.isEmpty { out["threadId"] = .string(threadId) }
        if let bestEffort { out["bestEffort"] = .bool(bestEffort) }
        return .object(out)
    }

    /// Builds OpenClaw `cron.add` params from HQ's `POST /api/cron/jobs` JSON body.
    static func openClawCronAddParams(from body: JSONValue, profile: String?) -> JSONValue {
        let prompt = RosterText.trimmed(body["prompt"]) ?? ""
        let name = RosterText.trimmed(body["name"]) ?? (prompt.isEmpty ? "Scheduled Job" : String(prompt.prefix(48)))
        let scheduleRaw = RosterText.trimmed(body["schedule"]) ?? "0 9 * * *"
        let tz = RosterText.trimmed(body["oc_schedule_tz"])
        let staggerMs = body["oc_schedule_stagger_ms"]?.int
        let anchorMs = body["oc_schedule_anchor_ms"]?.int
        let schedule = openClawCronSchedule(from: scheduleRaw, tz: tz, staggerMs: staggerMs, anchorMs: anchorMs)

        let sessionTarget = RosterText.trimmed(body["oc_session_target"]) ?? "isolated"
        let wakeMode = RosterText.trimmed(body["oc_wake_mode"]) ?? "now"
        let isMainTarget = sessionTarget == "main" || RosterText.trimmed(body["oc_payload_kind"]) == "systemEvent"

        var payload: [String: JSONValue]
        if isMainTarget {
            payload = [
                "kind": .string("systemEvent"),
                "text": .string(prompt),
            ]
        } else {
            payload = [
                "kind": .string("agentTurn"),
                "message": .string(prompt),
            ]
            if let model = RosterText.trimmed(body["model"]), !model.isEmpty {
                let provider = RosterText.trimmed(body["provider"])
                let ref = (provider != nil && !provider!.isEmpty && provider != "openclaw" && !model.contains("/"))
                    ? "\(provider!)/\(model)" : model
                payload["model"] = .string(ref)
            }
            if let thinking = RosterText.trimmed(body["oc_thinking"]), !thinking.isEmpty {
                payload["thinking"] = .string(thinking)
            }
            if let timeoutSec = body["oc_timeout_seconds"]?.int, timeoutSec > 0 {
                payload["timeoutSeconds"] = .number(Double(timeoutSec))
            }
        }

        var params: [String: JSONValue] = [
            "name": .string(name),
            "schedule": schedule,
            "sessionTarget": .string(sessionTarget),
            "wakeMode": .string(wakeMode),
            "payload": .object(payload),
            "enabled": .bool(true),
        ]
        if let profile, !profile.isEmpty, profile != "all" {
            params["agentId"] = .string(profile)
        }
        if let desc = RosterText.trimmed(body["oc_description"]), !desc.isEmpty {
            params["description"] = .string(desc)
        }
        if let deleteAfterRun = body["oc_delete_after_run"]?.bool {
            params["deleteAfterRun"] = .bool(deleteAfterRun)
        }
        if let delivery = buildOpenClawCronDelivery(
            deliver: RosterText.trimmed(body["deliver"]),
            explicitMode: RosterText.trimmed(body["oc_delivery_mode"]),
            to: RosterText.trimmed(body["oc_delivery_to"]),
            accountId: RosterText.trimmed(body["oc_delivery_account_id"]),
            threadId: RosterText.trimmed(body["oc_delivery_thread_id"]),
            bestEffort: body["oc_delivery_best_effort"]?.bool
        ) {
            params["delivery"] = delivery
        }
        return .object(params)
    }

    /// Builds OpenClaw `cron.update` patch from HQ's `PUT /api/cron/jobs/{id}` JSON body (`{updates: {...}}`).
    /// Preserves `payload.kind` (`systemEvent` on `main` jobs; leaves `command`/`script` payloads untouched),
    /// supports explicit `model: .null` clear, and preserves `tz`/`staggerMs`/`anchorMs`.
    static func openClawCronUpdatePatch(from body: JSONValue) -> (patch: JSONValue, expectedConfigRevision: String?) {
        let updates = body["updates"] ?? body
        let updatesDict = updates.object ?? [:]
        var patch: [String: JSONValue] = [:]
        if let name = RosterText.trimmed(updates["name"]) {
            patch["name"] = .string(name)
        }
        if let desc = updates["oc_description"] {
            patch["description"] = desc.isNull ? .null : .string(desc.string ?? "")
        }
        if let sessionTarget = RosterText.trimmed(updates["oc_session_target"]) {
            patch["sessionTarget"] = .string(sessionTarget)
        }
        if let wakeMode = RosterText.trimmed(updates["oc_wake_mode"]) {
            patch["wakeMode"] = .string(wakeMode)
        }
        if let deleteAfterRun = updates["oc_delete_after_run"]?.bool {
            patch["deleteAfterRun"] = .bool(deleteAfterRun)
        }
        if let scheduleRaw = RosterText.trimmed(updates["schedule"]) {
            let tz = RosterText.trimmed(updates["oc_schedule_tz"])
            let staggerMs = updates["oc_schedule_stagger_ms"]?.int
            let anchorMs = updates["oc_schedule_anchor_ms"]?.int
            patch["schedule"] = openClawCronSchedule(from: scheduleRaw, tz: tz, staggerMs: staggerMs, anchorMs: anchorMs)
        }

        let targetKind = RosterText.trimmed(updates["oc_payload_kind"])
            ?? (RosterText.trimmed(updates["oc_session_target"]) == "main" ? "systemEvent" : "agentTurn")
        let hasModelKey = updatesDict.keys.contains("model")
        let prompt = RosterText.trimmed(updates["prompt"])
        let hasThinkingKey = updatesDict.keys.contains("oc_thinking")
        let hasTimeoutKey = updatesDict.keys.contains("oc_timeout_seconds")

        if targetKind == "systemEvent" {
            if let prompt {
                patch["payload"] = .object([
                    "kind": .string("systemEvent"),
                    "text": .string(prompt),
                ])
            }
        } else if targetKind != "command", targetKind != "script" {
            if prompt != nil || hasModelKey || hasThinkingKey || hasTimeoutKey {
                var payload: [String: JSONValue] = ["kind": .string("agentTurn")]
                if let prompt { payload["message"] = .string(prompt) }
                if hasModelKey {
                    if let rawModel = updatesDict["model"], rawModel.isNull {
                        payload["model"] = .null
                    } else if let model = RosterText.trimmed(updatesDict["model"]), !model.isEmpty {
                        let provider = RosterText.trimmed(updatesDict["provider"])
                        let ref = (provider != nil && !provider!.isEmpty && provider != "openclaw" && !model.contains("/"))
                            ? "\(provider!)/\(model)" : model
                        payload["model"] = .string(ref)
                    } else {
                        payload["model"] = .null
                    }
                }
                if hasThinkingKey {
                    let t = RosterText.trimmed(updatesDict["oc_thinking"])
                    payload["thinking"] = (t?.isEmpty == false) ? .string(t!) : .null
                }
                if hasTimeoutKey {
                    if let sec = updatesDict["oc_timeout_seconds"]?.int, sec > 0 {
                        payload["timeoutSeconds"] = .number(Double(sec))
                    } else {
                        payload["timeoutSeconds"] = .null
                    }
                }
                patch["payload"] = .object(payload)
            }
        }

        if updatesDict.keys.contains("deliver") || updatesDict.keys.contains("oc_delivery_mode")
            || updatesDict.keys.contains("oc_delivery_to") || updatesDict.keys.contains("oc_delivery_thread_id")
            || updatesDict.keys.contains("oc_delivery_best_effort") {
            if let delivery = buildOpenClawCronDelivery(
                deliver: RosterText.trimmed(updates["deliver"]),
                explicitMode: RosterText.trimmed(updates["oc_delivery_mode"]),
                to: RosterText.trimmed(updates["oc_delivery_to"]),
                accountId: RosterText.trimmed(updates["oc_delivery_account_id"]),
                threadId: RosterText.trimmed(updates["oc_delivery_thread_id"]),
                bestEffort: updates["oc_delivery_best_effort"]?.bool
            ) {
                patch["delivery"] = delivery
            }
        }
        if let enabled = updates["enabled"]?.bool {
            patch["enabled"] = .bool(enabled)
        }
        let expectedRev = RosterText.trimmed(updates["oc_config_revision"]) ?? RosterText.trimmed(body["expectedConfigRevision"])
        return (.object(patch), expectedRev)
    }

    /// Translates OpenClaw `cron.runs` (`{entries: [...]}`) into HQ's `{runs: [...]}`.
    /// - Builds guaranteed-unique stable IDs (includes skipped runs, never collides across shared `sessionKey`s,
    ///   and does not shift IDs when newer runs are prepended).
    /// - Parses real 2026.10.2 timestamps (`runAtMs`, `ts` finish time, `durationMs`) and `usage.cache_write_tokens`.
    static func cronRunsPayload(from runsPayload: JSONValue, jobId: String = "", defaultProfile: String? = nil) -> JSONValue {
        let entries = runsPayload["entries"]?.array ?? runsPayload["runs"]?.array ?? []
        var seenBaseCounts: [String: Int] = [:]
        let runs: [JSONValue] = entries.map { e in
            let resolvedJobId = e["jobId"]?.string ?? jobId
            let runId = RosterText.trimmed(e["runId"])
            let runAtMs = e["runAtMs"]?.int
            let finishMs = e["ts"]?.int
            let durationMs = e["durationMs"]?.int
            let sessionKey = RosterText.trimmed(e["sessionKey"])
            let status = e["status"]?.string ?? e["lastRunStatus"]?.string ?? ""
            let baseId: String
            if let runId {
                baseId = "ocrun:\(resolvedJobId):\(runId)"
            } else if let runAtMs {
                baseId = "ocrun:\(resolvedJobId):at:\(runAtMs):\(status)"
            } else if let finishMs {
                baseId = "ocrun:\(resolvedJobId):ts:\(finishMs):\(status)"
            } else {
                baseId = "ocrun:\(resolvedJobId):\(status)"
            }
            let dupCount = seenBaseCounts[baseId, default: 0]
            seenBaseCounts[baseId] = dupCount + 1
            let uniqueId = dupCount == 0 ? baseId : "\(baseId)#\(dupCount)"
            let summary = RosterText.trimmed(e["summary"])
                ?? RosterText.trimmed(e["error"])
                ?? RosterText.trimmed(e["errorReason"])
                ?? (status.isEmpty ? "Completed" : status.capitalized)

            var row: [String: JSONValue] = [
                "id": .string(uniqueId),
                "source": .string("openclaw_cron_run"),
                "title": .string(RosterText.trimmed(e["jobName"]) ?? "Job Run"),
                "preview": .string(summary),
            ]
            if let runId { row["oc_run_id"] = .string(runId) }
            if let runAtMs { row["oc_run_at_ms"] = .number(Double(runAtMs)) }
            if let sessionKey { row["oc_session_key"] = .string(sessionKey) }
            if !status.isEmpty { row["oc_status"] = .string(status) }
            if let durationMs { row["oc_duration_ms"] = .number(Double(durationMs)) }
            if let model = RosterText.trimmed(e["model"]) { row["oc_model"] = .string(model) }
            if let delStatus = RosterText.trimmed(e["deliveryStatus"]) { row["oc_delivery_status"] = .string(delStatus) }

            if let usage = e["usage"]?.object {
                if let cr = usage["cache_read_tokens"]?.int { row["oc_cache_read_tokens"] = .number(Double(cr)) }
                if let cw = usage["cache_write_tokens"]?.int { row["oc_cache_write_tokens"] = .number(Double(cw)) }
                if let tot = usage["total_tokens"]?.int { row["oc_total_tokens"] = .number(Double(tot)) }
            }

            let startSec = unixSeconds(e["runAtMs"] ?? e["startedAtMs"])
                ?? ((finishMs != nil && durationMs != nil) ? Double(max(0, finishMs! - durationMs!)) / 1000.0 : nil)
                ?? unixSeconds(e["ts"])
            let endSec = unixSeconds(e["ts"] ?? e["endedAtMs"] ?? e["finishedAtMs"])
                ?? ((startSec != nil && durationMs != nil) ? startSec! + Double(durationMs!) / 1000.0 : nil)

            if let startSec {
                row["started_at"] = .number(startSec)
                row["last_active"] = .number(startSec)
            }
            if let endSec {
                row["ended_at"] = .number(endSec)
                row["last_active"] = .number(endSec)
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
        let totalCacheRead = totalsSrc?["cacheRead"]?.int ?? 0
        let totalCacheWrite = totalsSrc?["cacheWrite"]?.int ?? 0
        let totalAll = totalsSrc?["totalTokens"]?.int ?? (totalInput + totalOutput + totalCacheRead + totalCacheWrite)
        let totalCost = totalsSrc?["totalCost"]?.double ?? 0
        let sessionCount = sessionsUsagePayload?["aggregates"]?["sessionCount"]?.int
            ?? sessionsUsagePayload?["sessions"]?.array?.count
            ?? 0

        // Index per-day message counts from sessions.usage aggregates.daily if present (labeled "Daily Messages" on OpenClaw).
        var messagesByDay: [String: Int] = [:]
        for row in sessionsUsagePayload?["aggregates"]?["daily"]?.array ?? [] {
            if let day = row["date"]?.string {
                messagesByDay[day] = row["messages"]?.int ?? row["sessions"]?.int ?? 0
            }
        }

        let rawDaily = costPayload?["daily"]?.array
            ?? sessionsUsagePayload?["aggregates"]?["costDaily"]?.array
            ?? []
        let daily: [JSONValue] = rawDaily.compactMap { row in
            guard let day = row["date"]?.string, !day.isEmpty else { return nil }
            let input = row["input"]?.int ?? 0
            let cacheRead = row["cacheRead"]?.int ?? 0
            let cacheWrite = row["cacheWrite"]?.int ?? 0
            let output = row["output"]?.int ?? 0
            let effectiveInput = input + cacheRead + cacheWrite
            let count = messagesByDay[day] ?? ((effectiveInput + output) > 0 ? 1 : 0)
            return .object([
                "day": .string(day),
                "input_tokens": .number(Double(effectiveInput)),
                "output_tokens": .number(Double(output)),
                "cache_read_tokens": .number(Double(cacheRead)),
                "cache_write_tokens": .number(Double(cacheWrite)),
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
                let cacheRead = totals["cacheRead"]?.int ?? 0
                let cacheWrite = totals["cacheWrite"]?.int ?? 0
                let output = totals["output"]?.int ?? row["outputTokens"]?.int ?? 0
                let totalTok = totals["totalTokens"]?.int ?? row["tokens"]?.int ?? (input + cacheRead + cacheWrite + output)
                let estCost = totals["totalCost"]?.double ?? row["cost"]?.double
                let inputWithCache = max(input + cacheRead + cacheWrite, max(0, totalTok - output))
                var m: [String: JSONValue] = [
                    "model": .string(model),
                    "input_tokens": .number(Double(inputWithCache)),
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
                "cache_read_tokens": .number(Double(totalCacheRead)),
                "cache_write_tokens": .number(Double(totalCacheWrite)),
                "total_tokens": .number(Double(totalAll)),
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
            var row: [String: JSONValue] = [
                "name": .string(name),
                "path": .string(path),
                "isDirectory": .bool(isDir),
            ]
            if let size = e["size"]?.int { row["size"] = .number(Double(size)) }
            if let mtime = unixSeconds(e["updatedAtMs"]) { row["mtime"] = .number(mtime) }
            return .object(row)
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

    // MARK: Session Catalog Import (sessions.catalog.list/read/import/continue/archive/startTerminal)

    nonisolated struct CatalogHandle: Codable, Equatable, Sendable {
        var catalogId: String
        var hostId: String
        var threadId: String
        var sourceHomeId: String?
        var sessionKey: String?
        var cwd: String?
        var canContinue: Bool?
        var canArchive: Bool?
        var canOpenTerminal: Bool?
        var archived: Bool?

        static let prefix = "occat:"

        func encode() -> String {
            guard let data = try? JSONEncoder().encode(self) else {
                return "\(catalogId)|\(hostId)|\(threadId)|\(sourceHomeId ?? "")"
            }
            let b64 = data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return Self.prefix + b64
        }

        /// Decodes structured `occat:<base64url>` handles AND legacy `|`-delimited handles for backwards compatibility.
        static func decode(_ raw: String) -> CatalogHandle? {
            if raw.hasPrefix(Self.prefix) {
                var b64 = String(raw.dropFirst(Self.prefix.count))
                    .replacingOccurrences(of: "-", with: "+")
                    .replacingOccurrences(of: "_", with: "/")
                let rem = b64.count % 4
                if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
                guard let data = Data(base64Encoded: b64),
                      let decoded = try? JSONDecoder().decode(CatalogHandle.self, from: data),
                      !decoded.catalogId.isEmpty, !decoded.hostId.isEmpty, !decoded.threadId.isEmpty else {
                    return nil
                }
                return decoded
            }
            let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, !parts[0].isEmpty, !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
            let sourceHome = (parts.count >= 4 && !parts[3].isEmpty) ? parts[3] : nil
            return CatalogHandle(catalogId: parts[0], hostId: parts[1], threadId: parts[2], sourceHomeId: sourceHome)
        }
    }

    static func foreignSessionsListPayload(
        from catalogPayload: JSONValue,
        sourceFilter: String? = nil,
        includeArchived: Bool = false
    ) -> JSONValue {
        var sessions: [JSONValue] = []
        var firstHost: String?
        var hostNotices: [String] = []
        var pendingHosts = 0
        var unreadable = 0
        let normalizedFilter = sourceFilter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for catalog in catalogPayload["catalogs"]?.array ?? [] {
            let catalogId = catalog["id"]?.string ?? ""
            let catalogLabel = catalog["label"]?.string ?? catalogId
            if let catErr = RosterText.trimmed(catalog["error"]?["message"] ?? catalog["error"]) {
                hostNotices.append("\(catalogLabel): \(catErr)")
                unreadable += 1
            }
            let caps = catalog["capabilities"]
            for host in catalog["hosts"]?.array ?? [] {
                let hostId = host["hostId"]?.string ?? host["id"]?.string ?? ""
                let hostLabel = host["label"]?.string ?? hostId
                if firstHost == nil, !hostLabel.isEmpty { firstHost = hostLabel }
                if host["pending"]?.bool == true {
                    pendingHosts += 1
                }
                if let hostErr = RosterText.trimmed(host["error"]?["message"] ?? host["error"]) {
                    hostNotices.append("\(hostLabel): \(hostErr)")
                    unreadable += 1
                }
                for item in host["sessions"]?.array ?? [] {
                    guard let threadId = item["threadId"]?.string, !threadId.isEmpty else { continue }
                    let isArchived = item["archived"]?.bool ?? false
                    if isArchived && !includeArchived { continue }
                    let source = item["source"]?.string ?? catalogId
                    if let f = normalizedFilter, !f.isEmpty, f != "all" {
                        let hay = "\(catalogId) \(catalogLabel) \(source)".lowercased()
                        if !hay.contains(f) { continue }
                    }
                    let sourceHome = RosterText.trimmed(item["sourceHomeId"])
                    let existingKey = RosterText.trimmed(item["sessionKey"])
                    let cwd = RosterText.trimmed(item["cwd"])
                    let canContinue = item["canContinue"]?.bool ?? caps?["continueSession"]?.bool ?? false
                    let canArchive = item["canArchive"]?.bool ?? caps?["archive"]?.bool ?? false
                    let canTerminal = item["canOpenTerminal"]?.bool ?? caps?["openTerminal"]?.bool ?? caps?["startTerminal"]?.bool ?? false

                    let handle = CatalogHandle(
                        catalogId: catalogId,
                        hostId: hostId,
                        threadId: threadId,
                        sourceHomeId: sourceHome,
                        sessionKey: existingKey,
                        cwd: cwd,
                        canContinue: canContinue,
                        canArchive: canArchive,
                        canOpenTerminal: canTerminal,
                        archived: isArchived
                    ).encode()

                    let title = RosterText.trimmed(item["name"]) ?? threadId
                    var excerptParts: [String] = []
                    if existingKey != nil { excerptParts.append("Imported") }
                    if isArchived { excerptParts.append("Archived") }
                    if let branch = RosterText.trimmed(item["gitBranch"]) { excerptParts.append(branch) }
                    else if let st = RosterText.trimmed(item["status"]) { excerptParts.append(st) }

                    var row: [String: JSONValue] = [
                        "id": .string(handle),
                        "source": .string(source),
                        "label": .string(catalogLabel),
                        "title": .string(title),
                        "turn_count": .number(Double(item["turnCount"]?.int ?? item["messageCount"]?.int ?? 0)),
                        "excerpt": .string(excerptParts.joined(separator: " · ")),
                    ]
                    if let cwd { row["cwd"] = .string(cwd) }
                    if let mtime = unixSeconds(item["updatedAt"] ?? item["recencyAt"] ?? item["createdAt"]) {
                        row["mtime"] = .number(mtime)
                    }
                    sessions.append(.object(row))
                }
            }
        }
        var out: [String: JSONValue] = [
            "sessions": .array(sessions),
            "unreadable": .number(Double(unreadable)),
        ]
        if let firstHost {
            if pendingHosts > 0 {
                out["host"] = .string("\(firstHost) (scanning \(pendingHosts) more…)")
            } else if !hostNotices.isEmpty {
                out["host"] = .string("\(firstHost) · \(hostNotices.first!)")
            } else {
                out["host"] = .string(firstHost)
            }
        } else if let firstNotice = hostNotices.first {
            out["host"] = .string(firstNotice)
        }
        return .object(out)
    }

    /// Translates OpenClaw `sessions.catalog.read` (`{ hostId, label?, threadId, items: [...], nextCursor? }`)
    /// into HQ's `session.foreign.preview` payload (`{ messages, total, truncated, already_imported?, cwd? }`).
    static func foreignSessionPreviewPayload(from readPayload: JSONValue, handle: CatalogHandle) -> JSONValue {
        let items = readPayload["items"]?.array ?? []
        var messages: [JSONValue] = []
        for item in items {
            let kind = item["type"]?.string ?? ""
            let text = RosterText.trimmed(item["text"] ?? item["content"] ?? item["output"]) ?? ""
            switch kind {
            case "userMessage":
                if !text.isEmpty {
                    messages.append(.object(["role": .string("user"), "content": .string(text)]))
                }
            case "agentMessage":
                if !text.isEmpty {
                    messages.append(.object(["role": .string("assistant"), "content": .string(text)]))
                }
            case "toolCall":
                let name = RosterText.trimmed(item["name"] ?? item["toolName"]) ?? "tool"
                messages.append(.object(["role": .string("assistant"), "content": .string("[ran tool: \(name)]")]))
            case "reasoning", "toolResult", "other":
                if !text.isEmpty {
                    messages.append(.object(["role": .string("assistant"), "content": .string(text)]))
                }
            default:
                if !text.isEmpty {
                    let role = (item["role"]?.string?.lowercased() == "user") ? "user" : "assistant"
                    messages.append(.object(["role": .string(role), "content": .string(text)]))
                }
            }
        }
        let hasMore = RosterText.trimmed(readPayload["nextCursor"]) != nil
        var out: [String: JSONValue] = [
            "messages": .array(messages),
            "total": .number(Double(messages.count)),
            "truncated": .bool(hasMore),
        ]
        if let existing = handle.sessionKey, !existing.isEmpty {
            out["already_imported"] = .string(existing)
        }
        if let cwd = handle.cwd, !cwd.isEmpty {
            out["cwd"] = .string(cwd)
        }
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
