import Foundation
import Testing
import UIKit
@testable import HermesHQNative

/// [openclaw-chat] "Replying to …" shows only over a reply that answers something other than the message right above
/// it; the source line only under a message from another channel; a reply's work line on an OpenClaw gateway names
/// its steps by kind. A Hermes gateway's chat keeps the rows and words it had.
@MainActor
struct ReplySourceLinesTests {
    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

    private func you(_ id: String, _ text: String, _ s: Double, ids: [String] = [], source: MessageSource? = nil) -> ChatMessage {
        var m = ChatMessage(id: id, role: .user, parts: [.text(text)], timestamp: t0 + s, rowId: 1)
        m.externalIds = ids
        m.source = source
        return m
    }

    private func bot(_ id: String, _ text: String, _ s: Double, reply: MessageReplyRef? = nil) -> ChatMessage {
        var m = ChatMessage(id: id, role: .assistant, parts: [.text(text)], timestamp: t0 + s, rowId: 2)
        m.replyTo = reply
        return m
    }

    private func input(_ messages: [ChatMessage]) -> ChatRowBuilder.Input {
        ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "otto", expanded: [], scope: "t")
    }

    private func lines(_ rows: [ChatRow]) -> [ContextLineRow] {
        rows.compactMap { if case .contextLine(let line) = $0.kind { return line } else { return nil } }
    }

    private let telegram = MessageSource(name: "Ivy", channel: "Telegram")

    /// The sheet's chat: two questions, then an answer to each.
    private var twoQuestions: [ChatMessage] {
        [you("u1", "Is the add-on release ready to publish?", 0, ids: ["m1"], source: telegram),
         you("u2", "Also, when does the Mac download build start?", 5, ids: ["m2"]),
         bot("a1", "Almost. Three of five steps are done.", 20, reply: .id("m1")),
         bot("a2", "It starts once the images are approved.", 30, reply: .id("m2"))]
    }

    // MARK: Replying to

    @Test func replyToTheMessageRightAboveDrawsNoLine() {
        let chat = [you("u1", "Is the release ready?", 0, ids: ["m1"]),
                    bot("a1", "Almost.", 10, reply: .id("m1")),
                    you("u2", "And the Mac download?", 20),
                    bot("a2", "After the images.", 30, reply: .current)]
        #expect(MessageThreading.target(of: 1, in: chat) == 0)
        #expect(MessageThreading.shownTarget(of: 1, in: chat) == nil)
        #expect(MessageThreading.target(of: 3, in: chat) == 2)
        #expect(MessageThreading.shownTarget(of: 3, in: chat) == nil)
        #expect(lines(ChatRowBuilder.build(input(chat))).isEmpty)
    }

    @Test func replyToAnEarlierMessageNamesIt() throws {
        let chat = twoQuestions
        // The first answer skips the question right above it; the second has the first answer above it.
        #expect(MessageThreading.shownTarget(of: 2, in: chat) == 0)
        #expect(MessageThreading.shownTarget(of: 3, in: chat) == 1)
        let rows = ChatRowBuilder.build(input(chat))
        let replies = lines(rows).filter { $0.what == .replyingTo }
        #expect(replies.map(\.words) == ["Replying to Ivy: Is the add-on release ready to publish?",
                                         "Replying to you: Also, when does the Mac download build start?"])
        #expect(replies.allSatisfy { !$0.mine })
        // Each line stands straight over its reply's words.
        let at = try #require(rows.firstIndex { $0.id == "a1|re" })
        #expect(rows[at + 1].id == "a1|b0")
        #expect(rows[at + 1].gapAbove == 2)
    }

    @Test func aReplyThatNamesNothingTheChatHoldsDrawsNoLine() {
        let chat = [you("u1", "Is the release ready?", 0, ids: ["m1"]),
                    you("u2", "And the Mac download?", 5),
                    bot("a1", "Almost.", 10, reply: .id("gone")),
                    bot("a2", "No tag at all.", 20)]
        #expect(MessageThreading.target(of: 2, in: chat) == nil)
        #expect(MessageThreading.target(of: 3, in: chat) == nil)
        #expect(lines(ChatRowBuilder.build(input(chat))).isEmpty)
    }

    @Test func aNoteBetweenThemIsNotTheMessageAbove() {
        // A note or a reply with no words between the question and its answer doesn't make the answer "elsewhere".
        let note = ChatMessage(id: "n1", role: .system, parts: [.text("Model changed to gpt-5-mini")], timestamp: t0 + 5, rowId: 3)
        let chat = [you("u1", "Is the release ready?", 0), note, bot("a1", "Almost.", 10, reply: .current)]
        #expect(MessageThreading.above(2, in: chat) == 0)
        #expect(MessageThreading.shownTarget(of: 2, in: chat) == nil)
    }

    @Test func aRunsSecondMessageGoesOnFromItsFirst() {
        // Every message of a run names the message that started it (its run id); the second one under the first
        // repeats nothing.
        let chat = [you("u1", "Is the release ready?", 0, ids: ["run-7"]),
                    bot("a1", "Checking.", 10, reply: .id("run-7")),
                    bot("a2", "Almost. Three of five steps are done.", 60, reply: .id("run-7"))]
        #expect(MessageThreading.target(of: 2, in: chat) == 0)
        #expect(MessageThreading.shownTarget(of: 1, in: chat) == nil)
        #expect(MessageThreading.shownTarget(of: 2, in: chat) == nil)
        #expect(lines(ChatRowBuilder.build(input(chat))).isEmpty)
    }

    @Test func theExcerptIsTheFirstLineCutAtAWord() {
        #expect(MessageThreading.excerpt("  \nIs it ready?\nSecond line") == "Is it ready?")
        let long = MessageThreading.excerpt(String(repeating: "release notes ", count: 12), limit: 40)
        #expect(long.count <= 40)
        #expect(long.hasSuffix("…"))
        #expect(!long.contains("  "))
    }

    // MARK: Source

    @Test func onlyAMessageFromAnotherChannelGetsASourceLine() throws {
        let rows = ChatRowBuilder.build(input(twoQuestions))
        let sources = lines(rows).filter { $0.what == .source }
        #expect(sources.map(\.words) == ["Ivy · via Telegram"])
        #expect(sources.allSatisfy { $0.mine })
        // Under its own message, before the next one.
        let at = try #require(rows.firstIndex { $0.id == "u1|src" })
        #expect(rows[at - 1].id == "u1|b0")
        let next = try #require(rows.firstIndex { $0.id == "u2|b0" })
        #expect(at < next)
        #expect(!rows.contains { $0.id == "u2|src" })
    }

    @Test func aSourceWithoutANameReadsViaTheChannel() {
        #expect(MessageSource(name: nil, channel: "Signal").words == "via Signal")
        let rows = ChatRowBuilder.build(input([you("u1", "Hello", 0, source: MessageSource(name: nil, channel: "Signal"))]))
        #expect(lines(rows).map(\.words) == ["via Signal"])
    }

    @Test func thisAppAndTheWebChatAreNotAnotherChannel() {
        for own in ["webchat", "WebChat", "control-ui", "internal", "", "app", "cron"] {
            #expect(MessageThreading.channelName(own) == nil, "\(own)")
            #expect(MessageThreading.channelName(own, open: true) == nil, "\(own)")
        }
        #expect(MessageThreading.channelName("telegram") == "Telegram")
        #expect(MessageThreading.channelName(" WhatsApp ") == "WhatsApp")
        #expect(MessageThreading.channelName("imessage") == "iMessage")
        // A word HQ doesn't know is a channel only where the field can hold nothing else.
        #expect(MessageThreading.channelName("anthropic") == nil)
        #expect(MessageThreading.channelName("my_relay", open: true) == "My Relay")
    }

    @Test func aHermesChatDrawsNeitherLine() {
        // No gateway field set: the rows are the ones the chat had.
        let chat = [you("u1", "Is the release ready?", 0), you("u2", "And the Mac download?", 5),
                    bot("a1", "Almost.", 10), bot("a2", "After the images.", 20)]
        let rows = ChatRowBuilder.build(input(chat))
        #expect(lines(rows).isEmpty)
        #expect(rows.filter(\.isBubble).map(\.id) == ["u1|b0", "u2|b0", "a1|b0", "a2|b0"])
        #expect(!rows.contains { $0.id.hasSuffix("|re") || $0.id.hasSuffix("|src") })
    }

    // MARK: What the gateway sends

    @Test func replyTagsLeaveTheWordsAndNameTheTarget() {
        let current = MessageThreading.strippingReplyTags("[[reply_to_current]] Almost. Three of five steps are done.")
        #expect(current.text == "Almost. Three of five steps are done.")
        #expect(current.reply == .current)
        let named = MessageThreading.strippingReplyTags("It starts once the images are approved. [[ reply_to: m2 ]]")
        #expect(named.text == "It starts once the images are approved.")
        #expect(named.reply == .id("m2"))
        let plain = MessageThreading.strippingReplyTags("Use [[wiki links]] here.")
        #expect(plain.text == "Use [[wiki links]] here.")
        #expect(plain.reply == nil)
    }

    @Test func openClawHistoryCarriesSourceAndReplyToTheMessages() throws {
        let payload: JSONValue = [
            "messages": [
                ["role": "user", "content": "Is the add-on release ready to publish?", "id": "m1",
                 "senderLabel": "Ivy (@ivy) id:5550100", "provenance": ["kind": "external_user", "sourceChannel": "telegram"],
                 "timestamp": 1_774_000_001_000],
                ["role": "user", "content": "Also, when does the Mac download build start?", "id": "m2",
                 "timestamp": 1_774_000_002_000],
                ["role": "assistant", "content": [["type": "text", "text": "[[reply_to: m1]] Almost."]],
                 "timestamp": 1_774_000_003_000],
                ["role": "user", "content": "Thanks", "timestamp": 1_774_000_004_000],
            ],
        ]
        let page = OpenClawTranslation.historyPage(sessionKey: "agent:otto:main", profile: "otto", payload: payload,
                                                   requestedLimit: 50, requestedOffset: 0)
        let messages = Hydration.fold(page["messages"]?.array ?? [], pageSeq: 1).messages
        #expect(messages.map(\.role) == [.user, .user, .assistant, .user])
        #expect(messages[0].source == MessageSource(name: "Ivy", channel: "Telegram"))
        #expect(messages[0].externalIds == ["m1"])
        #expect(messages[1].source == nil)
        #expect(messages[2].plainText == "Almost.")
        #expect(messages[2].replyTo == .id("m1"))
        #expect(messages[3].source == nil)
        let found = lines(ChatRowBuilder.build(input(messages))).map(\.words)
        #expect(found == ["Ivy · via Telegram", "Replying to Ivy: Is the add-on release ready to publish?"])
    }

    @Test func aRunIdJoinsAReplyToTheMessageThatStartedIt() {
        let asked: [String: JSONValue] = ["role": "user", "content": "Go", "runId": "run-7"]
        let answer: [String: JSONValue] = ["role": "assistant", "content": "Done", "__openclaw": ["runId": "run-7"]]
        #expect(MessageThreading.ids(ofOpenClaw: asked) == ["run-7"])
        #expect(MessageThreading.reply(ofOpenClaw: answer) == .id("run-7"))
        #expect(MessageThreading.reply(ofOpenClaw: ["role": "assistant", "replyTarget": ["kind": "current"]]) == .current)
        #expect(MessageThreading.reply(ofOpenClaw: ["role": "assistant", "content": "Done"]) == nil)
        // The web chat's own messages name no channel.
        #expect(MessageThreading.source(ofOpenClaw: ["role": "user", "content": "Go", "senderLabel": "otto-web",
                                                    "provenance": ["sourceChannel": "webchat"]]) == nil)
    }

    // MARK: The line's layout

    @Test func bothLinesAreOneLineOnTheirOwnSide() throws {
        let style = ChatStyleCache.shared.style(for: .large)
        let width: CGFloat = 402
        let reply = ContextLineRow(what: .replyingTo, name: "Ivy", rest: String(repeating: "release notes ", count: 30), mine: false)
        let source = ContextLineRow(what: .source, name: "Ivy", rest: "via Telegram", mine: true)
        func layout(_ line: ContextLineRow) throws -> (LineLayout, CGFloat) {
            let row = ChatRow(id: "x", messageId: "m", scope: "t", fingerprint: line.hashValue, kind: .contextLine(line),
                              gapAbove: 6, variant: 0)
            let made = TextLayout.make(row, width: width, style: style)
            guard case .line(let l) = made.content else { throw CancellationError() }
            return (l, made.height)
        }
        let (short, shortHeight) = try layout(source)
        let (long, longHeight) = try layout(reply)
        // A long excerpt is cut, not wrapped: both rows are one line tall.
        #expect(abs(longHeight - shortHeight) < 1)
        // The reply arrow leads its words; the source line has none and ends at your bubbles' edge.
        let arrow = try #require(long.glyphFrame)
        #expect(arrow.maxX <= long.frame.minX)
        #expect(short.glyphFrame == nil)
        #expect(ChatLineCell.wordsFrame(short).maxX <= width - ChatMetrics.sideInset)
        #expect(ChatLineCell.wordsFrame(short).minX > width / 2)
        #expect(ChatLineCell.wordsFrame(long).maxX <= width - ChatMetrics.sideInset)
    }

    // MARK: Tool counts on the work line

    private func call(_ id: String, _ name: String, state: ToolCall.State = .done, seconds: Double? = 1) -> ToolCall {
        ToolCall(id: id, name: name, title: name, argsText: "{}", summary: nil, state: state, durationSeconds: seconds)
    }

    @Test func stepsAreCountedByKindInTheWebChatsWords() {
        #expect(UpdateGroups.stepCounts([]) == "")
        #expect(UpdateGroups.stepCounts([call("1", "read"), call("2", "read")]) == "2 reads")
        #expect(UpdateGroups.stepCounts([call("1", "read")]) == "1 read")
        #expect(UpdateGroups.stepCounts([call("1", "read"), call("2", "exec"), call("3", "exec"), call("4", "exec")])
                == "3 commands, 1 read")
        // A tie keeps the order the kinds first ran in.
        #expect(UpdateGroups.stepCounts([call("1", "web_search"), call("2", "exec")]) == "1 search, 1 command")
        #expect(UpdateGroups.stepCounts([call("1", "apply_patch"), call("2", "edit"), call("3", "web_fetch")]) == "2 edits, 1 page")
        // Hermes' names fall into the same kinds.
        #expect(UpdateGroups.stepCounts([call("1", "terminal"), call("2", "read_file"), call("3", "browser_click")])
                == "1 command, 1 read, 1 browser action")
    }

    @Test func stepsWithNoWordAndKindsPastTheThirdFoldIntoMore() {
        #expect(UpdateGroups.stepCounts([call("1", "canvas"), call("2", "nodes")]) == "2 steps")
        #expect(UpdateGroups.stepCounts([call("1", "canvas")]) == "1 step")
        #expect(UpdateGroups.stepCounts([call("1", "exec"), call("2", "canvas"), call("3", "nodes")]) == "1 command, 2 more")
        let many = [call("1", "exec"), call("2", "exec"), call("3", "read"), call("4", "edit"), call("5", "web_search"),
                    call("6", "canvas")]
        #expect(UpdateGroups.stepCounts(many) == "2 commands, 1 read, 1 edit, 2 more")
        // A step that never draws isn't counted.
        #expect(UpdateGroups.stepCounts([call("1", "todo"), call("2", "read")]) == "1 read")
    }

    @Test func countsAreToldFromTheLinesOtherParts() {
        #expect(UpdateGroups.isStepCounts("3 commands, 1 read"))
        #expect(UpdateGroups.isStepCounts("2 commands, 1 read, 1 edit, 2 more"))
        #expect(UpdateGroups.isStepCounts("5 steps"))
        #expect(!UpdateGroups.isStepCounts("2 helpers"))
        #expect(!UpdateGroups.isStepCounts("1 failed"))
        #expect(!UpdateGroups.isStepCounts("Worked for 42s"))
    }

    private func worked(openClaw: Bool, _ steps: [ToolCall], seconds: Double? = 42) -> String? {
        let reply = ChatMessage(id: "a", role: .assistant, parts: steps.map { ChatPart.tool($0) } + [.text("Done.")],
                                timestamp: t0 + 60, rowId: 2)
        var made = input([you("u", "go", 0), reply])
        made.activity.style = .line
        if let seconds { made.turnSeconds = ["a": seconds] }
        made.openClaw = openClaw
        for row in ChatRowBuilder.build(made) {
            if case .toolRun(let t) = row.kind, let line = t.line { return line.title }
        }
        return nil
    }

    @Test func theWorkLineNamesItsStepsOnAnOpenClawGatewayOnly() {
        let steps = [call("1", "exec"), call("2", "exec"), call("3", "exec"), call("4", "read")]
        #expect(worked(openClaw: true, steps) == "Worked for 42s · 3 commands, 1 read")
        #expect(worked(openClaw: true, [call("1", "read")]) == "Worked for 42s · 1 read")
        // A Hermes gateway's line is the one it had.
        #expect(worked(openClaw: false, steps) == "Worked for 42s · 4 steps")
        #expect(worked(openClaw: false, [call("1", "read")]) == "Worked for 42s")
        // A turn read back from history has no time: the counts still show on an OpenClaw gateway.
        let untimed = [call("1", "read", seconds: nil), call("2", "read", seconds: nil)]
        #expect(worked(openClaw: true, untimed, seconds: nil) == "Worked · 2 reads")
        #expect(worked(openClaw: false, untimed, seconds: nil) != "Worked · 2 reads")
    }

    @Test func twoRepliesToTwoMessagesStayTwoMessages() {
        let payload: JSONValue = [
            "messages": [
                ["role": "user", "content": "First?", "id": "m1", "timestamp": 1_774_000_001_000],
                ["role": "user", "content": "Second?", "id": "m2", "timestamp": 1_774_000_002_000],
                ["role": "assistant", "content": [["type": "toolCall", "id": "c1", "name": "read", "arguments": ["path": "a.md"]]],
                 "timestamp": 1_774_000_003_000],
                ["role": "toolResult", "toolCallId": "c1", "toolName": "read", "content": "a", "timestamp": 1_774_000_003_500],
                ["role": "assistant", "content": "[[reply_to: m1]] One.", "timestamp": 1_774_000_004_000],
                ["role": "assistant", "content": "[[reply_to: m2]] Two.", "timestamp": 1_774_000_005_000],
            ],
        ]
        let page = OpenClawTranslation.historyPage(sessionKey: "agent:otto:main", profile: "otto", payload: payload,
                                                   requestedLimit: 50, requestedOffset: 0)
        let messages = Hydration.fold(page["messages"]?.array ?? [], pageSeq: 1).messages
        let replies = messages.filter { $0.role == .assistant }
        #expect(replies.map(\.replyTo) == [.id("m1"), .id("m2")])
        #expect(replies.last?.plainText == "Two.")
    }
}
