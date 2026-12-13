import UIKit

// [composer] Edit and Delete on a queued message (docs/spec/3x-composer.md §15.3, §15.5). Edit puts the row's words in
// the field under an "Editing Queued Message" strip with Cancel and Save; whatever was typed is set aside and comes
// back afterwards. The row keeps its place and doesn't send meanwhile (nor do the rows behind it). Save (the strip's
// Save, the circle or Return) replaces its words in place; Cancel, another edit or reply, or leaving the chat changes
// nothing. Delete throws the row away; a voice memo asks first, as deleting a memo does everywhere else.

extension ChatViewController {
    /// [composer] The strip in progress gives way: its Cancel, or its `onLeave` when the chat is being left (a draft's
    /// edit keeps its words). The busy-thread banner isn't a strip of yours: its Cancel is "Use Main".
    /// Leaving the chat never loses words typed in a strip with no `onLeave` (an alert's Reply, an ask's answer, a
    /// message's edit): they stay in the field, after what it held before. A queued message's edit is Cancel (§15.5:
    /// its row still holds its words).
    func endEditStrip(leaving: Bool = false) {
        if let reply = composer.replyBanner {
            reply.onCancel?()
        }
        guard let active = composer.editBanner as? ComposerEditBanner,
              active.accessibilityIdentifier != ComposerEditBanner.busyThreadIdentifier else { return }
        if leaving, let leave = active.onLeave { leave(); return }
        let words = ComposerKeyboard.sendText(composer.text)
        active.onCancel?()
        guard leaving, active.accessibilityIdentifier != ComposerEditBanner.editingQueuedIdentifier, !words.isEmpty,
              words != ComposerKeyboard.sendText(active.startWords), !CardWire.isAnswer(words) else { return }
        let restored = composer.text
        if ComposerKeyboard.sendText(restored).isEmpty { composer.text = words }
        else if !restored.contains(words) { composer.text = restored + "\n" + words }
    }

    func beginQueueEdit(_ id: String) {
        guard let queue = session as? ChatQueueing else { return }
        // One strip at a time: a message edit or a reply in progress gives way first (its draft comes back).
        endEditStrip()
        guard let words = queue.beginQueuedEdit(id) else { return }
        AppLog.trace("composer", "queued \(AppLog.tag(id)) edit began \(logTag)")
        let draft = composer.text
        let restoreDraft: (ComposerView) -> Void = { [selection = composer.textView.selectedRange] field in
            field.text = draft
            if field.text == draft, selection.location != NSNotFound {
                field.textView.selectedRange = selection
            }
        }
        let banner = ComposerEditBanner.editingQueued()
        let close: (ChatViewController) -> Void = { screen in
            screen.sendOverride = nil
            screen.composer.editingQueued = false
            screen.composer.editBanner = nil
            screen.updateBusyThreadBanner()
        }
        banner.onCancel = { [weak self, weak queue] in
            guard let self else { return }
            close(self)
            queue?.endQueuedEdit()
            restoreDraft(self.composer)
        }
        let save: (String) -> Void = { [weak self, weak queue] text in
            guard let self else { return }
            close(self)
            let saved = queue?.saveQueuedEdit(id, text: text) ?? false
            AppLog.trace("composer", "queued \(AppLog.tag(id)) edit saved=\(saved) \(self.logTag)")
            // The row went meanwhile (it can't take the words in place): they stay in the field, over the set-aside draft.
            if saved { restoreDraft(self.composer) }
            else { self.composer.text = QueueWords.editedField(current: text, queued: draft) }
        }
        banner.onSave = { [weak self] in
            guard let self else { return }
            let text = ComposerKeyboard.sendText(self.composer.text)
            guard !text.isEmpty else { return }
            Haptics.play(.selection)
            save(text)
        }
        composer.editBanner = banner
        composer.editingQueued = true
        composer.text = words
        // The circle and Return save (a blank field keeps editing).
        sendOverride = { text in
            if !text.isEmpty { save(text) }
            return true
        }
        focusComposer()
    }

    /// Ends a queued message's edit as Cancel would (leaving the chat, the row deleted).
    func cancelQueueEdit() {
        guard composer.editingQueued else { return }
        (composer.editBanner as? ComposerEditBanner)?.onCancel?()
    }

    func deleteQueued(_ id: String) {
        guard let queue = session as? ChatQueueing, queue.canDiscardQueued(id) else { return }
        if queue.serverQueuedMessages.contains(where: { $0.id == id }) {
            queue.discardQueued(id)
            return
        }
        guard let item = queue.queuedMessages.first(where: { $0.id == id }) else { return }
        let discard = { [weak self, weak queue] in
            if queue?.queueEditingId == id { self?.cancelQueueEdit() }
            queue?.discardQueued(id)
        }
        guard let memo = item.memo else { discard(); return }
        voice.memoConfirmDelete(seconds: memo.seconds, recording: false) { yes in if yes { discard() } }
    }
}
