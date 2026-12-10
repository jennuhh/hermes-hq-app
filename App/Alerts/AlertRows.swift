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

    /// [alerts] "Show Original": the text part a card was read from draws as the bot's plain bubble again (this
    /// session only). Every guess at plain text needs this way back.
    static func originalKey(messageId: String, partIndex: Int) -> String { "\(messageId)|orig|\(partIndex)" }

    /// The key for a card read from plain text (row suffix `t3`, or `t3_1` in a digest); nil for tool and plugin cards.
    static func originalKey(rowId: String, messageId: String) -> String? {
        let lead = MessageAlertCards.rowId(messageId: messageId, suffix: "t")
        guard rowId.hasPrefix(lead) else { return nil }
        let rest = rowId.dropFirst(lead.count).split(separator: "_", omittingEmptySubsequences: false)
        guard (1...2).contains(rest.count), rest.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let part = Int(rest[0]) else { return nil }
        return originalKey(messageId: messageId, partIndex: part)
    }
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

    private static let relativeWhenRx = TRx(
        #"(\bago\b|just now|\bin \d+\s*(m|min|mins|minutes|h|hr|hours?)\b|starts in)"#, .caseInsensitive
    )

    /// [alerts] A relative `when` ("5m ago", "in 10 min") is stale once the message is over an hour old, so the card
    /// shows the message's own time instead ("Tue 9:14 AM"). A clock time or a date stays as the bot wrote it.
    static func shownWhen(_ when: String, sent: Date, now: Date = Date()) -> String {
        guard now.timeIntervalSince(sent) > 3600, relativeWhenRx.test(when) else { return when }
        return sentFormatter.string(from: sent)
    }

    private static let sentFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.setLocalizedDateFormatFromTemplate("EEEjmm")
        return f
    }()
}

nonisolated extension PromptRows {
    /// Builds a rich alert row for a `notify_message` / `slack_notification` tool call.
    static func alertRow(_ call: ToolCall, message: ChatMessage, input: ChatRowBuilder.Input) -> ChatRow? {
        guard let alert = MessageAlertCards.parse(call) else { return nil }
        return alertRow(alert, rowId: MessageAlertCards.rowId(messageId: message.id, suffix: call.id),
                        messageId: message.id, sent: message.timestamp, input: input)
    }

    /// Builds a rich alert row for any parsed `MessageAlertCards.Alert` (tool call, plain-text extraction, cron, or plugin card).
    /// `sent` is the message's own time, for a relative `when` that has gone stale.
    static func alertRow(_ alert: MessageAlertCards.Alert, rowId: String, messageId: String, sent: Date? = nil,
                         input: ChatRowBuilder.Input) -> ChatRow {
        var alert = alert
        if let sent { alert.when = MessageAlertCardRow.shownWhen(alert.when, sent: sent, now: input.now) }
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
