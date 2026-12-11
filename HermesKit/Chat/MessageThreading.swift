import Foundation

// [openclaw-chat] Where a message came from and which message a reply answers (owner, 2026-12-08). The OpenClaw web
// chat prints "Replying to" on every reply and names every message's sender; HQ carries both only when they help:
//
// - The source line ("Ivy · via Telegram") stands under a message that came in from another channel. A message typed
//   in this app (or the gateway's own web chat, which HQ can't tell from itself) gets no line.
// - "Replying to" stands over a reply only when the message it answers is not the one right above it.
//
// Only an OpenClaw gateway's history sets these fields (`OpenClawTranslation.historyPage`), so a Hermes gateway's chat
// draws exactly as before. The rules themselves are plain functions over the messages, tested without a gateway.

/// Where a message came from, when that is not this app.
nonisolated struct MessageSource: Hashable, Sendable {
    /// Who sent it, as the channel names them ("Ivy"); nil when the gateway gave no name.
    var name: String?
    /// The channel's plain name ("Telegram").
    var channel: String

    /// "Ivy · via Telegram", or "via Telegram" without a name.
    var words: String { name.map { "\($0) · via \(channel)" } ?? "via \(channel)" }
}

/// Which message a reply answers, as the gateway says it.
nonisolated enum MessageReplyRef: Hashable, Sendable {
    /// The message that started the reply's turn (OpenClaw's `[[reply_to_current]]`).
    case current
    /// A message by one of its ids (OpenClaw's `[[reply_to: <id>]]`, or the run both belong to).
    case id(String)
}

nonisolated enum MessageThreading {
    // MARK: Channels

    private static let channels: [String: String] = [
        "telegram": "Telegram", "discord": "Discord", "slack": "Slack", "whatsapp": "WhatsApp", "signal": "Signal",
        "imessage": "iMessage", "bluebubbles": "iMessage", "sms": "SMS", "email": "Email", "matrix": "Matrix",
        "mattermost": "Mattermost", "msteams": "Microsoft Teams", "teams": "Microsoft Teams", "googlechat": "Google Chat",
        "google chat": "Google Chat", "zalo": "Zalo", "line": "LINE", "irc": "IRC", "nostr": "Nostr", "webhook": "Webhook",
        "cli": "CLI", "tui": "TUI", "terminal": "TUI",
    ]

    /// Sources that are this app, the gateway's own web chat, or the gateway talking to itself: no line.
    private static let ownSources: Set<String> = [
        "", "webchat", "web", "webchat-ui", "control-ui", "openclaw-control-ui", "ui", "app", "ios", "macos", "internal",
        "system", "hq", "hermes-hq", "gateway", "api", "rpc", "heartbeat", "cron", "unknown", "none",
    ]

    /// A channel id as the line names it ("telegram" → "Telegram"); nil for this app's own sources and for nothing.
    /// `open`: an id HQ has no name for (a plugin's channel) is named by its own word, capitalised. Only a field that
    /// can hold nothing but a channel is read that way: a provider or a sender's name must be a channel HQ knows.
    static func channelName(_ raw: String?, open: Bool = false) -> String? {
        guard let raw else { return nil }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !ownSources.contains(key) else { return nil }
        if let known = channels[key] { return known }
        guard open, key.count <= 24, key.range(of: #"^[a-z][a-z0-9 _-]*$"#, options: .regularExpression) != nil else { return nil }
        return key.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").capitalized
    }

    // MARK: Reply tags

    private static let replyTag = try? NSRegularExpression(
        pattern: #"[ \t]*\[\[\s*(?:reply_to_current|reply_to\s*:\s*([^\]\n]+?))\s*\]\][ \t]*"#, options: [.caseInsensitive])

    /// A reply's words without OpenClaw's reply tags, and what the tags said: the last id named, else "current".
    /// Text with no tag comes back untouched.
    static func strippingReplyTags(_ text: String) -> (text: String, reply: MessageReplyRef?) {
        guard text.contains("[["), let replyTag else { return (text, nil) }
        let whole = NSRange(text.startIndex..., in: text)
        let matches = replyTag.matches(in: text, range: whole)
        guard !matches.isEmpty else { return (text, nil) }
        var reply: MessageReplyRef = .current
        for m in matches where m.numberOfRanges > 1 {
            if let r = Range(m.range(at: 1), in: text) {
                let id = text[r].trimmingCharacters(in: .whitespaces)
                if !id.isEmpty { reply = .id(id) }
            }
        }
        var out = replyTag.stringByReplacingMatches(in: text, range: whole, withTemplate: " ")
        out = out.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
        out = out.replacingOccurrences(of: #"(?m)^ (?=\S)"#, with: "", options: .regularExpression)
        return (out.trimmingCharacters(in: .whitespacesAndNewlines), reply)
    }

    // MARK: A gateway message's own words for these

    private static func words(_ value: JSONValue?) -> String? {
        guard let s = value?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    /// The channel an OpenClaw history message came in on, by whichever of the gateway's fields carries it.
    static func source(ofOpenClaw msg: [String: JSONValue]) -> MessageSource? {
        let meta = msg["__openclaw"]
        let holders: [JSONValue?] = [msg["provenance"], .object(msg), msg["origin"], msg["sender"], msg["source"], meta,
                                     meta?["origin"], meta?["provenance"]]
        var channel: String?
        search: for holder in holders {
            guard let holder else { continue }
            for key in ["sourceChannel", "originatingChannel"] {
                if let named = channelName(words(holder[key]), open: true) { channel = named; break search }
            }
            for key in ["channel", "provider", "surface", "source"] {
                if let named = channelName(words(holder[key])) { channel = named; break search }
            }
        }
        guard let channel else { return nil }
        let sender = msg["sender"]
        let raw = words(msg["senderLabel"]) ?? words(msg["senderName"]) ?? words(sender?["label"])
            ?? words(sender?["displayName"]) ?? words(sender?["name"]) ?? words(sender)
        let name = raw.map(OpenClawTranslation.tidyPersonName)
        return MessageSource(name: name?.isEmpty == false ? name : nil, channel: channel)
    }

    /// Every id an OpenClaw history message goes by: its own, its channel's, and its run's (a reply names one of them).
    static func ids(ofOpenClaw msg: [String: JSONValue]) -> [String] {
        let meta = msg["__openclaw"]
        var out: [String] = []
        for value in [msg["id"], msg["messageId"], msg["message_id"], meta?["id"], meta?["messageId"],
                      msg["runId"], meta?["runId"]] {
            let id = words(value) ?? value?.int.map { String($0) }
            if let id, !out.contains(id) { out.append(id) }
        }
        return out
    }

    /// What an OpenClaw reply's own fields say it answers (its text's tags are read apart, `strippingReplyTags`): a
    /// reply field first, else the run it belongs to (the message that started that run carries the same id).
    static func reply(ofOpenClaw msg: [String: JSONValue]) -> MessageReplyRef? {
        let meta = msg["__openclaw"]
        let holders: [JSONValue?] = [.object(msg), meta]
        for holder in holders.compactMap({ $0 }) {
            for key in ["replyTarget", "replyTo", "replyToId", "reply_to", "inReplyTo"] {
                guard let value = holder[key] else { continue }
                if let id = words(value) { return id.lowercased() == "current" ? .current : .id(id) }
                if let id = words(value["id"]) ?? words(value["messageId"]) { return .id(id) }
                if words(value["kind"])?.lowercased() == "current" { return .current }
            }
        }
        if let run = words(msg["runId"]) ?? words(meta?["runId"]) { return .id(run) }
        return nil
    }

    // MARK: The rules

    /// How far back a reply's target is looked for.
    static let reach = 400

    /// The message draws words of its own in the chat: yours (not a delivery or a job's report), or a reply with words.
    static func speaks(_ m: ChatMessage) -> Bool {
        switch m.role {
        case .user: return m.sender == nil && m.job == nil
        case .assistant: return !ChatText.trimmed(m.plainText).isEmpty
        case .system: return false
        }
    }

    /// The message right above `index` in the chat: the nearest earlier one that speaks.
    static func above(_ index: Int, in messages: [ChatMessage]) -> Int? {
        guard index > 0, index <= messages.count else { return nil }
        for i in stride(from: index - 1, through: max(0, index - reach), by: -1) where speaks(messages[i]) { return i }
        return nil
    }

    /// The message the reply at `index` answers, when the gateway said so and the chat holds it.
    static func target(of index: Int, in messages: [ChatMessage]) -> Int? {
        guard messages.indices.contains(index), messages[index].role == .assistant, let ref = messages[index].replyTo else { return nil }
        for i in stride(from: index - 1, through: max(0, index - reach), by: -1) {
            let m = messages[i]
            // Only a message of yours (or one that came in for you) is named: a run's id is on its replies too.
            guard m.role == .user, speaks(m) else { continue }
            switch ref {
            case .current: return i
            case .id(let id): if m.externalIds.contains(id) { return i }
            }
        }
        return nil
    }

    /// The message "Replying to" names over the reply at `index`; nil when the reply answers the message right above it
    /// (the line would say nothing new) or names no message the chat holds. A reply right under another reply to the
    /// same message (a run's second message: every message of a run carries its id) goes on from it and gets none.
    static func shownTarget(of index: Int, in messages: [ChatMessage]) -> Int? {
        guard let target = target(of: index, in: messages) else { return nil }
        guard let above = above(index, in: messages) else { return target }
        if target == above { return nil }
        if messages[above].role == .assistant, self.target(of: above, in: messages) == target { return nil }
        return target
    }

    /// The source line under the message; nil for one typed in this app.
    static func shownSource(_ m: ChatMessage) -> MessageSource? {
        guard m.role == .user, m.sender == nil, m.job == nil else { return nil }
        return m.source
    }

    /// One line of the answered message for the "Replying to" line: its first words, cut at about `limit` letters.
    static func excerpt(_ text: String, limit: Int = 72) -> String {
        let line = text.components(separatedBy: .newlines)
            .map { ChatText.trimmed($0) }
            .first { !$0.isEmpty } ?? ""
        guard line.count > limit else { return line }
        var cut = String(line.prefix(limit - 1))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > limit / 2 { cut = String(cut[..<space]) }
        return cut.trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
    }
}
