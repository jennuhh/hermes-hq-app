// [cards] A tap on a card (Pay, Send, Yes, Start, Buy, Book, an alert's Reply) goes out as a message of yours led by
// the card's wire mark ("[Hermes HQ order o-…: pay]"). The card reads its answer from this chat only, and the bot and
// the add-on read the mark, so such a message stays in the chat that holds the card: it never goes on in a thread,
// never comes back to the field as wire text, and is copied and found as its bubble reads ("Pay $140.39").

import Foundation

nonisolated enum CardWire {
    /// Every card's lead (`DraftCards.isNormalHumanTurn` leaves these out of the human turns too).
    private static let leads = [DraftCards.markLead, AskCards.markLead, ClarifyLate.markLead, ShoppingCards.orderLead,
                                ShoppingCards.productLead, TravelCards.lead, ProactiveDeckCards.markLead,
                                MessageAlertCards.markLead]

    /// Whether these words are a card's answer (leading spaces and new lines aside).
    static func isAnswer(_ text: String) -> Bool {
        let text = text.drop(while: \.isWhitespace)
        return leads.contains { text.hasPrefix($0) }
    }

    /// What a refused card answer says. Its words don't come back (they would send the answer again); the card above
    /// is live once more, so the way to try again is the card itself.
    static func refusedNotice(_ reason: String) -> String {
        let why: String
        if TurnErrors.owned.test(reason) { why = "Hermes has this chat open somewhere else." }
        else if TurnErrors.ownerBusy.test(reason) { why = "Hermes is still replying here." }
        else { why = SendFailure.oneSentence(reason) }
        return why.isEmpty ? "Your answer wasn’t sent. \(DeviceWord.Tap) it again on the card."
            : "Your answer wasn’t sent. \(why) \(DeviceWord.Tap) it again on the card."
    }
}
