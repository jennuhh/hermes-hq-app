import Foundation

// [waiting-cards] A card the bot left waiting on you (a draft to send, an ask, an order to pay). The card tools answer at
// once and tell the bot to end its reply, so the turn finishes and no request stays open: without this, a chat that
// waits on your tap looked done from the Bots row and the Sessions list. Read from the chat's newest reply only; the
// centre folds it into the chat's needs-input (`ServerRequestCenter.noteWaitingCard`).

nonisolated enum WaitingCards {
    /// An order card older than this no longer counts as waiting (a basket that old is not still held for you).
    static let orderWindow: TimeInterval = 24 * 60 * 60

    /// "Draft waiting for you", "Question waiting for you" or "Order waiting for you" when the newest reply holds such a
    /// card and nothing answered it since; nil once you answered it, wrote to the bot yourself, or nothing waits.
    static func detail(in messages: [ChatMessage], now: Date = Date()) -> String? {
        guard let at = messages.lastIndex(where: { $0.role == .assistant }) else { return nil }
        let later = Array(messages[(at + 1)...])
        // A turn of yours after it: you moved on (or are answering in words), so nothing waits on a tap.
        guard !later.contains(where: DraftCards.isNormalHumanTurn) else { return nil }
        let reply = messages[at]
        var drafts: [String: DraftCards.Answer]?
        var asks: [String: AskCards.Answer]?
        var orders: [String: ShoppingCards.OrderAnswer]?
        for part in reply.parts {
            guard case .tool(let call) = part else { continue }
            switch call.name {
            case DraftCards.tool:
                guard DraftCards.draft(call) != nil else { continue }
                if drafts == nil { drafts = DraftCards.answersByRow([reply] + later) }
                if drafts?[DraftCards.rowId(messageId: reply.id, callId: call.id)] == nil { return "Draft waiting for you" }
            case AskCards.tool:
                guard let ask = AskCards.parse(call) else { continue }
                if asks == nil { asks = AskCards.answers(later) }
                if asks?[ask.id] == nil { return "Question waiting for you" }
            case ShoppingCards.orderTool:
                guard let order = ShoppingCards.order(call) else { continue }
                if let when = reply.timestamp, now.timeIntervalSince(when) >= orderWindow { continue }
                if orders == nil { orders = ShoppingCards.answers(later).orders }
                if orders?[order.id] == nil { return "Order waiting for you" }
            default:
                continue
            }
        }
        return nil
    }
}
