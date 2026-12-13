import CryptoKit
import Foundation

/// Hermes replays api_content with the original row. Define the Auto tag once per
/// chat, then include only that tag on subsequent Auto prompts. Steer and Queue
/// never opt in. An in-flight redirect continues the original turn unmodified.
struct ConversationGuidance {
    private static let key = "hq.conversationGuidance.v2"
    private let receipt: String
    private let defaults: UserDefaults

    init(account: String, profile: String, session: String, defaults: UserDefaults = .standard) {
        let scope = "\(account.utf8.count):\(account)\(profile.utf8.count):\(profile)\(session)"
        receipt = Data(SHA256.hash(data: Data(scope.utf8))).base64EncodedString()
        self.defaults = defaults
    }

    /// The authority usually returns "queued" even in an idle chat. Only a matching start
    /// confirms the note. The event and RPC response can arrive in either order.
    struct Admissions {
        private var waiting: [(id: String, scope: ConversationGuidance)] = []
        private var starts: [String] = []

        mutating func submitted(_ scope: ConversationGuidance?, _ result: JSONValue) {
            guard let scope, result["voice_stopped"]?.bool != true, !scope.seen else { return }
            let status = result["status"]?.string
            if status == "started" || (status == nil && result["user_row_id"]?.positiveInt != nil) {
                scope.recordStart()
            } else if status == "queued", let id = result["admission_id"]?.nonEmptyString {
                if starts.contains(id) { scope.recordStart(); return }
                waiting.append((id, scope))
                if waiting.count > 32 { waiting.removeFirst() }
            }
        }

        mutating func started(_ id: String) {
            if let index = waiting.firstIndex(where: { $0.id == id }) {
                waiting.remove(at: index).scope.recordStart()
            } else if !starts.contains(id) {
                starts.append(id)
                if starts.count > 32 { starts.removeFirst() }
            }
        }
    }

    private var seen: Bool { (defaults.stringArray(forKey: Self.key) ?? []).contains(receipt) }

    private func recordStart() {
        var recent = defaults.stringArray(forKey: Self.key) ?? []
        guard !recent.contains(receipt) else { return }
        recent.append(receipt)
        defaults.set(Array(recent.suffix(512)), forKey: Self.key)
    }

    private static let note: String? = {
        guard let url = Bundle.main.url(forResource: "ConversationGuidance", withExtension: "txt") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }()

    func modelText(_ text: String) -> String? {
        guard let note = Self.note, !note.isEmpty else { return nil }
        let prefix = seen ? String(note.prefix(while: { !$0.isNewline })) : note
        guard text.utf8.count + 2 + prefix.utf8.count <= 1_000_000 else { return nil }
        let trimmed = ChatText.trimmed(text)
        guard !trimmed.isEmpty, !SteerRule.isSlashCommand(trimmed),
              !VoiceChatRecord.isRecord(trimmed), !CardWire.isAnswer(text) else { return nil }
        return prefix + "\n\n" + text
    }
}

extension LiveChatSession {
    /// Apply only at prompt admission, including an Auto send which missed the live turn.
    func applyAutoGuidance(to params: inout [String: JSONValue], text: String) -> ConversationGuidance? {
        guard params["api_text"] == nil, params["surface"] == nil, queueHoldSupported,
              ModelMutation.isAuthority(client), !account.isOpenClaw, let storedSessionId else { return nil }
        let scope = ConversationGuidance(account: account.id, profile: profile, session: storedSessionId)
        guard let modelText = scope.modelText(text) else { return nil }
        params["api_text"] = .string(modelText)
        return scope
    }
}
