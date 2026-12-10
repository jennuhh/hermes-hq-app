// [alerts] Rich incoming Slack / external channel notification cards (HermesKit/Alerts/MessageAlertCards.swift, App/Alerts):
// structured tool calls, plain-text Slack notification extraction, non-match safety guards, cron & plugin card paths,
// quick reply wire codec, positional reply state, ChatRowBuilder integration, layout geometry, and add-on handshake.
// Made-up stand-ins only.

import CryptoKit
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

        // [alerts] The same message alerted twice is one message: a reply marks every earlier card with its id, so
        // neither copy keeps inviting Reply. A re-alert after the reply stays open (it may be a new occurrence).
        let m1 = ChatMessage(id: "m1", role: .assistant, parts: [.tool(toolCall(slackArgs, id: "c1"))], timestamp: nil, rowId: 1)
        let m2 = ChatMessage(id: "m2", role: .assistant, parts: [.tool(toolCall(slackArgs, id: "c2"))], timestamp: nil, rowId: 2)
        var u1 = ChatMessage(id: "u1", role: .user, parts: [.text(wire)], timestamp: nil, rowId: 3)
        u1.isPending = true

        let sending = MessageAlertCards.RowReply(text: "Yes, go ahead!\nShip it.", delivery: .sending)
        let map = MessageAlertCards.repliesByRow([m1, m2, u1])
        #expect(map[MessageAlertCards.rowId(messageId: "m1", suffix: "c1")] == sending)
        #expect(map[MessageAlertCards.rowId(messageId: "m2", suffix: "c2")] == sending)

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

        // Cron hand-off rows stay compact 1-line disclosure rows so scheduled checks never duplicate the bot's reply below.
        var cron = ChatMessage(
            id: "cr1",
            role: .user,
            parts: [.text("**#1920 · Dana Reyes · Acme Slack**\nDana is waiting for the onboarding contact today at 4pm.\n[Open DM](https://acme.slack.com/archives/D1/p1)")],
            timestamp: nil,
            rowId: 11
        )
        cron.sender = ChatSender(key: "cron:otto", name: "Otto", head: nil, profile: "otto", colorHex: nil)
        cron.job = "Urgent check"
        let assistantReply = ChatMessage(
            id: "a2",
            role: .assistant,
            parts: [.text("⚡ Dana Reyes is waiting on Slack for the onboarding contact she needs before 4pm.\n[Open DM](https://acme.slack.com/archives/D1/p1)")],
            timestamp: nil,
            rowId: 12
        )
        let pairRows = ChatRowBuilder.build(makeInput([cron, assistantReply]))
        let cronDisclosureRows = pairRows.filter { if case .backgroundResult(let b) = $0.kind, b.cron { return true }; return false }
        #expect(cronDisclosureRows.count == 1)
        let pairCards = alertRows(in: [cron, assistantReply])
        #expect(pairCards.count == 1)
        #expect(pairCards[0].0.messageId == "a2")
        #expect(MessageAlertCards.alerts(in: cron).isEmpty)

        // When the bot decides a scheduled check needs nothing ([SILENT]), zero alert cards appear.
        let silentReply = ChatMessage(id: "a3", role: .assistant, parts: [.text("[SILENT]")], timestamp: nil, rowId: 13)
        #expect(alertRows(in: [cron, silentReply]).isEmpty)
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
            #expect(layout.height > 100)
            guard case .prompt(let p) = layout.content, let g = p.alert, let cardFrame = p.cardFrame else {
                Issue.record("Expected prompt alert layout")
                return
            }
            #expect(cardFrame.width > 0 && cardFrame.height > 0)
            #expect(cardFrame.maxY < layout.height)
            #expect(g.brandFrame != nil)
            #expect(g.accentBar != nil)
            // [quiet-card] files and reactions are one grey line of words, not chips and pills.
            #expect(g.foot == MessageAlertCardLayout.footLine(alert))
            #expect(!g.foot.isEmpty && alert.attachments.allSatisfy { g.foot.contains($0.name) })
            #expect(alert.reactions.allSatisfy { g.foot.contains($0.label) })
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

    // MARK: Multi-Service Structured Tool & Action Semantics

    @Test func structuredToolsAcrossAllCategoriesInferAppSeverityMetaAndActions() throws {
        // 1. Calendar alert with Zoom link -> Join Zoom + Respond action + attendees meta
        let calCall = toolCall([
            "app": .string("Google Calendar"),
            "from": .string("Dana Reyes"),
            "where": .string("Conference Room B"),
            "when": .string("2:00 PM – 2:30 PM"),
            "badge": .string("Reminder"),
            "title": .string("Design Review"),
            "body": .string("Walkthrough of card surfaces."),
            "attendees": .array([.string("Dana Reyes"), .string("Alex Rivera")]),
            "url": .string("https://zoom.us/j/1234567890"),
        ], name: "calendar_alert", id: "cal1")
        let cal = try #require(MessageAlertCards.parse(calCall))
        #expect(cal.app == "Google Calendar")
        #expect(cal.category == .calendar)
        #expect(cal.severity == .warning)
        #expect(cal.action == .respond)
        #expect(cal.isMeetingLink)
        #expect(cal.link?.title == "Join Zoom")
        #expect(cal.meta.contains { $0.label == "Attendees" && $0.value.contains("Dana Reyes") })

        // 2. GitHub CI failure -> critical + Investigate action + branch/status meta
        let ciCall = toolCall([
            "where": .string("acme/ios-app#412"),
            "badge": .string("CI Failed"),
            "title": .string("iOS Unit Tests failed on main"),
            "body": .string("MessageAlertCardsTests exited with status 1."),
            "branch": .string("main"),
            "url": .string("https://github.com/acme/ios-app/actions/runs/99"),
        ], name: "github_notification", id: "gh1")
        let ci = try #require(MessageAlertCards.parse(ciCall))
        #expect(ci.app == "GitHub")
        #expect(ci.category == .issue)
        #expect(ci.severity == .critical)
        #expect(ci.action == .investigate)
        #expect(ci.link?.title == "Open in GitHub")
        #expect(ci.meta.contains { $0.label == "Branch" && $0.value == "main" })

        // 3. Sentry incident via generic `notify_message` without `app` -> infers Sentry from URL!
        let sentryCall = toolCall([
            "workspace": .string("Production"),
            "where": .string("ios-gateway"),
            "badge": .string("Incident"),
            "body": .string("TypeError: Cannot read properties of undefined"),
            "events": .number(42),
            "env": .string("prod-us"),
            "url": .string("https://acme.sentry.io/issues/99123"),
        ], name: MessageAlertCards.tool, id: "se1")
        let sentry = try #require(MessageAlertCards.parse(sentryCall))
        #expect(sentry.app == "Sentry")
        #expect(sentry.category == .ops)
        #expect(sentry.severity == .critical)
        #expect(sentry.action == .investigate)
        #expect(sentry.meta.count == 2)

        // 4. Generic notification with no app/URL never falsely defaults to Slack
        let genericCall = toolCall([
            "title": .string("Backup Complete"),
            "body": .string("Nightly snapshot verified."),
            "replyable": .bool(false),
        ], name: "notification_card", id: "gen1")
        let generic = try #require(MessageAlertCards.parse(genericCall))
        #expect(generic.app == "Notification")
        #expect(!generic.isSlack)
        #expect(generic.action == .none)

        // 5. Email provider inferred from sender domain when app is generic "Email"
        let mailCall = toolCall([
            "app": .string("Email"),
            "from": .string("alex@gmail.com"), // leak-check: ok (tests Gmail domain inference)
            "subject": .string("Q4 Sign-off"),
            "body": .string("Looks great on our side."),
        ], name: "email_notification", id: "em1")
        let mail = try #require(MessageAlertCards.parse(mailCall))
        #expect(mail.app == "Gmail")
        #expect(mail.category == .email)
        #expect(mail.action == .reply)
    }

    @Test func plainTextExtractionCoversEmailMessagingCalendarCodeOpsCommerceAndCalls() throws {
        // Gmail
        let gmailText = """
        📧 **New Gmail** from Alex Rivera (2m ago)
        Subject: Q4 Launch Sign-off
        > Can you review the final numbers before 3pm?
        [Open in Gmail](https://mail.google.com/mail/u/0/#inbox/abc123)
        """
        let gmail = try #require(MessageAlertCards.extractPlainText(gmailText)).alert
        #expect(gmail.app == "Gmail")
        #expect(gmail.from == "Alex Rivera")
        #expect(gmail.when == "2m ago")
        #expect(gmail.title == "Q4 Launch Sign-off")
        #expect(gmail.body == "Can you review the final numbers before 3pm?")
        #expect(gmail.category == .email)
        #expect(gmail.action == .reply)
        #expect(gmail.link?.title == "Open in Gmail")

        // Discord
        let discordText = "[Discord] Maya Lin in #design (11:05 AM): Uploaded the refreshed app icons.\nhttps://discord.com/channels/100/200/300"
        let discord = try #require(MessageAlertCards.extractPlainText(discordText)).alert
        #expect(discord.app == "Discord")
        #expect(discord.from == "Maya Lin")
        #expect(discord.place == "#design")
        #expect(discord.when == "11:05 AM")
        #expect(discord.body == "Uploaded the refreshed app icons.")
        #expect(discord.link?.title == "Open in Discord")

        // Microsoft Teams
        let teamsText = "🟣 **Microsoft Teams** · Dana Reyes · Engineering\nAre we still on for the 3pm sync?"
        let teams = try #require(MessageAlertCards.extractPlainText(teamsText)).alert
        #expect(teams.app == "Microsoft Teams")
        #expect(teams.from == "Dana Reyes")
        #expect(teams.place == "Engineering")
        #expect(teams.body == "Are we still on for the 3pm sync?")

        // iMessage
        let imsgText = "💬 **New iMessage** from Jordan Kim (11:14 AM): Running 5 minutes late, grab me a coffee?"
        let imsg = try #require(MessageAlertCards.extractPlainText(imsgText)).alert
        #expect(imsg.app == "iMessage")
        #expect(imsg.from == "Jordan Kim")
        #expect(imsg.when == "11:14 AM")
        #expect(imsg.body == "Running 5 minutes late, grab me a coffee?")

        // Calendar / Zoom
        let calText = """
        📅 **Meeting in 10 min** — Design Review (2:00 PM – 2:30 PM)
        Attendees: Dana Reyes, Alex Rivera
        Location: Conference Room B
        [Join Zoom](https://zoom.us/j/1234567890)
        """
        let cal = try #require(MessageAlertCards.extractPlainText(calText)).alert
        #expect(cal.category == .calendar)
        #expect(cal.badge == "Meeting")
        #expect(cal.when == "2:00 PM – 2:30 PM")
        #expect(cal.place == "Conference Room B")
        #expect(cal.body == "Design Review")
        #expect(cal.isMeetingLink)
        #expect(cal.action == .respond)
        #expect(cal.meta.contains { $0.label == "Attendees" })

        // GitHub PR Review
        let ghText = """
        🐙 **GitHub Review Requested** — `acme/ios-app#412` by Sam Patel
        Branch: fix/card-layout
        > Ready for another pass on the dark mode shadows.
        https://github.com/acme/ios-app/pull/412
        """
        let gh = try #require(MessageAlertCards.extractPlainText(ghText)).alert
        #expect(gh.app == "GitHub")
        #expect(gh.badge == "Review")
        #expect(gh.place == "acme/ios-app#412")
        #expect(gh.from == "Sam Patel")
        #expect(gh.body == "Ready for another pass on the dark mode shadows.")
        #expect(gh.meta.contains { $0.label == "Branch" && $0.value == "fix/card-layout" })
        #expect(gh.link?.title == "Open in GitHub")

        // Linear Assigned
        let linearText = "[Linear] ENG-204 assigned to you by Priya Shah: Fix dark mode card shadow\nhttps://linear.app/acme/issue/ENG-204"
        let linear = try #require(MessageAlertCards.extractPlainText(linearText)).alert
        #expect(linear.app == "Linear")
        #expect(linear.place == "ENG-204")
        #expect(linear.from == "Priya Shah")
        #expect(linear.badge == "Assigned")
        #expect(linear.body == "Fix dark mode card shadow")

        // Sentry Production Alert
        let sentryText = """
        🚨 **Sentry Alert** — Production (`ios-gateway`)
        TypeError: Cannot read properties of undefined (42 events in 5m)
        https://acme.sentry.io/issues/99123
        """
        let sentry = try #require(MessageAlertCards.extractPlainText(sentryText)).alert
        #expect(sentry.app == "Sentry")
        #expect(sentry.workspace == "Production")
        #expect(sentry.place == "ios-gateway")
        #expect(sentry.severity == .critical)
        #expect(sentry.action == .investigate)
        #expect(sentry.link?.title == "Open in Sentry")

        // Vercel Deploy Failed
        let vercelText = """
        **Vercel Deploy Failed** — `hermes-web` (main)
        Build exited with code 1 in 48s
        https://vercel.com/acme/hermes-web/deployments/dpl_123
        """
        let vercel = try #require(MessageAlertCards.extractPlainText(vercelText)).alert
        #expect(vercel.app == "Vercel")
        #expect(vercel.badge == "Deploy Failed")
        #expect(vercel.severity == .critical)
        #expect(vercel.action == .investigate)

        // Stripe Dispute (KV-only with Reason promoted to body)
        let stripeText = """
        💳 **Stripe Dispute** — Northwind Labs
        Amount: $149.00
        Due: Dec 14
        Reason: Unrecognized charge
        https://dashboard.stripe.com/disputes/dp_123
        """
        let stripe = try #require(MessageAlertCards.extractPlainText(stripeText)).alert
        #expect(stripe.app == "Stripe")
        #expect(stripe.badge == "Dispute")
        #expect(stripe.severity == .critical)
        #expect(stripe.action == .followUp)
        #expect(stripe.body == "Unrecognized charge")
        #expect(stripe.meta.contains { $0.label == "Amount" && $0.value == "$149.00" })
        #expect(stripe.meta.contains { $0.label == "Due" && $0.value == "Dec 14" })

        // Voicemail
        let vmText = "📞 **New Voicemail** from Alex Rivera (10:15 AM): Hey, call me back when you get a minute about Tuesday's flight."
        let vm = try #require(MessageAlertCards.extractPlainText(vmText)).alert
        #expect(vm.app == "Voicemail")
        #expect(vm.badge == "Voicemail")
        #expect(vm.from == "Alex Rivera")
        #expect(vm.category == .call)
    }

    @Test func multiAlertDigestAndCronBatchesEmitIndependentRichCards() throws {
        let digest = """
        While you were away — 3 new notifications:

        [Discord] Maya Lin in #design (11:05 AM): Uploaded the refreshed app icons.
        https://discord.com/channels/100/200/300

        ---

        [Linear] ENG-204 assigned to you by Priya Shah: Fix dark mode card shadow
        https://linear.app/acme/issue/ENG-204

        ---

        💬 **New iMessage** from Jordan Kim (11:19 AM): Running 5 minutes late!
        """
        let msg = ChatMessage(id: "dg1", role: .assistant, parts: [.text(digest)], timestamp: nil, rowId: 20)
        let rows = ChatRowBuilder.build(makeInput([msg]))
        #expect(rows.contains { if case .bubble(let b) = $0.kind, b.text.contains("3 new notifications") { return true }; return false })
        let cards = alertRows(in: [msg])
        #expect(cards.count == 3)
        #expect(cards.map(\.1.alert.app) == ["Discord", "Linear", "iMessage"])

        // Multi-alert assistant batch builds 2 distinct alert rows with independent action tracking.
        let batchMsg = ChatMessage(
            id: "dg2",
            role: .assistant,
            parts: [.text("[Slack] Dana Reyes in #launch: Flag flipped.\n\n---\n\n[GitHub PR] acme/ios#412 by Sam Patel: Ready for review.\nhttps://github.com/acme/ios/pull/412")],
            timestamp: nil,
            rowId: 21
        )
        let batchCards = alertRows(in: [batchMsg])
        #expect(batchCards.count == 2)
        #expect(batchCards[0].0.id != batchCards[1].0.id)

        // Replying to the second card marks only the second card, and does not count as a normal human turn for DraftCards.
        let replyWire = MessageAlertCards.replyMessage(batchCards[1].1.alert, text: "LGTM, approving now!")
        let replyMsg = ChatMessage(id: "u-batch-r", role: .user, parts: [.text(replyWire)], timestamp: nil, rowId: 22)
        #expect(!DraftCards.isNormalHumanTurn(replyMsg))
        let afterReply = alertRows(in: [batchMsg, replyMsg])
        #expect(afterReply[0].1.reply == nil)
        #expect(afterReply[1].1.reply?.text == "LGTM, approving now!")
    }

    @Test func midParagraphActionLinkAndBulletedSlackSparkDigestExtractCleanly() throws {
        // Paragraph 1 ends with [Open DM], paragraph 2 adds bot follow-up advice with no links.
        let twoParaAlert = """
        **Dana Reyes** asked on Slack how to structure the partner payout sheet before tomorrow's review. [Open DM](https://acme.slack.com/archives/D10/p100)

        A clean way to frame it is a flat base tier plus a monthly milestone bonus so Finance can reconcile it in one row.
        """
        let singleBatch = try #require(MessageAlertCards.extractPlainTextBatch(twoParaAlert))
        #expect(singleBatch.alerts.count == 1)
        let slackCard = singleBatch.alerts[0]
        #expect(slackCard.app == "Slack")
        #expect(slackCard.workspace == "Acme")
        #expect(slackCard.from == "Dana Reyes")
        #expect(slackCard.place == "DM")
        #expect(slackCard.link?.title == "Open DM")
        #expect(slackCard.note.contains("partner payout sheet"))
        #expect(slackCard.note.contains("flat base tier"))
        #expect(!slackCard.note.contains("Open DM"))

        // Multi-bullet assistant digest combining Slack + Spark email links strips stray bullets cleanly.
        let bulletDigest = """
        - **Dana Reyes** posted in #ops asking whether the staging migration window moved. [Open message](https://acme.slack.com/archives/C20/p200)

        - **Elena Vance** emailed about the vendor renewal deadline on Friday afternoon. [Open in Spark](https://sparkmailapp.com/dpl/example-thread-1)
        """
        let multiBatch = try #require(MessageAlertCards.extractPlainTextBatch(bulletDigest))
        #expect(multiBatch.alerts.count == 2)
        #expect(multiBatch.alerts[0].app == "Slack")
        #expect(multiBatch.alerts[0].from == "Dana Reyes")
        #expect(multiBatch.alerts[0].place == "#ops")
        #expect(multiBatch.alerts[0].link?.title == "Open message")
        #expect(!multiBatch.alerts[0].note.hasPrefix("- "))
        #expect(multiBatch.alerts[1].app == "Spark")
        #expect(multiBatch.alerts[1].category == .email)
        #expect(multiBatch.alerts[1].from == "Elena Vance")
        #expect(multiBatch.alerts[1].link?.title == "Open in Spark")
        #expect(!multiBatch.alerts[1].note.hasPrefix("- "))
        #expect(AppBrandResolver.resolve(alert: multiBatch.alerts[1]) != nil)
    }

    @Test func ordinaryProseAcrossAllServicesNeverFalselyBecomesAnAlertCard() {
        let nonMatches = [
            "I sent the email in Gmail and closed the GitHub PR.",
            "No new GitHub notifications or Linear issues since this morning.",
            "Notion — a collaborative workspace tool for notes and wikis.",
            "[x] Finished testing Discord and Slack webhooks",
            "I scheduled the Google Calendar meeting for 2:00 PM tomorrow.",
            "I checked Sentry and Datadog — everything looks green.",
            "Done — deployed to Vercel and notified the team in Microsoft Teams.",
            "Here's how to connect Stripe webhooks to your backend.",
            "This change should spark a good discussion during planning.",
            "| Service | Status |\n| --- | --- |\n| GitHub | OK |",
        ]
        for sample in nonMatches {
            #expect(MessageAlertCards.extractPlainTextBatch(sample) == nil, "Should not classify as alert: \(sample)")
        }
    }

    @Test func nonSlackPluginCardsAndBrandIconsResolveCleanly() throws {
        var sys = ChatMessage(id: "pc-gh", role: .system, parts: [.text("Checks failed on main.")], timestamp: nil, rowId: 30)
        sys.pluginCard = PluginCard(
            pluginId: "github-watcher",
            cardId: "evt-gh-1",
            directiveName: "github_notification",
            directiveAttrs: ["where": "acme/ios-app#412", "badge": "CI Failed", "url": "https://github.com/acme/ios-app/pull/412"]
        )
        let cards = alertRows(in: [sys])
        #expect(cards.count == 1)
        let card = try #require(cards.first).1
        #expect(card.alert.app == "GitHub")
        #expect(card.alert.action == .investigate)
        #expect(card.alert.severity == .critical)

        // Brand resolution covers expanded catalog services & system tiles
        for appName in ["Sentry", "Vercel", "Stripe", "Discord", "Linear", "Spark", "Google Calendar", "Google Meet", "Zoom", "iMessage", "Voicemail", "Missed Call", "Notification"] {
            let alert = MessageAlertCards.Alert(id: "n-00000000", app: appName, body: "Test")
            #expect(AppBrandResolver.resolve(alert: alert) != nil, "Expected brand icon spec for \(appName)")
        }
    }

    @Test func layoutHandlesMetaPillsMeetingJoinButtonCriticalSeverityAndReadOnlyCards() throws {
        // Sentry critical card with meta pills + Investigate button
        let sentry = try #require(MessageAlertCards.parse(toolCall([
            "app": .string("Sentry"),
            "workspace": .string("Production"),
            "where": .string("ios-gateway"),
            "when": .string("3m ago"),
            "badge": .string("Incident"),
            "title": .string("TypeError: Cannot read properties of undefined"),
            "body": .string("Spike started right after build 482 rolled out."),
            "events": .number(42),
            "env": .string("prod-us"),
            "url": .string("https://acme.sentry.io/issues/99123"),
        ], name: "incident_alert")))
        let sentryRow = MessageAlertCardRow(alert: sentry, rowId: "s1|alertc1", messageId: "s1")
        let sentryLayout = MessageAlertCardLayout.make(sentryRow, gap: 6, width: 375, category: .large)
        guard case .prompt(let sp) = sentryLayout.content, let sg = sp.alert else {
            Issue.record("Expected sentry layout")
            return
        }
        #expect(sg.badgeSeverity == .critical)
        #expect(sentry.meta.count == 2 && sentry.meta.allSatisfy { sg.foot.contains($0.value) })
        #expect(sg.actionTitle == "Investigate")
        #expect(sg.buttons.count == 2)

        // Calendar card with meeting join link + Respond button at AX-XXXL
        let cal = try #require(MessageAlertCards.parse(toolCall([
            "app": .string("Google Calendar"),
            "when": .string("2:00 PM – 2:30 PM"),
            "badge": .string("Reminder"),
            "title": .string("Design Review"),
            "body": .string("Reviewing card designs."),
            "url": .string("https://zoom.us/j/1234567890"),
        ], name: "calendar_alert")))
        let calLayout = MessageAlertCardLayout.make(MessageAlertCardRow(alert: cal, rowId: "c1|alertc1", messageId: "c1"),
                                                    gap: 6, width: 320, category: .accessibilityExtraExtraExtraLarge)
        guard case .prompt(let cp) = calLayout.content, let cg = cp.alert else {
            Issue.record("Expected calendar layout")
            return
        }
        #expect(cg.isMeetingLink)
        #expect(cg.linkTitle == "Join Zoom")
        #expect(cg.actionTitle == "Respond")
        #expect(cg.stacked)

        // Read-only card (no action button, no link) still produces clean geometry
        let ro = try #require(MessageAlertCards.parse(toolCall([
            "app": .string("Notification"),
            "body": .string("Nightly backup finished cleanly."),
            "replyable": .bool(false),
        ], name: "notification_card")))
        let roLayout = MessageAlertCardLayout.make(MessageAlertCardRow(alert: ro, rowId: "r1|alertc1", messageId: "r1"),
                                                   gap: 6, width: 375, category: .large)
        guard case .prompt(let rp) = roLayout.content, let rg = rp.alert else {
            Issue.record("Expected read-only layout")
            return
        }
        #expect(rg.buttons.isEmpty)
        #expect(roLayout.height > 60)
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
        #expect(MessageAlertCards.wholeArgsText(name: "calendar_alert", args: slackArgs) != nil)
        #expect(MessageAlertCards.wholeArgsText(name: "incident_alert", args: slackArgs) != nil)
        #expect(MessageAlertCards.wholeArgsText(name: "terminal", args: slackArgs) == nil)
    }

    /// [quiet-card] The action words with no link (Investigate, Thread, More) stack rather than run past a narrow card,
    /// and the stack reads in the order VoiceOver walks it: action, thread, more, then the link.
    @Test func quietCardActionsStayInsideNarrowCards() throws {
        let long = String(repeating: "Checkout latency is climbing on every region and the queue keeps growing. ", count: 12)
        var args: [String: JSONValue] = [
            "app": .string("Sentry"), "badge": .string("Incident"), "title": .string("Checkout latency"),
            "body": .string(long),
            "thread": .array((1...12).map { .object(["from": .string("Otto"), "text": .string("Earlier note \($0)")]) }),
        ]
        for withLink in [false, true] {
            if withLink { args["url"] = .string("https://example.com/issues/1") }
            let alert = try #require(MessageAlertCards.parse(toolCall(args, name: "incident_alert")))
            for (width, category): (CGFloat, UIContentSizeCategory) in [
                (280, .extraExtraExtraLarge), (320, .extraExtraExtraLarge), (320, .large), (375, .large),
                (320, .accessibilityExtraExtraExtraLarge),
            ] {
                let layout = MessageAlertCardLayout.make(MessageAlertCardRow(alert: alert, rowId: "q1|alertc1", messageId: "q1"),
                                                         gap: 6, width: width, category: category)
                guard case .prompt(let p) = layout.content, let g = p.alert, let card = p.cardFrame else {
                    Issue.record("Expected prompt alert layout")
                    return
                }
                let reply = g.buttons.first { $0.0 == .reply }?.1
                let open = g.buttons.first { $0.0 == .openLink }?.1
                let hits = [reply, g.threadToggle, g.bodyToggle, open].compactMap { $0 }
                #expect(hits.count == (withLink ? 4 : 3))
                for (i, rect) in hits.enumerated() {
                    #expect(rect.minX >= card.minX && rect.maxX <= card.maxX + 0.5 && rect.maxY <= card.maxY + 0.5,
                            "Tap target leaves the card at w=\(width) cat=\(category.rawValue) link=\(withLink)")
                    for other in hits[(i + 1)...] { #expect(!rect.intersects(other)) }
                }
                if g.stacked {
                    for (upper, lower) in zip(hits, hits.dropFirst()) { #expect(upper.minY < lower.minY) }
                }
                for placed in p.texts { #expect(placed.frame.maxX <= card.maxX + 0.5) }
            }
        }
    }

    /// [quiet-card] A source line too long for one line drops grey details, never the badge word, and keeps each
    /// part's own style (the shared clamp used to give a cut line the first character's style).
    @Test func quietCardSourceLineKeepsItsBadgeAndStyles() throws {
        let alert = try #require(MessageAlertCards.parse(toolCall([
            "app": .string("Sentry"), "workspace": .string("Production West Coast Cluster"),
            "where": .string("ios-gateway-background-sync"), "when": .string("3m ago"), "badge": .string("Incident"),
            "body": .string("Spike started right after the rollout."),
        ], name: "incident_alert")))
        let layout = MessageAlertCardLayout.make(MessageAlertCardRow(alert: alert, rowId: "h1|alertc1", messageId: "h1"),
                                                 gap: 6, width: 375, category: .large)
        guard case .prompt(let p) = layout.content else { Issue.record("Expected prompt alert layout"); return }
        let head = try #require(p.texts.first?.text.text)
        #expect(head.string.contains("Incident"))
        var fonts = Set<UIFont>()
        head.enumerateAttribute(.font, in: NSRange(location: 0, length: head.length)) { value, _, _ in
            if let font = value as? UIFont { fonts.insert(font) }
        }
        #expect(fonts.count >= 2)

        // The shared clamp keeps run styles when it cuts.
        let mixed = NSMutableAttributedString(string: "Bold start ", attributes: [.font: UIFont.boldSystemFont(ofSize: 15)])
        mixed.append(NSAttributedString(string: String(repeating: "plain words go on and on ", count: 8),
                                        attributes: [.font: UIFont.systemFont(ofSize: 15)]))
        let (cut, wasCut) = PromptLayout.clamped(mixed, width: 200, maxLines: 2)
        #expect(wasCut && cut.text.string.hasSuffix("…") && !cut.text.string.hasSuffix(" …"))
        #expect(cut.text.attribute(.font, at: cut.text.length - 2, effectiveRange: nil) as? UIFont == UIFont.systemFont(ofSize: 15))
    }
}

/// [alerts] Stress-audit regressions: detection converts less (a reply that only might be an alert stays a bubble),
/// never drops a line the bot wrote, never puts the bot's words in a sender's mouth, and names a link's real host.
@MainActor
@Suite("Alerts: honest detection, links, ids and replies")
struct MessageAlertCardsHonestyTests {
    func toolCall(_ args: [String: JSONValue], name: String = MessageAlertCards.tool, id: String = "c1",
                  state: ToolCall.State = .done) -> ToolCall {
        ToolCall(id: id, name: name, title: "Alert", argsText: ChatJSON.stringify(.object(args)),
                 summary: nil, state: state, durationSeconds: nil)
    }

    func assistant(_ id: String, _ parts: [ChatPart], row: Int) -> ChatMessage {
        ChatMessage(id: id, role: .assistant, parts: parts, timestamp: nil, rowId: row)
    }

    // MARK: Kind-word sentences, outgoing confirmations, unplaced tails

    @Test func kindWordSentencesAndOutgoingConfirmationsStayBubbles() throws {
        let bubbles = [
            "Monday meeting moved to 3 PM — I've updated your calendar.\n\nLet me know if that works.",
            "Linear issue tracking works like this:\n1. Create the issue\n2. Assign it",
            "Zoom meeting links can be added to any Google Calendar event:\n\n1. Open the event\n2. Paste the link",
            "Calendar invite sent to Dana for Tuesday at 2 PM.\n\nWant me to add a Zoom link?",
            "Teams meeting at 3 is cancelled, so you're free.\n\nAnything else?",
            "Slack meeting notes are below:\n- Ship Friday\n- Review Monday",
            "Slack message sent to Dana: Running 10 min late.",
        ]
        for text in bubbles {
            #expect(MessageAlertCards.extractPlainTextBatch(text) == nil, "Should stay a bubble: \(text.prefix(60))")
        }

        // A bracketed ops header's "<word> in <x>" tail is a place, never the whole tail.
        let sentry = try #require(MessageAlertCards.extractPlainText("[Sentry] Alert in ios-gateway")).alert
        #expect(sentry.app == "Sentry")
        #expect(sentry.place == "ios-gateway")
        // A bracketed tail that fits nowhere keeps the reply a bubble instead of dropping the words.
        #expect(MessageAlertCards.extractPlainText("[Sentry] the checkout build keeps failing after the rollout.") == nil)
        // A bare everyday word still heads a plain headline.
        let reminder = try #require(MessageAlertCards.extractPlainText("Calendar Reminder\nEvent: Design Review\nTime: 2:00 PM")).alert
        #expect(reminder.app == "Calendar")
        #expect(reminder.when == "2:00 PM")
    }

    // MARK: Bot commentary after the sender's words

    @Test func commentaryAfterAnInlineOrMessageBodyIsTheBotsOwnBubble() throws {
        let inline = try #require(MessageAlertCards.extractPlainText(
            "[Slack] Dana Reyes in #launch: Are we shipping today?\n\nShe probably wants a yes/no before standup. Want me to reply?"
        ))
        #expect(inline.alert.from == "Dana Reyes")
        #expect(inline.alert.body == "Are we shipping today?")
        #expect(inline.after == "She probably wants a yes/no before standup. Want me to reply?")

        let kv = try #require(MessageAlertCards.extractPlainText(
            "[Gmail] Alex Rivera\nSubject: Budget\nMessage: Can you sign off by Friday?\n\nI think this needs your sign-off before the board meeting."
        ))
        #expect(kv.alert.title == "Budget")
        #expect(kv.alert.body == "Can you sign off by Friday?")
        #expect(kv.after == "I think this needs your sign-off before the board meeting.")
    }

    // MARK: Digests that don't split

    @Test func digestsThatDontSplitIntoCardsStayOneBubble() throws {
        // (a) back to back, (b) bulleted, (c) more than six.
        #expect(MessageAlertCards.extractPlainTextBatch(
            "[Slack] Dana: ready?\n[Gmail] Alex Rivera: Budget attached\n[GitHub] Sam requested review on #412"
        ) == nil)
        #expect(MessageAlertCards.extractPlainTextBatch(
            "Here's your morning summary:\n\n- Slack — 3 unread mentions in #launch\n- Gmail — 2 new emails from Alex Rivera\n- Calendar — Design Review at 2:00 PM"
        ) == nil)
        let seven = (1...7).map { "[Slack] Sam Patel: Update number \($0) is ready." }.joined(separator: "\n\n")
        #expect(MessageAlertCards.extractPlainTextBatch(seven) == nil)
        let six = (1...6).map { "[Slack] Sam Patel: Update number \($0) is ready." }.joined(separator: "\n\n")
        #expect(MessageAlertCards.extractPlainTextBatch(six)?.alerts.count == 6)
    }

    // MARK: Facts are never dropped

    @Test func dateAndTimeAndOverflowFactsAreKept() throws {
        let cal = try #require(MessageAlertCards.extractPlainText(
            "📅 Google Calendar reminder\nEvent: Design Review\nDate: Tue, Dec 9\nTime: 2:00 PM – 2:30 PM\nLocation: Room 4B\nJoin: https://meet.google.com/abc-defg-hij"
        )).alert
        #expect(cal.when == "Tue, Dec 9 · 2:00 PM – 2:30 PM")
        #expect(cal.place == "Room 4B")
        #expect(cal.isMeetingLink)

        let ops = try #require(MessageAlertCards.extractPlainText(
            "🚨 Datadog Alert — High CPU on prod-db-1\nStatus: Open\nPriority: P1\nBranch: main\nEnv: production\nAmount: $5\nCPU utilization exceeded 95% for 5 minutes.\nhttps://app.datadoghq.com/monitors/12345"
        )).alert
        #expect(ops.meta.count == MessageAlertCards.maxMeta)
        #expect(ops.body.contains("CPU utilization exceeded 95%"))
        #expect(ops.body.contains("Amount: $5"))
    }

    // MARK: Link honesty

    @Test func linkButtonsNameTheHostTheyOpen() throws {
        let lookAlike = try #require(MessageAlertCards.parse(toolCall([
            "app": "Gmail", "from": "Security", "body": "Unusual sign-in, verify now",
            "url": "https://gmail-verify.example.net/x",
        ])))
        #expect(lookAlike.app == "Gmail")
        #expect(lookAlike.link?.title == "Open gmail-verify.example.net")

        let named = try #require(MessageAlertCards.parse(toolCall([
            "app": "Slack", "body": "Ready?", "url": "https://www.example.net/x", "link_title": "Open in Slack",
        ])))
        #expect(named.link?.title == "Open example.net")

        let joinTitle = try #require(MessageAlertCards.parse(toolCall([
            "app": "Calendar", "body": "Design Review", "url": "https://example.net/meet", "link_title": "Join now",
        ])))
        #expect(joinTitle.link?.title == "Join now")
        #expect(!joinTitle.isMeetingLink)

        let real = try #require(MessageAlertCards.parse(toolCall([
            "app": "Slack", "body": "Ready?", "url": "https://acme.slack.com/archives/C1/p1",
        ])))
        #expect(real.link?.title == "Open in Slack")
        #expect(MessageAlertCards.defaultLinkTitle("Sentry", url: URL(string: "https://example.com/issues/1")) == "Open example.com")
    }

    // MARK: The bot's own replies

    @Test func botRepliesEndingInALinkStayBubbles() {
        #expect(MessageAlertCards.extractPlainTextBatch(
            "You asked about the outage last week — here's the postmortem.\n[Open in Notion](https://www.notion.so/acme/Postmortem-123)"
        ) == nil)
        #expect(MessageAlertCards.extractPlainTextBatch(
            "The fix needs to be reviewed before Friday — I opened a draft PR.\n[View PR](https://github.com/acme/app/pull/42)"
        ) == nil)
    }

    @Test func commentarySenderAndVersionTokensAreNotMisread() throws {
        let commentary = try #require(MessageAlertCards.extractPlainText(
            "Dana Reyes just asked about the launch in #launch on Slack:\n> Are we good to flip the flag?\n[Open in Slack](https://acme.slack.com/archives/C1/p1)"
        )).alert
        #expect(commentary.from == "Dana Reyes")
        #expect(commentary.place == "#launch")
        #expect(commentary.note.contains("just asked about the launch"))
        #expect(commentary.body == "Are we good to flip the flag?")

        let version = try #require(MessageAlertCards.extractPlainText(
            "⚡ Dana is waiting on Slack — she wants the GPT-4 numbers before 3pm."
        )).alert
        #expect(version.from == "Dana")
        #expect(version.place.isEmpty)
        #expect(version.replyDestination == "Dana")
    }

    // MARK: Brands and plugin cards

    @Test func brandsMatchWholeWordsAndPluginCardsNeedAnAlertDirective() throws {
        for name in ["Mailchimp", "Bloomberg", "ZoomInfo", "TeamSnap"] {
            #expect(MessageAlertCards.service(named: name) == nil, "\(name) is not a registered service")
            let alert = try #require(MessageAlertCards.parse(toolCall(["app": .string(name), "body": "Campaign bounced"])))
            #expect(alert.app == name)
            #expect(alert.category == .general)
        }
        #expect(MessageAlertCards.service(named: "Acme Slack")?.canonical == "Slack")
        // The same in a bot's own words: "on TeamSnap" names no service, "on Microsoft Teams" does.
        #expect(MessageAlertCards.extractPlainText("Wren messaged you on TeamSnap: practice moved to 6.")?.alert.app != "Microsoft Teams")
        #expect(MessageAlertCards.extractPlainText("Juno messaged you on Bloomberg: rates are up.")?.alert.app != "Loom")

        var notice = ChatMessage(id: "pc-ctx", role: .system, parts: [.text("Compressed 40 messages")], timestamp: nil, rowId: 1)
        notice.pluginCard = PluginCard(pluginId: "context-saver", cardId: "c1", directiveName: "summary", directiveAttrs: ["count": "40"])
        #expect(MessageAlertCards.alerts(in: notice).isEmpty)
        var watcher = notice
        watcher.pluginCard = PluginCard(pluginId: "slack-watcher", cardId: "c2", directiveName: "summary", directiveAttrs: ["count": "3"])
        #expect(MessageAlertCards.alerts(in: watcher).isEmpty)
    }

    // MARK: Ids, wire and reply state

    @Test func toolAlertIdMatchesTheAddOnsFormula() throws {
        let alert = try #require(MessageAlertCards.parse(toolCall([
            "app": "slack", "from": "Dana", "channel": "#launch", "body": "ready?",
        ])))
        // The add-on's alert_id, ported: raw trimmed app, from, where (absent here) and body joined by newlines.
        let joined = ["slack", "Dana", "", "ready?"].joined(separator: "\n")
        let expected = "n-" + SHA256.hash(data: Data(joined.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        #expect(expected == "n-05d76d31")
        #expect(alert.id == expected)
        // Display keeps the canonical names.
        #expect(alert.app == "Slack")
        #expect(alert.place == "#launch")
    }

    /// Vectors shared with the add-on (0.9.98): the same `notify_message` args make the same id on both sides. Trimming
    /// is Foundation's whitespace and newlines (a no-break space and a zero-width space go, a control character stays).
    @Test(arguments: [
        (" Slack ", "Dana Reyes", "#launch\n", "  Can you review the deck by 3? \u{00a0}\n", "n-e0bd3aba"),
        ("slack", "Dana Reyes", "#launch", "Can you review the deck by 3?", "n-3c9fba1f"),
        ("Slack", "Dana Reyes", "#launch", "\u{200b}Can you review the deck by 3?\u{001f}", "n-a9c41aba"),
    ])
    func alertIdMatchesTheAddOnsSharedVectors(_ vector: (String, String, String, String, String)) throws {
        let (app, from, place, body, expected) = vector
        #expect(MessageAlertCards.id(app: app, from: from, place: place, body: body) == expected)
        let alert = try #require(MessageAlertCards.parse(toolCall([
            "app": .string(app), "from": .string(from), "where": .string(place), "body": .string(body),
        ])))
        #expect(alert.id == expected)
    }

    @Test func replyFooterCarriesTheThreadRef() throws {
        let alert = try #require(MessageAlertCards.parse(toolCall([
            "app": "Slack", "from": "Dana Reyes", "where": "#launch", "body": "Ready?",
            "reply_to": .object(["thread_ts": "1700000000.000100"]),
        ])))
        let wire = MessageAlertCards.replyMessage(alert, text: "Yes")
        #expect(wire.contains("thread 1700000000.000100"))
        #expect(MessageAlertCards.reply(in: wire)?.text == "Yes")
    }

    @Test func repliesMarkEveryEarlierCopyAndSkipChatsWithoutAMark() throws {
        let args: [String: JSONValue] = ["app": "Slack", "from": "Dana Reyes", "where": "#launch", "body": "Ready?"]
        let first = assistant("a1", [.tool(toolCall(args, id: "c1"))], row: 1)
        let second = assistant("a2", [.tool(toolCall(args, id: "c2"))], row: 2)
        let later = assistant("a3", [.tool(toolCall(args, id: "c3"))], row: 4)
        let alert = try #require(MessageAlertCards.parse(toolCall(args)))
        let reply = ChatMessage(id: "u1", role: .user, parts: [.text(MessageAlertCards.replyMessage(alert, text: "On it"))],
                                timestamp: nil, rowId: 3)

        let map = MessageAlertCards.repliesByRow([first, second, reply, later])
        let sent = MessageAlertCards.RowReply(text: "On it", delivery: .sent)
        #expect(map[MessageAlertCards.rowId(messageId: "a1", suffix: "c1")] == sent)
        #expect(map[MessageAlertCards.rowId(messageId: "a2", suffix: "c2")] == sent)
        #expect(map[MessageAlertCards.rowId(messageId: "a3", suffix: "c3")] == nil)

        let plain = ChatMessage(id: "u2", role: .user, parts: [.text("Thanks")], timestamp: nil, rowId: 5)
        #expect(MessageAlertCards.repliesByRow([first, second, plain]).isEmpty)
    }

    @Test func duplicateToolCallsAndFailedDraftsDontChangeTheCards() {
        let args: [String: JSONValue] = ["app": "Slack", "from": "Dana Reyes", "where": "#launch", "body": "Ready?"]
        let retried = assistant("r1", [.tool(toolCall(args, id: "c1")), .tool(toolCall(args, id: "c2"))], row: 1)
        #expect(MessageAlertCards.alerts(in: retried).count == 1)

        let failedDraft = ToolCall(id: "d1", name: DraftCards.tool, title: "Draft", argsText: ChatJSON.stringify(.object(["app": "Slack"])),
                                   summary: nil, state: .failed, durationSeconds: nil)
        let mixed = assistant("r2", [.text("[Slack] Dana Reyes in #launch: Original message"), .tool(failedDraft)], row: 2)
        #expect(MessageAlertCards.alerts(in: mixed).count == 1)
    }

    // MARK: Wording

    @Test func receiptsBubblesAndCopyReadHonestly() throws {
        #expect(MessageAlertCards.ActionKind.reply.receiptLead == "Sent")
        #expect(MessageAlertCards.ActionKind.respond.receiptLead == "Sent")
        #expect(MessageAlertCards.ActionKind.investigate.receiptLead == "Asked to investigate")
        #expect(MessageAlertCards.ActionKind.custom("Refund").receiptLead == "Sent")

        var alert = try #require(MessageAlertCards.parse(toolCall([
            "app": "Sentry", "title": "Error spike", "body": "TypeError in sync worker",
        ])))
        #expect(alert.copyableText == "Error spike\nTypeError in sync worker")
        let words: [(MessageAlertCards.ActionKind, String)] = [(.investigate, "Investigate"), (.followUp, "Follow up"), (.custom("Refund"), "Refund")]
        for (action, word) in words {
            alert.action = action
            #expect(MessageAlertCards.bubbleWords(MessageAlertCards.replyMessage(alert, text: "")) == word)
        }

        let event = try #require(MessageAlertCards.parse(toolCall([
            "app": "Google Calendar", "event": "Design review", "type": "message", "body": "Starts in 10 min",
        ], name: "calendar_alert")))
        #expect(event.title == "Design review")
        #expect(event.badge.isEmpty)

        let paged = try #require(MessageAlertCards.parse(toolCall([
            "app": "PagerDuty", "reason": "CPU > 95%", "body": "checkout-api paged",
        ])))
        #expect(paged.note == "CPU > 95%")
        #expect(!paged.meta.contains { $0.label == "Reason" })
    }
}
