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
}
