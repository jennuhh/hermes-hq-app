import Foundation
import Testing
import UIKit
@testable import HermesHQNative

// [proactive-deck] The swipeable task deck is drawn from what the plugin ADMITTED (the finished call's result, with
// the plugin's own card ids), never from what the bot proposed. Every name, place and figure here is made up.

private typealias Deck = ProactiveDeckCards

private struct Words {
    var title: String
    var pitch: String
    var plan: String
}

private let agenda = Words(title: "Draft the agenda for Thursday's review",
                           pitch: "Thursday's 10:00 review has no agenda yet, and three open items from last week fit it.",
                           plan: "Read last week's notes and draft a one-page agenda.")
private let quotes = Words(title: "Compare the two venue quotes",
                           pitch: "Both quotes for the spring offsite arrived this week. I can put them side by side with the totals.",
                           plan: "Compare both quotes and summarise the differences.")
private let reminder = Words(title: "Send the reminder to the whole list",
                             pitch: "The reminder is ready to go out to everyone on the list today.",
                             plan: "Send the reminder now.")

/// The ids the plugin's Python (`deck.card_id`) gives these cards.
private let agendaPythonId = "pt-87b9a64f07"
private let quotesPythonId = "pt-19d560e6af"
private let reminderPythonId = "pt-79d01f7e6d"

/// A card as the bot proposes it (the call's arguments).
private func proposal(_ w: Words, icon: String = "draft", category: String = "prepared_draft") -> JSONValue {
    ["title": .string(w.title), "pitch": .string(w.pitch), "action_prompt": .string(w.plan), "icon": .string(icon),
     "category": .string(category)]
}

private func arguments(_ proposals: [JSONValue], intro: String = "Tasks I could help with:") -> [String: JSONValue] {
    ["intro": .string(intro), "tasks": .array(proposals)]
}

/// A card as hermes-hq-proactive 0.6.0 answers with it.
private func admittedCard(_ id: String, _ w: Words, icon: String = "draft", category: String = "prepared_draft",
                          source: String? = nil, loop: String? = nil) -> JSONValue {
    var o: [String: JSONValue] = ["card_id": .string(id), "title": .string(w.title), "pitch": .string(w.pitch),
                                  "action_prompt": .string(w.plan), "icon": .string(icon), "category": .string(category),
                                  "loop_id": loop.map { .string($0) } ?? .null]
    if let source { o["source"] = .string(source) }
    return .object(o)
}

/// A card as 0.5.0 answered with it: no pitch, no plan.
private func oldCard(_ id: String, _ w: Words, icon: String = "draft", category: String = "prepared_draft") -> JSONValue {
    ["card_id": .string(id), "title": .string(w.title), "icon": .string(icon), "category": .string(category)]
}

private func answer(_ cards: [JSONValue], skipped: [String] = [], intro: String = "Tasks I could help with:") -> JSONValue {
    ["ok": true, "intro": .string(intro), "shown": .number(Double(cards.count)), "tasks": .array(cards),
     "skipped": .array(skipped.map { .string($0) })]
}

/// The call as the chat holds it: the stored page and the live stream both keep the arguments whole and put the
/// result's admitted deck on a call that did not fail (`ToolCards.card`).
private func deckCall(_ args: [String: JSONValue], result: JSONValue?, state: ToolCall.State = .done, id: String = "tc-deck") -> ToolCall {
    var call = ToolCall(id: id, name: Deck.tool, title: "Tasks", argsText: Deck.wholeArgsText(name: Deck.tool, args: args),
                        summary: nil, state: state, durationSeconds: nil)
    if state != .failed { call.card = ToolCards.card(name: Deck.tool, args: args, result: result) }
    return call
}

private func scalars(_ text: String) -> [UInt32] { text.unicodeScalars.map(\.value) }

private func task(_ id: String, _ w: Words, source: String? = nil) -> Deck.Task {
    Deck.Task(id: id, title: w.title, pitch: w.pitch, actionPrompt: w.plan, icon: "draft", category: "prepared_draft", source: source)
}

@Suite("Proactive Task Deck")
struct ProactiveDeckCardsTests {

    // MARK: Ids as the plugin's Python makes them

    @Test("cardId matches Python deck.card_id byte-for-byte")
    func cardIdMatchesPython() {
        #expect(Deck.cardId(title: agenda.title, pitch: agenda.pitch) == agendaPythonId)
        #expect(Deck.cardId(title: "  Draft the agenda   for Thursday's review ", pitch: agenda.pitch) == agendaPythonId)
        #expect(Deck.cardId(title: quotes.title, pitch: quotes.pitch) == quotesPythonId)
        // Python's split() takes the unit separator and a no-break space for white space.
        #expect(Deck.collapse("Sort\u{1F}the\u{A0}inbox labels") == "Sort the inbox labels")
        #expect(Deck.cardId(title: "Sort\u{1F}the\u{A0}inbox labels",
                            pitch: "Twelve labels are unused since spring and can be merged.") == "pt-f8172aaef4")
        // Python cuts at 90 code points, inside an emoji made of several: Swift's prefix would keep 90 whole emoji.
        let cooks = String(repeating: "🧑‍🍳", count: 40)
        let cut = Deck.prefix(Deck.collapse(cooks), 90)
        #expect(cut.unicodeScalars.count == 90)
        #expect(Deck.cardId(title: cut, pitch: "A pitch that is long enough to count here.") == "pt-db1cbfbbf7")
    }

    @Test("a card id fits the Start mark and a URL path, or it is no card id")
    func cardIdShape() {
        for good in ["pt-a1b2c3d4e5", "pt_0", "PT-ABC123", agendaPythonId] { #expect(Deck.isCardId(good)) }
        for bad in ["", "pt a1", "pt-a1]", "pt:a1", "pt/a1", "pt-é1", "pt-🧑", String(repeating: "a", count: 65)] {
            #expect(!Deck.isCardId(bad))
        }
    }

    // MARK: The server's admitted result

    @Test("the deck is the server's admitted cards under the server's card ids")
    func parsesFromServerResult() throws {
        let args = arguments([proposal(agenda, category: "pre_event"), proposal(quotes, icon: "compare")])
        let result = answer([
            admittedCard("pt-a1b2c3d4e5", agenda, category: "pre_event", source: "Calendar · Thu 10:00"),
            admittedCard("pt-0f9e8d7c6b", quotes, icon: "compare", loop: "loop-42"),
        ])
        let deck = try #require(Deck.parse(deckCall(args, result: result)))
        #expect(deck.intro == "Tasks I could help with:")
        #expect(deck.tasks.map(\.id) == ["pt-a1b2c3d4e5", "pt-0f9e8d7c6b"])
        #expect(deck.id == "pt-a1b2c3d4e5,pt-0f9e8d7c6b")
        #expect(deck.tasks[0].title == agenda.title)
        #expect(deck.tasks[0].pitch == agenda.pitch)
        #expect(deck.tasks[0].actionPrompt == agenda.plan)
        #expect(deck.tasks[0].category == "pre_event")
        #expect(deck.tasks[0].source == "Calendar · Thu 10:00")
        #expect(deck.tasks[0].loopId == nil)
        #expect(deck.tasks[1].icon == "compare")
        #expect(deck.tasks[1].source == nil)
        #expect(deck.tasks[1].loopId == "loop-42")
        #expect(Deck.glyph(for: deck.tasks[0].icon) == "doc.text")
        #expect(Deck.glyph(for: deck.tasks[1].icon) == "square.split.2x1")
        // The ids are the server's, not the ones this app would have worked out from the words.
        #expect(!deck.tasks.map(\.id).contains(agendaPythonId))
    }

    @Test("the result's words win: the arguments are not read when the result carries the cards")
    func resultWordsWin() throws {
        var edited = agenda
        edited.pitch = "Thursday's 10:00 review has no agenda yet. (As the plugin stored it.)"
        let result = answer([admittedCard("pt-a1b2c3d4e5", edited)])
        let deck = try #require(Deck.parse(deckCall(arguments([proposal(agenda)]), result: result)))
        #expect(deck.tasks[0].pitch == edited.pitch)
        // No arguments at all (a call whose arguments were cut away): the result is enough.
        let alone = try #require(Deck.parse(deckCall([:], result: result)))
        #expect(alone == deck)
        // The result as JSON text (how a stored row or `result_text` can hold it) reads the same.
        let text = JSONValue.string(ChatJSON.stringify(result))
        #expect(Deck.parse(deckCall([:], result: text)) == deck)
    }

    @Test("one of three proposed cards rejected by the server: only the two admitted cards are drawn")
    func partialRejection() throws {
        let args = arguments([proposal(agenda), proposal(reminder), proposal(quotes)])
        let result = answer([admittedCard("pt-a1b2c3d4e5", agenda), admittedCard("pt-0f9e8d7c6b", quotes)],
                            skipped: ["Blocked 'Send the reminder to the whole list': it would send a message."])
        let deck = try #require(Deck.parse(deckCall(args, result: result)))
        #expect(deck.tasks.count == 2)
        #expect(deck.tasks.map(\.id) == ["pt-a1b2c3d4e5", "pt-0f9e8d7c6b"])
        #expect(deck.tasks.map(\.title) == [agenda.title, quotes.title])
        #expect(!deck.tasks.contains { $0.title == reminder.title })
        // The proposals alone would have been three cards: they are never the deck.
        #expect(Deck.proposed(args).count == 3)
    }

    @Test("a running, failed, refused or unanswered call is not actionable")
    func onlyAFinishedAdmittedCallDraws() {
        let args = arguments([proposal(agenda), proposal(quotes)])
        let result = answer([admittedCard("pt-a1b2c3d4e5", agenda), admittedCard("pt-0f9e8d7c6b", quotes)])
        #expect(Deck.parse(deckCall(args, result: result)) != nil)

        // Running: the arguments are all there, and nothing is drawn (the plugin has not let anything through yet).
        #expect(Deck.parse(deckCall(args, result: nil, state: .running)) == nil)
        // Failed.
        #expect(Deck.parse(deckCall(args, result: result, state: .failed)) == nil)
        // A stored call with no result row yet reads as done: still nothing.
        #expect(Deck.parse(deckCall(args, result: nil, state: .done)) == nil)
        // Even a card left on a call that is running or failed is not drawn.
        var running = deckCall(args, result: result)
        running.state = .running
        #expect(Deck.parse(running) == nil)
        var failed = deckCall(args, result: result)
        failed.state = .failed
        #expect(Deck.parse(failed) == nil)
        // Refused by the plugin: off, or every card rejected.
        let refusals: [JSONValue] = [
            ["ok": false, "error": "No valid tasks to show.", "skipped": ["Blocked 'Send the reminder to the whole list'."]],
            ["ok": false, "error": "Proactivity is off."],
            ["ok": true, "intro": "Tasks I could help with:", "shown": 0, "tasks": []],
            ["ok": "true", "tasks": [admittedCard("pt-a1b2c3d4e5", agenda)]],
            ["tasks": [admittedCard("pt-a1b2c3d4e5", agenda)]],
            "Error: the tool timed out",
            .null,
        ]
        for refusal in refusals { #expect(Deck.parse(deckCall(args, result: refusal)) == nil) }
        // Another tool's call with the same words is no deck.
        var other = deckCall(args, result: result)
        other.name = "web_search"
        #expect(Deck.parse(other) == nil)
    }

    @Test("an admitted card needs a usable id, a title and a pitch; four at most; each once")
    func serverRowsAreChecked() throws {
        let extra = Words(title: "Sort the inbox labels", pitch: "Twelve labels are unused since spring and can be merged.", plan: "List them.")
        let more = Words(title: "Book the room for the workshop", pitch: "The workshop on the 14th has no room yet.", plan: "Find rooms.")
        let result = answer([
            admittedCard("pt-a1b2c3d4e5", agenda),
            admittedCard("pt-a1b2c3d4e5", quotes),               // the same id twice: once
            admittedCard("pt bad]id", quotes),                    // would break the Start mark
            admittedCard("pt-0f9e8d7c6b", Words(title: "", pitch: quotes.pitch, plan: "")),   // no title
            admittedCard("pt-1111111111", quotes),
            admittedCard("pt-2222222222", extra),
            admittedCard("pt-3333333333", more),
            admittedCard("pt-4444444444", reminder),              // a fifth card
        ])
        let deck = try #require(Deck.parse(deckCall([:], result: result)))
        #expect(deck.tasks.map(\.id) == ["pt-a1b2c3d4e5", "pt-1111111111", "pt-2222222222", "pt-3333333333"])
        #expect(deck.tasks.count == Deck.maxTasks)
    }

    // MARK: hermes-hq-proactive 0.5.0 (the result has no pitch)

    @Test("0.5.0: the result's card ids pick the proposals, so a rejected proposal stays out")
    func oldResultIntersectsTheProposals() throws {
        let args = arguments([proposal(agenda, category: "pre_event"), proposal(reminder), proposal(quotes, icon: "compare")],
                             intro: "A few things I can take on:")
        let result: JSONValue = ["ok": true, "intro": "A few things I can take on:", "shown": 2,
                                 "tasks": [oldCard(agendaPythonId, agenda, category: "pre_event"), oldCard(quotesPythonId, quotes, icon: "compare")],
                                 "skipped": ["Blocked 'Send the reminder to the whole list': it would send a message."],
                                 "note": "Cards are now visible in the user's chat with Start and Hide buttons."]
        let deck = try #require(Deck.parse(deckCall(args, result: result)))
        #expect(deck.intro == "A few things I can take on:")
        #expect(deck.tasks.map(\.id) == [agendaPythonId, quotesPythonId])
        #expect(deck.tasks.map(\.pitch) == [agenda.pitch, quotes.pitch])
        #expect(deck.tasks.map(\.actionPrompt) == [agenda.plan, quotes.plan])
        #expect(deck.tasks[0].category == "pre_event")
        #expect(deck.tasks[1].icon == "compare")
        #expect(!deck.tasks.contains { $0.id == reminderPythonId || $0.title == reminder.title })
    }

    @Test("0.5.0: a card whose id this app works out differently is found by its title and keeps the server's id")
    func oldResultPairsByTitleWhenTheIdDrifts() throws {
        let args = arguments([proposal(agenda), proposal(quotes)])
        // The plugin's id for the first card is not the one this app computes (as with words Swift lower-cases
        // differently from Python).
        let result = answer([oldCard("pt-5e44e0d1ff", agenda), oldCard(quotesPythonId, quotes)])
        let deck = try #require(Deck.parse(deckCall(args, result: result)))
        #expect(deck.tasks.map(\.id) == ["pt-5e44e0d1ff", quotesPythonId])
        #expect(deck.tasks[0].pitch == agenda.pitch)
    }

    @Test("0.5.0: a result card with no proposal behind it, or two proposals it could be, is not drawn")
    func oldResultNeverGuesses() {
        // The plugin names a card the arguments do not hold: there are no words to draw.
        let stranger = answer([oldCard("pt-9999999999", Words(title: "Renew the parking permit", pitch: "", plan: ""))])
        #expect(Deck.parse(deckCall(arguments([proposal(agenda)]), result: stranger)) == nil)
        // Two proposals share a title and neither id matches: which one was admitted is not known.
        var twin = agenda
        twin.pitch = "A different pitch under the same title, also long enough to count."
        let ambiguous = answer([oldCard("pt-5e44e0d1ff", agenda)])
        #expect(Deck.parse(deckCall(arguments([proposal(agenda), proposal(twin)]), result: ambiguous)) == nil)
        // No arguments left: a 0.5.0 result alone has nothing to show.
        #expect(Deck.parse(deckCall([:], result: answer([oldCard(agendaPythonId, agenda)]))) == nil)
    }

    // MARK: A stored result the history page cut short

    @Test("a cut stored result draws only when it still proves every proposal was admitted")
    func cutStoredResult() throws {
        let args = arguments([proposal(agenda), proposal(quotes)])
        let whole = ChatJSON.stringify(answer([admittedCard("pt-a1b2c3d4e5", agenda), admittedCard("pt-0f9e8d7c6b", quotes)]))
        // The history endpoint keeps the first characters of a result over 16 KB and adds this note.
        func cut(_ head: String) -> JSONValue { .string(head + "\n[Open details to load full tool output]") }
        let allShown = #"{"ok": true, "intro": "Tasks I could help with:", "shown": 2, "tasks": [{"card_id": "pt-a1b2c3d4e5", "title": "Draft the ag"#
        let deck = try #require(Deck.parse(deckCall(args, result: cut(allShown))))
        #expect(deck.tasks.map(\.title) == [agenda.title, quotes.title])
        #expect(deck.tasks.map(\.id) == [agendaPythonId, quotesPythonId])

        // Fewer shown than proposed: one was left out and the cut hides which.
        let three = arguments([proposal(agenda), proposal(reminder), proposal(quotes)])
        #expect(Deck.parse(deckCall(three, result: cut(allShown))) == nil)
        // Refused, or not this result's own count.
        #expect(Deck.parse(deckCall(args, result: cut(#"{"ok": false, "error": "No valid tasks to show.", "shown": 2, "#))) == nil)
        #expect(Deck.parse(deckCall(args, result: cut(#"{"ok": true, "tasks": [{"card_id": "pt-a1b2c3d4e5", "pitch": "\"shown\": 2, "#))) == nil)
        #expect(Deck.parse(deckCall(args, result: cut(String(whole.prefix(40))))) == nil)
        #expect(Deck.parse(deckCall([:], result: cut(allShown))) == nil)
    }

    // MARK: Source caption

    @Test("source is read from the result, tidied, and absent when the plugin sends none")
    func sourceParsing() throws {
        func source(_ value: JSONValue?) throws -> String? {
            var card = admittedCard("pt-a1b2c3d4e5", agenda).object ?? [:]
            card["source"] = value
            return try #require(Deck.parse(deckCall([:], result: answer([.object(card)])))).tasks[0].source
        }
        #expect(try source("Calendar · Thu 10:00") == "Calendar · Thu 10:00")
        #expect(try source("  Calendar ·\n Thu 10:00  ") == "Calendar · Thu 10:00")
        #expect(try source(nil) == nil)
        #expect(try source(.null) == nil)
        #expect(try source("   ") == nil)
        #expect(try source(.number(7)) == nil)
        #expect(try source(.string(String(repeating: "x", count: 200)))?.count == 80)
        // A 0.5.0 proposal may carry one too.
        var withSource = proposal(agenda).object ?? [:]
        withSource["source"] = "Notes · Monday"
        let old = try #require(Deck.parse(deckCall(arguments([.object(withSource)]), result: answer([oldCard(agendaPythonId, agenda)]))))
        #expect(old.tasks[0].source == "Notes · Monday")
    }

    @Test("the card's header says where the task came from, or the deck's intro without one, at the same height")
    @MainActor func sourceCaptionOnTheCard() throws {
        let with = Deck.Deck(id: "d1", intro: Deck.defaultIntro, tasks: [task("pt-1111111111", agenda, source: "Calendar · Thu 10:00")])
        let without = Deck.Deck(id: "d2", intro: Deck.defaultIntro, tasks: [task("pt-1111111111", agenda)])
        let rowWith = ProactiveDeckRow(deck: with, rowId: "r1", messageId: "m1", startedIds: [], hiddenIds: [])
        let rowWithout = ProactiveDeckRow(deck: without, rowId: "r2", messageId: "m1", startedIds: [], hiddenIds: [])
        // Sized by the words (a short card is held at the least height either way).
        func tall(_ row: ProactiveDeckRow) -> ProactiveDeckRow {
            var row = row
            row.deck.tasks[0].pitch = String(repeating: agenda.pitch + " ", count: 4)
            return row
        }
        let gWith = ProactiveDeckLayout.geometry(tall(rowWith), gap: 8, width: 390, category: .large)
        let gWithout = ProactiveDeckLayout.geometry(tall(rowWithout), gap: 8, width: 390, category: .large)
        // [deck-polish] The source sits in the header row, so a card without one is no shorter.
        #expect(gWith.cardHeight == gWithout.cardHeight)

        let view = ProactiveDeckView(frame: CGRect(x: 0, y: 0, width: 390, height: gWith.totalHeight))
        view.configure(tall(rowWith), gWith)
        let caption = try #require(find("proactive.deck.source", in: view) as? UILabel)
        #expect(!caption.isHidden)
        #expect(caption.text == "Calendar · Thu 10:00")
        let bare = ProactiveDeckView(frame: CGRect(x: 0, y: 0, width: 390, height: gWithout.totalHeight))
        bare.configure(tall(rowWithout), gWithout)
        #expect((find("proactive.deck.source", in: bare) as? UILabel)?.text == "Tasks I could help with")
        // [deck-polish] In the header row, above the title, beside the badge.
        let title = try #require(find("proactive.deck.card", in: view)?.subviews.compactMap { $0 as? UILabel }.first { $0.text == agenda.title })
        #expect(caption.frame.maxY <= title.frame.minY)
        #expect(caption.frame.height > 0)
        // The spoken card says where it came from.
        guard case .prompt(let layout) = ProactiveDeckLayout.make(rowWith, gap: 8, width: 390, category: .large).content else {
            Issue.record("layout"); return
        }
        #expect(layout.accessibility.contains("Calendar · Thu 10:00"))

        view.configure(tall(rowWithout), gWithout)
        #expect(caption.text == "Tasks I could help with")
    }

    // MARK: The deferred-tool bridge (`tool_call`)

    @Test("ToolNow.unwrap takes every one-call shape of tool_call and never a batch")
    func unwrapsTheBridge() throws {
        let inner = arguments([proposal(agenda)])
        let innerValue = JSONValue.object(inner)
        let innerText = JSONValue.string(ChatJSON.stringify(innerValue))
        func args(_ json: JSONValue) -> [String: JSONValue] { json.object ?? [:] }

        let deckEntry: JSONValue = ["name": .string(Deck.tool), "arguments": innerValue]
        let search: JSONValue = ["name": "web_search", "arguments": ["query": "venues"]]

        // The tool called directly is not a bridge call.
        #expect(ToolNow.unwrap(Deck.tool, args: inner) == nil)

        let shapes: [(String, JSONValue)] = [
            ("calls: [one]", ["calls": [["name": .string(Deck.tool), "arguments": innerValue]]]),
            ("calls: [one], arguments as JSON text", ["calls": [["name": .string(Deck.tool), "arguments": innerText]]]),
            ("calls as one entry", ["calls": ["name": .string(Deck.tool), "arguments": innerValue]]),
            ("calls as JSON text", ["calls": .string(ChatJSON.stringify(JSONValue.array([deckEntry])))]),
            ("{name, arguments} at the top", ["name": .string(Deck.tool), "arguments": innerValue]),
            ("{name, arguments} at the top, arguments as JSON text", ["name": .string(Deck.tool), "arguments": innerText]),
            ("a padded name", ["calls": [["name": .string("  \(Deck.tool) "), "arguments": innerValue]]]),
        ]
        for (label, shape) in shapes {
            let found = try #require(ToolNow.unwrap("tool_call", args: args(shape)), "\(label)")
            #expect(found.name == Deck.tool, "\(label)")
            #expect(found.args == inner, "\(label)")
        }

        // Several calls are never unwrapped: not the deck beside another tool, not the deck twice.
        #expect(ToolNow.unwrap("tool_call", args: args(["calls": [deckEntry, search]])) == nil)
        #expect(ToolNow.unwrap("tool_call", args: args(["calls": [search, deckEntry]])) == nil)
        #expect(ToolNow.unwrap("tool_call", args: args(["calls": [deckEntry, deckEntry]])) == nil)
        #expect(ToolNow.unwrap("tool_call", args: args(["calls": .string(ChatJSON.stringify(JSONValue.array([deckEntry, search])))])) == nil)
        // A batch with a stray top-level name is still a batch.
        #expect(ToolNow.unwrap("tool_call", args: args(["calls": [deckEntry, search], "name": .string(Deck.tool), "arguments": innerValue])) == nil)
        // Nothing to unwrap.
        #expect(ToolNow.unwrap("tool_call", args: args(["calls": []])) == nil)
        #expect(ToolNow.unwrap("tool_call", args: args(["calls": [["name": "", "arguments": innerValue]]])) == nil)
        #expect(ToolNow.unwrap("tool_call", args: args(["calls": [["name": "tool_call", "arguments": ["calls": [deckEntry]]]]])) == nil)
        #expect(ToolNow.unwrap("tool_call", args: args(["calls": "not json"])) == nil)
        #expect(ToolNow.unwrap("tool_call", args: [:]) == nil)
        #expect(ToolNow.unwrap("web_search", args: args(["name": .string(Deck.tool), "arguments": innerValue])) == nil)
        // The row's words for a batch are unchanged.
        #expect(ToolNow.phrase("tool_call", args: args(["calls": [deckEntry, search]])) == "running 2 tools")
    }

    /// A stored page: the bot's words, its call, and (when given) the call's result row.
    private func stored(call name: String, arguments: JSONValue, result: JSONValue?, resultName: String = Deck.tool) -> [JSONValue] {
        var rows: [JSONValue] = [
            ["id": 1, "role": "user", "content": "[Cronjob \"Proactivity\" output — scheduled job, not the user.]\n\nCheck-in"],
            ["id": 2, "role": "assistant", "content": "Good morning. Thursday's review still has no agenda.",
             "tool_calls": [["id": "call_deck", "type": "function",
                             "function": ["name": .string(name), "arguments": .string(ChatJSON.stringify(arguments))]]]],
        ]
        if let result {
            rows.append(["id": 3, "role": "tool", "tool_call_id": "call_deck", "tool_name": .string(resultName),
                         "content": .string(ChatJSON.stringify(result))])
        }
        return rows
    }

    private func deckCalls(_ page: HydratedPage) -> [ToolCall] {
        page.messages.flatMap(\.parts).compactMap { if case .tool(let c) = $0 { return c } else { return nil } }
    }

    @Test("a stored chat draws the admitted deck, direct or through any one-call tool_call shape")
    func storedHistory() throws {
        let inner = JSONValue.object(arguments([proposal(agenda), proposal(reminder), proposal(quotes)]))
        let result = answer([admittedCard("pt-a1b2c3d4e5", agenda, source: "Calendar · Thu 10:00"), admittedCard("pt-0f9e8d7c6b", quotes)],
                            skipped: ["Blocked 'Send the reminder to the whole list'."])
        let shapes: [(String, JSONValue)] = [
            (Deck.tool, inner),
            ("tool_call", ["calls": [["name": .string(Deck.tool), "arguments": inner]]]),
            ("tool_call", ["calls": [["name": .string(Deck.tool), "arguments": .string(ChatJSON.stringify(inner))]]]),
            ("tool_call", ["name": .string(Deck.tool), "arguments": inner]),
        ]
        for (name, shape) in shapes {
            let calls = deckCalls(Hydration.fold(stored(call: name, arguments: shape, result: result)))
            let call = try #require(calls.first, "\(name)")
            #expect(calls.count == 1)
            #expect(call.name == Deck.tool)
            #expect(call.state == .done)
            let deck = try #require(Deck.parse(call))
            #expect(deck.tasks.map(\.id) == ["pt-a1b2c3d4e5", "pt-0f9e8d7c6b"])
            #expect(deck.tasks[0].source == "Calendar · Thu 10:00")
            #expect(deck.tasks[1].actionPrompt == quotes.plan)
        }
        // No result row yet: the call is there, the deck is not.
        let waiting = deckCalls(Hydration.fold(stored(call: Deck.tool, arguments: inner, result: nil)))
        #expect(waiting.count == 1)
        let waitingCall = try #require(waiting.first)
        #expect(Deck.parse(waitingCall) == nil)
        // Refused.
        let refused = deckCalls(Hydration.fold(stored(call: Deck.tool, arguments: inner, result: ["ok": false, "error": "No valid tasks to show."])))
        let refusedCall = try #require(refused.first)
        #expect(Deck.parse(refusedCall) == nil)
        // The deck beside another tool in one tool_call stays a tool_call: no deck from it.
        let batch: JSONValue = ["calls": [["name": .string(Deck.tool), "arguments": inner], ["name": "web_search", "arguments": ["query": "venues"]]]]
        let mixed = deckCalls(Hydration.fold(stored(call: "tool_call", arguments: batch, result: result, resultName: "tool_call")))
        #expect(mixed.map(\.name) == ["tool_call"])
        #expect(mixed.allSatisfy { Deck.parse($0) == nil })
    }

    @Test("a four-card result at the plugin's longest is kept whole from a stored row")
    func longestResultSurvivesTheStoredRow() throws {
        let cards: [JSONValue] = (1...4).map { n in
            let w = Words(title: String(("\(n) " + String(repeating: "Draft the plan. ", count: 8)).prefix(90)),
                          pitch: String(String(repeating: "The dates and the numbers behind it. ", count: 12).prefix(320)),
                          plan: String(String(repeating: "Read the notes, then write it up. ", count: 60).prefix(1600)))
            return admittedCard("pt-\(n)\(n)\(n)\(n)\(n)\(n)\(n)\(n)\(n)\(n)", w, source: "Calendar · Thu 10:00")
        }
        let result = answer(cards)
        #expect(ChatJSON.stringify(result).utf8.count > 8_000)
        let call = try #require(deckCalls(Hydration.fold(stored(call: Deck.tool, arguments: .object(arguments([])), result: result))).first)
        let deck = try #require(Deck.parse(call))
        #expect(deck.tasks.count == 4)
        #expect(deck.tasks.allSatisfy { $0.actionPrompt.count == 1600 && $0.pitch.count == 320 && $0.title.count == 90 })
        // The Start message names the card and carries the plan's opening.
        #expect(Deck.startMessage(deck.tasks[3]).hasPrefix("[Hermes HQ proactive pt-4444444444: start]\n4 Draft the plan."))
    }

    // MARK: Start trigger and transcript state

    @Test("startMessage round-trips cleanly and strips mark and plan from bubbleWords")
    func startMessageAndBubbleWords() {
        let card = task("pt-a1b2c3d4e5", agenda)
        let msg = Deck.startMessage(card)
        #expect(msg.hasPrefix("[Hermes HQ proactive pt-a1b2c3d4e5: start]"))
        #expect(Deck.action(in: msg)?.id == "pt-a1b2c3d4e5")
        #expect(Deck.action(in: msg)?.kind == "start")
        #expect(Deck.bubbleWords(msg) == agenda.title)
        #expect(Deck.bubbleWords("Just a normal message") == nil)

        let userMsg = ChatMessage(id: "u1", role: .user, parts: [.text(msg)], timestamp: nil, isStreaming: false, isPending: false, error: nil)
        #expect(Deck.startedIds([userMsg]) == ["pt-a1b2c3d4e5"])
        #expect(Deck.startedIds([], queued: [msg]) == ["pt-a1b2c3d4e5"])
    }

    @Test("parses remote task states JSON")
    func parsesRemoteStates() {
        let json = #"{"ok":true,"states":{"pt-1111111111":"started","pt-2222222222":"hidden","pt-3333333333":"pending","pt-4444444444":7}}"#
        let parsed = Deck.parseStatesResponse(Data(json.utf8))
        #expect(parsed["pt-1111111111"] == .started)
        #expect(parsed["pt-2222222222"] == .hidden)
        #expect(parsed["pt-3333333333"] == .pending)
        #expect(parsed["pt-4444444444"] == nil)
        #expect(parsed.count == 3)
    }

    // MARK: Unicode

    @Test("emoji and decomposed accents: the server's card id and the words arrive untouched")
    func unicodeCardsKeepTheServerId() throws {
        // "café" with the accent as its own scalar, a family emoji, and capitals whose last letter Python lower-cases
        // to a final sigma. The plugin's id for it is pt-8a67890430.
        let exotic = Words(title: "Plan the cafe\u{301} visit 🧑‍🍳 for ΟΔΟΣ",
                           pitch: "Re\u{301}sume\u{301} notes say the cafe\u{301} opens at 9. 👩‍👩‍👧 I can draft the plan.",
                           plan: "Draft the cafe\u{301} plan 🧑‍🍳.")
        let serverId = "pt-8a67890430"
        let deck = try #require(Deck.parse(deckCall(arguments([proposal(exotic)]), result: answer([admittedCard(serverId, exotic, source: "Notes · café ☕️")]))))
        let card = deck.tasks[0]
        #expect(scalars(card.id) == scalars(serverId))
        // Scalar for scalar: nothing was composed, folded or cut inside a character.
        #expect(scalars(card.title) == scalars(exotic.title))
        #expect(scalars(card.pitch) == scalars(exotic.pitch))
        #expect(scalars(card.actionPrompt) == scalars(exotic.plan))
        #expect(card.source == "Notes · café ☕️")
        #expect(card.title.unicodeScalars.contains("\u{301}"))
        // The Start mark names the server's id, and reads back as it.
        let mark = Deck.startMessage(card)
        #expect(scalars(Deck.action(in: mark)?.id ?? "") == scalars(serverId))
        #expect(Deck.bubbleWords(mark) == exotic.title)

        // 0.5.0: whatever id this app would compute for these words, the card is paired and keeps the server's.
        let old = try #require(Deck.parse(deckCall(arguments([proposal(exotic)]), result: answer([oldCard(serverId, exotic)]))))
        #expect(scalars(old.tasks[0].id) == scalars(serverId))
        #expect(scalars(old.tasks[0].pitch) == scalars(exotic.pitch))

        // Kept in the transcript cache scalar for scalar.
        let call = deckCall([:], result: answer([admittedCard(serverId, exotic, source: "Notes · café ☕️")]))
        let message = ChatMessage(id: "m1", role: .assistant, parts: [.tool(call)], timestamp: nil, rowId: 1)
        let back = try TranscriptEntry.decode(TranscriptEntry(messages: [message], meta: [:], savedAt: Date()).encoded())
        guard case .tool(let cached) = back.messages[0].parts[0] else { Issue.record("parts"); return }
        let again = try #require(Deck.parse(cached))
        #expect(scalars(again.tasks[0].id) == scalars(serverId))
        #expect(scalars(again.tasks[0].title) == scalars(exotic.title))
        #expect(again == deck)
    }

    // MARK: The check-in's hand-off header

    @Test("the Proactivity check-in's cron header is read whole and from an 80-character preview")
    func cronHeaders() throws {
        let short = "[Cronjob \"Proactivity\" output — scheduled job, not the user.]\n\nCheck-in"
        let long = "[Cronjob \"Proactivity\" output — scheduled job, not the user. Review it, act on anything that needs action, "
            + "and summarize for the chat.]\n\nCheck-in"
        for text in [short, long] {
            let parsed = try #require(CronDeliveries.parse(text))
            #expect(parsed.job == "Proactivity")
            #expect(parsed.body == "Check-in")
            #expect(CronDeliveries.mayBeCron(text))
            let whole = try #require(CronDeliveries.preview(text))
            #expect(whole.job == "Proactivity")
            #expect(whole.body == "Check-in")
        }
        // The gateway cuts a list preview at 80 characters. The short header fits whole.
        #expect(short.count <= 80)
        let shortCut = try #require(CronDeliveries.preview(String(short.prefix(80))))
        #expect(shortCut.job == "Proactivity")
        #expect(shortCut.body == "Check-in")
        // The long one is cut inside the wrapper: the job is still named, and none of the wrapper is shown as words.
        let longCut = String(long.prefix(80))
        #expect(!longCut.contains("]"))
        let cut = try #require(CronDeliveries.preview(longCut))
        #expect(cut.job == "Proactivity")
        #expect(cut.body == nil)
        // A preview on one line (new lines flattened to spaces).
        let flat = try #require(CronDeliveries.preview(String(short.replacingOccurrences(of: "\n\n", with: " ").prefix(80))))
        #expect(flat.job == "Proactivity")
        #expect(flat.body == "Check-in")
        let flatLong = try #require(CronDeliveries.preview(String(long.replacingOccurrences(of: "\n\n", with: " ").prefix(80))))
        #expect(flatLong.job == "Proactivity")
        #expect(flatLong.body == nil)
    }

    // MARK: Layout and rows

    @Test("a swipe uncovers a labeled lane behind the card: Start on the left, Hide on the right, never over the card")
    @MainActor func swipeRevealsLabeledLane() throws {
        let deck = Deck.Deck(id: "d1", intro: Deck.defaultIntro, tasks: [task("pt-1111111111", agenda), task("pt-2222222222", quotes)])
        let row = ProactiveDeckRow(deck: deck, rowId: "r1", messageId: "m1", startedIds: [], hiddenIds: [])
        let g = ProactiveDeckLayout.geometry(row, gap: 8, width: 390, category: .large)
        let view = ProactiveDeckView(frame: CGRect(x: 0, y: 0, width: 390, height: g.totalHeight))
        view.configure(row, g)
        let lane = try #require(find("proactive.deck.reveal", in: view))
        let label = try #require(find("proactive.deck.reveal.label", in: view) as? UILabel)
        #expect(lane.alpha == 0)
        #expect(lane.frame == find("proactive.deck.card", in: view)?.frame)

        let far = ProactiveDeckView.swipeDistance + 30
        view.updateReveal(dx: far)
        #expect(label.text == "Start")
        #expect(lane.alpha == 1 && label.alpha == 1)
        #expect(label.frame.minX >= 0 && label.frame.maxX <= far)   // in the space the card left, not on it
        view.updateReveal(dx: -far)
        #expect(label.text == "Hide")
        #expect(label.frame.minX >= lane.bounds.width - far && label.frame.maxX <= lane.bounds.width)
        // Short of the distance that counts, the lane is faint; past it, solid.
        view.updateReveal(dx: ProactiveDeckView.swipeDistance - 20)
        let fill = try #require(lane.subviews.first)
        let faint = fill.backgroundColor?.cgColor.alpha ?? 1
        view.updateReveal(dx: far)
        #expect(faint < (fill.backgroundColor?.cgColor.alpha ?? 0))
        #expect(lane.backgroundColor?.cgColor.alpha == 1)   // opaque base: the peeking cards never show through
        // A sliver: the words wait until there is room for them.
        view.updateReveal(dx: 14)
        #expect(label.alpha < 0.2)
        // [deck-spring] The first deck's flick never plays under tests. It swings out far enough for Start to be read,
        // stays short of a real swipe, comes back past the middle far enough to hint at Hide, and settles.
        #expect(!ProactiveDeckView.swipeHintDue)
        let flick = ProactiveDeckView.springReach(speed: ProactiveDeckView.flickSpeed)
        #expect(flick.out >= 56 && flick.out < ProactiveDeckView.swipeDistance)
        #expect(flick.back < -6 && flick.back > -30)
        let bump = ProactiveDeckView.springReach(speed: ProactiveDeckView.tapSpeed)
        #expect(bump.out > 20 && bump.out < flick.out)
        var x: CGFloat = 0, v = ProactiveDeckView.flickSpeed
        for _ in 0..<240 { (x, v) = ProactiveDeckView.springStep(x: x, v: v, dt: 1.0 / 120) }   // two seconds
        #expect(abs(x) < 0.3 && abs(v) < 6)
    }

    @Test("layout transitions cleanly from stacked deck to compact settled pill")
    @MainActor func layoutDeckAndSettled() {
        let t1 = task("pt-1111111111", agenda), t2 = task("pt-2222222222", quotes)
        let deck = Deck.Deck(id: "d1", intro: "Tasks I could help with:", tasks: [t1, t2])

        let activeRow = ProactiveDeckRow(deck: deck, rowId: "r1", messageId: "m1", startedIds: [], hiddenIds: [])
        #expect(activeRow.pendingTasks.count == 2)
        let activeGeom = ProactiveDeckLayout.geometry(activeRow, gap: 8, width: 390, category: .large)
        #expect(activeGeom.settledFrame == nil)
        #expect(activeGeom.stackPeekHeight > 0)
        // [deck-polish] Laid out as the other cards: no intro bubble, Start trailing with Hide before it, under a
        // hairline, inside the card.
        #expect(activeGeom.introFrame == .zero)
        #expect(activeGeom.startFrame.maxX == activeGeom.deckFrame.width - ProactiveDeckLayout.padH)
        #expect(activeGeom.hideFrame.maxX < activeGeom.startFrame.minX)
        #expect(activeGeom.hideFrame.minY == activeGeom.startFrame.minY)
        #expect(activeGeom.dividerY < activeGeom.startFrame.minY)
        #expect(activeGeom.startFrame.maxY == activeGeom.cardHeight - ProactiveDeckLayout.padV)
        #expect(activeGeom.startFrame.height >= 44)
        // At accessibility sizes they stack, Start first, full width.
        let big = ProactiveDeckLayout.geometry(activeRow, gap: 8, width: 390, category: .accessibilityExtraExtraLarge)
        #expect(big.startFrame.width == big.hideFrame.width && big.startFrame.maxY < big.hideFrame.minY)

        let settledRow = ProactiveDeckRow(deck: deck, rowId: "r1", messageId: "m1", startedIds: ["pt-1111111111"], hiddenIds: ["pt-2222222222"])
        #expect(settledRow.allHandled)
        let settledGeom = ProactiveDeckLayout.geometry(settledRow, gap: 8, width: 390, category: .large)
        #expect(settledGeom.settledFrame != nil)
        #expect(settledGeom.totalHeight < 70)
        #expect(ProactiveDeckLayout.settledLabel(for: settledRow) == "Started: \(agenda.title) · 1 hidden")
    }

    @Test("the settled pill says what happened, in the singular for one card, and VoiceOver says the same")
    @MainActor func settledLabels() {
        let t1 = task("pt-1111111111", agenda), t2 = task("pt-2222222222", quotes), t3 = task("pt-3333333333", reminder)
        let one = Deck.Deck(id: "d1", intro: Deck.defaultIntro, tasks: [t1])
        let three = Deck.Deck(id: "d3", intro: Deck.defaultIntro, tasks: [t1, t2, t3])
        let label = ProactiveDeckLayout.settledLabel(for:)
        let oneHidden = ProactiveDeckRow(deck: one, rowId: "r", messageId: "m", startedIds: [], hiddenIds: [t1.id])
        #expect(label(oneHidden) == "Task hidden")
        let twoHidden = ProactiveDeckRow(deck: three, rowId: "r", messageId: "m", startedIds: [], hiddenIds: [t1.id, t2.id],
                                         expiredIds: [t3.id])
        #expect(label(twoHidden) == "Tasks hidden")
        let mixed = ProactiveDeckRow(deck: three, rowId: "r", messageId: "m", startedIds: [t1.id], hiddenIds: [t2.id, t3.id])
        #expect(label(mixed) == "Started: \(agenda.title) · 2 hidden")
        guard case .prompt(let layout) = ProactiveDeckLayout.make(mixed, gap: 8, width: 390, category: .large).content else {
            Issue.record("expected a prompt layout"); return
        }
        #expect(layout.accessibility == label(mixed))
        // Nothing done and nothing left: the plugin let them lapse. No Start anywhere.
        let lapsed = ProactiveDeckRow(deck: one, rowId: "r", messageId: "m", startedIds: [], hiddenIds: [], expiredIds: [t1.id])
        #expect(lapsed.pendingTasks.isEmpty)
        #expect(label(lapsed) == "No longer current")
        #expect(ProactiveDeckLayout.geometry(lapsed, gap: 8, width: 390, category: .large).settledFrame != nil)
        // Right after the last Hide, "Hidden · Fewer like this" stands in the settled pill's place, with Undo only when
        // the Hide can be taken back.
        var held = oneHidden
        held.undoId = t1.id
        let g = ProactiveDeckLayout.geometry(held, gap: 8, width: 390, category: .large)
        #expect(g.undoFrame != nil && g.undoFrame == g.settledFrame)
        #expect(ProactiveDeckLayout.undoLabel(held) == "Hidden · Fewer like this")
        held.canUndo = true
        #expect(ProactiveDeckLayout.undoLabel(held) == "Hidden · Fewer like this · Undo")
        guard case .prompt(let heldLayout) = ProactiveDeckLayout.make(held, gap: 8, width: 390, category: .large).content else {
            Issue.record("expected a prompt layout"); return
        }
        #expect(heldLayout.accessibility == "Hidden · Fewer like this · Undo")
        // With cards left, the Undo sits at the end of the card's header row: the deck doesn't move when it comes or goes.
        var active = ProactiveDeckRow(deck: three, rowId: "r", messageId: "m", startedIds: [], hiddenIds: [t1.id])
        let plain = ProactiveDeckLayout.geometry(active, gap: 8, width: 390, category: .large)
        #expect(plain.undoFrame == nil)
        active.undoId = t1.id
        let withUndo = ProactiveDeckLayout.geometry(active, gap: 8, width: 390, category: .large)
        let undo = withUndo.undoFrame
        #expect(undo != nil)
        #expect(withUndo.deckFrame == plain.deckFrame)
        #expect((undo?.minY ?? -1) >= withUndo.deckFrame.minY)
        #expect((undo?.maxY ?? .infinity) < withUndo.deckFrame.minY + ProactiveDeckLayout.padV + withUndo.headerHeight + 6)
        #expect((undo?.maxX ?? .infinity) <= withUndo.deckFrame.maxX)
        #expect(withUndo.totalHeight == plain.totalHeight)
    }

    private func deckRows(_ messages: [ChatMessage], input states: ProactiveDeckRowsInput = .init(), running: Bool = false) -> [ProactiveDeckRow] {
        var input = ChatRowBuilder.Input(messages: messages, isRunning: running, botName: "Otto", expanded: [], now: Date(), scope: "t", modelName: nil)
        input.proactiveDecks = states
        return ChatRowBuilder.build(input).compactMap { row -> ProactiveDeckRow? in
            guard case .prompt(let p) = row.kind, case .proactiveDeck(let d) = p.kind else { return nil }
            return d
        }
    }

    private func checkIn(_ call: ToolCall, streaming: Bool = false) -> ChatMessage {
        ChatMessage(id: "m1", role: .assistant, parts: [.text("Good morning. Thursday's review still has no agenda."), .tool(call)],
                    timestamp: nil, isStreaming: streaming, isPending: false, error: nil)
    }

    @Test("ChatRowBuilder renders deck row, advances started card, and shows clean title bubble")
    @MainActor func chatRowsEmitDeckAndCleanStartBubble() throws {
        let args = arguments([proposal(agenda), proposal(quotes)])
        let call = deckCall(args, result: answer([admittedCard("pt-a1b2c3d4e5", agenda), admittedCard("pt-0f9e8d7c6b", quotes)]))
        let deck = try #require(Deck.parse(call))
        let startMsg = Deck.startMessage(deck.tasks[0])
        let userReply = ChatMessage(id: "m2", role: .user, parts: [.text(startMsg)], timestamp: nil, isStreaming: false, isPending: false, error: nil)
        let messages = [checkIn(call), userReply]

        var input = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Otto", expanded: [], now: Date(), scope: "t", modelName: nil)
        input.proactiveDecks = ProactiveDeckRowsInput(startedIds: Deck.startedIds(messages), hiddenIds: [])
        let rows = ChatRowBuilder.build(input)

        // Assistant deck row exists and advanced past Card 1 to Card 2.
        let deckRow = rows.compactMap { row -> ProactiveDeckRow? in
            guard case .prompt(let p) = row.kind, case .proactiveDeck(let d) = p.kind else { return nil }
            return d
        }.first
        #expect(deckRow != nil)
        #expect(deckRow?.pendingTasks.count == 1)
        #expect(deckRow?.pendingTasks.first?.title == quotes.title)

        // User bubble displays clean title without the protocol marker or plan.
        let userBubbles = rows.compactMap { row -> String? in
            guard case .bubble(let b) = row.kind, b.mine else { return nil }
            return b.text
        }
        #expect(userBubbles == [agenda.title])
    }

    @Test("the chat draws no deck for a running, failed or rejected call, and only admitted cards for a finished one")
    @MainActor func chatRowsNeverShowUnadmittedCards() {
        let args = arguments([proposal(agenda), proposal(reminder), proposal(quotes)])
        let result = answer([admittedCard("pt-a1b2c3d4e5", agenda), admittedCard("pt-0f9e8d7c6b", quotes)])
        #expect(deckRows([checkIn(deckCall(args, result: nil, state: .running), streaming: true)], running: true).isEmpty)
        #expect(deckRows([checkIn(deckCall(args, result: result, state: .failed))]).isEmpty)
        #expect(deckRows([checkIn(deckCall(args, result: ["ok": false, "error": "No valid tasks to show."]))]).isEmpty)
        let drawn = deckRows([checkIn(deckCall(args, result: result))])
        #expect(drawn.count == 1)
        #expect(drawn.first?.deck.tasks.map(\.title) == [agenda.title, quotes.title])
    }

    @Test("ProactiveDeckView configures active deck and settled pill cleanly")
    @MainActor func deckViewConfiguresActiveAndSettled() {
        let deck = Deck.Deck(id: "d1", intro: "Tasks I could help with:", tasks: [task("pt-1111111111", agenda), task("pt-2222222222", quotes)])
        let activeRow = ProactiveDeckRow(deck: deck, rowId: "r1", messageId: "m1", startedIds: [], hiddenIds: [])
        let g = ProactiveDeckLayout.geometry(activeRow, gap: 8, width: 390, category: .large)

        let view = ProactiveDeckView(frame: CGRect(x: 0, y: 0, width: 390, height: g.totalHeight))
        view.configure(activeRow, g)
        view.layoutIfNeeded()

        let card = find("proactive.deck.card", in: view)
        let badge = find("proactive.deck.badge", in: view)
        let hideBtn = find("proactive.deck.hide", in: view)
        let startBtn = find("proactive.deck.start", in: view)
        #expect(card != nil && !card!.frame.isEmpty)
        #expect(badge != nil && !badge!.frame.isEmpty)
        #expect(card?.clipsToBounds == false)
        #expect(badge?.clipsToBounds == false)
        // [deck-polish] Flat, as the other chat cards.
        #expect(card?.layer.shadowOpacity == 0)
        #expect(badge?.layer.shadowOpacity == 0)
        #expect(hideBtn != nil && startBtn != nil)
        #expect(hideBtn!.frame.intersects(startBtn!.frame) == false)

        let settledRow = ProactiveDeckRow(deck: deck, rowId: "r1", messageId: "m1", startedIds: ["pt-1111111111"], hiddenIds: ["pt-2222222222"])
        let sg = ProactiveDeckLayout.geometry(settledRow, gap: 8, width: 390, category: .large)
        view.configure(settledRow, sg)
        #expect(view.accessibilityElements?.count == 1)
    }

    // MARK: Swipes

    @Test("a cancelled or failed pan always springs back; only a pan that ended can start or hide")
    func cancelledSwipeNeverCommits() {
        typealias View = ProactiveDeckView
        let far: CGFloat = 400, fast: CGFloat = 3000
        // Past both bars in either direction, and still nothing done.
        for state in [UIGestureRecognizer.State.cancelled, .failed] {
            for (x, v) in [(far, fast), (-far, -fast), (far, 0), (-far, 0), (0, fast), (0, -fast), (0, 0)] {
                #expect(View.swipe(state, translationX: x, velocityX: v) == .back)
            }
        }
        // Ended: far enough counts, in its own direction; so does a fast flick over at least half that way.
        #expect(View.swipe(.ended, translationX: View.swipeDistance + 1, velocityX: 0) == .start)
        #expect(View.swipe(.ended, translationX: View.swipeDistance / 2, velocityX: View.swipeSpeed + 1) == .start)
        #expect(View.swipe(.ended, translationX: -View.swipeDistance - 1, velocityX: 0) == .hide)
        #expect(View.swipe(.ended, translationX: -View.swipeDistance / 2, velocityX: -View.swipeSpeed - 1) == .hide)
        // A quick twitch with no real travel does nothing (the drag that peeks at message times, a flick while reading).
        #expect(View.swipe(.ended, translationX: 10, velocityX: View.swipeSpeed + 1) == .back)
        #expect(View.swipe(.ended, translationX: -10, velocityX: -View.swipeSpeed - 1) == .back)
        #expect(View.swipe(.ended, translationX: View.swipeDistance / 2 - 1, velocityX: View.swipeSpeed * 3) == .back)
        #expect(View.swipe(.ended, translationX: -View.swipeDistance / 2, velocityX: View.swipeSpeed * 3) == .back,
                "a flick against the drag")
        #expect(View.swipe(.ended, translationX: View.swipeDistance, velocityX: View.swipeSpeed) == .back)
        #expect(View.swipe(.ended, translationX: -40, velocityX: -100) == .back)
        // Under the finger the card only follows.
        #expect(View.swipe(.began, translationX: far, velocityX: fast) == .follow)
        #expect(View.swipe(.changed, translationX: -far, velocityX: -fast) == .follow)
        #expect(View.swipe(.possible, translationX: far, velocityX: fast) == .nothing)
    }

    @MainActor private struct Stage {
        let view: ProactiveDeckView
        let rowA: ProactiveDeckRow
        let rowB: ProactiveDeckRow
        let started = Box()
        let hidden = Box()

        @MainActor final class Box { var calls: [(row: String, task: String)] = [] }

        init() {
            let deckA = Deck.Deck(id: "pt-1111111111,pt-2222222222", intro: Deck.defaultIntro,
                                  tasks: [task("pt-1111111111", agenda), task("pt-2222222222", quotes)])
            let deckB = Deck.Deck(id: "pt-3333333333", intro: Deck.defaultIntro, tasks: [task("pt-3333333333", reminder)])
            rowA = ProactiveDeckRow(deck: deckA, rowId: "mA|pdeckA", messageId: "mA", startedIds: [], hiddenIds: [])
            rowB = ProactiveDeckRow(deck: deckB, rowId: "mB|pdeckB", messageId: "mB", startedIds: [], hiddenIds: [])
            view = ProactiveDeckView(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
            view.onStart = { [started] row, task in started.calls.append((row.rowId, task.id)); return true }
            view.onHide = { [hidden] row, task in hidden.calls.append((row.rowId, task.id)); return true }
            show(rowA)
        }

        func show(_ row: ProactiveDeckRow) {
            view.configure(row, ProactiveDeckLayout.geometry(row, gap: 8, width: 390, category: .large))
        }
    }

    @Test("a card that flew off sends its action once, for the row and card it left")
    @MainActor func flightLands() throws {
        let stage = Stage()
        let flight = try #require(stage.view.takeOff(start: true))
        #expect(flight == ProactiveDeckView.Flight(rowId: "mA|pdeckA", deckId: "pt-1111111111,pt-2222222222", taskId: "pt-1111111111", start: true))
        #expect(stage.view.takeOff(start: false) == nil, "one card in the air at a time")
        stage.view.land(flight, finished: true)
        #expect(stage.started.calls.map(\.row) == ["mA|pdeckA"])
        #expect(stage.started.calls.map(\.task) == ["pt-1111111111"])
        #expect(stage.hidden.calls.isEmpty)
        // The same ending reported twice does nothing more.
        stage.view.land(flight, finished: true)
        #expect(stage.started.calls.count == 1)

        // The same card drawn again mid-flight (a relayout) keeps its flight; Hide lands as Hide.
        let other = Stage()
        let hide = try #require(other.view.takeOff(start: false))
        other.show(other.rowA)
        #expect(other.view.flight == hide)
        other.view.land(hide, finished: true)
        #expect(other.hidden.calls.map(\.task) == ["pt-1111111111"])
        #expect(other.started.calls.isEmpty)
    }

    @Test("an interrupted fly-out sends nothing and leaves the card ready to try again")
    @MainActor func interruptedFlightSendsNothing() throws {
        let stage = Stage()
        let flight = try #require(stage.view.takeOff(start: true))
        stage.view.land(flight, finished: false)
        #expect(stage.started.calls.isEmpty && stage.hidden.calls.isEmpty)
        #expect(stage.view.flight == nil)
        // Not stuck: the card can leave again, and that one counts.
        let again = try #require(stage.view.takeOff(start: true))
        stage.view.land(again, finished: true)
        #expect(stage.started.calls.map(\.task) == ["pt-1111111111"])
    }

    @Test("a cell reused mid-flight never sends the old card's action for the new row")
    @MainActor func reusedCellSendsNothing() throws {
        // The view is handed another deck's row while the card is in the air.
        let reused = Stage()
        let flight = try #require(reused.view.takeOff(start: true))
        reused.show(reused.rowB)
        #expect(reused.view.flight == nil)
        reused.view.land(flight, finished: true)
        reused.view.land(flight, finished: false)
        #expect(reused.started.calls.isEmpty && reused.hidden.calls.isEmpty)
        // The new row's own card still works, and is reported as the new row's.
        let fresh = try #require(reused.view.takeOff(start: false))
        reused.view.land(fresh, finished: true)
        #expect(reused.hidden.calls.map(\.row) == ["mB|pdeckB"])
        #expect(reused.hidden.calls.map(\.task) == ["pt-3333333333"])

        // prepareForReuse (reset) with a card in the air.
        let reset = Stage()
        let lost = try #require(reset.view.takeOff(start: true))
        reset.view.reset()
        reset.view.land(lost, finished: true)
        #expect(reset.started.calls.isEmpty)

        // The same row rebuilt with another card on top (the first was started on another device meanwhile).
        let moved = Stage()
        let stale = try #require(moved.view.takeOff(start: false))
        var advanced = moved.rowA
        advanced.startedIds = ["pt-1111111111"]
        moved.show(advanced)
        moved.view.land(stale, finished: true)
        #expect(moved.hidden.calls.isEmpty && moved.started.calls.isEmpty)

        // The rule itself.
        typealias View = ProactiveDeckView
        let f = View.Flight(rowId: "mA|pdeckA", deckId: "pt-1111111111,pt-2222222222", taskId: "pt-1111111111", start: true)
        #expect(View.lands(f, finished: true, on: moved.rowA))
        #expect(!View.lands(f, finished: false, on: moved.rowA))
        #expect(!View.lands(f, finished: true, on: nil))
        #expect(!View.lands(f, finished: true, on: moved.rowB))
        #expect(!View.lands(f, finished: true, on: advanced))
        var otherRow = moved.rowA
        otherRow.rowId = "mC|pdeckC"
        #expect(!View.lands(f, finished: true, on: otherRow), "the same cards in another message's row")
        var otherDeck = moved.rowA
        otherDeck.deck.id = "pt-1111111111"
        #expect(!View.lands(f, finished: true, on: otherDeck))
    }

    // MARK: Started and hidden, here and on the plugin

    @Test("started wins over hidden, whichever came first and wherever it was done")
    func startedWins() {
        // Hidden here, then the plugin says started (it was started on another device).
        var states = Deck.States()
        let changed1 = states.hide("pt-1111111111")
        #expect(changed1)
        let changed2 = states.merge(["pt-1111111111": .started])
        #expect(changed2)
        #expect(states.started == ["pt-1111111111"])
        #expect(states.hidden.isEmpty)
        // Started here, then the plugin says hidden: still started, nothing changed.
        var kept = Deck.States()
        let changed3 = kept.start("pt-2222222222")
        #expect(changed3)
        let changed4 = kept.merge(["pt-2222222222": .hidden])
        #expect(!changed4)
        #expect(kept.started == ["pt-2222222222"])
        #expect(kept.hidden.isEmpty)
        // Hide after Start does nothing; Start after Hide un-hides.
        let changed5 = kept.hide("pt-2222222222")
        #expect(!changed5)
        var both = Deck.States(started: ["pt-3333333333"], hidden: ["pt-3333333333", "pt-4444444444"])
        #expect(both.started == ["pt-3333333333"])
        #expect(both.hidden == ["pt-4444444444"])
        let changed6 = both.start("pt-4444444444")
        #expect(changed6)
        #expect(both.hidden.isEmpty)
        // Pending from the plugin never undoes what was done here; the same record twice changes nothing.
        var local = Deck.States(hidden: ["pt-5555555555"])
        let changed7 = local.merge(["pt-5555555555": .pending])
        #expect(!changed7)
        #expect(local.hidden == ["pt-5555555555"])
        let changed8 = local.merge(["pt-6666666666": .hidden, "pt-7777777777": .started])
        #expect(changed8)
        let changed9 = local.merge(["pt-6666666666": .hidden, "pt-7777777777": .started])
        #expect(!changed9)
    }

    @Test("a card the plugin let lapse merges as expired, and only while nothing was done to it")
    func expiredMerge() {
        let body = #"{"states":{"pt-1111111111":"expired","pt-2222222222":"EXPIRED","pt-3333333333":"started"}}"#
        let parsed = Deck.parseStatesResponse(Data(body.utf8))
        #expect(parsed == ["pt-1111111111": .expired, "pt-2222222222": .expired, "pt-3333333333": .started])
        var states = Deck.States(started: ["pt-2222222222"], hidden: ["pt-4444444444"])
        var remote = parsed
        remote["pt-4444444444"] = .expired
        let changed = states.merge(remote)
        #expect(changed)
        #expect(states.expired == ["pt-1111111111"], "started and hidden stay as they were")
        #expect(states.started == ["pt-2222222222", "pt-3333333333"])
        #expect(states.hidden == ["pt-4444444444"])
        let again = states.merge(parsed)
        #expect(!again)
        // Started anywhere later still wins.
        let started = states.start("pt-1111111111")
        #expect(started)
        #expect(states.expired.isEmpty)
    }

    @Test("as many states are kept as the plugin returns: 500")
    func keepsFiveHundredStates() {
        #expect(Deck.statesLimit == 500)
        var states = Deck.States()
        var remote: [String: Deck.CardStatus] = [:]
        for n in 0..<500 { remote[String(format: "pt-%010d", n)] = n % 2 == 0 ? .started : .hidden }
        let changed10 = states.merge(remote)
        #expect(changed10)
        #expect(states.started.count == 250)
        #expect(states.hidden.count == 250)
        // All 500 of one kind are kept; the 501st pushes the oldest out.
        var hidden = Deck.States()
        for n in 0..<500 { hidden.hide(String(format: "pt-%010d", n)) }
        #expect(hidden.hidden.count == 500)
        #expect(hidden.hidden.first == "pt-0000000000")
        hidden.hide("pt-9999999999")
        #expect(hidden.hidden.count == 500)
        #expect(hidden.hidden.first == "pt-0000000001")
        #expect(hidden.hidden.last == "pt-9999999999")
    }

    @Test("what waits to be told to the plugin: once per card, a Start in place of a Hide, never a Hide after a Start")
    func waitingActions() {
        typealias Action = Deck.PendingAction
        var waiting: [Action] = []
        waiting = Deck.queueing(Action(id: "pt-1111111111", start: false), onto: waiting)
        waiting = Deck.queueing(Action(id: "pt-1111111111", start: false), onto: waiting)
        #expect(waiting == [Action(id: "pt-1111111111", start: false)])
        waiting = Deck.queueing(Action(id: "pt-2222222222", start: true), onto: waiting)
        waiting = Deck.queueing(Action(id: "pt-1111111111", start: true), onto: waiting)
        #expect(waiting == [Action(id: "pt-2222222222", start: true), Action(id: "pt-1111111111", start: true)])
        waiting = Deck.queueing(Action(id: "pt-2222222222", start: false), onto: waiting)
        #expect(waiting.count == 2)
        #expect(waiting.allSatisfy { $0.start })
        // Kept across launches as text.
        #expect(Action(stored: Action(id: "pt-1111111111", start: true).stored) == Action(id: "pt-1111111111", start: true))
        #expect(Action(stored: "hide:pt-2222222222") == Action(id: "pt-2222222222", start: false))
        #expect(Action(stored: "hide:pt bad]") == nil)
        #expect(Action(stored: "open:pt-2222222222") == nil)
        #expect(Action(stored: "nonsense") == nil)
    }

    private static func freshDefaults() -> UserDefaults {
        let name = "hq-proactive-deck-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("the store keeps what you did across launches, and started beats hidden in the rows")
    @MainActor func storeRowsInput() {
        let defaults = Self.freshDefaults()
        let store = ProactiveDeckStore(defaults: defaults)
        store.markHidden("pt-1111111111", scope: "account|otto")
        store.markHidden("pt-2222222222", scope: "account|otto")
        store.markStarted("pt-3333333333", scope: "account|otto")
        store.markHidden("pt-4444444444", scope: "account|ivy")
        var rows = store.rowsInput([], scope: "account|otto")
        #expect(rows.hiddenIds == ["pt-1111111111", "pt-2222222222"])
        #expect(rows.startedIds == ["pt-3333333333"])

        // The plugin says the first was started (on another device): it is started here too, and no longer hidden.
        #expect(store.mergeRemoteStates(["pt-1111111111": .started, "pt-3333333333": .hidden], scope: "account|otto"))
        rows = store.rowsInput([], scope: "account|otto")
        #expect(rows.startedIds == ["pt-1111111111", "pt-3333333333"])
        #expect(rows.hiddenIds == ["pt-2222222222"])
        // A Start in this chat's own messages beats a Hide kept here, before the plugin has said anything.
        let mark = ChatMessage(id: "u1", role: .user, parts: [.text(Deck.startMessage(task("pt-2222222222", quotes)))],
                               timestamp: nil, isStreaming: false, isPending: false, error: nil)
        rows = store.rowsInput([mark], scope: "account|otto")
        #expect(rows.startedIds.contains("pt-2222222222"))
        #expect(rows.hiddenIds.isEmpty)
        // And one waiting in the queue.
        let queued = store.rowsInput([], queued: [Deck.startMessage(task("pt-2222222222", quotes))], scope: "account|otto")
        #expect(queued.hiddenIds.isEmpty)
        // Each bot has its own.
        #expect(store.rowsInput([], scope: "account|ivy").hiddenIds == ["pt-4444444444"])
        #expect(store.rowsInput([], scope: "account|wren") == ProactiveDeckRowsInput())

        // A new launch reads the same.
        let relaunched = ProactiveDeckStore(defaults: defaults)
        #expect(relaunched.rowsInput([], scope: "account|otto") == store.rowsInput([], scope: "account|otto"))
        #expect(relaunched.states(scope: "account|otto").started == ["pt-3333333333", "pt-1111111111"])
    }

    @Test("a Hide goes to the plugin at once and shows its pill; only the newest has one, and Undo only when it can")
    @MainActor func storeHideShowsItsPill() async {
        let defaults = Self.freshDefaults()
        let store = ProactiveDeckStore(defaults: defaults)
        let client = FakeGatewayClient()
        client.onRest { _, _ in throw URLError(.notConnectedToInternet) }
        let scope = "account|otto"

        // No version known yet: hidden, told to the plugin (waiting, as there is no signal), the pill without Undo.
        var closed = 0
        store.hide("pt-1111111111", scope: scope, client: client, profile: "otto") { closed += 1 }
        var rows = store.rowsInput([], scope: scope)
        #expect(rows.hiddenIds == ["pt-1111111111"])
        #expect(rows.undoId == "pt-1111111111" && !rows.canUndo)
        #expect(store.waiting(scope: scope).map(\.stored) == ["hide:pt-1111111111"], "told to the plugin at once")

        // A newer Hide takes the pill; a 0.8 plugin can take it back, so it offers Undo.
        store.noteVersion("0.8.0-beta.1", scope: scope)
        store.hide("pt-2222222222", scope: scope, client: client, profile: "otto") { closed += 1 }
        rows = store.rowsInput([], scope: scope)
        #expect(rows.undoId == "pt-2222222222" && rows.canUndo)
        #expect(store.waiting(scope: scope).map(\.stored) == ["hide:pt-1111111111", "hide:pt-2222222222"])
        #expect(closed == 0, "replaced, not redrawn twice")

        // Undo (still waiting to go out: dropped, nothing sent) brings the card back and the pill goes.
        var said: [Bool] = []
        store.undoHide("pt-2222222222", client: client, profile: "otto", scope: scope) { said.append($0) }
        #expect(said == [true])
        rows = store.rowsInput([], scope: scope)
        #expect(rows.hiddenIds == ["pt-1111111111"] && rows.undoId == nil && !rows.canUndo)
        #expect(store.waiting(scope: scope).map(\.stored) == ["hide:pt-1111111111"])

        // The deck leaving the screen closes the pill and redraws; the Hide stays.
        store.hide("pt-3333333333", scope: scope, client: client, profile: "otto") { closed += 1 }
        store.closeHideOffers()
        for _ in 0..<50 where closed == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(closed == 1)
        rows = store.rowsInput([], scope: scope)
        #expect(rows.undoId == nil && rows.hiddenIds == ["pt-1111111111", "pt-3333333333"])

        // A chat that can't reach the plugin (the demo): nothing sent, and Undo stays on this device.
        let demo = "demo-scope"
        store.hide("pt-4444444444", scope: demo, client: nil, profile: nil) {}
        #expect(store.rowsInput([], scope: demo).canUndo)
        #expect(store.waiting(scope: demo).isEmpty)
        var back: [Bool] = []
        store.undoHide("pt-4444444444", client: nil, profile: nil, scope: demo) { back.append($0) }
        #expect(back == [true])
        #expect(store.rowsInput([], scope: demo) == ProactiveDeckRowsInput())
    }

    @Test("a Hide or Start the plugin did not hear waits and goes out later; one it refused for good is dropped")
    @MainActor func storeRetriesUntilThePluginAnswers() async {
        let defaults = Self.freshDefaults()
        let store = ProactiveDeckStore(defaults: defaults)
        let client = FakeGatewayClient()
        let scope = "account|otto"
        store.queue(.init(id: "pt-1111111111", start: false), scope: scope)
        store.queue(.init(id: "pt-2222222222", start: true), scope: scope)

        // No signal: both wait, in order, and survive a relaunch.
        client.onRest { _, _ in throw URLError(.notConnectedToInternet) }
        await store.sendWaiting(client: client, profile: "otto", scope: scope)
        #expect(store.waiting(scope: scope).map(\.stored) == ["hide:pt-1111111111", "start:pt-2222222222"])
        #expect(ProactiveDeckStore(defaults: defaults).waiting(scope: scope).count == 2)
        // A busy server or an expired sign-in is not an answer either.
        for status in [500, 502, 503, 401, 429] {
            client.onRest { _, _ in throw HTTPError(status: status, body: nil) }
            await store.sendWaiting(client: client, profile: "otto", scope: scope)
            #expect(store.waiting(scope: scope).count == 2, "HTTP \(status)")
        }

        // Back online: both go out, to the right routes, for the right bot.
        client.onRest { _, _ in Data("{\"ok\":true}".utf8) }
        let before = client.restLog.count
        await store.sendWaiting(client: client, profile: "otto", scope: scope)
        #expect(store.waiting(scope: scope).isEmpty)
        let sent = client.restLog.dropFirst(before)
        #expect(sent.map(\.path) == ["/api/plugins/hermes-hq-proactive/tasks/pt-1111111111/hide",
                                     "/api/plugins/hermes-hq-proactive/tasks/pt-2222222222/start"])
        #expect(sent.allSatisfy { $0.query == [URLQueryItem(name: "profile", value: "otto")] })
        #expect(ProactiveDeckStore(defaults: defaults).waiting(scope: scope).isEmpty)

        // The plugin does not know the card (or is not installed): asking again would change nothing.
        store.queue(.init(id: "pt-3333333333", start: false), scope: scope)
        client.onRest { _, _ in throw HTTPError(status: 404, body: nil) }
        await store.sendWaiting(client: client, profile: "otto", scope: scope)
        #expect(store.waiting(scope: scope).isEmpty)
        #expect(ProactiveDeckStore.isRefusedForGood(HTTPError(status: 404, body: nil)))
        #expect(ProactiveDeckStore.isRefusedForGood(HTTPError(status: 422, body: nil)))
        #expect(!ProactiveDeckStore.isRefusedForGood(HTTPError(status: 503, body: nil)))
        #expect(!ProactiveDeckStore.isRefusedForGood(URLError(.timedOut)))
    }

    // MARK: The transcript cache

    @Test("a saved chat keeps the deck through every size of the cache, down to the smallest offline copy")
    func transcriptCacheKeepsTheDeck() throws {
        let args = arguments([proposal(agenda), proposal(reminder), proposal(quotes)])
        let result = answer([admittedCard("pt-a1b2c3d4e5", agenda, source: "Calendar · Thu 10:00"), admittedCard("pt-0f9e8d7c6b", quotes)])
        let call = deckCall(args, result: result)
        let deck = try #require(Deck.parse(call))
        let message = ChatMessage(id: "m1", role: .assistant, parts: [.text("Good morning."), .tool(call)], timestamp: nil, rowId: 1)
        let entry = TranscriptEntry(messages: [message], meta: [:], savedAt: Date())
        func tool(_ e: TranscriptEntry) throws -> ToolCall {
            guard case .tool(let c) = try #require(e.messages.first?.parts.last) else { throw CancellationError() }
            return c
        }

        // Written and read back whole.
        let whole = try tool(TranscriptEntry.decode(entry.encoded()))
        #expect(Deck.parse(whole) == deck)
        #expect(whole.argsText == call.argsText)

        // Without tool details: other calls' arguments are cut to 512 bytes, the deck's are kept whole.
        let lean = try tool(TranscriptCache.withoutToolDetails(entry))
        #expect((lean.argsText ?? "").utf8.count > 512)
        #expect(lean.argsText == call.argsText)
        #expect(Deck.parse(lean) == deck)

        // The smallest offline copy drops every call's arguments. The deck's admitted cards (the call's card) stay,
        // so it still draws its two admitted cards under the plugin's ids, and never the rejected proposal.
        let partial = TranscriptCache.partialCopy(entry, textCap: 250)
        let small = try tool(partial)
        #expect(small.argsText == nil)
        #expect(Deck.parse(small) == deck)
        let read = try tool(TranscriptEntry.decode(partial.encoded()))
        let kept = try #require(Deck.parse(read))
        #expect(kept.tasks.map(\.id) == ["pt-a1b2c3d4e5", "pt-0f9e8d7c6b"])
        #expect(kept.tasks[0].source == "Calendar · Thu 10:00")
        #expect(!kept.tasks.contains { $0.title == reminder.title })

        // A running call saved mid-turn has no card, so a chat reopened offline shows no cards to start.
        let running = deckCall(args, result: nil, state: .running)
        let mid = TranscriptEntry(messages: [ChatMessage(id: "m2", role: .assistant, parts: [.tool(running)], timestamp: nil, rowId: 2)],
                                  meta: [:], savedAt: Date())
        #expect(Deck.parse(try tool(TranscriptEntry.decode(mid.encoded()))) == nil)
        #expect(Deck.parse(try tool(TranscriptCache.partialCopy(mid, textCap: 250))) == nil)
    }
}

// MARK: The live stream

@Suite("Proactive Task Deck (live stream)", .serialized)
@MainActor
struct ProactiveDeckLiveTests {
    private func deckCall(_ h: ChatHarness) -> ToolCall? {
        (h.assistant?.parts ?? []).compactMap { part -> ToolCall? in
            if case .tool(let c) = part, c.name == Deck.tool { return c } else { return nil }
        }.last
    }

    private func begin() async throws -> ChatHarness {
        let h = try ChatHarness()
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        s.turnEndReadDelay = .seconds(10)
        #expect(await h.open())
        h.client.onCall { method, _ in method == "prompt.submit" ? ["status": "streaming"] : [:] }
        s.send("go")
        return h
    }

    @Test("while the call runs there is no deck; its result brings the admitted cards, whole")
    func liveResultBringsTheDeck() async throws {
        let h = try await begin()
        let args = JSONValue.object(arguments([proposal(agenda), proposal(reminder), proposal(quotes)]))
        await h.emit([h.event("message.start"),
                      h.event("tool.start", ["tool_id": "call_deck", "name": .string(Deck.tool), "args": args])])
        let running = try #require(deckCall(h))
        #expect(running.state == .running)
        #expect(Deck.parse(running) == nil)

        // The gateway sends the result as parsed JSON, with a plan at the plugin's longest.
        var long = quotes
        long.plan = String(String(repeating: "Read both quotes, then lay them side by side. ", count: 40).prefix(1600))
        let result = answer([admittedCard("pt-a1b2c3d4e5", agenda, source: "Calendar · Thu 10:00"), admittedCard("pt-0f9e8d7c6b", long)],
                            skipped: ["Blocked 'Send the reminder to the whole list'."])
        await h.emit([h.event("tool.complete", ["tool_id": "call_deck", "name": .string(Deck.tool), "args": args, "result": result])])
        let done = try #require(deckCall(h))
        #expect(done.state == .done)
        let deck = try #require(Deck.parse(done))
        #expect(deck.tasks.map(\.id) == ["pt-a1b2c3d4e5", "pt-0f9e8d7c6b"])
        #expect(deck.tasks[1].actionPrompt.count == 1600)
        #expect(deck.tasks[0].source == "Calendar · Thu 10:00")
        #expect(!deck.tasks.contains { $0.title == reminder.title })
    }

    @Test("through tool_call, with the finish naming no arguments: a 0.5.0 result is paired with the start's proposals")
    func liveBridgeAndOldResult() async throws {
        let h = try await begin()
        let inner = JSONValue.object(arguments([proposal(agenda), proposal(reminder), proposal(quotes)]))
        await h.emit([h.event("message.start"),
                      h.event("tool.start", ["tool_id": "call_deck", "name": "tool_call",
                                             "args": ["name": .string(Deck.tool), "arguments": .string(ChatJSON.stringify(inner))]])])
        let running = try #require(deckCall(h))
        #expect(running.state == .running)
        #expect(Deck.parse(running) == nil)
        await h.emit([h.event("tool.complete", ["tool_id": "call_deck", "name": "tool_call",
                                                "result": answer([oldCard(agendaPythonId, agenda), oldCard(quotesPythonId, quotes)])])])
        let done = try #require(deckCall(h))
        let deck = try #require(Deck.parse(done))
        #expect(deck.tasks.map(\.id) == [agendaPythonId, quotesPythonId])
        #expect(deck.tasks.map(\.pitch) == [agenda.pitch, quotes.pitch])
    }

    @Test("a call that failed, or that the plugin refused, never becomes a deck")
    func liveFailureIsNoDeck() async throws {
        let h = try await begin()
        let args = JSONValue.object(arguments([proposal(agenda)]))
        await h.emit([h.event("message.start"),
                      h.event("tool.start", ["tool_id": "call_a", "name": .string(Deck.tool), "args": args]),
                      h.event("tool.complete", ["tool_id": "call_a", "name": .string(Deck.tool), "args": args,
                                                "result": ["ok": false, "error": "No valid tasks to show."]]),
                      h.event("tool.start", ["tool_id": "call_b", "name": .string(Deck.tool), "args": args]),
                      h.event("tool.complete", ["tool_id": "call_b", "name": .string(Deck.tool), "args": args, "error": true,
                                                "result": "Error: the tool timed out"])])
        let calls = (h.assistant?.parts ?? []).compactMap { part -> ToolCall? in
            if case .tool(let c) = part, c.name == Deck.tool { return c } else { return nil }
        }
        #expect(calls.count == 2)
        #expect(calls.map(\.state) == [.failed, .failed])
        #expect(calls.allSatisfy { $0.card == nil })
        #expect(calls.allSatisfy { Deck.parse($0) == nil })
    }
}

// MARK: - [proactivity-080] Old decks settle, expired cards settle, Undo after Hide

@Suite("Proactive Task Deck (0.8.0)", .serialized)
@MainActor
struct ProactiveDeckSettleTests {
    private static func freshDefaults() -> UserDefaults {
        let name = "hq-proactive-deck-080-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func checkIn(_ id: String, _ call: ToolCall) -> ChatMessage {
        ChatMessage(id: id, role: .assistant, parts: [.text("Good morning."), .tool(call)], timestamp: nil,
                    isStreaming: false, isPending: false, error: nil)
    }

    private func deckRows(_ messages: [ChatMessage], input: ProactiveDeckRowsInput) -> [ProactiveDeckRow] {
        var rowsInput = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Otto", expanded: [], now: Date(), scope: "t", modelName: nil)
        rowsInput.proactiveDecks = input
        return ChatRowBuilder.build(rowsInput).compactMap { row -> ProactiveDeckRow? in
            guard case .prompt(let p) = row.kind, case .proactiveDeck(let d) = p.kind else { return nil }
            return d
        }
    }

    /// Waits up to 2 s for `done`.
    private func settle(_ done: () -> Bool) async {
        for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test("an older deck settles once a newer one is in the chat, with no help from the plugin")
    func olderDeckSettles() throws {
        let tuesday = deckCall(arguments([proposal(agenda), proposal(quotes)]),
                               result: answer([admittedCard("pt-a1b2c3d4e5", agenda), admittedCard("pt-0f9e8d7c6b", quotes)]),
                               id: "tc-tue")
        let thursday = deckCall(arguments([proposal(reminder)]), result: answer([admittedCard("pt-79d01f7e6d", reminder)]),
                                id: "tc-thu")
        let messages = [checkIn("m-tue", tuesday), checkIn("m-thu", thursday)]
        #expect(Deck.newestDeckRowId(in: messages) == "m-thu|pdecktc-thu")
        #expect(Deck.rowId(messageId: "m-thu", callId: "tc-thu") == "m-thu|pdecktc-thu")

        // A later call the plugin refused, or one still running, is no deck: it replaces nothing.
        let refused = deckCall(arguments([proposal(agenda)]), result: ["ok": false, "error": "No valid tasks to show."], id: "tc-no")
        let running = deckCall(arguments([proposal(agenda)]), result: nil, state: .running, id: "tc-run")
        #expect(Deck.newestDeckRowId(in: messages + [checkIn("m-no", refused), checkIn("m-run", running)]) == "m-thu|pdecktc-thu")
        #expect(Deck.newestDeckRowId(in: []) == nil)

        let store = ProactiveDeckStore(defaults: Self.freshDefaults())
        let input = store.rowsInput(messages, scope: "account|otto")
        #expect(input.newestDeck == "m-thu|pdecktc-thu")
        let rows = deckRows(messages, input: input)
        #expect(rows.count == 2)
        let old = try #require(rows.first { $0.messageId == "m-tue" })
        let new = try #require(rows.first { $0.messageId == "m-thu" })
        #expect(old.superseded && old.pendingTasks.isEmpty && old.allHandled)
        #expect(old.settled == .outdated)
        #expect(ProactiveDeckLayout.settledLabel(for: old) == "Replaced by newer suggestions")
        #expect(ProactiveDeckLayout.settledSymbol(for: old) == "clock")
        #expect(ProactiveDeckLayout.geometry(old, gap: 8, width: 390, category: .large).settledFrame != nil)
        #expect(!new.superseded && new.pendingTasks.map(\.id) == ["pt-79d01f7e6d"])

        // A card started on the old deck still reads as started there.
        var started = input
        started.startedIds = ["pt-a1b2c3d4e5"]
        let oldStarted = try #require(deckRows(messages, input: started).first { $0.messageId == "m-tue" })
        #expect(oldStarted.settled == .started)
        #expect(ProactiveDeckLayout.settledLabel(for: oldStarted) == "Started: \(agenda.title)")

        // Rows built without the newest worked out stay live, as before.
        #expect(deckRows(messages, input: ProactiveDeckRowsInput()).allSatisfy { !$0.superseded })

        // One card hidden on the old deck, the other left: it was replaced, not hidden.
        var oneHidden = input
        oneHidden.hiddenIds = ["pt-a1b2c3d4e5"]
        let oldOneHidden = try #require(deckRows(messages, input: oneHidden).first { $0.messageId == "m-tue" })
        #expect(oldOneHidden.settled == .outdated)
        #expect(ProactiveDeckLayout.settledLabel(for: oldOneHidden) == "Replaced by newer suggestions")
        #expect(ProactiveDeckLayout.settledSymbol(for: oldOneHidden) == "clock")
        // Every card hidden on the old deck: hidden it is.
        var allHidden = input
        allHidden.hiddenIds = ["pt-a1b2c3d4e5", "pt-0f9e8d7c6b"]
        let oldAllHidden = try #require(deckRows(messages, input: allHidden).first { $0.messageId == "m-tue" })
        #expect(oldAllHidden.settled == .hidden)
        #expect(ProactiveDeckLayout.settledLabel(for: oldAllHidden) == "Tasks hidden")

        // The pill of a Hide made on the old deck goes once a newer deck is in: no Undo for a card no deck can offer.
        var offered = oneHidden
        offered.undoId = "pt-a1b2c3d4e5"
        offered.canUndo = true
        let oldOffered = try #require(deckRows(messages, input: offered).first { $0.messageId == "m-tue" })
        #expect(oldOffered.undoId == nil && !oldOffered.canUndo)
        #expect(ProactiveDeckLayout.geometry(oldOffered, gap: 8, width: 390, category: .large).undoFrame == nil)
        offered.newestDeck = "m-tue|pdecktc-tue"
        let liveOffered = try #require(deckRows(messages, input: offered).first { $0.messageId == "m-tue" })
        #expect(liveOffered.undoId == "pt-a1b2c3d4e5" && liveOffered.canUndo, "still the newest: the pill stays")
    }

    @Test("a card the plugin expired is settled, never startable, and kept across launches")
    func expiredCardsSettle() throws {
        let json = #"{"ok":true,"states":{"pt-1111111111":"expired","pt-2222222222":"EXPIRED","pt-3333333333":"started"}}"#
        let parsed = Deck.parseStatesResponse(Data(json.utf8))
        #expect(parsed["pt-1111111111"] == .expired)
        #expect(parsed["pt-2222222222"] == .expired)

        var states = Deck.States(started: ["pt-3333333333"], hidden: ["pt-4444444444"])
        let changed = states.merge(["pt-1111111111": .expired, "pt-3333333333": .expired, "pt-4444444444": .expired])
        #expect(changed)
        #expect(states.expired == ["pt-1111111111"], "started stays started, hidden stays hidden")
        let restarted = states.start("pt-1111111111")
        #expect(restarted)
        #expect(states.expired.isEmpty && states.started.contains("pt-1111111111"))
        let again = states.merge(["pt-1111111111": .expired])
        #expect(!again)

        let defaults = Self.freshDefaults()
        let store = ProactiveDeckStore(defaults: defaults)
        #expect(store.mergeRemoteStates(["pt-a1b2c3d4e5": .expired, "pt-0f9e8d7c6b": .expired], scope: "account|otto"))
        let call = deckCall(arguments([proposal(agenda), proposal(quotes)]),
                            result: answer([admittedCard("pt-a1b2c3d4e5", agenda), admittedCard("pt-0f9e8d7c6b", quotes)]))
        let messages = [checkIn("m1", call)]
        let input = store.rowsInput(messages, scope: "account|otto")
        #expect(input.expiredIds == ["pt-a1b2c3d4e5", "pt-0f9e8d7c6b"])
        let row = try #require(deckRows(messages, input: input).first)
        #expect(row.pendingTasks.isEmpty && !row.superseded)
        #expect(ProactiveDeckLayout.settledLabel(for: row) == "No longer current")
        #expect(ProactiveDeckStore(defaults: defaults).rowsInput(messages, scope: "account|otto") == input)
    }

    @Test("Hide says so, and Undo is offered only by a plugin that can take a Hide back")
    func undoNeedsAnUnhidePlugin() {
        #expect(ProactivityBeta.hiddenWords == "Hidden · Fewer like this")
        #expect(ProactivityBeta.undoTitle == "Undo")
        #expect(ProactivityBeta.undoHideVersion == "0.8.0-beta.1")
        #expect(Deck.undoSeconds == 5)
        #expect(!Deck.supportsUnhide(version: nil))
        #expect(!Deck.supportsUnhide(version: ""))
        #expect(!Deck.supportsUnhide(version: "0.7.9"))
        #expect(!Deck.supportsUnhide(version: "0.8.0-alpha.1"))
        #expect(Deck.supportsUnhide(version: "0.8.0-beta.1"))
        #expect(Deck.supportsUnhide(version: "0.8.0"))
        #expect(Deck.supportsUnhide(version: "0.10.2"))
        #expect(Deck.taskPath("pt-1111111111", "unhide") == "/api/plugins/hermes-hq-proactive/tasks/pt-1111111111/unhide")
        #expect(ProactiveDeckStore.version(in: Data(#"{"version":"0.8.0-beta.1","enabled":true}"#.utf8)) == "0.8.0-beta.1")
        #expect(ProactiveDeckStore.version(in: Data("{}".utf8)) == nil)

        let store = ProactiveDeckStore(defaults: Self.freshDefaults())
        #expect(!store.canUndoHide(scope: "account|otto"), "version not known yet")
        store.noteVersion("0.7.4", scope: "account|otto")
        #expect(!store.canUndoHide(scope: "account|otto"))
        store.noteVersion("0.8.0-beta.1", scope: "account|otto")
        #expect(store.canUndoHide(scope: "account|otto"))
        #expect(!store.canUndoHide(scope: "account|ivy"))
    }

    @Test("Undo of a Hide that has not gone out drops it, with nothing sent")
    func undoBeforeTheHideWentOut() async {
        let store = ProactiveDeckStore(defaults: Self.freshDefaults())
        let scope = "account|otto"
        store.markHidden("pt-1111111111", scope: scope)
        store.queue(.init(id: "pt-1111111111", start: false), scope: scope)
        let client = FakeGatewayClient()
        var said: [Bool] = []
        store.undoHide("pt-1111111111", client: client, profile: "otto", scope: scope) { said.append($0) }
        #expect(said == [true])
        #expect(store.waiting(scope: scope).isEmpty)
        #expect(store.states(scope: scope).hidden.isEmpty)
        #expect(client.restLog.isEmpty)
    }

    @Test("Undo of a Hide the plugin heard asks it back; a 404 keeps it hidden and Undo goes away")
    func undoAfterTheHideWentOut() async {
        let store = ProactiveDeckStore(defaults: Self.freshDefaults())
        let scope = "account|otto"
        store.noteVersion("0.8.0-beta.1", scope: scope)
        let client = FakeGatewayClient()
        client.onRest { _, _ in Data("{\"ok\":true}".utf8) }

        // Taken back: the plugin is asked for it, and the card stays hidden (no Start) until it answers.
        store.markHidden("pt-1111111111", scope: scope)
        var said: [Bool] = []
        store.undoHide("pt-1111111111", client: client, profile: "otto", scope: scope) { said.append($0) }
        #expect(said.isEmpty)
        #expect(store.states(scope: scope).hidden == ["pt-1111111111"], "not startable before the plugin answers")
        await settle { said.count == 1 }
        #expect(said == [true])
        #expect(store.states(scope: scope).hidden.isEmpty)
        #expect(client.restLog.map(\.path) == ["/api/plugins/hermes-hq-proactive/tasks/pt-1111111111/unhide"])
        #expect(client.restLog.first?.query == [URLQueryItem(name: "profile", value: "otto")])

        // An older plugin has no such route: the card is hidden again, and this bot offers no Undo any more.
        client.onRest { _, _ in throw HTTPError(status: 404, body: nil) }
        store.markHidden("pt-2222222222", scope: scope)
        var later: [Bool] = []
        store.undoHide("pt-2222222222", client: client, profile: "otto", scope: scope) { later.append($0) }
        await settle { later.count == 1 }
        #expect(later == [false])
        #expect(store.states(scope: scope).hidden == ["pt-2222222222"])
        #expect(!store.canUndoHide(scope: scope))

        // The plugin keeps it hidden (409): it never came back here, so Start was never offered for it.
        let other = ProactiveDeckStore(defaults: Self.freshDefaults())
        other.noteVersion("0.8.0-beta.1", scope: scope)
        client.onRest { _, _ in throw HTTPError(status: 409, body: nil) }
        other.markHidden("pt-5555555555", scope: scope)
        var kept: [Bool] = []
        other.undoHide("pt-5555555555", client: client, profile: "otto", scope: scope) { kept.append($0) }
        #expect(other.states(scope: scope).hidden == ["pt-5555555555"])
        await settle { kept.count == 1 }
        #expect(kept == [false])
        #expect(other.states(scope: scope).hidden == ["pt-5555555555"])
        #expect(other.canUndoHide(scope: scope), "a 409 is this card's answer, not a missing route")

        // Nothing hidden: nothing to undo.
        var none: [Bool] = []
        store.undoHide("pt-3333333333", client: client, profile: "otto", scope: scope) { none.append($0) }
        #expect(none == [false])
    }

    @Test("Undo after a Hide draws the deck again: every redraw records what it drew")
    func undoRedrawsTheDeck() {
        let store = ProactiveDeckStore(defaults: Self.freshDefaults())
        let scope = "account|otto"
        let call = deckCall(arguments([proposal(agenda), proposal(quotes)]),
                            result: answer([admittedCard("pt-a1b2c3d4e5", agenda), admittedCard("pt-0f9e8d7c6b", quotes)]))
        let messages = [checkIn("m1", call)]
        let decks = ["m1"]
        var shown = ProactiveDeckRowsInput()

        // The chat opens: drawn and recorded; asked again with nothing changed, nothing is drawn.
        #expect(ProactiveDeckRowsInput.redraw(decks, now: store.rowsInput(messages, scope: scope), shown: &shown) == decks)
        #expect(ProactiveDeckRowsInput.redraw(decks, now: store.rowsInput(messages, scope: scope), shown: &shown).isEmpty)

        // Hide: drawn through the same path, so what is on screen is what is recorded.
        store.markHidden("pt-a1b2c3d4e5", scope: scope)
        store.queue(.init(id: "pt-a1b2c3d4e5", start: false), scope: scope)
        let afterHide = ProactiveDeckRowsInput.redraw(decks, now: store.rowsInput(messages, scope: scope), shown: &shown)
        #expect(afterHide == decks)
        #expect(ProactiveDeckRowsInput.also("m1", after: afterHide).isEmpty, "drawn once, not twice")
        #expect(shown.hiddenIds == ["pt-a1b2c3d4e5"])

        // Undo puts the state from before the Hide back: that is a change from what is drawn, so the card comes back.
        var said: [Bool] = []
        store.undoHide("pt-a1b2c3d4e5", client: nil, profile: nil, scope: scope) { said.append($0) }
        #expect(said == [true])
        #expect(ProactiveDeckRowsInput.redraw(decks, now: store.rowsInput(messages, scope: scope), shown: &shown) == decks)
        #expect(shown.hiddenIds.isEmpty)

        // A tap that changed nothing still draws its own message once.
        #expect(ProactiveDeckRowsInput.also("m1", after: []) == ["m1"])
        #expect(ProactiveDeckRowsInput.also(nil, after: []).isEmpty)
    }

    @Test("an Undo on another device brings the card back here; a Hide still waiting here keeps it hidden")
    func undoOnAnotherDevice() async {
        // The plugin's list: pending is said outright (or the card is left out of a whole list, as 0.8 does).
        let remote: [String: Deck.CardStatus] = ["pt-2222222222": .hidden, "pt-3333333333": .pending, "pt-4444444444": .expired]
        let settled: Set<String> = ["pt-1111111111", "pt-2222222222", "pt-3333333333", "pt-4444444444"]
        #expect(Deck.takenBack(remote, complete: true, settledHidden: settled) == ["pt-1111111111", "pt-3333333333"])
        #expect(Deck.takenBack(remote, complete: false, settledHidden: settled) == ["pt-3333333333"],
                "a cut list says nothing about the cards left out")
        let whole = Deck.parseStates(Data(#"{"ok":true,"states":{"pt-2222222222":"hidden","pt-5555555555":"pending"}}"#.utf8))
        #expect(whole?.complete == true)
        #expect(whole?.states == ["pt-2222222222": .hidden, "pt-5555555555": .pending])
        #expect(Deck.parseStates(Data("<html>busy</html>".utf8)) == nil, "no list: nothing is read from what is missing")
        #expect(Deck.parseStatesResponse(Data("{}".utf8)).isEmpty)
        let entries = (0..<Deck.statesLimit).map { #""pt-\#(String(format: "%010d", $0))":"hidden""# }.joined(separator: ",")
        #expect(Deck.parseStates(Data(#"{"states":{\#(entries)}}"#.utf8))?.complete == false)

        // The store: a Hide this device handed over is taken back; one still waiting to go out is not.
        let store = ProactiveDeckStore(defaults: Self.freshDefaults())
        let scope = "account|otto"
        store.markHidden("pt-1111111111", scope: scope)
        store.markHidden("pt-2222222222", scope: scope)
        store.queue(.init(id: "pt-2222222222", start: false), scope: scope)
        #expect(store.settledHidden(scope: scope) == ["pt-1111111111"])
        #expect(!store.mergeTakenBack(["pt-1111111111"], settled: ["pt-1111111111"], scope: scope), "version unknown: not believed")
        store.noteVersion("0.7.4", scope: scope)
        #expect(!store.mergeTakenBack(["pt-1111111111"], settled: ["pt-1111111111"], scope: scope), "a 0.7 plugin cannot take a Hide back")
        store.noteVersion("0.8.0-beta.1", scope: scope)
        let before = store.settledHidden(scope: scope)
        store.markHidden("pt-3333333333", scope: scope)   // hidden while the answer was coming
        #expect(store.mergeTakenBack(["pt-1111111111", "pt-2222222222", "pt-3333333333"], settled: before, scope: scope))
        #expect(store.states(scope: scope).hidden == ["pt-2222222222", "pt-3333333333"])

        // Through the chat's sync: the plugin no longer lists the card as hidden, so it is back here too.
        let mac = ProactiveDeckStore(defaults: Self.freshDefaults())
        mac.markHidden("pt-6666666666", scope: scope)
        mac.markHidden("pt-7777777777", scope: scope)
        let client = FakeGatewayClient()
        client.onRest { path, _ in
            if path.hasSuffix("/status") { return Data(#"{"version":"0.8.0-beta.1"}"#.utf8) }
            if path.hasSuffix("/tasks/states") { return Data(#"{"ok":true,"states":{"pt-7777777777":"hidden"}}"#.utf8) }
            return Data(#"{"ok":true}"#.utf8)
        }
        var changes = 0
        mac.sync(client: client, profile: "otto", scope: scope) { changes += 1 }
        await settle { changes > 0 }
        #expect(changes == 1)
        #expect(mac.states(scope: scope).hidden == ["pt-7777777777"])
    }

    @Test("Undo the plugin answers with expired settles the card: no Start")
    func undoOfAnExpiredCard() async {
        #expect(Deck.unhiddenStatus(in: Data(#"{"ok":true,"task":{"card_id":"pt-1111111111","status":"expired"}}"#.utf8)) == .expired)
        #expect(Deck.unhiddenStatus(in: Data(#"{"ok":true,"task":{"status":"pending"}}"#.utf8)) == .pending)
        #expect(Deck.unhiddenStatus(in: Data(#"{"ok":true}"#.utf8)) == nil)

        let store = ProactiveDeckStore(defaults: Self.freshDefaults())
        let scope = "account|otto"
        store.noteVersion("0.8.0-beta.1", scope: scope)
        let client = FakeGatewayClient()
        client.onRest { _, _ in Data(#"{"ok":true,"task":{"card_id":"pt-1111111111","status":"expired"}}"#.utf8) }
        store.markHidden("pt-1111111111", scope: scope)
        var said: [Bool] = []
        store.undoHide("pt-1111111111", client: client, profile: "otto", scope: scope) { said.append($0) }
        #expect(said.isEmpty && store.states(scope: scope).hidden == ["pt-1111111111"], "hidden until the plugin answers")
        await settle { said.count == 1 }
        #expect(said == [true])
        #expect(store.states(scope: scope).hidden.isEmpty)
        #expect(store.states(scope: scope).expired == ["pt-1111111111"])
        let call = deckCall(arguments([proposal(agenda)]), result: answer([admittedCard("pt-1111111111", agenda)]))
        let input = store.rowsInput([checkIn("m1", call)], scope: scope)
        #expect(input.expiredIds == ["pt-1111111111"] && input.hiddenIds.isEmpty)
    }

    @Test("the check-in's line in chat names the check-in; the job names stay as Windows matches them")
    func checkInLine() {
        #expect(Deck.checkInLine(job: "Proactivity", body: "Check-in")?.words == "Morning check-in")
        #expect(Deck.checkInLine(job: "Proactivity", body: "Check-in")?.sender == "Proactivity")
        #expect(Deck.checkInLine(job: "Proactivity midday", body: "Check-in")?.words == "Midday check-in")
        #expect(Deck.checkInLine(job: "Proactivity", body: "Proactivity Check-in (midday)")?.words == "Midday check-in")
        #expect(Deck.checkInLine(job: "Proactivity", body: "Check-in (manual)")?.words == "Check-in you asked for")
        #expect(Deck.checkInLine(job: "Proactivity", body: "Your flight moved to 9:40") == nil)
        #expect(Deck.checkInLine(job: "Inbox watch", body: "Check-in") == nil)
        #expect(DeliveryRows.title(sender: "Proactivity", text: "Morning check-in") == "Proactivity: Morning check-in")
    }
}

@MainActor private func find(_ id: String, in root: UIView) -> UIView? {
    if root.accessibilityIdentifier == id { return root }
    for sub in root.subviews { if let found = find(id, in: sub) { return found } }
    return nil
}
