// [alerts] Exhaustive stress-test & regression suite for rich incoming notification and event cards.
// Exercises every registered service (50+), every plain-text format & category, adversarial non-match guards,
// SSRF/host-spoofing/bounds hardening, multi-card digests & cron batches, all cross-cutting Hermes HQ hooks
// (TranscriptCache, ProgressNotes, UpdateGroups, ActivityRows, DraftCards, RosterPreview, SessionSearch, VoiceFold,
// ToolNow), live UIKit view reuse & hit-testing, extreme Dynamic Type/RTL/CJK layouts, and ReDoS latency.
// Made-up stand-ins only.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite("Alerts: Stress-Test & Exhaustive Coverage Suite")
struct MessageAlertCardsStressTests {

    private func toolCall(_ args: [String: JSONValue], name: String = MessageAlertCards.tool, id: String = "c1",
                          state: ToolCall.State = .done) -> ToolCall {
        ToolCall(id: id, name: name, title: "Alert", argsText: ChatJSON.stringify(.object(args)),
                 summary: nil, state: state, durationSeconds: nil)
    }

    private func makeInput(_ messages: [ChatMessage], queued: [String] = [], expanded: Set<String> = [],
                           replying: String? = nil) -> ChatRowBuilder.Input {
        var input = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Hermes", expanded: expanded,
                                         now: Date(), scope: "stress", modelName: nil, prompts: nil)
        input.alerts = MessageAlertRowsInput(
            rowReplies: MessageAlertCards.repliesByRow(messages, queued: queued),
            replying: replying
        )
        return input
    }

    private func alertRows(in messages: [ChatMessage], queued: [String] = [], expanded: Set<String> = [],
                           replying: String? = nil) -> [(ChatRow, MessageAlertCardRow)] {
        ChatRowBuilder.build(makeInput(messages, queued: queued, expanded: expanded, replying: replying)).compactMap { row in
            guard case .prompt(let p) = row.kind, case .alert(let card) = p.kind else { return nil }
            return (row, card)
        }
    }

    // MARK: - 1. Every Registered Service (50+): Parsing, URL Inference, Brand Icons, Layout

    @Test func allRegisteredServicesRoundTripStructuredToolsBrandIconsAndLayout() throws {
        #expect(MessageAlertCards.services.count >= 50)
        for (idx, def) in MessageAlertCards.services.enumerated() {
            var args: [String: JSONValue] = [
                "app": .string(def.canonical),
                "from": .string("Dana Reyes"),
                "place": .string("general"),
                "when": .string("11:05 AM"),
                "body": .string("Stress check payload for \(def.canonical)."),
                "status": .string("Active"),
            ]
            if let host = def.hosts.first {
                args["url"] = .string("https://\(host)/items/\(idx)")
            }
            let alert = try #require(MessageAlertCards.parse(toolCall(args, id: "svc-\(idx)")),
                                     "Failed to parse structured tool for \(def.canonical)")
            #expect(alert.app == def.canonical)
            #expect(alert.category == def.category)
            #expect(AppBrandResolver.resolve(alert: alert) != nil, "Missing brand icon spec for \(def.canonical)")

            // When top-level `url` is supplied with explicit `app`, button must say "Open in <App>" or "Join …", never bare "Open".
            if let link = alert.link {
                #expect(link.title != "Open", "Link title lost app name for \(def.canonical): \(link.title)")
                #expect(link.title.hasPrefix("Open in ") || link.title.hasPrefix("Join "),
                        "Unexpected link title for \(def.canonical): \(link.title)")
            }

            // When `app` is omitted and a known host URL is given, service inference resolves cleanly.
            if let host = def.hosts.first {
                let urlOnly: [String: JSONValue] = [
                    "body": .string("URL-inferred notification for \(def.canonical)."),
                    "url": .string("https://\(host)/alerts/\(idx)"),
                ]
                let inferred = try #require(MessageAlertCards.parse(toolCall(urlOnly, id: "inf-\(idx)")))
                #expect(!inferred.app.isEmpty && inferred.app != "Notification",
                        "Failed to infer app from host \(host)")
                #expect(inferred.link?.title != "Open")
            }

            // Card layout produces valid geometry for every service.
            let cardRow = MessageAlertCardRow(alert: alert, rowId: "m|svc\(idx)", messageId: "m")
            let layout = MessageAlertCardLayout.make(cardRow, gap: 6, width: 375, category: .large)
            guard case .prompt(let p) = layout.content, let g = p.alert, let cardFrame = p.cardFrame else {
                Issue.record("Missing alert layout for \(def.canonical)")
                continue
            }
            #expect(cardFrame.width > 200 && cardFrame.height > 50)
            #expect(cardFrame.maxY < layout.height)
            #expect(g.brandFrame != nil)
            #expect(g.accentBar != nil)
            #expect(!p.accessibility.isEmpty)
        }
    }

    // MARK: - 2. Every Category Plain-Text Extraction Matrix & Audit Fixes

    @Test func everyCategoryPlainTextEdgeCasesExtractAccurately() throws {
        // Messaging: Discord with server in parens
        let discord = try #require(MessageAlertCards.extractPlainText(
            "[Discord] Maya Lin in #design (Acme Server): New icon exports are ready.\nhttps://discord.com/channels/1/2/3"
        )).alert
        #expect(discord.app == "Discord")
        #expect(discord.workspace == "Acme")
        #expect(discord.from == "Maya Lin")
        #expect(discord.place == "#design")

        // Messaging: WhatsApp with phone number
        let whatsapp = try #require(MessageAlertCards.extractPlainText(
            "💬 **New WhatsApp message** from Carlos Mendez (+1 555-0192): At the north entrance now."
        )).alert
        #expect(whatsapp.app == "WhatsApp")
        #expect(whatsapp.from == "Carlos Mendez")
        #expect(whatsapp.place == "+1 555-0192")
        #expect(whatsapp.body == "At the north entrance now.")

        // Messaging: "New text message from ..." (Bug #1 fix: must not leave "message " in sender)
        let textMsg = try #require(MessageAlertCards.extractPlainText(
            "New text message from Alex Rivera: On my way, 5 mins out."
        )).alert
        #expect(textMsg.app == "Messages")
        #expect(textMsg.from == "Alex Rivera")
        #expect(textMsg.body == "On my way, 5 mins out.")

        // Messaging: Telegram & Signal & Zendesk
        let telegram = try #require(MessageAlertCards.extractPlainText("[Telegram] Elena Vance: Check the staging link.")).alert
        #expect(telegram.app == "Telegram")
        #expect(telegram.from == "Elena Vance")
        let signal = try #require(MessageAlertCards.extractPlainText("[Signal] Sam Patel: Call me when you land.")).alert
        #expect(signal.app == "Signal")
        #expect(signal.from == "Sam Patel")
        let zendesk = try #require(MessageAlertCards.extractPlainText(
            "[Zendesk Ticket] #8841 from Northwind Support: Billing export fails on Safari.\nhttps://acme.zendesk.com/agent/tickets/8841"
        )).alert
        #expect(zendesk.app == "Zendesk")
        #expect(zendesk.place == "#8841")
        #expect(zendesk.from == "Northwind Support")

        // Email: "New Email — From: Alex Rivera" (Bug #2 fix: must not split "From:" into inlineBody)
        let emailKVHeader = try #require(MessageAlertCards.extractPlainText(
            "📧 **New Email** — From: Alex Rivera\nSubject: Contract Redline\n> Attached is the final version."
        )).alert
        #expect(emailKVHeader.app == "Email")
        #expect(emailKVHeader.from == "Alex Rivera")
        #expect(emailKVHeader.title == "Contract Redline")
        #expect(emailKVHeader.body == "Attached is the final version.")

        // Email: natural "emailed you" + Outlook dot header
        let emailed = try #require(MessageAlertCards.extractPlainText(
            "**Alex Rivera** emailed you:\nSubject: Q4 Budget\n> Looks approved on our side."
        )).alert
        #expect(emailed.app == "Email")
        #expect(emailed.from == "Alex Rivera")
        #expect(emailed.title == "Q4 Budget")

        let outlook = try #require(MessageAlertCards.extractPlainText(
            "Outlook · Priya Shah · 9:15 AM\nSubject: Board Notes\nShared the final slide edits."
        )).alert
        #expect(outlook.app == "Outlook")
        #expect(outlook.from == "Priya Shah")
        #expect(outlook.when == "9:15 AM")

        // Calendar: dot header puts event title in `title`, NOT `from` (Bug #4 fix: no fake person avatar!)
        let gcalDot = try #require(MessageAlertCards.extractPlainText(
            "📅 **Google Calendar** · Design Review · 2:00 PM – 2:30 PM\nLocation: Room 4B\n[Join Meet](https://meet.google.com/abc-defg-hij)"
        )).alert
        #expect(gcalDot.app == "Google Calendar")
        #expect(gcalDot.from.isEmpty)
        #expect(gcalDot.when == "2:00 PM – 2:30 PM")
        #expect(gcalDot.place == "Room 4B")
        #expect(gcalDot.isMeetingLink)
        #expect(gcalDot.action == .respond)

        // Calendar: "invited you to ... (Tomorrow 2:00 PM)" (Bug #5 fix: Tomorrow in timeValueRx)
        let invite = try #require(MessageAlertCards.extractPlainText(
            "Chris Park invited you to Design Review (Tomorrow 2:00 PM):\n> Let's finalize the Q4 roadmap."
        )).alert
        #expect(invite.app == "Calendar")
        #expect(invite.from == "Chris Park")
        #expect(invite.badge == "Invite")
        #expect(invite.title == "Design Review")
        #expect(invite.when == "Tomorrow 2:00 PM")

        // Code/Issues: "GitHub PR Merged" (Bug #6 fix: Merged badge + positive severity, not bare "PR")
        let prMerged = try #require(MessageAlertCards.extractPlainText(
            "🐙 **GitHub PR Merged** — `acme/ios-app#412` by Sam Patel\n> Shipped the rich notification cards!\nhttps://github.com/acme/ios-app/pull/412"
        )).alert
        #expect(prMerged.app == "GitHub")
        #expect(prMerged.badge == "Merged")
        #expect(prMerged.severity == .positive)
        #expect(prMerged.place == "acme/ios-app#412")
        #expect(prMerged.from == "Sam Patel")

        // Code/Issues: "Linear · ENG-204 · In Review · Priya Shah" (Bug #7 fix: "In Review" is badge, not sender)
        let linearDot = try #require(MessageAlertCards.extractPlainText(
            "Linear · ENG-204 · In Review · Priya Shah\nUpdated the card shadow clearance."
        )).alert
        #expect(linearDot.app == "Linear")
        #expect(linearDot.place == "ENG-204")
        #expect(linearDot.badge == "In Review")
        #expect(linearDot.from == "Priya Shah")

        // Code/Issues: "Figma Comment on Mobile Cards by Elena Vance" (Bug #8 fix: multi-word target with space)
        let figma = try #require(MessageAlertCards.extractPlainText(
            "🎨 **Figma Comment** on Mobile Cards by Elena Vance\n> Let's bump the header spacing to 12pt.\nhttps://www.figma.com/file/abc123/Mobile-Cards"
        )).alert
        #expect(figma.app == "Figma")
        #expect(figma.badge == "Comment")
        #expect(figma.place == "Mobile Cards")
        #expect(figma.from == "Elena Vance")

        // Ops: PagerDuty with `Service:` preserved (Bug #9 fix)
        let pd = try #require(MessageAlertCards.extractPlainText(
            "🚨 **PagerDuty Incident** — API Latency High\nSeverity: P1\nService: checkout-api\nStatus: Triggered\nhttps://acme.pagerduty.com/incidents/P12345"
        )).alert
        #expect(pd.app == "PagerDuty")
        #expect(pd.badge == "Incident")
        #expect(pd.severity == .critical)
        #expect(pd.action == .investigate)
        #expect(pd.body.contains("checkout-api") || pd.meta.contains { $0.value == "checkout-api" })

        // Ops: Datadog dedupes `Status: Alert` against `badge == "Alert"` (Bug #10 fix)
        let dd = try #require(MessageAlertCards.extractPlainText(
            "🚨 **Datadog Alert** — High CPU on prod-db-1\nStatus: Alert\nEnv: production\nCPU utilization exceeded 95% for 5 minutes.\nhttps://app.datadoghq.com/monitors/12345"
        )).alert
        #expect(dd.app == "Datadog")
        #expect(dd.severity == .critical)
        #expect(!dd.meta.contains { $0.value.lowercased() == "alert" })
        #expect(dd.meta.contains { $0.label == "Env" && $0.value == "production" })

        // Ops: Positive Vercel deploy defaults to `.followUp` instead of `.investigate` (Bug #11 fix)
        let vercelOK = try #require(MessageAlertCards.extractPlainText(
            "✅ **Vercel Deployed** — `hermes-web` (main)\nProduction deployment succeeded in 32s.\nhttps://vercel.com/acme/hermes-web/deployments/dpl_99"
        )).alert
        #expect(vercelOK.app == "Vercel")
        #expect(vercelOK.badge == "Deployed")
        #expect(vercelOK.severity == .positive)
        #expect(vercelOK.action == .followUp)

        // Ops: Dot header on Sentry never creates fake person avatar (Bug #4 fix)
        let sentryDot = try #require(MessageAlertCards.extractPlainText(
            "Sentry · Production · ios-gateway · Incident\nUnhandled exception in sync worker."
        )).alert
        #expect(sentryDot.app == "Sentry")
        #expect(sentryDot.from.isEmpty)
        #expect(sentryDot.workspace == "Production")
        #expect(sentryDot.place == "ios-gateway")
        #expect(sentryDot.severity == .critical)

        // Commerce: Stripe payment with `$amount from customer` + Invoice KV
        let stripePay = try #require(MessageAlertCards.extractPlainText(
            "💰 **Stripe Payment** — $2,400.00 from Northwind Labs\nStatus: Paid\nInvoice: INV-2048\nAnnual team plan renewal cleared.\nhttps://dashboard.stripe.com/payments/pi_123"
        )).alert
        #expect(stripePay.app == "Stripe")
        #expect(stripePay.from == "Northwind Labs")
        #expect(stripePay.place == "$2,400.00")
        #expect(stripePay.meta.contains { $0.label == "Invoice" && $0.value == "INV-2048" })

        // Social: "[Twitter] @danareyes mentioned you: ..." (Bug #12 fix)
        let tweet = try #require(MessageAlertCards.extractPlainText(
            "[Twitter] @danareyes mentioned you: Love the new native layout!\nhttps://x.com/danareyes/status/123456"
        )).alert
        #expect(tweet.app == "X")
        #expect(tweet.from == "danareyes")
        #expect(tweet.badge == "Mention")
        #expect(tweet.body == "Love the new native layout!")

        // Calls: Single-line "Missed Call from Jordan Kim (10:42 AM)" (Bug #13 fix)
        let missed = try #require(MessageAlertCards.extractPlainText(
            "📞 **Missed Call** from Jordan Kim (10:42 AM)"
        )).alert
        #expect(missed.app == "Missed Call")
        #expect(missed.badge == "Missed Call")
        #expect(missed.from == "Jordan Kim")
        #expect(missed.when == "10:42 AM")
        #expect(missed.severity == .critical)
        #expect(missed.body == "Missed call")
    }

    // MARK: - 3. Adversarial False-Positive Matrix (Must NEVER Misclassify Prose)

    @Test func adversarialProseChecklistsTablesEssaysAndConfirmationsStayPlainBubbles() {
        let nonMatches = [
            // Confirmations across services
            "I sent your reply to Dana on Slack.",
            "I've emailed Alex Rivera via Gmail.",
            "Posted your update to #design on Discord.",
            "Replied to Jordan on iMessage.",
            "Merged the GitHub pull request and closed ENG-204 in Linear.",
            "Deployed the hotfix to Vercel and resolved the PagerDuty incident.",
            "Scheduled the Google Calendar meeting for tomorrow at 2:00 PM.",
            "Done — updated the Notion doc and shared it in Microsoft Teams.",
            "Checked Sentry, Datadog, and Stripe — no issues found.",
            "Created the Jira ticket and assigned it to Sam.",
            // Empty-check responses
            "No new Slack messages, Gmail threads, or Linear issues.",
            "Nothing new in Discord or GitHub since 9 AM.",
            "All caught up across Slack, Gmail, and Calendar.",
            // Prose definitions matching `<Service> — <explanation>`
            "Notion — a flexible workspace for docs and wikis.",
            "Sentry — an error monitoring platform for production apps.",
            "Stripe — a payment processor for online businesses.",
            "Linear — a fast issue tracker for engineering teams.",
            "GitHub — a hosting service for Git repositories.",
            "Discord — a chat app originally built for communities.",
            // Markdown checkboxes (must NOT match `[x]` as X/Twitter!)
            "[x] Verified Slack and Gmail integration\n[ ] Test Linear webhooks",
            "[x] Check Discord permissions",
            // Code fences, tables, preview directives
            "```swift\n// [Slack] Dana Reyes: hello\n```",
            "~~~\n[Gmail] Alex: hello\n~~~",
            "| App | Unread |\n| --- | --- |\n| Slack | 0 |\n| Gmail | 0 |",
            "::preview[Dashboard](https://example.com)\nSentry overview.",
            "See #page:overview for the GitHub summary.",
            // Historical links in ordinary explanation
            "We decided on Swift Testing back in https://github.com/acme/ios-app/pull/10 because it runs in parallel.",
            "Here's how to connect PagerDuty alerts to your Slack channel:\n1. Open PagerDuty\n2. Add webhook",
            // Mixed essay with `---` dividers where middle section is non-alert prose
            "[Slack] Dana Reyes in #launch: Flag is ready.\n\n---\n\nHere is my analysis of why the rollout metric improved over the last three weeks with no regressions.\n\n---\n\n[Discord] Maya Lin in #design: Icons uploaded.",
        ]
        for sample in nonMatches {
            #expect(MessageAlertCards.extractPlainTextBatch(sample) == nil,
                    "False positive on ordinary prose: \(sample.prefix(80))")
        }
    }

    // MARK: - 4. Security (SSRF & Host Spoofing), Bounds Caps & Initials

    @Test func securityRejectsSSRFHostSpoofingAndEnforcesCapsAndInitials() throws {
        let maliciousURLs = [
            "http://acme.slack.com/archives/C1/p1",
            "https://localhost/slack",
            "https://localhost./slack",
            "https://127.0.0.1/slack",
            "https://127.1/slack",
            "https://169.254.169.254/latest/meta-data/",
            "https://10.0.0.5/internal",
            "https://192.168.1.1/admin",
            "https://box.ts.net/slack",
            "https://printer.local./status",
            "https://[::1]/slack",
            "https://user:pass@acme.slack.com/archives/C1/p1",
            "javascript:alert(1)",
            "file:///etc/passwd",
        ]
        for bad in maliciousURLs {
            let alert = try #require(MessageAlertCards.parse(toolCall([
                "app": .string("Slack"),
                "from": .string("Dana Reyes"),
                "body": .string("Checking link guard."),
                "url": .string(bad),
            ])))
            #expect(alert.link == nil, "SSRF/unsafe URL must be rejected: \(bad)")
        }

        // Spoofed domains must NEVER infer legitimate services or meeting links
        let spoofedURLs = [
            "https://slack.com.evil.com/archives/C1/p1",
            "https://evilslack.com/archives/C1/p1",
            "https://github.com.attacker.org/acme/app/pull/1",
            "https://zoom.us.attacker.org/j/123456789",
            "https://mail.google.com.evil.net/mail/u/0/",
        ]
        for spoof in spoofedURLs {
            let url = try #require(URL(string: spoof))
            #expect(MessageAlertCards.service(for: url) == nil, "Spoofed host matched service: \(spoof)")
            #expect(!MessageAlertCards.isMeetingURL(url), "Spoofed host matched meeting URL: \(spoof)")
            let parsed = try #require(MessageAlertCards.parse(toolCall([
                "body": .string("Spoof check"),
                "url": .string(spoof),
            ])))
            #expect(parsed.app == "Notification", "Spoofed host inferred brand: \(spoof) -> \(parsed.app)")
            #expect(!parsed.isSlack)
            #expect(!parsed.isMeetingLink)
        }

        // Caps enforced on oversized payloads
        let oversizedArgs: [String: JSONValue] = [
            "app": .string("Slack"),
            "body": .string(String(repeating: "x", count: 70_000)),
        ]
        #expect(MessageAlertCards.wholeArgsText(name: MessageAlertCards.tool, args: oversizedArgs) == nil)

        let capped = try #require(MessageAlertCards.parse(toolCall([
            "app": .string("Sentry"),
            "title": .string(String(repeating: "T", count: 250)),
            "from": .string(String(repeating: "F", count: 200)),
            "where": .string(String(repeating: "P", count: 200)),
            "workspace": .string(String(repeating: "W", count: 120)),
            "when": .string(String(repeating: "9", count: 120)),
            "badge": .string(String(repeating: "B", count: 80)),
            "body": .string("Bounded body."),
            "meta": .array((0..<12).map { .object(["label": .string("K\($0)"), "value": .string("V\($0)")]) }),
            "attachments": .array((0..<10).map { .object(["name": .string("file\($0).pdf")]) }),
            "reactions": .array((0..<15).map { .string("🔥 \($0 + 1)") }),
            "thread": .array((0..<50).map { .object(["from": .string("U\($0)"), "text": .string("Msg \($0)")]) }),
        ])))
        #expect(capped.title.count <= 140)
        #expect(capped.from.count <= 100)
        #expect(capped.place.count <= 100)
        #expect(capped.workspace.count <= 60)
        #expect(capped.when.count <= 60)
        #expect(capped.badge.count <= 24)
        #expect(capped.meta.count == MessageAlertCards.maxMeta)
        #expect(capped.attachments.count == MessageAlertCards.maxAttachments)
        #expect(capped.reactions.count == MessageAlertCards.maxReactions)
        #expect(capped.thread.count == MessageAlertCards.maxThread)

        // Initials edge cases (Bug #3 fix)
        #expect(MessageAlertCards.initials(for: "Dana Reyes") == "DR")
        #expect(MessageAlertCards.initials(for: "Alex Rivera <alex@example.com>") == "AR")
        #expect(MessageAlertCards.initials(for: "Alex Rivera (Engineering)") == "AR")
        #expect(MessageAlertCards.initials(for: "alex.rivera@example.com") == "AR")
        #expect(MessageAlertCards.initials(for: "@otto") == "O")
        #expect(MessageAlertCards.initials(for: "   ") == "")
        #expect(MessageAlertCards.initials(for: "🎉🚀") == "")
        #expect(MessageAlertCards.initials(for: "王小明") == "王")
    }

    // MARK: - 5. Multi-Card Digests (Blank-Line & Duplicates), Wire Verbs & Delivery States

    @Test func blankLineDigestDuplicateAlertsAllActionVerbsAndDeliveryStatesWorkEndToEnd() throws {
        // Blank-line-separated 4-card digest with NO `---` rules + before intro + after note
        let digest = """
        While you were away — 4 new alerts:

        [Slack DM] Dana Reyes: Ready to flip the pilot flag?

        [Discord] Maya Lin in #design: Uploaded refreshed icons.

        [GitHub PR] acme/ios#412 by Sam Patel: Ready for another look.

        [Slack DM] Dana Reyes: Ready to flip the pilot flag?
        """
        let msg = ChatMessage(id: "d-multi", role: .assistant, parts: [.text(digest)], timestamp: Date(), rowId: 50)
        let cards = alertRows(in: [msg])
        #expect(cards.count == 4)
        #expect(Set(cards.map(\.0.id)).count == 4, "All 4 digest rows must have unique rowIds, even duplicates")

        // All 5 action wire verbs round-trip, strip tags in RosterPreview/SessionSearch, and stay out of DraftCards.isNormalHumanTurn.
        let actions: [MessageAlertCards.ActionKind] = [.reply, .respond, .investigate, .followUp, .custom("Acknowledge")]
        for action in actions {
            var alert = cards[0].1.alert
            alert.action = action
            let wire = MessageAlertCards.replyMessage(alert, text: "Handled via \(action.buttonTitle)")
            let parsed = try #require(MessageAlertCards.reply(in: wire), "Failed to parse wire for \(action)")
            #expect(parsed.id == alert.id)
            #expect(parsed.text == "Handled via \(action.buttonTitle)")
            #expect(MessageAlertCards.bubbleWords(wire) == "Handled via \(action.buttonTitle)")
            let preview = RosterPreview.cleanPreviewText(wire)
            #expect(!preview.contains("[Hermes HQ "), "Wire tag leaked to preview: \(preview)")
            #expect(SessionSearch.resultName(title: nil, firstMessage: wire, source: nil) == nil,
                    "Wire tag leaked into SessionSearch resultName for \(action)")
            let uMsg = ChatMessage(id: "u-\(action.wireVerb)", role: .user, parts: [.text(wire)], timestamp: Date(), rowId: 51)
            #expect(!DraftCards.isNormalHumanTurn(uMsg))
        }

        // Delivery states: queued -> sending -> sent -> failed. [alerts] Duplicates #1 and #4 are the same message, so a
        // reply to either marks both (every card with that id above the reply); the other cards stay open.
        let dupWire = MessageAlertCards.replyMessage(cards[3].1.alert, text: "Ship it!")
        let queuedCards = alertRows(in: [msg], queued: [dupWire])
        #expect(queuedCards[0].1.reply == MessageAlertCards.RowReply(text: "Ship it!", delivery: .queued))
        #expect(queuedCards[1].1.reply == nil && queuedCards[2].1.reply == nil)
        #expect(queuedCards[3].1.reply == MessageAlertCards.RowReply(text: "Ship it!", delivery: .queued))

        var failedReply = ChatMessage(id: "u-fail", role: .user, parts: [.text(dupWire)], timestamp: Date(), rowId: 52)
        failedReply.error = "Offline"
        let failedCards = alertRows(in: [msg, failedReply])
        #expect(failedCards[3].1.reply?.delivery == .failed)
        #expect(failedCards[3].1.hasReplied, "unconfirmed: it may have gone, so the card never sends it again")

        // Reach lookback finds alert message when a later user reply arrives
        let spacer = ChatMessage(id: "sp", role: .assistant, parts: [.text("Noted.")], timestamp: Date(), rowId: 53)
        let sentReply = ChatMessage(id: "u-ok", role: .user, parts: [.text(dupWire)], timestamp: Date(), rowId: 54)
        let reached = MessageAlertCards.reach(from: 2, floor: 0, in: [msg, spacer, sentReply])
        #expect(reached == 0)

        // Existing rich tool card (Draft) suppresses duplicate plain-text extraction on the same message
        let draftCall = ToolCall(id: "dr1", name: DraftCards.tool, title: "Draft",
                                 argsText: ChatJSON.stringify(.object([
                                     "app": .string("Slack"), "to": .string("#launch"), "body": .string("Draft text"),
                                 ])), summary: nil, state: .done, durationSeconds: nil)
        let mixedMsg = ChatMessage(id: "mix", role: .assistant, parts: [
            .text("[Slack] Dana Reyes in #launch: Original message"),
            .tool(draftCall),
        ], timestamp: Date(), rowId: 55)
        #expect(alertRows(in: [mixedMsg]).isEmpty)
    }

    // MARK: - 6. Cross-Cutting Wiring (TranscriptCache, ProgressNotes, UpdateGroups, ActivityRows, VoiceFold, ToolNow)

    @Test func allCrossCuttingSubsystemsPreserveAndRespectEveryAlertTool() throws {
        let allTools = Array(MessageAlertCards.tools).sorted()
        #expect(allTools.count >= 11)

        var parts: [ChatPart] = []
        for (i, toolName) in allTools.enumerated() {
            let args: [String: JSONValue] = [
                "app": .string("GitHub"),
                "from": .string("Sam Patel"),
                "body": .string(String(repeating: "Detail \(i). ", count: 120)),
                "url": .string("https://github.com/acme/app/pull/\(i + 1)"),
            ]
            #expect(MessageAlertCards.wholeArgsText(name: toolName, args: args) != nil)
            let phrase = ToolNow.phrase(toolName, args: args)
            #expect(!phrase.isEmpty && !phrase.contains("_"), "ToolNow phrase raw/empty for \(toolName): \(phrase)")
            parts.append(.tool(toolCall(args, name: toolName, id: "t-\(i)")))
        }

        // TranscriptCache compaction preserves EVERY alert tool's arguments intact
        let msg = ChatMessage(id: "tc-m1", role: .assistant, parts: parts, timestamp: Date(), rowId: 1)
        let compacted = TranscriptCache.withoutToolDetails(TranscriptEntry(messages: [msg], meta: [:], savedAt: Date()))
        #expect(compacted.messages[0].parts.count == allTools.count)
        for part in compacted.messages[0].parts {
            guard case .tool(let kept) = part else { Issue.record("Expected tool part"); continue }
            #expect(MessageAlertCards.parse(kept) != nil, "TranscriptCache dropped args for \(kept.name)")
        }

        // ProgressNotes never folds intro text before an alert tool card; UpdateGroups recognizes alert tools as asking/user-facing
        let introPlusAlert = ChatMessage(
            id: "pn-1",
            role: .assistant,
            parts: [.text("Checking alerts now."), parts[0]],
            timestamp: Date(),
            rowId: 2
        )
        let followUp = ChatMessage(id: "pn-2", role: .assistant, parts: [.text("Done.")], timestamp: Date(), rowId: 3)
        let input = makeInput([introPlusAlert, followUp])
        #expect(ProgressNotes.folded(introPlusAlert, at: 0, input: input).isEmpty)

        // Folded live-voice turns keep alert cards visible in the main chat stream
        let built = ChatRowBuilder.build(input)
        let alertRow = try #require(built.first { if case .prompt(let p) = $0.kind, case .alert = p.kind { return true }; return false })
        #expect(ChatRowBuilder.keepsInFoldedVoiceTurn(alertRow))
    }

    // MARK: - 7. Live UIKit Cell Reuse, Hit-Testing & Accessibility Ordering

    @Test func liveCardViewHandlesRapidReuseHitTestAndAccessibilityAcrossAllCategories() throws {
        let view = MessageAlertCardView(frame: CGRect(x: 0, y: 0, width: 375, height: 600))
        var replyCount = 0
        var openCount = 0
        var bodyToggleCount = 0
        var threadCount = 0
        view.onReply = { replyCount += 1 }
        view.onOpenLink = { openCount += 1 }
        view.onBodyToggle = { bodyToggleCount += 1 }
        view.onThread = { threadCount += 1 }

        let scenarios: [MessageAlertCardRow] = [
            // 1. Full Slack with reactions, attachments, thread, long body (bodyToggle + threadToggle + 2 buttons = 4 interactive)
            MessageAlertCardRow(
                alert: try #require(MessageAlertCards.parse(toolCall([
                    "app": .string("Slack"), "workspace": .string("Acme"), "from": .string("Dana Reyes"),
                    "where": .string("#launch"), "when": .string("11:03 AM"), "badge": .string("Mention"),
                    "body": .string((1...12).map { "Line \($0): detailed status update for the pilot rollout." }.joined(separator: "\n")),
                    "attachments": .array([.object(["name": .string("Checklist.pdf"), "note": .string("2 pages")])]),
                    "reactions": .array([.string("🚀 3"), .string("👀 2")]),
                    "thread": .array([.object(["from": .string("Alex"), "text": .string("Earlier message")])]),
                    "url": .string("https://acme.slack.com/archives/C1/p1"),
                ]))),
                rowId: "r1", messageId: "m1"
            ),
            // 2. Sentry critical with 4 meta pills + Investigate + Open (2 buttons, 0 chips, 0 reactions, 0 toggles)
            MessageAlertCardRow(
                alert: try #require(MessageAlertCards.parse(toolCall([
                    "app": .string("Sentry"), "workspace": .string("Prod"), "where": .string("api"),
                    "badge": .string("Incident"), "title": .string("TypeError"), "body": .string("Spike on /sync."),
                    "events": .number(42), "env": .string("us-east"), "status": .string("Open"), "priority": .string("P1"),
                    "url": .string("https://acme.sentry.io/issues/99"),
                ], name: "incident_alert"))),
                rowId: "r2", messageId: "m2"
            ),
            // 3. Read-only card with 0 buttons, 0 pills, 0 toggles
            MessageAlertCardRow(
                alert: try #require(MessageAlertCards.parse(toolCall([
                    "app": .string("Notification"), "body": .string("Nightly snapshot verified."), "replyable": .bool(false),
                ], name: "notification_card"))),
                rowId: "r3", messageId: "m3"
            ),
            // 4. Calendar with Join Zoom + Respond + replied receipt
            MessageAlertCardRow(
                alert: try #require(MessageAlertCards.parse(toolCall([
                    "app": .string("Google Calendar"), "from": .string("Dana Reyes"), "when": .string("2:00 PM"),
                    "badge": .string("Reminder"), "title": .string("Design Review"), "body": .string("Review cards."),
                    "url": .string("https://zoom.us/j/1234567890"),
                ], name: "calendar_alert"))),
                rowId: "r4", messageId: "m4",
                reply: MessageAlertCards.RowReply(text: "On my way!", delivery: .sent)
            ),
            // 5. Plain 1-button iMessage (no link, only Reply)
            MessageAlertCardRow(
                alert: try #require(MessageAlertCards.extractPlainText("💬 **New iMessage** from Jordan Kim (11:19 AM): Grab coffee?")).alert,
                rowId: "r5", messageId: "m5"
            ),
        ]

        // Cycle forward and backward to simulate aggressive UITableView cell reuse
        for row in scenarios + scenarios.reversed() {
            let layout = MessageAlertCardLayout.make(row, gap: 6, width: 375, category: .large)
            guard case .prompt(let p) = layout.content, let g = p.alert else {
                Issue.record("Missing layout")
                continue
            }
            view.frame = CGRect(x: 0, y: 0, width: 375, height: layout.height)
            view.configure(g)

            let expectedControls = g.buttons.count + (g.bodyToggle != nil ? 1 : 0) + (g.threadToggle != nil ? 1 : 0)
            #expect(view.ordered.count == expectedControls, "Stale/missing controls after reuse for \(row.rowId)")
            for control in view.ordered {
                #expect(!control.isHidden)
            }

            // Empty background interior must pass through (hitTest == nil)
            #expect(view.hitTest(CGPoint(x: 2, y: 2), with: nil) == nil)

            // Every visible action button is hittable at its center
            for (_, frame) in g.buttons {
                let hit = view.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
                #expect(hit != nil, "Action button not hittable at \(frame) for \(row.rowId)")
            }
        }

        // Trigger all callbacks via synthetic actions on the first (full Slack) scenario
        let fullLayout = MessageAlertCardLayout.make(scenarios[0], gap: 6, width: 375, category: .large)
        if case .prompt(let p) = fullLayout.content, let g = p.alert {
            view.frame = CGRect(x: 0, y: 0, width: 375, height: fullLayout.height)
            view.configure(g)
            for control in view.ordered {
                if let btn = control as? UIButton {
                    btn.sendActions(for: .primaryActionTriggered)
                } else if let ctrl = control as? UIControl {
                    ctrl.sendActions(for: .touchUpInside)
                }
            }
            #expect(replyCount == 1)
            #expect(openCount == 1)
            #expect(bodyToggleCount == 1)
            #expect(threadCount == 1)
        }
        view.cancelLoads()
    }

    @Test func widePaneReconfigureKeepsAlertOverlayAlignedWithCard() throws {
        let paneWidth: CGFloat = 1100
        let fit = ReadableColumn.fit(pane: paneWidth)
        #expect(fit.margin > 0)

        let alert = try #require(MessageAlertCards.parse(toolCall([
            "app": .string("Slack"), "workspace": .string("Acme"), "from": .string("Dana Reyes"),
            "where": .string("#launch"), "when": .string("11:03 AM"),
            "body": .string((1...10).map { "Line \($0): status update for the pilot rollout." }.joined(separator: "\n")),
            "url": .string("https://example.com/archives/C1/p1"),
        ])))
        let collapsedCard = MessageAlertCardRow(alert: alert, rowId: "r-wide", messageId: "m-wide", bodyExpanded: false)
        let expandedCard = MessageAlertCardRow(alert: alert, rowId: "r-wide", messageId: "m-wide", bodyExpanded: true)
        let collapsedRow = PromptRows.row(id: "r-wide", messageId: "m-wide", kind: .alert(collapsedCard), scope: "stress")
        let expandedRow = PromptRows.row(id: "r-wide", messageId: "m-wide", kind: .alert(expandedCard), scope: "stress")

        let collapsedLayout = MessageAlertCardLayout.make(collapsedCard, gap: 6, width: fit.width, category: .large)
        let expandedLayout = MessageAlertCardLayout.make(expandedCard, gap: 6, width: fit.width, category: .large)

        let cell = ChatPromptCell(style: .default, reuseIdentifier: ChatPromptCell.reuse)
        cell.frame = CGRect(x: 0, y: 0, width: paneWidth, height: collapsedLayout.height)
        cell.configure(collapsedRow, layout: collapsedLayout)
        cell.setNeedsLayout()
        cell.layoutIfNeeded()
        #expect(cell.contentView.bounds.origin.x == -fit.margin)

        // Clicking More reconfigures the already-shifted cell; the overlay must keep origin .zero.
        cell.frame = CGRect(x: 0, y: 0, width: paneWidth, height: expandedLayout.height)
        cell.configure(expandedRow, layout: expandedLayout)
        let overlay = try #require(cell.alertViews.view)
        #expect(overlay.frame.origin == .zero)
        #expect(overlay.frame.size == cell.contentView.bounds.size)
        overlay.cancelLoads()
    }

    // MARK: - 8. Extreme Layout Geometry (Unicode/RTL/Long Words/AX) & ReDoS Performance

    @Test func extremeLayoutMatrixAndReDoSPerformanceStayWithinStrictBounds() throws {
        let longToken = String(repeating: "SupercalifragilisticUnbreakableToken", count: 4)
        let longBody = (1...35).map { "Line \($0): \(longToken) مرحبا بالعالم 日本語テスト 👨‍👩‍👧‍👦 🇺🇸" }.joined(separator: "\n")
        let extreme = try #require(MessageAlertCards.parse(toolCall([
            "app": .string("Google Calendar"),
            "workspace": .string(longToken),
            "from": .string("أميرة الأحمد \(longToken)"),
            "where": .string("#\(longToken)"),
            "when": .string("Tomorrow 2:00 PM – 3:30 PM CST"),
            "badge": .string("Reminder"),
            "title": .string("🚀 \(longToken)"),
            "body": .string(longBody),
            "meta": .array([
                .object(["label": .string("Attendees"), "value": .string(longToken)]),
                .object(["label": .string("Status"), "value": .string("Confirmed")]),
                .object(["label": .string("Room"), "value": .string("Building 4 · 3F")]),
            ]),
            "attachments": .array([
                .object(["name": .string("\(longToken).pdf"), "note": .string("18.4 MB")]),
            ]),
            "reactions": .array([.string("👨‍👩‍👧‍👦 12"), .string("🇺🇸 5"), .string("🚀 99")]),
            "thread": .array([.object(["from": .string("Dana"), "text": .string("Earlier context")])]),
            "url": .string("https://zoom.us/j/1234567890"),
        ], name: "calendar_alert")))

        let widths: [CGFloat] = [280, 320, 375, 430, 720, 1024]
        let categories: [UIContentSizeCategory] = [.extraSmall, .large, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge]

        for width in widths {
            for cat in categories {
                let collapsed = MessageAlertCardLayout.make(
                    MessageAlertCardRow(alert: extreme, rowId: "ex", messageId: "m", bodyExpanded: false),
                    gap: 6, width: width, category: cat
                )
                let expanded = MessageAlertCardLayout.make(
                    MessageAlertCardRow(alert: extreme, rowId: "ex", messageId: "m", bodyExpanded: true),
                    gap: 6, width: width, category: cat
                )
                #expect(expanded.height > collapsed.height, "Expanded 35-line body must grow taller at w=\(width) cat=\(cat.rawValue)")

                for layout in [collapsed, expanded] {
                    guard case .prompt(let p) = layout.content, let g = p.alert, let card = p.cardFrame else {
                        Issue.record("Missing layout")
                        continue
                    }
                    #expect(layout.height.isFinite && layout.height > 60)
                    #expect(card.width.isFinite && card.height.isFinite && card.maxY < layout.height)
                    // Buttons must stay inside card horizontal bounds and never intersect each other.
                    for (i, (_, rect)) in g.buttons.enumerated() {
                        #expect(rect.width > 0 && rect.height >= 44)
                        #expect(rect.minX >= card.minX && rect.maxX <= card.maxX + 0.5,
                                "Button overflows card at w=\(width) cat=\(cat.rawValue): \(rect) vs \(card)")
                        for j in (i + 1)..<g.buttons.count {
                            #expect(!rect.intersects(g.buttons[j].1),
                                    "Buttons intersect at w=\(width) cat=\(cat.rawValue)")
                        }
                    }
                    // [quiet-card] The drawn words' tap targets (Thread, More) get the same checks as the buttons:
                    // 44 pt, inside the card, clear of every other target.
                    let hits = g.buttons.map(\.1) + [g.threadToggle, g.bodyToggle].compactMap { $0 }
                    for (i, rect) in hits.enumerated() {
                        #expect(rect.width >= 44 && rect.height >= 44)
                        #expect(rect.minX >= card.minX && rect.maxX <= card.maxX + 0.5 && rect.maxY <= card.maxY + 0.5,
                                "Tap target leaves the card at w=\(width) cat=\(cat.rawValue): \(rect) vs \(card)")
                        for other in hits[(i + 1)...] {
                            #expect(!rect.intersects(other), "Tap targets intersect at w=\(width) cat=\(cat.rawValue)")
                        }
                    }
                    // [quiet-card] Every drawn line (facts included) must stay inside the card's horizontal bounds.
                    for placed in p.texts {
                        #expect(placed.frame.minX >= card.minX && placed.frame.maxX <= card.maxX + 0.5)
                    }
                }
            }
        }

        // ReDoS / pathological input timing budget: 60 adversarial strings must complete well under 1 second.
        let pathological: [String] = [
            "Slack " + String(repeating: "a ", count: 1000),
            String(repeating: "From: ", count: 200) + "Slack",
            "GitHub " + String(repeating: "— ", count: 300) + "test",
            String(repeating: "[Slack] ", count: 100),
            "💬 " + String(repeating: "*", count: 500) + "Slack" + String(repeating: "*", count: 500),
            String(repeating: "> Slack line\n", count: 150),
            "Sentry " + String(repeating: "(11:03 AM) ", count: 100),
            "Linear " + String(repeating: "ENG-123 ", count: 200),
            "Discord " + String(repeating: "in #channel ", count: 150),
            "Dana " + String(repeating: "mentioned ", count: 200) + "on Slack:",
        ]
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for round in 0..<6 {
                for sample in pathological {
                    _ = MessageAlertCards.extractPlainTextBatch(sample + " \(round)")
                }
            }
        }
        #expect(elapsed < .seconds(1), "Plain-text extraction took too long on pathological inputs: \(elapsed)")
    }

    // MARK: - 9. Natural-Prose Alerts, Bot Commentary + Actual Message Preview, & Inline Markdown

    @Test func naturalProseAlertsWithActionLinksAndInlineMarkdownUpgradeCleanly() throws {
        // 1. Conversational urgent Slack DM with BOTH bot commentary AND actual message preview (`> "..."`).
        let urgentSlackWithPreview = """
        ⚡ Dana Reyes is waiting on Slack for the **staging webhook token** before the **3:30pm partner demo**. Jordan Park rotated the sandbox credentials this morning, so she may already have the latest value ready to share.
        > "Hey — do you have that staging webhook token handy? Need it before the 3:30 partner demo."
        [Open DM](https://acme.slack.com/archives/D0123DANA/p1700000000123456)
        """
        let extractedWithPreview = try #require(MessageAlertCards.extractPlainText(urgentSlackWithPreview))
        #expect(extractedWithPreview.alert.app == "Slack")
        #expect(extractedWithPreview.alert.workspace == "Acme")
        #expect(extractedWithPreview.alert.place == "DM")
        #expect(extractedWithPreview.alert.from == "Dana Reyes")
        #expect(extractedWithPreview.alert.badge == "Urgent")
        #expect(extractedWithPreview.alert.severity == .critical)
        #expect(extractedWithPreview.alert.link?.title == "Open DM")
        #expect(extractedWithPreview.alert.action == .reply)
        #expect(extractedWithPreview.alert.note.contains("staging webhook token"))
        #expect(!extractedWithPreview.alert.note.hasPrefix("⚡"))
        #expect(extractedWithPreview.alert.body == "Hey — do you have that staging webhook token handy? Need it before the 3:30 partner demo.")
        #expect(!extractedWithPreview.alert.body.contains("[Open DM]"))

        // Dual layout renders BOTH bot commentary AND inset preview box with accent bar + stripped VoiceOver.
        let dualLayout = MessageAlertCardLayout.make(
            MessageAlertCardRow(alert: extractedWithPreview.alert, rowId: "u1|alertt0", messageId: "u1"),
            gap: 6, width: 375, category: .large
        )
        if case .prompt(let p) = dualLayout.content, let g = p.alert {
            #expect(g.accentBar != nil)
            #expect(!p.accessibility.contains("**"))
            #expect(p.accessibility.contains("3:30pm partner demo"))
            #expect(p.accessibility.contains("do you have that staging webhook token handy"))
        } else {
            Issue.record("Expected prompt alert layout")
        }

        // 2. Structured `notify_message` carrying BOTH `note` (bot message) and `body` (actual message preview).
        let structuredDual = try #require(MessageAlertCards.parse(toolCall([
            "app": .string("Slack"),
            "workspace": .string("Acme"),
            "from": .string("Dana Reyes"),
            "where": .string("DM"),
            "when": .string("2:14 PM"),
            "badge": .string("Urgent"),
            "note": .string("Jordan rotated the sandbox credentials this morning, so she may already have the latest value."),
            "body": .string("Hey — do you have that staging webhook token handy before the 3:30 demo?"),
            "url": .string("https://acme.slack.com/archives/D0123DANA/p1"),
        ])))
        #expect(structuredDual.note.contains("Jordan rotated"))
        #expect(structuredDual.body.contains("staging webhook token handy"))
        #expect(structuredDual.hasBotNote && structuredDual.hasMessagePreview)
        #expect(structuredDual.copyableText == structuredDual.body)

        // 3. Labeled `Message:` preview and standalone quoted line both split cleanly into `note` + `body`.
        let labeledPreview = """
        ⚡ Elena Vance emailed about the **Q4 board deck** and needs sign-off before 5pm.
        Message: "Could you approve the revised Q4 margin slide before 5pm?"
        [Open in Gmail](https://mail.google.com/mail/u/0/#inbox/abc123)
        """
        let labeled = try #require(MessageAlertCards.extractPlainText(labeledPreview)).alert
        #expect(labeled.app == "Gmail")
        #expect(labeled.from == "Elena Vance")
        #expect(labeled.note.contains("Q4 board deck"))
        #expect(labeled.body == "Could you approve the revised Q4 margin slide before 5pm?")

        let standaloneQuote = """
        ⚡ Dana Reyes pinged you on Slack about the demo token.
        "Do you have that staging webhook token handy?"
        [Open DM](https://acme.slack.com/archives/D1/p2)
        """
        let quoted = try #require(MessageAlertCards.extractPlainText(standaloneQuote)).alert
        #expect(quoted.note.contains("pinged you on Slack"))
        #expect(quoted.body == "Do you have that staging webhook token handy?")

        // 4. Numbered item header (`#1920 · Dana Reyes · Acme Slack`) extracts sender + `#1920` meta pill cleanly.
        let numberedHeader = """
        ⚡ #1920 · Dana Reyes · Acme Slack
        Dana is waiting for the **staging webhook token** before the **3:30pm partner demo**.
        [Open DM](https://acme.slack.com/archives/D0123DANA/p1700000000123456)
        """
        let numbered = try #require(MessageAlertCards.extractPlainText(numberedHeader)).alert
        #expect(numbered.from == "Dana Reyes")
        #expect(numbered.meta.contains(where: { $0.value == "#1920" }))
        #expect(!numbered.note.contains("#1920"))
        #expect(numbered.body.isEmpty)

        // 5. Legacy note-only natural prose (no verbatim quote) stores commentary truthfully in `note`, with NO fake preview box.
        let urgentSlackNoteOnly = """
        ⚡ Dana Reyes is waiting on Slack for the **staging webhook token** before the **3:30pm partner demo**. Jordan Park rotated the sandbox credentials this morning, so she may already have the latest value ready to share.
        [Open DM](https://acme.slack.com/archives/D0123DANA/p1700000000123456)
        """
        let noteOnly = try #require(MessageAlertCards.extractPlainText(urgentSlackNoteOnly)).alert
        #expect(noteOnly.app == "Slack")
        #expect(noteOnly.from == "Dana Reyes")
        #expect(noteOnly.body.isEmpty)
        #expect(noteOnly.note.contains("3:30pm partner demo"))
        #expect(!noteOnly.note.contains("[Open DM]"))
        #expect(!noteOnly.note.hasPrefix("⚡"))
        #expect(noteOnly.copyableText == noteOnly.note)

        let renderedNote = MessageAlertCardLayout.bodyAttributed(noteOnly.note, .large)
        #expect(!renderedNote.string.contains("**"))
        #expect(renderedNote.string.contains("3:30pm partner demo"))
        let noteOnlyLayout = MessageAlertCardLayout.make(
            MessageAlertCardRow(alert: noteOnly, rowId: "u1|alertt1", messageId: "u1"),
            gap: 6, width: 375, category: .large
        )
        if case .prompt(let p) = noteOnlyLayout.content, let g = p.alert {
            #expect(g.accentBar == nil)
            #expect(!p.accessibility.contains("**"))
        } else {
            Issue.record("Expected prompt alert layout")
        }

        // 6. GitHub, Calendar, Vercel, linkless urgent, and multi-card natural digests all parse cleanly.
        let ghNatural = """
        Sam Patel requested your review on `acme/ios-app#412` and asked about the dark-mode contrast ratio.
        [View PR](https://github.com/acme/ios-app/pull/412)
        """
        let gh = try #require(MessageAlertCards.extractPlainText(ghNatural)).alert
        #expect(gh.app == "GitHub")
        #expect(gh.from == "Sam Patel")
        #expect(gh.place == "acme/ios-app#412")
        #expect(gh.badge == "Review")
        #expect(gh.link?.title == "View PR")

        let calNatural = "Design Review starts in 10 minutes with Dana Reyes and Alex Rivera. [Join Zoom](https://zoom.us/j/1234567890)"
        let cal = try #require(MessageAlertCards.extractPlainText(calNatural)).alert
        #expect(cal.app == "Zoom")
        #expect(cal.isMeetingLink)
        #expect(cal.badge == "Reminder")
        #expect(cal.action == .respond)
        #expect(cal.link?.title == "Join Zoom")
        #expect(!cal.body.isEmpty)

        let vercelNatural = "🚨 Build failed on main in `hermes-web` with exit code 1 during typecheck.\n[View Deploy](https://vercel.com/acme/hermes-web/deployments/dpl_123)"
        let vercel = try #require(MessageAlertCards.extractPlainText(vercelNatural)).alert
        #expect(vercel.app == "Vercel")
        #expect(vercel.severity == .critical)
        #expect(vercel.action == .investigate)
        #expect(!vercel.body.isEmpty)

        let linklessUrgent = "⚡ Dana Reyes is waiting on Slack for the onboarding link before 4pm."
        let linkless = try #require(MessageAlertCards.extractPlainText(linklessUrgent)).alert
        #expect(linkless.app == "Slack")
        #expect(linkless.from == "Dana Reyes")
        #expect(linkless.badge == "Urgent")

        let naturalDigest = """
        ⚡ Dana Reyes is waiting on Slack for the staging webhook token before 3:30pm.
        > "Do you have the staging token handy?"
        [Open DM](https://acme.slack.com/archives/D1/p1)

        📧 Elena Vance sent an email asking for sign-off on the Q4 deck.
        > "Can you sign off on the Q4 deck today?"
        [Open in Gmail](https://mail.google.com/mail/u/0/#inbox/abc)
        """
        let batch = try #require(MessageAlertCards.extractPlainTextBatch(naturalDigest))
        #expect(batch.alerts.count == 2)
        #expect(batch.alerts.map(\.app) == ["Slack", "Gmail"])
        #expect(batch.alerts.allSatisfy { $0.hasBotNote && $0.hasMessagePreview })

        // Ordinary inbox summary prose & casual link explanations must NOT trigger natural-prose extraction!
        let inboxSummary = """
        Morning inbox check: **Team 7 unread, Billing 4, Support 1.** Support came down from 34 open threads yesterday, and all remaining items are tagged for Friday.

        I archived 8 older threads earlier, so the rest were cleared from another mail client.
        """
        #expect(MessageAlertCards.extractPlainTextBatch(inboxSummary) == nil)
        #expect(MessageAlertCards.extractPlainTextBatch("Here's the link to the repo we discussed earlier.\n[Open in GitHub](https://github.com/acme/ios-app)") == nil)
        #expect(MessageAlertCards.extractPlainTextBatch("You can find the design tokens in Figma.\n[Open in Figma](https://www.figma.com/file/abc/Tokens)") == nil)
    }
}
