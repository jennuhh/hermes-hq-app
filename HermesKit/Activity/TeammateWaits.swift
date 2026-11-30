// Waiting on teammates (Hermes 0.23.3+, `bot_delivery.list`, `apps/desktop/src/plugins/hermes-bots/teammate-waits.tsx`):
// read-only strip above a bot's Bot Chat composer listing every `message_agent` delivery from that bot that has not
// settled yet. Never resends automatically; `unknown_outcome` tells the user to open the teammate's chat first.

import Foundation

nonisolated enum BotDeliveryState: String, Sendable, Equatable, Codable {
    case queued
    case claimed
    case working
    case waitingOnYou = "waiting_on_you"
    case failed
}

nonisolated struct BotDeliveryRow: Sendable, Equatable, Identifiable {
    var deliveryId: String
    var target: String
    var targetHandle: String
    var state: BotDeliveryState
    /// Receipt's last write time (epoch seconds).
    var since: Double
    var preview: String
    /// Set for `.waitingOnYou` (e.g. `"clarify"` or `"approval"`).
    var waitingOn: String?
    /// Typed failure code for `.failed` (e.g. `"unknown_outcome"`, `"runtime_offline"`).
    var reason: String?
    var error: String?

    /// Receipts untouched for 24 h are treated as stale/abandoned (matching the gateway's 24 h failure window) so
    /// orphaned `claimed` / `queued` files from older runs never pin the Activity shelf or spin forever.
    static let staleAfterSeconds: Double = 24 * 3600

    var id: String { deliveryId }
    var isWaitingOnYou: Bool { state == .waitingOnYou }
    var isCancelled: Bool { state == .failed && reason == "cancelled" }
    var isFailed: Bool { state == .failed && !isCancelled }
    var isUnknownOutcome: Bool { state == .failed && reason == "unknown_outcome" }
    /// Waiting on your answer/approval or a real failure (user-cancelled runs do not scream attention).
    var needsAttention: Bool { isWaitingOnYou || isFailed }
    var isActive: Bool { state == .queued || state == .claimed || state == .working }
    /// Only `.working` has an active running turn on the teammate; `.queued` and `.claimed` should not spin the pill.
    var isWorking: Bool { state == .working }

    func isStale(now: Double) -> Bool {
        since > 0 && (now - since) >= Self.staleAfterSeconds
    }

    init(deliveryId: String, target: String, targetHandle: String, state: BotDeliveryState, since: Double,
         preview: String, waitingOn: String? = nil, reason: String? = nil, error: String? = nil) {
        self.deliveryId = deliveryId
        self.target = target
        self.targetHandle = targetHandle
        self.state = state
        self.since = since
        self.preview = preview
        self.waitingOn = waitingOn
        self.reason = reason
        self.error = error
    }

    init?(json: JSONValue) {
        guard let deliveryId = json["delivery_id"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !deliveryId.isEmpty,
              let target = json["target"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !target.isEmpty,
              let rawState = json["state"]?.string,
              let state = BotDeliveryState(rawValue: rawState) else { return nil }
        let handle = json["target_handle"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let since = json["since"]?.double ?? 0
        let preview = json["preview"]?.string ?? ""
        self.init(
            deliveryId: deliveryId,
            target: target,
            targetHandle: handle.isEmpty ? target : handle,
            state: state,
            since: since.isFinite ? since : 0,
            preview: preview,
            waitingOn: json["waiting_on"]?.string,
            reason: json["reason"]?.string,
            error: json["error"]?.string
        )
    }

    /// Plain words for a failed row's typed reason (`teammate-waits.tsx::failureReasonText`).
    var failureReasonText: String {
        if let reason, reason != "unknown", let words = Self.reasonWords[reason] {
            return words
        }
        let trimmed = error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unknown error" : trimmed
    }

    var statusLine: String {
        switch state {
        case .queued:
            return "Queued"
        case .claimed:
            return "Picked up"
        case .working:
            return "Working"
        case .waitingOnYou:
            return waitingOn == "clarify"
                ? "Waiting on you — answer question"
                : "Waiting on you — approve or deny"
        case .failed:
            if isCancelled { return "Cancelled" }
            return isUnknownOutcome ? "Outcome unknown" : "Failed: \(failureReasonText)"
        }
    }

    static func fallbackDisplayName(for target: String) -> String {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "default" { return "Hermes" }
        return RosterRules.titleCase(trimmed)
    }

    static let neverResentNotice = "Items here are never resent automatically. Outcome unknown means the teammate may already have acted — open its chat before asking again."

    static let reasonWords: [String: String] = [
        "provider_auth_or_access": "Model provider rejected the key",
        "provider_quota_limit": "Provider is out of credits",
        "provider_rate_limit": "Provider rate limit",
        "provider_server_error": "Provider couldn’t be reached",
        "missing_config": "No model configured",
        "model_unavailable": "Model unavailable",
        "context_overflow": "Context limit reached",
        "runtime_offline": "Teammate offline",
        "queued_expired": "Never picked up",
        "delivery_timeout": "Timed out",
        "agent_blocked": "Blocked",
        "cancelled": "Cancelled",
        "unknown_outcome": "Outcome unknown",
    ]

    /// Compact elapsed age ("<1m", "5m", "2h", "3d").
    static func compactAge(since: Double, now: Double) -> String {
        guard since > 0, now >= since else { return "<1m" }
        let seconds = Int(now - since)
        if seconds < 60 { return "<1m" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 48 { return "\(hours)h" }
        return "\(hours / 24)d"
    }
}

/// Truthful summary of visible teammate deliveries for the Activity shelf pill and overview row.
/// Distinguishes `waiting_on_you` ("Teammate needs you"), real failures ("Teammate failed"),
/// cancelled runs ("Teammate cancelled"), and active work so failed/cancelled deliveries never
/// falsely claim a teammate is waiting on your answer.
nonisolated struct TeammateWaitsSummary: Sendable, Equatable {
    let total: Int
    let waitingCount: Int
    let failedCount: Int
    let cancelledCount: Int
    let workingCount: Int

    init(_ rows: [BotDeliveryRow]) {
        total = rows.count
        waitingCount = rows.filter(\.isWaitingOnYou).count
        failedCount = rows.filter(\.isFailed).count
        cancelledCount = rows.filter(\.isCancelled).count
        workingCount = rows.filter(\.isWorking).count
    }

    var needsAttention: Bool { waitingCount > 0 || failedCount > 0 }
    var isWorking: Bool { workingCount > 0 }

    var pillWords: String {
        if waitingCount > 0 {
            return waitingCount == 1 ? "Teammate needs you" : "\(waitingCount) teammates need you"
        }
        if failedCount > 0 {
            return failedCount == 1 ? "Teammate failed" : "\(failedCount) teammates failed"
        }
        if cancelledCount == total && total > 0 {
            return total == 1 ? "Teammate cancelled" : "\(total) teammates cancelled"
        }
        return "\(total) \(total == 1 ? "teammate" : "teammates")"
    }

    var overviewValue: String {
        if waitingCount > 0 {
            return waitingCount == 1 ? "1 needs you" : "\(waitingCount) need you"
        }
        if failedCount > 0 {
            return "\(failedCount) failed"
        }
        if cancelledCount == total && total > 0 {
            return "\(total) cancelled"
        }
        if workingCount > 0 {
            return "\(workingCount) working"
        }
        return "\(total) waiting"
    }

    var accessibilityWords: String {
        if waitingCount > 0 || failedCount > 0 || (cancelledCount == total && total > 0) {
            return pillWords
        }
        return "Waiting on \(total) \(total == 1 ? "teammate" : "teammates")"
    }
}

/// Persisted dismissed delivery IDs (keyed by delivery ID with its dismissed state and timestamp so trimming keeps
/// the newest 256). Dismissing a `queued` / `claimed` / `working` row hides it immediately while still allowing the
/// delivery to resurface if it later transitions to `waiting_on_you` or `failed`.
@MainActor final class TeammateWaitsStore {
    static let shared = TeammateWaitsStore()
    private static let legacyKey = "hermes.teammate-waits.dismissed"
    private static let stateKey = "hermes.teammate-waits.dismissed.v2"

    private struct Record {
        var state: String
        var at: Double
    }

    private let defaults: UserDefaults
    private var records: [String: Record]
    var dismissed: Set<String> { Set(records.keys) }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var loaded: [String: Record] = [:]
        if let raw = defaults.dictionary(forKey: Self.stateKey) as? [String: [String: Any]] {
            for (id, entry) in raw where !id.isEmpty {
                if let state = entry["state"] as? String, !state.isEmpty {
                    let at = (entry["at"] as? Double) ?? 0
                    loaded[id] = Record(state: state, at: at)
                }
            }
        }
        // Migrate legacy failure-only dismissals cleanly so previously dismissed failures stay hidden.
        if let dict = defaults.dictionary(forKey: Self.legacyKey) as? [String: Double] {
            for (id, at) in dict where !id.isEmpty && loaded[id] == nil {
                loaded[id] = Record(state: BotDeliveryState.failed.rawValue, at: at)
            }
        } else if let legacy = defaults.stringArray(forKey: Self.legacyKey) {
            let now = Date().timeIntervalSince1970
            for (idx, id) in legacy.enumerated() where !id.isEmpty && loaded[id] == nil {
                loaded[id] = Record(state: BotDeliveryState.failed.rawValue, at: now - Double(legacy.count - idx))
            }
        }
        self.records = loaded
    }

    func dismiss(_ deliveryId: String, state: BotDeliveryState = .failed, now: Double = Date().timeIntervalSince1970) {
        guard !deliveryId.isEmpty else { return }
        if records[deliveryId]?.state == state.rawValue { return }
        records[deliveryId] = Record(state: state.rawValue, at: now)
        trimAndSave()
    }

    func dismissAll(_ rows: [BotDeliveryRow], now: Double = Date().timeIntervalSince1970) {
        var changed = false
        for row in rows where !row.deliveryId.isEmpty {
            if records[row.deliveryId]?.state != row.state.rawValue {
                records[row.deliveryId] = Record(state: row.state.rawValue, at: now)
                changed = true
            }
        }
        if changed { trimAndSave() }
    }

    func isDismissed(_ row: BotDeliveryRow) -> Bool {
        records[row.deliveryId]?.state == row.state.rawValue
    }

    /// Filters out stale (>24 h without a receipt write) and user-dismissed rows.
    /// A row dismissed while `queued` / `claimed` / `working` still resurfaces if its state later changes.
    func visible(_ rows: [BotDeliveryRow], now: Double = Date().timeIntervalSince1970) -> [BotDeliveryRow] {
        rows.filter { !$0.isStale(now: now) && !isDismissed($0) }
    }

    private func trimAndSave() {
        if records.count > 256 {
            let newest = records.sorted { $0.value.at > $1.value.at }.prefix(256)
            records = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        let encoded = records.mapValues { ["state": $0.state, "at": $0.at] as [String: Any] }
        defaults.set(encoded, forKey: Self.stateKey)
    }
}

nonisolated enum TeammateWaitsAPI {
    /// Result of polling `bot_delivery.list` for a sender bot profile.
    enum Outcome: Sendable, Equatable {
        case rows([BotDeliveryRow])
        /// The gateway does not implement `bot_delivery.list` (`-32601`): stop polling this session.
        case unsupported
    }

    static func list(client: any GatewayClient, profile: String?) async throws -> Outcome {
        let trimmed = profile?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let params: JSONValue = trimmed.isEmpty ? .object([:]) : .object(["profile": .string(trimmed)])
        do {
            let result = try await client.call("bot_delivery.list", params, timeout: .seconds(10))
            let rows = (result["deliveries"]?.array ?? []).compactMap(BotDeliveryRow.init(json:))
            return .rows(rows)
        } catch let error as RPCError where error.code == -32601 {
            return .unsupported
        }
    }
}
