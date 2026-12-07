import UIKit

// [alerts] The chat's row for an incoming Slack / external channel notification card (HermesKit/Alerts/MessageAlertCards.swift):
// a pure value, built and measured off the main thread like ask and draft cards (App/Asks/AskRows.swift).
// Drawing lives in MessageAlertCardView.swift; chat screen handling in ChatViewController+Alerts.swift.

/// What the chat screen hands `ChatRowBuilder.Input.alerts`.
nonisolated struct MessageAlertRowsInput: Sendable, Equatable {
    /// Positional alert `rowId` -> latest quick reply + delivery state (`MessageAlertCards.repliesByRow`).
    var rowReplies: [String: MessageAlertCards.RowReply]? = nil
    /// The alert (`rowId` or `alert.id`) whose Reply strip is currently open over the composer.
    var replying: String? = nil

    static func bodyExpandKey(_ rowId: String) -> String { "\(rowId)|body" }
}

/// One incoming Slack / external channel notification card row.
nonisolated struct MessageAlertCardRow: Sendable, Hashable {
    var alert: MessageAlertCards.Alert
    var rowId: String
    var messageId: String
    /// Your latest quick reply to this card, if any.
    var reply: MessageAlertCards.RowReply? = nil
    /// The composer's Reply strip is currently open for this card.
    var replying: Bool = false
    /// Long message body is expanded ("More" / "Show less").
    var bodyExpanded: Bool = false

    var hasReplied: Bool {
        guard let reply else { return false }
        return reply.delivery != .failed
    }
}

nonisolated extension PromptRows {
    /// Builds a rich alert row for a `notify_message` / `slack_notification` tool call.
    static func alertRow(_ call: ToolCall, message: ChatMessage, input: ChatRowBuilder.Input) -> ChatRow? {
        guard let alert = MessageAlertCards.parse(call) else { return nil }
        return alertRow(alert, rowId: MessageAlertCards.rowId(messageId: message.id, suffix: call.id),
                        messageId: message.id, input: input)
    }

    /// Builds a rich alert row for any parsed `MessageAlertCards.Alert` (tool call, plain-text extraction, cron, or plugin card).
    static func alertRow(_ alert: MessageAlertCards.Alert, rowId: String, messageId: String,
                         input: ChatRowBuilder.Input) -> ChatRow {
        let resolved: MessageAlertCards.RowReply? = {
            if let byRow = input.alerts.rowReplies { return byRow[rowId] }
            return MessageAlertCards.repliesByRow(input.messages)[rowId]
        }()
        let isReplying = input.alerts.replying == rowId || input.alerts.replying == alert.id
        let card = MessageAlertCardRow(
            alert: alert,
            rowId: rowId,
            messageId: messageId,
            reply: resolved,
            replying: isReplying,
            bodyExpanded: input.expanded.contains(MessageAlertRowsInput.bodyExpandKey(rowId))
        )
        return row(id: rowId, messageId: messageId, kind: .alert(card), scope: input.scope)
    }
}
