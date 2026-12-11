import UIKit

// [drafts] The chat screen's side of a draft card (HermesKit/Drafts/DraftCards.swift): Send and Don't Send go into the
// chat as your message naming the draft; Edit puts the draft's words in the message field under an "Editing Draft"
// strip with Cancel and Save, as a queued message's edit does (ChatViewController+QueueEdit.swift). Save changes the
// card's words, here only: nothing goes to the bot until Send.

/// Your unsent changes to draft cards. [drafts] Kept on this device across launches (UserDefaults), so an edit made
/// before iOS ended the app is still what the card shows and what Send sends; dropped once the draft is sent.
@MainActor final class DraftEdits {
    static let shared = DraftEdits()
    static let defaultsKey = "hq.draftEdits.v1"
    /// The newest this many edits are kept; an older one is forgotten (its card shows the bot's words again).
    static let maxKept = 100

    private let defaults: UserDefaults
    /// "<chat scope>|<draft id>" → the words, oldest first (read from disk on first use).
    private lazy var texts: [(key: String, text: String)] = load()
    /// The draft whose words are in a message field, by the same key.
    private(set) var editing: String?
    /// The card being edited (its row id), so an answer that reaches it some other way can close its strip.
    private(set) var editingRow: String?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ scope: String, _ id: String) -> String { scope + "|" + id }

    /// Stored as [[key, words]] so the oldest can go first; anything unreadable is skipped, never trusted.
    private func load() -> [(key: String, text: String)] {
        guard let stored = defaults.array(forKey: Self.defaultsKey) else { return [] }
        return stored.compactMap { item -> (key: String, text: String)? in
            guard let pair = item as? [String], pair.count == 2 else { return nil }
            return (pair[0], pair[1])
        }
    }

    private func store() {
        defaults.set(texts.map { [$0.key, $0.text] }, forKey: Self.defaultsKey)
    }

    func rowsInput(_ messages: [ChatMessage], queued: [String] = [], scope: String) -> DraftRowsInput {
        var input = DraftRowsInput(answers: DraftCards.answersByRow(messages, queued: queued),
                                   superseded: DraftCards.supersededRowIds(messages),
                                   stale: DraftCards.staleRowIds(messages))
        let lead = scope + "|"
        for (key, text) in texts where key.hasPrefix(lead) { input.edits[String(key.dropFirst(lead.count))] = text }
        if let editing, editing.hasPrefix(lead) { input.editing = String(editing.dropFirst(lead.count)) }
        return input
    }

    /// `text` nil (or the bot's own words) forgets the change.
    func set(_ text: String?, scope: String, draft: DraftCards.Draft) {
        let words = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = key(scope, draft.id)
        let had = texts.contains { $0.key == entry }
        texts.removeAll { $0.key == entry }
        if let words, !words.isEmpty, words != draft.body {
            texts.append((entry, words))
            if texts.count > Self.maxKept { texts.removeFirst(texts.count - Self.maxKept) }
        } else if !had {
            return   // nothing was kept, nothing to write
        }
        store()
    }

    /// [drafts] Forgets each edit whose Send is in the chat for good: acknowledged, with no error mark, and after the
    /// newest card with that id (the same words drafted again are a new card). Until then it stays, so a Send that is
    /// refused or taken back from the queue leaves the card live again with your words.
    func forgetSent(_ messages: [ChatMessage], scope: String) {
        let lead = scope + "|"
        guard texts.contains(where: { $0.key.hasPrefix(lead) }) else { return }
        var sent: Set<String> = []
        for message in messages {
            switch message.role {
            case .assistant:
                for case .tool(let call) in message.parts where call.name == DraftCards.tool {
                    if let draft = DraftCards.draft(call) { sent.remove(lead + draft.id) }
                }
            case .user where !message.isPending && message.error == nil:
                for case .text(let text) in message.parts {
                    if let found = DraftCards.answer(in: text), case .send = found.answer { sent.insert(lead + found.id) }
                }
            default:
                break
            }
        }
        guard texts.contains(where: { sent.contains($0.key) }) else { return }
        texts.removeAll { sent.contains($0.key) }
        store()
    }

    func setEditing(_ id: String?, row: String? = nil, scope: String) {
        editing = id.map { key(scope, $0) }
        editingRow = id == nil ? nil : row
    }
}

extension ChatViewController {
    /// Your answers still waiting behind a running reply (the queue): their cards show them as answered too.
    var draftQueuedTexts: [String] {
        (session as? LiveChatSession)?.queuedMessages.map(\.text).filter { $0.hasPrefix(DraftCards.markLead) } ?? []
    }

    /// The chat changed: a card whose answer arrived some other way than its own buttons (another device, the desktop,
    /// the queue going out or a queued answer taken back) is drawn again. Returns the messages to rebuild.
    func draftMessagesToRebuild() -> [String] {
        let messages = session.messages
        DraftEdits.shared.forgetSent(messages, scope: scope)
        let now = DraftCards.answersByRow(messages, queued: draftQueuedTexts)
        guard now != draftAnswersShown else { return [] }
        let changed = Set(now.keys).union(draftAnswersShown.keys).filter { now[$0] != draftAnswersShown[$0] }
        draftAnswersShown = now
        // [drafts] The draft whose words are in the field was answered some other way: its strip has nothing to save to.
        if let banner = composer.editBanner as? ComposerEditBanner, banner.accessibilityIdentifier == Self.draftEditIdentifier,
           let row = DraftEdits.shared.editingRow, changed.contains(row), now[row] != nil {
            banner.onCancel?()
        }
        return messages.filter { m in
            m.role == .assistant && m.parts.contains { part in
                guard case .tool(let call) = part, DraftCards.draft(call) != nil else { return false }
                return changed.contains(DraftCards.rowId(messageId: m.id, callId: call.id))
            }
        }.map(\.id)
    }

    func draftCardTapped(_ card: DraftCardRow, _ button: DraftButton) {
        guard card.sendable else { return }
        // [drafts] By this card: an answer to an earlier card with the same words doesn't settle it. A Send after a
        // Don't Send wins (the newest answer counts); a second Don't Send just folds the card again.
        let answered = DraftCards.answersByRow(session.messages, queued: draftQueuedTexts)[card.rowId]
        switch button {
        case .send:
            guard answered == nil || answered == .skip else {
                rebuildMessage(card.messageId)
                return
            }
            Haptics.play(.selection)
            // [drafts] Only Send settles your edit, and only once it is in the chat (`forgetSent`): a Don't Send keeps
            // it, so the fold reopens with your words, and so does a Send that is refused or taken back.
            answerDraft(card, DraftCards.sendMessage(card.draft, body: card.body))
            if card.expanded, card.state != .waiting { chatCellToggle(rowId: card.rowId) }   // the short receipt, not the open fold
        case .skip:
            guard answered == nil else {
                if answered == .skip, card.expanded { chatCellToggle(rowId: card.rowId) } else { rebuildMessage(card.messageId) }
                return
            }
            Haptics.play(.selection)
            answerDraft(card, DraftCards.skipMessage(card.draft))
            if card.expanded, card.state != .waiting { chatCellToggle(rowId: card.rowId) }   // an opened fold folds again
        case .edit:
            beginDraftEdit(card)
        }
    }

    /// Your answer goes into the chat as a message of yours (its bubble reads "Send it"); the card then shows it.
    private func answerDraft(_ card: DraftCardRow, _ text: String) {
        AppLog.trace("drafts", "draft \(AppLog.tag(card.draft.id)) answered \(logTag)")
        // `display` given: the words go out as they are (a task's chat wraps typed words; the mark must lead).
        sendFromCard(text, display: text, holding: card.rowId)
        rebuildMessage(card.messageId)
    }

    static let draftEditIdentifier = "composer.editingDraft"

    private func beginDraftEdit(_ card: DraftCardRow) {
        // One strip at a time: a message edit, a queued edit or a reply in progress gives way first.
        endEditStrip()
        let typed = composer.text
        let banner = ComposerEditBanner(title: "Editing Draft", symbol: "pencil", note: nil, cancelLabel: "Cancel",
                                        identifier: Self.draftEditIdentifier, saves: true)
        let close: (ChatViewController) -> Void = { screen in
            screen.sendOverride = nil
            screen.composer.editingQueued = false
            screen.composer.editBanner = nil
            screen.composer.text = typed
            DraftEdits.shared.setEditing(nil, scope: screen.scope)
            screen.updateBusyThreadBanner()
            screen.rebuildMessage(card.messageId)
        }
        banner.onCancel = { [weak self] in
            guard let self else { return }
            close(self)
        }
        let save: (String) -> Void = { [weak self] text in
            guard let self else { return }
            DraftEdits.shared.set(text, scope: self.scope, draft: card.draft)
            AppLog.trace("drafts", "draft \(AppLog.tag(card.draft.id)) edit saved \(self.logTag)")
            close(self)
        }
        banner.onSave = { [weak self] in
            guard let self else { return }
            let text = ComposerKeyboard.sendText(self.composer.text)
            guard !text.isEmpty else { return }
            Haptics.play(.selection)
            save(text)
        }
        // [drafts] Leaving the chat mid-edit keeps the words (a rewritten email is too much to lose); a blank field
        // changes nothing.
        banner.onLeave = { [weak self] in
            guard let self else { return }
            let text = ComposerKeyboard.sendText(self.composer.text)
            if text.isEmpty { close(self) } else { save(text) }
        }
        composer.editBanner = banner
        composer.editingQueued = true   // the circle reads Save and the mic steps aside, as for a queued message
        composer.text = card.body
        // The circle and Return save (a blank field keeps editing).
        sendOverride = { text in
            if !text.isEmpty { save(text) }
            return true
        }
        DraftEdits.shared.setEditing(card.draft.id, row: card.rowId, scope: scope)
        rebuildMessage(card.messageId)
        focusComposer()
    }
}
