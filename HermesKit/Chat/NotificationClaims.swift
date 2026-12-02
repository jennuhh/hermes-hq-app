// [v0.23.6] Scoped claim ownership for `notification.show` / `notification.clear`.
// Mirrors upstream `NotificationClearPayload`:
// - `scope == "session"`: withdraws only the emitting session's claim for `key`, dismissing once no owner remains.
// - `scope == "account"` or absent (`nil`): withdraws every claim for `key` and dismisses immediately.

import Foundation

nonisolated enum NotificationClearScope: String, Sendable, Hashable {
    case session
    case account

    static func parse(_ raw: String?) -> NotificationClearScope? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else { return nil }
        return NotificationClearScope(rawValue: trimmed)
    }
}

nonisolated struct ActiveNotificationRecord: Sendable, Hashable {
    var key: String
    var id: String?
    var text: String
    var detail: String?
    var level: String?
    var owners: Set<String>
    var deliveredIds: Set<String>
}

nonisolated enum NotificationClearOutcome: Sendable, Equatable {
    /// Key was unknown or another session/account owner still claims it — keep visible.
    case kept(remainingOwners: Int)
    /// No owner remains (or account/global clear) — dismiss these notification identifiers.
    case cleared(deliveredIds: Set<String>)
}

/// Pure, thread-safe-friendly value store for scoped notification claim ownership.
nonisolated struct NotificationClaimStore: Sendable {
    static let accountOwner = "account"

    private(set) var active: [String: ActiveNotificationRecord] = [:]

    init() {}

    static func owner(for sessionId: String?) -> String {
        let trimmed = sessionId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? accountOwner : "session:\(trimmed)"
    }

    @discardableResult
    mutating func show(key: String, sessionId: String? = nil, id: String? = nil, text: String,
                       detail: String? = nil, level: String? = nil, deliveredId: String? = nil) -> ActiveNotificationRecord {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let ownerToken = Self.owner(for: sessionId)
        var record = active[cleanKey] ?? ActiveNotificationRecord(
            key: cleanKey, id: id, text: text, detail: detail, level: level, owners: [], deliveredIds: []
        )
        record.id = id ?? record.id
        record.text = text
        if let detail { record.detail = detail }
        if let level { record.level = level }
        record.owners.insert(ownerToken)
        if let deliveredId, !deliveredId.isEmpty { record.deliveredIds.insert(deliveredId) }
        active[cleanKey] = record
        return record
    }

    mutating func clear(key: String, sessionId: String? = nil, scope: NotificationClearScope?) -> NotificationClearOutcome {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var record = active[cleanKey] else { return .kept(remainingOwners: 0) }
        switch scope {
        case .session:
            let ownerToken = Self.owner(for: sessionId)
            record.owners.remove(ownerToken)
            if record.owners.isEmpty {
                active.removeValue(forKey: cleanKey)
                return .cleared(deliveredIds: record.deliveredIds)
            }
            active[cleanKey] = record
            return .kept(remainingOwners: record.owners.count)
        case .account, .none:
            active.removeValue(forKey: cleanKey)
            return .cleared(deliveredIds: record.deliveredIds)
        }
    }

    mutating func clearAll() -> Set<String> {
        let ids = active.values.reduce(into: Set<String>()) { $0.formUnion($1.deliveredIds) }
        active.removeAll()
        return ids
    }
}
