import UIKit

// [travel] Chat screen handlers for `show_flights` and `show_hotels`, mirroring ChatViewController+Shopping.swift.

extension ChatViewController {
    var travelQueuedTexts: [String] {
        (session as? LiveChatSession)?.queuedMessages.map(\.text).filter {
            $0.hasPrefix(TravelCards.lead)
        } ?? []
    }

    func travelMessagesToRebuild() -> [String] {
        let messages = session.messages
        let now = TravelCards.answers(messages, queued: travelQueuedTexts)
        guard now != travelAnswersShown else { return [] }
        travelAnswersShown = now
        return messages.filter { m in
            m.role == .assistant && m.parts.contains { part in
                guard case .tool(let call) = part else { return false }
                return TravelCards.tools.contains(call.name)
            }
        }.map(\.id)
    }

    // MARK: ChatPromptCellHandling

    func travelOpenFlight(_ card: FlightsCardRow, index: Int) {
        guard card.flights.flights.indices.contains(index) else { return }
        let flight = card.flights.flights[index]
        let live = TravelCards.answers(session.messages, queued: travelQueuedTexts)
        let scoped = live.asked(for: card.cardKey, ids: card.flights.flights.map(\.id))
        let asks = card.asks(flight).union(scoped[flight.id] ?? [])
        let bookingLocked = card.bookingInFlight || card.flights.flights.contains { scoped[$0.id]?.contains(.book) == true }
        AppLog.trace("travel", "flight \(AppLog.tag(flight.id)) opened \(logTag)")
        FlightDetailSheet.present(flight, asks: asks, bookingLocked: bookingLocked, from: self) { [weak self] ask in
            self?.travelAskFlight(card, index: index, ask: ask)
        }
    }

    func travelAskFlight(_ card: FlightsCardRow, index: Int, ask: TravelCards.Ask) {
        guard card.flights.flights.indices.contains(index) else { return }
        let flight = card.flights.flights[index]
        let live = TravelCards.answers(session.messages, queued: travelQueuedTexts)
        let scoped = live.asked(for: card.cardKey, ids: card.flights.flights.map(\.id))
        let asks = card.asks(flight).union(scoped[flight.id] ?? [])
        guard !asks.contains(ask) else { return }
        AppLog.trace("travel", "flight \(AppLog.tag(flight.id)) \(ask.rawValue) \(logTag)")
        Haptics.play(.selection)
        // [rich-cards] Book … Instead: the newest earlier pick from this card is named and dropped, not booked as well.
        let others = Set(card.flights.flights.map(\.id)).subtracting([flight.id])
        let earlierId = ask != .book ? nil : TravelCards.lastBooked(among: others, in: session.messages, queued: travelQueuedTexts)
        let earlier = card.flights.flights.first { $0.id == earlierId }
        let text = TravelCards.message(ask, flight: flight, trip: card.flights.trip, instead: earlier)
        sendFromCard(text, display: text, holding: card.rowId)
        rebuildMessage(card.messageId)
    }

    func travelOpenHotel(_ card: HotelsCardRow, index: Int) {
        guard card.hotels.hotels.indices.contains(index) else { return }
        let hotel = card.hotels.hotels[index]
        let live = TravelCards.answers(session.messages, queued: travelQueuedTexts)
        let scoped = live.asked(for: card.cardKey, ids: card.hotels.hotels.map(\.id))
        let asks = card.asks(hotel).union(scoped[hotel.id] ?? [])
        let bookingLocked = card.bookingInFlight || card.hotels.hotels.contains { scoped[$0.id]?.contains(.book) == true }
        AppLog.trace("travel", "hotel \(AppLog.tag(hotel.id)) opened \(logTag)")
        HotelDetailSheet.present(hotel, trip: card.hotels, asks: asks, bookingLocked: bookingLocked, from: self) { [weak self] ask in
            self?.travelAskHotel(card, index: index, ask: ask)
        }
    }

    func travelAskHotel(_ card: HotelsCardRow, index: Int, ask: TravelCards.Ask) {
        guard card.hotels.hotels.indices.contains(index) else { return }
        let hotel = card.hotels.hotels[index]
        let live = TravelCards.answers(session.messages, queued: travelQueuedTexts)
        let scoped = live.asked(for: card.cardKey, ids: card.hotels.hotels.map(\.id))
        let asks = card.asks(hotel).union(scoped[hotel.id] ?? [])
        guard !asks.contains(ask) else { return }
        AppLog.trace("travel", "hotel \(AppLog.tag(hotel.id)) \(ask.rawValue) \(logTag)")
        Haptics.play(.selection)
        let others = Set(card.hotels.hotels.map(\.id)).subtracting([hotel.id])
        let earlierId = ask != .book ? nil : TravelCards.lastBooked(among: others, in: session.messages, queued: travelQueuedTexts)
        let earlier = card.hotels.hotels.first { $0.id == earlierId }
        let text = TravelCards.message(ask, hotel: hotel, trip: card.hotels, instead: earlier)
        sendFromCard(text, display: text, holding: card.rowId)
        rebuildMessage(card.messageId)
    }

    func travelFollowUp(rowId: String, text: String) {
        guard CardFollowUps.shouldSend(text) else { return }
        sendFromCard(text, display: text, holding: rowId)
    }
}
