// [v1.0.0] Startup `config.yaml` validation issues (`GET /api/config/issues?profile=...`).

import Foundation

/// One structured validation issue returned by `GET /api/config/issues`.
nonisolated struct ConfigIssue: Sendable, Hashable, Identifiable {
    var severity: String
    var message: String
    var hint: String?

    var id: String { "\(severity)|\(message)|\(hint ?? "")" }
    var isError: Bool { severity.lowercased() == "error" }
    var isWarning: Bool { severity.lowercased() == "warning" || severity.lowercased() == "warn" }

    static func read(_ value: JSONValue) -> ConfigIssue? {
        guard let message = RosterText.trimmed(value["message"]) else { return nil }
        return ConfigIssue(
            severity: RosterText.trimmed(value["severity"]) ?? "warning",
            message: message,
            hint: RosterText.trimmed(value["hint"])
        )
    }

    static func list(_ value: JSONValue) -> [ConfigIssue] {
        (value["issues"]?.array ?? []).compactMap(read)
    }
}
