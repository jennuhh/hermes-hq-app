// [v0.23.6] CanonicalPendingAdmission decoding & hidden-item filtering:
// decodes `display_kind` (`"hidden"` | nil), `automation`, `client` (`CanonicalClientLabel`), `steering`, `controls`,
// and hides `display_kind == "hidden"` from visible queued rows while preserving automation/client metadata.

import Foundation

nonisolated struct PendingAdmissionClient: Hashable, Sendable, Codable {
    var name: String
    var version: String?
    var kind: String?

    init(name: String, version: String? = nil, kind: String? = nil) {
        self.name = name; self.version = version; self.kind = kind
    }

    init?(_ json: JSONValue?) {
        guard let o = json?.object, let name = o["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        self.name = name
        self.version = o["version"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.kind = o["kind"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    var displayLabel: String {
        if let version, !version.isEmpty { return "\(name) \(version)" }
        return name
    }
}

nonisolated struct PendingAdmission: Identifiable, Hashable, Sendable, Codable {
    var admissionId: String
    var sequence: Int
    var status: String              // "queued" | "started" | "unknown" | "terminal"
    var outcome: String?
    var authorityEpoch: Int
    var executionGeneration: Int?
    var inputId: String
    var text: String
    var controls: [String]
    var steering: Bool
    var client: PendingAdmissionClient?
    var automation: Bool
    var displayKind: String?        // "hidden" | nil

    var id: String { admissionId }
    var isHidden: Bool { displayKind == "hidden" }
    var isQueued: Bool { status == "queued" }
    var canSteer: Bool { controls.contains("steer") }
    var canReplace: Bool { controls.contains("replace") }

    init(admissionId: String, sequence: Int = 0, status: String = "queued", outcome: String? = nil,
         authorityEpoch: Int = 0, executionGeneration: Int? = nil, inputId: String = "", text: String,
         controls: [String] = [], steering: Bool = false, client: PendingAdmissionClient? = nil,
         automation: Bool = false, displayKind: String? = nil) {
        self.admissionId = admissionId; self.sequence = sequence; self.status = status; self.outcome = outcome
        self.authorityEpoch = authorityEpoch; self.executionGeneration = executionGeneration
        self.inputId = inputId; self.text = text; self.controls = controls; self.steering = steering
        self.client = client; self.automation = automation; self.displayKind = displayKind
    }

    init?(_ json: JSONValue) {
        guard let admissionId = json["admission_id"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !admissionId.isEmpty else { return nil }
        self.admissionId = admissionId
        self.sequence = json["sequence"]?.int ?? 0
        self.status = json["status"]?.string ?? "queued"
        self.outcome = json["outcome"]?.string
        self.authorityEpoch = json["authority_epoch"]?.int ?? 0
        self.executionGeneration = json["execution_generation"]?.int
        self.inputId = json["input_id"]?.string ?? ""
        self.text = json["text"]?.string ?? ""
        self.controls = (json["controls"]?.array ?? []).compactMap(\.string)
        self.steering = json["steering"]?.bool ?? false
        self.client = PendingAdmissionClient(json["client"])
        self.automation = json["automation"]?.bool ?? false
        self.displayKind = json["display_kind"]?.string
    }
}

nonisolated enum PendingAdmissions {
    /// Parse `pending_admissions` array from `session.resume` / `session.info` / queue payloads.
    static func parse(_ json: JSONValue?) -> [PendingAdmission] {
        (json?.array ?? []).compactMap(PendingAdmission.init)
    }

    /// Filter out hidden (`display_kind == "hidden"`) and terminal rows for visible queue cards,
    /// preserving `automation` and `client` metadata on visible entries.
    static func visible(_ items: [PendingAdmission]) -> [PendingAdmission] {
        items.filter { !$0.isHidden && $0.status != "terminal" }
    }

    /// Convert visible admissions into `QueuedMessage` rows preserving `automation` and `client` labels.
    static func queuedMessages(from items: [PendingAdmission]) -> [QueuedMessage] {
        visible(items).map { item in
            QueuedMessage(
                id: item.admissionId,
                text: item.text,
                hidden: item.isHidden,
                display: nil,
                automation: item.automation,
                clientLabel: item.client?.displayLabel
            )
        }
    }
}
