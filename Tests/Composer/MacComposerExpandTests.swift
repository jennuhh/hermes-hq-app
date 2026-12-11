// [mac] Unit tests for Mac composer inline expand rules, drag snap decisions, scroll preservation, and Escape precedence.

import CoreGraphics
import Testing
@testable import HermesHQNative

struct MacComposerExpandTests {
    @Test func offersExpandOnlyForLongerDraftsOrWhenExpanded() {
        let line: CGFloat = 22
        let insets: CGFloat = 32
        let compactMax: CGFloat = ceil(line * 6 + insets)   // 164

        // 1 to 3 lines stay clean and uncluttered.
        for lines in 1...3 {
            let fit = ceil(line * CGFloat(lines) + insets)
            #expect(!MacComposerExpandRules.offersExpand(compactFitting: fit, lineHeight: line, verticalInsets: insets,
                                                         compactMaxHeight: compactMax, isExpanded: false, recorderActive: false),
                    "\(lines) lines should not show expand button")
        }

        // 4+ lines or overflowing drafts offer expand.
        for lines in [4, 6, 12] {
            let fit = ceil(line * CGFloat(lines) + insets)
            #expect(MacComposerExpandRules.offersExpand(compactFitting: fit, lineHeight: line, verticalInsets: insets,
                                                        compactMaxHeight: compactMax, isExpanded: false, recorderActive: false),
                    "\(lines) lines should offer expand button")
        }

        // Already expanded always keeps the collapse button visible, even on short text.
        #expect(MacComposerExpandRules.offersExpand(compactFitting: 54, lineHeight: line, verticalInsets: insets,
                                                    compactMaxHeight: compactMax, isExpanded: true, recorderActive: false))

        // Active voice recorder hides expand/collapse.
        #expect(!MacComposerExpandRules.offersExpand(compactFitting: 300, lineHeight: line, verticalInsets: insets,
                                                     compactMaxHeight: compactMax, isExpanded: true, recorderActive: true))
    }

    @Test func expandedHeightGrowsWithContentAndClampsToPaneRoom() {
        let compactMax: CGFloat = 164
        let toolbar: CGFloat = 54
        let bounds = MacComposerExpandRules.heightBounds(availableRoom: 780, extraHeight: 0,
                                                         compactMaxHeight: compactMax, controlHeight: toolbar)
        #expect(bounds.minDefault >= compactMax + dp(100))
        #expect(bounds.maxDefault > bounds.minDefault)
        #expect(bounds.maxDrag >= bounds.maxDefault)

        // Short draft opens to the spacious minimum floor without scrolling.
        let short = MacComposerExpandRules.expandedFieldHeight(textFitting: 120, toolbarHeight: toolbar,
                                                               customHeight: nil, bounds: bounds)
        #expect(short.height == bounds.minDefault)
        #expect(!short.scrolls)

        // Medium draft fits all lines cleanly between floor and cap.
        let midFit = bounds.minDefault + 40 - toolbar
        let mid = MacComposerExpandRules.expandedFieldHeight(textFitting: midFit, toolbarHeight: toolbar,
                                                             customHeight: nil, bounds: bounds)
        #expect(mid.height == ceil(midFit) + toolbar)
        #expect(!mid.scrolls)

        // Very long draft caps at maxDefault and enables scrolling.
        let long = MacComposerExpandRules.expandedFieldHeight(textFitting: 1200, toolbarHeight: toolbar,
                                                              customHeight: nil, bounds: bounds)
        #expect(long.height == bounds.maxDefault)
        #expect(long.scrolls)

        // Manual drag height can exceed maxDefault up to maxDrag.
        let custom = MacComposerExpandRules.expandedFieldHeight(textFitting: 1200, toolbarHeight: toolbar,
                                                                customHeight: bounds.maxDrag + 100, bounds: bounds)
        #expect(custom.height == bounds.maxDrag)
        #expect(custom.scrolls)
    }

    @Test func extraAttachmentsOrBannerReduceExpandedMaxHeight() {
        let bare = MacComposerExpandRules.heightBounds(availableRoom: 700, extraHeight: 0,
                                                       compactMaxHeight: 164, controlHeight: 54)
        let withTray = MacComposerExpandRules.heightBounds(availableRoom: 700, extraHeight: 110,
                                                           compactMaxHeight: 164, controlHeight: 54)
        #expect(withTray.maxDefault < bare.maxDefault)
        #expect(withTray.maxDrag < bare.maxDrag)
    }

    @Test func dragOutcomeSnapsOnFlickAndThreshold() {
        let compact: CGFloat = 164
        let bounds = MacComposerExpandRules.heightBounds(availableRoom: 780, extraHeight: 0,
                                                         compactMaxHeight: compact, controlHeight: 54)

        // Downward flick collapses regardless of current height.
        #expect(MacComposerExpandRules.dragOutcome(height: 360, velocityY: 600, compactHeight: compact,
                                                   startedExpanded: true, bounds: bounds) == .collapse)

        // Upward flick expands cleanly.
        #expect(MacComposerExpandRules.dragOutcome(height: 200, velocityY: -600, compactHeight: compact,
                                                   startedExpanded: false, bounds: bounds) == .expand(customHeight: nil))

        // Dragging down near compact height collapses; dragging higher preserves chosen height.
        #expect(MacComposerExpandRules.dragOutcome(height: compact + 20, velocityY: 0, compactHeight: compact,
                                                   startedExpanded: true, bounds: bounds) == .collapse)
        #expect(MacComposerExpandRules.dragOutcome(height: 340, velocityY: 0, compactHeight: compact,
                                                   startedExpanded: true, bounds: bounds) == .expand(customHeight: 340))
    }

    @Test func targetScrollOffsetKeepsBottomPinnedOrCaretVisible() {
        // Fits completely: always settles to 0.
        #expect(MacComposerExpandRules.targetScrollOffset(currentOffset: 120, contentHeight: 200, viewportHeight: 320,
                                                          caretMinY: 160, caretMaxY: 182, topInset: 14, bottomInset: 10,
                                                          wasAtBottom: true) == 0)

        // Pinned to bottom: stays pinned to the new max offset.
        #expect(MacComposerExpandRules.targetScrollOffset(currentOffset: 300, contentHeight: 900, viewportHeight: 400,
                                                          caretMinY: 860, caretMaxY: 882, topInset: 14, bottomInset: 10,
                                                          wasAtBottom: true) == 500)

        // Mid-draft caret below viewport scrolls just enough to reveal the caret.
        let revealed = MacComposerExpandRules.targetScrollOffset(currentOffset: 0, contentHeight: 900, viewportHeight: 300,
                                                                 caretMinY: 420, caretMaxY: 442, topInset: 14, bottomInset: 10,
                                                                 wasAtBottom: false)
        #expect(revealed >= 442 - 300 + 10)
        #expect(revealed <= 600)
    }

    @Test func escapeCollapsesExpandedComposerBeforeResigningFocus() {
        typealias State = EscapeAction.State
        #expect(EscapeAction.decide(State(fieldFocused: true, composerExpanded: true)) == .collapseComposer)
        #expect(EscapeAction.decide(State(composerExpanded: true)) == .collapseComposer)
        // Higher-priority layers still win over collapsing the composer.
        #expect(EscapeAction.decide(State(running: true, fieldFocused: true, composerExpanded: true)) == .stop)
        #expect(EscapeAction.decide(State(fieldFocused: true, drawer: true, composerExpanded: true)) == .closeDrawer)
        #expect(EscapeAction.decide(State(find: true, fieldFocused: true, composerExpanded: true)) == .closeFind)
        #expect(EscapeAction.decide(State(fieldFocused: true, modelPanel: true, composerExpanded: true)) == .closeModelPanel)
        #expect(EscapeAction.decide(State(presented: true, fieldFocused: true, composerExpanded: true)) == .dismissPresented)
    }
}
