// Find in chat (parity 240 §5 "Find in chat"; S:build/fe-convo-gates.ts r1-46, r3-13, r4-84): the words on screen,
// counted and stepped through. On touch the web searches only text that is drawn — bubbles, not tool rows, notices,
// slash output or VoiceOver-only labels (r4-84) — so this searches your messages and the bot's prose, one unit per
// bubble, oldest first, case- and diacritic-insensitively.

import Foundation

/// One bubble's searchable text: the bubble's row id ("<message id>|b<part>") and its words as they read on screen.
nonisolated struct ChatFindUnit: Hashable, Sendable {
    var rowId: String
    var messageId: String
    var text: String
}

/// A match: the bubble it sits in and which occurrence of the query it is there (0-based, in reading order).
nonisolated struct ChatFindMatch: Hashable, Sendable {
    var rowId: String
    var messageId: String
    var occurrence: Int
}

nonisolated enum ChatFind {
    static let compareOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// The bubbles the transcript draws for these messages, oldest first, with the text each shows. Mirrors
    /// `ChatRowBuilder`'s bubble ids: your message is "b0" (a voice memo: anything typed with it, "b1"); each
    /// non-empty text part of a reply is "b<part index>". System rows (notices, slash output) are not searched, nor is
    /// another bot's delivery, a cron run, a collapsed Voice Chat record, or delegated voice turns folded into one:
    /// each draws no bubble, so a match there could be counted but never shown. Folded assistant parts carrying a
    /// visible deliverable remain searchable.
    static func units(_ messages: [ChatMessage], foldedIds: Set<String> = [], foldedRowIds: Set<Int> = [],
                      excludedIds: Set<String> = [], mediaMessageIds: Set<String> = []) -> [ChatFindUnit] {
        let folded = VoiceChatRecord.foldedIndices(in: messages, hiddenIds: foldedIds,
                                                   hiddenRowIds: foldedRowIds, excludedIds: excludedIds)
        var ends: [Int] = []
        return units(messages, from: 0, folded: folded, mediaMessageIds: mediaMessageIds, prefix: [], ends: &ends)
    }

    private static func units(_ messages: [ChatMessage], from start: Int, folded: Set<Int>, mediaMessageIds: Set<String>,
                              prefix: [ChatFindUnit], ends: inout [Int]) -> [ChatFindUnit] {
        var out = prefix
        for index in start..<messages.count {
            guard !Task.isCancelled else { break }
            let m = messages[index]
            defer { ends.append(out.count) }
            let isFolded = folded.contains(index)
            let hasMedia = mediaMessageIds.contains(m.id)
            switch m.role {
            case .system:
                continue
            case .user where m.sender != nil || m.job != nil:
                continue
            case .user:
                let text = m.parts.compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined(separator: "\n")
                if !hasMedia, VoiceChatRecord.isRecord(text) {
                    continue
                }
                if let memo = VoiceMemo.parse(text) {
                    // The memo's own bubble is an audio message (its transcript folds away): only what was typed with it.
                    if !memo.rest.isEmpty { out.append(ChatFindUnit(rowId: "\(m.id)|b1", messageId: m.id, text: memo.rest)) }
                } else if isFolded, !hasMedia, m.error == nil, m.reactions.isEmpty {
                    continue
                } else if isHiddenEcho(text, m, at: index, in: messages) {
                    continue
                } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // [cards] a card's answer as its bubble reads ("Pay $140.39"), never its wire words
                    out.append(ChatFindUnit(rowId: "\(m.id)|b0", messageId: m.id, text: RosterPreview.cardBubbleWords(text) ?? text))
                }
            case .assistant:
                for (i, part) in m.parts.enumerated() {
                    guard case .text(let raw) = part, !ReasoningTags.isBlank(raw) else { continue }
                    if isFolded, !hasMedia, !VoiceChatRecord.textHasDeliverable(raw) { continue }
                    out.append(ChatFindUnit(rowId: "\(m.id)|b\(i)", messageId: m.id, text: drawnText(raw)))
                }
            }
        }
        return out
    }

    /// [cards] Your answer to the card right above it, which `ChatRow` leaves out (the card shows it settled): no bubble,
    /// so nothing to find. Mirrors ChatRow's check, without the room's undelivered and retrying marks.
    private static func isHiddenEcho(_ text: String, _ m: ChatMessage, at index: Int, in messages: [ChatMessage]) -> Bool {
        guard m.error == nil, m.reactions.isEmpty else { return false }
        if let found = DraftCards.answer(in: text), DraftCards.isAdjacentAnswerEcho(messages, at: index, draftId: found.id) {
            return true
        }
        if let found = AskCards.answer(in: text), !found.answer.isOther,
           AskCards.isAdjacentAnswerEcho(messages, at: index, askId: found.id) {
            return true
        }
        if let found = ClarifyLate.answer(in: text), ClarifyLate.isAdjacentAnswerEcho(messages, at: index, key: found.key) {
            return true
        }
        if let found = ShoppingCards.orderAnswer(in: text), ShoppingCards.isAdjacentAnswerEcho(messages, at: index, orderId: found.id) {
            return true
        }
        return false
    }

    /// A reply part's words as its bubble draws them, so the count only holds matches that can be shown: no hidden
    /// thinking (`<think>…</think>`), a link's words without its address, and no `MEDIA:` line (its picture or file
    /// row is drawn instead of the words).
    static func drawnText(_ markdown: String) -> String {
        var text = ReasoningTags.strip(markdown)
        if text.contains("MEDIA:") {
            text = text.components(separatedBy: "\n").compactMap { line -> String? in
                guard line.contains("MEDIA:") else { return line }
                let tags = MediaTags.renderTags(line)
                return tags.mediaOnly ? nil : tags.text
            }.joined(separator: "\n")
        }
        return ChatTranscript.readableText(text, linkAddresses: false)
    }

    /// The query as searched: as typed, minus leading and trailing spaces ("" finds nothing).
    static func normalized(_ query: String) -> String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// One walker keeps counting and the visible bubble's highlight ranges identical.
    private static func walk(_ query: String, in text: String, visit: (Range<String.Index>) -> Void) {
        guard !query.isEmpty else { return }
        var from = text.startIndex
        while from < text.endIndex, !Task.isCancelled,
              let found = text.range(of: query, options: compareOptions, range: from..<text.endIndex) {
            visit(found)
            guard found.lowerBound < text.endIndex else { break }
            from = found.upperBound > found.lowerBound ? found.upperBound : text.index(after: found.lowerBound)
        }
    }

    static func ranges(of query: String, in text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        walk(normalized(query), in: text) { out.append($0) }
        return out
    }

    actor Index {
        func search(_ input: ChatFind.Input?, query: String, previous: ChatFind.Scan?) -> ChatFind.Scan? {
            guard let snapshot = input ?? previous?.input else { return nil }
            return ChatFind.Scan(snapshot, query: query, previous: previous, unchanged: input == nil)
        }
    }

    struct Input: Sendable {
        var messages: [ChatMessage]
        var foldedIds: Set<String> = []
        var foldedRowIds: Set<Int> = []
        var excludedIds: Set<String> = []
        var mediaMessageIds: Set<String> = []
    }

    /// One entry per unit, not one range (or match object) per occurrence. The ends
    /// are exclusive; zero-hit units simply repeat the previous end.
    struct Scan: Sendable {
        let input: Input
        let query: String
        let units: [ChatFindUnit]
        private let folded: Set<Int>
        private let unitEnds: [Int]
        private let hitEnds: [Int]
        var count: Int { hitEnds.last ?? 0 }

        init?(_ input: Input, query: String, previous: Scan? = nil, unchanged: Bool = false) {
            guard !Task.isCancelled else { return nil }
            self.input = input
            let term = normalized(query)
            self.query = term
            var reused = 0
            if unchanged, let previous {
                folded = previous.folded
                unitEnds = previous.unitEnds
                units = previous.units
                reused = units.count
            } else {
                // A new voice record can fold earlier rows. Recompute visibility before
                // reusing the prefix, and render the suffix with full card-echo context.
                let hidden = VoiceChatRecord.foldedIndices(in: input.messages, hiddenIds: input.foldedIds,
                    hiddenRowIds: input.foldedRowIds, excludedIds: input.excludedIds)
                folded = hidden
                var first = 0
                if let previous {
                    while first < min(previous.input.messages.count, input.messages.count) {
                        guard !Task.isCancelled else { return nil }
                        let m = input.messages[first]
                        guard previous.input.messages[first] == m,
                              previous.folded.contains(first) == hidden.contains(first),
                              previous.input.mediaMessageIds.contains(m.id) == input.mediaMessageIds.contains(m.id) else { break }
                        first += 1
                    }
                }
                var ends = Array((previous?.unitEnds ?? []).prefix(first))
                reused = ends.last ?? 0
                units = ChatFind.units(input.messages, from: first, folded: hidden, mediaMessageIds: input.mediaMessageIds,
                                       prefix: Array((previous?.units ?? []).prefix(reused)), ends: &ends)
                unitEnds = ends
            }
            if term != previous?.query { reused = 0 }
            var hits = Array((previous?.hitEnds ?? []).prefix(reused))
            var total = hits.last ?? 0
            for unit in units.dropFirst(reused) {
                guard !Task.isCancelled else { return nil }
                walk(term, in: unit.text) { _ in total += 1 }
                hits.append(total)
            }
            guard !Task.isCancelled else { return nil }
            hitEnds = hits
        }

        func match(at position: Int) -> ChatFindMatch? {
            guard position >= 0, position < count else { return nil }
            var lo = 0, hi = units.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if hitEnds[mid] <= position { lo = mid + 1 } else { hi = mid }
            }
            return ChatFindMatch(rowId: units[lo].rowId, messageId: units[lo].messageId,
                                 occurrence: position - (lo == 0 ? 0 : hitEnds[lo - 1]))
        }

        func selection(_ old: ChatFindMatch?) -> Int? {
            guard count > 0 else { return nil }
            if let old, let i = units.firstIndex(where: { $0.rowId == old.rowId && $0.messageId == old.messageId }) {
                let index = (i == 0 ? 0 : hitEnds[i - 1]) + old.occurrence
                if index < hitEnds[i] { return index }
            }
            return count - 1
        }

        var matches: [ChatFindMatch] { (0..<count).compactMap { match(at: $0) } }

        func drawnPlace(_ match: ChatFindMatch, bubbleParts: [Int]?) -> (rowId: String, occurrence: Int) {
            ChatFind.drawnPlace(of: match, bubbleParts: bubbleParts, units: units, query: query, ends: hitEnds)
        }
    }

    /// The same occurrences as UTF-16 ranges (for NSAttributedString / TextKit).
    static func nsRanges(of query: String, in text: String) -> [NSRange] {
        ranges(of: query, in: text).map { NSRange($0, in: text) }
    }

    /// Every match in the messages, oldest first.
    static func matches(_ query: String, in messages: [ChatMessage], foldedIds: Set<String> = [],
                        foldedRowIds: Set<Int> = [], excludedIds: Set<String> = [],
                        mediaMessageIds: Set<String> = []) -> [ChatFindMatch] {
        let query = normalized(query)
        guard !query.isEmpty else { return [] }
        var out: [ChatFindMatch] = []
        for unit in units(messages, foldedIds: foldedIds, foldedRowIds: foldedRowIds,
                          excludedIds: excludedIds, mediaMessageIds: mediaMessageIds) {
            let count = ranges(of: query, in: unit.text).count
            for k in 0..<count { out.append(ChatFindMatch(rowId: unit.rowId, messageId: unit.messageId, occurrence: k)) }
        }
        return out
    }

    /// Where a match is drawn: the bubble that holds it and its occurrence counted across that bubble. A match is found
    /// in one text part of a reply ("<id>|b<part>"), but parts with nothing drawn between them are one bubble under the
    /// first one's id (`bubbleParts`: the part indices the reply's built bubbles start at, nil while unbuilt), so a match
    /// in a later part goes to the bubble that starts at or before it, counted after every match of the parts joined
    /// into that bubble before it.
    static func drawnPlace(of match: ChatFindMatch, bubbleParts: [Int]?, units: [ChatFindUnit], query: String, ends: [Int]? = nil) -> (rowId: String, occurrence: Int) {
        let prefix = "\(match.messageId)|b"
        guard match.rowId.hasPrefix(prefix), let part = Int(match.rowId.dropFirst(prefix.count)),
              let start = bubbleParts?.last(where: { $0 <= part }), start < part else {
            return (match.rowId, match.occurrence)
        }
        var before = 0
        for (i, unit) in units.enumerated() where unit.messageId == match.messageId && unit.rowId.hasPrefix(prefix) {
            guard let p = Int(unit.rowId.dropFirst(prefix.count)), p >= start, p < part else { continue }
            if let ends { before += ends[i] - (i == 0 ? 0 : ends[i - 1]) }
            else { walk(normalized(query), in: unit.text) { _ in before += 1 } }
        }
        return ("\(prefix)\(start)", before + match.occurrence)
    }

    /// "2 of 5" (the current match's 1-based place), "No Results" for none, "" before anything is typed. While there are
    /// earlier messages not loaded yet (`hasOlder`) only the loaded ones were searched, so none found reads "No Results
    /// Yet" (the bar offers Search Earlier Messages under it).
    static func countText(current: Int?, total: Int, query: String, hasOlder: Bool = false) -> String {
        if normalized(query).isEmpty { return "" }
        guard total > 0 else { return hasOlder ? "No Results Yet" : "No Results" }
        return "\((current ?? 0) + 1) of \(total)"
    }

    /// The match to show after the matches changed: the same one when it is still there, otherwise the newest (the one
    /// nearest the end of the chat, where the reader is).
    static func keepCurrent(_ previous: ChatFindMatch?, in matches: [ChatFindMatch]) -> Int? {
        guard !matches.isEmpty else { return nil }
        if let previous, let same = matches.firstIndex(of: previous) { return same }
        return matches.count - 1
    }

    /// Steps forward (newer, `down`) or back (older), wrapping around as the find bars of iOS do.
    static func step(_ current: Int?, count: Int, forward: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let current else { return forward ? 0 : count - 1 }
        return forward ? (current + 1) % count : (current - 1 + count) % count
    }
}
