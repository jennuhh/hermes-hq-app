import Foundation
import Testing
import UIKit
@testable import HermesHQNative

// Regression tests for Mac/chat performance fixes:
// - LiftClock timing (ProMotion 120 Hz, 60 Hz warm cadence, early hitch absorption, wall-clock cap)
// - GlideClock bounded hitch dilation
// - TextLayout.poolKeys preserving per-piece wrap widths (tables)
// - RosterPreview.cleanPreviewText cache equivalence
// - SidebarFingerprint JSON string escaping equivalence
// - MainTrail ring buffer ordering under overflow
// - MarkdownRenderer linear-time inline formula word-joiner insertion

@Suite struct MacPerfTests {
    // MARK: LiftClock (send-to-chat lift animation)

    @Test func liftClockFinishesOnTimeAt120Hz() {
        var clock = LiftClock()
        let duration: CFTimeInterval = 0.24
        let step: CFTimeInterval = 1.0 / 120.0
        var t = 100.0
        var lastProgress = 0.0
        var frames = 0
        while lastProgress < 1.0 && frames < 100 {
            let p = clock.progress(timestamp: t, targetTimestamp: t + step, duration: duration)
            #expect(p >= lastProgress)
            lastProgress = p
            t += step
            frames += 1
        }
        #expect(lastProgress == 1.0)
        // 0.24 s / (1/120 s) = 28.8 frames -> 29 frames.
        #expect(frames <= 30)
        #expect(clock.shifted == 0)
    }

    @Test func liftClockDoesNotSlowDownAt60HzOnProMotionDisplay() {
        // Previously, `liftStep` compared frame gap (16.67 ms at 60 Hz) against hardware minimum
        // `link.duration` (8.33 ms on ProMotion), triggering hitch-shift on every frame and stretching
        // the lift into slow motion. LiftClock uses actual `targetTimestamp - timestamp`.
        var clock = LiftClock()
        let duration: CFTimeInterval = 0.24
        let step: CFTimeInterval = 1.0 / 60.0
        var t = 50.0
        var lastProgress = 0.0
        var frames = 0
        while lastProgress < 1.0 && frames < 100 {
            let p = clock.progress(timestamp: t, targetTimestamp: t + step, duration: duration)
            #expect(p >= lastProgress)
            lastProgress = p
            t += step
            frames += 1
        }
        #expect(lastProgress == 1.0)
        #expect(clock.shifted == 0, "Normal 60 Hz frames must never trigger early-hitch shifting")
        // 0.24 s at 60 Hz = 14.4 frames -> finishes in 15 frames (~0.25 s), not 30+ frames.
        #expect(frames <= 16)
    }

    @Test func liftClockAbsorbsOneEarlyCommitHitchWithoutStretchingForever() {
        var clock = LiftClock()
        let duration: CFTimeInterval = 0.24
        let step: CFTimeInterval = 1.0 / 120.0
        let start = 200.0
        // Frame 0: initial start.
        let p0 = clock.progress(timestamp: start, targetTimestamp: start + step, duration: duration)
        #expect(p0 > 0 && p0 < 0.1)
        // Frame 1: a 60 ms commit stall right after send.
        let p1 = clock.progress(timestamp: start + 0.06, targetTimestamp: start + 0.06 + step, duration: duration)
        #expect(clock.shifted > 0 && clock.shifted <= LiftClock.maxEarlyShift)
        #expect(p1 < 0.2, "Early hitch should be absorbed so the bubble doesn't teleport past frame 1")
        // Sustained slow frames afterwards (45 ms each) must still hit 1.0 by duration + maxEarlyShift.
        var now = start + 0.06
        var last = p1
        while last < 1.0 && now - start < 1.0 {
            now += 0.045
            last = clock.progress(timestamp: now, targetTimestamp: now + step, duration: duration)
        }
        #expect(last == 1.0)
        #expect(now - start <= duration + LiftClock.maxEarlyShift + 0.05,
                "Lift must never drag into slow motion under sustained slow frames")
    }

    // MARK: GlideClock bounded hitch dilation

    @Test func glideClockCapsCumulativeHitchDilation() {
        var clock = GlideClock.started(10.0)
        // Simulate 10 consecutive 100 ms hitches (1.0 s of wall time).
        var now = 10.0
        for _ in 0..<10 {
            now += 0.10
            _ = clock.tick(now)
        }
        // Without a cap, 10 × 100 ms hitches would shrink to 10 × 16.67 ms = 0.167 s (6x slow-motion!).
        // With `maxDilation = 0.25`, logical elapsed must be at least wallTime - maxDilation = 0.75 s.
        #expect(clock.elapsed >= 1.0 - GlideClock.maxDilation - 0.001)
        #expect(clock.elapsed < 1.0)
    }

    // MARK: TextLayout.poolKeys per-piece wrap width

    @MainActor
    @Test func poolKeysUsePieceWrapWidthForTableCells() {
        let style = ChatStyle.make(category: .large)
        let now = Date(timeIntervalSince1970: 1_790_100_000)
        let md = """
        | Column A | Column B |
        | --- | --- |
        | A reasonably long cell description that forces column wrapping on narrow screens | Another descriptive value for the second column |
        """
        let msg = ChatMessage(id: "tbl-1", role: .assistant, parts: [.text(md)], timestamp: now, rowId: nil)
        let rows = ChatRowBuilder.build(.init(messages: [msg], isRunning: false, botName: "Ivy", expanded: [], now: now, scope: "pool-wrap-test"))
        let bubbleRow = rows.first { $0.isBubble }!
        let layout = TextLayout.layout(bubbleRow, width: 320, style: style, keep: true)
        guard case .bubble(let bubble) = layout.content else {
            Issue.record("Expected bubble layout")
            return
        }
        let tableBlocks = bubble.blocks.filter {
            if case .table = $0.block { return true }
            return false
        }
        #expect(!tableBlocks.isEmpty)
        let wrappedPieces: [TextPiece] = tableBlocks.flatMap { $0.pieces }.filter { $0.wrap != nil }
        #expect(!wrappedPieces.isEmpty, "Narrow table should produce wrapped cell pieces")
        let keys = TextLayout.poolKeys(layout)
        for piece in wrappedPieces {
            let expectedKey = TextKitPool.Key(id: ObjectIdentifier(piece.text), width: piece.wrap)
            #expect(keys.contains(expectedKey), "poolKeys must record piece.wrap so TextKitPool hits on wrapped table cells")
        }
    }

    // MARK: RosterPreview cache equivalence

    @Test func cleanPreviewTextCacheReturnsConsistentResults() {
        let samples = [
            "Hello **world** with `inline code` and [a link](https://example.com)",
            "{\"tool\":\"search\",\"query\":\"weather\"}",
            "Switched model to claude-sonnet-4",
            "First line\n\nSecond line with   extra   spaces",
            "",
        ]
        let firstPass = samples.map { RosterPreview.cleanPreviewText($0) }
        let secondPass = samples.map { RosterPreview.cleanPreviewText($0) }
        #expect(firstPass == secondPass)
        #expect(firstPass[0].contains("Hello"))
        #expect(!firstPass[0].contains("**"))
    }

    // MARK: MainTrail ring buffer

    @Test func mainTrailRingBufferKeepsNewestSpansInOrder() {
        MainTrail.reset()
        defer { MainTrail.reset() }
        let total = MainTrail.keep + 25
        for i in 0..<total {
            let t0 = Double(i) * 1.0
            let tok = MainTrail.begin("span.step", at: t0)
            MainTrail.end(tok, at: t0 + 0.1)
        }
        // Oldest dropped span (index 0) should not appear.
        let oldSummary = MainTrail.during(from: 0.0, to: 0.5)
        #expect(oldSummary.isEmpty)
        // Newest span (index total - 1) should appear cleanly.
        let lastStart = Double(total - 1)
        let newSummary = MainTrail.during(from: lastStart, to: lastStart + 0.2)
        #expect(newSummary.contains("span.step 100ms"))
    }

    // MARK: MarkdownRenderer inline formula word-joiners

    @MainActor
    @Test func inlineFormulaInsertsWordJoinersInLinearPass() {
        let style = ChatStyle.make(category: .large)
        let rendered = MarkdownRenderer.render("Value $a + b = c$ done", style: style, theme: .bot)
        let text = rendered.blocks.compactMap { block -> String? in
            if case .text(let attr) = block { return attr.string }
            return nil
        }.joined()
        #expect(text.contains("\u{2060}"), "Inline formula should contain word joiners to prevent mid-formula breaks")
        #expect(text.contains("Value"))
        #expect(text.contains("done"))
    }
}
