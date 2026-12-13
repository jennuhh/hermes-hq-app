// Stateful Side Chat (/btw, /side) client for OpenClaw sessions backed by OpenClaw 2026.10.2
// `sessions.companion.state`, `sessions.companion.ask`, and `sessions.companion.reset`.
// Answers questions about the active session and workspace without interrupting the running agent
// or polluting chat.history.

import Foundation
import Observation

nonisolated struct OpenClawSideChatTurn: Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var question: String
    var quotedSelection: String?
    var answer: String?
    var isPending: Bool
    var isError: Bool
    var isBusyRetryable: Bool
    var createdAt: Date

    init(id: String = UUID().uuidString, question: String, quotedSelection: String? = nil,
         answer: String? = nil, isPending: Bool = false, isError: Bool = false,
         isBusyRetryable: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.question = question
        self.quotedSelection = quotedSelection
        self.answer = answer
        self.isPending = isPending
        self.isError = isError
        self.isBusyRetryable = isBusyRetryable
        self.createdAt = createdAt
    }
}

@MainActor @Observable
final class OpenClawSideChatModel {
    static let maxRetainedTurns = 24
    static let maxQuestionUTF16 = 400
    static let maxSelectionContextUTF16 = 16_000

    @ObservationIgnored let client: any GatewayClient
    let sessionKey: String
    var sessionTitle: String
    let agentId: String?

    var turns: [OpenClawSideChatTurn] = []
    var draft: String = ""
    var stagedQuote: String?
    var headlineDigest: String?
    var sending: Bool = false
    var loadingHistory: Bool = false
    private(set) var clearing = false
    var errorMessage: String?

    var busy: Bool { sending || loadingHistory || clearing }

    var canClear: Bool {
        guard let info = client.openClawHandshakeInfo else { return true }
        return info.supportsMethod("sessions.companion.reset") && info.hasScope("operator.write")
    }

    var unavailableReason: String? {
        if sessionKey.isEmpty { return "Start this chat before asking a side question." }
        if client.openClawHandshakeInfo?.supportsMethod("sessions.companion.ask") == false {
            return "This gateway doesn’t support Side Chat."
        }
        if client.openClawHandshakeInfo?.hasScope("operator.read") == false {
            return "Your account doesn’t have permission to use Side Chat."
        }
        return nil
    }

    init(client: any GatewayClient, sessionKey: String, sessionTitle: String,
         headlineDigest: String? = nil, agentId: String? = nil) {
        self.client = client
        self.sessionKey = sessionKey
        self.sessionTitle = sessionTitle
        self.headlineDigest = headlineDigest
        self.agentId = agentId
    }

    var trimmedDraftUTF16Count: Int {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
    }

    var isDraftOverLimit: Bool {
        trimmedDraftUTF16Count > Self.maxQuestionUTF16
    }

    var canSendDraft: Bool {
        let count = trimmedDraftUTF16Count
        return !busy && unavailableReason == nil && count >= 1 && count <= Self.maxQuestionUTF16
    }

    /// The slash command and the sheet share one presentation. Fetch history first so a late
    /// snapshot cannot replace the question or answer that opened the sheet.
    func open(question: String?) async {
        await loadHistory()
        guard let question = question?.trimmingCharacters(in: .whitespacesAndNewlines), !question.isEmpty else { return }
        if busy || unavailableReason != nil || question.utf16.count > Self.maxQuestionUTF16 {
            draft = draft.isEmpty ? question : draft + "\n" + question
            return
        }
        await ask(question)
    }

    func loadHistory() async {
        guard !busy, unavailableReason == nil, client.openClawHandshakeInfo?.supportsMethod("sessions.companion.state") != false else { return }
        loadingHistory = true
        errorMessage = nil
        defer { loadingHistory = false }
        var params: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        do {
            let res = try await client.openClawNativeRequest("sessions.companion.state", params: .object(params), timeout: .seconds(15))
            guard !Task.isCancelled, let rawExchanges = res["exchanges"]?.array else { return }
            var previous = turns
            let parsed: [OpenClawSideChatTurn] = rawExchanges.suffix(Self.maxRetainedTurns).compactMap { raw in
                guard let q = RosterText.trimmed(raw["question"]), let answer = RosterText.trimmed(raw["answer"]) else { return nil }
                let ts = OpenClawTranslation.unixSeconds(raw["ts"] ?? raw["answeredAtMs"] ?? raw["createdAtMs"]).map { Date(timeIntervalSince1970: $0) } ?? Date()
                // The server retains only question, answer and timestamp. Reuse a matching
                // local turn to keep the selection visible across sheet presentations.
                if let idx = previous.firstIndex(where: { !$0.isError && $0.createdAt == ts && $0.question == q && $0.answer == answer }) {
                    return previous.remove(at: idx)
                }
                return OpenClawSideChatTurn(
                    question: q,
                    quotedSelection: nil,
                    answer: answer,
                    isPending: false,
                    isError: false,
                    createdAt: ts
                )
            }
            // Failed questions never reach state. Keep their Retry actions on a refresh.
            turns = Array((parsed + turns.filter(\.isError)).suffix(Self.maxRetainedTurns))
        } catch {
            if !Task.isCancelled && !OpenClawErrors.isUnknownMethod(error) {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    /// Stages highlighted text as `selectionContext` (up to 16,000 UTF-16 code units) without inflating the
    /// 400-character `question` draft.
    func stageSelection(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stagedQuote = Self.truncateUTF16(trimmed, maxCodeUnits: Self.maxSelectionContextUTF16)
    }

    func ask(_ explicitQuestion: String? = nil) async {
        guard !busy, unavailableReason == nil else { return }
        let raw = (explicitQuestion ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if raw.utf16.count > Self.maxQuestionUTF16 {
            errorMessage = "Side chat questions must be \(Self.maxQuestionUTF16) characters or fewer."
            return
        }
        let quote = stagedQuote.map { Self.truncateUTF16($0.trimmingCharacters(in: .whitespacesAndNewlines), maxCodeUnits: Self.maxSelectionContextUTF16) }
            .flatMap { $0.isEmpty ? nil : $0 }
        if explicitQuestion == nil { draft = "" }
        stagedQuote = nil
        errorMessage = nil

        let turnId = UUID().uuidString
        turns.append(OpenClawSideChatTurn(id: turnId, question: raw, quotedSelection: quote, isPending: true))
        trimTurns()
        await execute(turnId: turnId, question: raw, quote: quote)
    }

    func retry(turnId: String) async {
        guard !busy, unavailableReason == nil, let idx = turns.firstIndex(where: { $0.id == turnId && $0.isError }) else { return }
        let q = turns[idx].question
        let quote = turns[idx].quotedSelection
        turns[idx].isPending = true
        turns[idx].isError = false
        turns[idx].isBusyRetryable = false
        turns[idx].answer = nil
        errorMessage = nil
        await execute(turnId: turnId, question: q, quote: quote)
    }

    func clear() async {
        guard !busy, !turns.isEmpty, canClear else { return }
        clearing = true
        defer { clearing = false }
        errorMessage = nil
        var params: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        do {
            let result = try await client.openClawNativeRequest("sessions.companion.reset", params: .object(params), timeout: .seconds(15))
            guard result["ok"]?.bool == true else {
                errorMessage = "The gateway couldn’t clear this side chat."
                return
            }
            turns.removeAll()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func execute(turnId: String, question: String, quote: String?) async {
        sending = true
        defer { sending = false }

        var params: [String: JSONValue] = [
            "sessionKey": .string(sessionKey),
            "question": .string(question),
        ]
        if let agentId, !agentId.isEmpty {
            params["agentId"] = .string(agentId)
        }
        if let quote, !quote.isEmpty {
            params["selectionContext"] = .string(quote)
        }

        do {
            let res = try await client.openClawNativeRequest("sessions.companion.ask", params: .object(params), timeout: .seconds(60))
            guard let text = RosterText.trimmed(res["answer"]) else {
                updateTurn(id: turnId, answer: "The gateway returned an empty answer.", isPending: false, isError: true, isBusyRetryable: false, createdAt: nil)
                return
            }
            let ts = OpenClawTranslation.unixSeconds(res["ts"]).map { Date(timeIntervalSince1970: $0) }
            updateTurn(id: turnId, answer: text, isPending: false, isError: false, isBusyRetryable: false, createdAt: ts)
        } catch {
            let detail = OpenClawErrors.detailCode(for: error)?.uppercased() ?? ""
            let isBusy = detail == "SESSION_COMPANION_BUSY"
            let msg = isBusy
                ? "Companion is busy answering another request. Tap Retry in a moment."
                : OpenClawErrors.message(for: error)
            updateTurn(id: turnId, answer: msg, isPending: false, isError: true, isBusyRetryable: isBusy, createdAt: nil)
        }
    }

    private func updateTurn(id: String, answer: String, isPending: Bool, isError: Bool, isBusyRetryable: Bool, createdAt: Date?) {
        guard let idx = turns.firstIndex(where: { $0.id == id }) else { return }
        turns[idx].answer = answer
        turns[idx].isPending = isPending
        turns[idx].isError = isError
        turns[idx].isBusyRetryable = isBusyRetryable
        if let createdAt { turns[idx].createdAt = createdAt }
    }

    private func trimTurns() {
        if turns.count > Self.maxRetainedTurns {
            turns = Array(turns.suffix(Self.maxRetainedTurns))
        }
    }

    nonisolated static func truncateUTF16(_ value: String, maxCodeUnits: Int) -> String {
        guard value.utf16.count > maxCodeUnits else { return value }
        var count = 0
        var end = value.startIndex
        for idx in value.indices {
            let step = value[idx].utf16.count
            if count + step > maxCodeUnits { break }
            count += step
            end = value.index(after: idx)
        }
        return String(value[..<end])
    }
}
