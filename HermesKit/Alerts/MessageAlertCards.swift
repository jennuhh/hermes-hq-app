// [alerts] Rich incoming Slack / external channel notification cards in chat:
// 1. Structured tool calls (`notify_message` / `slack_notification` via the Hermes HQ add-on), with full metadata:
//    app, workspace, sender, channel/place, timestamp, badge (DM / Mention / Thread / Urgent), title, message body,
//    attachments, Slack reactions, earlier thread context, permalink, and quick-reply routing.
// 2. High-confidence plain-text Slack notification detection on settled assistant replies and cron deliveries, so
//    existing bots notifying you about Slack messages render as rich cards right away without waiting for a plugin
//    update (while never misclassifying ordinary prose that merely mentions Slack).
// 3. Plugin cards (`display_kind: "plugin_card"`) carrying an alert directive.
//
// Everything reads the transcript alone, so cards stay identical across relaunches and devices. Quick replies go back
// as an ordinary user message starting with `[Hermes HQ alert n-<8hex>: reply]`, whose bubble shows only your reply.

import CryptoKit
import Foundation
import os

nonisolated enum MessageAlertCards {
    static let tool = "notify_message"
    static let slackTool = "slack_notification"
    static let tools: Set<String> = [tool, slackTool]
    /// Keep alert tool arguments whole up to 64 KB (matches `AskCards.maxArgsBytes`).
    static let maxArgsBytes = 64_000
    static let maxAttachments = 4
    static let maxReactions = 6
    static let maxThread = 30
    static let maxPlainTextChars = 2400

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
        /// Source app ("Slack", "Gmail", "Messages", "Linear", …).
        var app: String
        /// Optional workspace / organization name ("Acme").
        var workspace: String = ""
        /// Who sent the message ("Dana Reyes").
        var from: String = ""
        /// Channel or conversation place ("#launch", "DM", "#eng · thread").
        var place: String = ""
        /// Human timestamp ("11:03 AM", "2m ago").
        var when: String = ""
        /// Optional short badge pill ("DM", "Mention", "Thread", "Urgent").
        var badge: String = ""
        /// Optional short headline or subject above the body.
        var title: String = ""
        /// The notification's message text.
        var body: String
        var attachments: [Attachment] = []
        var reactions: [Reaction] = []
        var thread: [DraftCards.Message] = []
        var link: Link? = nil
        var replyTo: ReplyTo? = nil
        var suggestedReply: String = ""

        var isSlack: Bool {
            if app.lowercased().contains("slack") { return true }
            if let host = link?.url.host?.lowercased() {
                return host == "slack.com" || host.hasSuffix(".slack.com")
            }
            return false
        }

        /// Who/where a quick reply targets, for the composer banner and wire message.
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
            }
            if parts.isEmpty { return targetApp.isEmpty ? "message" : targetApp }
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

    /// Plain-text extraction result: optional bot prose before/after the notification plus the rich `Alert`.
    struct ExtractedPlainText: Hashable, Sendable {
        var before: String
        var alert: Alert
        var after: String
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
        let defaultApp = call.name == slackTool ? "Slack" : ""
        let parsed = ChatJSON.parse(string: text)?.object.flatMap { parse($0, defaultApp: defaultApp) }
        parseCache.withLock { cache in
            if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
            cache[cacheKey] = parsed
        }
        return parsed
    }

    static func parse(_ o: [String: JSONValue], defaultApp: String = "") -> Alert? {
        let body = firstTrimmed(o, ["body", "text", "quote", "message", "content"])
        let title = line(firstValue(o, ["title", "subject", "headline", "summary"]), 140)
        guard !body.isEmpty || !title.isEmpty else { return nil }

        let link = parseLink(o, fallbackApp: defaultApp)
        var rawApp = line(firstValue(o, ["app", "platform", "source"]), 40)
        if rawApp.isEmpty {
            if let host = link?.url.host?.lowercased(), host == "slack.com" || host.hasSuffix(".slack.com") {
                rawApp = "Slack"
            } else if !defaultApp.isEmpty {
                rawApp = defaultApp
            } else {
                rawApp = "Slack"
            }
        }
        let splitApp = DraftCards.split(app: rawApp)
        let app = splitApp.name.isEmpty ? rawApp : splitApp.name
        var workspace = line(firstValue(o, ["workspace", "team", "via", "org"]), 60)
        if workspace.isEmpty { workspace = line(.string(splitApp.via), 60) }
        if workspace.isEmpty, let url = link?.url { workspace = slackWorkspace(from: url) ?? "" }

        let from = line(firstValue(o, ["from", "sender", "author", "user", "person"]), 100)
        let place = line(firstValue(o, ["where", "channel", "place", "room", "conversation"]), 100)
        let when = line(firstValue(o, ["when", "time", "timestamp", "sent", "date"]), 60)
        var badge = line(firstValue(o, ["badge", "kind", "tag", "event", "type"]), 24)
        if badge.isEmpty, o["urgent"]?.bool == true { badge = "Urgent" }
        if badge.isEmpty, o["mention"]?.bool == true { badge = "Mention" }

        let effectiveBody = body.isEmpty ? title : body
        let effectiveTitle = body.isEmpty ? "" : title

        let alertId = id(app: app, from: from, place: place, body: effectiveBody)
        var alert = Alert(
            id: alertId,
            app: app,
            workspace: workspace,
            from: from,
            place: place,
            when: when,
            badge: normalizeBadge(badge),
            title: effectiveTitle,
            body: cleanSlackMrkdwn(effectiveBody)
        )
        alert.attachments = parseAttachments(o["attachments"])
        alert.reactions = parseReactions(o["reactions"])
        alert.thread = DraftCards.thread(o["thread"])
        if let link {
            alert.link = Link(title: link.title.isEmpty ? defaultLinkTitle(app) : link.title, url: link.url)
        }
        alert.replyTo = parseReplyTo(o["reply_to"], fallback: alert)
        alert.suggestedReply = trimmed(firstValue(o, ["suggested_reply", "draft", "reply"]))
        return alert
    }

    /// Parses a Hermes `plugin_card` whose directive names an alert card.
    static func parsePluginCard(_ card: PluginCard, text: String) -> Alert? {
        let directive = (card.directiveName ?? "").lowercased()
        let isAlertDirective = directive == tool || directive == slackTool || directive == "message_alert" || directive == "slack_alert"
        let isSlackPlugin = card.pluginId.lowercased().contains("slack") && !card.directiveAttrs.isEmpty
        guard isAlertDirective || isSlackPlugin else { return nil }
        var obj: [String: JSONValue] = [:]
        for (k, v) in card.directiveAttrs { obj[k] = .string(v) }
        if obj["body"] == nil && obj["text"] == nil && obj["message"] == nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            obj["body"] = .string(text)
        }
        return parse(obj, defaultApp: isSlackPlugin ? "Slack" : "")
    }

    // MARK: Plain-Text Slack Notification Extraction

    private static let plainCache = OSAllocatedUnfairLock(initialState: [String: ExtractedPlainText?]())

    /// Detects a plain-text Slack notification in a settled assistant reply or cron delivery and extracts it into a
    /// structured `Alert` plus any genuine bot commentary before/after it. Returns nil for ordinary chat prose.
    static func extractPlainText(_ raw: String) -> ExtractedPlainText? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxPlainTextChars else { return nil }
        let lower = trimmed.lowercased()
        guard lower.contains("slack") else { return nil }
        if let hit = plainCache.withLock({ $0[trimmed] }) { return hit }
        let extracted = extractPlainTextUncached(trimmed)
        plainCache.withLock { cache in
            if cache.count >= 128 { cache.removeAll(keepingCapacity: true) }
            cache[trimmed] = extracted
        }
        return extracted
    }

    private static let slackURLRx = TRx(#"https://(?:[a-z0-9-]+\.)?slack\.com/[^\s<>)\]"']+"#, [.caseInsensitive])
    private static let markdownLinkRx = TRx(#"\[([^\]\n]{1,80})\]\((https://(?:[a-z0-9-]+\.)?slack\.com/[^\s)]+)\)"#, [.caseInsensitive])
    private static let bareLinkLineRx = TRx(#"^\s*(?:link|permalink|open(?:\s+in\s+slack)?|url)\s*:\s*(https://\S+)\s*$"#, [.caseInsensitive])

    /// Replies that talk *about* Slack actions/checks rather than forwarding an incoming Slack message.
    private static let nonAlertLeadRx = TRx(
        #"^(?:(?:i['’]?ve |i )?(?:sent|posted|replied|messaged|drafted|checked|searched|looked|found no|didn['’]t find|could(?:n['’]t| not)|will |can )|sent (?:it|that|your|the)|posted (?:it|that|to)|no new slack|nothing new (?:in|on) slack|all caught up|your (?:revised |updated )?slack draft|here(?:'s| is) how to|to set up slack)"#,
        [.caseInsensitive]
    )

    /// Explicit Slack notification header patterns.
    private static let explicitHeaderPatterns: [TRx] = [
        // "💬 **New Slack message** from Dana Reyes in #launch (11:03 AM)"
        // "New Slack DM from Dana Reyes:" / "🔔 Slack mention from Alex in #eng"
        TRx(#"^(?:new\s+)?slack\s+(?:message|dm|direct\s+message|mention|notification|alert|thread\s+reply|reply|ping)\b"#, [.caseInsensitive]),
        // "[Slack] Dana Reyes in #launch: ..." / "[Slack DM] Dana Reyes: ..."
        TRx(#"^\[slack(?:\s+(?:dm|direct\s+message|mention|notification|alert|message|thread|reply))?\]"#, [.caseInsensitive]),
        // "Slack · Dana Reyes · #launch · 11:03 AM" / "Slack — Dana Reyes in #launch"
        TRx(#"^slack\s*[·|•—–-]\s*\S"#, [.caseInsensitive]),
        // "Dana Reyes sent you a Slack message in #launch:" / "Dana Reyes mentioned you in #launch on Slack:" / "Dana Reyes DM'd you on Slack:"
        TRx(#"^[A-Za-z0-9][^\n:]{0,50}?\s+(?:sent(?:\s+you)?\s+a\s+slack\s+(?:message|dm|direct\s+message)|(?:dm['’]?d|messaged|pinged|mentioned)\s+you\s+(?:(?:in\s+#[^\s,;:]+\s+)?on\s+slack|on\s+slack(?:\s+in\s+#[^\s,;:]+)?))\b"#, [.caseInsensitive]),
    ]

    /// Brief 1-line intro sentences bots often prepend before a Slack notification block.
    private static let introLeadRx = TRx(
        #"^(?:heads?\s+up|fyi|just\s+in|update|alert|ping|you\s+(?:got|have)\s+(?:a\s+)?(?:new\s+)?slack|new\s+alert|while\s+you\s+were\s+away)\b"#,
        [.caseInsensitive]
    )

    private static let kvFieldRx = TRx(
        #"^\s*(?:[-*•]\s*)?(?:\*\*)?(app|platform|source|workspace|team|from|sender|author|channel|in|where|room|time|when|timestamp|at|subject|title|message|text|body|attachment|file|link|url|permalink)(?:\*\*)?\s*:\s*(.+)$"#,
        [.caseInsensitive]
    )

    private static let channelTokenRx = TRx(#"(?:^|\s)(#[a-z0-9][a-z0-9._-]{0,60})\b"#, [.caseInsensitive])
    private static let parenTimeRx = TRx(#"\(([^()\n]{2,32})\)\s*:?\s*$"#)
    private static let timeValueRx = TRx(
        #"^(?:\d{1,2}:\d{2}(?:\s*[ap]m)?(?:\s+[A-Z]{2,4})?|\d+\s*(?:s|sec|secs|m|min|mins|h|hr|hrs)\s+ago|just\s+now|today(?:\s+at\s+\d{1,2}:\d{2}(?:\s*[ap]m)?)?|yesterday(?:\s+at\s+\d{1,2}:\d{2}(?:\s*[ap]m)?)?)$"#,
        [.caseInsensitive]
    )

    private static func extractPlainTextUncached(_ text: String) -> ExtractedPlainText? {
        // Never convert code fences, markdown tables, or HTML page previews.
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

        // Find where the Slack notification block begins (line 0, or after 1–2 short intro lines).
        var headerIndex: Int?
        for idx in 0..<min(rawLines.count, 4) {
            let line = rawLines[idx].trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let clean = cleanHeaderCandidate(line)
            if explicitHeaderPatterns.contains(where: { $0.test(clean) }) {
                headerIndex = idx
                break
            }
            // If we already passed a non-empty line that is not a brief intro, stop looking for a header later in an essay.
            if idx == 0, !introLeadRx.test(clean), line.count > 120 { break }
        }

        // Fallback: structured key-value Slack block or Slack permalink + blockquote + sender/channel.
        let slackLink = firstSlackLink(in: text)
        let hasKVBlock = countKVLines(rawLines) >= 2
        let hasQuote = rawLines.contains { $0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }
            || hasWrappedQuote(text)

        if headerIndex == nil {
            if hasKVBlock && (slackLink != nil || rawLines.prefix(6).contains { $0.lowercased().contains("slack") }) {
                headerIndex = rawLines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            } else if slackLink != nil && hasQuote {
                // Only promote permalink + quote if it reads like a notification/message report, not a generic reference.
                let firstNonEmpty = rawLines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                if let idx = firstNonEmpty, looksLikeSenderOrChannelLine(cleanHeaderCandidate(rawLines[idx])) {
                    headerIndex = idx
                }
            }
        }

        guard let startIdx = headerIndex else { return nil }

        let beforeLines = rawLines[..<startIdx]
        let before = beforeLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !before.isEmpty && nonAlertLeadRx.test(cleanHeaderCandidate(before)) { return nil }

        let blockLines = Array(rawLines[startIdx...])
        return parseNotificationBlock(blockLines, before: before, fallbackLink: slackLink)
    }

    private static func parseNotificationBlock(
        _ lines: [String],
        before: String,
        fallbackLink: Link?
    ) -> ExtractedPlainText? {
        var workspace = ""
        var from = ""
        var place = ""
        var when = ""
        var badge = ""
        var title = ""
        var attachments: [Attachment] = []
        var link = fallbackLink
        var bodyLines: [String] = []
        var inlineBody = ""

        var idx = 0
        if let first = lines.first {
            let parsedHeader = parseHeaderLine(first)
            if !parsedHeader.from.isEmpty { from = parsedHeader.from }
            if !parsedHeader.place.isEmpty { place = parsedHeader.place }
            if !parsedHeader.when.isEmpty { when = parsedHeader.when }
            if !parsedHeader.badge.isEmpty { badge = parsedHeader.badge }
            if !parsedHeader.workspace.isEmpty { workspace = parsedHeader.workspace }
            if !parsedHeader.inlineBody.isEmpty { inlineBody = parsedHeader.inlineBody }
            if parsedHeader.consumedHeader { idx = 1 }
        }

        // Consume optional key-value metadata lines immediately following the header.
        var inBody = false
        while idx < lines.count {
            let raw = lines[idx]
            let trimmedLine = raw.trimmingCharacters(in: .whitespaces)
            if trimmedLine.isEmpty {
                if inBody { bodyLines.append("") }
                idx += 1
                continue
            }

            // Markdown link alone on a line: [Open in Slack](https://...slack.com/...)
            if let ml = standaloneSlackMarkdownLink(trimmedLine) {
                if link == nil || !ml.title.isEmpty { link = ml }
                idx += 1
                continue
            }
            // Bare Slack URL alone on a line (or "Link: https://...slack.com/...")
            if let bl = standaloneSlackBareLink(trimmedLine) {
                if link == nil { link = bl }
                idx += 1
                continue
            }

            if !inBody, let g = kvFieldRx.groups(trimmedLine), let key = g[1]?.lowercased(), let val = g[2] {
                let value = stripMarkdownInline(val).trimmingCharacters(in: .whitespacesAndNewlines)
                switch key {
                case "app", "platform", "source":
                    let parts = DraftCards.split(app: value)
                    if workspace.isEmpty && !parts.via.isEmpty { workspace = parts.via }
                case "workspace", "team":
                    if workspace.isEmpty { workspace = value }
                case "from", "sender", "author":
                    if from.isEmpty { from = cleanPerson(value) }
                case "channel", "in", "where", "room":
                    if place.isEmpty { place = cleanPlace(value) }
                case "time", "when", "timestamp", "at":
                    if when.isEmpty { when = value }
                case "subject", "title":
                    if title.isEmpty { title = value }
                case "attachment", "file":
                    if !value.isEmpty { attachments.append(Attachment(name: String(value.prefix(80)), note: "")) }
                case "link", "url", "permalink":
                    if let extracted = firstSlackLink(in: val) ?? firstHTTPSLink(in: val) { link = extracted }
                case "message", "text", "body":
                    if !val.trimmingCharacters(in: .whitespaces).isEmpty {
                        bodyLines.append(val.trimmingCharacters(in: .whitespaces))
                        inBody = true
                    }
                default:
                    break
                }
                idx += 1
                continue
            }

            inBody = true
            bodyLines.append(raw)
            idx += 1
        }

        // Remove leading/trailing blank lines from bodyLines and strip blockquote `>` prefixes if quoted.
        while bodyLines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { bodyLines.removeFirst() }
        while bodyLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { bodyLines.removeLast() }

        // If the body starts with a blockquote section followed by unquoted bot commentary after a blank line,
        // keep the unquoted commentary as `after` so the bot's own words aren't swallowed into the Slack quote.
        var after = ""
        if let split = splitQuoteAndTrailingNote(bodyLines) {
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

        // Strip inline trailing Slack markdown link if it's at the very end of the body.
        if let stripped = stripTrailingSlackLink(from: body) {
            if link == nil { link = stripped.link }
            body = stripped.body
        }

        body = unwrapOuterQuotes(body)
        body = cleanSlackMrkdwn(body).trimmingCharacters(in: .whitespacesAndNewlines)

        // Must have a meaningful message body and at least one Slack identity cue (sender, channel, badge, or Slack link).
        guard !body.isEmpty,
              (!from.isEmpty || !place.isEmpty || !badge.isEmpty || link != nil) else { return nil }

        if workspace.isEmpty, let url = link?.url { workspace = slackWorkspace(from: url) ?? "" }
        if badge.isEmpty {
            let pLower = place.lowercased()
            if pLower == "dm" || pLower == "direct message" { badge = "DM" }
            else if pLower.contains("thread") { badge = "Thread" }
        }

        let alertId = id(app: "Slack", from: from, place: place, body: body)
        var alert = Alert(
            id: alertId,
            app: "Slack",
            workspace: String(workspace.prefix(60)),
            from: String(from.prefix(100)),
            place: String(place.prefix(100)),
            when: String(when.prefix(60)),
            badge: normalizeBadge(badge),
            title: String(title.prefix(140)),
            body: body,
            attachments: Array(attachments.prefix(maxAttachments)),
            reactions: [],
            thread: [],
            link: link.map { Link(title: $0.title.isEmpty ? "Open in Slack" : $0.title, url: $0.url) }
        )
        alert.replyTo = ReplyTo(app: "Slack", to: alert.from, place: alert.place)

        let cleanBefore = isReadyBoilerplate(before) ? "" : before
        let cleanAfter = isReadyBoilerplate(after) ? "" : after
        return ExtractedPlainText(before: cleanBefore, alert: alert, after: cleanAfter)
    }

    private struct ParsedHeader {
        var from = ""
        var place = ""
        var when = ""
        var badge = ""
        var workspace = ""
        var inlineBody = ""
        var consumedHeader = false
    }

    private static let bracketHeaderRx = TRx(#"^\[slack(?:\s+(dm|direct\s+message|mention|notification|alert|message|thread|reply))?\]\s*(.*)$"#, [.caseInsensitive])
    private static let dotHeaderRx = TRx(#"^slack\s*[·|•]\s*(.+)$"#, [.caseInsensitive])
    private static let dashHeaderRx = TRx(#"^slack\s*[—–-]\s*(.+)$"#, [.caseInsensitive])
    private static let namedHeaderRx = TRx(
        #"^(?:new\s+)?slack\s+(dm|direct\s+message|mention|thread\s+reply|reply|notification|alert|message|ping)\b(.*)$"#,
        [.caseInsensitive]
    )
    private static let personActionHeaderRx = TRx(
        #"^([A-Za-z0-9][^\n:]{0,50}?)\s+(sent(?:\s+you)?\s+a\s+slack\s+(?:message|dm|direct\s+message)|(?:dm['’]?d|messaged|pinged|mentioned)\s+you\s+(?:in\s+(#[^\s,;:]+)\s+)?on\s+slack)\b(.*)$"#,
        [.caseInsensitive]
    )

    private static func parseHeaderLine(_ raw: String) -> ParsedHeader {
        var out = ParsedHeader()
        let cleaned = cleanHeaderCandidate(raw)
        guard !cleaned.isEmpty else { return out }

        // 1. "[Slack] Dana Reyes in #launch: message" or "[Slack DM] Dana Reyes: message"
        if let g = bracketHeaderRx.groups(cleaned) {
            out.consumedHeader = true
            if let kind = g[1] { out.badge = badgeFromKind(kind) }
            let rest = (g[2] ?? "").trimmingCharacters(in: .whitespaces)
            parseHeaderTail(rest, into: &out, allowColonBody: true)
            if out.badge == "DM" && out.place.isEmpty { out.place = "DM" }
            return out
        }

        // 2. "Slack · Dana Reyes · #launch · 11:03 AM"
        if let g = dotHeaderRx.groups(cleaned), let rest = g[1] {
            out.consumedHeader = true
            let segments = rest.components(separatedBy: CharacterSet(charactersIn: "·|•"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for seg in segments {
                let cleanSeg = seg.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
                let lower = cleanSeg.lowercased()
                if timeValueRx.test(cleanSeg) {
                    if out.when.isEmpty { out.when = cleanSeg }
                } else if cleanSeg.hasPrefix("#") || lower == "dm" || lower == "direct message" || lower.contains("thread") {
                    if out.place.isEmpty { out.place = cleanPlace(cleanSeg) }
                    if lower == "dm" || lower == "direct message" { out.badge = "DM" }
                } else if ["mention", "urgent", "thread", "alert"].contains(lower) {
                    if out.badge.isEmpty { out.badge = normalizeBadge(cleanSeg) }
                } else if out.from.isEmpty {
                    out.from = cleanPerson(cleanSeg)
                } else if out.workspace.isEmpty {
                    out.workspace = cleanSeg
                }
            }
            return out
        }

        // 2b. "Slack — Dana Reyes in #launch (11:03 AM): ..."
        if let g = dashHeaderRx.groups(cleaned), let rest = g[1] {
            out.consumedHeader = true
            parseHeaderTail(rest, into: &out, allowColonBody: true)
            return out
        }

        // 3. "New Slack DM from Dana Reyes in #launch (11:03 AM): ..."
        if let g = namedHeaderRx.groups(cleaned), let kind = g[1] {
            out.consumedHeader = true
            out.badge = badgeFromKind(kind)
            var rest = (g[2] ?? "").trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("—") || rest.hasPrefix("–") || rest.hasPrefix("-") {
                rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            parseHeaderTail(rest, into: &out, allowColonBody: true)
            if out.badge == "DM" && out.place.isEmpty { out.place = "DM" }
            return out
        }

        // 3b. "Dana Reyes mentioned you in #launch on Slack:" / "Dana Reyes DM'd you on Slack:"
        if let g = personActionHeaderRx.groups(cleaned), let person = g[1], let verb = g[2] {
            out.consumedHeader = true
            out.from = cleanPerson(person)
            let vLower = verb.lowercased()
            if vLower.contains("dm") || vLower.contains("direct message") {
                out.badge = "DM"
                out.place = "DM"
            } else if vLower.contains("mentioned") || vLower.contains("pinged") {
                out.badge = "Mention"
            }
            if let ch = g[3], !ch.isEmpty { out.place = cleanPlace(ch) }
            let rest = (g[4] ?? "").trimmingCharacters(in: .whitespaces)
            parseHeaderTail(rest, into: &out, allowColonBody: true)
            return out
        }

        // 4. Plain sender/channel header line before a Slack permalink + quote: "Dana Reyes in #launch (11:03 AM):"
        if looksLikeSenderOrChannelLine(cleaned) {
            out.consumedHeader = true
            parseHeaderTail(cleaned, into: &out, allowColonBody: true)
        }
        return out
    }

    private static func parseHeaderTail(_ raw: String, into out: inout ParsedHeader, allowColonBody: Bool) {
        var meta = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !meta.isEmpty else { return }

        // Split inline body after ": " if present (and not part of a clock time like "11:03 AM").
        if allowColonBody, let colonSplit = splitMetadataColon(meta) {
            meta = colonSplit.meta
            out.inlineBody = colonSplit.body
        }
        if meta.hasSuffix(":") { meta = String(meta.dropLast()).trimmingCharacters(in: .whitespaces) }

        // Trailing "(11:03 AM)" or "(#launch)" or "(Acme workspace)"
        if let g = parenTimeRx.groups(meta), let whole = g[0], let inside = g[1] {
            let trimmedInside = inside.trimmingCharacters(in: .whitespaces)
            let lower = trimmedInside.lowercased()
            if timeValueRx.test(trimmedInside) {
                out.when = trimmedInside
                meta = String(meta.dropLast(whole.count)).trimmingCharacters(in: .whitespaces)
            } else if trimmedInside.hasPrefix("#") || lower == "dm" || lower == "direct message" {
                if out.place.isEmpty { out.place = cleanPlace(trimmedInside) }
                meta = String(meta.dropLast(whole.count)).trimmingCharacters(in: .whitespaces)
            } else if lower.hasSuffix("workspace") {
                if out.workspace.isEmpty {
                    out.workspace = trimmedInside.replacingOccurrences(of: #"\s+workspace$"#, with: "", options: [.regularExpression, .caseInsensitive])
                }
                meta = String(meta.dropLast(whole.count)).trimmingCharacters(in: .whitespaces)
            }
        }

        // Extract `in <#channel|DM>` and `from <person>` in either order.
        let fromInRx = TRx(#"^(?:from\s+)?(.+?)\s+in\s+(#[^\s,;()]+|DM|direct\s+message)(?:\s+(.+))?$"#, [.caseInsensitive])
        let inFromRx = TRx(#"^(?:in\s+)?(#[^\s,;()]+|DM|direct\s+message)\s+(?:from|by)\s+(.+)$"#, [.caseInsensitive])
        let fromOnlyRx = TRx(#"^from\s+(.+)$"#, [.caseInsensitive])
        let inOnlyRx = TRx(#"^in\s+(#[^\s,;()]+|DM|direct\s+message)$"#, [.caseInsensitive])

        if let g = fromInRx.groups(meta), let person = g[1], let channel = g[2] {
            if out.from.isEmpty { out.from = cleanPerson(person) }
            if out.place.isEmpty { out.place = cleanPlace(channel) }
            if let extra = g[3]?.trimmingCharacters(in: .whitespaces), !extra.isEmpty, timeValueRx.test(extra), out.when.isEmpty {
                out.when = extra
            }
        } else if let g = inFromRx.groups(meta), let channel = g[1], let person = g[2] {
            if out.place.isEmpty { out.place = cleanPlace(channel) }
            if out.from.isEmpty { out.from = cleanPerson(person) }
        } else if let g = fromOnlyRx.groups(meta), let person = g[1] {
            if out.from.isEmpty { out.from = cleanPerson(person) }
        } else if let g = inOnlyRx.groups(meta), let channel = g[1] {
            if out.place.isEmpty { out.place = cleanPlace(channel) }
        } else if meta.hasPrefix("#") {
            if out.place.isEmpty { out.place = cleanPlace(meta) }
        } else if !meta.isEmpty {
            // Check if a channel token sits inside meta.
            if let ch = channelTokenRx.groups(" " + meta)?[1], out.place.isEmpty {
                out.place = cleanPlace(ch)
                let without = meta.replacingOccurrences(of: ch, with: "").trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·-–—()")))
                if !without.isEmpty && out.from.isEmpty { out.from = cleanPerson(without) }
            } else if out.from.isEmpty && meta.count <= 60 {
                out.from = cleanPerson(meta)
            }
        }
    }

    /// Splits `"Dana Reyes in #launch: We're ready"` at the `: ` separator without breaking `"11:03 AM"`.
    private static func splitMetadataColon(_ text: String) -> (meta: String, body: String)? {
        var search = text.startIndex
        while let colon = text[search...].firstIndex(of: ":") {
            let next = text.index(after: colon)
            if next < text.endIndex, text[next] == " " {
                // Ensure it's not a URL scheme (`https:`) or clock digit (`11:03`).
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

    private static func looksLikeSenderOrChannelLine(_ cleaned: String) -> Bool {
        guard cleaned.count <= 120 else { return false }
        let lower = cleaned.lowercased()
        return lower.contains(" in #") || lower.contains(" from ") || lower.contains("dm from ")
            || lower.contains("slack") || channelTokenRx.test(" " + cleaned)
    }

    private static func countKVLines(_ lines: [String]) -> Int {
        lines.prefix(8).filter { kvFieldRx.test($0.trimmingCharacters(in: .whitespaces)) }.count
    }

    private static func hasWrappedQuote(_ text: String) -> Bool {
        text.range(of: #"[“"][^”"\n]{8,}[”"]"#, options: .regularExpression) != nil
    }

    /// Splits a leading blockquote block (`> ...`) from trailing unquoted bot commentary separated by a blank line.
    private static func splitQuoteAndTrailingNote(_ lines: [String]) -> (quoteLines: [String], after: String)? {
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix(">") else { return nil }
        var endOfQuote = 0
        while endOfQuote < lines.count {
            let t = lines[endOfQuote].trimmingCharacters(in: .whitespaces)
            if t.hasPrefix(">") { endOfQuote += 1; continue }
            if t.isEmpty {
                // Look ahead: if another `>` line follows, the blank line is inside the quote.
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

    private static func firstSlackLink(in text: String) -> Link? {
        if let g = markdownLinkRx.groups(text), let label = g[1], let rawURL = g[2],
           let url = https(rawURL) {
            return Link(title: label.trimmingCharacters(in: .whitespaces), url: url)
        }
        if let rawURL = slackURLRx.groups(text)?[0] {
            let clean = trimTrailingURLPunctuation(rawURL)
            if let url = https(clean) { return Link(title: "Open in Slack", url: url) }
        }
        return nil
    }

    private static func firstHTTPSLink(in text: String) -> Link? {
        let rx = TRx(#"https://[^\s<>)\]"']+"#, [.caseInsensitive])
        guard let rawURL = rx.groups(text)?[0], let url = https(trimTrailingURLPunctuation(rawURL)) else { return nil }
        return Link(title: "Open in Slack", url: url)
    }

    private static func standaloneSlackMarkdownLink(_ line: String) -> Link? {
        let trimmed = cleanHeaderCandidate(line)
        guard let g = markdownLinkRx.groups(trimmed), let whole = g[0], whole == trimmed,
              let label = g[1], let rawURL = g[2], let url = https(rawURL) else { return nil }
        return Link(title: label.trimmingCharacters(in: .whitespaces), url: url)
    }

    private static func standaloneSlackBareLink(_ line: String) -> Link? {
        if let g = bareLinkLineRx.groups(line), let rawURL = g[1], let url = https(trimTrailingURLPunctuation(rawURL)) {
            return Link(title: "Open in Slack", url: url)
        }
        let cleaned = stripLeadingDecor(line).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        if let url = https(cleaned), let host = url.host?.lowercased(), host == "slack.com" || host.hasSuffix(".slack.com") {
            return Link(title: "Open in Slack", url: url)
        }
        return nil
    }

    private static func stripTrailingSlackLink(from body: String) -> (body: String, link: Link)? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = markdownLinkRx.firstRange(trimmed), range.upperBound == trimmed.endIndex,
           let g = markdownLinkRx.groups(String(trimmed[range])), let label = g[1], let rawURL = g[2],
           let url = https(rawURL) {
            let rest = trimmed[..<range.lowerBound].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·—–-")))
            return (rest, Link(title: label.trimmingCharacters(in: .whitespaces), url: url))
        }
        if let range = slackURLRx.firstRange(trimmed), range.upperBound == trimmed.endIndex {
            let rawURL = trimTrailingURLPunctuation(String(trimmed[range]))
            if let url = https(rawURL) {
                let rest = trimmed[..<range.lowerBound].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "·—–-")))
                return (rest, Link(title: "Open in Slack", url: url))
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
        // Strip markdown heading hashes (`### `) but NEVER a Slack channel (`#launch`).
        if let range = s.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
            s = String(s[range.upperBound...])
        }
        // Strip leading decorative notification emojis / bullets.
        let leadingIcons: Set<Character> = ["💬", "🔔", "📩", "📨", "⚡", "🚨", "📢", "🟣", "💼", "📣", "🆕", "📌",
                                            "⚠️", "⚠", "✉️", "✉", "🔴", "🟠", "🟢", "🔵", "#️⃣", "•", "-"]
        while let first = s.first, leadingIcons.contains(first) || first.isWhitespace {
            // Keep `-` only if not followed by space.
            if first == "-", s.dropFirst().first != " " { break }
            s.removeFirst()
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips heading hashes, decorative emojis, and inline bold/code markers in any order (`💬 **New Slack…**` or `**💬 New Slack…**`).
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

    private static func badgeFromKind(_ kind: String) -> String {
        switch kind.lowercased().trimmingCharacters(in: .whitespaces) {
        case "dm", "direct message": "DM"
        case "mention", "ping": "Mention"
        case "thread", "thread reply": "Thread"
        case "alert", "urgent": "Alert"
        default: ""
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
        case "alert": return "Alert"
        default: return t.prefix(1).uppercased() + t.dropFirst()
        }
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

    static func id(app: String, from: String, place: String, body: String) -> String {
        let joined = [app, from, place, body].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n")
        return "n-" + SHA256.hash(data: Data(joined.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    static func rowId(messageId: String, suffix: String) -> String { "\(messageId)|alert\(suffix)" }

    static func defaultLinkTitle(_ app: String) -> String { app.isEmpty ? "Open" : "Open in \(app)" }

    /// Header detail beside the app name: e.g. `"#launch"` or `"Acme · #launch"`.
    static func headerDetail(_ alert: Alert) -> String {
        let parts = [alert.workspace, alert.place].filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }

    /// 1–2 uppercase initials for the sender avatar circle ("Dana Reyes" -> "DR", "otto" -> "O").
    static func initials(for name: String) -> String {
        let words = name.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "_" || $0 == "-" })
            .map { $0.filter { $0.isLetter || $0.isNumber } }
            .filter { !$0.isEmpty }
        guard let first = words.first, let c1 = first.first else { return "" }
        if words.count >= 2, let c2 = words.last?.first { return (String(c1) + String(c2)).uppercased() }
        return String(c1).uppercased()
    }

    /// Thread disclosure button title.
    static func threadTitle(_ alert: Alert) -> String {
        alert.thread.count == 1 ? "Show Earlier Message" : "Show Thread (\(alert.thread.count))"
    }

    private static let readyBoilerplate = TRx(
        #"^(?:(?:here(?:'s| is)|i(?:'ve| have)?\s+(?:shown|posted|shared|surfaced))\s+(?:the|a|your)\s+(?:new\s+)?(?:slack|message|channel|dm)?\s*(?:notification|alert|message)(?:\s+(?:above|below))?[.!]?|new\s+slack\s+(?:notification|alert|message)[.!]?)$"#
    )

    static func isReadyBoilerplate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 100, !trimmed.contains(where: \.isNewline),
              !trimmed.contains("http://"), !trimmed.contains("https://"), !trimmed.contains("`") else { return false }
        let collapsed = trimmed.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return readyBoilerplate.groups(collapsed) != nil
    }

    // MARK: Quick Reply Wire Codec & Transcript State

    static let markLead = "[Hermes HQ alert "
    private static let markRx = TRx(#"^\s*\[Hermes HQ alert (n-[0-9a-f]{8}): reply\]"#)
    private static let contextFooterLead = "(Replying to "

    /// Message sent into the chat when the user submits a quick reply from an alert card.
    static func replyMessage(_ alert: Alert, text: String) -> String {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = (alert.replyTo?.app.isEmpty == false ? alert.replyTo!.app : alert.app)
        let dest = alert.replyDestination
        let context: String
        if dest.lowercased() == appName.lowercased() {
            context = "\(contextFooterLead)\(appName) message — draft or send this reply.)"
        } else {
            context = "\(contextFooterLead)\(dest) on \(appName) — draft or send this reply.)"
        }
        return ["\(markLead)\(alert.id): reply]", words, context].joined(separator: "\n")
    }

    /// Parses `(alertId, replyText)` from a user reply message; nil for ordinary messages.
    static func reply(in text: String) -> (id: String, text: String)? {
        guard text.drop(while: \.isWhitespace).hasPrefix(markLead),
              let g = markRx.groups(text), let id = g[1] else { return nil }
        let rawLines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard rawLines.count > 1 else { return (id, "") }
        var bodyLines = Array(rawLines.dropFirst())
        if let last = bodyLines.last?.trimmingCharacters(in: .whitespaces),
           last.hasPrefix(contextFooterLead), last.hasSuffix(")") {
            bodyLines.removeLast()
        }
        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (id, body)
    }

    /// Clean user bubble wording for an alert quick reply (hides the bracketed wire header & context footer).
    static func bubbleWords(_ text: String) -> String? {
        guard let found = reply(in: text) else { return nil }
        return found.text.isEmpty ? "Replied" : found.text
    }

    /// Every alert present in `message` as `(rowId, alert)` pairs (tool calls first, then plain-text/cron/pluginCard).
    static func alerts(in message: ChatMessage) -> [(rowId: String, alert: Alert)] {
        if message.role == .system, let card = message.pluginCard {
            let text = message.parts.compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined(separator: "\n")
            if let alert = parsePluginCard(card, text: text) {
                return [(rowId(messageId: message.id, suffix: "pcard"), alert)]
            }
            return []
        }
        if message.role == .user, message.sender != nil, message.job != nil {
            let text = message.parts.compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined(separator: "\n")
            if let extracted = extractPlainText(text) {
                return [(rowId(messageId: message.id, suffix: "cron"), extracted.alert)]
            }
            return []
        }
        guard message.role == .assistant else { return [] }
        var out: [(String, Alert)] = []
        var hasSpecialCard = false
        for part in message.parts {
            guard case .tool(let call) = part else { continue }
            if tools.contains(call.name), let alert = parse(call) {
                out.append((rowId(messageId: message.id, suffix: call.id), alert))
                hasSpecialCard = true
            } else if call.name == DraftCards.tool || call.name == AskCards.tool || call.name == ProactiveDeckCards.tool
                        || ShoppingCards.tools.contains(call.name) || TravelCards.tools.contains(call.name) {
                hasSpecialCard = true
            }
        }
        if !hasSpecialCard, !message.isStreaming {
            for (i, part) in message.parts.enumerated() {
                guard case .text(let raw) = part, let extracted = extractPlainText(raw) else { continue }
                out.append((rowId(messageId: message.id, suffix: "t\(i)"), extracted.alert))
            }
        }
        return out
    }

    /// Positional map of `rowId` -> latest quick reply + delivery state, preventing duplicate alerts from colliding.
    static func repliesByRow(_ messages: [ChatMessage], queued: [String] = []) -> [String: RowReply] {
        var latestRowByAlertId: [String: String] = [:]
        var out: [String: RowReply] = [:]
        for message in messages {
            for pair in alerts(in: message) {
                latestRowByAlertId[pair.alert.id] = pair.rowId
            }
            guard message.role == .user else { continue }
            let delivery: DeliveryState = message.error != nil ? .failed : (message.isPending ? .sending : .sent)
            for part in message.parts {
                guard case .text(let text) = part, let found = reply(in: text),
                      let targetRowId = latestRowByAlertId[found.id] else { continue }
                out[targetRowId] = RowReply(text: found.text, delivery: delivery)
            }
        }
        for text in queued {
            if let found = reply(in: text), let targetRowId = latestRowByAlertId[found.id] {
                out[targetRowId] = RowReply(text: found.text, delivery: .queued)
            }
        }
        return out
    }

    /// Lookback for `ChatRowModel.rebuildNewest`: when `messages[from...]` adds a reply to an alert, reach back to
    /// the alert message at or after `floor` so its card updates live to show the replied status.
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
        if let urlStr = firstTrimmed(o, ["url", "permalink", "link"]).nilIfEmpty, let url = https(urlStr) {
            let title = line(o["link_title"], 60)
            return Link(title: title.isEmpty ? defaultLinkTitle(fallbackApp) : title, url: url)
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
