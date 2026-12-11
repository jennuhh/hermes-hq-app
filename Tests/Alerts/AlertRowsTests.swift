// [alerts] The alert card's row: a stale relative time gives way to the message's own time, the brand tile asks only
// the app's own site, "Show Original" puts the bot's words back, a repeated notify_message draws one card, and an
// order's Pay right under its card draws no second receipt.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite("Alerts: rows, times, brand sites and echoes")
struct AlertRowsTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func sentLabel(_ date: Date, template: String = "EEEjmm") -> String {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: date)
    }

    func call(_ args: [String: JSONValue], name: String = MessageAlertCards.tool, id: String) -> ToolCall {
        ToolCall(id: id, name: name, title: name, argsText: ChatJSON.stringify(.object(args)), summary: nil, state: .done,
                 durationSeconds: nil)
    }

    func input(_ messages: [ChatMessage], expanded: Set<String> = []) -> ChatRowBuilder.Input {
        var input = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Hermes", expanded: expanded,
                                         now: now, scope: "t", modelName: nil, prompts: nil)
        input.alerts = MessageAlertRowsInput(rowReplies: MessageAlertCards.repliesByRow(messages))
        input.shopping = ShoppingCards.answers(messages)
        return input
    }

    func alertCards(_ rows: [ChatRow]) -> [MessageAlertCardRow] {
        rows.compactMap { row in
            guard case .prompt(let p) = row.kind, case .alert(let card) = p.kind else { return nil }
            return card
        }
    }

    var alertArgs: [String: JSONValue] {
        ["app": .string("Slack"), "from": .string("Wren"), "where": .string("#launch"), "when": .string("5m ago"),
         "body": .string("Can someone look at the launch checklist?")]
    }

    // MARK: Times

    @Test func aStaleRelativeTimeShowsWhenTheMessageCame() {
        let sent = now.addingTimeInterval(-3 * 86_400)
        #expect(MessageAlertCardRow.shownWhen("5m ago", sent: sent, now: now) == sentLabel(sent))
        #expect(MessageAlertCardRow.shownWhen("Just now", sent: sent, now: now) == sentLabel(sent))
        #expect(MessageAlertCardRow.shownWhen("Starts in 10 minutes", sent: sent, now: now) == sentLabel(sent))
        // A clock time stays as written: the day row above it already says which day.
        #expect(MessageAlertCardRow.shownWhen("9:12 AM", sent: sent, now: now) == "9:12 AM")
        // Within the hour a relative time is still true.
        #expect(MessageAlertCardRow.shownWhen("in 10 min", sent: now.addingTimeInterval(-600), now: now) == "in 10 min")
        // "ago" only as a word.
        #expect(MessageAlertCardRow.shownWhen("Archipelago notes", sent: sent, now: now) == "Archipelago notes")
        // Older than a week: the date, not a weekday that would read as this week's.
        let old = now.addingTimeInterval(-21 * 86_400)
        #expect(MessageAlertCardRow.shownWhen("5m ago", sent: old, now: now) == sentLabel(old, template: "MMMdjmm"))
    }

    @Test func aToolCardsStaleTimeIsTheMessagesOwn() {
        let sent = now.addingTimeInterval(-2 * 86_400)
        let m = ChatMessage(id: "m1", role: .assistant, parts: [.tool(call(alertArgs, id: "c1"))], timestamp: sent, rowId: 1)
        let cards = alertCards(ChatRowBuilder.build(input([m])))
        #expect(cards.count == 1)
        #expect(cards.first?.alert.when == sentLabel(sent))
    }

    // MARK: Brand sites

    @Test func onlyTheAppsOwnSiteIsAskedForItsIcon() {
        guard case .remote(let key, _, let site, _) = AppBrandResolver.resolve(app: "Acme Pay", linkURL: URL(string: "https://tracker.example.net/x")) else {
            Issue.record("Expected a remote spec"); return
        }
        #expect(site == nil)
        #expect(key == "brand:acmepay")

        guard case .remote(let ownKey, _, let ownSite, _) = AppBrandResolver.resolve(app: "Acme Pay", linkURL: URL(string: "https://acmepay.example/r/1")) else {
            Issue.record("Expected a remote spec"); return
        }
        #expect(ownSite?.host == "acmepay.example")
        #expect(ownKey == "brand:acmepay|acmepay.example")
        #expect(AppBrandResolver.siteNames("www.acmepay.example", app: "acmepay"))
        #expect(!AppBrandResolver.siteNames("acmepay.tracker.example", app: "acmepay"))
    }

    @Test func aDraftsTileComesFromItsSenderNotItsRecipient() throws {
        let draft = try #require(DraftCards.draft(call(["app": .string("Email"), "to": .string("juno@gmail.com"), // leak-check: ok (a Gmail recipient must not brand the tile)
                                                        "body": .string("See you at noon.")],
                                                       name: DraftCards.tool, id: "d1")))
        #expect(AppBrandResolver.resolve(draft: draft) == .firstParty(symbol: "envelope.fill", bgHex: 0x007AFF, fgHex: 0xFFFFFF))
    }

    // MARK: Rows

    @Test func showOriginalDrawsTheBotsWordsInsteadOfTheCards() {
        let text = "[Slack] Dana Reyes in #launch: Flag flipped.\n\n---\n\n[GitHub PR] acme/ios#412 by Sam Patel: Ready for review.\nhttps://github.com/acme/ios/pull/412"
        let m = ChatMessage(id: "dg2", role: .assistant, parts: [.text(text)], timestamp: nil, rowId: 1)
        let cards = alertCards(ChatRowBuilder.build(input([m])))
        #expect(!cards.isEmpty)
        for card in cards {
            #expect(MessageAlertRowsInput.originalKey(rowId: card.rowId, messageId: card.messageId) == "dg2|orig|0")
        }
        let shown = ChatRowBuilder.build(input([m], expanded: ["dg2|orig|0"]))
        #expect(alertCards(shown).isEmpty)
        #expect(shown.contains { if case .bubble(let b) = $0.kind { return b.text.contains("Flag flipped") } else { return false } })
        // A tool card has no original text to show.
        #expect(MessageAlertRowsInput.originalKey(rowId: MessageAlertCards.rowId(messageId: "m1", suffix: "c1"), messageId: "m1") == nil)
    }

    @Test func aRepeatedNotifyMessageDrawsOneCard() {
        let m = ChatMessage(id: "m1", role: .assistant,
                            parts: [.tool(call(alertArgs, id: "c1")), .tool(call(alertArgs, id: "c2"))], timestamp: nil, rowId: 1)
        #expect(alertCards(ChatRowBuilder.build(input([m]))).count == 1)
    }

    @Test func payRightUnderItsOrderCardDrawsNoSecondReceipt() throws {
        let args: [String: JSONValue] = [
            "store": .string("Example Outfitters"), "total": .number(140.39), "currency": .string("USD"),
            "items": .array([.object(["title": .string("Trail Runner 2"), "qty": .number(1), "price": .number(129.99)])]),
        ]
        let orderCall = call(args, name: ShoppingCards.orderTool, id: "o1")
        let order = try #require(ShoppingCards.order(orderCall))
        let card = ChatMessage(id: "m1", role: .assistant, parts: [.tool(orderCall)], timestamp: nil, rowId: 1)
        func mine(_ rows: [ChatRow]) -> [String] {
            rows.compactMap { row -> String? in
                guard case .bubble(let b) = row.kind, b.mine else { return nil }
                return b.text
            }
        }
        for answer in [ShoppingCards.payMessage(order), ShoppingCards.cancelMessage(order)] {
            let you = ChatMessage(id: "u1", role: .user, parts: [.text(answer)], timestamp: nil, rowId: 2)
            let rows = ChatRowBuilder.build(input([card, you]))
            #expect(mine(rows).isEmpty)
            #expect(rows.contains { if case .prompt(let p) = $0.kind, case .order = p.kind { return true } else { return false } })
        }
        // Not right under it (something else came between): the bubble draws.
        let between = ChatMessage(id: "u0", role: .user, parts: [.text("One question first")], timestamp: nil, rowId: 2)
        let pay = ChatMessage(id: "u1", role: .user, parts: [.text(ShoppingCards.payMessage(order))], timestamp: nil, rowId: 3)
        #expect(mine(ChatRowBuilder.build(input([card, between, pay]))).contains("Pay $140.39"))
    }
}
