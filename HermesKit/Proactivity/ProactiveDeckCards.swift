// [proactive-deck] Native swipeable "Tasks I could help with:" card deck for hermes-hq-proactive
// (`proactive_task_deck`). The bot runs a quiet read-only check-in across its connected tools, writes one short
// opening bubble, and calls `proactive_task_deck` with 1-4 pre-researched tasks.
//
// What is drawn is what the plugin ADMITTED, never what the bot proposed: the cards come from the finished call's
// result (`ToolCard.proactiveDeck`, built by `admitted(args:result:)`), with the plugin's own `card_id` on each. A
// call that is still running, failed, was refused (`ok: false`) or has no result yet draws no card, so a card the
// plugin turned down (unsafe, a paused category, a duplicate) can never be started.
//
// Each card has Start (swipe right or tap) and Hide (swipe left or tap).
// - Start sends an ordinary chat message naming the card:
//       [Hermes HQ proactive pt-1a2b3c4d5e: start]
//       Draft the agenda for Thursday's review
//       [Plan: ...]
//   The bubble in chat (and the queue pill when rapid-starting several cards) shows only the title; the plugin's
//   `pre_llm_call` injects the full pre-researched plan and records the start.
// - Hide dismisses silently (no chat bubble) and calls `POST /api/plugins/hermes-hq-proactive/tasks/<id>/hide`
//   so the plugin learns at once and iPhone/Mac stay in step through `GET /tasks/states`.
// [proactivity-080] Only the newest deck in a chat can be started: an older one settles ("Replaced by newer
// suggestions"), and so does a card the plugin expired unanswered (`expired` in `/tasks/states`). This works with any
// plugin, because the app works out which deck is newest itself. After a Hide the chat says "Hidden · Fewer like
// this" with Undo for 5 seconds (`POST /tasks/<id>/unhide`, plugin 0.8.0 and later).

import CryptoKit
import Foundation

nonisolated enum ProactiveDeckCards {
    static let tool = "proactive_task_deck"
    static let maxArgsBytes = 64_000
    static let maxTasks = 4
    static let defaultIntro = "Tasks I could help with:"

    static let pluginRoute = "/api/plugins/hermes-hq-proactive"
    static let cardsPath = "/api/plugins/hermes-hq-proactive/cards"
    static let statesPath = "/api/plugins/hermes-hq-proactive/tasks/states"
    /// As many states as the plugin's `GET /tasks/states` returns (`limit=500`), and as many as the app keeps.
    static let statesLimit = 500

    static let markLead = "[Hermes HQ proactive "
    private static let planLead = "[Plan: "

    // The plugin's own bounds (deck.py `validate_tasks`), in Python characters (Unicode scalars).
    private static let titleLimit = 90
    private static let pitchLimit = 320
    private static let planLimit = 1600
    private static let introLimit = 80
    private static let sourceLimit = 80

    enum CardStatus: String, Hashable, Sendable {
        case pending
        case started
        case hidden
        /// [proactivity-080] The plugin expired it unanswered: settled, never startable.
        case expired
    }

    // MARK: [proactivity-080] Hide feedback and Undo

    // What the chat and the Favorites card say right after a Hide are ProactivityBeta.hiddenWords and .undoTitle (one
    // name per thing, shared with Settings and Windows).

    /// How long Undo stays offered.
    static let undoSeconds: TimeInterval = 5

    /// Whether a plugin of `version` can undo a Hide (`ProactivityBeta.undoHideVersion`, 0.8.0-beta.1: a pre-release
    /// of 0.8.0 counts). Unknown or unreadable: no (Undo is left out rather than failing).
    static func supportsUnhide(version: String?) -> Bool {
        guard let version, !version.isEmpty else { return false }
        return AddOnChanges.versionAtLeast(version, ProactivityBeta.undoHideVersion)
    }

    /// `/api/plugins/hermes-hq-proactive/tasks/<id>/<action>` (start, hide, unhide).
    static func taskPath(_ id: String, _ action: String) -> String {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return "\(pluginRoute)/tasks/\(encoded)/\(action)"
    }

    // MARK: [proactivity-080] Which deck is newest

    /// The chat row id of a deck: one per deck call in a message.
    static func rowId(messageId: String, callId: String) -> String { "\(messageId)|pdeck\(callId)" }

    /// The row id of the newest deck the plugin admitted in `messages` (the last one drawn), nil with none. Every
    /// other deck in the chat is older and settles: its cards can no longer be started.
    static func newestDeckRowId(in messages: [ChatMessage]) -> String? {
        for message in messages.reversed() where message.role == .assistant {
            for part in message.parts.reversed() {
                guard case .tool(let call) = part, parse(call) != nil else { continue }
                return rowId(messageId: message.id, callId: call.id)
            }
        }
        return nil
    }

    // MARK: [proactivity-080] The check-in's line in chat

    /// The line a scheduled check-in leaves in chat, by its job ("Proactivity" is the morning one, "Proactivity
    /// midday" the midday one; the job names never change, because Windows matches them exactly) and its body
    /// ("Check-in", or "Check-in (manual)" from Check In Now). Nil for anything else.
    static func checkInLine(job: String, body: String) -> (sender: String, words: String)? {
        let name = job.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard name == "proactivity" || name == "proactivity midday" else { return nil }
        var text = body.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("proactivity ") { text.removeFirst("proactivity ".count) }
        switch text {
        case "check-in": return ("Proactivity", name == "proactivity midday" ? "Midday check-in" : "Morning check-in")
        case "check-in (morning)": return ("Proactivity", "Morning check-in")
        case "check-in (midday)": return ("Proactivity", "Midday check-in")
        case "check-in (manual)": return ("Proactivity", "Check-in you asked for")
        default: return nil
        }
    }

    struct Task: Hashable, Sendable {
        /// The plugin's `card_id`, exactly as it wrote it.
        var id: String
        var title: String
        var pitch: String
        var actionPrompt: String
        var icon: String
        var category: String
        /// Where the task came from, in a few words ("Calendar · Thu 10:00"); a quiet caption on the card.
        var source: String? = nil
        var loopId: String? = nil
    }

    struct Deck: Hashable, Sendable {
        var id: String
        var intro: String
        var tasks: [Task]

        init(id: String, intro: String, tasks: [Task]) {
            self.id = id; self.intro = intro; self.tasks = tasks
        }

        fileprivate init?(intro: String, tasks: [Task]) {
            guard !tasks.isEmpty else { return nil }
            self.init(id: tasks.map(\.id).joined(separator: ","), intro: intro, tasks: tasks)
        }

        /// The cache's form: the shape of the plugin's own result, so one reader serves both.
        var json: JSONValue {
            .object(["ok": .bool(true), "intro": .string(intro), "tasks": .array(tasks.map { task in
                var o: [String: JSONValue] = [
                    "card_id": .string(task.id), "title": .string(task.title), "pitch": .string(task.pitch),
                    "action_prompt": .string(task.actionPrompt), "icon": .string(task.icon), "category": .string(task.category),
                ]
                if let source = task.source { o["source"] = .string(source) }
                if let loop = task.loopId { o["loop_id"] = .string(loop) }
                return .object(o)
            })])
        }

        init?(json: JSONValue?) {
            guard let json, let deck = ProactiveDeckCards.admitted(args: [:], result: json) else { return nil }
            self = deck
        }
    }

    // MARK: Text as the plugin's Python sees it

    /// Python's `str.isspace()` for the characters that differ from Unicode White_Space (the four separators).
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || (0x1C...0x1F).contains(scalar.value)
    }

    /// Python's `" ".join(text.split())`: runs of white space become one space, none at either end. Worked on Unicode
    /// scalars as Python does, so an accent written as its own scalar is never taken for part of a space.
    static func collapse(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        var gap = false
        for scalar in raw.unicodeScalars {
            if isSpace(scalar) { gap = !out.isEmpty; continue }
            if gap { out.append(" "); gap = false }
            out.append(scalar)
        }
        return String(out)
    }

    /// Python's `text[:count]`: the first `count` Unicode scalars (Swift's `prefix` counts whole characters, so an
    /// emoji or a decomposed accent would be cut at a different place).
    static func prefix(_ text: String, _ count: Int) -> String {
        guard text.unicodeScalars.count > count else { return text }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: text.unicodeScalars.prefix(count))
        return String(out)
    }

    /// The plugin's `deck.card_id` for a proposed card. Only used to pair a proposal with the plugin's answer when
    /// that answer doesn't carry the card's words (0.5.0); the id that is kept and sent is always the plugin's own,
    /// because Swift and Python do not lower-case every string alike.
    static func cardId(title: String, pitch: String) -> String {
        let norm = "\(collapse(title).lowercased())\n\(collapse(pitch).lowercased())"
        let digest = SHA256.hash(data: Data(norm.utf8))
        let hex = digest.prefix(5).map { String(format: "%02x", $0) }.joined()
        return "pt-\(hex)"
    }

    /// An id that fits the Start mark and a URL path as it is: letters, digits, `_` and `-`.
    static func isCardId(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 64 && id.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x5F || byte == 0x2D
        }
    }

    static func glyph(for icon: String) -> String {
        switch icon.lowercased() {
        case "draft": return "doc.text"
        case "compare": return "square.split.2x1"
        case "research": return "magnifyingglass"
        case "calendar": return "calendar"
        case "followup": return "bubble.left.and.text.bubble.right"
        default: return "lightbulb"
        }
    }

    // MARK: The finished call

    /// The call's arguments whole (they are needed to pair a 0.5.0 answer with its proposals), nil for another tool.
    static func wholeArgsText(name: String, args: [String: JSONValue]) -> String? {
        guard name == tool, !args.isEmpty else { return nil }
        let text = ChatJSON.stringify(.object(args))
        return text.utf8.count <= maxArgsBytes ? text : nil
    }

    /// The deck to draw for a call: only a finished one whose result admitted cards. Running, failed, refused and
    /// unanswered calls have none (they draw as an ordinary step), so nothing can be started before the plugin has
    /// let it through.
    static func parse(_ call: ToolCall) -> Deck? {
        guard call.name == tool, call.state == .done, case .proactiveDeck(let deck)? = call.card else { return nil }
        return deck
    }

    /// The admitted deck in a finished call's result (`ToolCards.card` keeps it on the call, and in the cache):
    /// - 0.6.0: `{ok: true, intro, tasks: [{card_id, title, pitch, action_prompt, icon, category, source?, loop_id?}]}`.
    ///   The cards are the result's, word for word, under the plugin's `card_id`.
    /// - 0.5.0: the result's tasks are `{card_id, title, icon, category}` with no pitch. Each is paired with the
    ///   proposal in `args` it was made from, so a proposal the plugin left out is still left out.
    /// - A result the history page cut short (over 16 KB stored: its first 1,500 characters and a note): see `cut`.
    /// Anything else (no result, `ok` not true, no tasks) is nil.
    static func admitted(args: [String: JSONValue], result: JSONValue?) -> Deck? {
        guard let result else { return nil }
        if case .string(let text) = result {
            if let parsed = ChatJSON.parse(string: text), parsed.object != nil { return admitted(args: args, result: parsed) }
            return cut(text, args: args)
        }
        guard let record = result.object, record["ok"]?.bool == true, let rows = record["tasks"]?.array, !rows.isEmpty else {
            return nil
        }
        let proposals = proposed(args)
        var used = Set<Int>()
        var seen = Set<String>()
        var tasks: [Task] = []
        for row in rows {
            guard tasks.count < maxTasks, let row = row.object else { continue }
            let id = (row["card_id"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard isCardId(id), !seen.contains(id) else { continue }
            let title = prefix(collapse(row["title"]?.string ?? ""), titleLimit)
            let pitch = prefix(collapse(row["pitch"]?.string ?? ""), pitchLimit)
            var task: Task
            if !pitch.isEmpty {
                guard !title.isEmpty else { continue }
                task = Task(id: id, title: title, pitch: pitch, actionPrompt: plan(row), icon: icon(row), category: category(row),
                            source: source(row), loopId: loop(row))
            } else {
                // 0.5.0: the words are the proposal's. By the id first; else by a title only one proposal left has.
                var match = proposals.indices.first { !used.contains($0) && proposals[$0].id == id }
                if match == nil, !title.isEmpty {
                    let same = proposals.indices.filter { !used.contains($0) && proposals[$0].title == title }
                    if same.count == 1 { match = same[0] }
                }
                guard let match else { continue }
                used.insert(match)
                task = proposals[match]
                task.id = id
                if row["icon"]?.string != nil { task.icon = icon(row) }
                if row["category"]?.string != nil { task.category = category(row) }
            }
            seen.insert(id)
            tasks.append(task)
        }
        let said = prefix(collapse(record["intro"]?.string ?? args["intro"]?.string ?? ""), introLimit)
        return Deck(intro: said.isEmpty ? defaultIntro : said, tasks: tasks)
    }

    private static let cutOk = try! NSRegularExpression(pattern: #""ok"\s*:\s*true\s*[,}]"#)
    private static let cutShown = try! NSRegularExpression(pattern: #""shown"\s*:\s*(\d{1,3})\s*[,}]"#)

    /// A result the history page cut short: its header before `"tasks"` still says `"ok": true` and how many cards
    /// were `shown` (in any key order, including sorted keys). When that count is every entry the bot proposed, each
    /// proposal was admitted, so the proposals are the deck. With fewer shown than proposed there is no telling which
    /// were left out, and nothing is drawn.
    private static func cut(_ text: String, args: [String: JSONValue]) -> Deck? {
        guard text.drop(while: \.isWhitespace).hasPrefix("{") else { return nil }
        // Only inspect keys appearing before `"tasks"`, never a string quoted inside a card's words.
        let head = text.range(of: "\"tasks\"").map { String(text[..<$0.lowerBound]) } ?? text
        let headRange = NSRange(head.startIndex..., in: head)
        guard cutOk.firstMatch(in: head, range: headRange) != nil,
              let match = cutShown.firstMatch(in: head, range: headRange),
              let digits = Range(match.range(at: 1), in: head),
              let shown = Int(head[digits]), shown > 0 else { return nil }
        let proposals = proposed(args)
        guard args["tasks"]?.array?.count == shown, proposals.count == shown else { return nil }
        let said = prefix(collapse(args["intro"]?.string ?? ""), introLimit)
        return Deck(intro: said.isEmpty ? defaultIntro : said, tasks: proposals)
    }

    /// The cards the bot PROPOSED, cleaned as the plugin's `validate_tasks` cleans them (its safety and category
    /// checks aside). Never drawn as they are: `admitted` pairs them with the plugin's answer.
    static func proposed(_ args: [String: JSONValue]) -> [Task] {
        guard let rows = args["tasks"]?.array else { return [] }
        var tasks: [Task] = []
        var seen = Set<String>()
        for row in rows.prefix(maxTasks * 2) {
            guard tasks.count < maxTasks, let row = row.object else { continue }
            let title = prefix(collapse(row["title"]?.string ?? ""), titleLimit)
            let pitch = prefix(collapse(row["pitch"]?.string ?? row["summary"]?.string ?? ""), pitchLimit)
            guard title.unicodeScalars.count >= 4, pitch.unicodeScalars.count >= 8 else { continue }
            let id = cardId(title: title, pitch: pitch)
            guard seen.insert(id).inserted else { continue }
            var steps = plan(row)
            if steps.isEmpty { steps = "\(title). Context: \(pitch)" }
            tasks.append(Task(id: id, title: title, pitch: pitch, actionPrompt: steps, icon: icon(row), category: category(row),
                              source: source(row), loopId: loop(row)))
        }
        return tasks
    }

    private static func plan(_ row: [String: JSONValue]) -> String {
        let text = (row["action_prompt"]?.string ?? row["suggested_action"]?.string ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix(text, planLimit)
    }

    private static func icon(_ row: [String: JSONValue]) -> String {
        let icon = collapse(row["icon"]?.string ?? "").lowercased()
        return icon.isEmpty ? "lightbulb" : icon
    }

    private static func category(_ row: [String: JSONValue]) -> String {
        let category = collapse(row["category"]?.string ?? "").lowercased()
        return category.isEmpty ? "prepared_draft" : category
    }

    private static func source(_ row: [String: JSONValue]) -> String? {
        let source = prefix(collapse(row["source"]?.string ?? ""), sourceLimit)
        return source.isEmpty ? nil : source
    }

    private static func loop(_ row: [String: JSONValue]) -> String? {
        let loop = collapse(row["loop_id"]?.string ?? "")
        return loop.isEmpty ? nil : loop
    }

    // MARK: Start Trigger Codec & Transcript State

    static func startMessage(_ task: Task) -> String {
        var lines = ["\(markLead)\(task.id): start]", task.title]
        let plan = collapse(task.actionPrompt)
        if !plan.isEmpty {
            lines.append("\(planLead)\(String(plan.prefix(1200)))]")
        }
        return lines.joined(separator: "\n")
    }

    /// Parse `(cardId, action)` from a user message beginning with `[Hermes HQ proactive <id>: start|hide]`.
    static func action(in text: String) -> (id: String, kind: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(markLead) else { return nil }
        let rest = trimmed.dropFirst(markLead.count)
        guard let close = rest.firstIndex(of: "]") else { return nil }
        let inside = rest[..<close]
        guard let colon = inside.firstIndex(of: ":") else { return nil }
        let id = inside[..<colon].trimmingCharacters(in: .whitespaces)
        let kind = inside[inside.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
        guard !id.isEmpty, kind == "start" || kind == "hide" else { return nil }
        return (id, kind)
    }

    /// Clean label drawn in the user's bubble and queue card when Start was tapped (strips the bracketed mark & plan).
    static func bubbleWords(_ text: String) -> String? {
        guard action(in: text) != nil else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
        for line in lines.dropFirst() where !line.isEmpty && !line.hasPrefix(planLead) {
            return line
        }
        return "Started task"
    }

    /// Card IDs started in this chat's messages or currently sitting in the outgoing message queue.
    static func startedIds(_ messages: [ChatMessage], queued: [String] = []) -> Set<String> {
        var ids = Set<String>()
        for m in messages where m.role == .user {
            for case .text(let t) in m.parts {
                if let act = action(in: t), act.kind == "start" { ids.insert(act.id) }
            }
        }
        for q in queued {
            if let act = action(in: q), act.kind == "start" { ids.insert(act.id) }
        }
        return ids
    }

    /// Parse `GET /api/plugins/hermes-hq-proactive/tasks/states` JSON payload.
    static func parseStatesResponse(_ data: Data) -> [String: CardStatus] {
        parseStates(data)?.states ?? [:]
    }

    /// [proactivity-080] The states, and whether the list is whole: fewer than `statesLimit` entries means the plugin
    /// listed every card it has as started, hidden or expired, so a card missing from it is pending there. Nil when
    /// the answer is not a states list at all (then nothing can be read from what is missing).
    static func parseStates(_ data: Data) -> (states: [String: CardStatus], complete: Bool)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let states = root["states"] as? [String: Any] else { return nil }
        var out: [String: CardStatus] = [:]
        for (id, raw) in states {
            if let raw = raw as? String, let st = CardStatus(rawValue: raw.lowercased()) { out[id] = st }
        }
        return (out, states.count < statesLimit)
    }

    /// [proactivity-080] Hidden cards that were taken back somewhere else (an Undo on another device): the plugin has
    /// them pending again. Only cards whose Hide this device had fully handed over before asking (`settledHidden`)
    /// count; a card the plugin lists as pending, or leaves out of a whole list (0.8 lists only started, hidden and
    /// expired cards), is back.
    static func takenBack(_ remote: [String: CardStatus], complete: Bool, settledHidden: Set<String>) -> Set<String> {
        settledHidden.filter { id in
            switch remote[id] {
            case .pending?: return true
            case nil: return complete
            default: return false
            }
        }
    }

    /// [proactivity-080] The card's status in the answer to `POST /tasks/<id>/unhide` (`{"ok": true, "task": {…}}`):
    /// "pending", or "expired" when its time passed while it was hidden.
    static func unhiddenStatus(in data: Data) -> CardStatus? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let task = root["task"] as? [String: Any], let raw = task["status"] as? String else { return nil }
        return CardStatus(rawValue: raw.lowercased())
    }

    // MARK: Started and hidden cards, one bot

    /// What you did with a bot's cards, kept on this device and merged with the plugin's record. Started is final:
    /// a card that was started is never shown as hidden, whichever came first and wherever it was done (the plugin
    /// settles the two the same way). Newest last; the oldest go once there are more than `statesLimit`.
    struct States: Hashable, Sendable {
        private(set) var started: [String] = []
        private(set) var hidden: [String] = []
        /// [proactivity-080] Cards the plugin expired unanswered: settled like hidden ones, but said differently.
        private(set) var expired: [String] = []

        init(started: [String] = [], hidden: [String] = [], expired: [String] = []) {
            for id in started { start(id) }
            for id in hidden { hide(id) }
            for id in expired { expire(id) }
        }

        /// True when something changed.
        @discardableResult mutating func start(_ id: String) -> Bool {
            let wasHidden = hidden.firstIndex(of: id)
            if let wasHidden { hidden.remove(at: wasHidden) }
            let wasExpired = expired.firstIndex(of: id)
            if let wasExpired { expired.remove(at: wasExpired) }
            guard !started.contains(id) else { return wasHidden != nil || wasExpired != nil }
            started.append(id)
            if started.count > statesLimit { started.removeFirst(started.count - statesLimit) }
            return true
        }

        /// True when something changed. A started card stays started.
        @discardableResult mutating func hide(_ id: String) -> Bool {
            guard !started.contains(id), !hidden.contains(id) else { return false }
            hidden.append(id)
            if hidden.count > statesLimit { hidden.removeFirst(hidden.count - statesLimit) }
            return true
        }

        /// [proactivity-080] A Hide undone (taken back before it went out, or the plugin's unhide answered): the card
        /// is back in its deck. True when something changed.
        @discardableResult mutating func unhide(_ id: String) -> Bool {
            guard let index = hidden.firstIndex(of: id) else { return false }
            hidden.remove(at: index)
            return true
        }

        /// [proactivity-080] The plugin expired the card unanswered. A started or hidden card keeps what was done to
        /// it. True when something changed.
        @discardableResult mutating func expire(_ id: String) -> Bool {
            guard !started.contains(id), !hidden.contains(id), !expired.contains(id) else { return false }
            expired.append(id)
            if expired.count > statesLimit { expired.removeFirst(expired.count - statesLimit) }
            return true
        }

        /// The plugin's record merged in, in a fixed order (ids sorted) so two devices end the same. True when
        /// something changed. `pending` changes nothing: what was done here and not yet told to the plugin stays.
        @discardableResult mutating func merge(_ remote: [String: CardStatus]) -> Bool {
            var changed = false
            for id in remote.keys.sorted() {
                switch remote[id] {
                case .started?: if start(id) { changed = true }
                case .hidden?: if hide(id) { changed = true }
                case .expired?: if expire(id) { changed = true }
                default: break
                }
            }
            return changed
        }
    }

    /// One thing done to a card that the plugin has not confirmed hearing yet.
    struct PendingAction: Hashable, Sendable {
        var id: String
        var start: Bool

        var stored: String { "\(start ? "start" : "hide"):\(id)" }

        init(id: String, start: Bool) { self.id = id; self.start = start }

        init?(stored: String) {
            guard let colon = stored.firstIndex(of: ":") else { return nil }
            let kind = stored[..<colon], id = String(stored[stored.index(after: colon)...])
            guard kind == "start" || kind == "hide", isCardId(id) else { return nil }
            self.init(id: id, start: kind == "start")
        }
    }

    /// `action` added to what still has to reach the plugin: once per card, a Start in place of a Hide still waiting
    /// (started is final), and never a Hide after a Start.
    static func queueing(_ action: PendingAction, onto waiting: [PendingAction]) -> [PendingAction] {
        if waiting.contains(where: { $0.id == action.id && ($0.start || !action.start) }) { return waiting }
        var out = waiting.filter { $0.id != action.id }
        out.append(action)
        if out.count > statesLimit { out.removeFirst(out.count - statesLimit) }
        return out
    }
}
