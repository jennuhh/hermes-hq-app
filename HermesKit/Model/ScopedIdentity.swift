// [all-gateways] Composite identity keys, label disambiguation, and gateway display-order rules for showing
// bots, group chats, and sessions across multiple gateways at once without profile-name collisions (e.g., two
// gateways that each have a "default" profile). Pure, so it is unit-tested independently of UIKit/UserDefaults.

import Foundation

/// Identifies a bot on a specific saved gateway account.
nonisolated struct ScopedBotKey: Hashable, Sendable, Codable {
    static let separator: Character = "\u{1F}"

    let accountId: String
    let profile: String

    init(accountId: String, profile: String) {
        self.accountId = accountId
        self.profile = profile
    }

    var wireKey: String { "\(accountId)\(Self.separator)\(profile)" }

    init?(wireKey: String) {
        guard let split = wireKey.firstIndex(of: Self.separator) else { return nil }
        let accountId = String(wireKey[..<split])
        let profile = String(wireKey[wireKey.index(after: split)...])
        guard !accountId.isEmpty, !profile.isEmpty else { return nil }
        self.accountId = accountId
        self.profile = profile
    }
}

/// Identifies a group chat room on a specific saved gateway account.
nonisolated struct ScopedRoomKey: Hashable, Sendable, Codable {
    static let marker = "\u{1F}room:"

    let accountId: String
    let roomId: String

    init(accountId: String, roomId: String) {
        self.accountId = accountId
        self.roomId = roomId
    }

    var wireKey: String { "\(accountId)\(Self.marker)\(roomId)" }

    init?(wireKey: String) {
        guard let range = wireKey.range(of: Self.marker) else { return nil }
        let accountId = String(wireKey[..<range.lowerBound])
        let roomId = String(wireKey[range.upperBound...])
        guard !accountId.isEmpty, !roomId.isEmpty else { return nil }
        self.accountId = accountId
        self.roomId = roomId
    }
}

/// Identifies a stored session on a specific saved gateway account.
nonisolated struct ScopedSessionKey: Hashable, Sendable, Codable {
    static let marker = "\u{1F}session:"

    let accountId: String
    let sessionId: String

    init(accountId: String, sessionId: String) {
        self.accountId = accountId
        self.sessionId = sessionId
    }

    var wireKey: String { "\(accountId)\(Self.marker)\(sessionId)" }

    init?(wireKey: String) {
        guard let range = wireKey.range(of: Self.marker) else { return nil }
        let accountId = String(wireKey[..<range.lowerBound])
        let sessionId = String(wireKey[range.upperBound...])
        guard !accountId.isEmpty, !sessionId.isEmpty else { return nil }
        self.accountId = accountId
        self.sessionId = sessionId
    }
}

/// Pure formatting and ordering helpers shared by multi-gateway lists, menus, and pinned rows.
nonisolated enum GatewayDisambiguation {
    /// Qualifies a bot or chat label with its gateway name ("Name · Gateway") when multiple gateways are shown.
    static func label(name: String, gateway: String?, multipleGateways: Bool) -> String {
        guard multipleGateways, let trimmed = gateway?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return name
        }
        return "\(name) · \(trimmed)"
    }

    /// Resolves display order for `current` gateway ids using the user's `saved` order, preserving stability
    /// (clicking a gateway never jumps it to the top) and appending newly added gateways in their given order.
    static func mergedOrder(saved: [String], current: [String]) -> [String] {
        var currentSet = Set(current)
        var out: [String] = []
        out.reserveCapacity(current.count)
        for id in saved where currentSet.remove(id) != nil {
            out.append(id)
        }
        for id in current where currentSet.remove(id) != nil {
            out.append(id)
        }
        return out
    }

    /// Moves `id` up (`delta < 0`) or down (`delta > 0`) among `visible` gateways while preserving the stored
    /// positions of any non-visible gateways in `saved`.
    static func reordered(saved: [String], visible: [String], moving id: String, by delta: Int) -> [String] {
        guard delta != 0 else { return saved }
        var shown = mergedOrder(saved: saved, current: visible)
        guard let from = shown.firstIndex(of: id) else { return saved }
        let to = max(0, min(shown.count - 1, from + delta))
        guard to != from else { return saved }
        shown.remove(at: from)
        shown.insert(id, at: to)
        return splice(saved: saved, updatedVisible: shown)
    }

    /// Reorders `id` to the position of `targetId` among `visible` gateways (drag-and-drop).
    static func reordered(saved: [String], visible: [String], moving id: String, to targetId: String) -> [String] {
        guard id != targetId else { return saved }
        var shown = mergedOrder(saved: saved, current: visible)
        guard let from = shown.firstIndex(of: id), let to = shown.firstIndex(of: targetId) else { return saved }
        shown.remove(at: from)
        shown.insert(id, at: to)
        return splice(saved: saved, updatedVisible: shown)
    }

    /// Splices `updatedVisible` back into `saved` at the slots previously occupied by those ids, appending any
    /// newly visible ids so hidden/filtered gateways keep their relative spots.
    private static func splice(saved: [String], updatedVisible: [String]) -> [String] {
        let visibleSet = Set(updatedVisible)
        var base: [String] = []
        var seen = Set<String>()
        for id in saved where seen.insert(id).inserted { base.append(id) }
        for id in updatedVisible where seen.insert(id).inserted { base.append(id) }

        var nextIndex = 0
        return base.map { existing in
            guard visibleSet.contains(existing), nextIndex < updatedVisible.count else { return existing }
            defer { nextIndex += 1 }
            return updatedVisible[nextIndex]
        }
    }
}
