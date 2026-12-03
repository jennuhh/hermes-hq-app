// [chat-refine] Chat polish (owner, 2026-11-16): a work line that never shows cut-off words, a gap that says the speaker
// changed, tails on your bubbles under Fewer Timestamps, and one time per minute of replies. Drawing only.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite("Chat · refine")
@MainActor struct ChatRefineTests {
    func call(_ id: String, _ name: String, _ args: String = "{}", seconds: Double? = nil) -> ToolCall {
        ToolCall(id: id, name: name, title: name, argsText: args, summary: nil, state: .done, durationSeconds: seconds)
    }

    func input(_ messages: [ChatMessage], style: ToolCallStyle = .bottom) -> ChatRowBuilder.Input {
        var a = ActivityRowsInput()
        a.style = style
        return ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Hermes", expanded: [], scope: "t", activity: a)
    }

    /// 12:00:00 two days ago, plus `seconds`.
    func at(_ seconds: Double) -> Date {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date().addingTimeInterval(-86_400 * 2))!.addingTimeInterval(seconds)
    }

    func me(_ id: String, _ t: Double, _ words: String = "go") -> ChatMessage {
        ChatMessage(id: id, role: .user, parts: [.text(words)], timestamp: at(t), rowId: nil)
    }

    func bot(_ id: String, _ t: Double, _ parts: [ChatPart] = [.text("ok")]) -> ChatMessage {
        ChatMessage(id: id, role: .assistant, parts: parts, timestamp: at(t), rowId: nil)
    }

    func bubbles(_ rows: [ChatRow]) -> [(id: String, row: ChatRow, bubble: BubbleRow)] {
        rows.compactMap { row in if case .bubble(let b) = row.kind { return (row.messageId, row, b) } else { return nil } }
    }

    // MARK: 3 · tails

    @Test func bubblesKeepTheirTailWithNoInlineTime() {
        let messages = [me("u1", 0), me("u2", 20), bot("a1", 65), me("u3", 600)]
        let all = bubbles(ChatRowBuilder.build(input(messages)))
        let tails = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.bubble.tail) })
        // A run's last bubble has the tail, yours and the bot's alike; the first of your two doesn't.
        #expect(tails == ["u1": false, "u2": true, "a1": true, "u3": true], "\(tails)")
        // No bubble draws an inline time; VoiceOver still gets spokenTime on run ends.
        #expect(all.allSatisfy { $0.bubble.time == nil })
        let spoken = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.bubble.spokenTime != nil) })
        #expect(spoken == ["u1": false, "u2": true, "a1": true, "u3": true])
    }

    // MARK: 7 · centered date and time headers

    @Test func centeredHeadersShowDateOnDayChangeAndClockOnSameDayGap() throws {
        let style = ChatStyle.make(category: .large)
        // First message (2 days ago at 12:00), reply 1 min later (no header), message 45 min later (same-day clock),
        // message next day (date + clock).
        let messages = [me("u1", 0), bot("a1", 60), me("u2", 45 * 60), bot("a2", 46 * 60), me("u3", 24 * 3600)]
        var inp = input(messages)
        inp.now = Date()
        let rows = ChatRowBuilder.build(inp)
        let headers: [(id: String, text: String)] = rows.compactMap { row in
            guard case .day = row.kind, case .line(let line) = TextLayout.make(row, width: 402, style: style).content else { return nil }
            return (row.messageId, line.text.text.string)
        }
        #expect(headers.map(\.id) == ["u1", "u2", "u3"])
        #expect(headers[0].text == ChatRowBuilder.dayLabel(at(0), now: inp.now))
        #expect(headers[1].text == ChatRowBuilder.clock(at(45 * 60)), "same-day 30-min gap shows time only")
        #expect(headers[2].text == ChatRowBuilder.dayLabel(at(24 * 3600), now: inp.now))
        // No bubble draws an inline time in its layout either.
        for row in rows where row.isBubble {
            guard case .bubble(let b) = TextLayout.make(row, width: 402, style: style).content else { continue }
            #expect(b.timeText == nil)
        }
    }

    @Test func pagingInOlderSameDayMessagesUpdatesHeaderToClockOnly() throws {
        let style = ChatStyle.make(category: .large)
        let initial = [me("u2", 45 * 60), bot("a2", 46 * 60)]
        var model = ChatRowModel()
        model.rebuildAll(input(initial), syncMessages: 160, oldestShown: nil)
        let beforeDay = try #require(model.allRows.first { $0.id == "u2|day" })
        if case .line(let line) = TextLayout.make(beforeDay, width: 402, style: style).content {
            #expect(line.text.text.string == ChatRowBuilder.dayLabel(at(45 * 60), now: Date()))
        }
        // Older messages from the same day arrive at the front.
        let paged = [me("u1", 0), bot("a1", 60)] + initial
        model.rebuildOldest(input(paged), added: 2)
        let afterDay = try #require(model.allRows.first { $0.id == "u2|day" })
        if case .line(let line) = TextLayout.make(afterDay, width: 402, style: style).content {
            #expect(line.text.text.string == ChatRowBuilder.clock(at(45 * 60)))
        }
        #expect(beforeDay.fingerprint != afterDay.fingerprint)
    }

    @Test func shortenedWorkLineKeepsFullAccessibilityWords() throws {
        let steps = [call("t1", "tool_describe", #"{"names":["web_search"]}"#),
                     call("t2", "terminal"), call("t3", "read_file", #"{"path":"notes/a-long-name.txt"}"#)]
        let rows = ChatRowBuilder.build(input([me("u1", 0), bot("a1", 65, steps.map { .tool($0) } + [.text("Done.")])]))
        let row = try #require(rows.first { if case .toolRun(let t) = $0.kind { return t.line != nil } else { return false } })
        let layout = TextLayout.layout(row, width: 402, style: ChatStyle.make(category: .large))
        let cell = ChatToolCell(style: .default, reuseIdentifier: nil)
        cell.configure(row, layout: layout)
        let button = try #require(cell.contentView.subviews.first { $0 is UIControl })
        #expect(button.accessibilityLabel?.contains("Checked how to use web search") == true)
        #expect(button.accessibilityLabel?.contains("ran 1 command") == true)
    }

    @Test func aShortenedWorkLineStillNamesFailedHelpers() throws {
        let steps = [call("t1", "tool_describe", #"{"names":["web_search"]}"#), call("t2", "terminal")]
        let message = bot("a1", 65, steps.map { .tool($0) } + [.text("Done.")])
        let helper = ToolCards.DelegateRow(activity: [], durationSeconds: nil, goal: "Check", id: "h1", model: nil,
                                           sessionId: nil, status: .failed, startedAt: nil)
        let row = ChatRowBuilder.oneLineRow(message, steps: steps, thoughts: [], firstThought: nil, lastVisiblePart: 2,
                                            input: input([message]), helpers: [helper])
        guard case .tool(let t) = TextLayout.layout(row, width: 320, style: ChatStyle.make(category: .large)).content else {
            Issue.record("missing line"); return
        }
        #expect(t.title.contains("1 failed"), "\(t.title)")
    }

    // MARK: 4 · 6 · chosen composer defaults

    @Test func composerKeepsItsInsetAndHasTheStrongerPlaceholder() throws {
        var state = ThemeTable.current.state
        state.desktopLook = false
        try ThemeTable.$testSet.withValue(ThemeResolver.resolve(state)) {
            // Owner 2026-11-16: tried 16 pt, kept 26.
            #expect(ChatMetrics.composerSideDown == 26)
            let composer = ComposerView(frame: CGRect(x: 0, y: 0, width: 402, height: 180))
            composer.layoutIfNeeded()
            func labels(_ view: UIView) -> [UILabel] {
                (view as? UILabel).map { [$0] } ?? view.subviews.flatMap { labels($0) }
            }
            let hint = try #require(labels(composer).first { $0.text == "Message" })
            for mode in [UIUserInterfaceStyle.light, .dark] {
                let traits = UITraitCollection(userInterfaceStyle: mode)
                #expect(hint.textColor.resolvedColor(with: traits) == ChatPalette.label2.resolvedColor(with: traits))
            }
        }
    }

    // MARK: 2 · gaps

    @Test func aChangeOfSpeakerHasItsOwnGap() {
        let rows = bubbles(ChatRowBuilder.build(input([me("u1", 0), me("u2", 20), bot("a1", 65), me("u3", 600)])))
        let gaps = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.row.gapAbove) })
        #expect(gaps["u2"] == ChatMetrics.runGap)
        #expect(gaps["a1"] == ChatMetrics.speakerGap && gaps["u3"] == ChatMetrics.speakerGap)
        #expect(ChatMetrics.speakerGap > ChatMetrics.turnGap)
    }

    @Test func theCentredWorkLineStandsInItsOwnRowAlone() throws {
        let parts: [ChatPart] = [.tool(call("t1", "terminal", #"{"command":"npm test"}"#, seconds: 40)),
                                 .tool(call("t2", "read_file", #"{"path":"/a/README.md"}"#, seconds: 2)), .text("All good.")]
        let rows = ChatRowBuilder.build(input([me("u1", 0), bot("a1", 65, parts)]))
        let at = try #require(rows.firstIndex { if case .toolRun(let t) = $0.kind { return t.line != nil && t.group != nil } else { return false } })
        #expect(rows[at].gapAbove == 0, "no gap over the line's 40 pt row")
        guard case .bubble = rows[at + 1].kind else { Issue.record("the reply's words follow its line"); return }
        #expect(rows[at + 1].gapAbove == 0, "nor under it")
    }

    // MARK: 1 · the work line's words

    @Test func aSummaryTooLongForItsRowGivesWayToItsCount() throws {
        // No time known (history): the line says what the reply did, which is longer than a phone is wide.
        let long: [ChatPart] = [.tool(call("t1", "tool_describe", #"{"names":["web_search"]}"#)),
                                .tool(call("t2", "terminal", #"{"command":"python3 scripts/check.py"}"#)),
                                .tool(call("t3", "read_file", #"{"path":"notes/a-rather-long-file-name.txt"}"#)), .text("Done.")]
        let short: [ChatPart] = [.tool(call("t1", "terminal", #"{"command":"ls"}"#)), .tool(call("t2", "terminal", #"{"command":"pwd"}"#)), .text("Done.")]
        func title(_ parts: [ChatPart], style: ToolCallStyle, width: CGFloat, category: UIContentSizeCategory = .large) throws -> (String, String?, String) {
            let rows = ChatRowBuilder.build(input([me("u1", 0), bot("a1", 65, parts)], style: style))
            let row = try #require(rows.first { if case .toolRun(let t) = $0.kind { return t.line != nil } else { return false } })
            guard case .toolRun(let run) = row.kind, let line = run.line,
                  case .tool(let t) = TextLayout.layout(row, width: width, style: ChatStyle.make(category: category)).content else {
                throw CancellationError()
            }
            return (t.title, t.meta, line.title)
        }
        for style in [ToolCallStyle.bottom, .line] {
            let cut = try title(long, style: style, width: 402)
            #expect(cut.2.count > 40, "the summary is the long one: \(cut.2)")
            #expect(cut.0 == "3 steps" && cut.1 == nil, "\(style): \(cut.0) / \(cut.1 ?? "-")")
            // Words that fit are kept (and One Line's count beside them).
            let kept = try title(short, style: style, width: 402)
            #expect(kept.0 == kept.2 && kept.0 == "Ran 2 commands", "\(style): \(kept.0)")
            // A wide chat has room for the long one.
            #expect(try title(long, style: style, width: 1000).0 == cut.2)
            // The largest text: the count, whole.
            #expect(try title(long, style: style, width: 402, category: .accessibilityExtraExtraExtraLarge).0 == "3 steps")
        }
        // A timed line is short by construction and is never swapped.
        let timed: [ChatPart] = [.tool(call("t1", "terminal", #"{"command":"ls"}"#, seconds: 30)), .tool(call("t2", "terminal", #"{"command":"pwd"}"#, seconds: 12)), .text("Done.")]
        #expect(try title(timed, style: .bottom, width: 320).0 == "Worked for 42s · 2 steps")
    }

    // MARK: Calm chat folding & spacing ([calm-chat])

    @Test func olderTasksAddedFoldsAndExpandsOnTap() throws {
        var taskCall = call("t1", "tasks_add", "{}")
        taskCall.card = .tasksAdded([AddedTask(id: "task_1", title: "Review quarterly roadmap", who: "me", bot: nil, due: nil)])
        let a1 = bot("a1", 10, [.tool(taskCall), .text("Added it.")])
        let latestRows = ChatRowBuilder.build(input([me("u1", 0), a1]))
        let openRow = try #require(latestRows.first { if case .activity(.tasksAdded) = $0.kind { return true } else { return false } })
        guard case .activity(.tasksAdded(let openTask)) = openRow.kind else { Issue.record("tasks"); return }
        #expect(!openTask.folded && !openTask.opened)

        // Once another message follows, the earlier TasksAdded card folds to one quiet line.
        let laterMessages = [me("u1", 0), a1, me("u2", 40, "What else?")]
        let foldedRows = ChatRowBuilder.build(input(laterMessages))
        let foldedRow = try #require(foldedRows.first { if case .activity(.tasksAdded) = $0.kind { return true } else { return false } })
        guard case .activity(.tasksAdded(let foldedTask)) = foldedRow.kind else { Issue.record("folded"); return }
        #expect(foldedTask.folded && !foldedTask.opened)
        let style = ChatStyle.make(category: .large)
        let compactLayout = TextLayout.layout(foldedRow, width: 402, style: style)
        guard case .activity(.tasksAdded(let cl)) = compactLayout.content else { Issue.record("layout"); return }
        #expect(!cl.cardShown && cl.lineFrame != nil && compactLayout.height < 56)

        // Tapping expands the full card under the disclosure row.
        var expandedInput = input(laterMessages)
        expandedInput.expanded = [foldedRow.id]
        let expandedRow = try #require(ChatRowBuilder.build(expandedInput).first { $0.id == foldedRow.id })
        let expandedLayout = TextLayout.layout(expandedRow, width: 402, style: style)
        guard case .activity(.tasksAdded(let el)) = expandedLayout.content else { Issue.record("expanded"); return }
        #expect(el.cardShown && el.opened && expandedLayout.height > compactLayout.height)

        // Partial rebuild folds the earlier TasksAdded card live when a new message lands.
        var model = ChatRowModel()
        model.rebuildAll(input([me("u1", 0), a1]), syncMessages: 160, oldestShown: nil)
        model.rebuildNewest(input(laterMessages), touching: ["u2"])
        let held = Array(model.allRows.reversed())
        #expect(held.map(\.id) == foldedRows.map(\.id))
        for i in held.indices { #expect(ChatRowDiff.same(held[i], foldedRows[i])) }
    }

    @Test func speakerChangesAcrossCardsAndQuietStacksKeepCalmSpacing() throws {
        var taskCall = call("t1", "tasks_add", "{}")
        taskCall.card = .tasksAdded([AddedTask(id: "task_1", title: "Track rollout checklist", who: "me", bot: nil, due: nil)])
        let draft1 = ToolCall(id: "d1", name: DraftCards.tool, title: "draft",
                              argsText: ChatJSON.stringify(.object(["app": .string("Slack"), "to": .string("Dana"), "body": .string("Draft 1.")])),
                              summary: nil, state: .done, durationSeconds: nil)
        let draft2 = ToolCall(id: "d2", name: DraftCards.tool, title: "draft",
                              argsText: ChatJSON.stringify(.object(["app": .string("Slack"), "to": .string("Dana"), "body": .string("Draft 2.")])),
                              summary: nil, state: .done, durationSeconds: nil)
        let messages = [
            bot("a1", 10, [.tool(taskCall)]),
            bot("a2", 20, [.tool(draft1)]),
            bot("a3", 30, [.tool(draft2)]),
            me("u1", 40, "What's next?"),
        ]
        var i = input(messages)
        i.drafts = DraftRowsInput(answers: [:], superseded: DraftCards.supersededRowIds(messages))
        let rows = ChatRowBuilder.build(i)
        let tasksIdx = try #require(rows.firstIndex { if case .activity(.tasksAdded) = $0.kind { return true } else { return false } })
        let d1Idx = try #require(rows.firstIndex { $0.id == "a2|draftd1" })
        let d2Idx = try #require(rows.firstIndex { $0.id == "a3|draftd2" })
        let u1Idx = try #require(rows.firstIndex { $0.messageId == "u1" })
        // Adjacent quiet folded rows stack tightly.
        #expect(d1Idx == tasksIdx + 1 && rows[d1Idx].gapAbove == 2)
        // Active card steps clearly below the folded stack.
        #expect(d2Idx == d1Idx + 1 && rows[d2Idx].gapAbove >= 12)
        // User bubble after a card gets full speaker breathing room.
        #expect(rows[u1Idx].gapAbove == ChatMetrics.speakerGap)
    }

    @Test func consecutiveUserBubblesStayEvenlySpacedAcrossZeroRowMessagesAndTimeGaps() throws {
        // An empty/silent assistant row sealed between mid-turn user sends, or a >5 min (<30 min) gap with no
        // centered timestamp header, must never split consecutive same-speaker bubbles into uneven gaps.
        let silentAssistant = bot("a0", 15, [.reasoning("checking privately")])
        let messages = [
            me("u1", 0, "Check the test profile"),
            me("u2", 10, "Fix it."),
            silentAssistant,
            me("u3", 20, "Confirm it works"),
            me("u4", 10 * 60, "Follow up ten minutes later"),
        ]
        var inp = input(messages)
        inp.activity.showReasoning = false
        let full = ChatRowBuilder.build(inp)
        let drawn = bubbles(full)
        #expect(drawn.map(\.id) == ["u1", "u2", "u3", "u4"])
        for entry in drawn.dropFirst() {
            #expect(entry.row.gapAbove == ChatMetrics.runGap, "\(entry.id) had gap \(entry.row.gapAbove)")
        }
        // Range rebuilds and incremental ChatRowModel updates must match the full build.
        let rangeRebuilt = ChatRowBuilder.build(inp, range: 0..<2) + ChatRowBuilder.build(inp, range: 2..<messages.count)
        #expect(rangeRebuilt.map(\.id) == full.map(\.id))
        #expect(rangeRebuilt.map(\.gapAbove) == full.map(\.gapAbove))
        #expect(rangeRebuilt.map(\.variant) == full.map(\.variant))

        var model = ChatRowModel()
        model.rebuildAll(input(Array(messages.prefix(3))), syncMessages: 160, oldestShown: nil)
        model.rebuildNewest(inp, touching: ["u3", "u4"])
        let incremental = Array(model.allRows.reversed())
        #expect(incremental.map(\.id) == full.map(\.id))
        #expect(incremental.map(\.gapAbove) == full.map(\.gapAbove))
        #expect(incremental.map(\.variant) == full.map(\.variant))
    }

    @Test func sendLiftNeverStartsAboveThePrecedingBubble() {
        // A multiline message after composer shrink or a rapid back-to-back send carrying glideCarry > 0 can make
        // the unclamped `source.maxY - (rest.minY + text.maxY) - growth` negative, which would lift the stand-in
        // through the bubble directly above it.
        let source = CGRect(x: 32, y: 612, width: 220, height: 48)
        let rest = CGRect(x: 0, y: 534, width: 402, height: 70)
        let text = CGRect(x: 100, y: 13, width: 260, height: 48)
        let delta = ChatViewController.liftStartDelta(source: source, rest: rest, text: text, growth: 95)
        #expect(delta.y == 0)

        // Normal single-line send from the composer keeps its positive vertical travel.
        let singleSource = CGRect(x: 32, y: 626, width: 80, height: 22)
        let singleRest = CGRect(x: 0, y: 548, width: 402, height: 46)
        let singleText = CGRect(x: 280, y: 13, width: 80, height: 22)
        let singleDelta = ChatViewController.liftStartDelta(source: singleSource, rest: singleRest, text: singleText, growth: 46)
        #expect(singleDelta.y > 0)
    }
}
