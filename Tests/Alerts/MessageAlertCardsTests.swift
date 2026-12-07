// [alerts] Rich incoming Slack / external channel notification cards (HermesKit/Alerts/MessageAlertCards.swift, App/Alerts):
// structured tool calls, plain-text Slack notification extraction, non-match safety guards, cron & plugin card paths,
// quick reply wire codec, positional reply state, ChatRowBuilder integration, layout geometry, and add-on handshake.
// Made-up stand-ins only.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite("Alerts: rich incoming Slack and channel notification cards")
struct MessageAlertCardsTests {
    var slackArgs: [String: JSONValue] {
        [
            "app": .string("Slack"),
            "workspace": .string("Acme"),
            "from": .string("Dana Reyes"),
            "where": .string("#launch"),
            "when": .string("11:03 AM"),
            "badge": .string("Mention"),
            "body": .string("We're ready to flip the feature flag for the pilot workspace."),
            "attachments": .array([
                .object(["name": .string("Q3_Checklist.pdf"), "note": .string("2 pages")]),
            ]),
            "reactions": .array([
                .object(["emoji": .string("🚀"), "count": .number(3)]),
                .string("👀 2"),
            ]),
            "thread": .array([
                .object(["from": .string("Alex Rivera"), "when": .string("10:50 AM"), "text": .string("Staging looks green.")]),
                .object(["from": .string("Dana Reyes"), "when": .string("11:03 AM"), "text": .string("Ready to flip the flag.")]),
            ]),
            "link": .object(["title": .string("Open in Slack"), "url": .string("https://acme.slack.com/archives/C0123/p1700000000123456")]),
        ]
    }

    func toolCall(_ args: [String: JSONValue], name: String = MessageAlertCards.tool, id: String = "c1",
                  state: ToolCall.State = .done) -> ToolCall {
        ToolCall(id: id, name: name, title: "Slack notification", argsText: ChatJSON.stringify(.object(args)),
                 summary: nil, state: state, durationSeconds: nil)
    }

    func makeInput(_ messages: [ChatMessage], expanded: Set<String> = [], replying: String? = nil) -> ChatRowBuilder.Input {
        var input = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Hermes", expanded: expanded,
                                         now: Date(), scope: "t", modelName: nil, prompts: nil)
        input.alerts = MessageAlertRowsInput(rowReplies: MessageAlertCards.repliesByRow(messages), replying: replying)
        return input
    }

    func alertRows(in messages: [ChatMessage], expanded: Set<String> = [], replying: String? = nil) -> [(ChatRow, MessageAlertCardRow)] {
        ChatRowBuilder.build(makeInput(messages, expanded: expanded, replying: replying)).compactMap { row in
            guard case .prompt(let p) = row.kind, case .alert(let card) = p.kind else { return nil }
            return (row, card)
        }
    }

    // MARK: Structured Tool Parsing

    @Test func structuredToolCallParsesAllRichFields() throws {
        let alert = try #require(MessageAlertCards.parse(toolCall(slackArgs)))
        #expect(alert.app == "Slack")
        #expect(alert.workspace == "Acme")
        #expect(alert.from == "Dana Reyes")
        #expect(alert.place == "#launch")
        #expect(alert.when == "11:03 AM")
        #expect(alert.badge == "Mention")
        #expect(alert.body == "We're ready to flip the feature flag for the pilot workspace.")
        #expect(alert.attachments == [MessageAlertCards.Attachment(name: "Q3_Checklist.pdf", note: "2 pages")])
        #expect(alert.reactions == [
            MessageAlertCards.Reaction(emoji: "🚀", count: 3),
            MessageAlertCards.Reaction(emoji: "👀", count: 2),
        ])
        #expect(alert.thread.count == 2)
        #expect(alert.link?.title == "Open in Slack")
        #expect(alert.link?.url.absoluteString == "https://acme.slack.com/archives/C0123/p1700000000123456")
        #expect(alert.isSlack)
        #expect(alert.replyDestination == "Dana Reyes in #launch")
        #expect(MessageAlertCards.initials(for: "Dana Reyes") == "DR")
        #expect(MessageAlertCards.headerDetail(alert) == "Acme · #launch")
    }

    @Test func slackToolAliasDefaultsAppToSlackAndInfersWorkspaceFromURL() throws {
        let minimal: [String: JSONValue] = [
            "from": .string("Marcus Chen"),
            "channel": .string("#mobile"),
            "message": .string("Build passed in <#C99|mobile> — <!here> ready to test!"),
            "url": .string("https://acme-labs.slack.com/archives/C99/p1700000000000001"),
        ]
        let alert = try #require(MessageAlertCards.parse(toolCall(minimal, name: MessageAlertCards.slackTool)))
        #expect(alert.app == "Slack")
        #expect(alert.workspace == "Acme Labs")
        #expect(alert.from == "Marcus Chen")
        #expect(alert.place == "#mobile")
        #expect(alert.body == "Build passed in #mobile — @here ready to test!")
        #expect(alert.link?.title == "Open in Slack")
    }

    @Test func unsafeAndNonHTTPSLinksAreDropped() throws {
        var bad = slackArgs
        bad["link"] = .object(["title": .string("Evil"), "url": .string("http://example.com/slack")])
        let a1 = try #require(MessageAlertCards.parse(toolCall(bad)))
        #expect(a1.link == nil)

        bad["link"] = .object(["title": .string("Loopback"), "url": .string("https://127.0.0.1/slack")])
        let a2 = try #require(MessageAlertCards.parse(toolCall(bad)))
        #expect(a2.link == nil)

        bad["link"] = .object(["title": .string("JS"), "url": .string("javascript:alert(1)")])
        let a3 = try #require(MessageAlertCards.parse(toolCall(bad)))
        #expect(a3.link == nil)
    }

    @Test func failedOrEmptyToolCallProducesNoCard() {
        #expect(MessageAlertCards.parse(toolCall(slackArgs, state: .failed)) == nil)
        #expect(MessageAlertCards.parse(toolCall(["app": .string("Slack")])) == nil)
    }

    // MARK: Plain-Text Slack Notification Extraction

    @Test func plainTextMarkdownSlackNotificationExtractsCleanly() throws {
        let text = """
        Heads up — Dana pinged you while you were away:

        💬 **New Slack mention** from **Dana Reyes** in **#launch** (11:03 AM)
        > We're ready to flip the feature flag for the pilot workspace.
        [Open in Slack](https://acme.slack.com/archives/C0123/p1700000000123456)
        """
        let extracted = try #require(MessageAlertCards.extractPlainText(text))
        #expect(extracted.before == "Heads up — Dana pinged you while you were away:")
        #expect(extracted.after.isEmpty)
        #expect(extracted.alert.app == "Slack")
        #expect(extracted.alert.workspace == "Acme")
        #expect(extracted.alert.from == "Dana Reyes")
        #expect(extracted.alert.place == "#launch")
        #expect(extracted.alert.when == "11:03 AM")
        #expect(extracted.alert.badge == "Mention")
        #expect(extracted.alert.body == "We're ready to flip the feature flag for the pilot workspace.")
        #expect(extracted.alert.link?.title == "Open in Slack")
        #expect(extracted.alert.link?.url.absoluteString == "https://acme.slack.com/archives/C0123/p1700000000123456")
    }

    @Test func plainTextKeyValueAndBracketAndDotFormatsExtractCleanly() throws {
        let kv = """
        **Slack Notification**
        From: Alex Rivera
        Channel: #engineering
        Time: 2:15 PM
        Attachment: crash.log

        > Memory usage spiked on worker-2 after the 2pm deploy.
        https://acme.slack.com/archives/C99/p1700000000111111
        """
        let ex1 = try #require(MessageAlertCards.extractPlainText(kv))
        #expect(ex1.alert.from == "Alex Rivera")
        #expect(ex1.alert.place == "#engineering")
        #expect(ex1.alert.when == "2:15 PM")
        #expect(ex1.alert.attachments.first?.name == "crash.log")
        #expect(ex1.alert.body == "Memory usage spiked on worker-2 after the 2pm deploy.")
        #expect(ex1.alert.link != nil)

        let bracket = "[Slack DM] Marcus Chen: Are we still on for 3pm?"
        let ex2 = try #require(MessageAlertCards.extractPlainText(bracket))
        #expect(ex2.alert.from == "Marcus Chen")
        #expect(ex2.alert.place == "DM")
        #expect(ex2.alert.badge == "DM")
        #expect(ex2.alert.body == "Are we still on for 3pm?")

        let dot = "Slack · Elena Vance · #design · 9:40 AM\nUpdated the header spacing in Figma."
        let ex3 = try #require(MessageAlertCards.extractPlainText(dot))
        #expect(ex3.alert.from == "Elena Vance")
        #expect(ex3.alert.place == "#design")
        #expect(ex3.alert.when == "9:40 AM")
        #expect(ex3.alert.body == "Updated the header spacing in Figma.")

        let natural = """
        **Dana Reyes** mentioned you in **#launch** on Slack:
        > Can you approve the release notes?
        """
        let ex4 = try #require(MessageAlertCards.extractPlainText(natural))
        #expect(ex4.alert.from == "Dana Reyes")
        #expect(ex4.alert.place == "#launch")
        #expect(ex4.alert.badge == "Mention")
        #expect(ex4.alert.body == "Can you approve the release notes?")
    }

    @Test func ordinaryProseMentioningSlackDoesNotBecomeAnAlertCard() {
        let nonMatches = [
            "I checked Slack and there is nothing urgent right now.",
            "Sent your reply to Dana on Slack.",
            "Sure, I can send that message to #launch on Slack whenever you're ready.",
            "No new Slack messages since this morning.",
            "Your Slack draft for #finance is ready to review.",
            "Here's how to set up Slack webhooks:\n1. Go to api.slack.com\n2. Create an app",
            "```json\n{\"slack\": \"hello\"}\n```",
            "See https://acme.slack.com/archives/C1/p1 for historical context on why we picked SQLite.",
        ]
        for sample in nonMatches {
            #expect(MessageAlertCards.extractPlainText(sample) == nil, "Should not classify as Slack alert: \(sample)")
        }
    }

    // MARK: Wire Codec, Positional Replies & ChatRowBuilder

    @Test func quickReplyWireCodecRoundTripsAndTracksDeliveryState() throws {
        let alert = try #require(MessageAlertCards.parse(toolCall(slackArgs)))
        let wire = MessageAlertCards.replyMessage(alert, text: "Yes, go ahead!\nShip it.")
        #expect(wire.hasPrefix("[Hermes HQ alert \(alert.id): reply]"))

        let parsed = try #require(MessageAlertCards.reply(in: wire))
        #expect(parsed.id == alert.id)
        #expect(parsed.text == "Yes, go ahead!\nShip it.")
        #expect(MessageAlertCards.bubbleWords(wire) == "Yes, go ahead!\nShip it.")
        #expect(RosterPreview.cardBubbleWords(wire) == "Yes, go ahead!\nShip it.")

        // Repeat alerts get positional rowId attribution so replying to the second doesn't mark the first.
        let m1 = ChatMessage(id: "m1", role: .assistant, parts: [.tool(toolCall(slackArgs, id: "c1"))], timestamp: nil, rowId: 1)
        let m2 = ChatMessage(id: "m2", role: .assistant, parts: [.tool(toolCall(slackArgs, id: "c2"))], timestamp: nil, rowId: 2)
        var u1 = ChatMessage(id: "u1", role: .user, parts: [.text(wire)], timestamp: nil, rowId: 3)
        u1.isPending = true

        let map = MessageAlertCards.repliesByRow([m1, m2, u1])
        #expect(map[MessageAlertCards.rowId(messageId: "m1", suffix: "c1")] == nil)
        #expect(map[MessageAlertCards.rowId(messageId: "m2", suffix: "c2")] == MessageAlertCards.RowReply(text: "Yes, go ahead!\nShip it.", delivery: .sending))

        let built = ChatRowBuilder.build(makeInput([m1, m2, u1]))
        let userBubbles = built.compactMap { row -> BubbleRow? in
            if case .bubble(let b) = row.kind, b.mine { return b }
            return nil
        }
        #expect(userBubbles.first?.text == "Yes, go ahead!\nShip it.")
    }

    @Test func plainTextAssistantAndCronMessagesBuildRichAlertRows() throws {
        let plainMsg = ChatMessage(
            id: "a1",
            role: .assistant,
            parts: [.text("Heads up:\n\n💬 **New Slack DM** from **Dana Reyes** (11:03 AM)\n> Are we good to ship?\n[Open in Slack](https://acme.slack.com/archives/D1/p1)")],
            timestamp: nil,
            rowId: 10
        )
        let rows = ChatRowBuilder.build(makeInput([plainMsg]))
        #expect(rows.contains { if case .bubble(let b) = $0.kind, b.text == "Heads up:" { return true }; return false })
        let cards = alertRows(in: [plainMsg])
        #expect(cards.count == 1)
        let firstCard = try #require(cards.first)
        #expect(firstCard.1.alert.from == "Dana Reyes")
        #expect(firstCard.1.alert.badge == "DM")

        // Streaming messages stay plain until settled to avoid flickering mid-stream.
        var streaming = plainMsg
        streaming.isStreaming = true
        #expect(alertRows(in: [streaming]).isEmpty)

        // Cron delivery containing a Slack notification upgrades to a rich alert card.
        var cron = ChatMessage(id: "cr1", role: .user, parts: [.text("[Slack] Dana Reyes in #launch: Ready to flip the flag.")], timestamp: nil, rowId: 11)
        cron.sender = ChatSender(key: "cron:otto", name: "Otto", head: nil, profile: "otto", colorHex: nil)
        cron.job = "slack-watch"
        let cronCards = alertRows(in: [cron])
        #expect(cronCards.count == 1)
        let firstCronCard = try #require(cronCards.first)
        #expect(firstCronCard.1.alert.place == "#launch")
    }

    @Test func pluginCardWithSlackAlertDirectiveBuildsRichAlertRow() {
        var sys = ChatMessage(id: "pc1", role: .system, parts: [.text("Ready to roll out.")], timestamp: nil, rowId: 12)
        sys.pluginCard = PluginCard(
            pluginId: "slack-watcher",
            cardId: "evt-1",
            directiveName: "notify_message",
            directiveAttrs: ["app": "Slack", "from": "Dana Reyes", "where": "#launch", "when": "11:05 AM"]
        )
        let cards = alertRows(in: [sys])
        #expect(cards.count == 1)
        #expect(cards[0].1.alert.from == "Dana Reyes")
        #expect(cards[0].1.alert.body == "Ready to roll out.")
    }

    // MARK: Layout & Accessibility

    @Test func layoutProducesValidNonOverlappingGeometryAtStandardAndAXSizes() throws {
        let alert = try #require(MessageAlertCards.parse(toolCall(slackArgs)))
        let card = MessageAlertCardRow(alert: alert, rowId: "m1|alertc1", messageId: "m1",
                                       reply: MessageAlertCards.RowReply(text: "Ship it!", delivery: .sent))

        for (width, category): (CGFloat, UIContentSizeCategory) in [
            (375, .large),
            (320, .accessibilityExtraExtraExtraLarge),
            (720, .large),
        ] {
            let layout = MessageAlertCardLayout.make(card, gap: 6, width: width, category: category)
            #expect(layout.height > 120)
            guard case .prompt(let p) = layout.content, let g = p.alert, let cardFrame = p.cardFrame else {
                Issue.record("Expected prompt alert layout")
                return
            }
            #expect(cardFrame.width > 0 && cardFrame.height > 0)
            #expect(cardFrame.maxY < layout.height)
            #expect(g.brandFrame != nil)
            #expect(g.avatar != nil)
            #expect(g.accentBar != nil)
            #expect(g.chips.count == 1)
            #expect(g.reactionPills.count == 2)
            #expect(g.threadToggle != nil)
            #expect(g.buttons.count == 2)
            #expect(!p.accessibility.isEmpty)
            if category.isAccessibilityCategory {
                #expect(g.stacked)
                #expect(g.buttons[0].1.maxY < g.buttons[1].1.minY)
            } else if width >= 375 {
                // Both buttons fit within the card width without intersecting.
                #expect(!g.buttons[0].1.intersects(g.buttons[1].1))
            }
        }
    }

    // MARK: Add-on Handshake

    @Test func addOnHandshakeFlagsAndWholeArgsPreservation() {
        #expect(MessageAlertCards.cardsUntold(["alertCards": true]))
        #expect(!MessageAlertCards.cardsUntold(["alertCards": true, "alertCardsShown": true]))
        #expect(!MessageAlertCards.cardsUntold(["alertCards": false]))
        #expect(PushPolicy.alertCardsKnown(["alertCards": true]))
        #expect(!PushPolicy.alertCardsKnown([:]))

        #expect(MessageAlertCards.wholeArgsText(name: MessageAlertCards.tool, args: slackArgs) != nil)
        #expect(MessageAlertCards.wholeArgsText(name: MessageAlertCards.slackTool, args: slackArgs) != nil)
        #expect(MessageAlertCards.wholeArgsText(name: "terminal", args: slackArgs) == nil)
    }
}
