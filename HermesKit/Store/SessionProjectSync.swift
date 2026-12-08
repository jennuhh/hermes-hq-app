// [v1.0.0] Delta change events (`sessions.changed`, `projects.changed`) and cursor-paged
// `projects.tree` / `projects.project_sessions` wire contracts.
// Every optional field is decoded leniently so empty legacy `{}` payloads remain valid.

import Foundation

/// Optional capability adopted by `LiveGatewayClient` when `ClientCapabilitiesResult.project_sessions_paging` is true.
/// Gating `per_project_limit`, `pinned_ids`, and `projects.project_sessions` prevents RPC 4000 on pre-v1.0.0 gateways.
nonisolated protocol ProjectSessionsPagingCapable: AnyObject, Sendable {
    var supportsProjectSessionsPaging: Bool { get }
}

/// One per-profile delta entry in `SessionsChangedPayload.changes` (`ProfileSessionsChangePayload`).
nonisolated struct ProfileSessionsChange: Sendable, Equatable {
    var profile: String
    var seq: Int
    var sessionIds: [String]?
    var deletedIds: [String]?
    var fullRefresh: Bool
    var treeChanged: Bool

    static func read(_ value: JSONValue) -> ProfileSessionsChange? {
        guard let profile = RosterText.trimmed(value["profile"]) else { return nil }
        let seq = value["seq"]?.int ?? 0
        let sessionIds = value["session_ids"]?.array?.compactMap { RosterText.trimmed($0) }
        let deletedIds = value["deleted_ids"]?.array?.compactMap { RosterText.trimmed($0) }
        return ProfileSessionsChange(
            profile: profile,
            seq: seq,
            sessionIds: sessionIds,
            deletedIds: deletedIds,
            fullRefresh: value["full_refresh"]?.bool ?? false,
            treeChanged: value["tree_changed"]?.bool ?? false
        )
    }
}

/// Decoded `sessions.changed` event payload (`SessionsChangedPayload`).
/// Empty `{}` from older gateways decodes cleanly with `isLegacyEmpty == true` and triggers a normal refresh.
nonisolated struct SessionsChangedDelta: Sendable, Equatable {
    var profiles: [String]?
    var changes: [ProfileSessionsChange]?
    var fullRefresh: Bool?
    var broadcastId: String?

    var isLegacyEmpty: Bool {
        profiles == nil && changes == nil && fullRefresh == nil && broadcastId == nil
    }

    var affectsTree: Bool {
        if fullRefresh == true || isLegacyEmpty { return true }
        return (changes ?? []).contains(where: { $0.treeChanged || $0.fullRefresh })
    }

    /// Deleted session ids grouped by profile, when reported in delta `changes`.
    var deletedByProfile: [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        for change in changes ?? [] {
            guard let deleted = change.deletedIds, !deleted.isEmpty else { continue }
            out[change.profile, default: []].formUnion(deleted)
        }
        return out
    }

    /// Profiles whose project tree should be invalidated.
    var treeAffectedProfiles: [String]? {
        if fullRefresh == true || isLegacyEmpty { return profiles }
        let hit = (changes ?? []).filter { $0.treeChanged || $0.fullRefresh }.map(\.profile)
        return hit.isEmpty ? nil : Array(Set(hit)).sorted()
    }

    static func read(_ value: JSONValue) -> SessionsChangedDelta {
        let profiles = value["profiles"]?.array?.compactMap { RosterText.trimmed($0) }
        let changes = value["changes"]?.array?.compactMap(ProfileSessionsChange.read)
        return SessionsChangedDelta(
            profiles: profiles,
            changes: changes,
            fullRefresh: value["full_refresh"]?.bool,
            broadcastId: RosterText.trimmed(value["broadcast_id"])
        )
    }
}

/// Decoded `projects.changed` event payload (`ProjectsChangedPayload`).
nonisolated struct ProjectsChangedDelta: Sendable, Equatable {
    var profiles: [String]?
    var profileSeqs: [String: Int]?
    var fullRefresh: Bool?
    var broadcastId: String?

    var isLegacyEmpty: Bool {
        profiles == nil && profileSeqs == nil && fullRefresh == nil && broadcastId == nil
    }

    /// Profiles whose cached project trees should be refreshed (nil means refresh all known profiles).
    var affectedProfiles: [String]? {
        if fullRefresh == true || isLegacyEmpty { return nil }
        var set = Set(profiles ?? [])
        if let seqs = profileSeqs { set.formUnion(seqs.keys) }
        return set.isEmpty ? nil : set.sorted()
    }

    static func read(_ value: JSONValue) -> ProjectsChangedDelta {
        let profiles = value["profiles"]?.array?.compactMap { RosterText.trimmed($0) }
        var seqs: [String: Int]?
        if let obj = value["profile_seqs"]?.object {
            var map: [String: Int] = [:]
            for (k, v) in obj {
                if let n = v.int { map[k] = n }
            }
            if !map.isEmpty { seqs = map }
        }
        return ProjectsChangedDelta(
            profiles: profiles,
            profileSeqs: seqs,
            fullRefresh: value["full_refresh"]?.bool,
            broadcastId: RosterText.trimmed(value["broadcast_id"])
        )
    }
}

/// One lane (`ProjectTreeLane`) inside a paged `projects.project_sessions` answer.
nonisolated struct ProjectTreeLaneInfo: Sendable, Hashable, Identifiable {
    var id: String
    var label: String
    var path: String?
    var isMain: Bool
    var isKanban: Bool
    var isGit: Bool
    var sessions: [SidebarSessionRow]
    var sessionCount: Int?

    static func read(_ value: JSONValue, profile: String) -> ProjectTreeLaneInfo? {
        guard let id = RosterText.trimmed(value["id"]) else { return nil }
        let rows = (value["sessions"]?.array ?? []).compactMap { raw -> SidebarSessionRow? in
            guard var row = SidebarSessionRow(json: raw) else { return nil }
            if row.profile == "default", profile != "default", raw["profile"] == nil, raw["profile_name"] == nil {
                row.profile = profile
            }
            return row
        }
        return ProjectTreeLaneInfo(
            id: id,
            label: RosterText.trimmed(value["label"]) ?? id,
            path: RosterText.trimmed(value["path"]),
            isMain: value["isMain"]?.bool ?? false,
            isKanban: value["isKanban"]?.bool ?? false,
            isGit: value["isGit"]?.bool ?? false,
            sessions: rows,
            sessionCount: value["sessionCount"]?.int ?? value["session_count"]?.int
        )
    }
}

/// One repo (`ProjectTreeRepo`) inside `projects.project_sessions`.
nonisolated struct ProjectTreeRepoInfo: Sendable, Hashable, Identifiable {
    var id: String
    var label: String
    var path: String?
    var groups: [ProjectTreeLaneInfo]
    var sessionCount: Int

    static func read(_ value: JSONValue, profile: String) -> ProjectTreeRepoInfo? {
        guard let id = RosterText.trimmed(value["id"]) else { return nil }
        let groups = (value["groups"]?.array ?? []).compactMap { ProjectTreeLaneInfo.read($0, profile: profile) }
        return ProjectTreeRepoInfo(
            id: id,
            label: RosterText.trimmed(value["label"]) ?? id,
            path: RosterText.trimmed(value["path"]),
            groups: groups,
            sessionCount: value["sessionCount"]?.int ?? value["session_count"]?.int ?? groups.reduce(0) { $0 + $1.sessions.count }
        )
    }
}

/// Cursor-paged response from `projects.project_sessions` (`ProjectsProjectSessionsResult`).
nonisolated struct ProjectSessionsPageResult: Sendable, Hashable {
    var projectId: String
    var repos: [ProjectTreeRepoInfo]
    var sessions: [SidebarSessionRow]
    var hasMore: Bool
    var nextCursor: String?
    var sessionCount: Int?

    static func read(_ value: JSONValue, projectId: String, profile: String) -> ProjectSessionsPageResult {
        let projectObj = value["project"] ?? value
        let repos = (projectObj["repos"]?.array ?? value["repos"]?.array ?? [])
            .compactMap { ProjectTreeRepoInfo.read($0, profile: profile) }
        let directSessions = (value["sessions"]?.array ?? projectObj["sessions"]?.array ?? [])
            .compactMap { raw -> SidebarSessionRow? in
                guard var row = SidebarSessionRow(json: raw) else { return nil }
                if row.profile == "default", profile != "default", raw["profile"] == nil, raw["profile_name"] == nil {
                    row.profile = profile
                }
                return row
            }
        let allSessions = directSessions.isEmpty ? repos.flatMap { $0.groups.flatMap(\.sessions) } : directSessions
        return ProjectSessionsPageResult(
            projectId: RosterText.trimmed(projectObj["id"]) ?? projectId,
            repos: repos,
            sessions: allSessions,
            hasMore: value["hasMore"]?.bool ?? value["has_more"]?.bool ?? projectObj["hasMore"]?.bool ?? false,
            nextCursor: RosterText.trimmed(value["nextCursor"]) ?? RosterText.trimmed(value["next_cursor"])
                ?? RosterText.trimmed(projectObj["nextCursor"]) ?? RosterText.trimmed(projectObj["next_cursor"]),
            sessionCount: value["sessionCount"]?.int ?? value["session_count"]?.int ?? projectObj["sessionCount"]?.int
        )
    }
}
