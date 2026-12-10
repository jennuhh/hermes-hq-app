import UIKit

// [alerts] The chat screen's side of a rich incoming Slack / channel notification card:
// - Quick Reply opens a composer banner ("Replying to Dana Reyes in #launch · Slack"), sends a structured reply message
//   into the chat so the bot can reply or draft the response, and keeps scroll position calm when replying above the fold.
// - Open in Slack opens the verified HTTPS permalink via LinkOpener.
// - Show Thread opens the earlier conversation messages in a native sheet (matching DraftThreadSheet).

@MainActor final class AlertReplying {
    static let shared = AlertReplying()
    /// "<chat scope>|<rowId>".
    private(set) var current: String?

    func rowsInput(_ messages: [ChatMessage], queued: [String] = [], scope: String) -> MessageAlertRowsInput {
        var input = MessageAlertRowsInput(
            rowReplies: MessageAlertCards.repliesByRow(messages, queued: queued)
        )
        let lead = scope + "|"
        if let current, current.hasPrefix(lead) {
            input.replying = String(current.dropFirst(lead.count))
        }
        return input
    }

    func set(_ rowId: String?, scope: String) {
        current = rowId.map { scope + "|" + $0 }
    }

    func activeRowId(in scope: String) -> String? {
        let lead = scope + "|"
        guard let current, current.hasPrefix(lead) else { return nil }
        return String(current.dropFirst(lead.count))
    }
}

extension ChatViewController {
    var alertQueuedTexts: [String] {
        (session as? LiveChatSession)?.queuedMessages.map(\.text).filter { $0.hasPrefix(MessageAlertCards.markLead) } ?? []
    }

    /// Rebuilds any alert cards whose reply status changed externally (queued -> sent, failed, another device).
    func alertMessagesToRebuild() -> [String] {
        let messages = session.messages
        let now = MessageAlertCards.repliesByRow(messages, queued: alertQueuedTexts)
        guard now != alertRepliesShown else { return [] }
        let changed = Set(now.keys).union(alertRepliesShown.keys).filter { now[$0] != alertRepliesShown[$0] }
        alertRepliesShown = now
        return messages.filter { m in
            MessageAlertCards.alerts(in: m).contains { changed.contains($0.rowId) }
        }.map(\.id)
    }

    // MARK: ChatPromptCellHandling

    func alertCardToggle(rowId: String, key: String) {
        toggleExpandedKey(key, forRowId: rowId)
    }

    func alertCardOpen(_ card: MessageAlertCardRow) {
        guard let url = card.alert.link?.url else { return }
        AppLog.trace("alerts", "alert \(AppLog.tag(card.alert.id)) link opened \(logTag)")
        LinkOpener.open(url, from: self)
    }

    func alertCardThread(_ card: MessageAlertCardRow) {
        let a = card.alert
        guard !a.thread.isEmpty else { return }
        var blocks = a.thread.map {
            ChatBlocksViewController.Block(
                label: [$0.from, $0.when].filter { !$0.isEmpty }.joined(separator: " · "),
                text: $0.text,
                mono: false
            )
        }
        // [alerts] The message the card is about ends the sheet, so the thread reads through to it.
        if !a.body.isEmpty {
            blocks.append(ChatBlocksViewController.Block(
                label: [a.from.isEmpty ? a.app : a.from, a.when].filter { !$0.isEmpty }.joined(separator: " · "),
                text: a.title.isEmpty ? a.body : "\(a.title)\n\(a.body)",
                mono: false
            ))
        }
        let page = ChatBlocksViewController(heading: nil, blocks: blocks)
        page.view.accessibilityIdentifier = "alert.thread.sheet"
        present(ChatSheet.wrap(page, title: blocks.count == 1 ? "Earlier Message" : "Thread"), animated: true)
        guard blocks.count > 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak page] in
            guard let scroll = page?.view.subviews.compactMap({ $0 as? UIScrollView }).first else { return }
            scroll.layoutIfNeeded()
            let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            scroll.setContentOffset(CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top, bottom)), animated: false)
        }
    }

    func alertCardReply(_ card: MessageAlertCardRow) {
        guard card.alert.action != .none else { return }
        let action = card.alert.action
        // [alerts] Investigate and Follow Up need no words: the first tap is the ask, so it goes at once (a second tap
        // opens the strip, so a stray double tap never asks twice). Reply and a bot-named action (a "Refund") keep the
        // strip, where you say what to send.
        if (action == .investigate || action == .followUp) && !card.hasReplied {
            AppLog.trace("alerts", "alert \(AppLog.tag(card.alert.id)) action \(logTag)")
            Haptics.play(.selection)
            alertCardSend(card, words: "")
            return
        }
        (composer.editBanner as? ComposerEditBanner)?.onCancel?()
        let typed = composer.text
        let dest = card.alert.replyDestination
        let appSuffix = dest.lowercased().contains(card.alert.app.lowercased()) || card.alert.app.isEmpty ? "" : " · \(card.alert.app)"
        let lead = action.bannerLead.isEmpty ? "Replying to" : action.bannerLead
        let title = "\(lead) \(dest)\(appSuffix)"
        let symbol = action.symbolName.isEmpty ? "arrowshape.turn.up.left" : action.symbolName
        let banner = ComposerEditBanner(
            title: title,
            symbol: symbol,
            note: nil,
            cancelLabel: "Cancel",
            identifier: "composer.replyingAlert",
            cancelInWords: true
        )
        let close: (ChatViewController, String) -> Void = { screen, restore in
            screen.sendOverride = nil
            screen.composer.editBanner = nil
            screen.composer.text = restore
            AlertReplying.shared.set(nil, scope: screen.scope)
            screen.rebuildMessage(card.messageId)
        }
        banner.onCancel = { [weak self] in
            guard let self else { return }
            close(self, typed)
        }
        composer.editBanner = banner
        // [alerts] After "Not sent — tap Reply to try again", the words that failed come back, not the suggestion.
        if let failed = card.reply, failed.delivery == .failed, !failed.text.isEmpty {
            composer.text = failed.text
        } else {
            composer.text = card.alert.suggestedReply
        }
        sendOverride = { [weak self] text in
            guard let self else { return true }
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { return true }
            AppLog.trace("alerts", "alert \(AppLog.tag(card.alert.id)) reply \(self.logTag)")
            Haptics.play(.selection)
            close(self, typed)
            self.alertCardSend(card, words: words)
            return true
        }
        AlertReplying.shared.set(card.rowId, scope: scope)
        rebuildMessage(card.messageId)
        focusComposer()
    }

    /// Sends the card's structured answer, holding the card in place when you act on it above the fold.
    private func alertCardSend(_ card: MessageAlertCardRow, words: String) {
        let wire = MessageAlertCards.replyMessage(card.alert, text: words)
        let shouldHold = !isScrolledToBottom
        if shouldHold { holdRowIfNeeded(card.rowId) }
        sendFromCard(wire, display: wire, scrollToBottom: !shouldHold)
        rebuildMessage(card.messageId)
    }
}
