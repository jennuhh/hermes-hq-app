import Foundation

nonisolated enum QueueThreadRule {
    static func allows(_ item: QueuedMessage) -> Bool {
        let text = ChatText.trimmed(item.text)
        let display = item.display.map(ChatText.trimmed)
        return !item.hidden && !VoiceChatRecord.isRecord(text) && !SteerRule.isSlashCommand(text)
            && !(display.map(SteerRule.isSlashCommand) ?? false)
    }
}

extension LiveChatSession {
    /// A queue-to-thread transfer owns the row until the rich send succeeds. Keep the row persisted and prevent
    /// automatic draining (including a main reply ending during upload), editing, deletion or a second transfer.
    func moveQueuedToThread(_ id: String, start: (QueuedMessage) async -> Bool) async -> Bool {
        guard isReplyRunning, queueEditingId == nil, steeringIds.isEmpty,
              let item = queuedMessages.first(where: { $0.id == id }), QueueThreadRule.allows(item) else { return false }
        queueThreadTransferId = id
        steeringIds.insert(id)
        changes.markState()
        scheduleFlush()
        let accepted = await start(item)
        if accepted {
            queuedMessages.removeAll { $0.id == id }
            if queuedMessages.isEmpty { unparkQueue() }
        } else {
            // If the main reply ended while starting, leave the failed transfer queued for an explicit retry.
            parkQueue()
        }
        queueThreadTransferId = nil
        steeringIds.remove(id)
        changes.markState()
        scheduleFlush()
        if accepted, !turn.busy { drainQueueHead() }
        return accepted
    }
}
