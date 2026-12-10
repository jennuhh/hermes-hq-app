import UIKit

// [proactive-deck] Pure row model for a bot's swipeable "Tasks I could help with:" deck in chat.
// Measured off the main thread like Shopping/Travel/Ask rows; drawn by ProactiveDeckView.
// [proactivity-080] A deck older than the newest one in the chat is settled (`superseded`), and so is a card the
// plugin expired: neither can be started any more, so last Tuesday's "prep for the 10:00 review" can't run on Thursday.

nonisolated struct ProactiveDeckRowsInput: Sendable, Equatable {
    var startedIds: Set<String> = []
    var hiddenIds: Set<String> = []
    /// [proactivity-080] Cards the plugin expired unanswered.
    var expiredIds: Set<String> = []
    /// [proactivity-080] The row id of the newest admitted deck in this chat (`ProactiveDeckCards.newestDeckRowId`).
    var newestDeck: String? = nil
    /// [deck-undo] The card just hidden whose "Hidden · Fewer like this" pill still shows (`ProactiveDeckStore.hide`).
    var undoId: String? = nil
    /// [proactivity-080] Whether that pill offers Undo: the plugin can take a Hide back (0.8.0, no 404), or nothing
    /// was ever sent.
    var canUndo = false

    /// [proactivity-080] The deck messages to draw again: every one when what they show (`now`) differs from what was
    /// last drawn (`shown`), which then records `now`; none when nothing changed. Every redraw records what it drew,
    /// so taking a change back (Undo after a Hide) is a change again and is drawn.
    static func redraw(_ decks: [String], now: Self, shown: inout Self) -> [String] {
        guard now != shown else { return [] }
        shown = now
        return decks
    }

    /// The one message a tap drew again on its own, unless `redraw` already did.
    static func also(_ messageId: String?, after redrawn: [String]) -> [String] {
        guard let messageId, !redrawn.contains(messageId) else { return [] }
        return [messageId]
    }
}

nonisolated struct ProactiveDeckRow: Sendable, Hashable {
    var deck: ProactiveDeckCards.Deck
    var rowId: String
    var messageId: String
    var startedIds: Set<String>
    var hiddenIds: Set<String>
    /// [proactivity-080] Cards the plugin expired unanswered.
    var expiredIds: Set<String> = []
    /// [proactivity-080] A newer deck came after this one in the chat: nothing here can be started.
    var superseded = false
    /// [deck-undo] This deck's card whose Hide just happened: "Hidden · Fewer like this" stands in the intro's place.
    var undoId: String? = nil
    /// [proactivity-080] The pill offers Undo.
    var canUndo = false

    var pendingTasks: [ProactiveDeckCards.Task] {
        guard !superseded else { return [] }
        return deck.tasks.filter { !startedIds.contains($0.id) && !hiddenIds.contains($0.id) && !expiredIds.contains($0.id) }
    }

    var startedTasks: [ProactiveDeckCards.Task] {
        deck.tasks.filter { startedIds.contains($0.id) }
    }

    var hiddenCount: Int {
        deck.tasks.filter { hiddenIds.contains($0.id) && !startedIds.contains($0.id) }.count
    }

    var allHandled: Bool { pendingTasks.isEmpty }

    /// [proactivity-080] Why a settled deck has nothing left to start.
    enum Settled: Equatable, Sendable {
        /// At least one card was started.
        case started
        /// Nothing was started and at least one card was hidden (on an older deck: every card was).
        case hidden
        /// Nothing was done here: a newer deck replaced it, or the plugin expired what was left.
        case outdated
    }

    var settled: Settled? {
        guard allHandled else { return nil }
        if !startedTasks.isEmpty { return .started }
        // [proactivity-080] An older deck with cards nobody touched was replaced, not hidden, even if one was hidden.
        if superseded && hiddenCount < deck.tasks.count { return .outdated }
        if hiddenCount > 0 { return .hidden }
        return .outdated
    }
}

nonisolated extension PromptRows {
    /// A `proactive_task_deck` tool part's row; nil when arguments are incomplete.
    static func proactiveDeckRow(_ call: ToolCall, message: ChatMessage, input: ChatRowBuilder.Input) -> ChatRow? {
        guard let deck = ProactiveDeckCards.parse(call) else { return nil }
        let id = ProactiveDeckCards.rowId(messageId: message.id, callId: call.id)
        let cardIds = Set(deck.tasks.map(\.id))
        let states = input.proactiveDecks
        // [proactivity-080] Only the newest deck stays live. No newest known (the input was not worked out): live.
        let superseded = states.newestDeck.map { $0 != id } ?? false
        let card = ProactiveDeckRow(
            deck: deck,
            rowId: id,
            messageId: message.id,
            startedIds: states.startedIds.intersection(cardIds),
            hiddenIds: states.hiddenIds.intersection(cardIds),
            expiredIds: states.expiredIds.intersection(cardIds),
            superseded: superseded,
            // [proactivity-080] The pill shows only on the newest deck: an older one says it was replaced, and an Undo
            // there would bring back a card no deck can offer.
            undoId: superseded ? nil : states.undoId.flatMap { cardIds.contains($0) ? $0 : nil },
            canUndo: superseded ? false : states.canUndo
        )
        return row(id: id, messageId: message.id, kind: .proactiveDeck(card), scope: input.scope)
    }
}
