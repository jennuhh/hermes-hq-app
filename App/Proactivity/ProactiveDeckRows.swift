import UIKit

// [proactive-deck] Pure row model for a bot's swipeable "Tasks I could help with:" deck in chat.
// Measured off the main thread like Shopping/Travel/Ask rows; drawn by ProactiveDeckView.

nonisolated struct ProactiveDeckRowsInput: Sendable, Equatable {
    var startedIds: Set<String> = []
    var hiddenIds: Set<String> = []
}

nonisolated struct ProactiveDeckRow: Sendable, Hashable {
    var deck: ProactiveDeckCards.Deck
    var rowId: String
    var messageId: String
    var startedIds: Set<String>
    var hiddenIds: Set<String>

    var pendingTasks: [ProactiveDeckCards.Task] {
        deck.tasks.filter { !startedIds.contains($0.id) && !hiddenIds.contains($0.id) }
    }

    var startedTasks: [ProactiveDeckCards.Task] {
        deck.tasks.filter { startedIds.contains($0.id) }
    }

    var hiddenCount: Int {
        deck.tasks.filter { hiddenIds.contains($0.id) && !startedIds.contains($0.id) }.count
    }

    var allHandled: Bool { pendingTasks.isEmpty }
}

nonisolated extension PromptRows {
    /// A `proactive_task_deck` tool part's row; nil when arguments are incomplete.
    static func proactiveDeckRow(_ call: ToolCall, message: ChatMessage, input: ChatRowBuilder.Input) -> ChatRow? {
        guard let deck = ProactiveDeckCards.parse(call) else { return nil }
        let id = "\(message.id)|pdeck\(call.id)"
        let cardIds = Set(deck.tasks.map(\.id))
        let card = ProactiveDeckRow(
            deck: deck,
            rowId: id,
            messageId: message.id,
            startedIds: input.proactiveDecks.startedIds.intersection(cardIds),
            hiddenIds: input.proactiveDecks.hiddenIds.intersection(cardIds)
        )
        return row(id: id, messageId: message.id, kind: .proactiveDeck(card), scope: input.scope)
    }
}
