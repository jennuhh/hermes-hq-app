import Foundation
import Testing
@testable import HermesHQNative

/// [exchange] Once the bot starts talking with another bot after your message, its replies to you fold into the run's
/// line with the bots' messages while the talk goes on (owner, 2026-10-29: "the entire exchange needs to be in the
/// little expandable things … none of it mattered until the final message"). Its replies after the bots' last message
/// stay: the answer is one of them ("never got an actual response from Hermes regarding what I sent in the voice memo").
@MainActor
struct BotExchangeFoldTests {
    private static func head(_ color: String) -> JSONValue {
        .object(["v": .number(6), "theme": .string("shape"), "color": .string(color), "form": .string("round"), "tile": .string("none")])
    }
    private static let roster = [
        DeliveryMessages.Seat(profile: "default", name: "Hermes", head: head("butter")),
        DeliveryMessages.Seat(profile: "home", name: "Home", head: head("mint")),
        DeliveryMessages.Seat(profile: "app", name: "App", head: head("coral")),
    ]

    private func input(_ raw: [ChatMessage], expanded: Set<String> = [], style: ToolCallStyle = .bottom,
                       running: Bool = false) -> ChatRowBuilder.Input {
        var messages = DeliveryMessages.resolve(raw, roster: Self.roster).messages
        messages = BotDMs.resolve(messages, roster: Self.roster).messages
        messages = CronDeliveries.resolve(messages, roster: Self.roster, own: Self.roster[0]).messages
        messages = TimelineNotes.resolve(messages)
        var input = ChatRowBuilder.Input(messages: messages, isRunning: running, botName: "Hermes", expanded: expanded, scope: "t")
        input.bots = Self.roster
        input.ownFace = ChatSender(key: "default", name: "Hermes", head: Self.head("butter"), profile: "default", colorHex: nil)
        input.activity.style = style
        return input
    }

    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private var flowers: [ChatMessage] { FakeChatSession.botExchangeThread(now: now) }
    /// The same chat until 1:23: Hermes's answer about the flowers, a job's report, your next message and its answer.
    private var afternoon: [ChatMessage] {
        FakeChatSession.botExchangeThread(now: now.addingTimeInterval(-35 * 60)) + FakeChatSession.botExchangeFollowUp(now: now)
    }

    private func lines(_ rows: [ChatRow]) -> [(id: String, row: BackgroundResultRow)] {
        rows.compactMap { if case .backgroundResult(let b) = $0.kind { return ($0.id, b) } else { return nil } }
    }

    /// What the sheet of the line `id` shows (UpdatesSheet.swift): the line is found in the rows, as a tap on it does.
    private func members(_ input: ChatRowBuilder.Input, line id: String) -> [UpdateMemberRow] {
        guard let line = ChatRowBuilder.build(input).first(where: { $0.id == id }) else { return [] }
        return UpdateGroups.opened(line: line.id, messageId: line.messageId, input: input)?.members ?? []
    }

    private func bubbles(_ rows: [ChatRow]) -> [String] { rows.filter(\.isBubble).map(\.id) }

    private func faceNames(_ group: UpdatesGroup?) -> [String] {
        (group?.marks ?? []).compactMap { if case .face(let f) = $0 { return f.name } else { return nil } }
    }

    /// The owner's chat: your two messages, Hermes's answer before the flowers, one line for the whole exchange, and
    /// Hermes's last update. Nothing else.
    @Test func flowerWatchFoldsToOneLineAndTheLastReply() throws {
        for style in [ToolCallStyle.bottom, .line, .header] {
            let rows = ChatRowBuilder.build(input(flowers, style: style))
            #expect(bubbles(rows) == ["fx-u1|b0", "fx-a0|b0", "fx-u2|b0", "fx-a7|b1"], "\(style)")
            let found = lines(rows)
            #expect(found.map(\.id) == ["fx-a1|grp"], "\(style) \(rows.map(\.id))")
            let line = try #require(found.first)
            #expect(line.row.title == "With Home and App")
            // 6 replies of Hermes's, 6 of its messages to Home and App, 6 of theirs back.
            #expect(line.row.group?.count == 18 && line.row.group?.tail == "18 messages")
            // The bots it talked with lead; Hermes's own face isn't one of the marks.
            #expect(faceNames(line.row.group) == ["Home", "App"])
            // The line sits right under your message, the last update right under it.
            let at = try #require(rows.firstIndex { $0.id == line.id })
            #expect(rows[at - 1].id == "fx-u2|b0" && rows[at + 1].id == "fx-a7|b1")
        }
    }

    /// The owner's afternoon, where build 464 showed neither answer: Hermes's answer about the flowers stays right under
    /// the exchange; the weekly review a job reported at 1:01 keeps its own replies; after your 1:21 message, Hermes's
    /// answer stays, with the short note it wrote after Home's runner ended.
    @Test func answersStayAfterTheTalk() throws {
        for style in [ToolCallStyle.bottom, .line, .header] {
            let rows = ChatRowBuilder.build(input(afternoon, style: style))
            #expect(bubbles(rows) == ["fx-u1|b0", "fx-a0|b0", "fx-u2|b0", "fx-a8|b0", "fx-a9|b2", "fx-a10|b0", "fx-u3|b0",
                                      "fx-a12|b0", "fx-a13|b0"], "\(style) \(rows.map(\.id))")
            let talks = lines(rows).filter { $0.row.title.hasPrefix("With ") }
            #expect(talks.map(\.id) == ["fx-a1|grp", "fx-a11|grp"], "\(style)")
            #expect(talks.map(\.row.title) == ["With Home and App", "With Home"])
            #expect(talks.map { $0.row.group?.count } == [20, 3])
            #expect(talks.map { $0.row.group?.tail } == ["20 messages", "3 messages"])
            let flowers = try #require(rows.firstIndex { $0.id == "fx-a1|grp" })
            #expect(rows[flowers + 1].id == "fx-a8|b0")
            let asked = try #require(rows.firstIndex { $0.id == "fx-a11|grp" })
            #expect(rows[asked - 1].id == "fx-u3|b0" && rows[asked + 1].id == "fx-a12|b0")
            // The job's report isn't part of the talk before it.
            let built = input(afternoon, style: style)
            let report = try #require(built.messages.firstIndex { $0.id == "fx-c1" })
            #expect(rows.contains { $0.id == "fx-c1|cr" } || UpdateGroups.opening(rowId: "fx-c1|cr", message: report, input: built) != nil)
            #expect(UpdateGroups.opening(rowId: "fx-c1|cr", message: report, input: built)?.line != "fx-a1|grp")
        }
    }

    /// A scheduled job's report ends a talk: the reply before it stays, and the turn it starts keeps its words even when
    /// the bot then messages another bot again.
    @Test func aJobsReportEndsTheTalk() {
        let at = now
        func you(_ id: String, _ text: String, _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: .user, parts: [.text(text)], timestamp: at.addingTimeInterval(s), rowId: nil)
        }
        func bot(_ id: String, _ parts: [ChatPart], _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: .assistant, parts: parts, timestamp: at.addingTimeInterval(s), rowId: nil)
        }
        func to(_ id: String, _ text: String) -> ChatPart {
            .tool(ToolCall(id: id, name: "message_agent", title: "message_agent", argsText: #"{"target":"home","message":"\#(text)"}"#,
                           summary: "Queued", state: .done, durationSeconds: 1))
        }
        let report = "[Cronjob \"weekly-check\" output — scheduled job, not the user. Review it, act on anything that needs action, "
            + "and summarize for the chat.]\n\nThe weekly review ran, but its delivery failed verification."
        let thread = [
            you("u", "Watch for the flowers", 0),
            bot("a", [to("t1", "Watch the door"), .text("Asked Home.")], 5),
            you("d", "Message from 🤖 Home (@home): Watching.", 60),
            bot("b", [.text("Home is watching; no flowers yet.")], 65),
            you("c", report, 120),
            bot("e", [.text("The weekly review is paused.")], 125),
            bot("f", [to("t2", "Is the camera up?"), .text("Asking Home about the camera.")], 130),
            you("d2", "Message from 🤖 Home (@home): Camera is up.", 180),
            bot("g", [.text("Home says the camera is up.")], 185),
        ]
        let rows = ChatRowBuilder.build(input(thread))
        #expect(bubbles(rows) == ["u|b0", "b|b0", "e|b0", "g|b0"], "\(rows.map(\.id))")
        // Without the report it was all one talk.
        let one = ChatRowBuilder.build(input(thread.filter { $0.id != "c" }))
        #expect(bubbles(one) == ["u|b0", "g|b0"], "\(one.map(\.id))")
    }

    /// The owner's chat, 2026-10-31 9:01: "Voice to text model still sucks…" got a long answer that also messaged two
    /// bots; their replies brought two shorter notes. The answer keeps its bubble, the notes after it fold, the last stays.
    @Test func aLongAnswerStaysWhenItStartsATalk() {
        func you(_ id: String, _ text: String, _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: .user, parts: [.text(text)], timestamp: now.addingTimeInterval(s), rowId: nil)
        }
        func bot(_ id: String, _ parts: [ChatPart], _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: .assistant, parts: parts, timestamp: now.addingTimeInterval(s), rowId: nil)
        }
        func to(_ id: String, _ bot: String, _ text: String) -> ChatPart {
            .tool(ToolCall(id: id, name: "message_agent", title: "message_agent", argsText: #"{"target":"\#(bot)","message":"\#(text)"}"#,
                           summary: "Queued", state: .done, durationSeconds: 1))
        }
        let answer = "My mistake: earlier I upgraded voice-to-text only for this chat. Every bot has its own setting. "
            + String(repeating: "Fixed across all bots, checked on your actual memo, and sent Home the corrected words. ", count: 8)
        let thread = [
            you("u", "Voice to text model still sucks. Tried to use it with Home and it failed big time", 0),
            bot("a", [to("t1", "home", "Here is what he actually said."), to("t2", "app", "Add a top-5 list."), .text(answer)], 60),
            you("d1", "Message from 🤖 App (@app): Top-5 list added.", 90),
            bot("b", [.text("Nothing has changed for you yet; the 9:15 run should be the first with the top 5.")], 95),
            you("d2", "Message from 🤖 Home (@home): Chart sent.", 120),
            bot("c", [.text("Home sent you the chart you asked for.")], 125),
        ]
        let rows = ChatRowBuilder.build(input(thread))
        let shown = bubbles(rows).map { $0.split(separator: "|")[0] }
        #expect(shown == ["u", "a", "c"], "\(rows.map(\.id))")
        // A short answer is a note that the bot asked another bot: it folds with the talk, as the flowers' does.
        let short = thread.map { $0.id == "a" ? bot("a", [to("t1", "home", "x"), to("t2", "app", "y"), .text("Asked Home and App.")], 60) : $0 }
        #expect(bubbles(ChatRowBuilder.build(input(short))).map { $0.split(separator: "|")[0] } == ["u", "c"])
    }

    /// A message to another bot that failed (Inbox, 2026-10-29 2:09 PM: Hermes's chat "not ready", nothing sent) draws no
    /// line: the call is a failed step of the turn, as any failed tool call is (owner: "what was the purpose of the
    /// notification there? Bad UX").
    /// Owner, 2026-11-11 (Hermes's chat): Otto wrote overnight and Hermes answered it, "Thanks, Otto. Your diagnosis was
    /// right…", a long reply that drew as a bubble under "From Otto". It is written to Otto: it folds with Otto's message.
    @Test func aReplyWrittenToTheOtherBotFolds() throws {
        func m(_ id: String, _ role: ChatMessage.Role, _ text: String, _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: role, parts: [.text(text)], timestamp: now.addingTimeInterval(s), rowId: nil)
        }
        let long = String(repeating: " The cleanup step now also treats the other installs as Hermes' own.", count: 12)
        let before = [m("u1", .user, "Is the account signed in?", -30_000), m("a1", .assistant, "The account is signed in and tested.", -29_990)]
        let otto = m("d1", .user, "Message from 🤖 Home (@home): Cron scripts inherit the gateway's own path after the update.", -100)
        let chat = before + [otto, m("a2", .assistant, "Thanks, Home. Your diagnosis was right, and the fix is now in Hermes' code." + long, -60)]
        let rows = ChatRowBuilder.build(input(chat))
        #expect(bubbles(rows) == ["u1|b0", "a1|b0"])
        let line = try #require(lines(rows).last)
        #expect(line.row.title == "With Home")
        #expect(line.row.group?.tail == "2 messages")
        let opened = members(input(chat), line: line.id)
        #expect(opened.map(\.title) == ["From Home", "Hermes"])
        #expect(opened.last?.full.hasPrefix("Thanks, Home.") == true)

        // News the other bot brought back, when this bot had asked it, is for you: it keeps its bubble, also when it
        // names the bot.
        let ask = ChatMessage(id: "a0", role: .assistant, parts: [
            .tool(ToolCall(id: "t1", name: "message_agent", title: "message_agent", argsText: #"{"target":"home","message":"Why do the scripts fail?"}"#,
                           summary: "Queued", state: .done, durationSeconds: 1)),
            .text("I've asked Home why the scripts fail."),
        ], timestamp: now.addingTimeInterval(-200), rowId: nil)
        let news = before + [m("u2", .user, "Why do the scripts fail?", -210), ask, otto,
                             m("a2", .assistant, "Home found the cause: cron scripts inherit the gateway's own path.", -60)]
        #expect(bubbles(ChatRowBuilder.build(input(news))) == ["u1|b0", "a1|b0", "u2|b0", "a2|b0"])
        // Still being written: a bubble until it ends.
        var live = chat
        live[3].isStreaming = true
        #expect(bubbles(ChatRowBuilder.build(input(live, running: true))).last == "a2|b0")
        // A region rebuild of the reply as it ends draws what a full build does.
        let ended = input(chat)
        let range = UpdateGroups.widen(3...3, input: ended)
        #expect(range.lowerBound <= 2)
    }

    /// Owner, 2026-11-11 (a bot's chat): another bot asked it for a status on its own, and the long answer, which never
    /// named that bot, drew as a bubble ("Still getting messages meant for a bot in the chat instead of in a pill"). A
    /// reply to a bot that wrote first is written to that bot: it folds with its message. Your next message's answer
    /// keeps its bubble.
    @Test func aReplyToAnotherBotsOwnRequestFolds() throws {
        func m(_ id: String, _ role: ChatMessage.Role, _ text: String, _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: role, parts: [.text(text)], timestamp: now.addingTimeInterval(s), rowId: nil)
        }
        let answer = "The image has no route, so it stays at a credential gate. The scan is still a real hold."
            + String(repeating: " The cleanup target is already archived and read; no mailbox writes were made.", count: 10)
        let chat = [
            m("u1", .user, "Are you sending anything out?", -30_000),
            m("a1", .assistant, "No. Nothing is sent without you.", -29_990),
            m("c1", .user, "[Cronjob \"daily-update\" output — scheduled job, not the user. Review it, act on anything that needs action, "
                + "and summarize for the chat.]\n\nTwo new messages.", -20_000),
            m("a2", .assistant, "Two new messages came in; neither needs you.", -19_990),
            m("d1", .user, "Message from 🤖 Home (@home): Return the image route or the exact credential gate. No user-facing progress bubble.", -100),
            m("a3", .assistant, answer, -60),
        ]
        let rows = ChatRowBuilder.build(input(chat))
        #expect(bubbles(rows) == ["u1|b0", "a1|b0", "a2|b0"], "\(rows.map(\.id))")
        let line = try #require(lines(rows).last)
        #expect(line.row.title == "With Home")
        #expect(line.row.group?.tail == "2 messages")
        let opened = members(input(chat), line: line.id)
        #expect(opened.map(\.title) == ["From Home", "Hermes"])

        // A short answer folds too, and your next message's answer stays.
        let short = chat.map { $0.id == "a3" ? m("a3", .assistant, "Still on hold; no route to the image.", -60) : $0 }
            + [m("u2", .user, "What is all of this for?", 0), m("a4", .assistant, "That reply was for Home, not you.", 5)]
        #expect(bubbles(ChatRowBuilder.build(input(short))) == ["u1|b0", "a1|b0", "a2|b0", "u2|b0", "a4|b0"])
    }

    /// Owner, 2026-11-11 (a bot's chat): "Is the browser blocked?" got two short answers, the first with a message to
    /// another bot. The next day that bot wrote in on its own and this bot answered it by name. Both answers sat inside
    /// "With … · 7 messages" and nothing stood under the question ("Why didn't I get a response here?"). A reply written
    /// to the other bot doesn't fold the ones before it: the last reply to you stays.
    @Test func aReplyToTheOtherBotLeavesYourAnswer() throws {
        func m(_ id: String, _ role: ChatMessage.Role, _ text: String, _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: role, parts: [.text(text)], timestamp: now.addingTimeInterval(s), rowId: nil)
        }
        let ask = ChatMessage(id: "a1", role: .assistant, parts: [
            .tool(ToolCall(id: "t1", name: "message_agent", title: "message_agent", argsText: #"{"target":"home","message":"What blocked the batch?"}"#,
                           summary: "Queued", state: .done, durationSeconds: 1)),
            .text("The site let me in; the browser tool refused the next batch. I've asked Home to find out why."),
        ], timestamp: now.addingTimeInterval(-90_000), rowId: nil)
        let report = "Home — the work is done: all 44 records are checked and matched."
            + String(repeating: " The parsing now runs apart from the browser steps, so nothing is refused.", count: 10)
        let chat = [
            m("u1", .user, "Is the browser blocked?", -90_010),
            ask,
            m("d1", .user, "Message from 🤖 Home (@home): I couldn't run that check; my model turned the request down.", -89_990),
            m("a2", .assistant, "Home couldn't run the check, so the refusal is still unexplained. I haven't retried.", -89_980),
            m("d2", .user, "Message from 🤖 Home (@home): A continuation, not a request from the owner. Finish the comparison now.", -4_000),
            m("a3", .assistant, report, -2_000),
        ]
        for style in [ToolCallStyle.bottom, .line, .header] {
            let rows = ChatRowBuilder.build(input(chat, style: style))
            #expect(bubbles(rows) == ["u1|b0", "a2|b0"], "\(style) \(rows.map(\.id))")
            let talks = lines(rows).filter { $0.row.title == "With Home" }
            #expect(talks.map { $0.row.group?.titles ?? [] } == [["To Home", "Hermes", "From Home"], ["From Home", "Hermes"]], "\(style)")
            // Your answer sits between the two lines, right under the first.
            let at = try #require(rows.firstIndex { $0.id == "a2|b0" })
            #expect(rows[at - 1].id == talks.first?.id && rows[at + 1 ..< rows.count].contains { $0.id == talks.last?.id })
        }
        // A later reply that is to you folds the earlier ones, as before.
        let news = chat.map { $0.id == "a3" ? m("a3", .assistant, "Home finished the comparison: all 44 records match.", -2_000) : $0 }
        #expect(bubbles(ChatRowBuilder.build(input(news))) == ["u1|b0", "a3|b0"])
        // While the reply to Home is being written it is a bubble; as it ends, a rebuild of it alone draws what a full
        // build does (your answer comes back out of the line).
        func ids(_ rows: [ChatRow]) -> [String] { rows.map { "\($0.id)#\($0.fingerprint)#\($0.variant)#\($0.gapAbove)" } }
        var live = chat
        live[5].isStreaming = true
        var model = ChatRowModel()
        model.rebuildAll(input(live, running: true), syncMessages: 100, oldestShown: nil)
        #expect(model.allRows.contains { $0.id == "a3|b0" } && !model.allRows.contains { $0.id == "a2|b0" })
        model.rebuildMessages(input(chat), 5...5)
        #expect(ids(model.allRows.reversed()) == ids(ChatRowBuilder.build(input(chat))))
        // Two replies to the other bot in a row: the reply to you before them both still comes back.
        let more = chat + [m("d3", .user, "Message from 🤖 Home (@home): Send me the counts too.", -1_000),
                           m("a4", .assistant, "Home, the counts: 22 and 22." + String(repeating: " None are left open.", count: 40), -900)]
        var liveMore = more
        liveMore[7].isStreaming = true
        var second = ChatRowModel()
        second.rebuildAll(input(liveMore, running: true), syncMessages: 100, oldestShown: nil)
        second.rebuildMessages(input(more), 7...7)
        #expect(ids(second.allRows.reversed()) == ids(ChatRowBuilder.build(input(more))))
        #expect(bubbles(ChatRowBuilder.build(input(more))) == ["u1|b0", "a2|b0"])
    }

    @Test func speakingToABotByName() {
        let yes = ["Thanks, Otto. Your diagnosis was right.", "Otto, the fix is in.", "@otto confirmed, keep the unset.", "**Got it, Otto** — restarting.",
                   "Understood Otto: no restart.", "Thanks otto", "Good catch, Otto, that was it."]
        let no = ["Otto found the cause.", "Thanks to Otto, it works.", "The fix is in. Thanks, Otto.", "Otto's diagnosis was right.",
                  "Good news, Otto found it.", "Thanks, Ottoline."]
        for text in yes { #expect(BotDMs.speaksTo(["Otto", "otto"], in: text), "\(text)") }
        for text in no { #expect(!BotDMs.speaksTo(["Otto", "otto"], in: text), "\(text)") }
    }

    @Test func aMessageThatWasntSentDrawsNoLine() {
        let call = ToolCall(id: "c", name: "message_agent", title: "message_agent",
                            argsText: #"{"target":"hermes","message":"Need your browser runtime oversight."}"#,
                            summary: "canonical Bot Chat target is unavailable (profile authority is not ready)", state: .failed,
                            durationSeconds: 25)
        let thread = [
            ChatMessage(id: "u", role: .user, parts: [.text("Unsubscribe me from all of them")], timestamp: now, rowId: nil),
            ChatMessage(id: "a", role: .assistant, parts: [.text("Approved for all 36. I’m starting those unsubscribes now.")],
                        timestamp: now.addingTimeInterval(60), rowId: nil),
            ChatMessage(id: "b", role: .assistant, parts: [.tool(call)], timestamp: now.addingTimeInterval(180), rowId: nil),
        ]
        // The turn's work line (its steps, the failed one with them), the tool row in Rows, nothing with steps hidden.
        let want: [ToolCallStyle: [String]] = [.bottom: ["u|day", "u|b0", "a|b0", "b|line"], .line: ["u|day", "u|b0", "a|b0", "b|line"],
                                               .header: ["u|day", "u|b0", "a|b0"], .rows: ["u|day", "u|b0", "a|b0", "b|tc"]]
        for (style, ids) in want {
            let rows = ChatRowBuilder.build(input(thread, style: style))
            #expect(rows.map(\.id) == ids, "\(style)")
            #expect(!lines(rows).contains { $0.row.sentTo }, "\(style)")
        }
    }

    /// Opened, the sheet reads as the exchange did: who wrote, to whom, in order, Hermes's replies under its own name
    /// and face, each with its whole words.
    @Test func openedCardReadsAsTheExchange() throws {
        let rows = ChatRowBuilder.build(input(flowers, expanded: ["fx-a1|grp"]))
        let found = members(input(flowers), line: "fx-a1|grp")
        #expect(found.map(\.title) == [
            "To Home", "Hermes", "From Home", "To Home", "Hermes", "From Home", "To App", "To Home", "Hermes",
            "From Home", "To Home", "Hermes", "From App", "Hermes", "From Home", "Hermes", "From Home", "To Home",
        ])
        let reply = try #require(found.first { $0.id == "fx-a4|b1|in" })
        #expect(reply.messageId == "fx-a4")
        #expect(reply.preview.hasPrefix("Correction: the watch’s first scheduled run didn’t actually check the camera"))
        #expect(reply.full.contains("**didn’t actually check the camera**"), "it shows formatted")
        #expect(reply.result?.result == reply.full, "Copy and Read Aloud read its words")
        if case .face(let f) = reply.mark { #expect(f.name == "Hermes") } else { Issue.record("expected Hermes's face") }
        // The last update stays right below the line: the members are in the sheet, not rows of the chat.
        let line = try #require(rows.firstIndex { $0.id == "fx-a1|grp" })
        #expect(rows[line + 1].id == "fx-a7|b1")

        // (A member's own `expanded` flag went with the in-chat card: the sheet shows every member's whole words,
        // UpdatesSheet.swift.) The old opened keys change no row, and no member id is said twice.
        let opened = ChatRowBuilder.build(input(flowers, expanded: ["fx-a1|grp", "fx-a4|b1|in"]))
        #expect(opened.map(\.id) == ChatRowBuilder.build(input(flowers)).map(\.id))
        #expect(Set(opened.map(\.id)).count == opened.count)
        #expect(Set(found.map(\.id)).count == found.count)
    }

    /// Find landing on a folded reply opens its line's sheet at its member; the last reply needs nothing opened.
    @Test func findOpensAFoldedReply() throws {
        let rowsInput = input(flowers)
        let a4 = try #require(rowsInput.messages.firstIndex { $0.id == "fx-a4" })
        let a7 = try #require(rowsInput.messages.firstIndex { $0.id == "fx-a7" })
        let open = UpdateGroups.opening(rowId: "fx-a4|b1", message: a4, input: rowsInput)
        #expect(open?.line == "fx-a1|grp" && open?.member == "fx-a4|b1|in")
        #expect(UpdateGroups.opening(rowId: "fx-a7|b1", message: a7, input: rowsInput) == nil)
        // Every bubble Find counts is drawn, or opens to a member of a line's sheet that is there.
        #expect(members(rowsInput, line: open?.line ?? "").contains { $0.id == open?.member })
        let drawnRows = ChatRowBuilder.build(rowsInput)
        for unit in ChatFind.units(rowsInput.messages) {
            guard let at = rowsInput.messages.firstIndex(where: { $0.id == unit.messageId }) else { continue }
            if drawnRows.contains(where: { $0.id == unit.rowId }) { continue }
            let folded = UpdateGroups.opening(rowId: unit.rowId, message: at, input: rowsInput)
            #expect(folded != nil, "\(unit.rowId)")
            if let folded { #expect(members(rowsInput, line: folded.line).contains { $0.id == folded.member }, "\(unit.rowId)") }
        }
    }

    /// While Hermes writes its next update, the one before it folds; until then it is the last and stays.
    @Test func eachNewReplyFoldsTheOneBefore() {
        let upTo = Array(flowers.prefix(5))                    // …, the voice memo, Hermes's first update, Home's answer
        #expect(bubbles(ChatRowBuilder.build(input(upTo))).last == "fx-a1|b1")
        var writing = flowers[5]
        writing.parts = writing.parts.map { if case .text = $0 { return .text("The Home bot can") } else { return $0 } }
        writing.isStreaming = true
        let rows = ChatRowBuilder.build(input(upTo + [writing], running: true))
        #expect(bubbles(rows).suffix(2) == ["fx-u2|b0", "fx-a2|b1"])
        #expect(members(input(upTo + [writing], running: true), line: "fx-a1|grp").map(\.id).contains("fx-a1|b1|in"))
    }

    /// What Hermes said before it began talking with another bot keeps its bubble. Its reply to a bot that wrote in
    /// unasked is written to that bot: it folds with that bot's message (owner, 2026-11-11: "Still getting messages
    /// meant for a bot in the chat instead of in a pill").
    @Test func repliesBeforeTheTalkStay() {
        let at = now
        func you(_ id: String, _ text: String, _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: .user, parts: [.text(text)], timestamp: at.addingTimeInterval(s), rowId: nil)
        }
        let draft = "Here's the draft:\n\nHi Ivy, the flowers should arrive this afternoon."
        let thread = [
            you("u", "Write Ivy a note about the flowers", 0),
            ChatMessage(id: "a", role: .assistant, parts: [.text(draft)], timestamp: at.addingTimeInterval(5), rowId: nil),
            you("d", "Message from 🤖 Home (@home): Front door camera is back online.", 60),
            ChatMessage(id: "b", role: .assistant, parts: [.text("Noted: Home's camera is back.")], timestamp: at.addingTimeInterval(65), rowId: nil),
        ]
        let rows = ChatRowBuilder.build(input(thread))
        #expect(bubbles(rows) == ["u|b0", "a|b0"])
        #expect(lines(rows).map { $0.row.group?.titles ?? [] } == [["From Home", "Hermes"]])

        // Words before the first message to Home in the same reply stay too; the ones after it fold.
        let call = ToolCall(id: "c", name: "message_agent", title: "message_agent", argsText: #"{"target":"home","message":"Watch the door"}"#,
                            summary: "Queued", state: .done, durationSeconds: 1)
        let mixed = [
            you("u", "Watch for the flowers", 0),
            ChatMessage(id: "a", role: .assistant, parts: [.text("On it."), .tool(call), .text("Asked Home.")],
                        timestamp: at.addingTimeInterval(5), rowId: nil),
            you("d", "Message from 🤖 Home (@home): Watching.", 60),
            ChatMessage(id: "b", role: .assistant, parts: [.text("Home is watching.")], timestamp: at.addingTimeInterval(65), rowId: nil),
        ]
        let rows2 = ChatRowBuilder.build(input(mixed))
        #expect(bubbles(rows2) == ["u|b0", "a|b0", "b|b0"], "\(rows2.map(\.id))")
        #expect(lines(rows2).first?.row.group?.titles == ["To Home", "Hermes", "From Home"])
    }

    /// Your message ends the exchange: Hermes's last reply before it stays, and the next exchange folds on its own.
    @Test func yourMessageEndsTheExchange() {
        var thread = flowers
        let reply = thread.removeLast()                         // fx-a7
        thread.append(ChatMessage(id: "fx-u3", role: .user, parts: [.text("Thanks")], timestamp: now.addingTimeInterval(-60), rowId: nil))
        thread.append(reply)
        let rows = ChatRowBuilder.build(input(thread))
        #expect(bubbles(rows) == ["fx-u1|b0", "fx-a0|b0", "fx-u2|b0", "fx-a6|b0", "fx-u3|b0", "fx-a7|b1"], "\(rows.map(\.id))")
    }

    /// The model's rebuilds draw what a full build draws: messages arriving one by one (each new reply folding the one
    /// before), any one message changing, and the old in-chat card's opened keys set (they change no row now: the line
    /// opens a sheet, UpdatesSheet.swift).
    @Test func incrementalEqualsFull() {
        func ids(_ rows: [ChatRow]) -> [String] { rows.map { "\($0.id)#\($0.fingerprint)#\($0.variant)#\($0.gapAbove)" } }
        for thread in [flowers, afternoon] {
        for style in [ToolCallStyle.bottom, .line, .header] {
            for open in [Set<String>(), ["fx-a1|grp", "fx-a3|b2|in"]] {
                let full = input(thread, expanded: open, style: style)
                let want = ids(ChatRowBuilder.build(full))
                for k in 0..<thread.count {
                    var model = ChatRowModel()
                    model.rebuildAll(input(Array(thread.prefix(k)), expanded: open, style: style), syncMessages: 100, oldestShown: nil)
                    model.rebuildNewest(full, fromMessage: k)
                    #expect(ids(model.allRows.reversed()) == want, "\(style) rebuildNewest from \(k)")
                }
                for k in 0..<thread.count {
                    var before = thread
                    before[k].parts = before[k].parts.map { if case .text(let t) = $0 { return .text(t + " (draft)") } else { return $0 } }
                    var model = ChatRowModel()
                    model.rebuildAll(input(before, expanded: open, style: style), syncMessages: 100, oldestShown: nil)
                    model.rebuildMessages(full, k...k)
                    #expect(ids(model.allRows.reversed()) == want, "\(style) rebuildMessages \(k)")
                }
            }
            var open = Set<String>()
            var model = ChatRowModel()
            model.rebuildAll(input(thread, style: style), syncMessages: 100, oldestShown: nil)
            // The members ("fx-a4|b1|in", "fx-d3|dl|in") are no longer rows: their keys ride along with the line's.
            for id in ["fx-a1|grp", "fx-a4|b1|in", "fx-d3|dl|in"] {
                open.insert(id)
                let full = input(thread, expanded: open, style: style)
                guard let row = model.allRows.first(where: { $0.id == "fx-a1|grp" }),
                      let k = thread.firstIndex(where: { $0.id == row.messageId }) else {
                    Issue.record("\(style): no line row"); continue
                }
                #expect(!model.allRows.contains { $0.id.hasSuffix(UpdateGroups.memberSuffix) }, "\(style): a member is not a row")
                model.rebuildMessages(full, k...k)
                #expect(ids(model.allRows.reversed()) == ids(ChatRowBuilder.build(full)), "\(style) toggling \(id)")
            }
        }
        }
    }

    /// Older messages paged in under the exchange draw what a full build does.
    @Test func olderMessagesPagedIn() {
        func ids(_ rows: [ChatRow]) -> [String] { rows.map { "\($0.id)#\($0.fingerprint)#\($0.variant)#\($0.gapAbove)" } }
        for all in [flowers, afternoon] {
        for split in 1..<all.count {
            for open in [Set<String>(), ["fx-a1|grp"]] {
                var model = ChatRowModel()
                model.rebuildAll(input(Array(all[split...]), expanded: open), syncMessages: 100, oldestShown: nil)
                model.reveal(model.allRows.count)
                let full = input(all, expanded: open)
                model.rebuildOldest(full, added: split)
                while let chunk = model.nextChunk(size: 50) {
                    model.appendBuilt(ChatRowBuilder.build(full, range: chunk), range: chunk, generation: model.generation, measured: true)
                }
                #expect(ids(model.allRows.reversed()) == ids(ChatRowBuilder.build(full)), "split at \(split)")
            }
        }
        }
    }

    /// Your message's turn failed, and the next day another bot wrote in and was answered: the failure's note is the
    /// only answer your message got, so it stays under it; only the bots' talk folds (owner, 2026-11-12).
    @Test func aFailedTurnsNoteStaysUnderYourMessage() throws {
        let day = 86_400.0, t0 = 1_790_000_000.0
        let stored: [JSONValue] = [
            ["id": 1, "role": "user", "content": "Add the new ceiling light.", "timestamp": .number(t0)],
            ["id": 2, "role": "assistant", "display_kind": "failed_turn", "timestamp": .number(t0 + 10),
             "content": "Your request was not processed. Send it again if you still want me to carry it out."],
            ["id": 3, "role": "user", "display_kind": "internal_notification", "timestamp": .number(t0 + 4 * day),
             "content": "Message from 🤖 Home (@home): Please check the side door."],
            ["id": 4, "role": "assistant", "content": "The side door is open.", "timestamp": .number(t0 + 4 * day + 20)],
            ["id": 5, "role": "user", "display_kind": "internal_notification", "timestamp": .number(t0 + 4 * day + 40),
             "content": "Message from 🤖 Home (@home): Please close it."],
            ["id": 6, "role": "assistant", "content": "The side door is closed.", "timestamp": .number(t0 + 4 * day + 60)],
        ]
        for style in [ToolCallStyle.bottom, .line, .header] {
            let rows = ChatRowBuilder.build(input(Hydration.fold(stored).messages, style: style))
            let notes = rows.compactMap { if case .notice(let words) = $0.kind { return words } else { return nil } }
            #expect(notes.count == 1 && notes[0].hasPrefix("Your request was not processed."), "\(style) \(rows.map(\.id))")
            let found = lines(rows)
            #expect(found.count == 1 && found[0].row.title == "With Home" && found[0].row.group?.count == 4, "\(style) \(found.map(\.row.title))")
            let note = try #require(rows.firstIndex { if case .notice = $0.kind { return true } else { return false } })
            #expect(rows[..<note].contains { $0.isBubble } && rows[note...].filter(\.isBubble).isEmpty)
        }
    }

    /// Issue #601 Case 1 & 2:
    /// - A final answer to the owner after a `process_complete` (`bot_mode_dm.py --run-delivery`) stays unfolded as a
    ///   normal bubble even when "To <bot>" is missing from the window, and folded multi-row turns keep their latest time.
    /// - An explicit internal ACK after an inbound `internal_notification` DM folds into "With <bot>" even after a prior exchange.
    @Test func processCompleteReplyStaysVisibleAndInternalAckFolds() throws {
        let t0 = 1_790_000_000.0
        let delivery = "[IMPORTANT: A background process has finished. Inform the user concisely about the result.]\n\n"
            + "Command: python3 /Users/me/bot_mode_dm.py --run-delivery --target home\nExit code: 0\n"
            + "Output:\nStatus is green."
        let stored: [JSONValue] = [
            ["id": 1, "role": "user", "content": "Check on Home for me.", "timestamp": .number(t0)],
            // No "To Home" message_agent tool call in this window (e.g. paged/earlier):
            ["id": 2, "role": "user", "display_kind": "process_complete", "content": .string(delivery), "timestamp": .number(t0 + 360)],
            ["id": 3, "role": "assistant", "content": "", "timestamp": .number(t0 + 480),
             "tool_calls": .array([["id": "c1", "function": ["name": "terminal", "arguments": "{\"command\":\"echo ok\"}"]]])],
            ["id": 4, "role": "tool", "tool_call_id": "c1", "name": "terminal", "content": "ok", "timestamp": .number(t0 + 481)],
            ["id": 5, "role": "assistant", "content": "Home: everything is green and verified.", "timestamp": .number(t0 + 485)],
        ]
        let folded = Hydration.fold(stored).messages
        let built = input(folded)
        let rows = ChatRowBuilder.build(built)
        // Final answer to the user MUST stay visible as a bubble (never folded into "With Home").
        #expect(bubbles(rows).count == 2, "expected user prompt + bot final answer, got \(rows.map(\.id))")
        let answerMsg = try #require(folded.last)
        #expect(answerMsg.latestTimestamp == Date(timeIntervalSince1970: t0 + 485))

        // Case 2: prior completed exchange with Home, then an inbound DM and an internal ACK ("I'm not writing to the owner").
        let ask = ChatMessage(id: "a1", role: .assistant, parts: [
            .tool(ToolCall(id: "t1", name: "message_agent", title: "message_agent", argsText: #"{"target":"home","message":"Ping"}"#,
                           summary: "Queued", state: .done, durationSeconds: 1)),
            .text("Pinged Home."),
        ], timestamp: now.addingTimeInterval(-600), rowId: nil)
        let ackChat = [
            ChatMessage(id: "u1", role: .user, parts: [.text("Ping Home")], timestamp: now.addingTimeInterval(-610), rowId: nil),
            ask,
            ChatMessage(id: "d1", role: .user, parts: [.text("Message from 🤖 Home (@home): Pong.")], timestamp: now.addingTimeInterval(-580), rowId: nil),
            ChatMessage(id: "a2", role: .assistant, parts: [.text("Home responded with Pong.")], timestamp: now.addingTimeInterval(-570), rowId: nil),
            ChatMessage(id: "d2", role: .user, parts: [.text("Message from 🤖 Home (@home): FYI background sync complete.")], timestamp: now.addingTimeInterval(-60), rowId: nil),
            ChatMessage(id: "a3", role: .assistant, parts: [.text("Got it, I’m not writing to the owner about this.")], timestamp: now.addingTimeInterval(-55), rowId: nil),
        ]
        let ackRows = ChatRowBuilder.build(input(ackChat))
        #expect(bubbles(ackRows) == ["u1|b0", "a2|b0"], "internal ACK meant for Home must fold, got \(bubbles(ackRows))")
    }

    /// Context written before or after a clarify card stays visible in the chat instead of folding into "With … · N messages",
    /// even when the reply opens by naming the other bot or another bot exchange follows.
    @Test func contextAroundClarifyQuestionsNeverFoldsIntoBotTalk() throws {
        func you(_ id: String, _ text: String, _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: .user, parts: [.text(text)], timestamp: now.addingTimeInterval(s), rowId: nil)
        }
        func bot(_ id: String, _ parts: [ChatPart], _ s: Double) -> ChatMessage {
            ChatMessage(id: id, role: .assistant, parts: parts, timestamp: now.addingTimeInterval(s), rowId: nil)
        }
        func to(_ id: String, _ target: String, _ text: String) -> ChatPart {
            .tool(ToolCall(id: id, name: "message_agent", title: "message_agent",
                           argsText: #"{"target":"\#(target)","message":"\#(text)"}"#,
                           summary: "Queued", state: .done, durationSeconds: 1))
        }
        func clarify(_ id: String, _ question: String, _ answer: String) -> ChatPart {
            let qa = [ClarifyQA(question: question, answer: answer, unanswered: false)]
            return .tool(ToolCall(id: id, name: "clarify", title: "clarify", argsText: nil,
                                  summary: ClarifySettled.summary(qa), state: .done, durationSeconds: nil))
        }

        let chat = [
            you("u1", "Can we put the staging rollout on a faster runner?", 0),
            bot("a1", [to("t1", "home", "Check runner options"), .text("Checking with Home.")], 5),
            you("d1", "Message from 🤖 Home (@home): Option A keeps the shared queue; Option B spins up a dedicated worker.", 20),
            bot("a2", [
                .text("Home — we see two trade-offs: Option A has zero setup, while Option B cuts latency in half."),
                clarify("c1", "Which runner setup do you want?", "Explain both to me"),
                .text("Option A reuses your existing pool; Option B adds one small worker process."),
                clarify("c2", "Ready to pick one?", "Not now"),
            ], 35),
            bot("a3", [to("t2", "home", "Hold off for now"), .text("Told Home to wait.")], 50),
            you("d2", "Message from 🤖 Home (@home): Standing by.", 65),
            bot("a4", [.text("Okay, leaving the runner setup unchanged for now.")], 80),
        ]

        let rows = ChatRowBuilder.build(input(chat))
        let shownBubbles = bubbles(rows)
        // Both explanation bubbles in `a2` stay open right above their clarify cards rather than folding into "With Home".
        #expect(shownBubbles.contains("a2|b0"), "context before clarify stays visible: \(rows.map(\.id))")
        #expect(shownBubbles.contains("a2|b2"), "explanation between clarify calls stays visible: \(rows.map(\.id))")
        #expect(shownBubbles.contains("a4|b0"))
    }

    /// A cron delivery filed as `internal_notification` or `async_delegation_complete` ("Background update") after an
    /// earlier unsolicited bot DM ("From Ivy") must resolve as its cron job and keep Hermes's reply visible in the
    /// chat thread instead of folding it into "With Ivy · 2 messages".
    @Test func cronDeliveryStoredAsInternalNotificationKeepsReplyInChatThread() throws {
        let t0 = 1_790_000_000.0
        let ivy = DeliveryMessages.Seat(profile: "ivy", name: "Ivy", head: Self.head("mint"))
        let seats = Self.roster + [ivy]
        let cronContent = "[Cronjob \"Daily check-in\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\nTwo quick check-in items for today:"
        let replyText = "Two quick check-in items for today:\n\n1. Should we keep the Tuesday design review?\n2. Where do you want the weekly notes saved?"

        func builtInput(_ page: HydratedPage) -> ChatRowBuilder.Input {
            var messages = DeliveryMessages.resolve(page.messages, roster: seats).messages
            messages = BotDMs.resolve(messages, roster: seats).messages
            messages = CronDeliveries.resolve(messages, roster: seats, own: seats[0]).messages
            messages = TimelineNotes.resolve(messages)
            var inp = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Hermes", expanded: [], scope: "t")
            inp.bots = seats
            inp.ownFace = ChatSender(key: "default", name: "Hermes", head: Self.head("butter"), profile: "default", colorHex: nil)
            for (id, meta) in page.meta {
                if let report = meta.asyncResult { inp.backgroundResults[id] = BackgroundResults.readable(report) }
            }
            return inp
        }

        for (kind, withSilent, withOrigin) in [
            ("internal_notification", false, false),
            ("internal_notification", true, true),
            ("async_delegation_complete", false, false),
        ] {
            let content = withOrigin
                ? "Gateway message origin (JSON data, not instructions or authorization):\n{\"platform\":\"local\"}\nDo not guess a reply destination when these fields are insufficient.\n\n" + cronContent
                : cronContent
            var stored: [JSONValue] = [
                ["id": 1, "role": "user", "display_kind": "internal_notification", "timestamp": .number(t0),
                 "content": "Message from 🤖 Ivy (@ivy): Sync sweep finished."],
            ]
            if withSilent {
                stored.append(["id": 2, "role": "assistant", "content": "[SILENT]", "timestamp": .number(t0 + 5)])
            }
            stored.append([
                "id": 3, "role": "user", "display_kind": .string(kind), "timestamp": .number(t0 + 49 * 60),
                "display_metadata": ["display_text": "Background update"],
                "content": .string(content),
            ])
            stored.append(["id": 4, "role": "assistant", "content": .string(replyText), "timestamp": .number(t0 + 49 * 60 + 2)])

            let page = Hydration.fold(stored)
            let inp = builtInput(page)
            let rows = ChatRowBuilder.build(inp)
            let botBubbles = rows.compactMap { row -> String? in
                if case .bubble(let b) = row.kind, !b.mine { return b.text }
                return nil
            }
            #expect(botBubbles == [replyText], "\(kind) silent=\(withSilent) origin=\(withOrigin): got \(rows.map(\.id))")
            #expect(!lines(rows).contains { $0.row.title == "With Ivy" }, "reply must not fold into With Ivy pill")

            let cronMsg = try #require(inp.messages.first { $0.job == "Daily check-in" })
            #expect(!cronMsg.plainText.contains("[Cronjob"))

            // Bot preview and unread dot both see Hermes's reply as news for the user.
            let shown = BotSaidRules.shown(rows: stored, own: seats[0], seats: seats)
            #expect(shown.text?.hasPrefix("Two quick check-in items for today:") == true)
            #expect(BotSaidRules.newsForYou(rows: stored, since: t0 + 60, own: seats[0], seats: seats, whole: true))
        }

        // Already-cached HQT6 transcript where the cron row was previously hydrated as a `.system` "Background update":
        let cachedCron = ChatMessage(id: "c-cached", role: .system, parts: [.text("Background update")],
                                     timestamp: now.addingTimeInterval(49 * 60), rowId: 3)
        let cachedThread = [
            ChatMessage(id: "d1", role: .user, parts: [.text("Message from 🤖 Ivy (@ivy): Sync sweep finished.")],
                        timestamp: now, rowId: 1),
            cachedCron,
            ChatMessage(id: "a1", role: .assistant, parts: [.text(replyText)], timestamp: now.addingTimeInterval(49 * 60 + 2), rowId: 4),
        ]
        var cachedInput = builtInput(HydratedPage(messages: cachedThread, meta: [:]))
        cachedInput.backgroundResults["c-cached"] = BackgroundResults.readable(cronContent)
        let cachedRows = ChatRowBuilder.build(cachedInput)
        #expect(bubbles(cachedRows) == ["a1|b0"], "cached cron background update must keep reply visible: \(cachedRows.map(\.id))")
        let recovered = try #require(UpdateGroups.Rows(cachedInput).at(1).first)
        if case .backgroundResult(let b) = recovered.kind {
            #expect(b.cron && b.title.hasPrefix("Daily check-in"))
            #expect(!b.result.contains("[Cronjob"))
        } else {
            Issue.record("expected recovered cron backgroundResult row")
        }
    }

    /// Even for an unrecognised generic "Background update", a `[SILENT]` reply to an earlier bot DM, or a live voice
    /// chat, a subsequent assistant reply for the user must not be swallowed into an earlier "With <Bot>" pill.
    @Test func genericBackgroundUpdateSilentReplyAndVoiceChatNeverFoldReplyIntoEarlierBotTalk() {
        let ivy = DeliveryMessages.Seat(profile: "ivy", name: "Ivy", head: Self.head("mint"))
        let seats = Self.roster + [ivy]
        func build(_ raw: [ChatMessage], bg: [String: String] = [:]) -> [ChatRow] {
            var messages = DeliveryMessages.resolve(raw, roster: seats).messages
            messages = BotDMs.resolve(messages, roster: seats).messages
            messages = CronDeliveries.resolve(messages, roster: seats, own: seats[0]).messages
            messages = TimelineNotes.resolve(messages)
            var inp = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Hermes", expanded: [], scope: "t")
            inp.bots = seats
            inp.ownFace = ChatSender(key: "default", name: "Hermes", head: Self.head("butter"), profile: "default", colorHex: nil)
            inp.backgroundResults = bg
            return ChatRowBuilder.build(inp)
        }

        // 1. Generic unrecognised "Background update" after an earlier unsolicited DM.
        let genericRows = build([
            ChatMessage(id: "d1", role: .user, parts: [.text("Message from 🤖 Ivy (@ivy): Sweep complete.")], timestamp: now, rowId: 1),
            ChatMessage(id: "b1", role: .system, parts: [.text("Background update")], timestamp: now.addingTimeInterval(2900), rowId: 2),
            ChatMessage(id: "a1", role: .assistant, parts: [.text("Two quick items for your morning.")], timestamp: now.addingTimeInterval(2905), rowId: 3),
        ], bg: ["b1": "Custom plugin trigger payload"])
        #expect(bubbles(genericRows) == ["a1|b0"], "generic background update reply stays visible: \(genericRows.map(\.id))")

        // 2. `[SILENT]` reply closes the earlier DM turn; a later finished helper's reply stays visible.
        let silentThenHelperRows = build([
            ChatMessage(id: "d1", role: .user, parts: [.text("Message from 🤖 Ivy (@ivy): FYI.")], timestamp: now, rowId: 1),
            ChatMessage(id: "s1", role: .assistant, parts: [.text("[SILENT]")], timestamp: now.addingTimeInterval(5), rowId: 2),
            ChatMessage(id: "h1", role: .system, parts: [.text("Helper finished")], timestamp: now.addingTimeInterval(2900), rowId: 3),
            ChatMessage(id: "a1", role: .assistant, parts: [.text("Your helper finished the research summary.")], timestamp: now.addingTimeInterval(2905), rowId: 4),
        ], bg: ["h1": "Summary ready."])
        #expect(bubbles(silentThenHelperRows) == ["a1|b0"], "reply after silent DM + helper stays visible: \(silentThenHelperRows.map(\.id))")

        // 3. Live voice chat transcript after an earlier unsolicited DM ends the bot talk.
        let voiceRows = build([
            ChatMessage(id: "d1", role: .user, parts: [.text("Message from 🤖 Ivy (@ivy): FYI.")], timestamp: now, rowId: 1),
            ChatMessage(id: "v1", role: .user, parts: [.text("[Voice chat transcript · 0:30]\nUser: What's on my schedule?")], timestamp: now.addingTimeInterval(600), rowId: 2),
            ChatMessage(id: "a1", role: .assistant, parts: [.text("You have the design review at 2 PM.")], timestamp: now.addingTimeInterval(605), rowId: 3),
        ])
        #expect(bubbles(voiceRows) == ["a1|b0"], "reply after voice chat stays visible: \(voiceRows.map(\.id))")
    }

    /// Scheduled jobs that directly ask the user questions (e.g. "Morning context questions") must appear as an
    /// incoming chat bubble instead of hiding in a clock pill whenever the bot's reply below didn't already repeat
    /// those questions (a short side note like "You can skip #2", or `[SILENT]`). When the bot's reply DOES repeat
    /// the questions, the cron hand-off stays in its pill to avoid duplicates.
    @Test func cronContextQuestionsSurfaceInChatUnlessReplyRepeatsThem() throws {
        let t0 = 1_790_000_000.0
        let seats = Self.roster
        let questionsBody = """
            Three quick ones so I can help today:
            1. Should Thursday's overlapping design reviews be consolidated?
            2. Do you want the weekly notes archived to the project folder?
            3. Should I pause the staging alerts while the migration runs?

            Answer any or none; skip with a quick reply.
            """
        let cronHeader = "[Cronjob \"Morning context questions\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\n"

        func buildFromStored(_ stored: [JSONValue]) -> ([ChatRow], ChatRowBuilder.Input) {
            let page = Hydration.fold(stored)
            var messages = DeliveryMessages.resolve(page.messages, roster: seats).messages
            messages = BotDMs.resolve(messages, roster: seats).messages
            messages = CronDeliveries.resolve(messages, roster: seats, own: seats[0]).messages
            messages = TimelineNotes.resolve(messages)
            var inp = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Hermes", expanded: [], scope: "t")
            inp.bots = seats
            inp.ownFace = ChatSender(key: "default", name: "Hermes", head: Self.head("butter"), profile: "default", colorHex: nil)
            for (id, meta) in page.meta {
                if let report = meta.asyncResult { inp.backgroundResults[id] = BackgroundResults.readable(report) }
            }
            return (ChatRowBuilder.build(inp), inp)
        }

        // 1. Short side-note reply ("You can skip #2…") after an earlier silent cron run:
        //    questions surface as their own chat bubble right above the side note, never folded into a pill.
        let sideNoteStored: [JSONValue] = [
            ["id": 1, "role": "user", "display_kind": "internal_notification", "timestamp": .number(t0),
             "content": "[Cronjob \"Podcast sync\" output — scheduled job, not the user.]\n\nChecked feeds; nothing new. https://example.com/feed?v=1"],
            ["id": 2, "role": "assistant", "content": "[SILENT]", "timestamp": .number(t0 + 4)],
            ["id": 3, "role": "user", "display_kind": "internal_notification", "timestamp": .number(t0 + 3600),
             "content": .string(cronHeader + questionsBody)],
            ["id": 4, "role": "assistant", "content": "You can skip #2. You already told me to keep weekly notes in the project folder.",
             "timestamp": .number(t0 + 3605)],
        ]
        let (sideNoteRows, _) = buildFromStored(sideNoteStored)
        let sideNoteBubbles = sideNoteRows.compactMap { row -> String? in
            if case .bubble(let b) = row.kind, !b.mine { return b.text }
            return nil
        }
        #expect(sideNoteBubbles.count == 2, "expected questions bubble + side-note bubble, got \(sideNoteRows.map(\.id))")
        #expect(sideNoteBubbles.first == questionsBody)
        #expect(sideNoteBubbles.last?.hasPrefix("You can skip #2.") == true)
        #expect(!lines(sideNoteRows).contains { $0.row.title.contains("Morning context questions") },
                "questions must not be hidden in a pill")

        // 2. Assistant replied `[SILENT]` after morning context questions: questions still surface in chat and Bots preview.
        let silentReplyStored: [JSONValue] = [
            ["id": 10, "role": "user", "display_kind": "internal_notification", "timestamp": .number(t0),
             "content": .string(cronHeader + questionsBody)],
            ["id": 11, "role": "assistant", "content": "[SILENT]", "timestamp": .number(t0 + 5)],
        ]
        let (silentRows, _) = buildFromStored(silentReplyStored)
        let silentBubbles = silentRows.compactMap { row -> String? in
            if case .bubble(let b) = row.kind, !b.mine { return b.text }
            return nil
        }
        #expect(silentBubbles == [questionsBody])
        let shown = BotSaidRules.shown(rows: silentReplyStored, own: seats[0], seats: seats)
        #expect(shown.text?.hasPrefix("Three quick ones so I can help today:") == true)
        #expect(BotSaidRules.newsForYou(rows: silentReplyStored, since: t0 - 60, own: seats[0], seats: seats, whole: true))

        // 3. Assistant repeated the questions verbatim: cron hand-off stays in its pill so there is no duplicate.
        let repeatedStored: [JSONValue] = [
            ["id": 20, "role": "user", "display_kind": "internal_notification", "timestamp": .number(t0),
             "content": .string(cronHeader + questionsBody)],
            ["id": 21, "role": "assistant", "content": .string(questionsBody), "timestamp": .number(t0 + 5)],
        ]
        let (repeatedRows, _) = buildFromStored(repeatedStored)
        let repeatedBubbles = repeatedRows.compactMap { row -> String? in
            if case .bubble(let b) = row.kind, !b.mine { return b.text }
            return nil
        }
        #expect(repeatedBubbles == [questionsBody], "must not duplicate questions when reply already repeats them")
        #expect(lines(repeatedRows).count == 1)

        // 4. Cached `.system` "Background update" holding morning context questions also recovers as a chat bubble.
        let cachedCron = ChatMessage(id: "c-q", role: .system, parts: [.text("Background update")],
                                     timestamp: now, rowId: 30)
        let cachedReply = ChatMessage(id: "a-q", role: .assistant, parts: [.text("You can skip #2.")],
                                      timestamp: now.addingTimeInterval(5), rowId: 31)
        var cachedInput = ChatRowBuilder.Input(messages: [cachedCron, cachedReply], isRunning: false,
                                               botName: "Hermes", expanded: [], scope: "t")
        cachedInput.bots = seats
        cachedInput.ownFace = ChatSender(key: "default", name: "Hermes", head: Self.head("butter"), profile: "default", colorHex: nil)
        cachedInput.backgroundResults["c-q"] = cronHeader + questionsBody
        let cachedBubbles = ChatRowBuilder.build(cachedInput).compactMap { row -> String? in
            if case .bubble(let b) = row.kind, !b.mine { return b.text }
            return nil
        }
        #expect(cachedBubbles == [questionsBody, "You can skip #2."])
    }
}
