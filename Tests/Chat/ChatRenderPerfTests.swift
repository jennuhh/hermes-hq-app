import Foundation
import Testing
import UIKit
@testable import HermesHQNative

// The chat screen's render-path budget: cache trims, streaming versions, the first screen, lazy VoiceOver labels.

@Suite struct ChatCacheTrimTests {
    @Test func trimKeepsTheMostRecentlyUsedHalf() {
        let cache = ChatCache<Int, String>(limit: 10)
        for i in 0..<10 { cache.set(i, "v\(i)") }
        #expect(cache.value(0) == "v0")            // touched: now among the most recent
        cache.set(10, "v10")                      // over the limit: keeps 5
        #expect(cache.count == 5)
        #expect(cache.value(0) == "v0")
        #expect(cache.value(10) == "v10")
        #expect(cache.value(1) == nil && cache.value(5) == nil)
        cache.remove(10)
        #expect(cache.value(10) == nil && cache.count == 4)
        cache.trim(to: 0)
        #expect(cache.count == 0)
        cache.set(1, "a")
        cache.removeAll()
        #expect(cache.count == 0)
    }

    @Test func costsEvictOldestFirstAndReleasedKeysCanWarmAgain() {
        let cache = ChatCache<Int, String>(limit: 1_000, costLimit: 9)
        cache.set(1, "one", cost: 4)
        cache.set(2, "two", cost: 4)
        #expect(cache.value(1) == "one")
        cache.set(3, "three", cost: 4)
        #expect(cache.value(2) == nil)
        #expect(cache.value(1) == "one")
        cache.set(3, "smaller", cost: 1)
        cache.set(2, "new", cost: 4)
        #expect(cache.count == 3)
        cache.set(9, "too large", cost: 20)
        #expect(cache.value(9) == nil)
        cache.trim(to: 1)
        #expect(cache.value(2) == "new")
    }

    @Test func reusedSlotsPreserveOrderAcrossBulkTrimsAndOverwrites() {
        let cache = ChatCache<Int, Int>(limit: 512)
        for i in 0..<2_048 { cache.set(i, i) }
        #expect(cache.count == 512)
        #expect(cache.value(1_535) == nil)
        #expect(cache.value(1_536) == 1_536)
        cache.remove(1_900)
        cache.set(1_900, -1)
        cache.set(2_047, -2)
        cache.trim(to: 3)
        #expect(cache.count == 3)
        #expect(cache.value(1_536) == 1_536)
        #expect(cache.value(1_900) == -1)
        #expect(cache.value(2_047) == -2)
        cache.removeAll()
        for i in 0..<512 { cache.set(i, i) }
        #expect(cache.count == 512)
        #expect(cache.value(1_900) == nil)
        #expect(cache.value(0) == 0)
    }

    @Test func concurrentUseDoesNotCrash() {
        let cache = ChatCache<Int, NSString>(limit: 200)
        DispatchQueue.concurrentPerform(iterations: 8) { worker in
            for i in 0..<2_000 {
                cache.set(worker * 10_000 + i, "\(i)" as NSString)
                _ = cache.value(worker * 10_000 + i / 2)
                if i % 500 == 0 { cache.trim(to: 50) }
            }
        }
        #expect(cache.count <= 200)
    }
}

@MainActor
@Suite(.serialized) struct ChatRenderPerfTests {   // one shared draw pool: a trim mid-test would evict another's pieces
    let style = ChatStyle.make(category: .large)
    let now = Date(timeIntervalSince1970: 1_790_100_000)

    private func bubble(_ text: String, id: String, scope: String, streaming: Bool) -> ChatRow {
        var m = ChatMessage(id: id, role: .assistant, parts: [.text(text)], timestamp: now, rowId: nil)
        m.isStreaming = streaming
        let rows = ChatRowBuilder.build(.init(messages: [m], isRunning: streaming, botName: "Ivy", expanded: [], now: now, scope: scope))
        return rows.first { $0.isBubble }!
    }

    private func pieces(_ layout: RowLayout) -> [(NSAttributedString, CGFloat?)] {
        guard case .bubble(let b) = layout.content else { return [] }
        return b.blocks.flatMap { block in block.pieces.map { ($0.text, block.layoutWidth) } }
    }

    @Test func streamingParagraphsPreserveAttributesAndFallBackForStructuralEdits() throws {
        let stable = "# Overview\n\nA **bold** word and [a link](https://example.com).\n\n"
        let seed = MarkdownRenderer.StreamPass()
        _ = MarkdownRenderer.render(stable + "First", style: style, streaming: true, streamPass: seed)
        let cached = try #require(seed.next)
        let additions = ["First sentence", "First sentence\n\nNext *paragraph*", "Grüße 👋🏿", "Next\nline"]
        for suffix in additions {
            let text = stable + suffix
            let pass = MarkdownRenderer.StreamPass(previous: cached)
            let increment = MarkdownRenderer.render(text, style: style, streaming: true, streamPass: pass)
            let full = MarkdownRenderer.render(text, style: style, streaming: true)
            #expect(pass.reused)
            #expect(increment.plainText == full.plainText)
            #expect(increment.blocks.count == full.blocks.count)
            guard case .text(let x)? = increment.blocks.first, case .text(let y)? = full.blocks.first else {
                Issue.record("Expected a prose block")
                continue
            }
            #expect(x.isEqual(to: y))
        }
        for text in ["Edited\n\nCurrent", stable + "[a]: https://example.com", stable + "```\nswift\n```",
                     stable + "| a | b |\n| - | - |", stable + "<think>hidden</think>"] {
            let pass = MarkdownRenderer.StreamPass(previous: cached)
            let result = MarkdownRenderer.render(text, style: style, streaming: true, streamPass: pass)
            let full = MarkdownRenderer.render(text, style: style, streaming: true)
            #expect(result.plainText == full.plainText)
            #expect(result.blocks.count == full.blocks.count)
            if !text.contains("<think>") { #expect(!pass.reused) }
        }
    }

    @Test func giantColdRowWaitsForBackgroundLayoutAndRetainsTheWholeCopy() async throws {
        // Repeated runs can share the process-wide layout cache. Give each cold input its own fingerprint.
        let text = UUID().uuidString + " " + String(repeating: "word ", count: 15_000)
        let spy = session([text])
        let chat = ChatViewController(session: spy)
        func hasBubble() -> Bool {
            chat.debugLayouts.contains { if case .bubble = $0.content { return true }; return false }
        }
        #expect(!hasBubble())
        chat.loadViewIfNeeded()
        #expect(await waitUntil(timeout: .seconds(5)) { hasBubble() })
        let bubble = chat.debugLayouts.compactMap { layout -> BubbleLayout? in
            if case .bubble(let block) = layout.content { return block }
            return nil
        }.first
        #expect(bubble?.copyText.trimmingCharacters(in: .whitespacesAndNewlines) == text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test func clampedTextBoundsTextKitWithoutChangingTheInitialPieces() {
        let text = NSAttributedString(string: String(repeating: "words in a long reply\n", count: 1_500), attributes: [.font: style.body])
        for width in [CGFloat(240), CGFloat(420)] {
            let clipped = TextLayout.pieces(text, width: width, keep: false, visibleLimit: 120)
            let full = TextLayout.pieces(text, width: width, keep: false)
            #expect(clipped.pieces.count < full.pieces.count)
            #expect(clipped.pieces.first?.frame == full.pieces.first?.frame)
            #expect(clipped.pieces.first?.text.string == full.pieces.first?.text.string)
        }
    }

    @Test func incrementalSearchMatchesTheFullIndexAfterEditsAndPrepends() async {
        let worker = ChatFind.Index()
        var previous: ChatFind.Scan?
        var messages = session((0..<500).map { "Row \($0) cafe\u{301} 👋🏿" }).messages
        for i in 0..<8 {
            messages[messages.count - 1].parts = [.text("Café \(i)"), .reasoning("hidden"), .text("cafe")]
            if i == 3 { messages.insert(ChatMessage(id: "old", role: .user, parts: [.text("café")], timestamp: now, rowId: 0), at: 0) }
            let actual = await worker.search(.init(messages: messages), query: "cafe", previous: previous)
            previous = actual
            #expect(actual?.matches == ChatFind.matches("cafe", in: messages))
        }
        let folded: Set<String> = [messages[2].id]
        let changed = await worker.search(.init(messages: messages, foldedIds: folded), query: "cafe", previous: previous)
        #expect(changed?.matches == ChatFind.matches("cafe", in: messages, foldedIds: folded))
        let empty = await worker.search(nil, query: "absent", previous: changed)
        #expect(empty?.matches.isEmpty == true)
    }

    @Test func settledCodePromptCannotOutliveAnEditOrUserResponse() async throws {
        let spy = session(["Please send the verification"])
        let chat = ChatViewController(session: spy)
        chat.loadViewIfNeeded()
        spy.messages[0].isStreaming = true
        spy.messages[0].parts += [.text("code sent to your email.")]
        spy.messages[0].revision += 1
        spy.onChange?(.updated(ids: [spy.messages[0].id]))
        spy.messages[0].isStreaming = false
        spy.onChange?(.updated(ids: [spy.messages[0].id]))
        #expect(await waitUntil { chat.composer.editBanner is VerificationCodeBanner })
        spy.messages[0].parts = [.text("Please send the verification code. Login complete.")]
        spy.messages[0].revision += 1
        spy.onChange?(.updated(ids: [spy.messages[0].id]))
        #expect(await waitUntil { chat.composer.editBanner == nil })
        spy.messages[0].parts = [.text("Please enter the OTP from your phone")]
        spy.messages[0].revision += 1
        chat.updateVerificationCodeBanner()
        spy.messages.append(ChatMessage(id: "answer", role: .user, parts: [.text("done")], timestamp: now, rowId: nil))
        chat.updateVerificationCodeBanner()
        try await Task.sleep(for: .milliseconds(150))
        #expect(chat.composer.editBanner == nil)
    }

    // MARK: Streaming versions (finding 8)

    @Test func streamingVersionsLiveInOneSlot() {
        let scope = "slot|\(UUID().uuidString)"
        let words = (0..<400).map { "word\($0)" }.joined(separator: " ")
        var last: RowLayout?
        var lastRow: ChatRow?
        var earlier: [(NSAttributedString, CGFloat?)] = []
        for n in 1...50 {
            let row = bubble(String(words.prefix(n * 60)), id: "s1", scope: scope, streaming: true)
            if let last { earlier += pieces(last) }
            let made = TextLayout.layout(row, width: 402, style: style, keep: true)
            // The version just measured hits until the apply on main asks for it.
            #expect(TextLayout.cached(row, width: 402, style: style) != nil)
            #expect(TextLayout.layout(row, width: 402, style: style, keep: true).key == made.key)
            // Not in the shared caches.
            #expect(TextLayout.layouts.value(made.key!) == nil)
            last = made
            lastRow = row
        }
        let newest = pieces(last!)
        #expect(newest.map(\.0.string).joined().hasSuffix(String(words.prefix(50 * 60)).suffix(20)))
        #expect(newest.allSatisfy { TextKitPool.pooled($0.0, width: $0.1) != nil }, "the newest version stays pooled for drawing")
        let replaced = earlier.filter { old in !newest.contains { $0.0 === old.0 && $0.1 == old.1 } }
        #expect(!replaced.isEmpty)
        #expect(replaced.allSatisfy { TextKitPool.pooled($0.0, width: $0.1) == nil }, "only reused pieces stay pooled")
        #expect(TextLayout.streamSlots.count <= StreamSlots.limit)
        // The slot hands back only the newest version.
        let older = bubble(String(words.prefix(60)), id: "s1", scope: scope, streaming: true)
        #expect(TextLayout.cached(older, width: 402, style: style) == nil)
        // Settled: cached as usual, and the slot is gone.
        let settled = bubble(String(words.prefix(50 * 60)), id: "s1", scope: scope, streaming: false)
        let done = TextLayout.layout(settled, width: 402, style: style, keep: true)
        #expect(TextLayout.layouts.value(done.key!) != nil)
        #expect(TextLayout.cached(lastRow!, width: 402, style: style) == nil)
        #expect(!pieces(last!).contains { TextKitPool.pooled($0.0, width: $0.1) != nil })
    }

    @Test func abandonedStreamsCannotPileUp() {
        let scope = "slots|\(UUID().uuidString)"
        for i in 0..<(StreamSlots.limit + 10) {
            _ = TextLayout.layout(bubble("Partial reply \(i)", id: "m\(i)", scope: scope, streaming: true), width: 402, style: style, keep: true)
        }
        #expect(TextLayout.streamSlots.count <= StreamSlots.limit)
    }

    // MARK: Background trim (finding 7)

    @Test func backgroundTrimKeepsThreeHundredPoolEntries() {
        for i in 0..<400 {
            TextKitPool.offer(TextKitLayout(NSAttributedString(string: "pool \(i)"), width: 100), width: 100)
        }
        ChatCaches.trimForBackground()
        #expect(TextKitPool.cache.count <= 300)
        #expect(TextKitPool.cache.count >= 200)
    }

    // MARK: First screen (findings 7 and 25)

    private func session(_ texts: [String]) -> SpyChatSession {
        let spy = SpyChatSession()
        spy.messages = texts.enumerated().map { i, text in
            ChatMessage(id: "stored-row-\(i + 1)-assistant", role: .assistant, parts: [.text(text)], timestamp: now, rowId: i + 1)
        }
        return spy
    }

    @Test func aReopenedChatWarmsItsFirstScreenForDrawing() async throws {
        let tag = UUID().uuidString
        let spy = session((0..<20).map { "Reply \($0) \(tag): " + String(repeating: "some words that wrap ", count: 12) })
        _ = ChatViewController(session: spy)                 // measures (and pools) the first screen
        TextKitPool.cache.removeAll()                         // a trim: the layouts stay, the draw pool doesn't
        let chat = ChatViewController(session: spy)          // cache hits: nothing offered by measuring
        let wanted = chat.debugLayouts.flatMap(pieces)
        #expect(!wanted.isEmpty)
        var ready = false
        for _ in 0..<100 where !ready {
            try await Task.sleep(for: .milliseconds(20))
            ready = wanted.allSatisfy { TextKitPool.pooled($0.0, width: $0.1) != nil }
        }
        #expect(ready, "the first screen's text is laid out for drawing off the main thread")
    }

    @Test func aColdChatOfCodeDumpsMeasuresOnlyTheScreen() {
        let tag = UUID().uuidString
        let code = (0..<500).map { "let value\($0) = compute(\($0)) // \(tag)" }.joined(separator: "\n")
        let spy = session((0..<20).map { "Dump \($0)\n\n```swift\n\(code)\n```" })
        let chat = ChatViewController(session: spy)
        let heights = chat.debugLayouts.map(\.height)
        let height = TextLayout.screenHeight
        #expect(!heights.isEmpty)
        #expect(heights.reduce(0, +) >= height || heights.count == chat.debugCounts.built, "the screen is covered")
        #expect(heights.dropLast().reduce(0, +) < height, "nothing uncached past the screen once over budget")
        #expect(heights.count < 12)
        // Small rows never reach the budget: the old rule (1.5 screens and at least 12 rows).
        let small = session((0..<40).map { "Reply \($0) \(tag)" })
        let again = ChatViewController(session: small)
        var expected = 0
        var total: CGFloat = 0
        let all = again.debugCounts.built
        let warm = again.debugLayouts.map(\.height)
        while expected < min(all, warm.count) && (total < height * 1.5 || expected < 12) {
            total += warm[expected]
            expected += 1
        }
        #expect(warm.count == expected)
        #expect(warm.count >= min(12, all))
    }

    @Test func giantFirstRowWaitsForLayoutQueue() async throws {
        let code = "```swift\n" + String(repeating: "let x = 1\n", count: 3000) + "```\n" + UUID().uuidString
        let chat = ChatViewController(session: session([code]))
        let release = chat.debugHoldLayoutQueue()
        chat.loadViewIfNeeded()
        chat.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        chat.view.layoutIfNeeded()
        #expect(chat.debugLayouts.contains { $0.key == nil })
        #if !targetEnvironment(macCatalyst)
        // Queue stopped at the opening width: neither intermediate width may land.
        for width: CGFloat in [530, 380] {
            chat.view.frame.size.width = width
            chat.view.layoutIfNeeded()
        }
        let width = ReadableColumn.fit(pane: chat.tableView.bounds.width).width
        let expected = (width * 2).rounded() / 2
        let estimated = chat.debugLayouts.indices.filter { chat.debugLayouts[$0].key == nil }
        #expect(!estimated.isEmpty)
        #endif
        #expect(chat.debugLayoutCorrectionPending)
        release()
        // A resize retains measured rows (including the day label) as estimates. The
        // giant row can consume a whole batch, leaving non-nil keys still to correct.
        for _ in 0..<200 where chat.debugLayoutCorrectionPending {
            try await Task.sleep(for: .milliseconds(20))
            #if !targetEnvironment(macCatalyst)
            // Unlike retained estimates, newly measured rows must never land stale.
            for i in estimated {
                if let key = chat.debugLayouts[i].key { #expect(key.width == expected) }
            }
            #endif
        }
        #expect(!chat.debugLayoutCorrectionPending)
        #expect(chat.debugLayouts.allSatisfy { $0.key != nil })
        #if !targetEnvironment(macCatalyst)
        #expect(ReadableColumn.fit(pane: chat.tableView.bounds.width).width == width)
        for layout in chat.debugLayouts { #expect(layout.key?.width == expected) }
        #endif
        #expect(chat.debugLayouts.flatMap(pieces).contains { $0.0.string.contains("let x") })
    }

    @Test func resizeStartsAtReaderAndWorksOutward() {
        var pending = IndexSet(integersIn: 0..<10_000)
        let batch = ChatViewController.layoutBatch(pending, around: 8900, limit: 5)
        #expect(batch == [8900, 8899, 8901, 8898, 8902])
        for i in batch { pending.remove(i) }
        #expect(ChatViewController.layoutBatch(pending, around: 8900, limit: 2) == [8897, 8903])
    }

    @Test func onlyVisibleStreamEdgesBypassPacing() {
        let scope = UUID().uuidString
        let first = bubble("One", id: "a", scope: scope, streaming: true)
        let more = bubble("One two", id: "a", scope: scope, streaming: true)
        let final = bubble("One two", id: "a", scope: scope, streaming: false)
        #expect(ChatViewController.streamEdge(from: nil, to: first, visible: true))
        #expect(!ChatViewController.streamEdge(from: first, to: more, visible: true))
        #expect(ChatViewController.streamEdge(from: more, to: final, visible: true))
        #expect(!ChatViewController.streamEdge(from: more, to: final, visible: false))
    }

    @Test func restoredDeletionLocksCachedRowsAgainstCardAndComposerWrites() {
        let spy = session(["cached transcript"])
        let chat = ChatViewController(session: spy)
        chat.loadViewIfNeeded()
        chat.retireRestoredChat()
        _ = chat.input() // a later state change must not clear the lock
        #expect(chat.composer.viewOnlyReason != nil)
        chat.composer.text = "keep my draft"
        chat.composer.submit()
        #expect(chat.composer.text == "keep my draft")
        #expect(!chat.sendFromCard("send", display: "send"))
        #expect(spy.messages.count == 1)
    }

    @Test func openFenceAppendsMatchFullParseAndDelimiterFallsBack() throws {
        let prefix = "```swift\n" + String(repeating: "let a = 1\n", count: 260)
        let previous = MarkdownRenderer.render(prefix, style: style, streaming: true)
        let source = prefix + "let b = 2\n"
        let next = try #require(TextLayout.extendFence(source, previous: previous))
        let full = MarkdownRenderer.render(source, style: style, streaming: true)
        guard case .code(_, let body, let attr, let lines) = next.blocks.first,
              case .code(_, let expected, let text, let count) = full.blocks.first else {
            Issue.record("Expected code"); return
        }
        #expect(body == expected && lines == count && attr.isEqual(to: text))
        #expect(TextLayout.extendFence(source + "```\nOutside", previous: next) == nil)
        #expect(TextLayout.extendFence("x" + source, previous: previous) == nil)
    }

    @Test func resizeRepairsCarryOnlyUntouchedIndicesAcrossStreamSplices() {
        var pending = IndexSet(0..<10000)
        pending.remove(51)
        ChatRowDiff.splicePending(&pending, replacing: 1..<3, withCount: 3)
        #expect(pending.count == 9997)
        #expect(!pending.contains(52))
        #expect(pending.contains(10000))
        #expect(!pending.contains(2))
    }

    @Test func streamPrefixDiffMatchesFullDiffAcrossCoalescedUpdates() {
        var messages = (0..<80).map { ChatMessage(id: "m\($0)", role: .assistant, parts: [.text("reply \($0)")], timestamp: now, rowId: nil) }
        func input() -> ChatRowBuilder.Input { .init(messages: messages, isRunning: true, botName: "Ivy", expanded: [], now: now, scope: "diff") }
        var model = ChatRowModel()
        model.rebuildAll(input(), syncMessages: 80, oldestShown: nil)
        model.reveal(1000)
        let old = Array(model.shown)
        model.markShownSnapshot()
        for i in [77, 79] {
            messages[i].parts = [.text("new stream \(i)")]
            model.rebuildNewest(input(), fromMessage: i)
        }
        #expect(model.unchangedSuffix > 50)
        let fast = ChatRowDiff.make(old: old, new: model.shown, unchangedSuffix: model.unchangedSuffix)
        let full = ChatRowDiff.make(old: old, new: model.shown)
        #expect(fast.changed == full.changed && fast.inserts == full.inserts && fast.deletes == full.deletes)
        model.hide(keeping: 8)
        #expect(model.unchangedSuffix == 0)
    }

    @Test func widthAndStreamChangeKeepTheOriginalCharacterWithoutThePool() throws {
        let scope = UUID().uuidString
        let text = String(repeating: "A paragraph that wraps across several lines. ", count: 24)
        func measured(_ value: String, _ width: CGFloat) -> RowLayout {
            TextLayout.layout(bubble(value, id: "reply", scope: scope, streaming: true), width: width, style: style)
        }
        let narrow = measured(text, 340)
        let wide = measured(text + "new words", 620)
        guard case .bubble(let before) = narrow.content, case .bubble(let after) = wide.content else {
            Issue.record("Expected bubbles"); return
        }
        let first = try #require(before.blocks.first)
        let second = try #require(after.blocks.first)
        let piece = try #require(first.pieces.first)
        let line = try #require(piece.lines.dropFirst(6).first)
        let y = before.frame.minY + first.frame.minY + first.textFrame.minY + piece.frame.minY + line.y + 2
        let saved = try #require(ChatViewController.ReadingLine.capture(narrow, y: y))
        let destination = try #require(second.pieces.first)
        let expected = try #require(destination.lines.last { $0.character <= line.character })
        let top = after.frame.minY + second.frame.minY + second.textFrame.minY + destination.frame.minY
        #expect(saved.position(in: wide) == top + expected.y + 2)
    }

    @Test func readingLineSurvivesPoolMissAndEqualHeightBlockMovement() throws {
        let source = "Intro\n\n```swift\nlet x = 1\nlet y = 2\n```\n\n| A | B |\n|---|---|\n| one | two |"
        let row = bubble(source, id: "anchor", scope: UUID().uuidString, streaming: true)
        let layout = TextLayout.layout(row, width: 390, style: style, keep: false)
        guard case .bubble(var bubble) = layout.content else { Issue.record("No bubble"); return }
        #expect(bubble.blocks.count == 3)
        for i in bubble.blocks.indices {
            let block = bubble.blocks[i]
            let piece = try #require(block.pieces.first)
            let y = bubble.frame.minY + block.frame.minY + block.textFrame.minY + piece.frame.midY
            let line = try #require(ChatViewController.ReadingLine.capture(layout, y: y))
            bubble.blocks[i].frame.origin.y += 9
            let moved = RowLayout(height: layout.height, content: .bubble(bubble))
            #expect(line.position(in: moved) == y + 9)
        }
    }

    @Test func streamedCodeReusesCompletedPieces() {
        let scope = UUID().uuidString
        let prefix = "```swift\n" + String(repeating: "let x = 1\n", count: 480)
        func render(_ tail: String) -> [NSAttributedString] {
            let row = bubble(prefix + tail, id: "code", scope: scope, streaming: true)
            return pieces(TextLayout.layout(row, width: 402, style: style, keep: true)).map { $0.0 }
        }
        let a = render("let b")
        let b = render("let b = 42")
        #expect(a.count > 1)
        #expect(a.first === b.first)
        #expect(b.last?.string.contains("42") == true)
    }

    // MARK: VoiceOver label (finding 6)

    @Test func theSpokenLabelIsBuiltOnlyWhenAsked() throws {
        let cell = ChatBubbleCell(style: .default, reuseIdentifier: nil)
        let first = bubble("Some **bold** words and `code`.", id: "v1", scope: "a11y|\(UUID().uuidString)", streaming: false)
        let layout = TextLayout.layout(first, width: 402, style: style)
        cell.frame = CGRect(x: 0, y: 0, width: 402, height: layout.height)
        let before = ChatBubbleCell.spokenBuilds
        cell.configure(first, layout: layout)
        #expect(ChatBubbleCell.spokenBuilds == before, "configure doesn't build the label")
        let bubble = try #require(cell.contentView.subviews.first)
        let label = bubble.accessibilityLabel
        #expect(label == "Ivy said: Some bold words and code.")
        #expect(ChatBubbleCell.spokenBuilds == before + 1)
        _ = bubble.accessibilityLabel
        #expect(ChatBubbleCell.spokenBuilds == before + 1, "memoized")
        // A reused cell speaks its new row.
        let second = self.bubble("Another reply", id: "v2", scope: "a11y|\(UUID().uuidString)", streaming: false)
        let layout2 = TextLayout.layout(second, width: 402, style: style)
        cell.configure(second, layout: layout2)
        #expect(bubble.accessibilityLabel == "Ivy said: Another reply")
    }

    // MARK: Applying a measured snapshot (finding 1)

    /// The live bubble's text as the table holds it.
    private func liveText(_ chat: ChatViewController) -> String {
        chat.debugLayouts.map { pieces($0).map(\.0.string).joined() }.first { $0.contains("Streaming") } ?? ""
    }

    private func mainHop() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    @Test func aMeasureThatLandsLateStillMovesTheReplyForward() async throws {
        let tag = UUID().uuidString
        let spy = SpyChatSession()
        var reply = ChatMessage(id: "s", role: .assistant, parts: [.text("Streaming \(tag)")], timestamp: now, rowId: nil)
        reply.isStreaming = true
        spy.messages.append(reply)
        spy.isRunning = true
        let chat = ChatViewController(session: spy)
        chat.loadViewIfNeeded()
        func stream(_ end: String) async {
            spy.messages[spy.messages.count - 1].parts = [.text("Streaming \(tag) " + String(repeating: "more words arrive ", count: 120) + end)]
            spy.onChange?(.updated(ids: ["s"]))
            await mainHop()                                    // the flush, and its apply
        }
        let first = chat.debugHoldLayoutQueue()
        await stream("END-ONE")                                // too long to measure here: off to the layout queue
        await stream("END-TWO")                                // a newer delta while that measure waits
        let second = chat.debugHoldLayoutQueue()               // the follow-up measure waits too
        first()
        var text = ""
        for _ in 0..<100 where !text.contains("END-ONE") {
            try await Task.sleep(for: .milliseconds(20))
            text = liveText(chat)
        }
        #expect(text.contains("END-ONE"), "what was measured goes on screen, though the reply has moved on")
        second()
        for _ in 0..<100 where !text.contains("END-TWO") {
            try await Task.sleep(for: .milliseconds(20))
            text = liveText(chat)
        }
        #expect(text.contains("END-TWO"), "then the follow-up catches up with the newest")
    }
}


@Suite struct DeferredDraftWriteTests {
    @Test func manyDraftsCoalesceAndSendRemovesTheNewestDraft() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DraftStore(accountId: "example", base: root)
        let leave = String(repeating: "長い文書", count: 4_096)
        for i in 0..<60 {
            store.change("session-\(i)") {
                StoredDraft(text: "saved \(i)", attachments: [], updatedAt: Double(i), profile: "ivy")
            }
        }
        for i in 0..<1_000 {
            store.change("active") {
                StoredDraft(text: leave + "\(i)", attachments: [], updatedAt: 100, profile: "wren")
            }
        }
        store.flush()
        let saved = store.load(exists: { _ in true })
        #expect(saved.count == DraftStore.maxChats)
        #expect(saved["active"]?.text == leave + "999")
        #expect(saved["session-0"] == nil)
        store.change("active") { nil }
        store.flushSoon()
        store.flush()
        #expect(store.load(exists: { _ in true })["active"] == nil)
        store.remove()
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: store.file.path))
    }
}
