import UIKit

// [travel] Chat rows for `show_flights` and `show_hotels`, mirroring App/Shopping/ShoppingRows.swift.

nonisolated struct FlightsCardRow: Sendable, Hashable {
    var flights: TravelCards.Flights
    var rowId: String
    var messageId: String
    /// Flight id → asks already sent for this card in this chat.
    var asked: [String: Set<TravelCards.Ask>]
    var expanded: Bool
    var cardKey: String = ""
    /// [rich-cards] You said something after the card: its follow-up chips are gone (the conversation moved on).
    var followUpsDone = false
    /// True while a booking ask has been sent for any flight in this card.
    var bookingInFlight: Bool { asked.values.contains { $0.contains(.book) } }

    func asks(_ flight: TravelCards.Flight) -> Set<TravelCards.Ask> { asked[flight.id] ?? [] }
}

nonisolated struct HotelsCardRow: Sendable, Hashable {
    var hotels: TravelCards.Hotels
    var rowId: String
    var messageId: String
    /// Hotel id → asks already sent for this card in this chat.
    var asked: [String: Set<TravelCards.Ask>]
    var expanded: Bool
    var cardKey: String = ""
    /// [rich-cards] As a flight card's.
    var followUpsDone = false
    var bookingInFlight: Bool { asked.values.contains { $0.contains(.book) } }

    func asks(_ hotel: TravelCards.Hotel) -> Set<TravelCards.Ask> { asked[hotel.id] ?? [] }
}

nonisolated enum TravelRowLayout: @unchecked Sendable {
    case flights(FlightsCardGeometry)
    case hotels(HotelsCardGeometry)
}

nonisolated extension PromptRows {
    /// A travel tool part's row; nil when the call isn't one or can't be read.
    static func travelRow(_ call: ToolCall, message: ChatMessage, input: ChatRowBuilder.Input) -> ChatRow? {
        switch call.name {
        case TravelCards.flightsTool:
            guard let flights = TravelCards.flights(call) else { return nil }
            let id = "\(message.id)|flights\(call.id)"
            let cardKey = "\(message.id)|\(call.id)"
            let asked = input.travel.asked(for: cardKey, ids: flights.flights.map(\.id))
            let done = !flights.followUps.isEmpty && ShoppingCards.userSpoke(after: message.id, in: input.messages)
            let card = FlightsCardRow(flights: flights, rowId: id, messageId: message.id,
                                      asked: asked, expanded: input.expanded.contains(id), cardKey: cardKey, followUpsDone: done)
            return row(id: id, messageId: message.id, kind: .flights(card), scope: input.scope)
        case TravelCards.hotelsTool:
            guard let hotels = TravelCards.hotels(call) else { return nil }
            let id = "\(message.id)|hotels\(call.id)"
            let cardKey = "\(message.id)|\(call.id)"
            let asked = input.travel.asked(for: cardKey, ids: hotels.hotels.map(\.id))
            let done = !hotels.followUps.isEmpty && ShoppingCards.userSpoke(after: message.id, in: input.messages)
            let card = HotelsCardRow(hotels: hotels, rowId: id, messageId: message.id,
                                     asked: asked, expanded: input.expanded.contains(id), cardKey: cardKey, followUpsDone: done)
            return row(id: id, messageId: message.id, kind: .hotels(card), scope: input.scope)
        default:
            return nil
        }
    }
}
