import Foundation
import Testing
import UIKit
@testable import HermesHQNative

// [session-strip] Which of a bot's chats the strip under a chat's bar shows, in what order, and what each pill says.

@Suite("Session strip: a bot's chats under the bar")
struct SessionStripTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func bot(working: Bool = false, unread: Bool = false, canonical: String? = "bc") -> Bot {
        Bot(id: "hermes-hq", name: "Hermes HQ", role: nil, preview: nil, lastActive: now, isWorking: working, unread: unread,
            pinned: false, pinOrder: nil, sectionName: nil, hidden: false, canonicalSessionId: canonical, head: nil)
    }

    func chat(_ id: String, ago: TimeInterval, profile: String = "hermes-hq", source: String? = "desktop", unread: Bool = false,
              running: Bool = false, archived: Bool = false, pinned: Bool = false) -> SessionSummary {
        var row = SessionSummary(id: id, profile: profile, title: "Chat \(id)", preview: nil, lastActive: now.addingTimeInterval(-ago),
                                 source: source, unread: unread, isRunning: running)
        row.archived = archived
        row.pinned = pinned
        return row
    }

    func entries(_ sessions: [SessionSummary], bot: Bot? = nil, current: String? = nil, onBotChat: Bool = false) -> [SessionStripEntry] {
        SessionStripRules.entries(bot: bot ?? self.bot(), sessions: sessions, profile: "hermes-hq", currentId: current,
                                  onBotChat: onBotChat, now: now)
    }

    @Test("The bot's own chat comes first, then its chats newest first")
    func order() {
        let shown = entries([chat("old", ago: 3600), chat("new", ago: 60), chat("mid", ago: 600)], current: "mid")
        #expect(shown.map(\.id) == ["bc", "new", "mid", "old"])
        #expect(shown[0].isBotChat && shown[0].title == "Hermes HQ")
        #expect(shown.filter(\.current).map(\.id) == ["mid"])
    }

    @Test("Only this bot's live chats: not another bot's, an archived one, a job's run, a tool's, or its own Bot Chat twice")
    func which() {
        let shown = entries([chat("mine", ago: 60), chat("theirs", ago: 60, profile: "ivy"), chat("gone", ago: 60, archived: true),
                             chat("job", ago: 60, source: "cron"), chat("tool", ago: 60, source: "tool"), chat("bc", ago: 30)],
                            current: "mine")
        #expect(shown.map(\.id) == ["bc", "mine"])
    }

    @Test("A chat older than a day shows only while it works, waits unread, is pinned, or is the one on screen")
    func active() {
        let day: TimeInterval = 86_400
        let shown = entries([chat("stale", ago: 3 * day), chat("busy", ago: 3 * day, running: true),
                             chat("unread", ago: 3 * day, unread: true), chat("pinned", ago: 3 * day, pinned: true),
                             chat("here", ago: 9 * day)], current: "here")
        #expect(Set(shown.map(\.id)) == ["bc", "busy", "unread", "pinned", "here"])
    }

    @Test("A chat already shown stays a pill after you've read it and moved on, though it is older than a day")
    func kept() {
        let day: TimeInterval = 86_400
        let read = chat("read", ago: 2 * day)
        #expect(!entries([read, chat("here", ago: 60)], current: "here").map(\.id).contains("read"))
        let shown = SessionStripRules.entries(bot: bot(), sessions: [read, chat("here", ago: 60)], profile: "hermes-hq",
                                              currentId: "here", onBotChat: false, kept: ["read"], now: now)
        #expect(shown.map(\.id) == ["bc", "here", "read"])
    }

    @Test("Working and New marks; the chat on screen is never marked New")
    func marks() {
        let shown = entries([chat("busy", ago: 60, running: true), chat("reply", ago: 120, unread: true),
                             chat("here", ago: 180, unread: true)], current: "here")
        let by = Dictionary(uniqueKeysWithValues: shown.map { ($0.id, $0) })
        #expect(by["busy"]?.working == true && by["busy"]?.unread == false)
        #expect(by["reply"]?.unread == true)
        #expect(by["here"]?.unread == false && by["here"]?.current == true)
    }

    @Test("On the bot's own chat its pill is lit and not New; the bot's working shows on it")
    func botChat() {
        let shown = entries([chat("a", ago: 60)], bot: bot(working: true, unread: true), onBotChat: true)
        #expect(shown[0].current && shown[0].working && !shown[0].unread)
        #expect(shown.filter(\.current).count == 1)
    }

    @Test("At most eight pills, and the chat on screen is kept even when it is the oldest")
    func cap() {
        let many = (0..<12).map { chat("c\($0)", ago: TimeInterval(60 * ($0 + 1))) }
        let shown = entries(many, current: "c11")
        #expect(shown.count == SessionStripRules.most + 1)
        #expect(shown.last?.id == "c11" && shown.last?.current == true)
        #expect(entries(many, current: "c0").count == SessionStripRules.most)
    }

    @Test("\"default\" and an empty profile are the same bot")
    func defaultBot() {
        let main = Bot(id: "default", name: "Hermes", role: nil, preview: nil, lastActive: now, isWorking: false, unread: false,
                       pinned: false, pinOrder: nil, sectionName: nil, hidden: false, canonicalSessionId: nil, head: nil)
        let shown = SessionStripRules.entries(bot: main, sessions: [chat("x", ago: 60, profile: "")], profile: "default",
                                              currentId: "x", onBotChat: false, now: now)
        #expect(shown.map(\.id) == ["", "x"])
    }

    // [bot-chat-sessions] The Mac: the strip holds only what is live; the Chats tab lists every chat, in groups.

    @Test("The Mac's strip leaves out a chat that was only touched in the last day: working, unread, pinned, on screen or gone through this run")
    func slim() {
        let chats = [chat("recent", ago: 600), chat("busy", ago: 900, running: true), chat("unread", ago: 1200, unread: true),
                     chat("pinned", ago: 1800, pinned: true), chat("here", ago: 2400), chat("seen", ago: 3000)]
        let shown = SessionStripRules.entries(bot: bot(), sessions: chats, profile: "hermes-hq", currentId: "here", onBotChat: false,
                                              kept: ["seen"], recent: false, now: now)
        #expect(shown.map(\.id) == ["bc", "busy", "unread", "pinned", "here", "seen"])
        #expect(entries(chats, current: "here").map(\.id).contains("recent"))
    }

    @Test("Every chat of the bot's, newest first: not another bot's, an archived one, a job's run, a tool's or its own Bot Chat")
    func every() {
        let all = SessionStripRules.chats(bot: bot(), sessions: [chat("old", ago: 9 * 86_400), chat("new", ago: 60),
                                                                 chat("theirs", ago: 60, profile: "ivy"), chat("gone", ago: 60, archived: true),
                                                                 chat("job", ago: 60, source: "cron"), chat("tool", ago: 60, source: "tool"),
                                                                 chat("bc", ago: 30)], profile: "hermes-hq")
        #expect(all.map(\.id) == ["new", "old"])
    }

    @Test("The Chats tab's groups: Active (at work, then unread), Pinned, Today, Earlier, each chat in the first that fits, empty ones left out")
    func groups() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let noon = calendar.startOfDay(for: now).addingTimeInterval(12 * 3600)
        func at(_ id: String, hours: Double, running: Bool = false, pinned: Bool = false, unread: Bool = false) -> SessionSummary {
            var row = SessionSummary(id: id, profile: "hermes-hq", title: id, preview: nil, lastActive: noon.addingTimeInterval(-hours * 3600),
                                     source: "desktop", unread: unread, isRunning: running)
            row.pinned = pinned
            return row
        }
        let chats = [at("unread", hours: 1, unread: true), at("morning", hours: 3), at("yesterday", hours: 20),
                     at("busy", hours: 30, running: true), at("pinned-unread", hours: 40, pinned: true, unread: true),
                     at("last-week", hours: 170), at("pinned", hours: 200, pinned: true)]
        let groups = SessionStripRules.groups(chats, now: noon, calendar: calendar)
        #expect(groups.map(\.title) == ["Active", "Pinned", "Today", "Earlier"])
        #expect(groups.map { $0.chats.map(\.id) } == [["busy", "unread", "pinned-unread"], ["pinned"], ["morning"], ["yesterday", "last-week"]])
        #expect(SessionStripRules.groups([at("morning", hours: 3)], now: noon, calendar: calendar).map(\.title) == ["Today"])
        #expect(SessionStripRules.groups([], now: noon, calendar: calendar).isEmpty)
    }

    // [bot-tabs-ux] The Mac's tabs keep their places.

    @Test("The Mac's tabs keep their places as chats work: a new chat comes in first, the rest stay in the order they had, a gone one leaves")
    func settled() {
        func entry(_ id: String, bot: Bool = false) -> SessionStripEntry {
            SessionStripEntry(id: id, title: id, isBotChat: bot, working: false, unread: false, current: bot)
        }
        let first = SessionStripRules.settled([entry("bc", bot: true), entry("a"), entry("b"), entry("c")], order: [])
        #expect(first.entries.map(\.id) == ["bc", "a", "b", "c"] && first.order == ["a", "b", "c"])
        // "c" became the newest and "d" is new: only "d" moves in, at the front; "b" is gone.
        let next = SessionStripRules.settled([entry("bc", bot: true), entry("c"), entry("d"), entry("a")], order: first.order)
        #expect(next.entries.map(\.id) == ["bc", "d", "a", "c"] && next.order == ["d", "a", "c"])
        #expect(SessionStripRules.settled([entry("bc", bot: true)], order: next.order).entries.map(\.id) == ["bc"])
        // Coming in together, a chat at work leads, then one with a reply not read, then the rest.
        var busy = entry("busy"), unread = entry("unread")
        busy.working = true
        unread.unread = true
        #expect(SessionStripRules.settled([entry("bc", bot: true), entry("plain"), unread, busy], order: []).order == ["busy", "unread", "plain"])
    }

    @Test("The Mac's persistent tab bar keeps the pinned Bot Chat tab first and splits it from scrolling session tabs")
    func macEntriesAndSplit() {
        func entry(_ id: String, bot: Bool = false, current: Bool = false) -> SessionStripEntry {
            SessionStripEntry(id: id, title: id, isBotChat: bot, working: false, unread: false, current: current)
        }
        let settled = SessionStripRules.settled([entry("bc", bot: true), entry("a", current: true), entry("b")], order: []).entries
        #expect(SessionStripRules.macEntries(settled).map(\.id) == ["bc", "a", "b"])
        let split = SessionStripRules.macSplit(settled)
        #expect(split.bot?.id == "bc" && split.bot?.isBotChat == true)
        #expect(split.sessions.map(\.id) == ["a", "b"])
        #expect(SessionStripRules.macEntries([entry("bc", bot: true, current: true)]).map(\.id) == ["bc"])
    }

    @Test("The Mac strip draws whenever the bot has other chats or live tabs, or on a child session so Bot Chat stays reachable")
    func macDrawsStripRules() {
        let botEntry = SessionStripEntry(id: "bc", title: "Hermes HQ", isBotChat: true, working: false, unread: false, current: true)
        let session = SessionStripEntry(id: "a", title: "Chat a", isBotChat: false, working: false, unread: false, current: false)
        #expect(!SessionStripRules.macDrawsStrip(bot: botEntry, sessions: [], otherCount: 0, onBotChat: true))
        #expect(SessionStripRules.macDrawsStrip(bot: botEntry, sessions: [], otherCount: 2, onBotChat: true))
        #expect(SessionStripRules.macDrawsStrip(bot: botEntry, sessions: [session], otherCount: 0, onBotChat: true))
        #expect(SessionStripRules.macDrawsStrip(bot: botEntry, sessions: [], otherCount: 0, onBotChat: false))
        #expect(!SessionStripRules.macDrawsStrip(bot: nil, sessions: [], otherCount: 0, onBotChat: false))
    }

    @Test("Opening a child session highlights it, clears its unread badge, and preserves Bot Chat's unread badge")
    func childSessionActiveTabState() {
        let chats = [chat("a", ago: 600, running: true), chat("b", ago: 900, unread: true)]
        let raw = SessionStripRules.entries(bot: bot(working: false, unread: true), sessions: chats, profile: "hermes-hq",
                                            currentId: "b", onBotChat: false, recent: false, now: now)
        let settled = SessionStripRules.settled(raw, order: ["a", "b"]).entries
        let split = SessionStripRules.macSplit(settled)
        #expect(split.bot?.current == false && split.bot?.unread == true)
        #expect(split.sessions.map(\.id) == ["a", "b"])
        #expect(split.sessions[0].current == false && split.sessions[0].working == true)
        #expect(split.sessions[1].current == true && split.sessions[1].unread == false)
    }

    @Test("A tab carries its last line for the tip, or the step while it works, and whether it is pinned")
    func detail() {
        var said = chat("said", ago: 60, unread: true)
        said.preview = "Three key points.\nAnd one question."
        var busy = chat("busy", ago: 90, running: true)
        busy.step = "Searching the web"
        var pinned = chat("pinned", ago: 120, pinned: true)
        pinned.preview = nil
        let by = Dictionary(uniqueKeysWithValues: entries([said, busy, pinned], onBotChat: true).map { ($0.id, $0) })
        #expect(by["said"]?.detail == "Three key points. And one question.")
        #expect(by["busy"]?.detail == "Searching the web")
        #expect(by["pinned"]?.detail == "" && by["pinned"]?.pinned == true && by["said"]?.pinned == false)
    }

    @Test("Phone membership excludes other bots, archived and non-chat runs, tasks and known tiles")
    func phoneMembership() {
        var task = chat("task", ago: 1)
        task.title = "Task: Example · abc123"
        let chats = [chat("mine", ago: 10), chat("older", ago: 200_000), chat("bc", ago: 1), task,
                     chat("tile", ago: 1), chat("theirs", ago: 1, profile: "ivy"),
                     chat("archived", ago: 1, archived: true), chat("helper", ago: 1, source: "subagent"),
                     chat("job", ago: 1, source: "cron"), chat("tool", ago: 1, source: "tool"),
                     chat("oneshot", ago: 1, source: "oneshot"), chat("card", ago: 1, source: "kanban"),
                     chat("cron_123", ago: 1, source: nil)]
        let result = SessionStripRules.phoneChats(bot: bot(), sessions: chats, profile: "hermes-hq", hidden: ["tile"])
        #expect(result.map(\.id) == ["mine", "older"])
        #expect(SessionStripRules.groups(result, now: now).flatMap(\.chats).count == result.count)
    }

    @Test("Phone fills up to most chats once live/pinned exists, prioritizes work then unread then pinned then recent, and keeps survivors in place")
    func phonePriorityAndStability() {
        let day: TimeInterval = 86_400
        let recent = chat("recent", ago: 10)
        let pinned = chat("pinned", ago: 2 * day, pinned: true)
        var unread = chat("unread", ago: 2 * day, unread: true)
        var busy = chat("busy", ago: 2 * day, running: true)
        let first = SessionStripRules.phoneEntries([recent, pinned, unread, busy], order: [], now: now)
        #expect(first.map(\.id) == ["busy", "unread", "pinned", "recent"])
        #expect(first.allSatisfy { !$0.isBotChat && !$0.current })
        busy.isRunning = false
        busy.pinned = true
        unread.isRunning = true
        let next = SessionStripRules.phoneEntries([recent, pinned, unread, busy], order: first.map(\.id), now: now)
        #expect(next.map(\.id) == ["busy", "unread", "pinned", "recent"])
        busy.archived = true
        let eligible = SessionStripRules.phoneChats(bot: bot(), sessions: [recent, pinned, unread, busy],
                                                    profile: "hermes-hq", hidden: [])
        let after = SessionStripRules.phoneEntries(eligible, order: next.map(\.id), now: now)
        #expect(after.map(\.id) == ["unread", "pinned", "recent"])
        #expect(SessionStripRules.phoneEntries([recent, chat("stale", ago: 2 * day)], order: [], now: now).isEmpty)
        let many = [pinned] + (0..<12).map { chat("c\($0)", ago: TimeInterval($0 + 1) * 60) }
        let filled = SessionStripRules.phoneEntries(many, order: [], now: now)
        #expect(filled.count == SessionStripRules.most)
        #expect(filled.first?.id == "pinned")
    }

    // [session-strip-chips] Soft Quiet Chips: uniform leading marks, balanced caps, and contrast-safe chip palette.

    @Test("Every chip gets a deterministic leading mark; Bot Chat keeps its robot while live and extra chats show working, unread, pin, or bubble")
    func leadingMarks() {
        func make(bot: Bool = false, working: Bool = false, unread: Bool = false, pinned: Bool = false, current: Bool = false) -> SessionStripEntry {
            SessionStripEntry(id: "x", title: "Test", isBotChat: bot, working: working, unread: unread, current: current, pinned: pinned)
        }
        #expect(SessionStripLeadingMark.mark(for: make(bot: true)) == .bot(status: nil))
        #expect(SessionStripLeadingMark.mark(for: make(bot: true, working: true, unread: true)) == .bot(status: .working))
        #expect(SessionStripLeadingMark.mark(for: make(bot: true, unread: true)) == .bot(status: .unread))
        #expect(SessionStripLeadingMark.mark(for: make(working: true, unread: true, pinned: true)) == .working)
        #expect(SessionStripLeadingMark.mark(for: make(unread: true, pinned: true)) == .unread)
        #expect(SessionStripLeadingMark.mark(for: make(pinned: true)) == .plain)   // [strip-quiet-chips]
        #expect(SessionStripLeadingMark.mark(for: make(current: true)) == .plain)
        #expect(SessionStripLeadingMark.mark(for: make()) == .plain)
    }

    @Test("Mac chip width cap keeps full titles when room allows, trims longest titles evenly, and floors at narrowest")
    func macTabCap() {
        #expect(SessionStripRules.macTabCap(wants: [], room: 400, widest: 200, narrowest: 116) == 200)
        #expect(SessionStripRules.macTabCap(wants: [80, 120, 140], room: 400, widest: 200, narrowest: 116) == 200)
        // One short (80) + two long (200 each) in 360 pt room: short keeps 80, two long split 280 -> 140 each.
        #expect(SessionStripRules.macTabCap(wants: [80, 260, 220], room: 360, widest: 200, narrowest: 116) == 140)
        // Very narrow room floors cleanly at narrowest (always >= macMinWidth).
        #expect(SessionStripRules.macTabCap(wants: [180, 180, 180], room: 200, widest: 200, narrowest: 116) == 116)
        #expect(SessionStripChipLook.macNarrowestTab >= SessionStripChipLook.macMinWidth)
    }

    @MainActor @Test("Every rendered chip leading mark occupies the exact fixed slot size with the right rendering mode")
    func renderedChipMarkGeometry() {
        let traits = UITraitCollection { $0.userInterfaceStyle = .dark; $0.displayScale = 2 }
        let slot: CGFloat = 12
        let cases: [(SessionStripEntry, UIImage.RenderingMode)] = [
            (SessionStripEntry(id: "b0", title: "Otto", isBotChat: true, working: false, unread: false, current: false), .alwaysTemplate),
            (SessionStripEntry(id: "b1", title: "Otto", isBotChat: true, working: true, unread: false, current: false), .alwaysOriginal),
            (SessionStripEntry(id: "b2", title: "Otto", isBotChat: true, working: false, unread: true, current: false), .alwaysOriginal),
            (SessionStripEntry(id: "w", title: "Deploy", isBotChat: false, working: true, unread: false, current: false), .alwaysOriginal),
            (SessionStripEntry(id: "u", title: "Auth", isBotChat: false, working: false, unread: true, current: false), .alwaysOriginal),
        ]
        for (entry, expectedMode) in cases {
            let image = SessionStrip.chipMark(for: entry, slotSide: slot, iconInk: ChatPalette.label2, traits: traits)
            #expect(image?.size == CGSize(width: slot, height: slot), "\(entry.id): \(String(describing: image?.size))")
            #expect(image?.renderingMode == expectedMode, "\(entry.id)")
        }
        // [strip-quiet-chips] A chat that is only pinned, or only open, has no mark.
        #expect(SessionStrip.chipMark(for: SessionStripEntry(id: "p", title: "Launch", isBotChat: false, working: false, unread: false,
                                                             current: false, pinned: true),
                                      slotSide: slot, iconInk: ChatPalette.label2, traits: traits) == nil)
        // The bot's face, when given, fills the slot with a status dot.
        let face = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { _ in UIColor.black.setFill(); UIRectFill(.init(x: 0, y: 0, width: 16, height: 16)) }
        let faced = SessionStrip.chipMark(for: SessionStripEntry(id: "b3", title: "Otto", isBotChat: true, working: true, unread: false, current: false),
                                          slotSide: 16, iconInk: ChatPalette.label2, traits: traits, face: face)
        #expect(faced?.size == CGSize(width: 16, height: 16))
        #expect(faced?.renderingMode == .alwaysOriginal)
    }

    @Test("Chip fills: only the open chat is filled, borders increase under High Contrast")
    func chipLookPalette() {
        func alpha(_ color: UIColor, style: UIUserInterfaceStyle, contrast: UIAccessibilityContrast) -> CGFloat {
            let traits = UITraitCollection { $0.userInterfaceStyle = style; $0.accessibilityContrast = contrast }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return a
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let qf = alpha(SessionStripChipLook.fill(current: false, live: false), style: style, contrast: .normal)
            let lf = alpha(SessionStripChipLook.fill(current: false, live: true), style: style, contrast: .normal)
            let af = alpha(SessionStripChipLook.fill(current: true, live: false), style: style, contrast: .normal)
            let qs = alpha(SessionStripChipLook.stroke(current: false, live: false), style: style, contrast: .normal)
            let ls = alpha(SessionStripChipLook.stroke(current: false, live: true), style: style, contrast: .normal)
            let `as` = alpha(SessionStripChipLook.stroke(current: true, live: false), style: style, contrast: .normal)
            #expect(qf == 0 && lf == 0 && af > 0)   // [strip-quiet-chips] only the open chat has a fill
            #expect(qs == 0 && ls == 0 && `as` == 0)
            let hcQs = alpha(SessionStripChipLook.stroke(current: false, live: false), style: style, contrast: .high)
            let hcAs = alpha(SessionStripChipLook.stroke(current: true, live: false), style: style, contrast: .high)
            #expect(hcQs > 0 && hcAs > hcQs)
        }
    }

    @Test("Mac strip shows a bot's extra chats even when none are working, unread, or pinned, prioritizing active chats and honoring Remove from Tabs")
    func macSelectShowsExtraChats() {
        let day: TimeInterval = 86_400
        let idle = [chat("c1", ago: 60), chat("c2", ago: 3 * day), chat("c3", ago: 7 * day)]
        let onBot = SessionStripRules.macSelect(bot: bot(), allChats: idle, currentId: "bc", onBotChat: true)
        #expect(onBot.entries.map(\.id) == ["bc", "c1", "c2", "c3"])
        #expect(onBot.stickyIds.isEmpty)

        // Priority order: current, working/needsInput, unread, pinned, kept, then newest other chats up to `most`.
        var waiting = chat("waiting", ago: 5 * day)
        waiting.status = .needsInput
        let mixed = [
            chat("new1", ago: 10),
            chat("new2", ago: 20),
            chat("kept", ago: 2 * day),
            chat("pinned", ago: 3 * day, pinned: true),
            chat("unread", ago: 4 * day, unread: true),
            waiting,
            chat("busy", ago: 6 * day, running: true),
            chat("here", ago: 9 * day),
            chat("overflow", ago: 10 * day),
        ]
        let prioritized = SessionStripRules.macSelect(bot: bot(), allChats: mixed, currentId: "here", onBotChat: false, kept: ["kept"])
        #expect(prioritized.entries.map(\.id) == ["bc", "here", "waiting", "busy", "unread", "pinned", "kept", "new1"])
        #expect(prioritized.entries.count == SessionStripRules.most)
        #expect(Set(prioritized.stickyIds) == ["here", "waiting", "busy", "unread", "pinned"])

        // Dismissed idle chats leave the strip, but reappear if they become active or opened.
        let dismissed = SessionStripRules.macSelect(bot: bot(), allChats: idle, currentId: "bc", onBotChat: true, dismissed: ["c2"])
        #expect(dismissed.entries.map(\.id) == ["bc", "c1", "c3"])
        let reopened = SessionStripRules.macSelect(bot: bot(), allChats: [chat("c1", ago: 60), chat("c2", ago: 3 * day, unread: true)],
                                                   currentId: "bc", onBotChat: true, dismissed: ["c2"])
        #expect(reopened.entries.map(\.id) == ["bc", "c2", "c1"])
    }

    #if targetEnvironment(macCatalyst)
    @MainActor @Test("Mac inspector tabs do not bounce or float vertically, and stay fixed when Steps, Files, Info, and Chats fit")
    func macInspectorTabsStayFixed() {
        func findScroll(in view: UIView) -> UIScrollView? {
            if let s = view as? UIScrollView { return s }
            for sub in view.subviews {
                if let hit = findScroll(in: sub) { return hit }
            }
            return nil
        }
        func findView(id: String, in view: UIView) -> UIView? {
            if view.accessibilityIdentifier == id { return view }
            for sub in view.subviews {
                if let hit = findView(id: id, in: sub) { return hit }
            }
            return nil
        }

        let defaults = UserDefaults.standard
        let priorPanes = defaults.object(forKey: "HQMacInspectorOpenPanes")
        let priorTab = defaults.object(forKey: "HQMacInspectorTab")
        let priorShown = defaults.object(forKey: "HQMacInspectorShown")
        defer {
            if let priorPanes { defaults.set(priorPanes, forKey: "HQMacInspectorOpenPanes") } else { defaults.removeObject(forKey: "HQMacInspectorOpenPanes") }
            if let priorTab { defaults.set(priorTab, forKey: "HQMacInspectorTab") } else { defaults.removeObject(forKey: "HQMacInspectorTab") }
            if let priorShown { defaults.set(priorShown, forKey: "HQMacInspectorShown") } else { defaults.removeObject(forKey: "HQMacInspectorShown") }
        }
        defaults.set([MacInspector.Tab.steps.rawValue, MacInspector.Tab.files.rawValue, MacInspector.Tab.info.rawValue, MacInspector.Tab.chats.rawValue],
                     forKey: "HQMacInspectorOpenPanes")

        let inspector = MacInspector()
        inspector.loadViewIfNeeded()
        inspector.view.frame = CGRect(x: 0, y: 0, width: MacInspector.defaultWidth, height: 600)
        inspector.view.setNeedsLayout()
        inspector.view.layoutIfNeeded()

        guard let tabsView = findView(id: "mac.inspector.tabs", in: inspector.view),
              let scroll = findScroll(in: tabsView) else {
            Issue.record("Expected mac.inspector.tabs with its internal UIScrollView")
            return
        }

        #expect(!scroll.bounces)
        #expect(!scroll.bouncesVertically)
        #expect(!scroll.bouncesHorizontally)
        #expect(!scroll.alwaysBounceVertical)
        #expect(!scroll.alwaysBounceHorizontal)
        #expect(scroll.isDirectionalLockEnabled)
        #expect(scroll.contentOffset == .zero)
        // With hidden Pop Out collapsed, 4 standard tabs fit comfortably inside the default inspector width.
        if scroll.contentSize.width <= scroll.bounds.width + 1 {
            #expect(!scroll.isScrollEnabled)
        }

        // Narrow the inspector so the 4 tabs genuinely overflow horizontally; vertical offset must still stay locked at 0.
        inspector.view.frame = CGRect(x: 0, y: 0, width: 220, height: 600)
        inspector.view.setNeedsLayout()
        inspector.view.layoutIfNeeded()
        #expect(scroll.isScrollEnabled)
        scroll.contentOffset = CGPoint(x: -12, y: 15)
        scroll.delegate?.scrollViewDidScroll?(scroll)
        #expect(scroll.contentOffset.y == 0)
        #expect(scroll.contentOffset.x == 0)
    }
    #endif
}
