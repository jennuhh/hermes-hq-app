// [alerts] Rich incoming notification & event cards in chat across every external service:
// - Messaging & chat: Slack, Discord, Microsoft Teams, Messages / iMessage / SMS, WhatsApp, Telegram, Signal, Intercom, Zendesk, Front, Google Chat
// - Email: Gmail, Outlook, Apple Mail, iCloud Mail, generic Email
// - Calendar & meetings: Google Calendar, Apple Calendar, Calendar, Zoom, Google Meet, Calendly
// - Code, issues & docs: GitHub, GitLab, Linear, Jira, Asana, Trello, ClickUp, Monday, Notion, Figma, Google Docs / Drive / Sheets
// - Ops, monitoring & deploys: Sentry, PagerDuty, Datadog, Better Stack, Vercel, Netlify, Cloudflare, AWS, CircleCI, Supabase
// - Commerce & CRM: Stripe, PayPal, Shopify, HubSpot, Salesforce
// - Social & calls: X / Twitter, LinkedIn, Phone, Voicemail, Missed Call
//
// Three entry paths feed the same native card:
// 1. Structured tool calls (`notify_message`, `slack_notification`, `notification_card`, `email_notification`,
//    `calendar_alert`, `github_notification`, `incident_alert`, …) with full metadata, facts, attachments, reactions,
//    thread context, permalink, and tailored actions (Reply / Respond / Investigate / Follow Up / custom / read-only).
// 2. High-confidence plain-text extraction (single alert or multi-alert digest batch) on settled assistant replies,
//    so existing bots render rich cards immediately without misclassifying ordinary prose or duplicating cron hand-offs.
// 3. Plugin cards (`display_kind: "plugin_card"`) carrying alert directives or known notification plugin payloads.
//
// Everything reads the transcript alone, so cards stay identical across relaunches and devices. Quick actions go back
// as an ordinary user message starting with `[Hermes HQ alert n-<8hex>: <verb>]`, whose bubble shows only your words.

import CryptoKit
import Foundation
import os

nonisolated enum MessageAlertCards {
    static let tool = "notify_message"
    static let slackTool = "slack_notification"
    static let tools: Set<String> = [
        tool,
        slackTool,
        "notification_card",
        "alert_card",
        "notify_alert",
        "show_notification",
        "email_notification",
        "calendar_alert",
        "event_notification",
        "github_notification",
        "incident_alert",
    ]
    /// Keep alert tool arguments whole up to 64 KB (matches `AskCards.maxArgsBytes`).
    static let maxArgsBytes = 64_000
    static let maxAttachments = 4
    static let maxReactions = 6
    static let maxMeta = 4
    static let maxThread = 30
    static let maxPlainTextChars = 2800
    static let maxBatchPlainTextChars = 6400
    static let maxBatchCards = 6

    enum Category: String, Hashable, Sendable {
        case messaging
        case email
        case calendar
        case issue
        case ops
        case commerce
        case social
        case call
        case general
    }

    enum Severity: String, Hashable, Sendable {
        case normal
        case positive
        case warning
        case critical
    }

    enum ActionKind: Hashable, Sendable {
        case reply
        case respond
        case investigate
        case followUp
        case custom(String)
        case none

        var buttonTitle: String {
            switch self {
            case .reply: "Reply"
            case .respond: "Respond"
            case .investigate: "Investigate"
            case .followUp: "Follow Up"
            case .custom(let label): label
            case .none: ""
            }
        }

        var symbolName: String {
            switch self {
            case .reply, .respond: "arrowshape.turn.up.left"
            case .investigate, .followUp, .custom: "sparkles"
            case .none: ""
            }
        }

        var wireVerb: String {
            switch self {
            case .reply: "reply"
            case .respond: "respond"
            case .investigate: "investigate"
            case .followUp: "follow_up"
            case .custom: "action"
            case .none: ""
            }
        }

        var bannerLead: String {
            switch self {
            case .reply: "Replying to"
            case .respond: "Responding to"
            case .investigate: "Investigating"
            case .followUp: "Following up on"
            case .custom(let label): label
            case .none: ""
            }
        }

        /// [alerts] `.sent` only knows the words reached the bot, so the receipt never claims "Replied". A bot-named
        /// action reads "Sent" too: its own label ("Refund") would look like a button still waiting (your bubble names it).
        var receiptLead: String {
            switch self {
            case .reply, .respond, .custom, .none: "Sent"
            case .investigate: "Asked to investigate"
            case .followUp: "Asked to follow up"
            }
        }

        /// [alerts] The bubble for a quick action sent with no words of its own.
        var emptyWord: String {
            switch self {
            case .reply, .none: "Reply"
            case .respond: "Respond"
            case .investigate: "Investigate"
            case .followUp: "Follow up"
            case .custom(let label): label
            }
        }

        var sendingLead: String {
            switch self {
            case .reply: "Sending reply…"
            case .respond: "Sending response…"
            case .investigate, .followUp, .custom, .none: "Sending…"
            }
        }

        var queuedLead: String {
            switch self {
            case .reply: "Reply queued"
            case .respond: "Response queued"
            case .investigate, .followUp, .custom, .none: "Queued"
            }
        }

        var contextInstruction: String {
            switch self {
            case .reply: "draft or send this reply."
            case .respond: "respond to or update this event."
            case .investigate: "investigate or act on this alert."
            case .followUp: "follow up on this alert."
            // [alerts] The label rides in the footer so the bot (and an empty bubble) knows which action it was.
            case .custom(let label): "\(label): handle this request for the alert."
            case .none: "act on this alert."
            }
        }
    }

    struct MetaField: Hashable, Sendable {
        var label: String
        var value: String

        var displayText: String {
            label.isEmpty ? value : "\(label): \(value)"
        }
    }

    struct Attachment: Hashable, Sendable {
        var name: String
        var note: String
    }

    struct Reaction: Hashable, Sendable {
        var emoji: String
        var count: Int?

        var label: String {
            if let count, count > 0 { return "\(emoji) \(count)" }
            return emoji
        }
    }

    struct Link: Hashable, Sendable {
        var title: String
        var url: URL
    }

    struct ReplyTo: Hashable, Sendable {
        var app: String
        var to: String = ""
        var place: String = ""
        var from: String = ""
        var threadRef: String = ""
    }

    struct Alert: Hashable, Sendable {
        var id: String
        /// Source app ("Slack", "Gmail", "GitHub", "Google Calendar", "Sentry", …).
        var app: String
        /// Optional workspace / organization / server / account name ("Acme").
        var workspace: String = ""
        /// Who sent or triggered it ("Dana Reyes", "Sam Patel", "Acme Corp").
        var from: String = ""
        /// Channel, repo/issue, room, or location ("#launch", "DM", "acme/ios-app#412", "Production").
        var place: String = ""
        /// Human timestamp or event window ("11:03 AM", "2m ago", "2:00 PM – 2:30 PM").
        var when: String = ""
        /// Optional short badge pill ("DM", "Mention", "Review", "CI Failed", "Incident", "Meeting").
        var badge: String = ""
        /// Optional short headline, email subject, event title, or issue title above the message preview.
        var title: String = ""
        /// Optional message / commentary from the bot alongside the actual external message preview (`body`).
        var note: String = ""
        /// The actual external message preview (verbatim words or event text); empty when only a bot summary (`note`) exists.
        var body: String
        var category: Category = .messaging
        var severity: Severity = .normal
        /// Compact structured facts ("Status: In Review", "Branch: main", "Events: 42", "Amount: $149.00").
        var meta: [MetaField] = []
        var attachments: [Attachment] = []
        var reactions: [Reaction] = []
        var thread: [DraftCards.Message] = []
        var link: Link? = nil
        var replyTo: ReplyTo? = nil
        var suggestedReply: String = ""
        var action: ActionKind = .reply

        var hasMessagePreview: Bool { !body.isEmpty }
        var hasBotNote: Bool { !note.isEmpty }
        /// [alerts] Copy gives the headline too, so a copied email keeps its subject.
        var copyableText: String {
            [title, body.isEmpty ? note : body].filter { !$0.isEmpty }.joined(separator: "\n")
        }

        var isSlack: Bool {
            if app.lowercased().contains("slack") { return true }
            if let host = link?.url.host?.lowercased() {
                return host == "slack.com" || host.hasSuffix(".slack.com")
            }
            return false
        }

        /// [alerts] The meeting host decides, never a "Join …" title on some other site.
        var isMeetingLink: Bool {
            guard let link else { return false }
            return MessageAlertCards.isMeetingURL(link.url)
        }

        /// Who/where a quick action targets, for the composer banner and wire message.
        var replyDestination: String {
            let targetApp = (replyTo?.app.isEmpty == false ? replyTo!.app : app).trimmingCharacters(in: .whitespaces)
            let to = (replyTo?.to.isEmpty == false ? replyTo!.to : from).trimmingCharacters(in: .whitespaces)
            let wherePlace = (replyTo?.place.isEmpty == false ? replyTo!.place : place).trimmingCharacters(in: .whitespaces)
            let isDM = wherePlace.lowercased() == "dm" || wherePlace.lowercased() == "direct message"
            var parts: [String] = []
            if !to.isEmpty {
                if !wherePlace.isEmpty && !isDM && wherePlace.lowercased() != to.lowercased() {
                    parts.append("\(to) in \(wherePlace)")
                } else {
                    parts.append(to)
                }
            } else if !wherePlace.isEmpty {
                parts.append(wherePlace)
            } else if !title.isEmpty {
                parts.append(String(title.prefix(48)))
            }
            if parts.isEmpty {
                if !targetApp.isEmpty { return "\(targetApp) alert" }
                return "alert"
            }
            return parts.joined(separator: " · ")
        }
    }

    enum DeliveryState: Hashable, Sendable {
        case sent
        case sending
        case queued
        case failed
    }

    struct RowReply: Hashable, Sendable {
        var text: String
        var delivery: DeliveryState
    }

    /// Plain-text extraction result for a single notification.
    struct ExtractedPlainText: Hashable, Sendable {
        var before: String
        var alert: Alert
        var after: String
    }

    /// Plain-text extraction result for one or more notifications in a single settled message or cron digest.
    struct ExtractedPlainTextBatch: Hashable, Sendable {
        var before: String
        var alerts: [Alert]
        var after: String
    }

    // MARK: Service Registry

    struct ServiceDef: Sendable {
        var canonical: String
        var aliases: [String]
        var hosts: [String]
        var category: Category
        var defaultAction: ActionKind
    }

    static let services: [ServiceDef] = [
        // Messaging & chat
        ServiceDef(canonical: "Slack", aliases: ["slack"], hosts: ["slack.com"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Discord", aliases: ["discord"], hosts: ["discord.com", "discordapp.com"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Microsoft Teams", aliases: ["microsoft teams", "ms teams", "teams"], hosts: ["teams.microsoft.com"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "iMessage", aliases: ["imessage"], hosts: [], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Messages", aliases: ["messages", "sms", "text message", "text"], hosts: [], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "WhatsApp", aliases: ["whatsapp"], hosts: ["whatsapp.com", "wa.me"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Telegram", aliases: ["telegram"], hosts: ["telegram.org", "t.me"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Signal", aliases: ["signal"], hosts: [], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Google Chat", aliases: ["google chat", "gchat"], hosts: ["chat.google.com"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Mattermost", aliases: ["mattermost"], hosts: ["mattermost.com"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Intercom", aliases: ["intercom"], hosts: ["intercom.com"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Zendesk", aliases: ["zendesk"], hosts: ["zendesk.com"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Front", aliases: ["front"], hosts: ["frontapp.com"], category: .messaging, defaultAction: .reply),
        ServiceDef(canonical: "Help Scout", aliases: ["help scout", "helpscout"], hosts: ["helpscout.com"], category: .messaging, defaultAction: .reply),

        // Email
        ServiceDef(canonical: "Gmail", aliases: ["gmail", "google mail"], hosts: ["mail.google.com"], category: .email, defaultAction: .reply),
        ServiceDef(canonical: "Spark", aliases: ["spark", "spark mail"], hosts: ["sparkmailapp.com"], category: .email, defaultAction: .reply),
        ServiceDef(canonical: "Outlook", aliases: ["outlook", "microsoft outlook"], hosts: ["outlook.office.com", "outlook.office365.com", "outlook.live.com"], category: .email, defaultAction: .reply),
        ServiceDef(canonical: "Apple Mail", aliases: ["apple mail", "icloud mail"], hosts: [], category: .email, defaultAction: .reply),
        ServiceDef(canonical: "Email", aliases: ["email", "mail"], hosts: [], category: .email, defaultAction: .reply),

        // Calendar & meetings
        ServiceDef(canonical: "Google Calendar", aliases: ["google calendar", "gcal"], hosts: ["calendar.google.com"], category: .calendar, defaultAction: .respond),
        ServiceDef(canonical: "Apple Calendar", aliases: ["apple calendar"], hosts: [], category: .calendar, defaultAction: .respond),
        ServiceDef(canonical: "Calendar", aliases: ["calendar"], hosts: [], category: .calendar, defaultAction: .respond),
        ServiceDef(canonical: "Zoom", aliases: ["zoom"], hosts: ["zoom.us"], category: .calendar, defaultAction: .respond),
        ServiceDef(canonical: "Google Meet", aliases: ["google meet"], hosts: ["meet.google.com"], category: .calendar, defaultAction: .respond),
        ServiceDef(canonical: "Calendly", aliases: ["calendly"], hosts: ["calendly.com"], category: .calendar, defaultAction: .respond),

        // Code, issues & docs
        ServiceDef(canonical: "GitHub", aliases: ["github"], hosts: ["github.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "GitLab", aliases: ["gitlab"], hosts: ["gitlab.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Linear", aliases: ["linear"], hosts: ["linear.app"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Jira", aliases: ["jira"], hosts: ["atlassian.net"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Asana", aliases: ["asana"], hosts: ["asana.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Trello", aliases: ["trello"], hosts: ["trello.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "ClickUp", aliases: ["clickup"], hosts: ["clickup.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Monday", aliases: ["monday.com", "monday"], hosts: ["monday.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Todoist", aliases: ["todoist"], hosts: ["todoist.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Basecamp", aliases: ["basecamp"], hosts: ["basecamp.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Notion", aliases: ["notion"], hosts: ["notion.so", "notion.site"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Figma", aliases: ["figma"], hosts: ["figma.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Google Docs", aliases: ["google docs", "google sheets"], hosts: ["docs.google.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Google Drive", aliases: ["google drive"], hosts: ["drive.google.com"], category: .issue, defaultAction: .reply),
        ServiceDef(canonical: "Loom", aliases: ["loom"], hosts: ["loom.com"], category: .issue, defaultAction: .reply),

        // Ops, monitoring & deploys
        ServiceDef(canonical: "Sentry", aliases: ["sentry"], hosts: ["sentry.io"], category: .ops, defaultAction: .investigate),
        ServiceDef(canonical: "PagerDuty", aliases: ["pagerduty"], hosts: ["pagerduty.com"], category: .ops, defaultAction: .investigate),
        ServiceDef(canonical: "Datadog", aliases: ["datadog"], hosts: ["datadoghq.com"], category: .ops, defaultAction: .investigate),
        ServiceDef(canonical: "Better Stack", aliases: ["better stack", "betterstack"], hosts: ["betterstack.com"], category: .ops, defaultAction: .investigate),
        ServiceDef(canonical: "Vercel", aliases: ["vercel"], hosts: ["vercel.com"], category: .ops, defaultAction: .investigate),
        ServiceDef(canonical: "Netlify", aliases: ["netlify"], hosts: ["netlify.com"], category: .ops, defaultAction: .investigate),
        ServiceDef(canonical: "Cloudflare", aliases: ["cloudflare"], hosts: ["cloudflare.com"], category: .ops, defaultAction: .investigate),
        ServiceDef(canonical: "CircleCI", aliases: ["circleci"], hosts: ["circleci.com"], category: .ops, defaultAction: .investigate),
        ServiceDef(canonical: "Supabase", aliases: ["supabase"], hosts: ["supabase.com"], category: .ops, defaultAction: .investigate),
        ServiceDef(canonical: "AWS", aliases: ["aws", "amazon web services"], hosts: ["aws.amazon.com"], category: .ops, defaultAction: .investigate),

        // Commerce & CRM
        ServiceDef(canonical: "Stripe", aliases: ["stripe"], hosts: ["stripe.com"], category: .commerce, defaultAction: .followUp),
        ServiceDef(canonical: "PayPal", aliases: ["paypal"], hosts: ["paypal.com"], category: .commerce, defaultAction: .followUp),
        ServiceDef(canonical: "Shopify", aliases: ["shopify"], hosts: ["shopify.com", "myshopify.com"], category: .commerce, defaultAction: .followUp),
        ServiceDef(canonical: "HubSpot", aliases: ["hubspot"], hosts: ["hubspot.com"], category: .commerce, defaultAction: .followUp),
        ServiceDef(canonical: "Salesforce", aliases: ["salesforce"], hosts: ["salesforce.com", "force.com"], category: .commerce, defaultAction: .followUp),

        // Social & calls
        ServiceDef(canonical: "X", aliases: ["twitter", "x"], hosts: ["x.com", "twitter.com"], category: .social, defaultAction: .reply),
        ServiceDef(canonical: "LinkedIn", aliases: ["linkedin"], hosts: ["linkedin.com"], category: .social, defaultAction: .reply),
        ServiceDef(canonical: "Voicemail", aliases: ["voicemail"], hosts: [], category: .call, defaultAction: .reply),
        ServiceDef(canonical: "Missed Call", aliases: ["missed call"], hosts: [], category: .call, defaultAction: .reply),
        ServiceDef(canonical: "Phone", aliases: ["phone", "facetime"], hosts: [], category: .call, defaultAction: .reply),
    ]

    /// Alias pattern sorted longest-first so `"google calendar"` / `"microsoft teams"` match before `"calendar"` / `"teams"`.
    private static let plainServiceAlternation: String = {
        let excludedBareAliases: Set<String> = ["x", "text", "mail", "front", "monday", "phone", "signal", "spark"]
        let all = services.flatMap(\.aliases)
            .filter { !excludedBareAliases.contains($0) }
            .sorted { $0.count > $1.count }
        return all.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
    }()

    /// Stricter alias set allowed inside `[Service]` brackets and explicit `"New <Service> ..."` headlines.
    private static let bracketServiceAlternation: String = {
        let all = services.flatMap(\.aliases)
            .filter { $0 != "x" } // avoid matching `[x]` markdown checkboxes!
            .sorted { $0.count > $1.count }
        return all.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
    }()

    private static let knownHosts: Set<String> = Set(services.flatMap(\.hosts))

    /// [alerts] Pattern #2 and `namedHeaderRx` take these everyday words as a service only in brackets ("[Calendar]")
    /// or as a bare headline ("Calendar Reminder"), never to open a sentence ("Monday meeting moved to 3 PM.").
    private static let bracketOnlyAliases: Set<String> = ["monday", "text", "calendar", "email", "teams"]

    static func service(named raw: String) -> ServiceDef? {
        let clean = DraftCards.split(app: raw).name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return nil }
        if let exact = services.first(where: { $0.canonical.lowercased() == clean || $0.aliases.contains(clean) }) {
            return exact
        }
        // [alerts] Whole words only: "Mailchimp" is not Email, "Bloomberg" not Loom, "TeamSnap" not Teams. With no
        // match the bot's own app name stays, with the generic look.
        return serviceByWords(in: clean, minAliasLength: 2)
    }

    /// Lowercased runs of letters and digits: "Acme Slack (DM)" -> ["acme", "slack", "dm"].
    private static func wordTokens(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static let aliasTokens: [(def: ServiceDef, aliases: [(alias: String, words: [String])])] = services.map { def in
        (def, def.aliases.map { ($0, wordTokens($0)) })
    }

    /// Whether `run` appears in `words`, in order and side by side.
    private static func containsRun(_ words: [String], _ run: [String]) -> Bool {
        guard !run.isEmpty, run.count <= words.count else { return false }
        return (0...(words.count - run.count)).contains { Array(words[$0..<($0 + run.count)]) == run }
    }

    /// The first registered service (registry order) one of whose aliases appears in `text` as whole words.
    private static func serviceByWords(in text: String, minAliasLength: Int, hostedOnly: Bool = false) -> ServiceDef? {
        let words = wordTokens(text)
        guard !words.isEmpty else { return nil }
        for entry in aliasTokens where !hostedOnly || !entry.def.hosts.isEmpty {
            for alias in entry.aliases where alias.alias.count >= minAliasLength && containsRun(words, alias.words) {
                return entry.def
            }
        }
        return nil
    }

    static func service(for url: URL) -> ServiceDef? {
        guard let host = url.host?.lowercased() else { return nil }
        var clean = host
        while clean.hasSuffix(".") { clean.removeLast() }
        for def in services {
            for domain in def.hosts {
                if clean == domain || clean.hasSuffix("." + domain) { return def }
            }
        }
        return nil
    }

    static func service(fromEmail raw: String) -> ServiceDef? {
        let lower = raw.lowercased()
        guard let at = lower.lastIndex(of: "@") else { return nil }
        let domain = String(lower[lower.index(after: at)...])
            .trimmingCharacters(in: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-")).inverted)
        if domain == "gmail.com" || domain == "googlemail.com" { return service(named: "Gmail") }
        if domain == "outlook.com" || domain == "hotmail.com" || domain == "live.com" { return service(named: "Outlook") }
        if domain == "icloud.com" || domain == "me.com" { return service(named: "Apple Mail") }
        return nil
    }

    static func isMeetingURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == "zoom.us" || host.hasSuffix(".zoom.us") { return true }
        if host == "meet.google.com" { return true }
        if (host == "teams.microsoft.com" || host.hasSuffix(".teams.microsoft.com")),
           url.path.lowercased().contains("meetup") { return true }
        if host == "webex.com" || host.hasSuffix(".webex.com") { return true }
        return false
    }

    // MARK: Add-on Handshake

    static let cardsPath = "/alerts/cards"

    static func cardsUntold(_ status: [String: Any]?) -> Bool {
        (status?["alertCards"] as? NSNumber)?.boolValue == true
            && (status?["alertCardsShown"] as? NSNumber)?.boolValue != true
    }

    // MARK: Tool Call Parsing

    static func wholeArgsText(name: String, args: [String: JSONValue]) -> String? {
        guard tools.contains(name), !args.isEmpty else { return nil }
        let text = ChatJSON.stringify(.object(args))
        return text.utf8.count <= maxArgsBytes ? text : nil
    }

    private static let parseCache = OSAllocatedUnfairLock(initialState: [String: Alert?]())

    static func parse(_ call: ToolCall) -> Alert? {
        guard tools.contains(call.name), call.state != .failed, let text = call.argsText else { return nil }
        let cacheKey = call.name + "|" + text
        if let hit = parseCache.withLock({ $0[cacheKey] }) { return hit }
        let defaultApp: String = {
            switch call.name {
            case slackTool: "Slack"
            case "email_notification": "Email"
            case "calendar_alert", "event_notification": "Calendar"
            case "github_notification": "GitHub"
            case "incident_alert": "Incident"
            default: ""
            }
        }()
        let parsed = ChatJSON.parse(string: text)?.object.flatMap { o -> Alert? in
            guard var alert = parse(o, defaultApp: defaultApp) else { return nil }
            // [alerts] The id the add-on hands the bot (alerts.py `alert_id`): the raw trimmed `app`, `from`, `where`
            // and `body` args, so a reply's mark matches the id the bot was told. Canonical names stay for display.
            let rawBody = trimmed(o["body"])
            if !rawBody.isEmpty {
                alert.id = id(app: trimmed(o["app"]), from: trimmed(o["from"]), place: trimmed(o["where"]), body: rawBody)
            }
            return alert
        }
        parseCache.withLock { cache in
            if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
            cache[cacheKey] = parsed
        }
        return parsed
    }

    static func parse(_ o: [String: JSONValue], defaultApp: String = "") -> Alert? {
        let body = firstTrimmed(o, ["body", "preview", "message_preview", "actual_message", "quote", "excerpt", "snippet", "message", "text", "content", "description"])
        var note = firstTrimmed(o, ["note", "bot_note", "bot_message", "bot_comment", "commentary", "context", "bot_summary", "assistant_note", "reason", "notes"])
        let rawSummary = firstTrimmed(o, ["summary"])
        var title = line(firstValue(o, ["title", "subject", "headline", "event"]), 140)
        if !rawSummary.isEmpty {
            if !body.isEmpty && note.isEmpty && (rawSummary.count > 90 || rawSummary.contains("\n") || rawSummary.contains(". ") || rawSummary.hasSuffix(".")) {
                if rawSummary != body { note = rawSummary }
            } else if title.isEmpty {
                title = line(.string(rawSummary), 140)
            } else if note.isEmpty && rawSummary != body && rawSummary != title {
                note = rawSummary
            }
        }
        if !note.isEmpty && note == body { note = "" }
        guard !body.isEmpty || !note.isEmpty || !title.isEmpty else { return nil }

        let link = parseLink(o, fallbackApp: defaultApp)
        let from = line(firstValue(o, ["from", "sender", "author", "user", "person", "organizer", "caller", "customer"]), 100)
        var rawApp = line(firstValue(o, ["app", "platform", "source", "service", "provider"]), 40)
        let genericApps: Set<String> = ["", "email", "mail", "notification", "alert", "calendar", "meeting", "event"]
        if genericApps.contains(rawApp.lowercased()) {
            if let url = link?.url, let inferred = service(for: url) {
                // Keep "Google Calendar" even if the join link is Zoom; only upgrade generic names when they agree or rawApp is empty.
                if rawApp.isEmpty || rawApp.lowercased() == "notification" || rawApp.lowercased() == "alert"
                    || (rawApp.lowercased() == "email" && inferred.category == .email)
                    || (rawApp.lowercased() == "mail" && inferred.category == .email)
                    || (rawApp.lowercased() == "calendar" && inferred.category == .calendar) {
                    rawApp = inferred.canonical
                }
            } else if rawApp.isEmpty || rawApp.lowercased() == "email" || rawApp.lowercased() == "mail",
                      let inferred = service(fromEmail: from) {
                rawApp = inferred.canonical
            }
        }
        if rawApp.isEmpty {
            rawApp = defaultApp.isEmpty ? "Notification" : defaultApp
        }

        let splitApp = DraftCards.split(app: rawApp)
        let appBase = splitApp.name.isEmpty ? rawApp : splitApp.name
        let def = service(named: appBase)
        let app = def?.canonical ?? appBase

        var workspace = line(firstValue(o, ["workspace", "team", "server", "via", "org", "organization", "account"]), 60)
        if workspace.isEmpty { workspace = line(.string(splitApp.via), 60) }
        if workspace.isEmpty, let url = link?.url { workspace = slackWorkspace(from: url) ?? "" }

        var place = line(firstValue(o, ["where", "channel", "place", "room", "conversation", "repo", "repository", "project", "location"]), 100)
        if place.isEmpty {
            place = line(firstValue(o, ["issue", "pr", "ticket"]), 60)
        }
        let when = line(firstValue(o, ["when", "time", "timestamp", "sent", "date"]), 60)
        // [alerts] Not `event` or `type`: `event` is already the title, and `type: "message"` is no badge.
        var badge = line(firstValue(o, ["badge", "kind", "tag", "event_type", "status_badge"]), 24)
        if !badge.isEmpty, badge.lowercased() == title.lowercased() { badge = "" }
        if badge.isEmpty, o["urgent"]?.bool == true { badge = "Urgent" }
        if badge.isEmpty, o["mention"]?.bool == true { badge = "Mention" }
        if badge.isEmpty, o["critical"]?.bool == true { badge = "Critical" }
        let normalizedBadge = normalizeBadge(badge)

        let effectiveBody = (body.isEmpty && note.isEmpty) ? title : body
        let effectiveTitle = (body.isEmpty && note.isEmpty) ? "" : title
        let severityText = [effectiveBody, note].filter { !$0.isEmpty }.joined(separator: " ")

        let category = parseCategory(o["category"], service: def, app: app, badge: normalizedBadge)
        let severity = parseSeverity(o["severity"] ?? o["level"], badge: normalizedBadge, category: category, title: effectiveTitle, body: severityText)
        let meta = parseMeta(o, existingPlace: place, existingWhen: when, existingBadge: normalizedBadge, existingNote: note)

        let idSeed = effectiveBody.isEmpty ? note : effectiveBody
        let alertId = id(app: app, from: from, place: place, body: idSeed)
        let resolvedLink = link.map { Link(title: linkTitle($0.title, app: app, url: $0.url), url: $0.url) }

        var alert = Alert(
            id: alertId,
            app: app,
            workspace: workspace,
            from: from,
            place: place,
            when: when,
            badge: normalizedBadge,
            title: effectiveTitle,
            note: note,
            body: app.lowercased().contains("slack") ? cleanSlackMrkdwn(effectiveBody) : effectiveBody,
            category: category,
            severity: severity,
            meta: meta
        )
        alert.attachments = parseAttachments(o["attachments"])
        alert.reactions = parseReactions(o["reactions"])
        alert.thread = DraftCards.thread(o["thread"])
        alert.link = resolvedLink
        alert.replyTo = parseReplyTo(o["reply_to"], fallback: alert)
        alert.suggestedReply = trimmed(firstValue(o, ["suggested_reply", "draft", "reply"]))
        alert.action = parseAction(o, category: category, severity: severity, badge: normalizedBadge, hasExplicitReplyTo: o["reply_to"] != nil)
        return alert
    }

    private static let alertDirectives: Set<String> = [
        tool, slackTool, "notification_card", "alert_card", "notify_alert", "show_notification",
        "message_alert", "slack_alert", "email_notification", "email_alert", "calendar_alert",
        "event_notification", "event_alert", "github_notification", "github_alert", "incident_alert",
        "alert", "notification",
    ]

    /// Parses a Hermes `plugin_card` whose directive or pluginId represents an external alert/notification.
    static func parsePluginCard(_ card: PluginCard, text: String) -> Alert? {
        let directive = (card.directiveName ?? "").lowercased()
        let pluginLower = card.pluginId.lowercased()
        let isAlertDirective = alertDirectives.contains(directive)
        // [alerts] Whole words: "context-saver" is not Messages ("text"), "frontend-preview" not Front.
        let matchedService = serviceByWords(in: pluginLower, minAliasLength: 4)
        let isNotifyPlugin = matchedService != nil
            || pluginLower.contains("notify") || pluginLower.contains("alert")
            || pluginLower.contains("inbox") || pluginLower.contains("mail")
            || pluginLower.contains("calendar")

        guard isAlertDirective || isNotifyPlugin else { return nil }
        if !card.directiveAttrs.isEmpty {
            // [alerts] Attributes make an alert only under an alert directive; any other plugin card stays its notice.
            guard isAlertDirective else { return nil }
            var obj: [String: JSONValue] = [:]
            for (k, v) in card.directiveAttrs { obj[k] = .string(v) }
            if obj["body"] == nil && obj["text"] == nil && obj["message"] == nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                obj["body"] = .string(text)
            }
            return parse(obj, defaultApp: matchedService?.canonical ?? "")
        }
        if let extracted = extractPlainText(text) {
            return extracted.alert
        }
        return nil
    }

    // MARK: Plain-Text Multi-Service & Multi-Card Extraction

    private static let plainBatchCache = OSAllocatedUnfairLock(initialState: [String: ExtractedPlainTextBatch?]())

    /// Detects a single plain-text external notification (convenience wrapper over `extractPlainTextBatch`).
    static func extractPlainText(_ raw: String) -> ExtractedPlainText? {
        guard let batch = extractPlainTextBatch(raw), let first = batch.alerts.first else { return nil }
        return ExtractedPlainText(before: batch.before, alert: first, after: batch.after)
    }

    /// Detects one or more plain-text external notifications in a settled assistant reply or cron delivery,
    /// returning structured `Alert` cards plus any genuine bot commentary before/after. Returns nil for ordinary prose.
    static func extractPlainTextBatch(_ raw: String) -> ExtractedPlainTextBatch? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxBatchPlainTextChars else { return nil }
        guard mightContainNotification(trimmed) else { return nil }
        if let hit = plainBatchCache.withLock({ $0[trimmed] }) { return hit }
        let extracted = extractPlainTextBatchUncached(trimmed)
        plainBatchCache.withLock { cache in
            if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
            cache[trimmed] = extracted
        }
        return extracted
    }

    /// Cheap pre-filter so ordinary chat bubbles skip regex work entirely.
    private static func mightContainNotification(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.contains("http://") || lower.contains("https://") {
            for host in knownHosts where lower.contains(host) { return true }
        }
        let fastKeywords = [
            "slack", "discord", "teams", "imessage", "whatsapp", "telegram", "signal",
            "gmail", "outlook", "apple mail", "email", "calendar", "gcal", "zoom", "google meet", "calendly",
            "github", "gitlab", "linear", "jira", "asana", "trello", "clickup", "notion", "figma", "google docs", "google drive",
            "sentry", "pagerduty", "datadog", "better stack", "vercel", "netlify", "cloudflare", "circleci", "supabase", "aws",
            "stripe", "paypal", "shopify", "hubspot", "salesforce", "zendesk", "intercom", "twitter", "linkedin",
            "voicemail", "missed call", "meeting in ", "meeting starting", "deploy failed", "build failed", "ci failed",
            "sms", "text message", "new message from", "invited you to", "emailed you", "texted you", "left a voicemail", "left you a voicemail",
            "open dm", "open thread", "open email", "view pr", "join zoom", "join meet",
        ]
        return fastKeywords.contains { lower.contains($0) }
    }

    private static let anyHTTPSURLRx = TRx(#"https://[^\s<>)\]"']+"#, [.caseInsensitive])
    private static let anyMarkdownLinkRx = TRx(#"\[([^\]\n]{1,80})\]\((https://[^\s)]+)\)"#, [.caseInsensitive])
    private static let bareLinkLineRx = TRx(#"^\s*(?:link|permalink|open(?:\s+in\s+[a-z0-9 ]{2,24})?|join(?:\s+[a-z0-9 ]{2,24})?|url)\s*:\s*(https://\S+)\s*$"#, [.caseInsensitive])

    /// Replies that talk *about* bot actions, setup instructions, or empty checks rather than forwarding an incoming alert.
    private static let nonAlertLeadRx = TRx(
        #"^(?:(?:i['’]?ve |i |i just |i['’]?ve just )?(?:sent|posted|replied|emailed|texted|messaged|drafted|created|opened|merged|closed|deployed|scheduled|rescheduled|cancelled|canceled|updated|checked|searched|looked|found no|didn['’]t find|could(?:n['’]t| not)|will|can)\b|sent (?:it|that|your|the)\b|posted (?:it|that|to)\b|done\s*[—–:-]|no new |nothing new (?:in|on)\b|all caught up\b|your (?:revised |updated )?(?:slack |email |gmail |discord |teams )?draft\b|here(?:'s| is) how to\b|to set up )"#,
        [.caseInsensitive]
    )

    /// Explicit notification header patterns across all supported services.
    private static let explicitHeaderPatterns: [TRx] = [
        // 1. "[Slack] ...", "[Slack DM] ...", "[Gmail] ...", "[Discord] ...", "[GitHub PR] ...", "[Sentry Alert] ..."
        TRx(#"^\[(?:\#(bracketServiceAlternation))(?:\s+(?:dm|direct\s+message|mention|notification|alert|message|thread|reply|pr|pull\s+request|issue|review|error|incident|deploy|build|ci|payment|dispute|order|lead|invite|reminder|meeting|event|comment|ticket|update))?\]"#, [.caseInsensitive]),

        // 2. "New Slack DM ...", "Urgent Gmail from ...", "GitHub PR Merged ...", "GitHub Review Requested ...", "Sentry Alert ...", "Vercel Deploy Failed ..."
        TRx(#"^(?:new\s+|urgent\s+|upcoming\s+|critical\s+)?(?:\#(bracketServiceAlternation))\s+(?:(?:pr|pull\s+request)\s+(?:review(?:\s+request(?:ed)?)?|merged|approved|comment|closed|opened)|(?:issue|ticket)\s+(?:assigned|comment|closed|opened|mention|updated)|message|dm|direct\s+message|mention|notification|alert|thread\s+reply|reply|ping|ticket|email|mail|invite|invitation|reminder|meeting|event|comment|review(?:\s+request(?:ed)?)?|pr|pull\s+request|issue|assigned|merged|approved|release|shared|incident|error|warning|outage|monitor\s+down|resolved|triggered|deploy(?:ment)?\s+(?:failed|ready|succeeded)|deployed|build\s+(?:failed|passed)|ci\s+(?:failed|passed)|workflow\s+failed|payment(?:\s+failed)?|failed\s+payment|dispute|chargeback|refund|order|invoice|lead|deal)\b"#, [.caseInsensitive]),

        // 3. "New email from ..." / "Urgent email from ..." / "New text message from ..." / "New SMS from ..."
        TRx(#"^(?:new|urgent)\s+(?:text\s+message|email|mail|gmail|outlook|text|sms|imessage|dm|direct\s+message|voicemail|missed\s+call)\b"#, [.caseInsensitive]),

        // 4. "Missed call from ..." / "Voicemail from ..." / "Meeting in 10 min ..." / "Upcoming meeting ..."
        TRx(#"^(?:(?:new\s+)?(?:missed\s+call|voicemail)\b|(?:upcoming\s+)?(?:meeting|event|call)\s+(?:starting\s+|starts\s+)?in\s+\d+\s*(?:m|min|mins|minute|minutes|h|hr|hour|hours)\b|upcoming\s+(?:meeting|event)\s*(?:[:—–-]|in\b))"#, [.caseInsensitive]),

        // 5. "Slack · Dana Reyes · #launch" / "Gmail · Alex Rivera · 11:03 AM" / "GitHub · acme/ios#412 · Review"
        TRx(#"^(?:\#(plainServiceAlternation))\s*[·|•]\s*\S"#, [.caseInsensitive]),

        // 6. "Slack — Dana Reyes in #launch" / "Sentry — Production" (validated further so prose definitions never match)
        TRx(#"^(?:\#(plainServiceAlternation))\s*[—–-]\s*\S"#, [.caseInsensitive]),

        // 7. Natural person-action sentence: "Dana Reyes mentioned you in #launch on Slack:", "Alex Rivera emailed you:", "Sam Patel requested your review on GitHub:"
        TRx(#"^[A-Za-z0-9][^\n:]{0,50}?\s+(?:sent(?:\s+you)?\s+a\s+(?:\#(bracketServiceAlternation))\s+(?:message|dm|direct\s+message|email|text)|(?:dm['’]?d|messaged|pinged|mentioned)\s+you\s+(?:(?:in\s+#[^\s,;:]+\s+)?on\s+(?:\#(bracketServiceAlternation))|on\s+(?:\#(bracketServiceAlternation))(?:\s+in\s+#[^\s,;:]+)?)|emailed\s+you(?:\s+(?:on|via)\s+(?:gmail|outlook|apple\s+mail))?|texted\s+you(?:\s+(?:on|via)\s+(?:imessage|messages|whatsapp|signal|sms))?|requested\s+your\s+review\s+(?:on|in)\s+(?:github|gitlab)|assigned\s+(?:you|[^\s]+)\s+(?:to\s+you\s+)?(?:on|in)\s+(?:linear|jira|github|gitlab|asana)|commented\s+on\s+[^\n:]{1,40}\s+(?:on|in)\s+(?:github|gitlab|linear|jira|notion|figma|google\s+docs)|left\s+(?:you\s+)?a\s+voicemail|invited\s+you\s+to\b)"#, [.caseInsensitive]),
    ]

    /// Brief 1-line intro sentences bots often prepend before one or more notification blocks.
    private static let introLeadRx = TRx(
        #"^(?:heads?\s+up|fyi|just\s+in|update|alert|ping|while\s+you\s+were\s+away|here(?:'s| is| are)\s+(?:what\s+came\s+in|\d+\s+new|the\s+latest|a\s+new)|you\s+(?:got|have)\s+(?:\d+|a)\s+(?:new\s+)?(?:notifications?|alerts?|messages?|emails?|updates?|slack|discord|github|calendar|linear)|new\s+(?:alert|notification|inbox|updates?))\b"#,
        [.caseInsensitive]
    )

    private static let kvFieldRx = TRx(
        #"^\s*(?:[-*•]\s*)?(?:\*\*)?(app|platform|source|service|workspace|team|server|org|account|from|sender|author|organizer|caller|customer|channel|in|where|room|repo|repository|project|location|time|when|timestamp|at|date|subject|title|event|meeting|issue|pr|ticket|status|priority|severity|branch|environment|env|amount|due|duration|attendees|events|assignee|order|invoice|reason|badge|kind|type|note|bot\s+note|context|commentary|preview|actual\s+message|original\s+message|quote|excerpt|message|text|body|notes|summary|transcript|error|attachment|file|link|url|permalink|join)(?:\*\*)?\s*:\s*(.+)$"#,
        [.caseInsensitive]
    )

    private static let channelTokenRx = TRx(#"(?:^|\s)(#[a-z0-9][a-z0-9._-]{0,60})\b"#, [.caseInsensitive])
    private static let issueKeyRx = TRx(#"(?:^|\s)([A-Z]{2,10}-\d{1,6}|[a-z0-9_.-]+/[a-z0-9_.-]+#\d{1,6}|#\d{1,6})\b"#)
    private static let repoRefRx = TRx(#"(?:^|\s)([a-z0-9_.-]+/[a-z0-9_.-]+#\d{1,6})\b"#)
    private static let parenMetaRx = TRx(#"\(([^()\n]{2,40})\)\s*:?\s*$"#)
    private static let timeValueRx = TRx(
        #"^(?:\d{1,2}:\d{2}(?:\s*[ap]m)?(?:\s*[–—-]\s*\d{1,2}:\d{2}(?:\s*[ap]m)?)?(?:\s+[A-Z]{2,4})?|\d+\s*(?:s|sec|secs|m|min|mins|h|hr|hrs)\s+ago|in\s+\d+\s*(?:m|min|mins|h|hr|hrs)|just\s+now|(?:today|yesterday|tomorrow)(?:\s+(?:at\s+)?\d{1,2}:\d{2}(?:\s*[ap]m)?)?|(?:mon|tue|wed|thu|fri|sat|sun|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s+\d{1,2}(?:,\s*\d{1,2}:\d{2}(?:\s*[ap]m)?)?)$"#,
        [.caseInsensitive]
    )
    private static let hrLineRx = TRx(#"^\s*(?:---+|\*\*\*+|___+)\s*$"#)

    private static func extractPlainTextBatchUncached(_ text: String) -> ExtractedPlainTextBatch? {
        if text.contains("```") || text.contains("~~~") || text.contains("::preview") || text.contains("#page:") { return nil }
        if text.range(of: #"(?m)^\s*\|?[-: ]+\|[-: |]+$"#, options: .regularExpression) != nil { return nil }

        let rawLines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard !rawLines.isEmpty else { return nil }

        // Check first non-empty line for explicit non-alert confirmation/status phrasing.
        if let firstNonEmpty = rawLines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let cleanFirst = cleanHeaderCandidate(firstNonEmpty)
            if nonAlertLeadRx.test(cleanFirst) { return nil }
        }

        // Try multi-notification batch extraction when 2+ explicit notification sections appear.
        if let batch = tryExtractMultipleAlerts(rawLines) {
            return batch
        }

        // Try multi-notification natural-prose batch (e.g. 2+ urgent alerts each ending in an action link).
        if let batch = tryExtractMultipleNaturalAlerts(rawLines) {
            return batch
        }

        // Do not collapse a multi-section document separated by horizontal rules (`---`) into a single alert card.
        if rawLines.contains(where: { hrLineRx.test($0) }) { return nil }

        // [alerts] Two or more headers that didn't split into cards (back to back, bulleted, or more than
        // `maxBatchCards`) stay a plain bubble, never one card that hands every alert to the first sender.
        let headerLines = rawLines.filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && !t.hasPrefix(">") && isExplicitStructuredHeader(cleanHeaderCandidate(t))
        }
        if headerLines.count >= 2 { return nil }

        // Single notification extraction (structured header / KV / quote first, then natural-prose alert fallback).
        guard text.count <= maxPlainTextChars else { return nil }
        if let single = extractSinglePlainText(rawLines) {
            return ExtractedPlainTextBatch(before: single.before, alerts: [single.alert], after: single.after)
        }
        if let natural = extractNaturalProseAlert(rawLines) {
            return ExtractedPlainTextBatch(before: natural.before, alerts: [natural.alert], after: natural.after)
        }
        return nil
    }

    /// Splits a message into 2..maxBatchCards notifications when separated by `---` or distinct explicit alert headers.
    private static func tryExtractMultipleAlerts(_ lines: [String]) -> ExtractedPlainTextBatch? {
        // Locate all line indices that start a new explicit notification header (not inside a blockquote).
        var headerStarts: [Int] = []
        for idx in lines.indices {
            let raw = lines[idx].trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty, !raw.hasPrefix(">") else { continue }
            // Must be at top of message or preceded by a blank line or horizontal rule.
            if idx > 0 {
                let prev = lines[idx - 1].trimmingCharacters(in: .whitespaces)
                if !prev.isEmpty && !hrLineRx.test(prev) {
                    // Allow line 1 right after a short intro line at line 0.
                    let prevClean = cleanHeaderCandidate(prev)
                    if !(idx == 1 && introLeadRx.test(prevClean)) { continue }
                }
            }
            let clean = cleanHeaderCandidate(raw)
            if isExplicitStructuredHeader(clean) {
                headerStarts.append(idx)
            }
        }
        guard headerStarts.count >= 2, headerStarts.count <= maxBatchCards else { return nil }

        // Validate optional intro before first header.
        let beforeLines = lines[..<headerStarts[0]].filter { !hrLineRx.test($0) }
        let before = beforeLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !before.isEmpty {
            if before.count > 160 || nonAlertLeadRx.test(cleanHeaderCandidate(before)) { return nil }
        }

        var alerts: [Alert] = []
        var trailingAfter = ""
        for i in headerStarts.indices {
            let start = headerStarts[i]
            let end = i + 1 < headerStarts.count ? headerStarts[i + 1] : lines.count
            var slice = Array(lines[start..<end])
            while let last = slice.last, last.trimmingCharacters(in: .whitespaces).isEmpty || hrLineRx.test(last) {
                slice.removeLast()
            }
            // Reject if a horizontal rule still sits inside the slice (indicates a non-alert section between cards).
            if slice.contains(where: { hrLineRx.test($0) }) { return nil }
            guard let parsed = extractSinglePlainText(slice) else { return nil }
            // Middle cards must not swallow unparsed trailing prose (prevents shredding mixed essays).
            if i + 1 < headerStarts.count && !parsed.after.isEmpty { return nil }
            alerts.append(parsed.alert)
            if i + 1 == headerStarts.count { trailingAfter = parsed.after }
        }
        guard alerts.count >= 2 else { return nil }
        let cleanBefore = isReadyBoilerplate(before) ? "" : before
        let cleanAfter = isReadyBoilerplate(trailingAfter) ? "" : trailingAfter
        return ExtractedPlainTextBatch(before: cleanBefore, alerts: alerts, after: cleanAfter)
    }

    // MARK: Natural-Prose Alert Extraction

    private static let urgentLeadIcons: Set<Character> = ["⚡", "🚨", "⚠️", "⚠", "🔴", "❗", "‼️", "🔥"]
    private static let alertLeadIcons: Set<Character> = [
        "⚡", "🚨", "⚠️", "⚠", "🔴", "🟠", "❗", "‼️", "🔥",
        "🔔", "💬", "📩", "📨", "📧", "📅", "📆", "⏰", "📞", "💳", "📣", "📢", "🆕", "🟣",
    ]

    private static let naturalNonAlertLeadRx = TRx(
        #"^(?:here(?:'s| is| are)\s+the\s+link|you\s+can\s+find|we\s+decided|for\s+context|see\s+|check\s+out\s+|take\s+a\s+look|as\s+discussed|earlier\s+we|your\s+inbox(?:es)?\s+(?:are|is)|i\s+(?:archived|fixed|found\s+(?:a|the|this)\s+(?:article|doc|page|repo|file|guide)))\b"#,
        [.caseInsensitive]
    )

    private static let actionCTALabelRx = TRx(
        #"^(?:open|view|join|go\s+to|see)\s+(?:dm|direct\s+message|thread|message|chat|channel|email|mail|inbox|pr|pull\s+request|issue|ticket|alert|incident|deploy|deployment|build|event|meeting|call|zoom|meet|dispute|payment|order|in\s+[a-z0-9 ]{2,24}|on\s+[a-z0-9 ]{2,24}|this\s+(?:dm|thread|message|email|pr|issue|ticket|alert|event))$"#,
        [.caseInsensitive]
    )

    private static let strongMessageCTARx = TRx(
        #"^(?:open\s+(?:dm|direct\s+message|thread|message|email|mail)|open\s+in\s+(?:slack|gmail|spark|outlook|discord|teams|linear|github|jira|notion)|view\s+(?:alert|incident|pr|issue|ticket)|join\s+(?:zoom|meet|meeting|call))$"#,
        [.caseInsensitive]
    )

    private static let naturalAlertCueRx = TRx(
        #"\b(?:is\s+(?:waiting|asking|checking|looking|following\s+up)|waiting\s+(?:on|for)|pinged|messaged|dm['’]?d|dmed|replied|responded|followed\s+up|asked(?:\s+you|\s+about|\s+for|\s+in|\s+on)?|mentioned\s+you|tagged\s+you|sent\s+you|sent\s+an?\s+(?:dm|message|email|slack|note|file|link)|emailed(?:\s+(?:you|about|regarding|to|with|over))?|texted\s+you|left\s+(?:you\s+)?a\s+(?:comment|message|voicemail|note)|missed\s+(?:a\s+)?call|wants\s+to\s+know|needs\s+(?:your|a|the|it|to)|checking\s+in|reached\s+out|wrote\s+in|posted\s+in|starts?\s+in\s+\d+|starting\s+in\s+\d+|coming\s+up\s+in|requested\s+your\s+review|review\s+requested|assigned\s+(?:to\s+you|you)|build\s+failed|deploy(?:ment)?\s+failed|ci\s+failed|checks?\s+failed|alert\s+triggered|error\s+spike|is\s+down|outage|incident|dispute|chargeback|payment\s+failed)\b"#,
        [.caseInsensitive]
    )

    /// [alerts] The bot telling of its own work ("I opened a draft PR", "we've sent it") is no incoming alert.
    private static let selfWorkRx = TRx(
        #"\b(?:I|[Ww]e)(?:['’]ve|['’]ll|\s+have|\s+just|\s+also)?\s+(?:opened|created|drafted|sent|posted|made|fixed|updated|pushed|merged|wrote|added|filed|scheduled|moved|shared|replied|emailed|booked|started)\b"#
    )

    /// [alerts] A reply that opens on the user or the bot ("You asked about…", "Here's the…") is the bot talking.
    private static let selfLeadWords: Set<String> = [
        "you", "i", "we", "it", "i've", "i'll", "i'm", "we've", "we'll", "we're", "here's",
    ]

    private static let naturalLeadPersonRx = TRx(
        #"^(?:\*\*)?([A-Z][a-zA-Z'’-]+(?:\s+[A-Z][a-zA-Z'’-]+){0,2})(?:\*\*)?(?:\s*\([^()\n]{1,32}\))?\s+(?:is\s+(?:waiting|asking|checking|looking|following\s+up)|waiting|pinged|messaged|dm['’]?d|dmed|replied|responded|followed\s+up|asked|mentioned|tagged|sent|emailed|texted|left|wants|needs|reached\s+out|wrote|posted|requested|assigned|approved|commented|invited|called|just\s+(?:sent|emailed|messaged|pinged|replied|asked|posted|left|commented))\b"#
    )

    private static let nonPersonLeadWords: Set<String> = [
        "your", "the", "this", "that", "new", "build", "deploy", "deployment", "meeting", "event", "call",
        "design", "sprint", "weekly", "daily", "monthly", "alert", "error", "check", "checks", "payment",
        "order", "invoice", "ticket", "issue", "system", "service", "server", "urgent", "reminder",
        "heads", "quick", "just", "here", "please", "production", "staging", "slack", "gmail", "discord",
        "github", "gitlab", "linear", "sentry", "stripe", "vercel", "pagerduty", "datadog", "calendar",
        "zoom", "notion", "figma", "jira", "teams", "outlook", "email", "imessage", "whatsapp", "telegram",
        // [alerts] The user and the bot are never the sender of an incoming alert.
        "you", "i", "we", "it", "i've", "here's", "i'll", "we've",
    ]

    /// Splits a message into 2..maxBatchCards natural-prose alerts when separated by `---` or blank lines and
    /// each section is a self-contained natural-prose alert (e.g. ending in an `[Open DM]` / `[Open in Gmail]` link).
    private static func tryExtractMultipleNaturalAlerts(_ lines: [String]) -> ExtractedPlainTextBatch? {
        var blocks: [[String]] = []
        var current: [String] = []
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || hrLineRx.test(trimmed) {
                if !current.isEmpty {
                    blocks.append(current)
                    current = []
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { blocks.append(current) }
        guard blocks.count >= 2, blocks.count <= maxBatchCards + 2 else { return nil }

        var before = ""
        var startIdx = 0
        if let firstBlock = blocks.first {
            let firstText = firstBlock.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if firstBlock.count == 1, firstText.count <= 140, introLeadRx.test(cleanHeaderCandidate(firstText)),
               extractNaturalProseAlert(firstBlock) == nil {
                before = firstText
                startIdx = 1
            }
        }
        let alertBlocks = Array(blocks[startIdx...])
        guard alertBlocks.count >= 2, alertBlocks.count <= maxBatchCards else { return nil }

        var alerts: [Alert] = []
        for block in alertBlocks {
            guard let parsed = extractNaturalProseAlert(block), parsed.before.isEmpty, parsed.after.isEmpty else {
                return nil
            }
            alerts.append(parsed.alert)
        }
        guard alerts.count >= 2 else { return nil }
        return ExtractedPlainTextBatch(before: isReadyBoilerplate(before) ? "" : before, alerts: alerts, after: "")
    }

    private static let itemRefHeaderRx = TRx(
        #"^(?:#(\d{1,6}))\s*[·•—–|/-]\s*([A-Z][a-zA-Z'’-]+(?:\s+[A-Z][a-zA-Z'’-]+){0,2})(?:\s*[·•—–|/-]\s*(.+))?$"#
    )

    private static let previewLabelLineRx = TRx(
        #"^\s*(?:[-*•]\s*)?(?:\*\*)?(?:actual\s+message|original\s+message|message\s+preview|message|preview|quote|excerpt|they\s+wrote|he\s+wrote|she\s+wrote|says|wrote)(?:\*\*)?\s*:\s*(.*)$"#,
        [.caseInsensitive]
    )

    private static let standaloneQuotedLineRx = TRx(
        #"^\s*(?:[“"]([^”"\n]{8,})[”"])\s*$"#
    )

    /// Splits natural-prose alert lines into `(note: bot's message, preview: actual external message)` when the bot
    /// included a verbatim excerpt (a `>` blockquote, a labeled `Message:`/`Preview:`/`Quote:` line, or a standalone
    /// quoted line alongside its commentary). Returns `(prose, "")` when only bot commentary is present.
    private static func splitNaturalNoteAndPreview(_ lines: [String]) -> (note: String, preview: String) {
        // 1. Blockquote lines (`> ...`) represent the actual message preview.
        if lines.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }) {
            var quoteLines: [String] = []
            var noteLines: [String] = []
            for raw in lines {
                let t = raw.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix(">") {
                    let stripped = t.hasPrefix("> ") ? String(t.dropFirst(2)) : String(t.dropFirst())
                    quoteLines.append(stripped)
                } else {
                    noteLines.append(raw)
                }
            }
            // Drop any bare label line immediately introducing the quote (e.g. "Actual message:" / "Message:").
            while let last = noteLines.last?.trimmingCharacters(in: .whitespaces),
                  last.isEmpty || (previewLabelLineRx.groups(last)?[1]?.trimmingCharacters(in: .whitespaces).isEmpty == true) {
                noteLines.removeLast()
            }
            while noteLines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { noteLines.removeFirst() }
            let preview = unwrapOuterQuotes(quoteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
            let note = noteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !preview.isEmpty {
                return (note, preview)
            }
        }

        // 2. Explicit labeled preview line (`Message: "..."`, `Preview: ...`, `Quote: ...`, `Actual message: ...`).
        if let labelIdx = lines.firstIndex(where: { line in
            guard let g = previewLabelLineRx.groups(line), let rest = g[1] else { return false }
            return !rest.trimmingCharacters(in: .whitespaces).isEmpty
        }), let g = previewLabelLineRx.groups(lines[labelIdx]), let firstVal = g[1] {
            var previewParts = [firstVal.trimmingCharacters(in: .whitespaces)]
            var endIdx = labelIdx + 1
            while endIdx < lines.count {
                let trimmed = lines[endIdx].trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { break }
                if previewLabelLineRx.test(trimmed) { break }
                previewParts.append(trimmed)
                endIdx += 1
            }
            var noteLines = Array(lines[..<labelIdx])
            if endIdx < lines.count { noteLines.append(contentsOf: lines[endIdx...]) }
            let preview = unwrapOuterQuotes(previewParts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
            let note = noteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !preview.isEmpty {
                return (note, preview)
            }
        }

        // 3. Standalone double-quoted line alongside bot commentary (2+ non-empty lines).
        let nonEmptyIndices = lines.indices.filter { !lines[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        if nonEmptyIndices.count >= 2,
           let quoteIdx = nonEmptyIndices.first(where: { standaloneQuotedLineRx.test(lines[$0]) }),
           let inner = standaloneQuotedLineRx.groups(lines[quoteIdx])?[1]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !inner.isEmpty {
            var noteLines: [String] = []
            for (idx, line) in lines.enumerated() where idx != quoteIdx {
                noteLines.append(line)
            }
            let note = noteLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty {
                return (note, inner)
            }
        }

        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), "")
    }

    /// Detects natural conversational bot alerts (such as `"⚡ Dana Reyes is waiting on Slack for …\n[Open DM](https://…)"`)
    /// that summarize an incoming external message/event and end with an action link or carry an urgent alert icon + service cue.
    private static func extractNaturalProseAlert(_ rawLines: [String]) -> ExtractedPlainText? {
        var lines = rawLines
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        guard !lines.isEmpty else { return nil }

        let joined = lines.joined(separator: "\n")
        guard joined.count <= 1600 else { return nil }

        // Keep long multi-paragraph essays plain (allow at most 4 non-empty paragraphs so commentary + quote fits cleanly).
        let paragraphCount = joined.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        guard paragraphCount <= 4 else { return nil }

        let firstLine = lines[0].trimmingCharacters(in: .whitespaces)
        let cleanFirst = cleanHeaderCandidate(firstLine)
        if nonAlertLeadRx.test(cleanFirst) || naturalNonAlertLeadRx.test(cleanFirst) { return nil }

        // Optional 1-line intro before a leading-emoji alert paragraph.
        var before = ""
        if lines.count >= 2, introLeadRx.test(cleanFirst), !startsWithAlertIcon(firstLine),
           let nextIdx = lines.dropFirst().firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           startsWithAlertIcon(lines[nextIdx].trimmingCharacters(in: .whitespaces)) {
            before = firstLine
            lines = Array(lines[nextIdx...])
        }

        // Strip a leading markdown list bullet (`- `, `• `, `* `) on a single-item alert block (e.g. bulleted digest items).
        if let first = lines.first,
           let bulletRange = first.range(of: #"^\s*(?:[-•]|\*(?!\*))\s+"#, options: .regularExpression),
           !lines.dropFirst().contains(where: { $0.range(of: #"^\s*(?:[-•]|\*(?!\*))\s+"#, options: .regularExpression) != nil }) {
            let stripped = String(first[bulletRange.upperBound...])
            if !stripped.trimmingCharacters(in: .whitespaces).isEmpty {
                lines[0] = stripped
            }
        }

        let leadLine = lines[0].trimmingCharacters(in: .whitespaces)
        let hasUrgentIcon = startsWithUrgentIcon(leadLine)
        let hasAlertIcon = startsWithAlertIcon(leadLine)

        let extractedLink = extractTrailingActionLink(from: lines, allowBareServiceURL: hasAlertIcon)
        var bodyLines = extractedLink?.bodyLines ?? lines
        let link = extractedLink?.link
        let isStrongCTA = link.map { strongMessageCTARx.test($0.title) } ?? false

        // Optional numbered item header line (e.g. `#1920 · Dana Reyes · Acme Slack`).
        var refMeta: [MetaField] = []
        var headerFrom = ""
        var headerSourceHint = ""
        if bodyLines.count >= 2,
           let g = itemRefHeaderRx.groups(cleanHeaderCandidate(bodyLines[0])),
           let refNum = g[1], let person = g[2] {
            let trimmedPerson = person.trimmingCharacters(in: .whitespaces)
            let firstWord = trimmedPerson.split(separator: " ").first.map { $0.lowercased() } ?? ""
            if !trimmedPerson.isEmpty && !nonPersonLeadWords.contains(firstWord) {
                headerFrom = trimmedPerson
                refMeta.append(MetaField(label: "", value: "#\(refNum)"))
                headerSourceHint = (g[3] ?? "").trimmingCharacters(in: .whitespaces)
                bodyLines.removeFirst()
                while bodyLines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { bodyLines.removeFirst() }
            }
        }

        guard !bodyLines.isEmpty else { return nil }
        let split = splitNaturalNoteAndPreview(bodyLines)
        let rawNote = stripLeadingEmojiOnly(split.note)
        let rawPreview = split.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedText = [rawNote, rawPreview].filter { !$0.isEmpty }.joined(separator: "\n")
        guard !combinedText.isEmpty else { return nil }

        let plainForMatch = stripMarkdownInline([headerSourceHint, combinedText].filter { !$0.isEmpty }.joined(separator: "\n"))
        let hasAlertCue = naturalAlertCueRx.test(plainForMatch) || !rawPreview.isEmpty

        // [alerts] The bot talking about the user or its own work ("You asked about the outage…", "I opened a draft
        // PR") stays a bubble whatever link it ends with; only an alert icon says otherwise.
        if !hasAlertIcon {
            let lead = stripMarkdownInline(rawNote).split(whereSeparator: \.isWhitespace).first
                .map { $0.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .punctuationCharacters) } ?? ""
            if selfLeadWords.contains(lead) || selfWorkRx.test(plainForMatch) { return nil }
        }

        // Infer the external app/service from URL, header source hint, or body text. [alerts] Never from a link's
        // label alone: "[Open in Slack](https://example.net/x)" is not a Slack link.
        var app = ""
        if let url = link?.url, let svc = service(for: url) {
            app = svc.canonical
        }
        if app.isEmpty, !headerSourceHint.isEmpty {
            app = firstMentionedService(in: headerSourceHint)?.canonical ?? service(named: headerSourceHint)?.canonical ?? ""
        }
        if app.isEmpty {
            app = firstMentionedService(in: plainForMatch)?.canonical ?? ""
        }
        if app.isEmpty, let title = link?.title.lowercased() {
            if title.contains("email") || title.contains("mail") { app = "Email" }
            else if title.contains("meeting") || title.contains("call") { app = "Calendar" }
        }
        guard !app.isEmpty else { return nil }

        // Sender: header person first, else leading capitalized person name followed by an incoming-alert verb.
        var from = headerFrom
        if from.isEmpty, let g = naturalLeadPersonRx.groups(rawNote), let candidate = g[1] {
            let trimmedName = candidate.trimmingCharacters(in: .whitespaces)
            let firstWord = trimmedName.split(separator: " ").first.map { $0.lowercased().replacingOccurrences(of: "’", with: "'") } ?? ""
            if !trimmedName.isEmpty && !nonPersonLeadWords.contains(firstWord) {
                from = trimmedName
            }
        }

        // Strict qualification gate:
        // 1) With a trailing action link: require an alert icon, an unmistakable CTA label, or a third-party sender
        //    lead. [alerts] An alert word alone ("asked about", "needs to") is not enough.
        // 2) Without a link: require BOTH a leading alert icon AND an explicit incoming/event cue AND short alert length.
        if link != nil {
            guard hasAlertIcon || isStrongCTA || !from.isEmpty else { return nil }
        } else {
            guard hasAlertIcon && hasAlertCue && joined.count <= 850 else { return nil }
        }

        let def = service(named: app)
        app = def?.canonical ?? app
        var workspace = link.flatMap { slackWorkspace(from: $0.url) } ?? ""
        if workspace.isEmpty && !headerSourceHint.isEmpty {
            let trimmedHint = headerSourceHint.replacingOccurrences(of: app, with: "", options: .caseInsensitive)
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·•—–-()")))
            if !trimmedHint.isEmpty && trimmedHint.count <= 40 {
                workspace = trimmedHint
            }
        }

        // Place: DM / Thread / #channel / owner/repo#N. [alerts] Never a bare KEY-123: "GPT-4" is no channel.
        var place = ""
        if let link {
            let lLower = link.title.lowercased()
            if lLower.contains("dm") || lLower.contains("direct message") || link.url.path.contains("/archives/D") {
                place = "DM"
            } else if lLower.contains("thread") {
                place = "Thread"
            }
        }
        if place.isEmpty, let ch = channelTokenRx.groups(" " + plainForMatch)?[1] {
            let candidate = cleanPlace(ch)
            // Don't mistake a pure numeric item ref like `#1920` for a channel name.
            if !candidate.dropFirst().allSatisfy(\.isNumber) {
                place = candidate
            }
        }
        if place.isEmpty, let ref = repoRefRx.groups(" " + plainForMatch)?[1] {
            place = cleanPlace(ref)
        }

        // Badge & severity. [alerts] Incident and Urgent come only from an urgent icon, never from a word mid-sentence.
        var badge = ""
        let lowerPlain = plainForMatch.lowercased()
        if lowerPlain.contains("build failed") || lowerPlain.contains("ci failed") || lowerPlain.contains("checks failed") {
            badge = "CI Failed"
        } else if lowerPlain.contains("deploy failed") || lowerPlain.contains("deployment failed") {
            badge = "Deploy Failed"
        } else if lowerPlain.contains("dispute") || lowerPlain.contains("chargeback") {
            badge = "Dispute"
        } else if hasUrgentIcon && (lowerPlain.contains("incident") || lowerPlain.contains("outage") || lowerPlain.contains("is down")) {
            badge = "Incident"
        } else if hasUrgentIcon {
            badge = "Urgent"
        } else if lowerPlain.contains("requested your review") || lowerPlain.contains("review requested") {
            badge = "Review"
        } else if lowerPlain.contains("assigned to you") || lowerPlain.contains("assigned you") {
            badge = "Assigned"
        } else if lowerPlain.contains("starts in ") || lowerPlain.contains("starting in ") {
            badge = "Reminder"
        } else if place == "DM" {
            badge = "DM"
        } else if place == "Thread" {
            badge = "Thread"
        }

        let normalizedBadge = normalizeBadge(badge)
        let category = def?.category ?? .general

        // Route actual external message preview -> `body`, bot commentary -> `note`.
        // For automated system/event notifications (ops, calendar, commerce, calls) without a separate quote, the
        // sentence itself is the event preview; for human-message categories without a quote, keep it truthfully as `note`.
        let finalNote: String
        var finalBody: String
        if !rawPreview.isEmpty {
            finalNote = rawNote
            finalBody = rawPreview
        } else if category == .ops || category == .calendar || category == .commerce || category == .call {
            finalNote = ""
            finalBody = rawNote
        } else {
            finalNote = rawNote
            finalBody = ""
        }
        if app == "Slack" && !finalBody.isEmpty { finalBody = cleanSlackMrkdwn(finalBody) }

        let severity = inferSeverity(badge: normalizedBadge, category: category, title: "", body: [finalBody, finalNote].filter { !$0.isEmpty }.joined(separator: " "))
        let action = defaultAction(category: category, severity: severity, badge: normalizedBadge, def: def)

        let idSeed = finalBody.isEmpty ? finalNote : finalBody
        let alertId = id(app: app, from: from, place: place, body: idSeed)
        let resolvedLink = link.map { Link(title: linkTitle($0.title, app: app, url: $0.url), url: $0.url) }
        var alert = Alert(
            id: alertId,
            app: app,
            workspace: String(workspace.prefix(60)),
            from: String(from.prefix(100)),
            place: String(place.prefix(100)),
            when: "",
            badge: normalizedBadge,
            title: "",
            note: finalNote,
            body: finalBody,
            category: category,
            severity: severity,
            meta: refMeta,
            attachments: [],
            reactions: [],
            thread: [],
            link: resolvedLink,
            action: action
        )
        alert.replyTo = ReplyTo(app: app, to: alert.from, place: alert.place)

        let cleanBefore = isReadyBoilerplate(before) ? "" : before
        return ExtractedPlainText(before: cleanBefore, alert: alert, after: "")
    }

    private static func startsWithUrgentIcon(_ line: String) -> Bool {
        guard let first = line.trimmingCharacters(in: .whitespaces).first else { return false }
        return urgentLeadIcons.contains(first)
    }

    private static func startsWithAlertIcon(_ line: String) -> Bool {
        guard let first = line.trimmingCharacters(in: .whitespaces).first else { return false }
        return alertLeadIcons.contains(first)
    }

    private static func stripLeadingEmojiOnly(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = s.first, alertLeadIcons.contains(first) || first == " " || first == "\t" {
            s.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstMentionedService(in text: String) -> ServiceDef? {
        // Prefer explicit preposition phrases like "on Slack", "in Gmail", "via Discord". [alerts] Whole words, as
        // `serviceByWords`: "on TeamSnap" is not Teams.
        let words = wordTokens(text)
        let prepSkip: Set<String> = ["text", "mail", "front", "monday", "signal", "phone"]
        for prep in ["on", "in", "via", "from"] {
            for entry in aliasTokens {
                for alias in entry.aliases where alias.alias.count >= 4 && !prepSkip.contains(alias.alias) && !alias.words.isEmpty {
                    if containsRun(words, [prep] + alias.words) { return entry.def }
                }
            }
        }
        let skip: Set<String> = ["email", "messages", "calendar", "signal", "phone", "front", "monday", "spark"]
        for entry in aliasTokens {
            for alias in entry.aliases where alias.alias.count >= 5 && !skip.contains(alias.alias) && !alias.words.isEmpty {
                if containsRun(words, alias.words) { return entry.def }
            }
        }
        return nil
    }

    private static func extractTrailingActionLink(
        from lines: [String],
        allowBareServiceURL: Bool
    ) -> (bodyLines: [String], link: Link)? {
        guard let lastIdx = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        var lastTrimmed = lines[lastIdx].trimmingCharacters(in: .whitespaces)
        if lastTrimmed.hasSuffix(").") { lastTrimmed.removeLast() }

        // 1. Standalone markdown action link on the final line: `[Open DM](https://...)`
        let cleanLast = cleanHeaderCandidate(lastTrimmed)
        if let g = anyMarkdownLinkRx.groups(cleanLast), let whole = g[0], whole == cleanLast,
           let label = g[1], let rawURL = g[2], let url = https(rawURL) {
            let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
            let isCTA = actionCTALabelRx.test(trimmedLabel)
            let knownSvc = service(for: url) != nil
            if isCTA || (knownSvc && trimmedLabel.count <= 36) {
                var remaining = Array(lines[..<lastIdx])
                while remaining.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { remaining.removeLast() }
                if !remaining.isEmpty {
                    return (remaining, Link(title: trimmedLabel, url: url))
                }
            }
        }

        // 2. Standalone bare known-service URL on the final line (when led by an alert emoji).
        if allowBareServiceURL, let bare = standaloneServiceBareLink(lastTrimmed, fallbackApp: "") {
            var remaining = Array(lines[..<lastIdx])
            while remaining.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { remaining.removeLast() }
            if !remaining.isEmpty {
                return (remaining, bare)
            }
        }

        // 3. Inline trailing markdown action link at the very end of the final line: `... [Open DM](https://...)`
        if let lastMatch = anyMarkdownLinkRx.re.matches(in: lastTrimmed, range: NSRange(lastTrimmed.startIndex..., in: lastTrimmed)).last,
           let range = Range(lastMatch.range, in: lastTrimmed), range.upperBound == lastTrimmed.endIndex,
           let labelR = Range(lastMatch.range(at: 1), in: lastTrimmed),
           let urlR = Range(lastMatch.range(at: 2), in: lastTrimmed),
           let url = https(String(lastTrimmed[urlR])) {
            let trimmedLabel = String(lastTrimmed[labelR]).trimmingCharacters(in: .whitespaces)
            let isCTA = actionCTALabelRx.test(trimmedLabel)
            let knownSvc = service(for: url) != nil
            if isCTA || (knownSvc && trimmedLabel.count <= 36) {
                let prefix = String(lastTrimmed[..<range.lowerBound])
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·—–-")))
                var remaining = Array(lines[..<lastIdx])
                if !prefix.isEmpty { remaining.append(prefix) }
                if !remaining.isEmpty {
                    return (remaining, Link(title: trimmedLabel, url: url))
                }
            }
        }

        // 4. Action link at the end of an earlier paragraph followed by 1–2 short linkless bot-commentary paragraphs
        //    (e.g. alert summary ending in `[Open DM](https://acme.slack.com/...)` followed by a suggested-reply paragraph).
        var paraRanges: [Range<Int>] = []
        var pStart: Int?
        for i in lines.indices {
            if lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                if let s = pStart {
                    paraRanges.append(s..<i)
                    pStart = nil
                }
            } else if pStart == nil {
                pStart = i
            }
        }
        if let s = pStart { paraRanges.append(s..<lines.count) }
        if paraRanges.count >= 2 && paraRanges.count <= 3 {
            for pIdx in stride(from: paraRanges.count - 2, through: 0, by: -1) {
                let tailSlice = lines[paraRanges[pIdx + 1].lowerBound...]
                let tailJoined = tailSlice.joined(separator: "\n")
                guard !anyHTTPSURLRx.test(tailJoined) && !anyMarkdownLinkRx.test(tailJoined) else { break }

                let endLineIdx = paraRanges[pIdx].upperBound - 1
                var candidate = lines[endLineIdx].trimmingCharacters(in: .whitespaces)
                if candidate.hasSuffix(").") { candidate.removeLast() }

                var matched: (replacementLine: String?, link: Link)?
                let cleanCand = cleanHeaderCandidate(candidate)
                if let g = anyMarkdownLinkRx.groups(cleanCand), let whole = g[0], whole == cleanCand,
                   let label = g[1], let rawURL = g[2], let url = https(rawURL),
                   service(for: url) != nil {
                    let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
                    if actionCTALabelRx.test(trimmedLabel) {
                        matched = (nil, Link(title: trimmedLabel, url: url))
                    }
                } else if let lastMatch = anyMarkdownLinkRx.re.matches(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)).last,
                          let range = Range(lastMatch.range, in: candidate), range.upperBound == candidate.endIndex,
                          let labelR = Range(lastMatch.range(at: 1), in: candidate),
                          let urlR = Range(lastMatch.range(at: 2), in: candidate),
                          let url = https(String(candidate[urlR])),
                          service(for: url) != nil {
                    let trimmedLabel = String(candidate[labelR]).trimmingCharacters(in: .whitespaces)
                    if actionCTALabelRx.test(trimmedLabel) {
                        let prefix = String(candidate[..<range.lowerBound])
                            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·—–-")))
                        matched = (prefix.isEmpty ? nil : prefix, Link(title: trimmedLabel, url: url))
                    }
                }

                if let matched {
                    var remaining = lines
                    if let replacement = matched.replacementLine {
                        remaining[endLineIdx] = replacement
                    } else {
                        remaining.remove(at: endLineIdx)
                        if endLineIdx > 0 && endLineIdx < remaining.count,
                           remaining[endLineIdx - 1].trimmingCharacters(in: .whitespaces).isEmpty,
                           remaining[endLineIdx].trimmingCharacters(in: .whitespaces).isEmpty {
                            remaining.remove(at: endLineIdx)
                        }
                    }
                    while remaining.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { remaining.removeFirst() }
                    while remaining.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { remaining.removeLast() }
                    if !remaining.isEmpty {
                        return (remaining, matched.link)
                    }
                }
            }
        }

        return nil
    }

    private static func extractSinglePlainText(_ rawLines: [String]) -> ExtractedPlainText? {
        let joined = rawLines.joined(separator: "\n")
        guard !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        if let firstNonEmpty = rawLines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let cleanFirst = cleanHeaderCandidate(firstNonEmpty)
            if nonAlertLeadRx.test(cleanFirst) { return nil }
        }

        // Find where the notification block begins (line 0, or after 1–2 short intro lines).
        var headerIndex: Int?
        for idx in 0..<min(rawLines.count, 4) {
            let line = rawLines[idx].trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let clean = cleanHeaderCandidate(line)
            if isExplicitStructuredHeader(clean) {
                headerIndex = idx
                break
            }
            if idx == 0, !introLeadRx.test(clean), line.count > 120 { break }
        }

        let serviceLink = firstServiceLink(in: joined)
        let hasKVBlock = countKVLines(rawLines) >= 2
        let hasQuote = rawLines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
            || hasWrappedQuote(joined)

        if headerIndex == nil {
            let topMentionsService = rawLines.prefix(6).contains { serviceByWords(in: $0, minAliasLength: 4) != nil }
            if hasKVBlock && (serviceLink != nil || topMentionsService) {
                headerIndex = rawLines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            } else if serviceLink != nil && hasQuote {
                if let idx = rawLines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
                   looksLikeSenderOrChannelLine(cleanHeaderCandidate(rawLines[idx])) {
                    headerIndex = idx
                }
            }
        }

        guard let startIdx = headerIndex else { return nil }

        let beforeLines = rawLines[..<startIdx]
        let before = beforeLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !before.isEmpty && nonAlertLeadRx.test(cleanHeaderCandidate(before)) { return nil }

        let blockLines = Array(rawLines[startIdx...])
        return parseNotificationBlock(blockLines, before: before, fallbackLink: serviceLink)
    }

    private static func parseNotificationBlock(
        _ lines: [String],
        before: String,
        fallbackLink: Link?
    ) -> ExtractedPlainText? {
        var app = ""
        var workspace = ""
        var from = ""
        var place = ""
        var when = ""
        var badge = ""
        var title = ""
        var note = ""
        var meta: [MetaField] = []
        var attachments: [Attachment] = []
        var link = fallbackLink
        var bodyLines: [String] = []
        var inlineBody = ""
        var matchedDashOnly = false
        var hadKV = false
        var hadQuote = false

        var idx = 0
        if let first = lines.first {
            let parsedHeader = parseHeaderLine(first)
            if !parsedHeader.app.isEmpty { app = parsedHeader.app }
            if !parsedHeader.from.isEmpty { from = parsedHeader.from }
            if !parsedHeader.place.isEmpty { place = parsedHeader.place }
            if !parsedHeader.when.isEmpty { when = parsedHeader.when }
            if !parsedHeader.badge.isEmpty { badge = parsedHeader.badge }
            if !parsedHeader.workspace.isEmpty { workspace = parsedHeader.workspace }
            if !parsedHeader.title.isEmpty { title = parsedHeader.title }
            if !parsedHeader.inlineBody.isEmpty { inlineBody = parsedHeader.inlineBody }
            matchedDashOnly = parsedHeader.matchedDashOnly
            if parsedHeader.consumedHeader { idx = 1 }
        }

        var inBody = false
        // [alerts] A body that began inline ("[Slack] Dana: Are we shipping?") or as a Message:/Body: value ends at the
        // first blank line; what follows is the bot's own commentary, drawn as its bubble below the card.
        var bodyFromKV = false
        var blankAfterBody = false
        var inAfter = false
        var afterLines: [String] = []
        // [alerts] Facts the card has no room for (a second title, KV lines past the meta cap) join the body.
        var overflow: [String] = []
        var whenKey = when.isEmpty ? "" : "header"
        while idx < lines.count {
            let raw = lines[idx]
            let trimmedLine = raw.trimmingCharacters(in: .whitespaces)
            if trimmedLine.isEmpty {
                if inAfter {
                    afterLines.append("")
                } else {
                    if (!inlineBody.isEmpty && (inBody || bodyLines.isEmpty)) || (inBody && bodyFromKV) { blankAfterBody = true }
                    if inBody { bodyLines.append("") }
                }
                idx += 1
                continue
            }

            if let ml = standaloneServiceMarkdownLink(trimmedLine) {
                if link == nil || !ml.title.isEmpty { link = ml }
                idx += 1
                continue
            }
            if let bl = standaloneServiceBareLink(trimmedLine, fallbackApp: app) {
                if link == nil { link = bl }
                idx += 1
                continue
            }

            // [alerts] A later line that is itself a header means a digest this card would swallow: stay a bubble.
            if idx > 0, !trimmedLine.hasPrefix(">"), isExplicitStructuredHeader(cleanHeaderCandidate(trimmedLine)) { return nil }

            if inAfter {
                afterLines.append(raw)
                idx += 1
                continue
            }

            if !inBody, let g = kvFieldRx.groups(trimmedLine), let key = g[1]?.lowercased(), let val = g[2] {
                let value = stripMarkdownInline(val).trimmingCharacters(in: .whitespacesAndNewlines)
                hadKV = true
                switch key {
                case "app", "platform", "source", "service":
                    if key == "service", !app.isEmpty, service(named: app)?.category == .ops {
                        if place.isEmpty { place = cleanPlace(value) }
                        else if meta.count < maxMeta && !value.isEmpty {
                            meta.append(MetaField(label: "Service", value: String(value.prefix(48))))
                        } else if !value.isEmpty && value.lowercased() != place.lowercased() {
                            overflow.append("Service: \(value)")
                        }
                    } else {
                        let parts = DraftCards.split(app: value)
                        let name = parts.name.isEmpty ? value : parts.name
                        if app.isEmpty || app == "Email" || app == "Calendar" { app = service(named: name)?.canonical ?? name }
                        if workspace.isEmpty && !parts.via.isEmpty { workspace = parts.via }
                    }
                case "workspace", "team", "server", "org", "account":
                    if workspace.isEmpty { workspace = value }
                case "from", "sender", "author", "organizer", "caller", "customer":
                    if from.isEmpty { from = cleanPerson(value) }
                case "channel", "in", "where", "room", "repo", "repository", "project", "location":
                    if place.isEmpty { place = cleanPlace(value) }
                    else if meta.count < maxMeta { meta.append(MetaField(label: key.capitalized, value: String(value.prefix(48)))) }
                    else if !value.isEmpty && value.lowercased() != place.lowercased() { overflow.append("\(key.capitalized): \(value)") }
                case "time", "when", "timestamp", "at", "date":
                    if when.isEmpty {
                        when = value
                        whenKey = key
                    } else if !value.isEmpty, !when.lowercased().contains(value.lowercased()) {
                        // [alerts] Date and Time lines both count: "Tue, Dec 9 · 2:00 PM – 2:30 PM".
                        if key != whenKey {
                            when = when + " · " + value
                            whenKey = key
                        } else {
                            overflow.append("\(key.capitalized): \(value)")
                        }
                    }
                case "subject", "title", "event", "meeting":
                    if title.isEmpty { title = value }
                    else if !value.isEmpty && value.lowercased() != title.lowercased() { overflow.append("\(key.capitalized): \(value)") }
                case "issue", "pr", "ticket":
                    if place.isEmpty && value.count <= 40 { place = value }
                    else if title.isEmpty { title = value }
                    else if meta.count < maxMeta { meta.append(MetaField(label: key.uppercased(), value: String(value.prefix(48)))) }
                    else if !value.isEmpty { overflow.append("\(key.uppercased()): \(value)") }
                case "badge", "kind", "type":
                    if badge.isEmpty { badge = normalizeBadge(value) }
                case "status", "priority", "severity", "branch", "environment", "env", "amount", "due", "duration", "attendees", "events", "assignee", "order", "invoice", "reason":
                    let label = key == "env" ? "Env" : key.prefix(1).uppercased() + key.dropFirst()
                    if !value.isEmpty {
                        let lowerVal = value.lowercased()
                        let isDup = lowerVal == badge.lowercased() || lowerVal == place.lowercased() || lowerVal == when.lowercased()
                            || meta.contains { $0.label.lowercased() == label.lowercased() && $0.value.lowercased() == lowerVal }
                        if !isDup {
                            if meta.count < maxMeta {
                                meta.append(MetaField(label: label, value: String(value.prefix(48))))
                            } else {
                                overflow.append("\(label): \(value)")
                            }
                        }
                    }
                    if key == "severity" || key == "status", badge.isEmpty, value.count <= 20 {
                        let norm = normalizeBadge(value)
                        if severityFromBadge(norm) != .normal { badge = norm }
                    }
                case "attachment", "file":
                    if !value.isEmpty { attachments.append(Attachment(name: String(value.prefix(80)), note: "")) }
                case "link", "url", "permalink", "join":
                    if let extracted = firstServiceLink(in: val) ?? firstHTTPSLink(in: val, app: app) { link = extracted }
                case "note", "bot note", "context", "commentary":
                    let rawNote = val.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rawNote.isEmpty {
                        note = note.isEmpty ? rawNote : (note + "\n" + rawNote)
                    }
                case "message", "text", "body", "preview", "actual message", "original message", "quote", "excerpt", "notes", "summary", "transcript", "error":
                    if !val.trimmingCharacters(in: .whitespaces).isEmpty {
                        bodyLines.append(val.trimmingCharacters(in: .whitespaces))
                        inBody = true
                        bodyFromKV = true
                    }
                default:
                    break
                }
                idx += 1
                continue
            }

            if blankAfterBody {
                inAfter = true
                afterLines.append(raw)
                idx += 1
                continue
            }

            if trimmedLine.hasPrefix(">") { hadQuote = true }
            inBody = true
            bodyLines.append(raw)
            idx += 1
        }

        while bodyLines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { bodyLines.removeFirst() }
        while bodyLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { bodyLines.removeLast() }

        var after = afterLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if after.isEmpty, let split = splitQuoteAndTrailingNote(bodyLines) {
            bodyLines = split.quoteLines
            after = split.after
        }

        let strippedBodyLines = bodyLines.map { line -> String in
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("> ") { return String(t.dropFirst(2)) }
            if t == ">" { return "" }
            if t.hasPrefix(">") { return String(t.dropFirst()) }
            return line
        }

        var body = strippedBodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty { body = inlineBody }
        else if !inlineBody.isEmpty { body = inlineBody + "\n" + body }

        if let stripped = stripTrailingServiceLink(from: body, app: app) {
            if link == nil { link = stripped.link }
            body = stripped.body
        }

        body = unwrapOuterQuotes(body)
        if app.isEmpty || app == "Email" || app == "Calendar" {
            if let url = link?.url, let inferred = service(for: url) {
                if app.isEmpty || (app == "Email" && inferred.category == .email)
                    || (app == "Calendar" && inferred.category == .calendar) {
                    app = inferred.canonical
                }
            } else if (app.isEmpty || app == "Email"), let inferred = service(fromEmail: from) {
                app = inferred.canonical
            }
        }
        if app.isEmpty { return nil }

        let def = service(named: app)
        app = def?.canonical ?? app
        if app == "Slack" { body = cleanSlackMrkdwn(body) }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !overflow.isEmpty {
            let extra = overflow.joined(separator: "\n")
            body = body.isEmpty ? extra : body + "\n" + extra
        }

        // Guard against prose definitions matching `<Service> — <explanation>` (e.g. "Notion — a workspace tool").
        if matchedDashOnly && !hadKV && !hadQuote && link == nil && from.isEmpty && place.isEmpty && when.isEmpty && badge.isEmpty && meta.isEmpty {
            return nil
        }

        if body.isEmpty && title.isEmpty {
            if !meta.isEmpty {
                if let reasonIdx = meta.firstIndex(where: { $0.label.lowercased() == "reason" }) {
                    body = meta.remove(at: reasonIdx).value
                } else if meta.count >= 2 {
                    body = meta.map(\.displayText).joined(separator: " · ")
                    meta = []
                }
            } else if app == "Missed Call" && !from.isEmpty {
                body = "Missed call"
            }
        }

        let effectiveBody = (body.isEmpty && note.isEmpty) ? title : body
        let effectiveTitle = (body.isEmpty && note.isEmpty) ? "" : title
        guard (!effectiveBody.isEmpty || !note.isEmpty),
              (!from.isEmpty || !place.isEmpty || !badge.isEmpty || !when.isEmpty || !meta.isEmpty || !effectiveTitle.isEmpty || link != nil) else {
            return nil
        }

        if workspace.isEmpty, let url = link?.url { workspace = slackWorkspace(from: url) ?? "" }
        if badge.isEmpty {
            let pLower = place.lowercased()
            if pLower == "dm" || pLower == "direct message" { badge = "DM" }
            else if pLower.contains("thread") { badge = "Thread" }
            else if def?.category == .calendar && !when.isEmpty { badge = "Meeting" }
            else if app == "Missed Call" { badge = "Missed Call" }
            else if app == "Voicemail" { badge = "Voicemail" }
        }

        let normalizedBadge = normalizeBadge(badge)
        let category = def?.category ?? .general
        let severity = inferSeverity(badge: normalizedBadge, category: category, title: effectiveTitle,
                                     body: [effectiveBody, note].filter { !$0.isEmpty }.joined(separator: " "))
        let action = defaultAction(category: category, severity: severity, badge: normalizedBadge, def: def)

        let idSeed = effectiveBody.isEmpty ? note : effectiveBody
        let alertId = id(app: app, from: from, place: place, body: idSeed)
        let resolvedLink = link.map { Link(title: linkTitle($0.title, app: app, url: $0.url), url: $0.url) }
        var alert = Alert(
            id: alertId,
            app: app,
            workspace: String(workspace.prefix(60)),
            from: String(from.prefix(100)),
            place: String(place.prefix(100)),
            when: String(when.prefix(60)),
            badge: normalizedBadge,
            title: String(effectiveTitle.prefix(140)),
            note: note,
            body: effectiveBody,
            category: category,
            severity: severity,
            meta: Array(meta.prefix(maxMeta)),
            attachments: Array(attachments.prefix(maxAttachments)),
            reactions: [],
            thread: [],
            link: resolvedLink,
            action: action
        )
        alert.replyTo = ReplyTo(app: app, to: alert.from, place: alert.place)

        let cleanBefore = isReadyBoilerplate(before) ? "" : before
        let cleanAfter = isReadyBoilerplate(after) ? "" : after
        return ExtractedPlainText(before: cleanBefore, alert: alert, after: cleanAfter)
    }

    private struct ParsedHeader {
        var app = ""
        var from = ""
        var place = ""
        var when = ""
        var badge = ""
        var workspace = ""
        var title = ""
        var inlineBody = ""
        var consumedHeader = false
        var matchedDashOnly = false
    }

    private static let bracketHeaderRx = TRx(
        #"^\[(\#(bracketServiceAlternation))(?:\s+(dm|direct\s+message|mention|notification|alert|message|thread|reply|pr|pull\s+request|issue|review|error|incident|deploy|build|ci|payment|dispute|order|lead|invite|reminder|meeting|event|comment|ticket|update))?\]\s*(.*)$"#,
        [.caseInsensitive]
    )
    private static let dotHeaderRx = TRx(#"^(\#(plainServiceAlternation))\s*[·|•]\s*(.+)$"#, [.caseInsensitive])
    private static let dashHeaderRx = TRx(#"^(\#(plainServiceAlternation))\s*[—–-]\s*(.+)$"#, [.caseInsensitive])
    private static let namedHeaderRx = TRx(
        #"^(?:(new|urgent|upcoming|critical)\s+)?(\#(bracketServiceAlternation))\s+((?:pr|pull\s+request)\s+(?:review(?:\s+request(?:ed)?)?|merged|approved|comment|closed|opened)|(?:issue|ticket)\s+(?:assigned|comment|closed|opened|mention|updated)|dm|direct\s+message|mention|thread\s+reply|reply|notification|alert|message|ping|ticket|email|mail|invite|invitation|reminder|meeting|event|comment|review(?:\s+request(?:ed)?)?|pr|pull\s+request|issue|assigned|merged|approved|release|shared|incident|error|warning|outage|monitor\s+down|resolved|triggered|deploy(?:ment)?\s+(?:failed|ready|succeeded)|deployed|build\s+(?:failed|passed)|ci\s+(?:failed|passed)|workflow\s+failed|payment(?:\s+failed)?|failed\s+payment|dispute|chargeback|refund|order|invoice|lead|deal)\b(.*)$"#,
        [.caseInsensitive]
    )
    private static let simpleNewServiceRx = TRx(
        #"^(new|urgent)\s+(text\s+message|email|mail|gmail|outlook|text|sms|imessage|dm|direct\s+message|voicemail|missed\s+call)(?:\s+(?:message|alert|notification))?\b(.*)$"#,
        [.caseInsensitive]
    )
    private static let callOrMeetingHeaderRx = TRx(
        #"^(?:(?:new\s+)?(missed\s+call|voicemail)\b(.*)|(?:upcoming\s+)?(meeting|event|call)\s+(?:starting\s+|starts\s+)?(in\s+\d+\s*(?:m|min|mins|minute|minutes|h|hr|hour|hours))\b(.*)|upcoming\s+(meeting|event)\s*(?:[:—–-]\s*(.*))?)$"#,
        [.caseInsensitive]
    )
    private static let personActionHeaderRx = TRx(
        #"^([A-Za-z0-9][^\n:]{0,50}?)\s+(sent(?:\s+you)?\s+a\s+(\#(bracketServiceAlternation))\s+(?:message|dm|direct\s+message|email|text)|(?:dm['’]?d|messaged|pinged|mentioned)\s+you\s+(?:in\s+(#[^\s,;:]+)\s+)?on\s+(\#(bracketServiceAlternation))|emailed\s+you(?:\s+(?:on|via)\s+(gmail|outlook|apple\s+mail))?|texted\s+you(?:\s+(?:on|via)\s+(imessage|messages|whatsapp|signal|sms))?|requested\s+your\s+review\s+(?:on|in)\s+(github|gitlab)|assigned\s+(?:you\s+)?([^\s]+)(?:\s+to\s+you)?\s+(?:on|in)\s+(linear|jira|github|gitlab|asana)|commented\s+on\s+([^\n:]{1,40}?)\s+(?:on|in)\s+(github|gitlab|linear|jira|notion|figma|google\s+docs)|left\s+(?:you\s+)?a\s+voicemail|invited\s+you\s+to\b)\b(.*)$"#,
        [.caseInsensitive]
    )

    private static func parseHeaderLine(_ raw: String) -> ParsedHeader {
        var out = ParsedHeader()
        let cleaned = cleanHeaderCandidate(raw)
        guard !cleaned.isEmpty else { return out }

        // 1. "[Slack DM] Dana Reyes: message" / "[Gmail] Alex Rivera: ..." / "[Linear] ENG-204 ..."
        if let g = bracketHeaderRx.groups(cleaned), let svc = g[1] {
            out.consumedHeader = true
            out.app = service(named: svc)?.canonical ?? svc
            if let kind = g[2] { out.badge = badgeFromKind(kind) }
            let rest = (g[3] ?? "").trimmingCharacters(in: .whitespaces)
            // [alerts] A tail the header can't place ("[Sentry] the build broke again") is never dropped or copied
            // into place: the reply stays a bubble.
            guard parseHeaderTail(rest, into: &out, allowColonBody: true) else { return ParsedHeader() }
            if out.badge == "DM" && out.place.isEmpty { out.place = "DM" }
            return out
        }

        // 2. "Slack · Dana Reyes · #launch · 11:03 AM" / "GitHub · acme/ios#412 · Review" / "Google Calendar · Design Review · 2:00 PM"
        if let g = dotHeaderRx.groups(cleaned), let svc = g[1], let rest = g[2] {
            out.consumedHeader = true
            let def = service(named: svc)
            out.app = def?.canonical ?? svc
            let colonSplit = splitMetadataColon(rest)
            let metaPart = colonSplit?.meta ?? rest
            if let body = colonSplit?.body { out.inlineBody = body }
            let segments = metaPart.components(separatedBy: CharacterSet(charactersIn: "·|•"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for seg in segments {
                let cleanSeg = seg.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
                let lower = cleanSeg.lowercased()
                if timeValueRx.test(cleanSeg) {
                    if out.when.isEmpty { out.when = cleanSeg }
                } else if cleanSeg.hasPrefix("#") || lower == "dm" || lower == "direct message" || lower.contains("thread")
                            || issueKeyRx.test(" " + cleanSeg) {
                    if out.place.isEmpty { out.place = cleanPlace(cleanSeg) }
                    if lower == "dm" || lower == "direct message" { out.badge = "DM" }
                } else if isRecognizedBadgeWord(lower) {
                    if out.badge.isEmpty { out.badge = normalizeBadge(cleanSeg) }
                } else if def?.category == .calendar {
                    if out.title.isEmpty { out.title = cleanSeg }
                    else if out.place.isEmpty { out.place = cleanPlace(cleanSeg) }
                } else if def?.category == .ops {
                    if out.workspace.isEmpty { out.workspace = cleanSeg }
                    else if out.place.isEmpty { out.place = cleanPlace(cleanSeg) }
                } else if out.from.isEmpty {
                    out.from = cleanPerson(cleanSeg)
                } else if out.place.isEmpty {
                    out.place = cleanPlace(cleanSeg)
                } else if out.workspace.isEmpty {
                    out.workspace = cleanSeg
                }
            }
            if def?.category == .ops && out.place.isEmpty && !out.workspace.isEmpty {
                out.place = out.workspace
                out.workspace = ""
            }
            return out
        }

        // 3. "New Slack DM from Dana Reyes..." / "GitHub Review Requested — acme/app#412" / "Sentry Alert — Production"
        if let g = namedHeaderRx.groups(cleaned), let svc = g[2], let kind = g[3] {
            out.consumedHeader = true
            out.app = service(named: svc)?.canonical ?? svc
            let prefix = (g[1] ?? "").lowercased()
            let mapped = badgeFromKind(kind)
            out.badge = !mapped.isEmpty ? mapped : (prefix == "urgent" || prefix == "critical" ? normalizeBadge(prefix) : "")
            var rest = (g[4] ?? "").trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("—") || rest.hasPrefix("–") || rest.hasPrefix("-") {
                rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            // [alerts] "<Service> <kind>" is a header only when it reads as a headline ("Slack DM from Dana",
            // "Sentry Alert — Production"), never a sentence ("Monday meeting moved to 3 PM…", "Slack message sent
            // to Dana: …"). An everyday word (Monday, Calendar, Teams…) heads one only with nothing after it.
            let bareWord = prefix.isEmpty && bracketOnlyAliases.contains(svc.lowercased())
                && !rest.trimmingCharacters(in: CharacterSet(charactersIn: ": ")).isEmpty
            guard !bareWord, readsAsHeadline(rest), parseHeaderTail(rest, into: &out, allowColonBody: true) else {
                return ParsedHeader()
            }
            if out.badge == "DM" && out.place.isEmpty { out.place = "DM" }
            return out
        }

        // 4. "New Gmail from Alex Rivera" / "Urgent Email from CFO" / "New iMessage from Jordan"
        if let g = simpleNewServiceRx.groups(cleaned), let lead = g[1], let svc = g[2] {
            out.consumedHeader = true
            let sLower = svc.lowercased()
            if sLower == "dm" || sLower == "direct message" {
                out.app = "Messages"
                out.badge = "DM"
                out.place = "DM"
            } else {
                out.app = service(named: svc)?.canonical ?? svc
                if lead.lowercased() == "urgent" { out.badge = "Urgent" }
                if sLower == "missed call" { out.badge = "Missed Call" }
                if sLower == "voicemail" { out.badge = "Voicemail" }
            }
            var rest = (g[3] ?? "").trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("—") || rest.hasPrefix("–") || rest.hasPrefix("-") {
                rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            parseHeaderTail(rest, into: &out, allowColonBody: true)
            return out
        }

        // 5. "Meeting in 10 min — Design Review (2:00 PM)" / "Missed call from Dana" / "Voicemail from Alex"
        if let g = callOrMeetingHeaderRx.groups(cleaned) {
            out.consumedHeader = true
            if let callKind = g[1] {
                let isVM = callKind.lowercased().contains("voicemail")
                out.app = isVM ? "Voicemail" : "Missed Call"
                out.badge = isVM ? "Voicemail" : "Missed Call"
                let rest = (g[2] ?? "").trimmingCharacters(in: .whitespaces)
                parseHeaderTail(rest, into: &out, allowColonBody: true)
                return out
            }
            out.app = "Calendar"
            out.badge = "Meeting"
            if let relTime = g[4], !relTime.isEmpty { out.when = relTime }
            var rest = (g[5] ?? g[7] ?? "").trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("—") || rest.hasPrefix("–") || rest.hasPrefix("-") || rest.hasPrefix(":") {
                rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            // Extract trailing time range "(2:00 PM – 2:30 PM)"
            if let pt = parenMetaRx.groups(rest), let whole = pt[0], let inside = pt[1], timeValueRx.test(inside.trimmingCharacters(in: .whitespaces)) {
                out.when = inside.trimmingCharacters(in: .whitespaces)
                rest = String(rest.dropLast(whole.count)).trimmingCharacters(in: .whitespaces)
            }
            if let colonSplit = splitMetadataColon(rest) {
                if !colonSplit.meta.isEmpty { out.title = colonSplit.meta }
                out.inlineBody = colonSplit.body
            } else if !rest.isEmpty {
                // Check if leading service name sits in rest (e.g., "Google Calendar (2:00 PM)")
                if let svc = service(named: rest) {
                    out.app = svc.canonical
                } else {
                    out.title = rest.trimmingCharacters(in: CharacterSet(charactersIn: ":—–- "))
                }
            }
            return out
        }

        // 6. "Slack — Dana Reyes in #launch" / "Discord — #design"
        if let g = dashHeaderRx.groups(cleaned), let svc = g[1], let rest = g[2] {
            out.consumedHeader = true
            out.matchedDashOnly = true
            out.app = service(named: svc)?.canonical ?? svc
            parseHeaderTail(rest, into: &out, allowColonBody: true)
            return out
        }

        // 7. Natural person-action sentence: "Dana Reyes mentioned you in #launch on Slack:", "Alex Rivera emailed you:"
        if let g = personActionHeaderRx.groups(cleaned), let person = g[1], let verb = g[2] {
            out.consumedHeader = true
            out.from = cleanPerson(person)
            let vLower = verb.lowercased()
            if let svcName = g[3] ?? g[5] ?? g[6] ?? g[7] ?? g[8] ?? g[10] ?? g[12], !svcName.isEmpty {
                out.app = service(named: svcName)?.canonical ?? svcName
            } else if vLower.contains("emailed") {
                out.app = "Email"
            } else if vLower.contains("texted") {
                out.app = "Messages"
            } else if vLower.contains("voicemail") {
                out.app = "Voicemail"
                out.badge = "Voicemail"
            } else if vLower.contains("invited you") {
                out.app = "Calendar"
                out.badge = "Invite"
            }
            if vLower.contains("dm") || vLower.contains("direct message") {
                out.badge = "DM"
                out.place = "DM"
            } else if vLower.contains("mentioned") || vLower.contains("pinged") {
                out.badge = "Mention"
            } else if vLower.contains("requested your review") {
                out.badge = "Review"
            } else if vLower.contains("assigned") {
                out.badge = "Assigned"
                if let issue = g[9], !issue.isEmpty { out.place = cleanPlace(issue) }
            } else if vLower.contains("commented") {
                out.badge = "Comment"
                if let target = g[11], !target.isEmpty { out.place = cleanPlace(target) }
            }
            if let ch = g[4], !ch.isEmpty { out.place = cleanPlace(ch) }
            let rest = (g[13] ?? "").trimmingCharacters(in: .whitespaces)
            parseHeaderTail(rest, into: &out, allowColonBody: true)
            return out
        }

        // 8. Plain sender/channel/issue header before a service permalink + quote
        if looksLikeSenderOrChannelLine(cleaned) {
            out.consumedHeader = true
            guard parseHeaderTail(cleaned, into: &out, allowColonBody: true) else { return ParsedHeader() }
        }
        return out
    }

    private static let tailActionRx = TRx(#"^(.+?)\s+(mentioned\s+you|replied\s+to\s+you|messaged\s+you|dm['’]?d\s+you)$"#, [.caseInsensitive])
    private static let fromInRx = TRx(#"^(?:from|by)\s+(.+?)\s+(?:in|on)\s+(#[^\s,;()]+|DM|direct\s+message|[a-z0-9_.-]+/[a-z0-9_.-]+(?:#\d+)?|[A-Z]{2,10}-\d+)(?:\s+(.+))?$"#, [.caseInsensitive])
    private static let bareFromInRx = TRx(#"^(.+?)\s+in\s+(#[^\s,;()]+|DM|direct\s+message)(?:\s+(.+))?$"#, [.caseInsensitive])
    private static let placeByRx = TRx(#"^((?:[$€£¥][\d,]+(?:\.\d+)?)|[^\s,;()]+(?:\s+[^\s,;()]+)?)\s+(?:by|from)\s+(.+)$"#, [.caseInsensitive])
    private static let inFromRx = TRx(#"^(?:in|on)\s+(.+?)\s+(?:from|by)\s+(.+)$"#, [.caseInsensitive])
    private static let fromOnlyRx = TRx(#"^(?:from|by)\s+(.+)$"#, [.caseInsensitive])
    private static let inOnlyRx = TRx(#"^(?:in|on)\s+(#[^\s,;()]+|DM|direct\s+message|[a-z0-9_.-]+/[a-z0-9_.-]+(?:#\d+)?)$"#, [.caseInsensitive])
    private static let assignedByRx = TRx(#"^([A-Z]{2,10}-\d+|[a-z0-9_.-]+/[a-z0-9_.-]+#\d+)\s+(?:assigned\s+to\s+you\s+)?by\s+(.+)$"#, [.caseInsensitive])
    /// "[Sentry] Alert in ios-gateway": a short headline, then the place after "in".
    private static let wordInPlaceRx = TRx(#"^(?:(.{1,40}?)\s+)?in\s+([^\s,;()]+(?:\s+[^\s,;()]+)?)$"#, [.caseInsensitive])

    /// Places a header's tail into from / place / when / title. [alerts] Returns false when some of it fits nowhere,
    /// so the caller keeps the reply a bubble instead of dropping the words or filing a sentence as a name.
    @discardableResult
    private static func parseHeaderTail(_ raw: String, into out: inout ParsedHeader, allowColonBody: Bool) -> Bool {
        var meta = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !meta.isEmpty else { return true }

        // Normalize inline KV prefix like "From: Alex Rivera" so it isn't split into `inlineBody`.
        if let kvPrefix = meta.range(of: #"^(?:from|sender|author|by)\s*:\s+"#, options: [.regularExpression, .caseInsensitive]) {
            meta = "from " + String(meta[kvPrefix.upperBound...])
        }

        if allowColonBody, let colonSplit = splitMetadataColon(meta) {
            meta = colonSplit.meta
            out.inlineBody = colonSplit.body
        }
        if meta.hasSuffix(":") { meta = String(meta.dropLast()).trimmingCharacters(in: .whitespaces) }

        // Handle trailing social/message verb phrase inside header tail ("@danareyes mentioned you" / "Dana replied to you").
        if let g = tailActionRx.groups(meta), let who = g[1], let act = g[2] {
            meta = who.trimmingCharacters(in: .whitespaces)
            let actLower = act.lowercased()
            if out.badge.isEmpty {
                if actLower.contains("mentioned") { out.badge = "Mention" }
                else if actLower.contains("replied") { out.badge = "Reply" }
                else if actLower.contains("dm") { out.badge = "DM" }
            }
        }

        // Strip trailing "(11:03 AM)" / "(#launch)" / "(Acme workspace)" / "(main)"
        if let g = parenMetaRx.groups(meta), let whole = g[0], let inside = g[1] {
            let trimmedInside = inside.trimmingCharacters(in: .whitespaces)
            let lower = trimmedInside.lowercased()
            if timeValueRx.test(trimmedInside) {
                out.when = trimmedInside
                meta = String(meta.dropLast(whole.count)).trimmingCharacters(in: .whitespaces)
            } else if trimmedInside.hasPrefix("#") || lower == "dm" || lower == "direct message" {
                if out.place.isEmpty { out.place = cleanPlace(trimmedInside) }
                meta = String(meta.dropLast(whole.count)).trimmingCharacters(in: .whitespaces)
            } else if lower.hasSuffix("workspace") || lower.hasSuffix("server") {
                if out.workspace.isEmpty {
                    out.workspace = trimmedInside.replacingOccurrences(of: #"\s+(?:workspace|server)$"#, with: "", options: [.regularExpression, .caseInsensitive])
                }
                meta = String(meta.dropLast(whole.count)).trimmingCharacters(in: .whitespaces)
            } else if out.place.isEmpty && trimmedInside.count <= 32 {
                out.place = cleanPlace(trimmedInside)
                meta = String(meta.dropLast(whole.count)).trimmingCharacters(in: .whitespaces)
            }
        }

        if let g = assignedByRx.groups(meta), let key = g[1], let person = g[2] {
            if out.place.isEmpty { out.place = cleanPlace(key) }
            if out.from.isEmpty { out.from = cleanPerson(person) }
            if out.badge.isEmpty && meta.lowercased().contains("assigned") { out.badge = "Assigned" }
        } else if let g = fromInRx.groups(meta), let person = g[1], let channel = g[2] {
            if out.from.isEmpty { out.from = cleanPerson(person) }
            if out.place.isEmpty { out.place = cleanPlace(channel) }
            if let extra = g[3]?.trimmingCharacters(in: .whitespaces), !extra.isEmpty, timeValueRx.test(extra), out.when.isEmpty {
                out.when = extra
            }
        } else if let g = bareFromInRx.groups(meta), let person = g[1], let channel = g[2] {
            if out.place.isEmpty { out.place = cleanPlace(channel) }
            if let extra = g[3]?.trimmingCharacters(in: .whitespaces), !extra.isEmpty, timeValueRx.test(extra), out.when.isEmpty {
                out.when = extra
            }
            // [alerts] "Dana Reyes just asked about the launch in #launch" is commentary, not a sender.
            guard looksLikePerson(cleanPerson(person)) else { return false }
            if out.from.isEmpty { out.from = cleanPerson(person) }
        } else if let g = inFromRx.groups(meta), let channel = g[1], let person = g[2] {
            if out.place.isEmpty { out.place = cleanPlace(channel) }
            if out.from.isEmpty { out.from = cleanPerson(person) }
        } else if let g = fromOnlyRx.groups(meta), let person = g[1] {
            if out.from.isEmpty { out.from = cleanPerson(person) }
        } else if let g = inOnlyRx.groups(meta), let channel = g[1] {
            if out.place.isEmpty { out.place = cleanPlace(channel) }
        } else if let g = placeByRx.groups(meta), let loc = g[1], let person = g[2],
                  (loc.hasPrefix("#") || loc.contains("/") || issueKeyRx.test(" " + loc) || loc.hasPrefix("$")) {
            if out.place.isEmpty { out.place = cleanPlace(loc) }
            if out.from.isEmpty { out.from = cleanPerson(person) }
        } else if meta.hasPrefix("#") || issueKeyRx.test(" " + meta) {
            if let key = issueKeyRx.groups(" " + meta)?[1], out.place.isEmpty {
                out.place = cleanPlace(key)
                let rest = meta.replacingOccurrences(of: key, with: "").trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·-–—()")))
                if !rest.isEmpty && out.title.isEmpty { out.title = rest }
            } else if out.place.isEmpty {
                out.place = cleanPlace(meta)
            }
        } else if !meta.isEmpty {
            if let ch = channelTokenRx.groups(" " + meta)?[1], out.place.isEmpty {
                out.place = cleanPlace(ch)
                let without = meta.replacingOccurrences(of: ch, with: "").trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·-–—()")))
                if !without.isEmpty && out.from.isEmpty {
                    guard looksLikePerson(cleanPerson(without)) else { return false }
                    out.from = cleanPerson(without)
                }
            } else if let svc = service(named: out.app), svc.category == .ops || svc.category == .calendar {
                // [alerts] Never copy a whole unparsed tail into `place`: only a headline's "in <x>" or a bare name.
                if svc.category == .calendar && out.badge == "Invite" && out.title.isEmpty {
                    out.title = meta
                } else if out.place.isEmpty, !isSentenceLike(meta), let g = wordInPlaceRx.groups(meta), let spot = g[2] {
                    out.place = cleanPlace(spot)
                    if let word = g[1]?.trimmingCharacters(in: .whitespaces), !word.isEmpty, out.title.isEmpty { out.title = word }
                } else if meta.count <= 60, meta.split(separator: " ").count <= 4, !isSentenceLike(meta) {
                    // A bare name: an event's name is its title; an ops tail names the project or environment.
                    if svc.category == .calendar && out.title.isEmpty { out.title = meta }
                    else if out.place.isEmpty { out.place = cleanPlace(meta) }
                    else if out.workspace.isEmpty && meta.count <= 40 { out.workspace = cleanPlace(meta) }
                    else { return false }
                } else {
                    return false
                }
            } else if out.from.isEmpty && meta.count <= 60 && looksLikePerson(meta) {
                out.from = cleanPerson(meta)
            } else {
                return false
            }
        }
        return true
    }

    private static let notNameWords: Set<String> = [
        "is", "are", "was", "were", "be", "has", "have", "had", "can", "could", "will", "would", "should",
        "asked", "said", "wrote", "wants", "needs", "just", "sent", "moved", "works", "tracking", "notes", "links",
        "about", "to", "for", "with", "below", "above", "here", "there", "this", "that", "it", "you", "i", "we",
    ]

    /// [alerts] A sender reads like a name or handle: at most 4 words, no article lead, no sentence words.
    private static func looksLikePerson(_ raw: String) -> Bool {
        let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first, words.count <= 4, !["a", "an", "the"].contains(first.lowercased()) else { return false }
        return !words.contains { notNameWords.contains($0) }
    }

    private static let sentenceVerbs: Set<String> = [
        "is", "are", "was", "were", "has", "have", "had", "can", "could", "will", "would", "should",
        "moved", "sent", "asked", "said", "wrote", "wants", "needs", "just", "updated", "cancelled", "canceled",
    ]

    /// [alerts] Ends like a sentence, or carries a lowercase verb a headline wouldn't.
    private static func isSentenceLike(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        if let last = t.last, ".?!".contains(last) { return true }
        return t.split(whereSeparator: { $0 == " " || $0 == "," }).contains { sentenceVerbs.contains(String($0)) }
    }

    private static let headlineLeadWords: Set<String> = ["from", "by", "in", "on", "at", "for", "via"]

    /// [alerts] What follows "<Service> <kind>" in a headline: nothing, punctuation, a name, or from / by / in / on…
    /// and at most a short line, with no sentence end before any ": message".
    private static func readsAsHeadline(_ rest: String) -> Bool {
        var meta = rest.trimmingCharacters(in: .whitespaces)
        if let split = splitMetadataColon(meta) { meta = split.meta }
        while meta.hasSuffix(":") { meta = String(meta.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard !meta.isEmpty else { return true }
        guard meta.count <= 80, !isSentenceLike(meta) else { return false }
        if let first = meta.split(separator: " ").first, first.allSatisfy(\.isLowercase) {
            return headlineLeadWords.contains(String(first))
        }
        return true
    }

    /// Splits `"Dana Reyes in #launch: We're ready"` at `: ` without breaking clock times (`11:03 AM`) or URLs (`https://`).
    private static func splitMetadataColon(_ text: String) -> (meta: String, body: String)? {
        var search = text.startIndex
        while let colon = text[search...].firstIndex(of: ":") {
            let next = text.index(after: colon)
            if next < text.endIndex, text[next] == " " {
                let before = text[..<colon]
                let after = text[text.index(after: next)...].trimmingCharacters(in: .whitespaces)
                if !before.hasSuffix("http") && !before.hasSuffix("https") && !after.isEmpty {
                    return (String(before).trimmingCharacters(in: .whitespaces), after)
                }
            }
            search = next
        }
        return nil
    }

    private static func isExplicitStructuredHeader(_ clean: String) -> Bool {
        for (i, rx) in explicitHeaderPatterns.enumerated() {
            guard rx.test(clean) else { continue }
            // [alerts] Patterns #1 and #2 count only when the header parser takes the line: a placed tail, a headline.
            if i <= 1, !parseHeaderLine(clean).consumedHeader { continue }
            // Pattern #7 (person-action lead): keep full conversational sentences ("Dana pinged you on Slack about
            // the demo token.") for natural-prose extraction so the bot's commentary is preserved as `note` alongside any quote!
            if i == explicitHeaderPatterns.count - 1, let g = personActionHeaderRx.groups(clean) {
                let rest = (g[13] ?? "").trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty, rest.hasSuffix("."), !rest.hasPrefix(":"), !rest.hasPrefix("("),
                   !rest.hasPrefix("—"), !rest.hasPrefix("–"), !rest.hasPrefix("-") {
                    continue
                }
            }
            return true
        }
        return false
    }

    private static func looksLikeSenderOrChannelLine(_ cleaned: String) -> Bool {
        guard cleaned.count <= 120, !cleaned.hasSuffix("."), !cleaned.hasSuffix("!"), !cleaned.hasSuffix("?") else { return false }
        // [alerts] "Dana Reyes just asked about the launch in #launch on Slack:" is the bot's commentary; the
        // natural-prose path keeps it as the note.
        let line = cleaned.hasSuffix(":") ? String(cleaned.dropLast()) : cleaned
        if let g = bareFromInRx.groups(line), let person = g[1], !looksLikePerson(cleanPerson(person)) { return false }
        let lower = cleaned.lowercased()
        return lower.contains(" in #") || lower.contains(" from ") || lower.contains("dm from ")
            || lower.contains(" by ") || channelTokenRx.test(" " + cleaned) || issueKeyRx.test(" " + cleaned)
            || serviceByWords(in: cleaned, minAliasLength: 4) != nil
    }

    private static func countKVLines(_ lines: [String]) -> Int {
        lines.prefix(10).filter { kvFieldRx.test($0.trimmingCharacters(in: .whitespaces)) }.count
    }

    private static func hasWrappedQuote(_ text: String) -> Bool {
        text.range(of: #"[“"][^”"\n]{8,}[”"]"#, options: .regularExpression) != nil
    }

    private static func splitQuoteAndTrailingNote(_ lines: [String]) -> (quoteLines: [String], after: String)? {
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix(">") else { return nil }
        var endOfQuote = 0
        while endOfQuote < lines.count {
            let t = lines[endOfQuote].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(">") { endOfQuote += 1; continue }
            if t.isEmpty {
                if let nextNonEmpty = lines[(endOfQuote + 1)...].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
                   nextNonEmpty.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    endOfQuote += 1
                    continue
                }
            }
            break
        }
        guard endOfQuote < lines.count else { return nil }
        let tail = lines[endOfQuote...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return nil }
        return (Array(lines[..<endOfQuote]), tail)
    }

    // MARK: Multi-Service Link Helpers

    private static func firstServiceLink(in text: String) -> Link? {
        for m in anyMarkdownLinkRx.re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let labelR = Range(m.range(at: 1), in: text),
                  let urlR = Range(m.range(at: 2), in: text),
                  let url = https(String(text[urlR])),
                  service(for: url) != nil else { continue }
            return Link(title: String(text[labelR]).trimmingCharacters(in: .whitespaces), url: url)
        }
        for rawURL in anyHTTPSURLRx.allMatches(text) {
            let clean = trimTrailingURLPunctuation(rawURL)
            if let url = https(clean), let svc = service(for: url) {
                return Link(title: defaultLinkTitle(svc.canonical, url: url), url: url)
            }
        }
        return nil
    }

    private static func firstHTTPSLink(in text: String, app: String) -> Link? {
        if let g = anyMarkdownLinkRx.groups(text), let label = g[1], let rawURL = g[2], let url = https(rawURL) {
            return Link(title: label.trimmingCharacters(in: .whitespaces), url: url)
        }
        guard let rawURL = anyHTTPSURLRx.groups(text)?[0], let url = https(trimTrailingURLPunctuation(rawURL)) else { return nil }
        let inferredApp = service(for: url)?.canonical ?? app
        return Link(title: defaultLinkTitle(inferredApp, url: url), url: url)
    }

    private static func standaloneServiceMarkdownLink(_ line: String) -> Link? {
        let trimmed = cleanHeaderCandidate(line)
        guard let g = anyMarkdownLinkRx.groups(trimmed), let whole = g[0], whole == trimmed,
              let label = g[1], let rawURL = g[2], let url = https(rawURL) else { return nil }
        let lowerLabel = label.lowercased()
        let isActionLabel = lowerLabel.hasPrefix("open") || lowerLabel.hasPrefix("view") || lowerLabel.hasPrefix("join") || lowerLabel.hasPrefix("see ")
        guard service(for: url) != nil || isActionLabel else { return nil }
        return Link(title: label.trimmingCharacters(in: .whitespaces), url: url)
    }

    private static func standaloneServiceBareLink(_ line: String, fallbackApp: String) -> Link? {
        if let g = bareLinkLineRx.groups(line), let rawURL = g[1], let url = https(trimTrailingURLPunctuation(rawURL)) {
            let inferredApp = service(for: url)?.canonical ?? fallbackApp
            return Link(title: defaultLinkTitle(inferredApp, url: url), url: url)
        }
        let cleaned = stripLeadingDecor(line).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        if let url = https(cleaned), let svc = service(for: url) {
            return Link(title: defaultLinkTitle(svc.canonical, url: url), url: url)
        }
        return nil
    }

    private static func stripTrailingServiceLink(from body: String, app: String) -> (body: String, link: Link)? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lastMatch = anyMarkdownLinkRx.re.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)).last,
           let range = Range(lastMatch.range, in: trimmed), range.upperBound == trimmed.endIndex,
           let labelR = Range(lastMatch.range(at: 1), in: trimmed),
           let urlR = Range(lastMatch.range(at: 2), in: trimmed),
           let url = https(String(trimmed[urlR])) {
            let label = String(trimmed[labelR]).trimmingCharacters(in: .whitespaces)
            let lower = label.lowercased()
            if service(for: url) != nil || lower.hasPrefix("open") || lower.hasPrefix("view") || lower.hasPrefix("join") {
                let rest = trimmed[..<range.lowerBound].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·—–-")))
                return (rest, Link(title: label, url: url))
            }
        }
        if let lastMatch = anyHTTPSURLRx.re.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)).last,
           let range = Range(lastMatch.range, in: trimmed), range.upperBound == trimmed.endIndex {
            let rawURL = trimTrailingURLPunctuation(String(trimmed[range]))
            if let url = https(rawURL), let svc = service(for: url) {
                let rest = trimmed[..<range.lowerBound].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·—–-")))
                return (rest, Link(title: defaultLinkTitle(svc.canonical.isEmpty ? app : svc.canonical, url: url), url: url))
            }
        }
        return nil
    }

    private static func trimTrailingURLPunctuation(_ s: String) -> String {
        var out = s
        while let last = out.last, ".,;:!?".contains(last) { out.removeLast() }
        return out
    }

    private static func stripLeadingDecor(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
            s = String(s[range.upperBound...])
        }
        let leadingIcons: Set<Character> = [
            "💬", "🔔", "📩", "📨", "📧", "⚡", "🚨", "📢", "🟣", "💼", "📣", "🆕", "📌",
            "⚠️", "⚠", "✉️", "✉", "🔴", "🟠", "🟢", "🔵", "#️⃣", "•", "-",
            "📅", "📆", "⏰", "📞", "📱", "💳", "💰", "🚀", "🔥", "❌", "✅", "🛠️", "🛠", "🐙", "🎨", "📝", "📎",
            "🔗", "→", "↗", "👉",
        ]
        while let first = s.first, leadingIcons.contains(first) || first.isWhitespace {
            if first == "-", s.dropFirst().first != " " { break }
            s.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanHeaderCandidate(_ line: String) -> String {
        stripLeadingDecor(stripMarkdownInline(stripLeadingDecor(line)))
    }

    private static func stripMarkdownInline(_ text: String) -> String {
        text.replacingOccurrences(of: #"\*\*|__|`"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unwrapOuterQuotes(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count >= 2 {
            if (t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("“") && t.hasSuffix("”")) {
                let inside = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !inside.contains("\"") && !inside.contains("”") { return inside }
            }
        }
        return t
    }

    private static func cleanPerson(_ raw: String) -> String {
        let s = stripMarkdownInline(raw)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,·—–-")))
        return s.hasPrefix("@") && s.count > 1 ? String(s.dropFirst()) : s
    }

    private static func cleanPlace(_ raw: String) -> String {
        let s = stripMarkdownInline(raw)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":,·—–-()")))
        if s.lowercased() == "direct message" || s.lowercased() == "dm" { return "DM" }
        return s
    }

    private static func isRecognizedBadgeWord(_ lower: String) -> Bool {
        let known: Set<String> = [
            "dm", "mention", "urgent", "critical", "thread", "alert", "review", "pr", "issue",
            "assigned", "comment", "merged", "approved", "failed", "ci failed", "deploy failed",
            "error", "incident", "warning", "outage", "resolved", "deployed", "payment", "dispute",
            "order", "lead", "meeting", "invite", "reminder", "missed call", "voicemail", "high",
            "in review", "in progress", "done", "closed", "open", "blocked", "backlog", "todo",
            "cancelled", "canceled",
        ]
        return known.contains(lower)
    }

    private static func badgeFromKind(_ kind: String) -> String {
        let k = kind.lowercased().trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        switch k {
        case "dm", "direct message": return "DM"
        case "mention", "ping", "issue mention": return "Mention"
        case "thread", "thread reply": return "Thread"
        case "alert": return "Alert"
        case "urgent": return "Urgent"
        case "review", "review request", "review requested", "pr review", "pr review request", "pr review requested",
             "pull request review", "pull request review request", "pull request review requested": return "Review"
        case "pr merged", "pull request merged", "merged": return "Merged"
        case "pr approved", "pull request approved", "approved": return "Approved"
        case "pr comment", "pull request comment", "issue comment", "ticket comment", "comment": return "Comment"
        case "pr closed", "pull request closed", "issue closed", "ticket closed": return "Closed"
        case "pr opened", "pull request opened", "pr", "pull request": return "PR"
        case "issue assigned", "ticket assigned", "assigned": return "Assigned"
        case "issue opened", "issue updated", "ticket updated", "issue", "ticket": return "Issue"
        case "release": return "Release"
        case "shared": return "Shared"
        case "incident", "triggered": return "Incident"
        case "error": return "Error"
        case "warning": return "Warning"
        case "outage", "monitor down": return "Outage"
        case "resolved": return "Resolved"
        case "deploy failed", "deployment failed": return "Deploy Failed"
        case "deploy ready", "deploy succeeded", "deployed": return "Deployed"
        case "build failed", "ci failed", "workflow failed": return "CI Failed"
        case "build passed", "ci passed": return "CI Passed"
        case "payment failed", "failed payment": return "Payment Failed"
        case "payment": return "Payment"
        case "dispute", "chargeback": return "Dispute"
        case "refund": return "Refund"
        case "order": return "Order"
        case "invoice": return "Invoice"
        case "lead", "deal": return k.prefix(1).uppercased() + k.dropFirst()
        case "invite", "invitation": return "Invite"
        case "reminder": return "Reminder"
        case "meeting", "event": return "Meeting"
        default: return ""
        }
    }

    private static func normalizeBadge(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        switch t.lowercased() {
        case "dm", "direct message", "direct_message": return "DM"
        case "mention", "at_mention": return "Mention"
        case "thread", "thread_reply", "thread reply": return "Thread"
        case "urgent", "high", "priority": return "Urgent"
        case "critical", "p0", "p1", "sev0", "sev1": return "Critical"
        case "alert": return "Alert"
        case "pr", "pull_request", "pull request": return "PR"
        case "ci_failed", "ci failed", "build_failed", "workflow_failed": return "CI Failed"
        case "deploy_failed", "deploy failed": return "Deploy Failed"
        case "payment_failed", "payment failed": return "Payment Failed"
        case "missed_call", "missed call": return "Missed Call"
        case "review_requested", "review requested": return "Review"
        case "in_review", "in review": return "In Review"
        case "in_progress", "in progress": return "In Progress"
        default: return t.prefix(1).uppercased() + t.dropFirst()
        }
    }

    // MARK: Category, Severity & Action Inference

    private static func parseCategory(_ value: JSONValue?, service def: ServiceDef?, app: String, badge: String) -> Category {
        if let raw = value?.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty {
            switch raw {
            case "messaging", "chat", "dm": return .messaging
            case "email", "mail": return .email
            case "calendar", "meeting", "event": return .calendar
            case "issue", "code", "pr", "ticket", "doc", "docs": return .issue
            case "ops", "incident", "deploy", "ci", "monitor", "error": return .ops
            case "commerce", "payment", "billing", "crm", "order": return .commerce
            case "social": return .social
            case "call", "phone", "voicemail": return .call
            default: break
            }
        }
        if let def { return def.category }
        let b = badge.lowercased()
        if b.contains("ci") || b.contains("deploy") || b.contains("incident") || b.contains("outage") || b.contains("error") { return .ops }
        if b.contains("meeting") || b.contains("invite") || b.contains("reminder") { return .calendar }
        if b.contains("payment") || b.contains("dispute") || b.contains("order") { return .commerce }
        if b.contains("pr") || b.contains("review") || b.contains("issue") { return .issue }
        // [alerts] Whole words: "Proton Mail" is email, "Mailchimp" keeps the generic look.
        if wordTokens(app).contains(where: { $0 == "mail" || $0 == "email" }) { return .email }
        return .general
    }

    private static func parseSeverity(_ value: JSONValue?, badge: String, category: Category, title: String, body: String) -> Severity {
        if let raw = value?.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty {
            switch raw {
            case "critical", "error", "failed", "failure", "urgent", "high", "danger", "red": return .critical
            case "warning", "warn", "medium", "amber", "yellow": return .warning
            case "positive", "success", "ok", "resolved", "good", "green": return .positive
            case "normal", "info", "low": return .normal
            default: break
            }
        }
        return inferSeverity(badge: badge, category: category, title: title, body: body)
    }

    private static func severityFromBadge(_ badge: String) -> Severity {
        let b = badge.lowercased()
        if ["urgent", "critical", "error", "failed", "ci failed", "deploy failed", "payment failed", "incident", "outage", "dispute", "missed call"].contains(b) {
            return .critical
        }
        if ["warning", "reminder", "overdue", "expiring", "pending"].contains(b) {
            return .warning
        }
        if ["merged", "deployed", "resolved", "approved", "paid", "ci passed"].contains(b) {
            return .positive
        }
        return .normal
    }

    private static func inferSeverity(badge: String, category: Category, title: String, body: String) -> Severity {
        let fromBadge = severityFromBadge(badge)
        if fromBadge != .normal { return fromBadge }
        if category == .ops && badge.lowercased() == "alert" { return .critical }
        let t = title.lowercased()
        if t.contains("failed") || t.contains("outage") || t.contains("dispute") || t.contains("critical") { return .critical }
        if t.contains("warning") || t.contains("overdue") { return .warning }
        return .normal
    }

    private static func parseAction(
        _ o: [String: JSONValue],
        category: Category,
        severity: Severity,
        badge: String,
        hasExplicitReplyTo: Bool
    ) -> ActionKind {
        if o["replyable"]?.bool == false {
            if let custom = line(o["action_label"], 24).nilIfEmpty { return .custom(custom) }
            return .none
        }
        if let custom = line(o["action_label"], 24).nilIfEmpty {
            return .custom(custom)
        }
        if let kind = line(firstValue(o, ["action", "action_kind"]), 24).lowercased().nilIfEmpty {
            switch kind {
            case "reply": return .reply
            case "respond", "rsvp": return .respond
            case "investigate", "triage", "debug": return .investigate
            case "follow_up", "followup", "follow up": return .followUp
            case "none", "off", "read_only": return .none
            default: return .custom(kind.prefix(1).uppercased() + kind.dropFirst())
            }
        }
        if hasExplicitReplyTo { return .reply }
        return defaultAction(category: category, severity: severity, badge: badge, def: nil)
    }

    private static func defaultAction(category: Category, severity: Severity, badge: String, def: ServiceDef?) -> ActionKind {
        let b = badge.lowercased()
        if b == "ci failed" || b == "deploy failed" || b == "incident" || b == "outage" || b == "error" {
            return .investigate
        }
        if category == .ops && severity == .positive {
            return .followUp
        }
        if let def { return def.defaultAction }
        switch category {
        case .messaging, .email, .issue, .social, .call: return .reply
        case .calendar: return .respond
        case .ops: return .investigate
        case .commerce: return .followUp
        case .general: return severity == .critical ? .investigate : .reply
        }
    }

    private static func parseMeta(
        _ o: [String: JSONValue],
        existingPlace: String,
        existingWhen: String,
        existingBadge: String,
        existingNote: String = ""
    ) -> [MetaField] {
        var out: [MetaField] = []
        var seen = Set<String>()
        func add(_ label: String, _ value: String) {
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty, out.count < maxMeta else { return }
            let lower = v.lowercased()
            if lower == existingPlace.lowercased() || lower == existingWhen.lowercased() || lower == existingBadge.lowercased() { return }
            let key = label.lowercased() + "|" + lower
            guard seen.insert(key).inserted else { return }
            out.append(MetaField(label: String(label.prefix(24)), value: String(v.prefix(48))))
        }

        if let raw = o["meta"] ?? o["fields"] ?? o["details"] {
            if let arr = raw.array {
                for item in arr {
                    if let obj = item.object {
                        let label = line(firstValue(obj, ["label", "key", "name"]), 24)
                        let val = line(firstValue(obj, ["value", "text"]), 48)
                        add(label, val)
                    } else if let s = item.string {
                        if let colon = s.firstIndex(of: ":") {
                            add(String(s[..<colon]).trimmingCharacters(in: .whitespaces),
                                String(s[s.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
                        } else {
                            add("", s)
                        }
                    }
                }
            } else if let dict = raw.object {
                for key in dict.keys.sorted() {
                    let val = line(dict[key], 48)
                    add(key.replacingOccurrences(of: "_", with: " ").capitalized, val)
                }
            }
        }

        // Top-level structured convenience keys.
        let topKeys: [(String, String)] = [
            ("status", "Status"), ("priority", "Priority"), ("branch", "Branch"),
            ("environment", "Env"), ("env", "Env"), ("amount", "Amount"),
            ("due", "Due"), ("duration", "Duration"), ("attendees", "Attendees"),
            ("events", "Events"), ("assignee", "Assignee"), ("order", "Order"), ("reason", "Reason"),
        ]
        for (key, label) in topKeys {
            guard out.count < maxMeta else { break }
            // [alerts] A `reason` already shown as the note isn't repeated in the foot line.
            if key == "reason", !existingNote.isEmpty, trimmed(o[key]) == existingNote { continue }
            if let val = o[key] {
                if let s = val.string {
                    add(label, line(.string(s), 48))
                } else if let n = val.int {
                    add(label, "\(n)")
                } else if let arr = val.array {
                    let names = arr.compactMap(\.string).filter { !$0.isEmpty }
                    if !names.isEmpty { add(label, names.prefix(3).joined(separator: ", ")) }
                }
            }
        }
        return out
    }

    /// Cleans raw Slack mrkdwn angle-bracket tokens (`<#C123|launch>`, `<@U123|dana>`, `<https://x|label>`, `<!here>`).
    static func cleanSlackMrkdwn(_ text: String) -> String {
        var out = text
        out = out.replacingOccurrences(of: #"<#[A-Z0-9]+\|([^>]+)>"#, with: "#$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #"<@[A-Z0-9]+\|([^>]+)>"#, with: "@$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #"<!(here|channel|everyone)(?:\|[^>]+)?>"#, with: "@$1", options: .regularExpression)
        out = out.replacingOccurrences(of: #"<(https?://[^|>]+)\|([^>]+)>"#, with: "$2", options: .regularExpression)
        return out
    }

    /// Infers a clean workspace label from a Slack URL like `https://acme-eng.slack.com/archives/...` -> `"Acme Eng"`.
    static func slackWorkspace(from url: URL) -> String? {
        guard let host = url.host?.lowercased(), host.hasSuffix(".slack.com") else { return nil }
        let sub = String(host.dropLast(".slack.com".count))
        let ignored: Set<String> = ["", "app", "api", "files", "hooks", "my", "www", "slack", "example"]
        guard !sub.isEmpty, !sub.contains("."), !ignored.contains(sub) else { return nil }
        return sub.split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    // MARK: IDs & Helpers

    /// The `n-<8hex>` alert id: SHA-256 of the trimmed fields joined by newlines. A tool-call alert passes its raw
    /// `app`, `from`, `where` and `body` args, the same formula as the add-on's `alert_id` in alerts.py.
    static func id(app: String, from: String, place: String, body: String) -> String {
        let joined = [app, from, place, body].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n")
        return "n-" + SHA256.hash(data: Data(joined.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    static func rowId(messageId: String, suffix: String) -> String { "\(messageId)|alert\(suffix)" }

    static func defaultLinkTitle(_ app: String, url: URL? = nil) -> String {
        if let url, let host = url.host?.lowercased() {
            if host == "zoom.us" || host.hasSuffix(".zoom.us") { return "Join Zoom" }
            if host == "meet.google.com" { return "Join Meet" }
            if (host == "teams.microsoft.com" || host.hasSuffix(".teams.microsoft.com")),
               url.path.lowercased().contains("meetup") { return "Join Meeting" }
        }
        let clean = app.trimmingCharacters(in: .whitespacesAndNewlines)
        // [alerts] "Open in <App>" only when the link goes to that app; anywhere else the button names the host.
        if let url {
            let appService = service(named: clean)?.canonical ?? clean
            if !clean.isEmpty, let hostService = service(for: url), hostService.canonical == appService {
                return "Open in \(clean)"
            }
            return openHostTitle(url)
        }
        if clean.isEmpty || clean.lowercased() == "notification" || clean.lowercased() == "incident" {
            return "Open"
        }
        return "Open in \(clean)"
    }

    /// "Open example.net": the link's own host, without `www.`.
    static func openHostTitle(_ url: URL) -> String {
        guard var host = url.host?.lowercased(), !host.isEmpty else { return "Open" }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return "Open \(host)"
    }

    /// [alerts] The bot's own link title, unless it names a service the link doesn't go to ("Open in Gmail" on a
    /// look-alike host reads "Open <host>"). No title gets `defaultLinkTitle`.
    static func linkTitle(_ title: String, app: String, url: URL) -> String {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return defaultLinkTitle(app, url: url) }
        if let named = serviceByWords(in: t, minAliasLength: 2, hostedOnly: true),
           named.canonical != service(for: url)?.canonical {
            return openHostTitle(url)
        }
        return t
    }

    /// Header detail beside the app name: e.g. `"#launch"`, `"Acme · #launch"`, or `"acme/ios-app#412"`.
    static func headerDetail(_ alert: Alert) -> String {
        let parts = [alert.workspace, alert.place].filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }

    /// 1–2 uppercase initials for the sender avatar circle ("Dana Reyes" -> "DR", "Alex Rivera <alex@example.com>" -> "AR", "alex.rivera@example.com" -> "AR").
    static func initials(for name: String) -> String {
        var cleaned = name
            .replacingOccurrences(of: #"<[^>]*>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\([^)]*\)"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.contains(" "), let at = cleaned.firstIndex(of: "@"), at > cleaned.startIndex {
            cleaned = String(cleaned[..<at])
        }
        let words = cleaned.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "_" || $0 == "-" })
            .map { $0.filter { $0.isLetter || $0.isNumber } }
            .filter { !$0.isEmpty }
        guard let first = words.first, let c1 = first.first else { return "" }
        if words.count >= 2, let c2 = words.last?.first { return (String(c1) + String(c2)).uppercased() }
        return String(c1).uppercased()
    }

    static func threadTitle(_ alert: Alert) -> String {
        alert.thread.count == 1 ? "Show Earlier Message" : "Show Thread (\(alert.thread.count))"
    }

    private static let readyBoilerplate = TRx(
        #"^(?:(?:here(?:'s| is)|i(?:'ve| have)?\s+(?:shown|posted|shared|surfaced))\s+(?:the|a|your)\s+(?:new\s+)?(?:slack|discord|gmail|email|calendar|github|linear|sentry|message|channel|dm)?\s*(?:notification|alert|message|update)(?:\s+(?:above|below))?[.!]?|new\s+(?:slack|email|gmail|calendar|github|discord|linear|sentry)?\s*(?:notification|alert|message)[.!]?)$"#
    )

    static func isReadyBoilerplate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 100, !trimmed.contains(where: \.isNewline),
              !trimmed.contains("http://"), !trimmed.contains("https://"), !trimmed.contains("`") else { return false }
        let collapsed = trimmed.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return readyBoilerplate.groups(collapsed) != nil
    }

    // MARK: Quick Action Wire Codec & Transcript State

    static let markLead = "[Hermes HQ alert "
    private static let markRx = TRx(#"^\s*\[Hermes HQ alert (n-[0-9a-f]{8}): (reply|respond|investigate|follow_up|action)\]"#)
    /// The custom action's label as `ActionKind.contextInstruction` writes it into the footer.
    private static let customLabelRx = TRx(#"—\s+([^—\n]{1,40}): handle this request for the alert\.\)\s*$"#)
    private static let contextFooterLeads = ["(Replying to ", "(Responding to ", "(Investigating ", "(Following up on ", "(Acting on "]

    /// Message sent into the chat when the user submits a quick reply/action from an alert card.
    static func replyMessage(_ alert: Alert, text: String) -> String {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = (alert.replyTo?.app.isEmpty == false ? alert.replyTo!.app : alert.app)
        let dest = alert.replyDestination
        let action = alert.action == .none ? ActionKind.reply : alert.action
        let verb = action.wireVerb
        let lead = contextFooterLeads.first { $0.dropFirst().hasPrefix(action.bannerLead) } ?? "(Acting on "
        // [alerts] The Slack thread (or other thread ref) the reply belongs in, so the bot can post it there.
        let threadRef = (alert.replyTo?.threadRef ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let thread = threadRef.isEmpty ? "" : ", thread \(threadRef)"
        let context: String
        if dest.lowercased().contains(appName.lowercased()) || appName.isEmpty {
            context = "\(lead)\(dest)\(thread) — \(action.contextInstruction))"
        } else {
            context = "\(lead)\(dest) on \(appName)\(thread) — \(action.contextInstruction))"
        }
        return ["\(markLead)\(alert.id): \(verb)]", words, context].joined(separator: "\n")
    }

    /// Parses `(alertId, replyText)` from a user alert action message; nil for ordinary messages.
    static func reply(in text: String) -> (id: String, text: String)? {
        guard text.drop(while: \.isWhitespace).hasPrefix(markLead),
              let g = markRx.groups(text), let id = g[1] else { return nil }
        let rawLines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard rawLines.count > 1 else { return (id, "") }
        var bodyLines = Array(rawLines.dropFirst())
        if let last = bodyLines.last?.trimmingCharacters(in: .whitespaces),
           contextFooterLeads.contains(where: { last.hasPrefix($0) }), last.hasSuffix(")") {
            bodyLines.removeLast()
        }
        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (id, body)
    }

    /// Clean user bubble wording for an alert quick reply/action (hides the bracketed wire header & context footer).
    static func bubbleWords(_ text: String) -> String? {
        guard let found = reply(in: text) else { return nil }
        guard found.text.isEmpty else { return found.text }
        // [alerts] An action sent with no words shows the action's own word, never "Replied".
        switch markRx.groups(text)?[2] ?? "reply" {
        case "respond": return ActionKind.respond.emptyWord
        case "investigate": return ActionKind.investigate.emptyWord
        case "follow_up": return ActionKind.followUp.emptyWord
        case "action":
            let label = customLabelRx.groups(text)?[1]?.trimmingCharacters(in: .whitespaces) ?? ""
            return label.isEmpty ? "Sent" : label
        default: return ActionKind.reply.emptyWord
        }
    }

    /// Every alert present in `message` as `(rowId, alert)` pairs (pluginCard, tool calls, then settled assistant text).
    /// Cron hand-off rows (`m.job != nil`) stay compact disclosure rows and are intentionally excluded so the bot's own
    /// reply below is the single source of truth for alert cards.
    static func alerts(in message: ChatMessage) -> [(rowId: String, alert: Alert)] {
        if message.role == .system, let card = message.pluginCard {
            let text = message.parts.compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined(separator: "\n")
            if let alert = parsePluginCard(card, text: text) {
                return [(rowId(messageId: message.id, suffix: "pcard"), alert)]
            }
            return []
        }
        guard message.role == .assistant else { return [] }
        var out: [(String, Alert)] = []
        var hasSpecialCard = false
        var seenToolIds = Set<String>()
        for part in message.parts {
            guard case .tool(let call) = part else { continue }
            if tools.contains(call.name), let alert = parse(call) {
                hasSpecialCard = true
                // [alerts] A retried call with the same words is one card (ChatRow skips it the same way).
                guard seenToolIds.insert(alert.id).inserted else { continue }
                out.append((rowId(messageId: message.id, suffix: call.id), alert))
            } else if DraftCards.draft(call) != nil || AskCards.parse(call) != nil || call.name == ProactiveDeckCards.tool
                        || ShoppingCards.tools.contains(call.name) || TravelCards.tools.contains(call.name) {
                // [alerts] Same test as ChatRow: only a draft or ask that draws a card holds the text alerts back.
                hasSpecialCard = true
            }
        }
        if !hasSpecialCard, !message.isStreaming {
            for (i, part) in message.parts.enumerated() {
                guard case .text(let raw) = part, let batch = extractPlainTextBatch(raw) else { continue }
                if batch.alerts.count == 1 {
                    out.append((rowId(messageId: message.id, suffix: "t\(i)"), batch.alerts[0]))
                } else {
                    for (j, alert) in batch.alerts.enumerated() {
                        out.append((rowId(messageId: message.id, suffix: "t\(i)_\(j)"), alert))
                    }
                }
            }
        }
        return out
    }

    /// Positional map of `rowId` -> latest quick reply + delivery state. A reply marks every card with its alert id
    /// shown before it (the same message alerted twice), never a later re-alert.
    static func repliesByRow(_ messages: [ChatMessage], queued: [String] = []) -> [String: RowReply] {
        // [alerts] This runs on every streamed flush: most chats never answer a card, so skip the alert scan unless
        // some user or queued text carries the mark.
        func marked(_ text: String) -> Bool { text.drop(while: \.isWhitespace).hasPrefix(markLead) }
        let anyMark = queued.contains(where: marked) || messages.contains { message in
            message.role == .user && message.parts.contains { part in
                if case .text(let text) = part { return marked(text) }
                return false
            }
        }
        guard anyMark else { return [:] }

        var rowsByAlertId: [String: [String]] = [:]
        var out: [String: RowReply] = [:]
        for message in messages {
            for pair in alerts(in: message) {
                rowsByAlertId[pair.alert.id, default: []].append(pair.rowId)
            }
            guard message.role == .user else { continue }
            let delivery: DeliveryState = message.error != nil ? .failed : (message.isPending ? .sending : .sent)
            for part in message.parts {
                guard case .text(let text) = part, let found = reply(in: text),
                      let rows = rowsByAlertId[found.id] else { continue }
                for row in rows { out[row] = RowReply(text: found.text, delivery: delivery) }
            }
        }
        for text in queued {
            if let found = reply(in: text), let rows = rowsByAlertId[found.id] {
                for row in rows { out[row] = RowReply(text: found.text, delivery: .queued) }
            }
        }
        return out
    }

    /// Lookback for `ChatRowModel.rebuildNewest`: when `messages[from...]` adds a reply to an alert, reach back to
    /// the alert message at or after `floor` so its card updates live to show the handled status.
    static func reach(from: Int, floor: Int, in messages: [ChatMessage]) -> Int {
        guard from > floor, from < messages.count else { return from }
        var repliedIds = Set<String>()
        for m in messages[from...] where m.role == .user {
            for case .text(let t) in m.parts {
                if let found = reply(in: t) { repliedIds.insert(found.id) }
            }
        }
        guard !repliedIds.isEmpty else { return from }
        let scanFloor = max(floor, from - 120)
        var lowest = from
        var i = from - 1
        while i >= scanFloor {
            if alerts(in: messages[i]).contains(where: { repliedIds.contains($0.alert.id) }) {
                lowest = i
            }
            i -= 1
        }
        return lowest
    }

    // MARK: Private JSON Field Helpers

    private static func firstValue(_ o: [String: JSONValue], _ keys: [String]) -> JSONValue? {
        for key in keys {
            if let val = o[key], !val.isNull {
                if let s = val.string, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                return val
            }
        }
        return nil
    }

    private static func firstTrimmed(_ o: [String: JSONValue], _ keys: [String]) -> String {
        for key in keys {
            let s = trimmed(o[key])
            if !s.isEmpty { return s }
        }
        return ""
    }

    private static func trimmed(_ value: JSONValue?) -> String {
        (value?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func line(_ value: JSONValue?, _ max: Int) -> String {
        let text = trimmed(value).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return text.count <= max ? text : String(text.prefix(max - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func https(_ text: String) -> URL? {
        guard !text.isEmpty, text.count <= 2048,
              let url = URL(string: text),
              PublicHostPolicy.publicHTTPS(url) else { return nil }
        return url
    }

    private static func parseLink(_ o: [String: JSONValue], fallbackApp: String) -> Link? {
        if let l = o["link"]?.object, let url = https(trimmed(l["url"])) {
            let title = line(l["title"], 60)
            return Link(title: title, url: url)
        }
        if let urlStr = firstTrimmed(o, ["url", "permalink", "link", "join_url"]).nilIfEmpty, let url = https(urlStr) {
            let title = line(o["link_title"], 60)
            return Link(title: title, url: url)
        }
        return nil
    }

    private static func parseAttachments(_ value: JSONValue?) -> [Attachment] {
        (value?.array ?? []).compactMap { item -> Attachment? in
            if let a = item.object {
                let name = line(firstValue(a, ["name", "title", "filename"]), 80)
                guard !name.isEmpty else { return nil }
                return Attachment(name: name, note: line(firstValue(a, ["note", "size", "type", "detail"]), 120))
            }
            let name = line(item, 80)
            return name.isEmpty ? nil : Attachment(name: name, note: "")
        }.prefix(maxAttachments).map { $0 }
    }

    private static func parseReactions(_ value: JSONValue?) -> [Reaction] {
        (value?.array ?? []).compactMap { item -> Reaction? in
            if let r = item.object {
                let emoji = line(firstValue(r, ["emoji", "name", "icon"]), 16)
                guard !emoji.isEmpty else { return nil }
                let count = r["count"]?.int
                return Reaction(emoji: emoji, count: count)
            }
            let raw = line(item, 24)
            guard !raw.isEmpty else { return nil }
            let parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
            if parts.count == 2, let n = Int(parts[1]) { return Reaction(emoji: parts[0], count: n) }
            return Reaction(emoji: raw, count: nil)
        }.prefix(maxReactions).map { $0 }
    }

    private static func parseReplyTo(_ value: JSONValue?, fallback alert: Alert) -> ReplyTo {
        let r = value?.object ?? [:]
        let app = line(r["app"], 40)
        let to = line(firstValue(r, ["to", "user", "recipient"]), 120)
        let place = line(firstValue(r, ["where", "channel", "place"]), 120)
        let from = line(r["from"], 120)
        let threadRef = line(firstValue(r, ["thread_ts", "thread_id", "thread"]), 80)
        return ReplyTo(
            app: app.isEmpty ? alert.app : app,
            to: to.isEmpty ? alert.from : to,
            place: place.isEmpty ? alert.place : place,
            from: from,
            threadRef: threadRef
        )
    }
}
