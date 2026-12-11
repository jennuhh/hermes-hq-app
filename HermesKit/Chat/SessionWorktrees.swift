// [v1.0.0] Session worktrees (`session.worktrees`), lightweight file stat (`GET /api/fs/stat`),
// filesystem rename capability (`GET /api/status` `fs_rename`), and downloadable profile export archives
// (`POST /api/profiles/{name}/export/download`).

import Foundation

/// [v1.0.0] One git worktree associated with a session (`SessionWorktree` in OpenRPC `session.worktrees`).
nonisolated struct SessionWorktree: Sendable, Hashable, Identifiable {
    var path: String
    var branch: String?
    var repo: String
    var subagentId: String?
    var goal: String?
    var id: String { "\(repo)|\(path)|\(subagentId ?? "")" }

    static func read(_ value: JSONValue) -> SessionWorktree? {
        guard let path = RosterText.trimmed(value["path"]),
              let repo = RosterText.trimmed(value["repo"]) else { return nil }
        return SessionWorktree(
            path: path,
            branch: RosterText.trimmed(value["branch"]),
            repo: repo,
            subagentId: RosterText.trimmed(value["subagent_id"]),
            goal: RosterText.trimmed(value["goal"])
        )
    }
}

/// RPC wrapper for `session.worktrees` (returns `[]` cleanly on pre-v1.0.0 gateways returning `-32601`).
nonisolated enum SessionWorktreesAPI {
    static func fetch(client: any GatewayClient, sessionId: String, profile: String? = nil) async throws -> [SessionWorktree] {
        var params: [String: JSONValue] = ["session_id": .string(sessionId)]
        if let profile, !profile.isEmpty { params["profile"] = .string(profile) }
        do {
            let answer = try await client.call("session.worktrees", .object(params), timeout: .seconds(15))
            return (answer["worktrees"]?.array ?? []).compactMap(SessionWorktree.read)
        } catch let error as RPCError where error.code == -32601 {
            return []
        }
    }
}

/// [v1.0.0] Lightweight file change metadata returned by `GET /api/fs/stat`.
nonisolated struct FsStatResult: Sendable, Hashable {
    var path: String
    var size: Int
    var stamp: String
    var mtimeMs: Double?

    static func read(_ value: JSONValue) -> FsStatResult? {
        guard let path = RosterText.trimmed(value["path"]),
              let stamp = RosterText.trimmed(value["stamp"]) else { return nil }
        return FsStatResult(
            path: path,
            size: max(0, value["size"]?.int ?? 0),
            stamp: stamp,
            mtimeMs: value["mtimeMs"]?.double ?? value["mtime_ms"]?.double
        )
    }
}

/// [v1.0.0] Filesystem rename support advertised by `GET /api/status` (`fs_rename`, `fs_rename_pending`).
nonisolated struct FsRenameCapability: Sendable, Hashable {
    var supported: Bool
    var pending: Bool

    static let unsupported = FsRenameCapability(supported: false, pending: false)

    static func read(_ status: JSONValue) -> FsRenameCapability {
        FsRenameCapability(
            supported: status["fs_rename"]?.bool ?? false,
            pending: status["fs_rename_pending"]?.bool ?? false
        )
    }
}

/// [v1.0.0] Downloadable `.tar.gz` profile archive returned by `POST /api/profiles/{name}/export/download`.
nonisolated struct ProfileExportArchive: Sendable, Equatable {
    var filename: String
    var data: Data
}

nonisolated enum ProfileExportAPI {
    /// Streams a portable `.tar.gz` archive of `profileName` via `POST /api/profiles/{name}/export/download`.
    static func download(client: any GatewayClient, profileName: String, extraFiles: [String] = []) async throws -> ProfileExportArchive {
        var payload: [String: JSONValue] = [:]
        if !extraFiles.isEmpty { payload["extra_files"] = .array(extraFiles.map(JSONValue.string)) }
        let body = try JSONValue.object(payload).encoded()
        let encoded = HistoryRequest.encodePathSegment(profileName)
        let data = try await client.rest("POST", "/api/profiles/\(encoded)/export/download", query: [], body: body)
        let safeName = profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "profile" : profileName
        return ProfileExportArchive(filename: "\(safeName)-export.tar.gz", data: data)
    }
}
