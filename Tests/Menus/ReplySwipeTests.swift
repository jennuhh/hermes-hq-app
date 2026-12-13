import Testing
import UIKit
@testable import HermesHQNative

@Suite("Reply swipe · swipe-right for all messages and timestamp routing")
struct ReplySwipeTests {
    private func quotes(mine: Bool, x: CGFloat, y: CGFloat = 0, inside: Bool = true,
                        eligible: Bool = true, windowX: CGFloat = 200) -> Bool {
        ReplySwipe.canBegin(mine: mine, velocity: CGPoint(x: x, y: y), insideBubble: inside,
                            canReply: eligible, windowX: windowX)
    }

    @Test func swipeRightQuotesBothAuthorsAndOwnMessagesAlsoAcceptSwipeLeft() {
        #expect(quotes(mine: false, x: 200))
        #expect(quotes(mine: true, x: 200))
        #expect(quotes(mine: true, x: -200))
        #expect(!quotes(mine: false, x: -200))
    }

    @Test func rowsFollowTheFingerAlongTheirActiveDirectionOnly() {
        #expect(ReplySwipe.pull(direction: 1, translationX: 90, width: 402) == 90)
        #expect(ReplySwipe.pull(direction: 1, translationX: -90, width: 402) == 0)
        #expect(ReplySwipe.pull(direction: -1, translationX: -90, width: 402) == 90)
        #expect(ReplySwipe.pull(direction: -1, translationX: 90, width: 402) == 0)
        #expect(ReplySwipe.pull(direction: 1, translationX: 500, width: 402) == 402)
        #expect(ReplySwipe.pull(direction: -1, translationX: -500, width: 402) == 402)
        #expect(ReplySwipe.direction(mine: false) == 1)
        #expect(ReplySwipe.direction(mine: true) == 1)
        #expect(ReplySwipe.activeDirection(mine: false, velocityX: 200) == 1)
        #expect(ReplySwipe.activeDirection(mine: false, velocityX: -200) == nil)
        #expect(ReplySwipe.activeDirection(mine: true, velocityX: 200) == 1)
        #expect(ReplySwipe.activeDirection(mine: true, velocityX: -200) == -1)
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

    @MainActor @Test func replyFeedbackSlidesRightAndUncoversLeadingEdgeForBothAuthors() throws {
        for mine in [false, true] {
            let cell = try makeCell(mine: mine)
            cell.debugHoldReplySwipe(pull: 96)
            #expect(cell.slideLeft == -96)
            let arrow = try #require(cell.subviews.first { $0.accessibilityIdentifier == "chat.swipe-reply" })
            #expect(arrow.alpha == 1)
            #expect(arrow.frame.midX < cell.bounds.midX)
            cell.prepareForReuse()
            #expect(cell.slideLeft == 0)
            #expect(arrow.alpha == 0)
        }
    }

    @MainActor @Test func voiceOverReplyAndBubbleHitRoutingRemainAvailableForBothAuthors() throws {
        let delegate = ReplyDelegate()
        for mine in [false, true] {
            let cell = try makeCell(mine: mine, text: "Done.", delegate: delegate)
            let names = cell.accessibilityActionNamesByElement
            #expect(!names.isEmpty)
            #expect(names.allSatisfy { $0.contains("Reply") })
            let bubble = try #require(cell.contentView.subviews.first)
            let point = bubble.convert(CGPoint(x: bubble.bounds.midX, y: bubble.bounds.midY), to: cell)
            #expect(cell.claimsReplySwipe(at: point, velocity: CGPoint(x: 200, y: 0)))
            #expect(cell.claimsReplySwipe(at: point, velocity: CGPoint(x: -200, y: 0)) == mine)
            let outside = cell.contentView.convert(CGPoint(x: mine ? 30 : 320, y: bubble.frame.midY), to: cell)
            #expect(!cell.claimsReplySwipe(at: outside, velocity: CGPoint(x: 200, y: 0)))
            #expect(!cell.claimsReplySwipe(at: outside, velocity: CGPoint(x: -200, y: 0)))
        }
    }

    @MainActor private func makeCell(mine: Bool, text: String = "Review option A.",
                                     carriesTime: Bool = false, delegate: ChatCellDelegate? = nil) throws -> ChatBubbleCell {
        let message = ChatMessage(id: "demo-message", role: mine ? .user : .assistant,
                                  parts: [.text(text)], timestamp: Date(timeIntervalSince1970: 1_800_000_000))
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
            #expect(!quotes(mine: mine, x: 200, y: 200))
            #expect(!quotes(mine: mine, x: 200, inside: false))
            #expect(!quotes(mine: mine, x: 200, eligible: false))
            #expect(!quotes(mine: mine, x: 200, windowX: 20))
        }
    }

    @Test func leadingEdgeMarginPreservesEdgeBackWithoutBlockingShortBotBubbles() {
        // The 20 pt leading strip (+ safe area) belongs to edge Back; touches further in on a bot bubble claim Reply.
        #expect(!ReplySwipe.canBegin(mine: false, velocity: CGPoint(x: 200, y: 0), insideBubble: true, canReply: true, windowX: 20))
        #expect(ReplySwipe.canBegin(mine: false, velocity: CGPoint(x: 200, y: 0), insideBubble: true, canReply: true, windowX: 21))
        #expect(ReplySwipe.canBegin(mine: false, velocity: CGPoint(x: 200, y: 0), insideBubble: true, canReply: true, windowX: 45))
        #expect(!ReplySwipe.canBegin(mine: false, velocity: CGPoint(x: 200, y: 0), insideBubble: true, canReply: true, windowX: 60, safeLeading: 40))
        #expect(ReplySwipe.canBegin(mine: false, velocity: CGPoint(x: 200, y: 0), insideBubble: true, canReply: true, windowX: 61, safeLeading: 40))
    }

    @MainActor @Test func replyPanYieldsToEdgeSwipesAndBeatsContentPop() throws {
        let nav = UINavigationController(rootViewController: UIViewController())
        let top = UIViewController()
        nav.pushViewController(top, animated: false)
        let edgeSwipe = UIScreenEdgePanGestureRecognizer()
        for mine in [false, true] {
            let cell = try makeCell(mine: mine)
            top.view.addSubview(cell)
            let pan = try #require(cell.contentView.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first)
            #expect(pan.delegate?.gestureRecognizer?(pan, shouldRequireFailureOf: edgeSwipe) == true)
            if let edgePop = nav.interactivePopGestureRecognizer {
                #expect(pan.delegate?.gestureRecognizer?(pan, shouldRequireFailureOf: edgePop) == true)
            }
            if let contentPop = nav.interactiveContentPopGestureRecognizer {
                #expect(pan.delegate?.gestureRecognizer?(pan, shouldRequireFailureOf: contentPop) == false)
                #expect(pan.delegate?.gestureRecognizer?(pan, shouldBeRequiredToFailBy: contentPop) == true)
            }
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
