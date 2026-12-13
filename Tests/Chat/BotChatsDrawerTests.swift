import CoreGraphics
import Foundation
import Testing
@testable import HermesHQNative

@Suite("Bot chats right-edge drawer rules")
struct BotChatsDrawerTests {
    @Test("Drawer fills the chat container full-width across iPhone and iPad panes")
    func drawerWidth() {
        #expect(BotChatsDrawerRules.drawerWidth(containerWidth: 393) == 393)
        #expect(BotChatsDrawerRules.drawerWidth(containerWidth: 430) == 430)
        #expect(BotChatsDrawerRules.drawerWidth(containerWidth: 768) == 768)
        #expect(BotChatsDrawerRules.drawerWidth(containerWidth: 320) == 320)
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
        #expect(BotChatsDrawerRules.subtitle(otherChatCount: 0, projectCount: 1) == "1 project")
        #expect(BotChatsDrawerRules.subtitle(otherChatCount: 1, projectCount: 2) == "1 chat · 2 projects")
    }

    @MainActor private func projectStore() -> SessionStore {
        let store = SessionStore(client: BotsFakeGatewayClient(), account: .botsTestAccount,
                                 cacheDirectory: BotsTest.tempDirectory(), timing: .fast, autoStart: false)
        let site = SessionProject(id: "site", label: "Website", root: "/w/site", paths: ["/w/site", "/w/lane"])
        let shared = SessionProject(id: "other", label: "Site", root: "/w/site/", paths: ["/w/site"])
        let book = SessionProject(id: "book", label: "Book", root: "/w/book", paths: ["/w/book"])
        store.projectsByProfile = ["otto": [site], "ivy": [shared], "default": [book]]
        return store
    }

    @Test("A shared folder is listed once for each holder, even without a default bot or recent chats")
    @MainActor func projectMembership() {
        let store = projectStore()
        store.setBotFilter("default")
        func projects(_ profile: String) -> [String] {
            BotChatProject.list(for: profile, store: store, sessions: [], hidden: [], order: ["otto", "ivy"]).map(\.entry.label)
        }
        #expect(projects("otto") == ["Website"])
        #expect(projects("ivy") == ["Website"])
        #expect(projects("wren").isEmpty)
        #expect(projects("") == ["Book"])
        #expect(BotChatProject.startFolder("/w/site", profile: "otto", store: store) == "/w/site")
        #expect(BotChatProject.startFolder("/w/site", profile: "ivy", store: store) == "/w/site/")
        store.setProjectBotChoice("/w/site", "wren")
        #expect(projects("wren") == ["Website"])
        #expect(BotChatProject.startFolder("/w/site", profile: "wren", store: store) == nil)
        #expect(projects("ivy") == ["Website"])
        store.setProjectBotChoice("/w/site", ProjectDefaultBot.ask)
        #expect(projects("wren").isEmpty)
        #expect(projects("otto") == ["Website"])
        #expect(projects("ivy") == ["Website"])
        store.setArchivedProject("/w/site", true)
        #expect(projects("ivy").isEmpty)
        #expect(BotChatProject.startFolder("/w/site", profile: "ivy", store: store) == nil)
        #expect(store.botFilter == "default")
    }

    @Test("A bot's projects respect favorites and the saved project order, even when empty")
    @MainActor func projectOrder() {
        let store = projectStore()
        store.projectsByProfile["otto", default: []].append(
            SessionProject(id: "app", label: "App", root: "/w/app", paths: ["/w/app"]))
        func projects() -> [BotChatProject] {
            BotChatProject.list(for: "otto", store: store, sessions: [], hidden: [], order: ["otto", "ivy"])
        }
        #expect(projects().map(\.entry.label) == ["App", "Website"])
        #expect(projects().map(\.summary) == ["0 chats", "0 chats · 2 bots"])
        store.setFavoriteProject("/w/site", true)
        #expect(projects().map(\.entry.label) == ["Website", "App"])
        store.setProjectPillOrder(["/w/app", "/w/book", "/w/site"])
        #expect(projects().map(\.entry.label) == ["App", "Website"])
    }

    @Test("Project chats span bots and worktrees while hidden and archived rows never establish membership")
    @MainActor func projectChats() throws {
        let store = projectStore()
        store.setProjectKept("/w/site", true)
        func chat(_ id: String, _ profile: String, cwd: String = "/w/site", source: String = "desktop",
                  archived: Bool = false, at: Double = 1) -> SessionSummary {
            SessionSummary(id: id, profile: profile, title: id, preview: nil, lastActive: Date(timeIntervalSince1970: at),
                           source: source, unread: false, isRunning: false, archived: archived, cwd: cwd)
        }
        let mine = chat("a", "otto")
        let shared = chat("a", "ivy", at: 2)
        let lane = chat("c", "wren", cwd: "/w/lane/subfolder", at: 3)
        let rows = [mine, shared, lane, chat("tile", "juno"), chat("run", "juno", source: "tool"),
                    chat("Task: Example", "juno"), chat("old", "juno", archived: true),
                    chat("elsewhere", "juno", cwd: "/w/site-other"), chat("home", "otto", cwd: "/")]
        func projects(_ profile: String) -> [BotChatProject] {
            BotChatProject.list(for: profile, store: store, sessions: rows, hidden: ["tile"], order: ["otto", "ivy"])
        }
        #expect(projects("juno").isEmpty)
        let project = try #require(projects("wren").first)
        #expect(project.entry.key == "/w/site")
        #expect(project.chats == [lane, shared, mine])
        #expect(project.summary == "3 chats · 3 bots")
        #expect(projects("otto") == [project])
        #expect(SessionListPipeline.isKeptAway(mine, kept: store.keptProjects, projectsByProfile: store.projectsByProfile))
    }

    @Test("The panel slides edge-to-edge full-screen and its frame maps back to the same progress")
    func cardGeometry() {
        let size = CGSize(width: 393, height: 852)
        let width = BotChatsDrawerRules.drawerWidth(containerWidth: size.width)
        // LTR open: full-screen edge-to-edge.
        let open = BotChatsDrawerRules.cardFrame(progress: 1, containerSize: size, drawerWidth: width, isRTL: false)
        #expect(open == CGRect(origin: .zero, size: size))
        // Closed: fully off the trailing edge.
        let closed = BotChatsDrawerRules.cardFrame(progress: 0, containerSize: size, drawerWidth: width, isRTL: false)
        #expect(closed.minX >= size.width)
        // RTL open mirrors it full-screen.
        let rtl = BotChatsDrawerRules.cardFrame(progress: 1, containerSize: size, drawerWidth: width, isRTL: true)
        #expect(rtl == CGRect(origin: .zero, size: size))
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

    @Test("Haptics: pull-start ticks on edge grab, and open/close only fire when announced state changes")
    func hapticCues() {
        // A slow pull starts with pullStarted, then ticks open once at full travel, however long the finger lingers.
        var h = BotChatsDrawerHaptics()
        #expect(h.beganPull() == .pullStarted)
        #expect(h.dragged(to: 0.5) == nil)
        #expect(h.dragged(to: 1.0) == .opened)
        #expect(h.dragged(to: 1.02) == nil)
        #expect(h.dragged(to: 0.97) == nil)
        #expect(h.dragged(to: 1.0) == nil)
        // Letting go there doesn't tick again; an interrupted open that settles open again stays quiet.
        #expect(h.settled(open: true) == nil)
        #expect(h.settled(open: true) == nil)
        // A flick that never reached the end ticks pullStarted on begin and opened as it settles.
        h = BotChatsDrawerHaptics()
        #expect(h.beganPull() == .pullStarted)
        #expect(h.dragged(to: 0.3) == nil)
        #expect(h.settled(open: true) == .opened)
        // An abandoned pull ticks pullStarted on begin, then stays quiet on release.
        h = BotChatsDrawerHaptics()
        #expect(h.beganPull() == .pullStarted)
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

    @Test("Grabber status reflects the highest-priority activity in the bot's other chats, excluding the open chat")
    func grabberStatus() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func makeBot(working: Bool = false, unread: Bool = false) -> Bot {
            Bot(id: "otto", name: "Otto", role: nil, preview: nil, lastActive: now, isWorking: working, unread: unread,
                pinned: false, pinOrder: nil, sectionName: nil, hidden: false, canonicalSessionId: "bc", head: nil)
        }
        func makeChat(_ id: String, unread: Bool = false, running: Bool = false, status: SessionStatus = .idle) -> SessionSummary {
            var row = SessionSummary(id: id, profile: "otto", title: "Chat \(id)", preview: nil, lastActive: now,
                                     source: "desktop", unread: unread, isRunning: running)
            row.status = status
            return row
        }

        // Idle chats -> no dot.
        #expect(BotChatsDrawerRules.grabberStatus(chats: [makeChat("a")], currentSessionId: nil, bot: makeBot(), onBotChat: true) == .none)
        // Unread -> working -> needsInput priority.
        #expect(BotChatsDrawerRules.grabberStatus(chats: [makeChat("a", unread: true)], currentSessionId: nil, bot: makeBot(), onBotChat: true) == .unread)
        #expect(BotChatsDrawerRules.grabberStatus(chats: [makeChat("a", unread: true), makeChat("b", running: true)], currentSessionId: nil, bot: makeBot(), onBotChat: true) == .working)
        #expect(BotChatsDrawerRules.grabberStatus(chats: [makeChat("a", running: true), makeChat("b", status: .needsInput)], currentSessionId: nil, bot: makeBot(), onBotChat: true) == .needsInput)
        // Activity on the currently open child chat does not trigger the dot, while Bot Chat's own activity does.
        #expect(BotChatsDrawerRules.grabberStatus(chats: [makeChat("here", unread: true, running: true)], currentSessionId: "here", bot: makeBot(), onBotChat: false) == .none)
        #expect(BotChatsDrawerRules.grabberStatus(chats: [makeChat("here")], currentSessionId: "here", bot: makeBot(unread: true), onBotChat: false) == .unread)
        #expect(BotChatsDrawerRules.grabberStatus(chats: [makeChat("here")], currentSessionId: "here", bot: makeBot(working: true), onBotChat: false) == .working)
        // While already on Bot Chat, Bot Chat's own activity does not trigger the dot.
        #expect(BotChatsDrawerRules.grabberStatus(chats: [], currentSessionId: nil, bot: makeBot(working: true, unread: true), onBotChat: true) == .none)

        // Unread count excludes the currently open chat, includes unread Bot Chat when viewing a child chat, and formats 99+.
        #expect(BotChatsDrawerRules.grabberUnreadCount(chats: [makeChat("a"), makeChat("b", unread: true), makeChat("c", unread: true)],
                                                       currentSessionId: nil, bot: makeBot(unread: true), onBotChat: true) == 2)
        #expect(BotChatsDrawerRules.grabberUnreadCount(chats: [makeChat("here", unread: true), makeChat("b", unread: true)],
                                                       currentSessionId: "here", bot: makeBot(unread: true), onBotChat: false) == 2)
        #expect(BotChatsDrawerRules.grabberUnreadCount(chats: [makeChat("here", unread: true)],
                                                       currentSessionId: "here", bot: makeBot(unread: false), onBotChat: false) == 0)
        #expect(BotChatsDrawerRules.grabberBadgeText(unreadCount: 0) == nil)
        #expect(BotChatsDrawerRules.grabberBadgeText(unreadCount: 1) == "1")
        #expect(BotChatsDrawerRules.grabberBadgeText(unreadCount: 12) == "12")
        #expect(BotChatsDrawerRules.grabberBadgeText(unreadCount: 100) == "99+")
    }
}
