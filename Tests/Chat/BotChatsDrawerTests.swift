import CoreGraphics
import Testing
@testable import HermesHQNative

@Suite("Bot chats right-edge drawer rules")
struct BotChatsDrawerTests {
    @Test("Drawer width scales proportionally on iPhone and caps cleanly on wide iPad panes")
    func drawerWidth() {
        #expect(BotChatsDrawerRules.drawerWidth(containerWidth: 393) == 346)
        #expect(BotChatsDrawerRules.drawerWidth(containerWidth: 430) == 376)
        #expect(BotChatsDrawerRules.drawerWidth(containerWidth: 768) == 376)
        // Narrow containers still leave at least a 44 pt tap-to-dismiss strip.
        #expect(BotChatsDrawerRules.drawerWidth(containerWidth: 320) == 276)
    }

    @Test("Progress tracks 1:1 from 0 to 1, clamps at 0, and softly rubber-bands past 1")
    func progressCurve() {
        let width: CGFloat = 320
        #expect(BotChatsDrawerRules.progress(startProgress: 0, inwardDistance: 0, drawerWidth: width) == 0)
        #expect(BotChatsDrawerRules.progress(startProgress: 0, inwardDistance: -40, drawerWidth: width) == 0)
        #expect(BotChatsDrawerRules.progress(startProgress: 0, inwardDistance: 160, drawerWidth: width) == 0.5)
        #expect(BotChatsDrawerRules.progress(startProgress: 0, inwardDistance: 320, drawerWidth: width) == 1.0)

        let over = BotChatsDrawerRules.progress(startProgress: 1, inwardDistance: 200, drawerWidth: width)
        #expect(over > 1.0)
        #expect(over < 1.0 + BotChatsDrawerRules.maxOverscroll / width)
    }

    @Test("Snap decision honors fast flicks and uses gentle hysteresis between open and close")
    func snapDecision() {
        let width: CGFloat = 330
        // Fast inward flick opens even from a small drag.
        #expect(BotChatsDrawerRules.shouldOpen(progress: 0.12, inwardVelocity: 500, drawerWidth: width, wasOpen: false))
        // Fast outward flick closes even near full open.
        #expect(!BotChatsDrawerRules.shouldOpen(progress: 0.90, inwardVelocity: -500, drawerWidth: width, wasOpen: true))
        // Slow release while opening commits past ~38%.
        #expect(BotChatsDrawerRules.shouldOpen(progress: 0.40, inwardVelocity: 0, drawerWidth: width, wasOpen: false))
        #expect(!BotChatsDrawerRules.shouldOpen(progress: 0.30, inwardVelocity: 0, drawerWidth: width, wasOpen: false))
        // Slow release while closing stays open only above ~58%.
        #expect(BotChatsDrawerRules.shouldOpen(progress: 0.62, inwardVelocity: 0, drawerWidth: width, wasOpen: true))
        #expect(!BotChatsDrawerRules.shouldOpen(progress: 0.52, inwardVelocity: 0, drawerWidth: width, wasOpen: true))
    }

    @Test("Horizontal intent rejects vertical scrolls and respects LTR/RTL inward direction")
    func horizontalIntent() {
        // LTR: dragging left (negative x) is inward.
        #expect(BotChatsDrawerRules.isHorizontalIntent(velocity: CGPoint(x: -200, y: 20), requireInward: true, isRTL: false))
        #expect(!BotChatsDrawerRules.isHorizontalIntent(velocity: CGPoint(x: 200, y: 20), requireInward: true, isRTL: false))
        #expect(BotChatsDrawerRules.isHorizontalIntent(velocity: CGPoint(x: 200, y: 20), requireInward: false, isRTL: false))
        // Vertical scroll near the edge is rejected.
        #expect(!BotChatsDrawerRules.isHorizontalIntent(velocity: CGPoint(x: -80, y: 300), requireInward: true, isRTL: false))
        // RTL: dragging right (positive x) is inward.
        #expect(BotChatsDrawerRules.isHorizontalIntent(velocity: CGPoint(x: 200, y: 20), requireInward: true, isRTL: true))
        #expect(!BotChatsDrawerRules.isHorizontalIntent(velocity: CGPoint(x: -200, y: 20), requireInward: true, isRTL: true))
    }

    @Test("Header subtitle formats singular, plural, and empty counts")
    func subtitleFormatting() {
        #expect(BotChatsDrawerRules.subtitle(otherChatCount: 0) == "No other chats yet")
        #expect(BotChatsDrawerRules.subtitle(otherChatCount: 1) == "1 other chat")
        #expect(BotChatsDrawerRules.subtitle(otherChatCount: 7) == "7 other chats")
    }

    @Test("The card floats inset from the screen edges and its frame maps back to the same progress")
    func cardGeometry() {
        let size = CGSize(width: 393, height: 852)
        let width = BotChatsDrawerRules.drawerWidth(containerWidth: size.width)
        let inset = BotChatsDrawerRules.edgeInset
        // LTR open: the card's trailing edge sits one inset in from the screen's right; top and bottom inset too.
        let open = BotChatsDrawerRules.cardFrame(progress: 1, containerSize: size, drawerWidth: width, isRTL: false)
        #expect(open.maxX == size.width - inset)
        #expect(open.minY == inset && open.maxY == size.height - inset)
        // Closed: fully off-screen.
        let closed = BotChatsDrawerRules.cardFrame(progress: 0, containerSize: size, drawerWidth: width, isRTL: false)
        #expect(closed.minX >= size.width)
        // RTL open mirrors it on the left.
        let rtl = BotChatsDrawerRules.cardFrame(progress: 1, containerSize: size, drawerWidth: width, isRTL: true)
        #expect(rtl.minX == inset)
        let rtlClosed = BotChatsDrawerRules.cardFrame(progress: 0, containerSize: size, drawerWidth: width, isRTL: true)
        #expect(rtlClosed.maxX <= 0)
        // The inverse recovers progress in both directions, including rubber-band past open.
        for p in [CGFloat(0), 0.25, 0.5, 1, 1.04] {
            for rtl in [false, true] {
                let f = BotChatsDrawerRules.cardFrame(progress: p, containerSize: size, drawerWidth: width, isRTL: rtl)
                let back = BotChatsDrawerRules.progress(cardFrame: f, containerWidth: size.width, drawerWidth: width, isRTL: rtl)
                #expect(abs(back - p) < 0.0001)
            }
        }
    }

    @Test("Haptics: a cue only when the announced state changes (open once, close once, never twice)")
    func hapticCues() {
        // A slow pull to the end ticks once, however long the finger lingers or jitters there.
        var h = BotChatsDrawerHaptics()
        #expect(h.dragged(to: 0.5) == nil)
        #expect(h.dragged(to: 1.0) == .opened)
        #expect(h.dragged(to: 1.02) == nil)
        #expect(h.dragged(to: 0.97) == nil)
        #expect(h.dragged(to: 1.0) == nil)
        // Letting go there doesn't tick again; an interrupted open that settles open again stays quiet.
        #expect(h.settled(open: true) == nil)
        #expect(h.settled(open: true) == nil)
        // A flick that never reached the end ticks as it settles open.
        h = BotChatsDrawerHaptics()
        #expect(h.dragged(to: 0.3) == nil)
        #expect(h.settled(open: true) == .opened)
        // An abandoned pull is silent.
        h = BotChatsDrawerHaptics()
        #expect(h.dragged(to: 0.2) == nil)
        #expect(h.settled(open: false) == nil)
        // A pull that ticked open, then was let go short, gets its soft close.
        h = BotChatsDrawerHaptics()
        #expect(h.dragged(to: 1) == .opened)
        #expect(h.settled(open: false) == .closed)
        // Open, dragged partway, snaps back open: quiet. Then closing ticks once, and a second close is silent.
        h = BotChatsDrawerHaptics()
        _ = h.settled(open: true)
        #expect(h.dragged(to: 0.6) == nil)
        #expect(h.settled(open: true) == nil)
        #expect(h.settled(open: false) == .closed)
        #expect(h.settled(open: false) == nil)
    }
}
