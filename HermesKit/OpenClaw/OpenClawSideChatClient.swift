// Stateful Side Chat (/btw, /side) client for OpenClaw sessions: answers questions about the active
// session and its workspace without interrupting the running agent or polluting chat.history.

import Foundation
import Observation

nonisolated struct OpenClawSideChatTurn: Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var question: String
    var quotedSelection: String?
    var answer: String?
    var isPending: Bool
    var isError: Bool
    var createdAt: Date

    init(id: String = UUID().uuidString, question: String, quotedSelection: String? = nil,
         answer: String? = nil, isPending: Bool = false, isError: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.question = question
        self.quotedSelection = quotedSelection
        self.answer = answer
        self.isPending = isPending
        self.isError = isError
        self.createdAt = createdAt
    }
}

@MainActor @Observable
final class OpenClawSideChatModel {
    static let maxRetainedTurns = 24

    @ObservationIgnored let client: any GatewayClient
    let sessionKey: String
    let sessionTitle: String

    var turns: [OpenClawSideChatTurn] = []
    var draft: String = ""
    var stagedQuote: String?
    var headlineDigest: String?
    var sending: Bool = false
    var loadingHistory: Bool = false
    var errorMessage: String?

    init(client: any GatewayClient, sessionKey: String, sessionTitle: String, headlineDigest: String? = nil) {
        self.client = client
        self.sessionKey = sessionKey
        self.sessionTitle = sessionTitle
        self.headlineDigest = headlineDigest
    }

    func loadHistory() async {
        loadingHistory = true
        defer { loadingHistory = false }
        guard let res = try? await client.call("sessions.sideChat.history", .object([
            "key": .string(sessionKey),
            "limit": .number(Double(Self.maxRetainedTurns)),
        ]), timeout: .seconds(12)) else {
            return
        }
        let rawTurns = res["turns"]?.array ?? res["messages"]?.array ?? []
        let parsed: [OpenClawSideChatTurn] = rawTurns.enumerated().compactMap { idx, raw in
            guard let q = RosterText.trimmed(raw["question"] ?? raw["prompt"]) else { return nil }
            let answer = RosterText.trimmed(raw["answer"] ?? raw["text"] ?? raw["reply"])
            let ts = OpenClawTranslation.unixSeconds(raw["createdAt"] ?? raw["ts"]).map { Date(timeIntervalSince1970: $0) } ?? Date()
            return OpenClawSideChatTurn(
                id: RosterText.trimmed(raw["id"]) ?? "hist-\(idx)-\(Int(ts.timeIntervalSince1970))",
                question: q,
                quotedSelection: RosterText.trimmed(raw["quote"]),
                answer: answer,
                isPending: false,
                isError: raw["isError"]?.bool ?? false,
                createdAt: ts
            )
        }
        if !parsed.isEmpty {
            turns = Array(parsed.suffix(Self.maxRetainedTurns))
        }
        if let digest = RosterText.trimmed(res["headline"] ?? res["digest"]) {
            headlineDigest = digest
        }
    }

    func stageSelection(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        stagedQuote = String(trimmed.prefix(2000))
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let short = String(trimmed.prefix(120))
            draft = "> \(short)\(trimmed.count > 120 ? "…" : "")\n\n"
        }
    }

    func ask(_ explicitQuestion: String? = nil) async {
        let raw = (explicitQuestion ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let quote = stagedQuote
        if explicitQuestion == nil { draft = "" }
        stagedQuote = nil
        errorMessage = nil

        let turnId = UUID().uuidString
        turns.append(OpenClawSideChatTurn(id: turnId, question: raw, quotedSelection: quote, isPending: true))
        trimTurns()
        await execute(turnId: turnId, question: raw, quote: quote)
    }

    func retry(turnId: String) async {
        guard let idx = turns.firstIndex(where: { $0.id == turnId }) else { return }
        let q = turns[idx].question
        let quote = turns[idx].quotedSelection
        turns[idx].isPending = true
        turns[idx].isError = false
        turns[idx].answer = nil
        await execute(turnId: turnId, question: q, quote: quote)
    }

    private var inFlightCount = 0

    func clear() async {
        let previousTurns = turns
        turns.removeAll()
        errorMessage = nil
        do {
            _ = try await client.call("sessions.sideChat.clear", .object([
                "key": .string(sessionKey),
            ]), timeout: .seconds(10))
        } catch {
            // Best-effort clear on older gateways that keep side chat client-local; surface real errors when turns existed.
            if !Self.isMethodUnavailable(error), !previousTurns.isEmpty {
                turns = previousTurns
                errorMessage = error.localizedDescription
            }
        }
    }

    private static func isMethodUnavailable(_ error: Error) -> Bool {
        if let rpc = error as? RPCError {
            return rpc.code == -32601 || rpc.message.localizedCaseInsensitiveContains("unknown method")
                || rpc.message.localizedCaseInsensitiveContains("not found")
        }
        return false
    }

    private func execute(turnId: String, question: String, quote: String?) async {
        inFlightCount += 1
        sending = true
        defer {
            inFlightCount = max(0, inFlightCount - 1)
            sending = inFlightCount > 0
        }

        var params: [String: JSONValue] = [
            "key": .string(sessionKey),
            "question": .string(question),
        ]
        if let quote, !quote.isEmpty {
            params["quote"] = .string(quote)
        }

        do {
            let res: JSONValue
            do {
                res = try await client.call("sessions.sideChat.ask", .object(params), timeout: .seconds(60))
            } catch where Self.isMethodUnavailable(error) {
                // Fallback for gateways exposing `chat.btw` instead of `sessions.sideChat.ask`.
                var fallback: [String: JSONValue] = [
                    "sessionKey": .string(sessionKey),
                    "question": .string(question),
                ]
                if let quote, !quote.isEmpty { fallback["quote"] = .string(quote) }
                res = try await client.call("chat.btw", .object(fallback), timeout: .seconds(60))
            }
            let text = RosterText.trimmed(res["answer"] ?? res["text"] ?? res["reply"] ?? res["output"])
                ?? "No answer returned."
            let isErr = res["isError"]?.bool ?? false
            updateTurn(id: turnId, answer: text, isPending: false, isError: isErr)
        } catch {
            updateTurn(id: turnId, answer: error.localizedDescription, isPending: false, isError: true)
        }
    }

    private func updateTurn(id: String, answer: String, isPending: Bool, isError: Bool) {
        guard let idx = turns.firstIndex(where: { $0.id == id }) else { return }
        turns[idx].answer = answer
        turns[idx].isPending = isPending
        turns[idx].isError = isError
    }

    private func trimTurns() {
        if turns.count > Self.maxRetainedTurns {
            turns = Array(turns.suffix(Self.maxRetainedTurns))
        }
    }
}
