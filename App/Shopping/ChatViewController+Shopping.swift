import UIKit

// [shopping] The chat screen's side of the product cards and the order card (HermesKit/Shopping/ShoppingCards.swift):
// a card opens its product's page; Buy, Notify Me, Notify Me of a Price Drop, Pay, Cancel and a follow-up go into the
// chat as your message, as a draft card's Send does (`sendFromCard`), and the card is drawn again in its new state.

extension ChatViewController {
    /// Your answers still waiting behind a running reply (the queue): their cards show them as answered too.
    var shoppingQueuedTexts: [String] {
        (session as? LiveChatSession)?.queuedMessages.map(\.text).filter {
            $0.hasPrefix(ShoppingCards.productLead) || $0.hasPrefix(ShoppingCards.orderLead)
        } ?? []
    }

    /// The chat changed: a card whose state changed some other way than its own buttons (another device, the queue
    /// going out, a newer order card) is drawn again. Returns the messages to rebuild.
    func shoppingMessagesToRebuild() -> [String] {
        let messages = session.messages
        let now = ShoppingCards.answers(messages, queued: shoppingQueuedTexts)
        guard now != shoppingAnswersShown else { return [] }
        shoppingAnswersShown = now
        return messages.filter { m in
            m.role == .assistant && m.parts.contains { part in
                guard case .tool(let call) = part else { return false }
                return ShoppingCards.tools.contains(call.name)
            }
        }.map(\.id)
    }

    // MARK: ChatPromptCellHandling

    func shoppingOpen(_ card: ProductsCardRow, index: Int) {
        guard card.products.products.indices.contains(index) else { return }
        let product = card.products.products[index]
        // [rich-cards] The chat's own reading, not the row's: a buy a reply has answered since is no longer asked.
        let asks = ShoppingCards.answers(session.messages, queued: shoppingQueuedTexts).asked[product.id] ?? []
        let shownAt = session.messages.last { $0.id == card.messageId }?.timestamp
        AppLog.trace("shopping", "product \(AppLog.tag(product.id)) opened \(logTag)")
        ProductPageSheet.present(product, asks: asks, shownAt: shownAt, from: self) { [weak self] ask in
            self?.shoppingAsk(card, index: index, ask: ask)
        }
    }

    func shoppingAsk(_ card: ProductsCardRow, index: Int, ask: ShoppingCards.Ask) {
        guard card.products.products.indices.contains(index) else { return }
        let product = card.products.products[index]
        // The same rule as the card: a buy still in flight isn't sent twice; one a reply has answered can be again.
        let asks = ShoppingCards.answers(session.messages, queued: shoppingQueuedTexts).asked[product.id] ?? []
        guard !asks.contains(ask), let text = ShoppingCards.message(ask, product) else { return }
        AppLog.trace("shopping", "product \(AppLog.tag(product.id)) \(ask.rawValue) \(logTag)")
        Haptics.play(.selection)
        // `display` given: the words go out as they are (a task's chat wraps typed words; the mark must lead).
        sendFromCard(text, display: text, holding: card.rowId)
        rebuildMessage(card.messageId)
    }

    func shoppingFollowUp(_ card: ProductsCardRow, text: String) {
        guard CardFollowUps.shouldSend(text) else { return }
        sendFromCard(text, display: text, holding: card.rowId)
    }

    func orderCard(_ card: OrderCardRow, tapped answer: ShoppingCards.OrderAnswer) {
        guard card.state == .waiting, !card.running else { return }
        let liveAnswers = ShoppingCards.answers(session.messages, queued: shoppingQueuedTexts)
        let prefix = "\(card.messageId)|order"
        if card.rowId.hasPrefix(prefix) {
            let callId = String(card.rowId.dropFirst(prefix.count))
            if let liveState = liveAnswers.orderStates[callId] {
                // [rich-cards] Rows don't redraw as time passes: a card that lapsed while on screen says so now, and
                // sends nothing.
                if liveState == .expired { rebuildMessage(card.messageId) }
                guard liveState == .waiting else { return }
            } else {
                guard liveAnswers.orders[card.order.id] == nil else { return }
            }
        } else {
            guard liveAnswers.orders[card.order.id] == nil else { return }
        }
        AppLog.trace("shopping", "order \(AppLog.tag(card.order.id)) \(answer.rawValue) \(logTag)")
        Haptics.play(answer == .pay ? .success : .selection)
        let text = answer == .pay ? ShoppingCards.payMessage(card.order) : ShoppingCards.cancelMessage(card.order)
        let sent = sendFromCard(text, display: text, holding: card.rowId)
        rebuildMessage(card.messageId)
        // [shopping] Approve: the answer is out (Pay's, so the bot waits for the approval), then the service's page
        // opens: its own app when it is installed (a universal link), the browser otherwise. Re-validate against the
        // vetted payment approval allowlist right before opening.
        if answer == .pay, sent, let page = card.order.approveURL,
           let vetted = ShoppingCards.approvalPage(page.absoluteString) {
            UIApplication.shared.open(vetted)
        }
    }

    func orderCard(_ card: OrderCardRow, openedItem index: Int) {
        guard card.state == .waiting, card.order.items.indices.contains(index) else { return }
        let item = card.order.items[index]
        let history = ShoppingCards.catalogProducts(in: session.messages)
        guard var product = ShoppingCards.product(for: item, in: card.order, matching: history) else { return }
        // [rich-cards] A line's price is the line's amount (qty × price): with more than one, no price is shown
        // rather than a made-up one each.
        if item.qty > 1 { product.price = nil; product.was = nil }
        AppLog.trace("shopping", "order \(AppLog.tag(card.order.id)) opened item \(index) \(logTag)")
        Haptics.play(.selection)
        // In the order: no Buy or Notify Me (the bot is at this order's checkout); the card's own Pay and Cancel answer.
        ProductPageSheet.present(product, asks: [], inOrder: true, from: self) { _ in }
    }

    #if DEBUG
    /// `-HQDemoShoppingOpen <n>`: the n-th product of the chat (1 = the first, counting every card) on its page;
    /// `-HQDemoShoppingBuy <n>`: its Buy, as tapped.
    func debugOpenProduct(_ n: Int, buy: Bool = false) {
        var seen = 0
        for m in session.messages where m.role == .assistant {
            for case .tool(let call) in m.parts {
                guard let products = ShoppingCards.products(call) else { continue }
                if n - seen <= products.products.count, n - seen >= 1 {
                    let row = ProductsCardRow(products: products, rowId: "", messageId: m.id, asked: [:], expanded: false)
                    let answers = ShoppingCards.answers(session.messages)
                    var card = row
                    for p in products.products { card.asked[p.id] = answers.asked[p.id] }
                    if buy { shoppingAsk(card, index: n - seen - 1, ask: .buy) } else { shoppingOpen(card, index: n - seen - 1) }
                    return
                }
                seen += products.products.count
            }
        }
    }
    #endif
}

/// [rich-cards] A follow-up chip (product and travel cards) tapped twice sends once: the same words within a second
/// are a double tap, not a second ask.
@MainActor enum CardFollowUps {
    private static var last: (text: String, at: Date)?

    static func shouldSend(_ text: String, now: Date = Date()) -> Bool {
        if let last, last.text == text, now.timeIntervalSince(last.at) < 1 { return false }
        last = (text, now)
        return true
    }
}
