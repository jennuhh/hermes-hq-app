// Observable workspace store for OpenClaw accounts: owns the active agent, Home main session,
// Chip Mode vs Team Mode sidebar sections, Active/Snoozed/Archived filtering, custom groups,
// live Gateway event refreshes, and native OpenClaw session mutations.

import Foundation
import Observation

@MainActor @Observable
final class OpenClawWorkspaceStore {
    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var eventTask: Task<Void, Never>?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?

    // MARK: Loaded Gateway State

    private(set) var defaultAgentId: String = "main"
    private(set) var mainKey: String = "main"
    private(set) var agents: [OpenClawAgentSummary] = []
    private(set) var allSessions: [OpenClawSessionRow] = []
    private(set) var customGroups: [OpenClawCustomGroup] = []
    private(set) var childrenByParent: [String: [OpenClawSessionRow]] = [:]
    private(set) var loading: Bool = false
    private(set) var hasLoadedOnce: Bool = false
    var errorMessage: String?

    /// Session key currently open in the primary chat pane (stays visible even if archived under Active filter).
    var selectedSessionKey: String?
    /// Session keys that currently hold an unsent local composer draft.
    var draftSessionKeys: Set<String> = []
    /// Search query entered in the sidebar search bar.
    var searchQuery: String = ""

    // MARK: Persisted Per-Gateway UI Preferences

    var activeAgentId: String {
        didSet { saveString(activeAgentId, suffix: "activeAgentId") }
    }
    var isTeamMode: Bool {
        didSet { saveBool(isTeamMode, suffix: "isTeamMode") }
    }
    var statusFilter: OpenClawSessionStatusFilter {
        didSet { saveString(statusFilter.rawValue, suffix: "statusFilter") }
    }
    var groupBy: OpenClawSessionGroupBy {
        didSet { saveString(groupBy.rawValue, suffix: "groupBy") }
    }
    var sortBy: OpenClawSessionSortBy {
        didSet { saveString(sortBy.rawValue, suffix: "sortBy") }
    }
    var showMessagePreview: Bool {
        didSet { saveBool(showMessagePreview, suffix: "showMessagePreview") }
    }
    var hideEmptyGroups: OpenClawHideEmptyGroups {
        didSet { saveString(hideEmptyGroups.rawValue, suffix: "hideEmptyGroups") }
    }
    var showCronSessions: Bool {
        didSet { saveBool(showCronSessions, suffix: "showCronSessions") }
    }
    var pinnedPages: [OpenClawGatewayPageID] {
        didSet {
            defaults.set(pinnedPages.map(\.rawValue), forKey: prefKey("pinnedPages"))
        }
    }
    var collapsedSectionIDs: Set<String> {
        didSet {
            defaults.set(Array(collapsedSectionIDs), forKey: prefKey("collapsedSections"))
        }
    }
    var expandedParentSessionKeys: Set<String> = []

    // MARK: Init / Lifecycle

    init(client: any GatewayClient, account: GatewayAccount, defaults: UserDefaults = .standard) {
        self.client = client
        self.account = account
        self.defaults = defaults

        let prefix = "hq.openclaw.workspace.\(account.id)."
        self.activeAgentId = defaults.string(forKey: prefix + "activeAgentId") ?? "main"
        self.isTeamMode = defaults.bool(forKey: prefix + "isTeamMode")
        self.statusFilter = OpenClawSessionStatusFilter(rawValue: defaults.string(forKey: prefix + "statusFilter") ?? "") ?? .active
        self.groupBy = OpenClawSessionGroupBy(rawValue: defaults.string(forKey: prefix + "groupBy") ?? "") ?? .customGroups
        self.sortBy = OpenClawSessionSortBy(rawValue: defaults.string(forKey: prefix + "sortBy") ?? "") ?? .updated
        self.showMessagePreview = defaults.bool(forKey: prefix + "showMessagePreview")
        self.hideEmptyGroups = OpenClawHideEmptyGroups(rawValue: defaults.string(forKey: prefix + "hideEmptyGroups") ?? "") ?? .whenFiltering
        self.showCronSessions = defaults.bool(forKey: prefix + "showCronSessions")
        if let rawPages = defaults.stringArray(forKey: prefix + "pinnedPages") {
            let decoded = rawPages.compactMap(OpenClawGatewayPageID.init(rawValue:))
            self.pinnedPages = decoded.isEmpty ? OpenClawGatewayPageID.defaultPinned : decoded
        } else {
            self.pinnedPages = OpenClawGatewayPageID.defaultPinned
        }
        if let savedCollapsed = defaults.stringArray(forKey: prefix + "collapsedSections") {
            self.collapsedSectionIDs = Set(savedCollapsed)
        } else {
            // Coding starts collapsed on first run (per OpenClaw Control UI spec).
            self.collapsedSectionIDs = ["zone:coding"]
        }
    }

    func start() {
        guard eventTask == nil else { return }
        eventTask = Task { [weak self] in
            guard let self else { return }
            await self.refresh()
            let watched: Set<String> = [
                "sessions.changed", "agents.changed", "chat", "agent",
                "exec.approval.requested", "exec.approval.resolved",
            ]
            for await _ in self.client.events(matching: watched) {
                if Task.isCancelled { break }
                self.scheduleDebouncedRefresh()
            }
        }
    }

    func stop() {
        eventTask?.cancel()
        eventTask = nil
        debounceTask?.cancel()
        debounceTask = nil
    }

    private func scheduleDebouncedRefresh() {
        guard debounceTask == nil else { return }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard let self, !Task.isCancelled else { return }
            self.debounceTask = nil
            await self.refresh(silent: true)
        }
    }

    // MARK: Refresh

    func refresh(silent: Bool = false) async {
        if !silent { loading = true }
        defer { loading = false }

        do {
            async let agentsTask = client.call("agents.list", .object([:]), timeout: .seconds(15))
            async let sessionsTask = client.openClawNativeRequest("sessions.list", params: .object([
                "rowMode": .string("compact"),
                "limit": .number(300),
                "includeGlobal": .bool(true),
                "archived": .string("all"),
            ]), timeout: .seconds(15))
            async let groupsTask: JSONValue? = try? await client.call("sessions.groups.list", .object([:]), timeout: .seconds(10))

            let agentsPayload = try await agentsTask
            let sessionsPayload = try await sessionsTask
            let groupsPayload = await groupsTask

            let defaultId = RosterText.trimmed(agentsPayload["defaultId"]) ?? "main"
            let mainSuffix = RosterText.trimmed(agentsPayload["mainKey"]) ?? "main"
            let parsedSessions = OpenClawWorkspaceParser.parseSessions(
                from: sessionsPayload,
                defaultAgentId: defaultId,
                mainKey: mainSuffix
            )
            let parsedAgents = OpenClawWorkspaceParser.parseAgents(from: agentsPayload, sessions: parsedSessions)
            let tree = OpenClawWorkspaceParser.buildTree(rows: parsedSessions)

            self.defaultAgentId = parsedAgents.defaultAgentId
            self.mainKey = parsedAgents.mainKey
            self.agents = parsedAgents.agents
            self.allSessions = tree.roots
            self.childrenByParent = tree.childrenByParent
            if let groupsPayload {
                self.customGroups = OpenClawWorkspaceParser.parseCustomGroups(from: groupsPayload)
            }
            if !agents.contains(where: { $0.id == activeAgentId }) {
                activeAgentId = defaultAgentId
            }
            self.hasLoadedOnce = true
            self.errorMessage = nil
        } catch {
            if !silent { errorMessage = OpenClawErrors.message(for: error) }
        }
    }

    // MARK: Derived Projections

    var activeAgent: OpenClawAgentSummary? {
        agents.first { $0.id == activeAgentId } ?? agents.first { $0.isDefault } ?? agents.first
    }

    var activeHomeSessionKey: String {
        activeAgent?.mainSessionKey ?? OpenClawTranslation.canonicalSessionKey(agentId: activeAgentId, mainKey: mainKey)
    }

    var activeHomeRow: OpenClawSessionRow? {
        let targetKey = activeHomeSessionKey
        if var row = allSessions.first(where: { $0.key == targetKey || ($0.agentId == activeAgentId && $0.isMain) }) {
            row.hasDraft = draftSessionKeys.contains(row.key) && selectedSessionKey != row.key
            return row
        }
        return OpenClawSessionRow(
            key: targetKey,
            agentId: activeAgentId,
            isMain: true,
            isSubagent: false,
            isCron: false,
            zone: .other,
            customGroupId: nil,
            parentSessionKey: nil,
            childCount: 0,
            isPinned: false,
            isArchived: false,
            snoozedUntil: nil,
            customName: nil,
            generatedTitle: "Home",
            fallbackTitle: "Home",
            headlineDigest: nil,
            preview: activeAgent?.homePreview,
            repoName: nil,
            branchName: nil,
            workspacePath: nil,
            nodeHost: nil,
            channelSource: nil,
            model: activeAgent?.model,
            unreadCount: 0,
            isRunning: activeAgent?.isWorking ?? false,
            isQueued: false,
            subagentsWorking: false,
            hasDraft: draftSessionKeys.contains(targetKey) && selectedSessionKey != targetKey,
            attention: nil,
            iconName: nil,
            colorHex: nil,
            createdAt: nil,
            updatedAt: activeAgent?.lastActive
        )
    }

    var hasActiveFilterChanges: Bool {
        statusFilter != .active || showCronSessions
    }

    var hasAnyFilterOrDisplayChanges: Bool {
        hasActiveFilterChanges
            || groupBy != .customGroups
            || sortBy != .updated
            || showMessagePreview
            || hideEmptyGroups != .whenFiltering
    }

    func resetFiltersAndDisplay() {
        statusFilter = .active
        groupBy = .customGroups
        sortBy = .updated
        showMessagePreview = false
        hideEmptyGroups = .whenFiltering
        showCronSessions = false
    }

    func children(of sessionKey: String) -> [OpenClawSessionRow] {
        let now = Date().timeIntervalSince1970
        return (childrenByParent[sessionKey] ?? [])
            .filter { matchesStatus($0, now: now) }
            .map(applyingDraftFlag)
    }

    /// Pinned root sessions (Home never duplicates here; stays in Pages).
    var pinnedSessions: [OpenClawSessionRow] {
        let now = Date().timeIntervalSince1970
        let scoped = filteredRootSessions(now: now, includeMain: false)
        return scoped.filter { $0.isPinned }
    }

    /// Sections for the sidebar Sessions area (Chip Mode or Team Mode).
    var visibleSections: [OpenClawSidebarSection] {
        let now = Date().timeIntervalSince1970
        let unpinned = filteredRootSessions(now: now, includeMain: false).filter { !$0.isPinned }

        if isTeamMode {
            return buildTeamModeSections(from: unpinned)
        }
        return buildChipModeSections(from: unpinned)
    }

    var totalUnreadCount: Int {
        allSessions.filter { !$0.isArchived }.reduce(0) { $0 + $1.unreadCount }
    }

    var totalAttentionCount: Int {
        allSessions.filter { !$0.isArchived && $0.attention != nil }.count
    }

    func session(forKey key: String) -> OpenClawSessionRow? {
        if let root = allSessions.first(where: { $0.key == key }) { return applyingDraftFlag(root) }
        for kids in childrenByParent.values {
            if let child = kids.first(where: { $0.key == key }) { return applyingDraftFlag(child) }
        }
        return nil
    }

    func agent(forId id: String) -> OpenClawAgentSummary? {
        agents.first { $0.id == id }
    }

    func toggleSectionCollapsed(_ sectionID: String) {
        if collapsedSectionIDs.contains(sectionID) {
            collapsedSectionIDs.remove(sectionID)
        } else {
            collapsedSectionIDs.insert(sectionID)
        }
    }

    func toggleParentExpanded(_ sessionKey: String) {
        if expandedParentSessionKeys.contains(sessionKey) {
            expandedParentSessionKeys.remove(sessionKey)
        } else {
            expandedParentSessionKeys.insert(sessionKey)
        }
    }

    // MARK: Filtering & Section Builders

    private func applyingDraftFlag(_ row: OpenClawSessionRow) -> OpenClawSessionRow {
        var copy = row
        copy.hasDraft = draftSessionKeys.contains(row.key) && selectedSessionKey != row.key
        return copy
    }

    private func matchesStatus(_ row: OpenClawSessionRow, now: Double) -> Bool {
        if !showCronSessions && row.isCron { return false }
        switch statusFilter {
        case .active:
            if row.key == selectedSessionKey { return true }
            return !row.isArchived && !row.isSnoozed(at: now)
        case .snoozed:
            return row.isSnoozed(at: now)
        case .archived:
            return row.isArchived
        case .all:
            return true
        }
    }

    private func matchesSearch(_ row: OpenClawSessionRow) -> Bool {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        let fields = [row.displayTitle, row.key, row.preview, row.headlineDigest, row.repoName, row.branchName, row.channelSource]
        return fields.compactMap(\.self).contains { $0.lowercased().contains(q) }
    }

    private func filteredRootSessions(now: Double, includeMain: Bool) -> [OpenClawSessionRow] {
        let filtered = allSessions.filter { row in
            if !includeMain && row.isMain { return false }
            if !isTeamMode && row.agentId != activeAgentId { return false }
            guard matchesStatus(row, now: now) else { return false }
            return matchesSearch(row)
        }.map(applyingDraftFlag)

        return filtered.sorted { lhs, rhs in
            switch sortBy {
            case .updated:
                return (lhs.updatedAt ?? 0) > (rhs.updatedAt ?? 0)
            case .created:
                return (lhs.createdAt ?? 0) > (rhs.createdAt ?? 0)
            }
        }
    }

    private func buildTeamModeSections(from rows: [OpenClawSessionRow]) -> [OpenClawSidebarSection] {
        var byAgent: [String: [OpenClawSessionRow]] = [:]
        for row in rows { byAgent[row.agentId, default: []].append(row) }

        return agents.map { agent in
            let sectionID = "agent:\(agent.id)"
            let collapsed = collapsedSectionIDs.contains(sectionID)
            let agentRows = byAgent[agent.id] ?? []
            return makeSection(
                id: sectionID,
                kind: .agentTeam(agent),
                title: agent.displayName,
                showHeader: true,
                isCollapsed: collapsed,
                rows: agentRows
            )
        }
    }

    private func buildChipModeSections(from rows: [OpenClawSessionRow]) -> [OpenClawSidebarSection] {
        switch groupBy {
        case .none:
            return [makeSection(id: "flat", kind: .flat, title: "Sessions", showHeader: false, isCollapsed: false, rows: rows)]

        case .project:
            var byRepo: [String: [OpenClawSessionRow]] = [:]
            var unbucketed: [OpenClawSessionRow] = []
            for row in rows {
                if let repo = row.repoName, !repo.isEmpty {
                    byRepo[repo, default: []].append(row)
                } else {
                    unbucketed.append(row)
                }
            }
            var sections: [OpenClawSidebarSection] = byRepo.keys.sorted().map { repo in
                let id = "project:\(repo)"
                return makeSection(id: id, kind: .project(repo), title: repo, showHeader: true,
                                   isCollapsed: collapsedSectionIDs.contains(id), rows: byRepo[repo] ?? [])
            }
            if !unbucketed.isEmpty {
                let id = "zone:other"
                sections.append(makeSection(id: id, kind: .zone(.other), title: "Other",
                                            showHeader: !sections.isEmpty,
                                            isCollapsed: collapsedSectionIDs.contains(id), rows: unbucketed))
            }
            return sections

        case .customGroups:
            var sections: [OpenClawSidebarSection] = []
            var assignedKeys: Set<String> = []

            for group in customGroups {
                let members = rows.filter { $0.customGroupId == group.id }
                members.forEach { assignedKeys.insert($0.key) }
                let shouldHideEmpty = members.isEmpty && (hideEmptyGroups == .always || (hideEmptyGroups == .whenFiltering && (!searchQuery.isEmpty || hasActiveFilterChanges)))
                if !shouldHideEmpty {
                    let id = "group:\(group.id)"
                    sections.append(makeSection(id: id, kind: .customGroup(group), title: group.name,
                                                showHeader: true, isCollapsed: collapsedSectionIDs.contains(id), rows: members))
                }
            }

            let remaining = rows.filter { !assignedKeys.contains($0.key) }
            let otherRows = remaining.filter { $0.zone == .other }
            let groupRows = remaining.filter { $0.zone == .groups }
            let codingRows = remaining.filter { $0.zone == .coding }

            let hasMultipleSections = !sections.isEmpty || !groupRows.isEmpty || !codingRows.isEmpty
            if !otherRows.isEmpty || !hasMultipleSections {
                let id = "zone:other"
                sections.append(makeSection(id: id, kind: .zone(.other), title: "Other",
                                            showHeader: hasMultipleSections,
                                            isCollapsed: collapsedSectionIDs.contains(id), rows: otherRows))
            }
            if !groupRows.isEmpty {
                let id = "zone:groups"
                sections.append(makeSection(id: id, kind: .zone(.groups), title: "Groups",
                                            showHeader: true, isCollapsed: collapsedSectionIDs.contains(id), rows: groupRows))
            }
            if !codingRows.isEmpty {
                let id = "zone:coding"
                sections.append(makeSection(id: id, kind: .zone(.coding), title: "Coding",
                                            showHeader: true, isCollapsed: collapsedSectionIDs.contains(id), rows: codingRows))
            }
            return sections
        }
    }

    private func makeSection(id: String, kind: OpenClawSidebarSection.Kind, title: String,
                             showHeader: Bool, isCollapsed: Bool, rows: [OpenClawSessionRow]) -> OpenClawSidebarSection {
        let running = rows.filter(\.isActiveWork).count
        let unread = rows.reduce(0) { $0 + $1.unreadCount }
        let topAttention = rows.compactMap(\.attention).sorted { $0.kind < $1.kind }.first
        return OpenClawSidebarSection(
            id: id,
            kind: kind,
            title: title,
            showHeader: showHeader,
            isCollapsed: isCollapsed,
            rows: rows,
            hiddenRunningCount: running,
            hiddenUnreadCount: unread,
            hiddenAttention: topAttention
        )
    }

    // MARK: Native OpenClaw Session Mutations

    func createSession(agentId: String? = nil, groupId: String? = nil, title: String? = nil) async throws -> String {
        let targetAgent = agentId ?? activeAgentId
        var params: [String: JSONValue] = ["agentId": .string(targetAgent)]
        if let groupId, !groupId.isEmpty { params["category"] = .string(groupId) }
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            params["label"] = .string(title.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let res = try? await client.call("sessions.create", .object(params), timeout: .seconds(15)),
           let key = RosterText.trimmed(res["key"] ?? res["sessionKey"]) {
            await refresh(silent: true)
            return key
        }
        // Fallback for older Gateways: mint a canonical dashboard session key directly.
        let fallbackKey = "agent:\(targetAgent):webchat-\(UUID().uuidString.prefix(8).lowercased())"
        if let title, !title.isEmpty {
            _ = try? await client.call("sessions.patch", .object([
                "key": .string(fallbackKey),
                "label": .string(title),
            ]), timeout: .seconds(10))
        }
        await refresh(silent: true)
        return fallbackKey
    }

    func setPinned(_ key: String, pinned: Bool) async {
        mutateLocal(key) {
            $0.isPinned = pinned
            if pinned { $0.snoozedUntil = nil }
        }
        _ = try? await client.call("sessions.patch", .object([
            "key": .string(key),
            "pinned": .bool(pinned),
        ]), timeout: .seconds(10))
        await refresh(silent: true)
    }

    func renameSession(_ key: String, name: String?) async {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (trimmed?.isEmpty == false) ? trimmed : nil
        mutateLocal(key) { $0.customName = finalName }
        _ = try? await client.call("sessions.patch", .object([
            "key": .string(key),
            "label": finalName.map(JSONValue.string) ?? .null,
        ]), timeout: .seconds(10))
        await refresh(silent: true)
    }

    func snoozeSession(_ key: String, until wakeDate: Date?) async {
        let ts = wakeDate?.timeIntervalSince1970
        mutateLocal(key) { $0.snoozedUntil = ts }
        var params: [String: JSONValue] = ["key": .string(key)]
        if let ts {
            let ms = max(1, Int((ts * 1000.0).rounded()))
            params["snoozedUntil"] = .number(Double(ms))
        } else {
            params["snoozedUntil"] = .null
        }
        _ = try? await client.call("sessions.patch", .object(params), timeout: .seconds(10))
        await refresh(silent: true)
    }

    func setArchived(_ key: String, archived: Bool) async {
        mutateLocal(key) {
            $0.isArchived = archived
            if archived { $0.snoozedUntil = nil }
        }
        _ = try? await client.call("sessions.patch", .object([
            "key": .string(key),
            "archived": .bool(archived),
        ]), timeout: .seconds(10))
        await refresh(silent: true)
    }

    func moveSession(_ key: String, toGroup groupId: String?) async {
        mutateLocal(key) { $0.customGroupId = groupId }
        _ = try? await client.call("sessions.patch", .object([
            "key": .string(key),
            "category": groupId.map(JSONValue.string) ?? .null,
        ]), timeout: .seconds(10))
        await refresh(silent: true)
    }

    func setIconAndColor(_ key: String, icon: String?, color: String?) async {
        mutateLocal(key) {
            $0.iconName = icon
            $0.colorHex = color
        }
        _ = try? await client.call("sessions.patch", .object([
            "key": .string(key),
            "icon": icon.map(JSONValue.string) ?? .null,
            "color": color.map(JSONValue.string) ?? .null,
        ]), timeout: .seconds(10))
        await refresh(silent: true)
    }

    func markRead(_ key: String, unread: Bool) async {
        mutateLocal(key) { $0.unreadCount = unread ? max(1, $0.unreadCount) : 0 }
        _ = try? await client.call("sessions.patch", .object([
            "key": .string(key),
            "unread": .bool(unread),
        ]), timeout: .seconds(10))
    }

    func forkSession(_ key: String) async throws -> String {
        let res = try await client.openClawNativeRequest("sessions.create", params: .object([
            "parentSessionKey": .string(key),
            "fork": .bool(true),
            "forkFrom": .string("last-completed"),
            "idempotencyKey": .string(UUID().uuidString),
        ]), timeout: .seconds(20))
        let newKey = RosterText.trimmed(res["key"] ?? res["sessionKey"]) ?? key
        await refresh(silent: true)
        return newKey
    }

    func compactSession(_ key: String) async {
        _ = try? await client.call("sessions.compact", .object(["key": .string(key)]), timeout: .seconds(30))
        await refresh(silent: true)
    }

    func resetSession(_ key: String) async {
        _ = try? await client.call("sessions.reset", .object(["key": .string(key)]), timeout: .seconds(15))
        await refresh(silent: true)
    }

    func deleteSession(_ key: String) async {
        allSessions.removeAll { $0.key == key }
        for (parent, kids) in childrenByParent {
            childrenByParent[parent] = kids.filter { $0.key != key }
        }
        _ = try? await client.call("sessions.delete", .object(["key": .string(key)]), timeout: .seconds(15))
        await refresh(silent: true)
    }

    func createGroup(name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var names = customGroups.map(\.name)
        if !names.contains(trimmed) { names.append(trimmed) }
        _ = try? await client.openClawNativeRequest("sessions.groups.put", params: .object([
            "names": .array(names.map(JSONValue.string)),
        ]), timeout: .seconds(10))
        await refresh(silent: true)
    }

    func renameGroup(name: String, to newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != name else { return }
        _ = try? await client.openClawNativeRequest("sessions.groups.rename", params: .object([
            "name": .string(name),
            "to": .string(trimmed),
        ]), timeout: .seconds(10))
        await refresh(silent: true)
    }

    func deleteGroup(_ groupName: String) async {
        customGroups.removeAll { $0.id == groupName || $0.name == groupName }
        _ = try? await client.openClawNativeRequest("sessions.groups.delete", params: .object([
            "name": .string(groupName),
        ]), timeout: .seconds(10))
        await refresh(silent: true)
    }

    func updateGroupDefaults(name: String, cwd: String?, worktree: Bool) async {
        let trimmedCwd = cwd?.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try? await client.openClawNativeRequest("sessions.groups.update", params: .object([
            "name": .string(name),
            "cwd": (trimmedCwd?.isEmpty == false) ? .string(trimmedCwd!) : .null,
            "worktree": .bool(worktree),
        ]), timeout: .seconds(10))
        await refresh(silent: true)
    }

    // MARK: Private Helpers

    private func mutateLocal(_ key: String, _ transform: (inout OpenClawSessionRow) -> Void) {
        if let idx = allSessions.firstIndex(where: { $0.key == key }) {
            transform(&allSessions[idx])
        }
        for parent in childrenByParent.keys {
            if let idx = childrenByParent[parent]?.firstIndex(where: { $0.key == key }) {
                transform(&childrenByParent[parent]![idx])
            }
        }
    }

    private func prefKey(_ suffix: String) -> String { "hq.openclaw.workspace.\(account.id).\(suffix)" }
    private func saveString(_ value: String, suffix: String) { defaults.set(value, forKey: prefKey(suffix)) }
    private func saveBool(_ value: Bool, suffix: String) { defaults.set(value, forKey: prefKey(suffix)) }
}
