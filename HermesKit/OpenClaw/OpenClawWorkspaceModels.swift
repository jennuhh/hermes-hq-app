// Pure models and parsers for the OpenClaw-native workspace shell (Home main session, side/forked threads,
// Chip Mode vs Team Mode, session zones, custom groups, Active/Snoozed/Archived scopes, and subagent hiding).

import Foundation

// MARK: - Enums & Preferences

nonisolated enum OpenClawSessionZone: String, CaseIterable, Codable, Sendable, Hashable {
    case other
    /// [openclaw-messages] Direct chats with a person on a channel (Telegram, WhatsApp, iMessage…).
    case messages
    case groups
    case coding

    var title: String {
        switch self {
        case .other: "Other"
        case .messages: "Messages"
        case .groups: "Groups"
        case .coding: "Coding"
        }
    }

    var systemImage: String {
        switch self {
        case .other: "bubble.left.and.bubble.right"
        case .messages: "message"
        case .groups: "person.3"
        case .coding: "chevron.left.forwardslash.chevron.right"
        }
    }
}

nonisolated enum OpenClawSessionStatusFilter: String, CaseIterable, Codable, Sendable, Hashable {
    case active
    case snoozed
    case archived
    case all

    var title: String {
        switch self {
        case .active: "Active"
        case .snoozed: "Snoozed"
        case .archived: "Archived"
        case .all: "All"
        }
    }
}

nonisolated enum OpenClawSessionGroupBy: String, CaseIterable, Codable, Sendable, Hashable {
    case customGroups
    case project
    case none

    var title: String {
        switch self {
        case .customGroups: "Custom groups"
        case .project: "Project"
        case .none: "None"
        }
    }
}

nonisolated enum OpenClawSessionSortBy: String, CaseIterable, Codable, Sendable, Hashable {
    case updated
    case created

    var title: String {
        switch self {
        case .updated: "Updated"
        case .created: "Created"
        }
    }
}

nonisolated enum OpenClawHideEmptyGroups: String, CaseIterable, Codable, Sendable, Hashable {
    case whenFiltering
    case always
    case never

    var title: String {
        switch self {
        case .whenFiltering: "When filtering"
        case .always: "Always"
        case .never: "Never"
        }
    }
}

nonisolated enum OpenClawSnoozePreset: String, CaseIterable, Sendable, Hashable, Identifiable {
    case oneHour
    case threeHours
    case thisEvening
    case tomorrow
    case nextWeek

    var id: String { rawValue }

    var title: String {
        switch self {
        case .oneHour: "In 1 hour"
        case .threeHours: "In 3 hours"
        case .thisEvening: "This evening"
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next week"
        }
    }

    /// Computes the wake date matching OpenClaw Control UI rules (evening = 18:00 when >1h away,
    /// tomorrow = 09:00, next week = next Monday 09:00 omitted on Sundays).
    func wakeDate(from now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .oneHour:
            return now.addingTimeInterval(3600)
        case .threeHours:
            return now.addingTimeInterval(3 * 3600)
        case .thisEvening:
            guard let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now),
                  evening.timeIntervalSince(now) > 3600 else { return nil }
            return evening
        case .tomorrow:
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: nextDay)
        case .nextWeek:
            // Sunday == 1 in Gregorian; omit Next week on Sundays because it equals Tomorrow.
            if calendar.component(.weekday, from: now) == 1 { return nil }
            var comps = DateComponents()
            comps.weekday = 2 // Monday
            comps.hour = 9
            comps.minute = 0
            comps.second = 0
            return calendar.nextDate(after: now, matching: comps, matchingPolicy: .nextTime)
        }
    }

    static func availablePresets(from now: Date = Date(), calendar: Calendar = .current) -> [(preset: OpenClawSnoozePreset, wakeAt: Date)] {
        allCases.compactMap { preset in
            guard let date = preset.wakeDate(from: now, calendar: calendar) else { return nil }
            return (preset, date)
        }
    }
}

nonisolated enum OpenClawGatewayPageID: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    case automations
    case workboard
    case activity
    case skills
    case skillWorkshop
    case channels
    case memoryWiki
    case dreaming
    case systems
    case models
    case plugins
    case gatewayControl
    case configSecrets
    case voice
    case debug
    case agents

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automations: "Automations"
        case .workboard: "Workboard"
        case .activity: "Activity"
        case .skills: "Skills"
        case .skillWorkshop: "Skill Workshop"
        case .channels: "Channels"
        case .memoryWiki: "Memory & Wiki"
        case .dreaming: "Dreaming"
        case .systems: "Systems"
        case .models: "Models & Search"
        case .plugins: "Plugins & MCP"
        case .gatewayControl: "Gateway Control"
        case .configSecrets: "Config & Secrets"
        case .voice: "Voice & Talk"
        case .debug: "Debug"
        case .agents: "Agents"
        }
    }

    var systemImage: String {
        switch self {
        case .automations: "clock.arrow.2.circlepath"
        case .workboard: "rectangle.3.group"
        case .activity: "waveform.path.ecg"
        case .skills: "bolt.fill"
        case .skillWorkshop: "hammer"
        case .channels: "link"
        case .memoryWiki: "books.vertical"
        case .dreaming: "moon.stars"
        case .systems: "desktopcomputer"
        case .models: "cpu"
        case .plugins: "puzzlepiece.extension"
        case .gatewayControl: "server.rack"
        case .configSecrets: "key.horizontal"
        case .voice: "waveform"
        case .debug: "ladybug"
        case .agents: "person.2"
        }
    }

    static let defaultPinned: [OpenClawGatewayPageID] = [.automations, .workboard, .plugins]
}

// MARK: - Core Entities

nonisolated struct OpenClawAttentionPreview: Equatable, Hashable, Sendable {
    enum Kind: Int, Comparable, Sendable, Hashable {
        case question = 0
        case approval = 1
        case childFailure = 2
        case agentNote = 3

        static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var kind: Kind
    var title: String
    var detail: String?
    var count: Int
    var targetSessionKey: String?
    var requestId: String?

    var systemImage: String {
        switch kind {
        case .question: "questionmark.circle.fill"
        case .approval: "checkmark.shield.fill"
        case .childFailure: "exclamationmark.triangle.fill"
        case .agentNote: "bell.badge.fill"
        }
    }
}

nonisolated struct OpenClawAgentSummary: Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var emoji: String?
    var avatarUrl: String?
    var theme: String?
    var model: String?
    var isDefault: Bool
    var mainSessionKey: String
    var isWorking: Bool
    var lastActive: Double?
    var homePreview: String?
    var unreadCount: Int
    var attention: OpenClawAttentionPreview?

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    var avatarGlyph: String {
        if let emoji = emoji?.trimmingCharacters(in: .whitespacesAndNewlines), !emoji.isEmpty {
            return emoji
        }
        return String(displayName.prefix(1)).uppercased()
    }
}

nonisolated struct OpenClawCustomGroup: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var order: Int
    var defaultDirectory: String?
    var defaultCheckoutMode: String?
}

nonisolated struct OpenClawSessionRow: Identifiable, Equatable, Hashable, Sendable {
    var id: String { key }
    var key: String
    var agentId: String
    var isMain: Bool
    var isSubagent: Bool
    var isCron: Bool
    var zone: OpenClawSessionZone
    var customGroupId: String?
    var parentSessionKey: String?
    var childCount: Int
    var isPinned: Bool
    var isArchived: Bool
    var snoozedUntil: Double?
    var customName: String?
    var generatedTitle: String?
    var fallbackTitle: String
    var headlineDigest: String?
    var preview: String?
    var repoName: String?
    var branchName: String?
    var workspacePath: String?
    var nodeHost: String?
    var channelSource: String?
    var model: String?
    var unreadCount: Int
    var isRunning: Bool
    var isQueued: Bool
    var subagentsWorking: Bool
    var hasDraft: Bool
    var attention: OpenClawAttentionPreview?
    var iconName: String?
    var colorHex: String?
    var createdAt: Double?
    var updatedAt: Double?

    var displayTitle: String {
        if isMain { return "Home" }
        if let customName, !customName.isEmpty { return customName }
        if let generatedTitle, !generatedTitle.isEmpty { return generatedTitle }
        return fallbackTitle
    }

    func isSnoozed(at now: Double = Date().timeIntervalSince1970) -> Bool {
        guard let snoozedUntil else { return false }
        return snoozedUntil > now && !isArchived
    }

    var isActiveWork: Bool { isRunning || subagentsWorking }

    /// Subtitle shown when message previews are enabled, or for Coding zone rows.
    var secondaryLine: String? {
        if let headlineDigest, !headlineDigest.isEmpty { return headlineDigest }
        if zone == .coding {
            var parts: [String] = []
            if let repoName, !repoName.isEmpty {
                if let branchName, !branchName.isEmpty {
                    parts.append("\(repoName) ⎇ \(branchName)")
                } else {
                    parts.append(repoName)
                }
            }
            if let nodeHost, !nodeHost.isEmpty { parts.append(nodeHost) }
            if !parts.isEmpty { return parts.joined(separator: " · ") }
        }
        return preview
    }
}

nonisolated struct OpenClawSidebarSection: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case customGroup(OpenClawCustomGroup)
        case zone(OpenClawSessionZone)
        case project(String)
        case flat
        case agentTeam(OpenClawAgentSummary)
    }

    var id: String
    var kind: Kind
    var title: String
    var showHeader: Bool
    var isCollapsed: Bool
    var rows: [OpenClawSessionRow]
    var hiddenRunningCount: Int
    var hiddenUnreadCount: Int
    var hiddenAttention: OpenClawAttentionPreview?
}

// MARK: - Parser & Tree Builder

nonisolated enum OpenClawWorkspaceParser {
    private static let channelLabels: [String: String] = [
        "telegram": "Telegram",
        "whatsapp": "WhatsApp",
        "discord": "Discord",
        "slack": "Slack",
        "imessage": "iMessage",
        "bluebubbles": "iMessage",
        "signal": "Signal",
        "googlechat": "Google Chat",
        "nostr": "Nostr",
        "wechat": "WeChat",
    ]

    static func isMainSessionKey(_ key: String, mainKey: String = "main") -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == mainKey || trimmed == "main" { return true }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 3, parts[0] == "agent", !parts[1].isEmpty {
            return String(parts[2]) == mainKey || parts[2] == "main"
        }
        return false
    }

    static func isSubagentKey(_ key: String, row: JSONValue? = nil) -> Bool {
        let low = key.lowercased()
        if low.contains(":subagent:") || low.hasPrefix("subagent:") { return true }
        if row?["isSubagent"]?.bool == true { return true }
        if row?["classification"]?.string?.lowercased() == "subagent" { return true }   // OpenClaw 2026.10+
        let kind = row?["kind"]?.string?.lowercased() ?? ""
        return kind == "subagent"
    }

    static func isCronKey(_ key: String, row: JSONValue? = nil) -> Bool {
        let low = key.lowercased()
        if low.hasPrefix("cron:") || low.contains(":cron:") { return true }
        let kind = row?["kind"]?.string?.lowercased() ?? ""
        return kind == "cron"
    }

    static func classifyZone(key: String, row: JSONValue) -> OpenClawSessionZone {
        let kind = row["kind"]?.string?.lowercased() ?? ""
        let low = key.lowercased()
        // Coding: worktree, exec node, ACP/CLI harness, or explicit coding zone.
        if kind == "coding" || kind == "acp" || kind == "cli"
            || low.contains(":acp:") || low.contains(":codex:") || low.contains(":claude:")
            || RosterText.trimmed(row["worktreePath"]) != nil
            || RosterText.trimmed(row["worktree"]?["path"]) != nil
            || RosterText.trimmed(row["worktree"]?["branch"]) != nil
            || RosterText.trimmed(row["execNode"]) != nil
            || RosterText.trimmed(row["harness"]) != nil {
            return .coding
        }
        // Groups: group chats and multi-user rooms.
        if kind == "group" || kind == "room" || kind == "channel"
            || low.contains(":group:") || low.contains(":room:")
            || RosterText.trimmed(row["room"]) != nil {
            return .groups
        }
        // Messages: a direct chat with a person on a channel (agent:<id>:<channel>:direct:<peer>, or a row whose
        // channel is a messaging app). The app's own chats (webchat, ui, cli) stay in Sessions.
        // (`kind: "direct"` alone says nothing: OpenClaw calls every one-to-one chat direct, the app's own too.)
        let appChannels: Set<String> = ["webchat", "ui", "gateway", "cli", "main", "desktop", "tui"]
        let parts = low.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count >= 5, parts[0] == "agent", parts[3] == "direct" || parts[3] == "dm", !appChannels.contains(parts[2]) {
            return .messages
        }
        if let channel = RosterText.trimmed(row["channel"] ?? row["origin"]?["provider"])?.lowercased(),
           !appChannels.contains(channel), ChatSource.messaging.contains(channel) || channelLabels[channel] != nil {
            return .messages
        }
        return .other
    }

    static func fallbackDisplayName(forKey key: String) -> String {
        if isMainSessionKey(key) { return "Home" }
        let low = key.lowercased()
        if low.contains(":subagent:") { return "Subagent" }
        if low.hasPrefix("cron:") || low.contains(":cron:") { return "Cron Job" }

        let parts = key.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        // agent:<id>:<channel>:direct:<peer>
        if parts.count >= 5, parts[0] == "agent", parts[3].lowercased() == "direct" {
            let ch = channelLabels[parts[2].lowercased()] ?? parts[2].capitalized
            let peer = parts[4...].joined(separator: ":")
            return "\(ch) · \(peer)"
        }
        // agent:<id>:<channel>:group:<id>
        if parts.count >= 5, parts[0] == "agent", parts[3].lowercased() == "group" {
            let ch = channelLabels[parts[2].lowercased()] ?? parts[2].capitalized
            return "\(ch) Group"
        }
        for (ch, label) in channelLabels where low == ch || low.hasPrefix("\(ch):") {
            return "\(label) Session"
        }
        if parts.count >= 3, parts[0] == "agent" {
            let rest = parts[2...].joined(separator: ":")
            if !rest.isEmpty { return rest }
        }
        return key
    }

    static func parseSessions(from payload: JSONValue, defaultAgentId: String = "main",
                              mainKey: String = "main") -> [OpenClawSessionRow] {
        let rawRows = payload["sessions"]?.array ?? []
        var parsed: [OpenClawSessionRow] = []
        parsed.reserveCapacity(rawRows.count)

        for row in rawRows {
            guard let key = RosterText.trimmed(row["key"]) ?? RosterText.trimmed(row["sessionKey"]) else { continue }
            let agentId = RosterText.trimmed(row["agentId"])
                ?? OpenClawTranslation.agentId(fromSessionKey: key, fallback: defaultAgentId)
            let isMain = key == OpenClawTranslation.canonicalSessionKey(agentId: agentId, mainKey: mainKey)
                || isMainSessionKey(key, mainKey: mainKey)
            let isSub = isSubagentKey(key, row: row)
            let isCron = isCronKey(key, row: row)
            let zone = classifyZone(key: key, row: row)

            let customName = RosterText.trimmed(row["customName"]) ?? RosterText.trimmed(row["label"])
            let generatedTitle = RosterText.trimmed(row["derivedTitle"])
                ?? RosterText.trimmed(row["displayName"])
                ?? RosterText.trimmed(row["subject"])
                ?? RosterText.trimmed(row["title"])
            let fallback = fallbackDisplayName(forKey: key)

            let worktree = row["worktree"]
            let workspacePath = RosterText.trimmed(row["worktreePath"])
                ?? RosterText.trimmed(worktree?["path"])
                ?? RosterText.trimmed(row["cwd"])
                ?? RosterText.trimmed(row["workspace"])
            let repoName = RosterText.trimmed(row["repoName"])
                ?? RosterText.trimmed(worktree?["repo"])
                ?? workspacePath.flatMap { URL(fileURLWithPath: $0).lastPathComponent }
            let branchName = RosterText.trimmed(row["branch"]) ?? RosterText.trimmed(worktree?["branch"])
            let nodeHost = RosterText.trimmed(row["nodeHost"]) ?? RosterText.trimmed(row["execNode"])

            let unread = row["unreadCount"]?.int ?? (row["unread"]?.bool == true ? 1 : 0)
            let isRunning = OpenClawTranslation.isRunningRow(row)
            let isQueued = row["isQueued"]?.bool ?? row["queued"]?.bool ?? false
            let subagentsWorking = row["subagentsWorking"]?.bool ?? false
            let isPinned = row["pinned"]?.bool ?? row["isPinned"]?.bool ?? false
            let isArchived = row["archived"]?.bool ?? row["isArchived"]?.bool
                ?? (row["status"]?.string?.lowercased() == "archived")
            let snoozedUntil = OpenClawTranslation.unixSeconds(row["snoozedUntil"] ?? row["wakeAt"])

            let parentKey = RosterText.trimmed(row["parentSessionKey"])
                ?? RosterText.trimmed(row["spawnedBy"])
            let customGroupId = RosterText.trimmed(row["category"])
                ?? RosterText.trimmed(row["groupId"])
                ?? RosterText.trimmed(row["group"])

            let attention = parseAttention(from: row, sessionKey: key)

            let channelSource = RosterText.trimmed(row["channel"])
                ?? RosterText.trimmed(row["lastChannel"])
                ?? RosterText.trimmed(row["surface"])
                ?? RosterText.trimmed(row["origin"]?["provider"])

            parsed.append(OpenClawSessionRow(
                key: key,
                agentId: agentId,
                isMain: isMain,
                isSubagent: isSub,
                isCron: isCron,
                zone: zone,
                customGroupId: customGroupId,
                parentSessionKey: parentKey,
                childCount: row["childCount"]?.int ?? 0,
                isPinned: isPinned,
                isArchived: isArchived,
                snoozedUntil: snoozedUntil,
                customName: customName,
                generatedTitle: generatedTitle,
                fallbackTitle: fallback,
                headlineDigest: RosterText.trimmed(row["headline"]) ?? RosterText.trimmed(row["digest"]),
                preview: RosterText.trimmed(row["lastMessagePreview"]) ?? RosterText.trimmed(row["preview"]),
                repoName: repoName,
                branchName: branchName,
                workspacePath: workspacePath,
                nodeHost: nodeHost,
                channelSource: channelSource,
                model: RosterText.trimmed(row["model"]),
                unreadCount: max(0, unread),
                isRunning: isRunning,
                isQueued: isQueued,
                subagentsWorking: subagentsWorking,
                hasDraft: false,
                attention: attention,
                iconName: RosterText.trimmed(row["icon"]),
                colorHex: RosterText.trimmed(row["color"]),
                createdAt: OpenClawTranslation.unixSeconds(row["createdAt"] ?? row["startedAt"]),
                updatedAt: OpenClawTranslation.unixSeconds(row["lastInteractionAt"] ?? row["updatedAt"] ?? row["createdAt"])
            ))
        }
        return parsed
    }

    private static func parseAttention(from row: JSONValue, sessionKey: String) -> OpenClawAttentionPreview? {
        if let q = row["pendingQuestion"], q != .null {
            let text = RosterText.trimmed(q["question"]) ?? RosterText.trimmed(q["title"]) ?? "Question waiting"
            let count = max(1, row["pendingQuestionCount"]?.int ?? 1)
            return OpenClawAttentionPreview(
                kind: .question, title: text, detail: RosterText.trimmed(q["detail"]),
                count: count, targetSessionKey: sessionKey, requestId: RosterText.trimmed(q["id"])
            )
        }
        if let a = row["pendingApproval"], a != .null {
            let text = RosterText.trimmed(a["title"]) ?? RosterText.trimmed(a["command"]) ?? "Approval needed"
            let count = max(1, row["pendingApprovalCount"]?.int ?? 1)
            return OpenClawAttentionPreview(
                kind: .approval, title: text, detail: RosterText.trimmed(a["command"]),
                count: count, targetSessionKey: sessionKey, requestId: RosterText.trimmed(a["id"])
            )
        }
        if let f = row["childFailure"], f != .null {
            let text = RosterText.trimmed(f["title"]) ?? RosterText.trimmed(f["message"]) ?? "Subagent failed"
            return OpenClawAttentionPreview(
                kind: .childFailure, title: text, detail: RosterText.trimmed(f["detail"]),
                count: max(1, f["count"]?.int ?? 1),
                targetSessionKey: RosterText.trimmed(f["sessionKey"]) ?? sessionKey,
                requestId: nil
            )
        }
        if let note = RosterText.trimmed(row["attentionText"] ?? row["statusLine"]),
           row["needsAttention"]?.bool == true {
            return OpenClawAttentionPreview(
                kind: .agentNote, title: note, detail: nil, count: 1,
                targetSessionKey: sessionKey, requestId: nil
            )
        }
        return nil
    }

    static func parseAgents(from payload: JSONValue, sessions: [OpenClawSessionRow]) -> (defaultAgentId: String, mainKey: String, agents: [OpenClawAgentSummary]) {
        let defaultId = RosterText.trimmed(payload["defaultId"]) ?? "main"
        let mainKey = RosterText.trimmed(payload["mainKey"]) ?? "main"
        let rawAgents = payload["agents"]?.array ?? []

        var sessionsByAgent: [String: [OpenClawSessionRow]] = [:]
        for s in sessions { sessionsByAgent[s.agentId, default: []].append(s) }

        var agents: [OpenClawAgentSummary] = []
        for raw in rawAgents {
            guard let id = RosterText.trimmed(raw["id"]) else { continue }
            if raw["kind"]?.string == "system", id != defaultId { continue }
            let identity = raw["identity"]?.object
            let name = RosterText.trimmed(identity?["name"]) ?? RosterText.trimmed(raw["name"]) ?? id
            let emoji = RosterText.trimmed(identity?["emoji"]) ?? RosterText.trimmed(raw["emoji"])
            let avatarUrl = RosterText.trimmed(identity?["avatarUrl"]) ?? RosterText.trimmed(identity?["avatar"])
            let theme = RosterText.trimmed(identity?["theme"]) ?? RosterText.trimmed(raw["description"])
            let model = RosterText.trimmed(raw["model"]?["primary"]) ?? RosterText.trimmed(raw["model"])
            let mainSessionKey = OpenClawTranslation.canonicalSessionKey(agentId: id, mainKey: mainKey)

            let agentSessions = sessionsByAgent[id] ?? []
            let homeRow = agentSessions.first { $0.key == mainSessionKey || $0.isMain }
            let isWorking = agentSessions.contains { $0.isActiveWork }
            let lastActive = agentSessions.compactMap(\.updatedAt).max()
            let preview = homeRow?.preview ?? agentSessions.sorted { ($0.updatedAt ?? 0) > ($1.updatedAt ?? 0) }.first?.preview
            let unread = agentSessions.filter { !$0.isArchived }.reduce(0) { $0 + $1.unreadCount }
            let topAttention = agentSessions
                .filter { !$0.isArchived }
                .compactMap(\.attention)
                .sorted { $0.kind < $1.kind }
                .first

            agents.append(OpenClawAgentSummary(
                id: id,
                name: name,
                emoji: emoji,
                avatarUrl: avatarUrl,
                theme: theme,
                model: model,
                isDefault: id == defaultId,
                mainSessionKey: mainSessionKey,
                isWorking: isWorking,
                lastActive: lastActive,
                homePreview: preview,
                unreadCount: unread,
                attention: topAttention
            ))
        }

        if agents.isEmpty {
            let mainSessionKey = OpenClawTranslation.canonicalSessionKey(agentId: defaultId, mainKey: mainKey)
            agents.append(OpenClawAgentSummary(
                id: defaultId, name: "Assistant", emoji: nil, avatarUrl: nil, theme: nil,
                model: nil, isDefault: true, mainSessionKey: mainSessionKey,
                isWorking: false, lastActive: nil, homePreview: nil, unreadCount: 0, attention: nil
            ))
        }
        return (defaultId, mainKey, agents)
    }

    static func parseCustomGroups(from payload: JSONValue) -> [OpenClawCustomGroup] {
        let rawGroups = payload["groups"]?.array ?? payload.array ?? []
        return rawGroups.enumerated().compactMap { idx, raw in
            guard let id = RosterText.trimmed(raw["id"]) ?? RosterText.trimmed(raw["name"]),
                  let name = RosterText.trimmed(raw["name"]) ?? RosterText.trimmed(raw["id"]) else { return nil }
            return OpenClawCustomGroup(
                id: id,
                name: name,
                order: raw["position"]?.int ?? raw["order"]?.int ?? idx,
                defaultDirectory: RosterText.trimmed(raw["defaultDirectory"] ?? raw["cwd"]),
                defaultCheckoutMode: RosterText.trimmed(raw["defaultCheckoutMode"] ?? raw["checkoutMode"])
            )
        }.sorted { $0.order < $1.order }
    }

    /// Separates non-subagent rows into top-level roots and nested children, while bubbling running/failed
    /// subagent states up to their nearest non-subagent ancestor (per OpenClaw's sidebar rules).
    static func buildTree(rows: [OpenClawSessionRow]) -> (roots: [OpenClawSessionRow], childrenByParent: [String: [OpenClawSessionRow]]) {
        var byKey: [String: OpenClawSessionRow] = [:]
        for row in rows { byKey[row.key] = row }

        func nearestNonSubagentAncestor(for key: String) -> String? {
            var seen: Set<String> = [key]
            var cursor = byKey[key]?.parentSessionKey
            while let parent = cursor, !seen.contains(parent) {
                seen.insert(parent)
                guard let row = byKey[parent] else { return nil }
                if !row.isSubagent { return row.key }
                cursor = row.parentSessionKey
            }
            return nil
        }

        // Bubble subagent activity and failures onto their nearest non-subagent ancestor.
        for row in rows where row.isSubagent {
            guard let ancestorKey = nearestNonSubagentAncestor(for: row.key),
                  var ancestor = byKey[ancestorKey] else { continue }
            if row.isRunning || row.subagentsWorking {
                ancestor.subagentsWorking = true
            }
            if let att = row.attention, att.kind == .childFailure || att.kind == .approval || att.kind == .question {
                if ancestor.attention == nil || att.kind < ancestor.attention!.kind {
                    ancestor.attention = att
                }
            }
            byKey[ancestorKey] = ancestor
        }

        var roots: [OpenClawSessionRow] = []
        var childrenByParent: [String: [OpenClawSessionRow]] = [:]

        for original in rows where !original.isSubagent {
            let row = byKey[original.key] ?? original
            if !row.isMain, let ancestorKey = nearestNonSubagentAncestor(for: row.key),
               let ancestor = byKey[ancestorKey], !ancestor.isMain {
                childrenByParent[ancestorKey, default: []].append(row)
            } else {
                roots.append(row)
            }
        }

        // Update child counts on parents so collapsed carets reflect loaded non-archived children.
        for idx in roots.indices {
            let key = roots[idx].key
            if let kids = childrenByParent[key] {
                let activeKids = kids.filter { !$0.isArchived }.count
                roots[idx].childCount = max(roots[idx].childCount, activeKids)
            }
        }
        return (roots, childrenByParent)
    }
}
