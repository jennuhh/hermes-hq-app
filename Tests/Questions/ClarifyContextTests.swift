import Foundation
import Testing
import UIKit
@testable import HermesHQNative

// [clarify-context] A clarify call's optional `context` (Markdown and MEDIA, like a reply) is read from the call's own
// arguments and drawn as an ordinary bot bubble right above the question: live (`tool.start` args) and from history
// (`function.arguments`). The core's clarify request never carries it.

@MainActor
@Suite("Clarify context: a bubble above the question", .serialized)
struct ClarifyContextTests {
    private static let context = "Two demo layouts fit. The wide one **shows more**, the tall one reads easier."
    private static let mediaContext = "Here is the draft:\n\nMEDIA:/Users/me/demo/layout.png\n\n![Sketch](https://example.com/sketch.png)"
    private static let question = "Which layout?"

    private static func args(context: JSONValue? = .string(context)) -> JSONValue {
        var object: [String: JSONValue] = ["questions": [["qid": "q0", "question": .string(question), "choices": ["Wide", "Tall"]]]]
        if let context { object["context"] = context }
        return .object(object)
    }

    private static func history(context: JSONValue? = .string(context), content: String = "", answered: Bool = true) -> [JSONValue] {
        var rows: [JSONValue] = [
            ["role": "user", "content": "Pick a layout", "row_id": 1, "timestamp": 1_790_852_400],
            ["role": "assistant", "content": .string(content), "row_id": 2, "timestamp": 1_790_852_401, "finish_reason": "tool_calls",
             "tool_calls": [["id": "clarify-1", "type": "function",
                             "function": ["name": "clarify", "arguments": .string(ChatJSON.stringify(args(context: context)))]]]],
        ]
        if answered {
            let result: JSONValue = ["responses": [["question": .string(question), "choices_offered": ["Wide", "Tall"],
                                                     "status": "answered", "user_response": "Wide"]], "outcome": "submitted"]
            rows.append(["role": "tool", "content": .string(String(decoding: (try? result.encoded()) ?? Data(), as: UTF8.self)),
                         "row_id": 3, "tool_call_id": "clarify-1", "timestamp": 1_790_852_402])
        }
        return rows
    }

    private static func build(_ messages: [ChatMessage], running: Bool = false, prompts: PromptRowsInput? = nil,
                              style: ToolCallStyle? = nil) -> [ChatRow] {
        var input = ChatRowBuilder.Input(messages: messages, isRunning: running, botName: "Otto", expanded: [], now: Date(),
                                         scope: "clarify-context", prompts: prompts)
        if let style { input.activity.style = style }
        return ChatRowBuilder.build(input)
    }

    /// "bubble:<text>", "note", "settled" … in order, bot bubbles and prompt rows only.
    private static func order(_ rows: [ChatRow]) -> [String] {
        rows.compactMap { row in
            switch row.kind {
            case .bubble(let b): return b.mine ? nil : "bubble:\(b.text)"
            case .prompt(let p):
                switch p.kind {
                case .note: return "note"
                case .settled: return "settled"
                default: return "prompt"
                }
            default: return nil
            }
        }
    }

    // MARK: Parsing

    @Test func readsTheContextFromTheCallArguments() {
        #expect(ClarifyContext.text(args: ["context": "  Hello  "]) == "Hello")
        #expect(ClarifyContext.text(args: [:]) == nil)
        #expect(ClarifyContext.text(args: ["context": ""]) == nil)
        #expect(ClarifyContext.text(args: ["context": " \n "]) == nil)
        #expect(ClarifyContext.text(args: ["context": 7]) == nil)
        #expect(ClarifyContext.text(args: ["context": .null]) == nil)
        let call = ToolCall(id: "c", name: "clarify", title: "", argsText: ChatJSON.stringify(Self.args()), summary: nil,
                            state: .running, durationSeconds: nil)
        #expect(ClarifyContext.text(call) == Self.context)
        var other = call
        other.name = "terminal"
        #expect(ClarifyContext.text(other) == nil)
        var none = call
        none.argsText = ChatJSON.stringify(Self.args(context: nil))
        #expect(ClarifyContext.text(none) == nil)
        none.argsText = nil
        #expect(ClarifyContext.text(none) == nil)
    }

    @Test func aLongContextIsKeptWhole() throws {
        let long = String(repeating: "A long paragraph about the options. ", count: 400)   // ~14 KB
        let args: [String: JSONValue] = ["context": .string(long), "questions": [["qid": "q0", "question": "Which?"]]]
        let text = try #require(ClarifyContext.wholeArgsText(name: "clarify", args: args))
        let call = ToolCall(id: "c", name: "clarify", title: "", argsText: text, summary: nil, state: .running, durationSeconds: nil)
        #expect(ClarifyContext.text(call) == long.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(ClarifyContext.wholeArgsText(name: "terminal", args: args) == nil)
        #expect(ClarifyContext.wholeArgsText(name: "clarify", args: ["questions": []]) == nil)
    }

    @Test func stripsOnlyTheExactContextPrefix() {
        let c = Self.context
        #expect(ClarifyContext.strip("\(c)\n\nWhich layout?", context: c) == "Which layout?")
        #expect(ClarifyContext.strip("\(c)\n\n\n  Which layout?  ", context: c) == "Which layout?")
        #expect(ClarifyContext.strip("Which layout?", context: c) == "Which layout?")
        #expect(ClarifyContext.strip("\(c) Which layout?", context: c) == "\(c) Which layout?")   // no separator: not ours
        #expect(ClarifyContext.strip(c, context: c) == c)                                           // nothing would be left
        #expect(ClarifyContext.strip("\(c)\n\nWhich layout?", context: nil) == "\(c)\n\nWhich layout?")
        #expect(ClarifyContext.strip("Other words\n\nWhich layout?", context: c) == "Other words\n\nWhich layout?")
    }

    // MARK: History

    @Test(arguments: ToolCallStyle.allCases)
    func historyDrawsTheContextBubbleAboveTheSettledCard(style: ToolCallStyle) {
        let messages = Hydration.fold(Self.history()).messages
        let order = Self.order(Self.build(messages, style: style))
        #expect(order == ["bubble:\(Self.context)", "settled"], "style=\(style)")
    }

    @Test func historyKeepsTheAssistantsOwnTextAndStillShowsTheContext() {
        let messages = Hydration.fold(Self.history(content: "Let me check with you.")).messages
        let order = Self.order(Self.build(messages))
        #expect(order == ["bubble:Let me check with you.", "bubble:\(Self.context)", "settled"])
    }

    @Test func aContextRepeatingTheMessagesOwnTextShowsOnce() {
        let messages = Hydration.fold(Self.history(content: Self.context)).messages
        let order = Self.order(Self.build(messages))
        #expect(order == ["bubble:\(Self.context)", "settled"])
    }

    @Test(arguments: [nil, JSONValue.string(""), .string("  \n"), .number(3), .null])
    func anAbsentOrEmptyContextChangesNothing(context: JSONValue?) {
        let rows = Self.build(Hydration.fold(Self.history(context: context)).messages)
        #expect(Self.order(rows) == ["settled"])
        let plain = Self.build(Hydration.fold(Self.history(context: nil)).messages)
        #expect(rows.map(\.id) == plain.map(\.id))
    }

    @Test func mediaAndMarkdownStayInTheBubbleText() throws {
        let messages = Hydration.fold(Self.history(context: .string(Self.mediaContext))).messages
        let rows = Self.build(messages)
        let bubble = try #require(rows.compactMap { row -> BubbleRow? in
            if case .bubble(let b) = row.kind, !b.mine { return b }; return nil
        }.first)
        #expect(bubble.markdown)
        #expect(bubble.text == Self.mediaContext)
        #expect(bubble.text.contains("MEDIA:/Users/me/demo/layout.png"))
        #expect(!bubble.streaming)
    }

    @Test func aSettledCardDropsTheContextFoldedIntoItsQuestion() throws {
        // A gateway-forwarded card (job or Bot Chat turn) has the context in front of the question text.
        let folded = "\(Self.context)\n\n\(Self.question)"
        var rows = Self.history()
        let result: JSONValue = ["responses": [["question": .string(folded), "choices_offered": ["Wide", "Tall"],
                                                  "status": "answered", "user_response": "Wide"]], "outcome": "submitted"]
        rows[2] = ["role": "tool", "content": .string(String(decoding: try result.encoded(), as: UTF8.self)),
                   "row_id": 3, "tool_call_id": "clarify-1", "timestamp": 1_790_852_402]
        let built = Self.build(Hydration.fold(rows).messages)
        #expect(Self.order(built) == ["bubble:\(Self.context)", "settled"])
        let settled = try #require(built.compactMap { row -> SettledClarifyCard? in
            if case .prompt(let p) = row.kind, case .settled(let card) = p.kind { return card }; return nil
        }.first)
        #expect(settled.rows.map(\.question) == [Self.question])
    }

    @Test func aRunningClarifyShowsTheContextAboveTheNoteAndAboveTheDock() {
        let messages = Hydration.fold(Self.history(answered: false)).messages
        // The dock minimized: the note is the question card.
        let note = PromptRowsInput(clarifyNote: .asked(count: 1, first: Self.question), clarifyDockExpanded: false)
        #expect(Self.order(Self.build(messages, running: true, prompts: note)) == ["bubble:\(Self.context)", "note"])
        // The dock expanded: the transcript ends with the context, the dock sits under it.
        let dock = PromptRowsInput(clarifyNote: .asked(count: 1, first: Self.question), clarifyDockExpanded: true)
        #expect(Self.order(Self.build(messages, running: true, prompts: dock)) == ["bubble:\(Self.context)"])
    }

    // MARK: Live

    @Test func liveToolStartCarriesTheContextBeforeTheRequestAndTheCardKeepsOnlyItsQuestion() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let session = h.make()
        let center = ServerRequestCenter(client: h.client, autoStart: true, enabled: true)
        session.attachPrompts(center)
        defer { center.shutdown(); session.stopObserving() }
        #expect(await h.open())

        await h.emit([h.event("message.start"),
                      h.event("tool.start", ["tool_id": "ctx-call", "name": "clarify", "context": .string(Self.question),
                                             "args": Self.args()])])
        // The earliest signal: the bubble is there with the call, before any request exists.
        #expect(session.prompts.clarify == nil)
        let early = Self.order(Self.build(session.messages, running: true))
        #expect(early.first == "bubble:\(Self.context)")

        let folded = "\(Self.context)\n\n\(Self.question)"
        await h.emit([h.event("clarify.request", ["prompt_id": "ctx-prompt", "execution_generation": 1,
                                                  "question": .string(folded), "choices": ["Wide", "Tall"]])])
        #expect(await waitUntil { session.prompts.clarify != nil })
        #expect(session.prompts.clarify?.questions.map(\.question) == [Self.question])
        let call = try #require(session.messages.flatMap(\.parts).compactMap { part -> ToolCall? in
            if case .tool(let c) = part, c.name == "clarify" { return c }; return nil
        }.first)
        #expect(ClarifyContext.text(call) == Self.context)
        // Settling keeps the bubble where it was.
        await h.emit([h.event("tool.complete", ["tool_id": "ctx-call", "name": "clarify", "args": Self.args(),
                                                "result": ["responses": [["question": .string(Self.question), "choices_offered": ["Wide", "Tall"],
                                                                          "status": "answered", "user_response": "Wide"]]]])])
        let settled = Self.order(Self.build(session.messages, running: true))
        #expect(settled == ["bubble:\(Self.context)", "settled"])
    }

    @Test func liveCallWithoutContextDrawsNoBubble() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        let session = h.make()
        defer { session.stopObserving() }
        #expect(await h.open())
        await h.emit([h.event("message.start"),
                      h.event("tool.start", ["tool_id": "plain-call", "name": "clarify", "args": Self.args(context: nil)])])
        #expect(Self.order(Self.build(session.messages, running: true)).allSatisfy { !$0.hasPrefix("bubble:") })
    }
}
