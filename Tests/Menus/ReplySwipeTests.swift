import Testing
import UIKit
@testable import HermesHQNative

@Suite("Reply swipe · symmetric directions and timestamp routing")
struct ReplySwipeTests {
    private func quotes(mine: Bool, x: CGFloat, y: CGFloat = 0, inside: Bool = true,
                        eligible: Bool = true, windowX: CGFloat = 200) -> Bool {
        ReplySwipe.canBegin(mine: mine, velocity: CGPoint(x: x, y: y), insideBubble: inside,
                            canReply: eligible, windowX: windowX)
    }

    @Test func botRightAndOwnLeftQuoteButOppositeDirectionsDoNot() {
        #expect(quotes(mine: false, x: 200))
        #expect(quotes(mine: true, x: -200))
        #expect(!quotes(mine: true, x: 200))
        #expect(!quotes(mine: false, x: -200))
    }

    @Test func rowsFollowTheFingerInTheirOwnDirectionOnly() {
        #expect(ReplySwipe.pull(mine: false, translationX: 90, width: 402) == 90)
        #expect(ReplySwipe.pull(mine: true, translationX: -90, width: 402) == 90)
        #expect(ReplySwipe.pull(mine: true, translationX: 90, width: 402) == 0)
        #expect(ReplySwipe.pull(mine: false, translationX: -90, width: 402) == 0)
        #expect(ReplySwipe.pull(mine: true, translationX: -500, width: 402) == 402)
        #expect(ReplySwipe.direction(mine: true) == -ReplySwipe.direction(mine: false))
    }

    @Test func timestampPeekStillWorksOnBotBubblesAndOutsideOwnBubbles() {
        let left = CGPoint(x: -200, y: 0)
        #expect(ReplySwipe.canPeek(velocity: left, claimsReply: quotes(mine: false, x: left.x)))
        #expect(ReplySwipe.canPeek(velocity: left, claimsReply: quotes(mine: true, x: left.x, inside: false)))
        #expect(ReplySwipe.canPeek(velocity: left, claimsReply: quotes(mine: true, x: left.x, eligible: false)))
        #expect(!ReplySwipe.canPeek(velocity: left, claimsReply: quotes(mine: true, x: left.x)))
        #expect(!ReplySwipe.canPeek(velocity: CGPoint(x: 200, y: 0), claimsReply: false))
        #expect(!ReplySwipe.canPeek(velocity: CGPoint(x: -100, y: 200), claimsReply: false))
    }

    @MainActor @Test func existingTimestampRailStillRevealsAndResetsWhenTheRowCarriesTime() throws {
        for mine in [false, true] {
            let cell = try makeCell(mine: mine, carriesTime: true)
            let label = try #require(cell.contentView.subviews.compactMap { $0 as? UILabel }.first)
            #expect(!label.isHidden)
            #expect(label.alpha == 0)
            cell.setTimestampPeek(1)
            #expect(label.alpha == 1)
            #expect(label.frame.maxX <= cell.contentView.bounds.maxX)
            cell.setTimestampPeek(0)
            #expect(label.alpha == 0)
        }
    }

    @MainActor @Test func replyFeedbackMovesInwardAndUncoversTheAuthorsEdge() throws {
        for mine in [false, true] {
            let cell = try makeCell(mine: mine)
            cell.debugHoldReplySwipe(pull: 96)
            #expect(cell.slideLeft == (mine ? 96 : -96))
            let arrow = try #require(cell.subviews.first { $0.accessibilityIdentifier == "chat.swipe-reply" })
            #expect(arrow.alpha == 1)
            #expect(mine ? arrow.frame.midX > cell.bounds.midX : arrow.frame.midX < cell.bounds.midX)
            cell.prepareForReuse()
            #expect(cell.slideLeft == 0)
            #expect(arrow.alpha == 0)
        }
    }

    @MainActor @Test func voiceOverReplyAndBubbleHitRoutingRemainAvailableForBothAuthors() throws {
        let delegate = ReplyDelegate()
        for mine in [false, true] {
            let cell = try makeCell(mine: mine, delegate: delegate)
            let names = cell.accessibilityActionNamesByElement
            #expect(!names.isEmpty)
            #expect(names.allSatisfy { $0.contains("Reply") })
            let bubble = try #require(cell.contentView.subviews.first)
            let point = bubble.convert(CGPoint(x: bubble.bounds.midX, y: bubble.bounds.midY), to: cell)
            #expect(cell.claimsReplySwipe(at: point, velocity: CGPoint(x: mine ? -200 : 200, y: 0)))
            #expect(!cell.claimsReplySwipe(at: point, velocity: CGPoint(x: mine ? 200 : -200, y: 0)))
            let outside = cell.contentView.convert(CGPoint(x: mine ? 30 : 380, y: bubble.frame.midY), to: cell)
            #expect(!cell.claimsReplySwipe(at: outside, velocity: CGPoint(x: -200, y: 0)))
        }
    }

    @MainActor private func makeCell(mine: Bool, carriesTime: Bool = false, delegate: ChatCellDelegate? = nil) throws -> ChatBubbleCell {
        let message = ChatMessage(id: "demo-message", role: mine ? .user : .assistant,
                                  parts: [.text("Review option A.")], timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        let input = ChatRowBuilder.Input(messages: [message], isRunning: false, botName: "Ivy", expanded: [], scope: "demo")
        var row = try #require(ChatRowBuilder.build(input).first { $0.isBubble })
        // Exercise the existing rail renderer with its legacy input. Current transcript rows leave this nil;
        // restoring timestamp peek for header-only rows is separate from changing the quote gesture.
        if carriesTime, case .bubble(var bubble) = row.kind {
            bubble.time = message.timestamp
            row.kind = .bubble(bubble)
        }
        let layout = TextLayout.make(row, width: 402, style: ChatStyleCache.shared.style(for: .large))
        let cell = ChatBubbleCell(style: .default, reuseIdentifier: nil)
        cell.delegate = delegate
        cell.frame = CGRect(x: 0, y: 0, width: 402, height: layout.height)
        cell.configure(row, layout: layout)
        cell.layoutIfNeeded()
        return cell
    }

    @Test func scrollingNavigationAndUnquotableMessagesKeepTheirGestures() {
        for mine in [false, true] {
            let x: CGFloat = mine ? -200 : 200
            #expect(!quotes(mine: mine, x: x, y: 200))
            #expect(!quotes(mine: mine, x: x, inside: false))
            #expect(!quotes(mine: mine, x: x, eligible: false))
            #expect(!quotes(mine: mine, x: x, windowX: 20))
        }
    }
}

@MainActor private final class ReplyDelegate: ChatCellDelegate {
    func chatCellCanReply(rowId: String) -> Bool { true }
    func chatCellToggle(rowId: String) {}
    func chatCellToggleCode(rowId: String, block: Int) {}
    func chatCellOpenStep(rowId: String, index: Int) {}
    func chatCellOpen(url: URL) {}
    func chatCellCheckDelivery(rowId: String) {}
    func chatCellDismissError(rowId: String) {}
    func chatCellErrorDetails(rowId: String, details: String) {}
    func chatCellRetry(rowId: String) {}
    func chatCellChooseModel() {}
}
