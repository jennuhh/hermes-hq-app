// [cards] A card's answer stays in the chat that holds the card and never leaks its wire text: not into a busy
// thread, not back into the field after a refusal, and not into Copy, Edit or Find.

import Foundation
import Testing
@testable import HermesHQNative

nonisolated private let pay = "[Hermes HQ order o-1a2b3c4d: pay]\nPlace this order now: Example Store, total $140.39. "
    + "Pay exactly this total. If the total on the page is different now, stop and show me a new order card."

@MainActor @Suite("Cards · answers are told apart from your words")
struct CardWireTests {
    @Test(arguments: [
        "[Hermes HQ draft d-1a2b3c4d: send]\nSend this draft.",
        "[Hermes HQ ask a-1a2b3c4d: 1]\nYes.",
        "[Hermes HQ question q-1a2b3c4d: answer]\nTuesday works.",
        pay,
        "[Hermes HQ shopping p-1a2b3c4d: buy]\nBuy this for me: Trail Runner 2 from Example Store.",
        "[Hermes HQ travel f-1a2b3c4d: book]\nBook this flight.",
        "[Hermes HQ proactive pt-1a2b3c4d5e: start]\nStart this.",
        "[Hermes HQ alert n-1a2b3c4d: reply]\nReply to otto.",
        "  \n[Hermes HQ order o-1a2b3c4d: cancel]\nDon't place this order.",
    ])
    func everyCardsLeadIsAnAnswer(_ text: String) {
        #expect(CardWire.isAnswer(text))
    }

    @Test(arguments: [
        "Pay the invoice from example.com today",
        "[Hermes HQ]",
        "[Hermes HQ] what's new?",
        "Look: [Hermes HQ order o-1a2b3c4d: pay]",
        "",
    ])
    func yourOwnWordsAreNot(_ text: String) {
        #expect(!CardWire.isAnswer(text))
    }

    @Test func aRefusalSaysToTapTheCardAgain() {
        #expect(CardWire.refusedNotice("") == "Your answer wasn’t sent. Tap it again on the card.")
        let owned = CardWire.refusedNotice(LiveChatSessionTests.ownedRefusal("cli").message)
        #expect(owned.contains("open somewhere else"))
        #expect(owned.hasSuffix("Tap it again on the card."))
        #expect(!owned.contains("Details:"))
    }

    @Test func copyTakesTheBubblesWords() {
        let mine = ChatMessage(id: "u1", role: .user, parts: [.text(pay)], timestamp: nil, rowId: 1)
        #expect(ChatMenus.copyText(mine) == "Pay $140.39")
        let typed = ChatMessage(id: "u2", role: .user, parts: [.text("Thanks, wren")], timestamp: nil, rowId: 2)
        #expect(ChatMenus.copyText(typed) == "Thanks, wren")
    }

    @Test func findSearchesWhatTheBubbleSays() throws {
        let messages = [
            ChatMessage(id: "a1", role: .assistant, parts: [.text("Here is the order from Example Store.")], timestamp: nil, rowId: 1),
            ChatMessage(id: "u1", role: .user, parts: [.text(pay)], timestamp: nil, rowId: 2),
            ChatMessage(id: "a2", role: .assistant, parts: [.text("Placing it now.")], timestamp: nil, rowId: 3),
        ]
        let units = ChatFind.units(messages)
        #expect(units.first { $0.messageId == "u1" }?.text == "Pay $140.39")
        #expect(!units.contains { $0.text.contains("Hermes HQ") })
        #expect(ChatFind.matches("Hermes HQ", in: messages).isEmpty)
        #expect(ChatFind.matches("exactly", in: messages).isEmpty)
        #expect(ChatFind.matches("$140.39", in: messages).map(\.rowId) == ["u1|b0"])

        // Right under its order card the Pay draws no bubble (the card's foot is the receipt): nothing to find.
        let args: JSONValue = ["store": "Example Store", "total": 140.39, "currency": "USD",
                               "items": [["title": "Trail Runner 2", "qty": 1, "price": 140.39]]]
        let card = ToolCall(id: "c1", name: ShoppingCards.orderTool, title: "Order", argsText: ChatJSON.stringify(args),
                            summary: nil, state: .done, durationSeconds: nil)
        let order = try #require(ShoppingCards.order(card))
        let echoed = [
            ChatMessage(id: "a1", role: .assistant, parts: [.tool(card)], timestamp: nil, rowId: 1),
            ChatMessage(id: "u1", role: .user, parts: [.text(ShoppingCards.payMessage(order))], timestamp: nil, rowId: 2),
        ]
        #expect(ChatFind.matches("140.39", in: echoed).isEmpty)
    }

    /// [rich-cards] Every card family keeps your place: a card that names its row and is acted on above the fold holds;
    /// at the newest end (or a send with no row, such as a task's Help) the chat follows the reply.
    @Test func aCardActedOnAboveTheFoldHoldsTheReadingPosition() {
        #expect(ChatViewController.cardSendHolds(rowId: "m1|products", atBottom: false))
        #expect(!ChatViewController.cardSendHolds(rowId: "m1|products", atBottom: true))
        #expect(!ChatViewController.cardSendHolds(rowId: nil, atBottom: false))
        #expect(!ChatViewController.cardSendHolds(rowId: nil, atBottom: true))
    }
}

@Suite("Cards · answers stay in their chat", .serialized)
@MainActor
struct CardWireSessionTests {
    nonisolated private static func owned(_ method: String) -> JSONValue {
        method == "session.active_list" ? ["sessions": []] : [:]
    }

    /// Shopping finding: with the chat busy elsewhere, Pay went into a thread, and the card above stayed payable.
    @Test func aCardAnswerNeverGoesOnInABusyThread() async throws {
        let h = try ChatHarness()
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        var threaded: [BusyThreadPayload] = []
        s.shouldRouteToBusyThread = { true }
        s.onBusyThreadSend = { payload in
            threaded.append(payload)
            return true
        }
        #expect(await h.open())
        s.send(pay, display: pay)
        #expect(threaded.isEmpty, "the answer stays with its card")
        #expect(h.lastUser.map { CardWire.isAnswer($0.plainText) } == true, "its bubble is in this chat")
        #expect(await waitUntil { !h.client.calls("prompt.submit").isEmpty })
        #expect(threaded.isEmpty)
    }

    /// Shopping finding: a refused Pay put its wire words in the field (and the off-screen draft), so the next send paid.
    @Test func aRefusedCardAnswerComesBackAsANoticeOnly() async throws {
        let h = try ChatHarness()
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        s.threadAfter = .milliseconds(50)
        s.ownerWaitWindow = .milliseconds(300)
        s.ownerWaitShortWindow = .milliseconds(100)
        s.silenceTimeout = .milliseconds(50)
        var threaded: [BusyThreadPayload] = []
        s.onBusyThreadSend = { payload in
            threaded.append(payload)
            return true
        }
        let center = AttachmentCenter(account: h.client.account, client: h.client)
        center.debugReset()
        AttachmentCenter.debugRegister(center)
        #expect(await h.open())
        h.client.onCall { method, _ in
            if method == "prompt.submit" { throw LiveChatSessionTests.ownedRefusal("cli") }
            return Self.owned(method)
        }
        s.send(pay, display: pay)
        #expect(await waitUntil(timeout: .seconds(3)) { !h.drafts.isEmpty })
        #expect(threaded.isEmpty, "refused in its own chat, never threaded")
        #expect(h.drafts.first?.0 == "", "no words come back to the field")
        #expect(h.drafts.first?.1.hasSuffix("Tap it again on the card.") == true)
        #expect(s.sendFailure == nil, "no “still in the box” card")
        #expect(center.draft(s.draftScope).text.isEmpty, "nothing is stored as the draft")
        #expect(!s.messages.contains { $0.role == .user && CardWire.isAnswer($0.plainText) }, "the card is live again")
    }
}
