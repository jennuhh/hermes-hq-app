import UIKit

// [session-strip] Owner 2026-11-17: "Is there any way to have active Sessions shown along the top bar on a Bot chat so
// that you can easily move between them?" Three switchers were built and run on his real chats (a pill strip, the
// title's menu, a sideways swipe); he picked the strip. Under the bar of any chat with a bot: that bot's own chat first
// (the tab bar's robot), then its active chats newest first, the one on screen lit. A green dot is a chat at work, a
// blue one a reply not read yet. One tap opens that chat in this one's place, the bar staying put. The strip is drawn
// only when Settings › Chat › Other Chats at the Top is on, together with the New Chat button. Not in a group room or
// a task's page.
// [bot-chat-sessions] Owner 2026-11-18 ("I need some way to show sessions owned by a bot ON the bot chat for the Mac
// app"; of four mock-ups he picked the strip and the right panel together): the Mac draws it too, on unless turned
// off, and slimmer. There it holds only what is live (working, unread, pinned, the chat on screen, the ones gone
// through this run), and "All N" at its end opens the inspector's Chats tab (`BotChatsPanel`), which lists every one.
// The Mac draws them as tabs, not pills (owner 2026-11-18, picking "A · Underline tabs" of four designs: the pills
// read as a second row of buttons): plain words on the bar's own ground, the chat on screen in the label colour with
// a line of the tint under it, the rest grey, a hairline under the row.
// [bot-tabs-ux] Owner 2026-11-18: a tab is a whole target (it lights under the pointer, no dead gaps between tabs),
// a short rule parts Bot Chat from the chats, the tabs keep their places as chats work (a new one comes in first;
// nothing is re-sorted under the pointer), a tab's tip gives its whole title and last line, and a right-click offers
// Mark as Read, Pin, Archive and Remove from Tabs.
// [mac-session-tabs] A tester & owner 2026-11-27: on the Mac the strip stays consistent across every chat with a bot
// (Bot Chat and its sessions, excluding tasks and group rooms): a pinned Bot Chat chip on the left separated by a
// vertical rule from the scrolling session chips, with no redundant `<` Back chevron in the nav bar. It has no keys of
// its own: ⇧⌘[ / ⇧⌘] and ⌃Tab / ⌃⇧Tab walk the window's tabs at its very top (`MacWorkspaceBar.cycleTabs`; owner
// 2026-11-27).
// [session-strip-chips] Owner 2026-12-01 (picking "A · Soft Quiet Chips" for the Mac strip; iPhone and iPad keep the
// plain-text middot-separated strip): every Mac chat item is drawn as a slim, low-contrast chip (6 pt rounded rect,
// respecting Desktop Look's corner radius) with a faint 1 px hairline border, a uniform fixed-width leading mark slot
// (working green dot, unread accent dot, pin, or chat bubble; the pinned Bot Chat keeps its robot glyph with a corner
// status dot while live), and clamped centered widths — no middots between Mac titles, a single soft-tint + border
// active cue (no bottom underline), and borderless `All N ›` / `+` controls kept outside the chips.

/// Settings › Chat › Other Chats at the Top (opt-in).
enum SessionStripPref {
    static let key = "hqn.sessionStrip"
    static let didChange = Notification.Name("hqn.sessionStrip.changed")

    /// Until it is chosen: off on the iPhone and iPad (opt-in), on on the Mac ([bot-chat-sessions]).
    static var standard: Bool { DeviceWord.isMac }

    static var isOn: Bool {
        // `bool(forKey:)` also reads a launch argument's "NO" (a string in the argument domain).
        get { UserDefaults.standard.object(forKey: key) == nil ? standard : UserDefaults.standard.bool(forKey: key) }
        set {
            guard newValue != isOn else { return }
            if newValue == standard { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(newValue, forKey: key) }
            AppLog.note("settings", "Other Chats at the Top set to \(newValue)")
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
}

/// One pill.
nonisolated struct SessionStripEntry: Equatable, Sendable {
    var id: String          // the stored session id ("" for a bot chat the roster hasn't named yet)
    var title: String
    var isBotChat: Bool
    var working: Bool
    var unread: Bool
    var current: Bool
    /// The Mac's tip: what was last said (or the step at work).
    var detail: String = ""
    var pinned: Bool = false
}

/// Uniform leading mark drawn in every chip's fixed-width leading slot so chat titles align evenly across states.
nonisolated enum SessionStripLeadingMark: Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case working, unread
    }

    case bot(status: Status?)
    case working
    case unread
    /// [strip-quiet-chips] Owner 2026-12-07 (picking "A · Quiet chips"): no mark for a chat that is only pinned or
    /// only open. A pin on every tab said nothing (all of them were pinned) and a bubble said less.
    case plain

    static func mark(for entry: SessionStripEntry) -> Self {
        if entry.isBotChat {
            let status: Status? = entry.working ? .working : (entry.unread ? .unread : nil)
            return .bot(status: status)
        }
        if entry.working { return .working }
        if entry.unread { return .unread }
        return .plain
    }
}

/// Soft Quiet Chip palette and sizing tokens for the Mac strip (`[session-strip-chips]`).
nonisolated enum SessionStripChipLook {
    /// Vertical inset of the visible chip plate inside the button's full hit target (`32 pt` button → `26 pt` chip).
    static let verticalInset: CGFloat = MacIdiom.half(3)
    /// Balanced Mac extra-chat width clamps so 1-word names stay centered and long titles never sprawl across the bar.
    static let macMinWidth: CGFloat = 64
    static let macNarrowestTab: CGFloat = 116
    static let macWidestTab: CGFloat = 200

    /// Quiet flat sub-bar palette: inactive items sit borderless on the bar (lighting on pointer hover), live items get
    /// a subtle neutral tint, and the current chat wears a single soft accent wash so the strip stays visually secondary
    /// to the window Workspace Tab Bar above it. High Contrast restores explicit hairlines.
    static let quietFill = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let alpha: CGFloat = high ? (dark ? 0.10 : 0.075) : 0
        return ChatPalette.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }

    static let liveFill = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        // [strip-quiet-chips] Only the open chat wears a fill; a live chat says so with its dot and darker words.
        let alpha: CGFloat = high ? (dark ? 0.14 : 0.10) : 0
        return ChatPalette.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }

    static let activeFill = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let alpha: CGFloat = high ? (dark ? 0.22 : 0.18) : (dark ? 0.085 : 0.08)
        return ChatPalette.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }

    static let quietStroke = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let alpha: CGFloat = high ? (dark ? 0.24 : 0.20) : 0
        return ChatPalette.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }

    static let liveStroke = UIColor { @Sendable traits in
        let dark = traits.userInterfaceStyle == .dark
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let alpha: CGFloat = high ? (dark ? 0.30 : 0.26) : 0
        return ChatPalette.label.resolvedColor(with: traits).withAlphaComponent(alpha)
    }

    static let activeStroke = UIColor { @Sendable traits in
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let alpha: CGFloat = high ? 0.58 : 0
        return ChatPalette.tint.resolvedColor(with: traits).withAlphaComponent(alpha)
    }

    static func fill(current: Bool, live: Bool) -> UIColor {
        current ? activeFill : (live ? liveFill : quietFill)
    }

    static func stroke(current: Bool, live: Bool) -> UIColor {
        current ? activeStroke : (live ? liveStroke : quietStroke)
    }

    static func strokeWidth(for traits: UITraitCollection) -> CGFloat {
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        return high ? HQShape.line(1) : HQShape.pixel(traits.displayScale)
    }
}

nonisolated enum SessionStripRules {
    /// A chat touched this recently counts as active.
    static let activeFor: TimeInterval = 24 * 3600
    /// The most pills (the chat on screen is always among them).
    static let most = 8
    /// Fewer than this and the strip is not drawn.
    static let fewest = 2

    static func sameBot(_ a: String, _ b: String) -> Bool { (a.isEmpty ? "default" : a) == (b.isEmpty ? "default" : b) }

    /// Shared by the bot list and the drawer's cross-bot project view.
    static func isPhoneChat(_ chat: SessionSummary, hidden: Set<String>) -> Bool {
        !chat.archived && SessionList.isVisible(chat) && !chat.title.hasPrefix("Task: ") && !hidden.contains(chat.id)
    }

    /// The phone's list and count share this membership, independent of the Mac's existing list.
    static func phoneChats(bot: Bot?, sessions: [SessionSummary], profile: String, hidden: Set<String>) -> [SessionSummary] {
        sessions.filter {
            sameBot($0.profile, profile) && $0.id != bot?.canonicalSessionId && isPhoneChat($0, hidden: hidden)
        }.sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
    }

    /// Select up to `most` chats (working, unread, pinned, then newest others to fill the scrollable strip) once at
    /// least one chat is working, unread, or pinned; preserve the positions of surviving names.
    static func phoneEntries(_ chats: [SessionSummary], order: [String], now: Date = Date()) -> [SessionStripEntry] {
        func rank(_ chat: SessionSummary) -> Int {
            chat.isRunning || chat.status == .working ? 0 : chat.unread ? 1 : chat.pinned ? 2 : 3
        }
        guard chats.contains(where: { rank($0) < 3 }) else { return [] }
        let previous = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let candidates = chats.enumerated().sorted { a, b in
            let ar = rank(a.element), br = rank(b.element)
            if ar != br { return ar < br }
            let ap = previous[a.element.id] ?? Int.max, bp = previous[b.element.id] ?? Int.max
            return ap != bp ? ap < bp : a.offset < b.offset
        }
        let selected = Array(candidates.prefix(most))
        let placed = selected.enumerated().sorted { a, b in
            let ap = previous[a.element.element.id] ?? Int.max, bp = previous[b.element.element.id] ?? Int.max
            return ap != bp ? ap < bp : a.offset < b.offset
        }.map(\.element)
        return placed.map { _, chat in
            SessionStripEntry(id: chat.id, title: chat.title, isBotChat: false,
                              working: chat.isRunning || chat.status == .working, unread: chat.unread,
                              current: false, pinned: chat.pinned)
        }
    }

    /// Every chat of the bot's a person would call one (never archived, a job's run, a tool's, nor its own Bot Chat),
    /// newest first: what the strip picks from, and what the Mac's Chats tab lists.
    static func chats(bot: Bot?, sessions: [SessionSummary], profile: String) -> [SessionSummary] {
        sessions
            .filter { sameBot($0.profile, profile) && !$0.archived && $0.source != "cron" && $0.source != "tool"
                && $0.id != bot?.canonicalSessionId }
            .sorted { ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast) }
    }

    /// The bot's own chat, then its active chats (working, unread, pinned, the one on screen, touched in the last day,
    /// or `kept`: already a pill this run, so a chat you just went through doesn't drop out as you move on; never
    /// archived, a job's run or a tool's), newest first. `recent` false (the Mac, whose Chats tab lists the rest):
    /// a chat only touched in the last day is not one of them.
    static func entries(bot: Bot?, sessions: [SessionSummary], profile: String, currentId: String?, onBotChat: Bool,
                        kept: Set<String> = [], recent: Bool = true, now: Date = Date()) -> [SessionStripEntry] {
        var out: [SessionStripEntry] = []
        if let bot {
            out.append(SessionStripEntry(id: bot.canonicalSessionId ?? "", title: bot.name, isBotChat: true,
                                         working: bot.isWorking, unread: bot.unread && !onBotChat, current: onBotChat))
        }
        let chats = chats(bot: bot, sessions: sessions, profile: profile)
            .filter { $0.id == currentId || kept.contains($0.id) || $0.isRunning || $0.status == .working || $0.unread || $0.pinned
                || (recent && now.timeIntervalSince($0.lastActive ?? .distantPast) < activeFor) }
        for chat in chats {
            let isCurrent = !onBotChat && chat.id == currentId
            guard isCurrent || out.count < most else { continue }
            let working = chat.isRunning || chat.status == .working
            let said = (chat.preview ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            out.append(SessionStripEntry(id: chat.id, title: chat.title, isBotChat: false, working: working,
                                         unread: chat.unread && !isCurrent, current: isCurrent,
                                         detail: working ? (chat.step ?? "Working…") : said, pinned: chat.pinned))
        }
        return out
    }

    /// [bot-tabs-ux] The Mac's tabs keep their places: the bot's own chat, then chats not shown before (in the order
    /// given, newest first), then the ones already shown in the order they had. Returns that order to keep.
    static func settled(_ entries: [SessionStripEntry], order: [String]) -> (entries: [SessionStripEntry], order: [String]) {
        let chats = entries.filter { !$0.isBotChat }
        let known = Set(order)
        // Among the ones coming in, what wants the eye leads: at work, then a reply not read, then the rest.
        func rank(_ entry: SessionStripEntry) -> Int { entry.working ? 0 : entry.unread ? 1 : 2 }
        let fresh = chats.filter { !known.contains($0.id) }.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
        let byId = Dictionary(chats.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let old = order.compactMap { byId[$0] }
        let placed = fresh + old
        return (entries.filter(\.isBotChat) + placed, placed.map(\.id))
    }
    /// Selects the Mac strip's entries from a bot's non-archived chats (already filtered & sorted newest first):
    /// the pinned Bot Chat first, then up to `most - 1` extra chats ranked by priority (currently open child chat,
    /// working / waiting for input, unread, pinned, previously shown this run, then newest other chats not explicitly
    /// removed from tabs) so the strip shows a bot's extra chats even when none are actively working or unread.
    static func macSelect(bot: Bot?, allChats: [SessionSummary], currentId: String?, onBotChat: Bool,
                          kept: Set<String> = [], dismissed: Set<String> = []) -> (entries: [SessionStripEntry], stickyIds: [String]) {
        var out: [SessionStripEntry] = []
        if let bot {
            out.append(SessionStripEntry(id: bot.canonicalSessionId ?? "", title: bot.name, isBotChat: true,
                                         working: bot.isWorking, unread: bot.unread && !onBotChat, current: onBotChat))
        }
        func priority(_ chat: SessionSummary) -> Int {
            if !onBotChat && chat.id == currentId { return 0 }
            if chat.isRunning || chat.status == .working || chat.status == .needsInput { return 1 }
            if chat.unread { return 2 }
            if chat.pinned { return 3 }
            if kept.contains(chat.id) { return 4 }
            return 5
        }
        let ranked = allChats.enumerated()
            .filter { _, chat in priority(chat) < 5 || !dismissed.contains(chat.id) }
            .sorted { a, b in
                let ap = priority(a.element), bp = priority(b.element)
                return ap != bp ? ap < bp : a.offset < b.offset
            }
        var stickyIds: [String] = []
        for (_, chat) in ranked {
            let tier = priority(chat)
            let isCurrent = !onBotChat && chat.id == currentId
            guard isCurrent || out.count < most else { continue }
            let working = chat.isRunning || chat.status == .working
            let said = (chat.preview ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            out.append(SessionStripEntry(id: chat.id, title: chat.title, isBotChat: false, working: working,
                                         unread: chat.unread && !isCurrent, current: isCurrent,
                                         detail: working ? (chat.step ?? "Working…") : said, pinned: chat.pinned))
            if tier <= 3 { stickyIds.append(chat.id) }
        }
        return (out, stickyIds)
    }

    /// [mac-session-tabs] The Mac's persistent tab bar keeps the bot's own chat pinned first, followed by its live
    /// sessions in settled order.
    static func macEntries(_ entries: [SessionStripEntry]) -> [SessionStripEntry] {
        let split = macSplit(entries)
        return (split.bot.map { [$0] } ?? []) + split.sessions
    }

    /// Splits settled Mac entries into the pinned Bot Chat tab and the horizontally scrolling session tabs.
    static func macSplit(_ entries: [SessionStripEntry]) -> (bot: SessionStripEntry?, sessions: [SessionStripEntry]) {
        (entries.first(where: \.isBotChat), entries.filter { !$0.isBotChat })
    }

    /// Whether the Mac strip should be drawn: whenever the bot has other chats or live session tabs, or when viewing
    /// a child session so the pinned Bot Chat tab stays one click away.
    static func macDrawsStrip(bot: SessionStripEntry?, sessions: [SessionStripEntry], otherCount: Int, onBotChat: Bool) -> Bool {
        otherCount > 0 || !sessions.isEmpty || (!onBotChat && bot != nil)
    }

    /// Computes the shared maximum width cap for Mac extra-chat chips so every title fits when room allows and the
    /// longest titles give way evenly down to `narrowest` before the row scrolls.
    static func macTabCap(wants: [CGFloat], room: CGFloat, widest: CGFloat, narrowest: CGFloat) -> CGFloat {
        guard !wants.isEmpty else { return widest }
        let clamped = wants.map { min(widest, $0) }
        guard clamped.reduce(0, +) > room else { return widest }
        var left = room
        var count = CGFloat(clamped.count)
        for want in clamped.sorted() {
            if want * count <= left {
                left -= want
                count -= 1
            } else {
                return max(narrowest, floor(left / count))
            }
        }
        return narrowest
    }
}

/// [bot-chat-sessions] One group of the Mac's Chats tab.
nonisolated struct BotChatGroup: Equatable, Sendable {
    var title: String
    var chats: [SessionSummary]
}

extension SessionStripRules {
    /// The Chats tab's groups, each chat in the first that fits: Active (at work, then a reply not read), Pinned, Today,
    /// Earlier. Within a group the chats keep the order they came in (newest first); an empty group is left out.
    static func groups(_ chats: [SessionSummary], now: Date = Date(), calendar: Calendar = .current) -> [BotChatGroup] {
        let titles = ["Active", "Pinned", "Today", "Earlier"]
        var held: [[SessionSummary]] = Array(repeating: [], count: titles.count)
        let today = calendar.startOfDay(for: now)
        var working: [SessionSummary] = []
        for chat in chats {
            if chat.isRunning || chat.status == .working { working.append(chat); continue }
            let index = chat.unread ? 0 : (chat.pinned || chat.projectPinned) ? 1 : (chat.lastActive ?? .distantPast) >= today ? 2 : 3
            held[index].append(chat)
        }
        held[0] = working + held[0]
        return zip(titles, held).filter { !$0.1.isEmpty }.map { BotChatGroup(title: $0.0, chats: $0.1) }
    }
}

@MainActor enum SessionStrip {
    /// Posted when the chats or the bots change (AppModel): every strip on screen reads its pills again.
    static let listChanged = Notification.Name("hq.sessionStrip.listChanged")

    /// Offers the strip to a chat screen as it is made (`AppModel.makeChatScreen`). It takes the slot under the bar
    /// when the chat first appears, so a task's page, which puts its own panel there, keeps it.
    static func offer(to screen: ChatViewController, model: any ChatSessionModel, app: AppModel) {
        guard let live = model as? LiveChatSession, !(model is ChatRoomSurface) else { return }
        // [mac-session-tabs] On the Mac every chat with a bot (except tasks and group rooms) keeps the same tab strip;
        // iPhone and iPad keep the strip on the bot's own chat only.
        let wanted = DeviceWord.isMac || live.isBotChat
        if wanted { screen.makeTopStrip = { [weak screen, weak app] in
            // A task keeps its one chat: none over the Mac's task pane either (a chat with no panel of the task's on it).
            guard let screen, let app, screen.menus?.isTaskChat != true else { return nil }
            return SessionStripController(screen: screen, app: app)
        } }
        #if targetEnvironment(macCatalyst)
        // [bot-chat-sessions] The inspector's Chats tab beside this chat: every chat of its bot's.
        screen.makeChatsPanel = { [weak screen, weak app] in
            guard let screen, let app else { return nil }
            return BotChatsPanel(screen: screen, app: app)
        }
        #else
        // Right-edge slide-over drawer listing the bot's main chat and all eligible chats owned by this bot.
        screen.makeBotChatsDrawer = { [weak screen, weak app] in
            guard let screen, let app, screen.menus?.isTaskChat != true else { return nil }
            return PhoneBotChatsDrawer.install(on: screen, app: app)
        }
        #endif
    }

    /// How many chats the bot has besides its own ("All N", and whether the Mac draws the strip at all).
    static func count(app: AppModel, model: any ChatSessionModel) -> Int {
        if !DeviceWord.isMac { return phoneChats(app: app, model: model).count }
        let profile = model.profile.isEmpty ? "default" : model.profile
        let current = (model as? LiveChatSession).flatMap { $0.storedSessionId ?? $0.resolvedStoredId }
        return SessionStripRules.chats(bot: app.botStore?.bot(named: profile), sessions: app.sessionsOutsideKeptProjects(keeping: current),
                                       profile: profile).count
    }

    /// The sheet and its All count must use exactly the same membership as the phone strip.
    static func phoneChats(app: AppModel, model: any ChatSessionModel, hidden: Set<String>? = nil) -> [SessionSummary] {
        let profile = model.profile.isEmpty ? "default" : model.profile
        let current = (model as? LiveChatSession)?.storedSessionId
        return SessionStripRules.phoneChats(bot: app.botStore?.bot(named: profile), sessions: app.sessionsOutsideKeptProjects(keeping: current),
                                            profile: profile, hidden: hidden ?? phoneHiddenChats(app: app))
    }

    static func phoneHiddenChats(app: AppModel) -> Set<String> {
        var hidden: Set<String> = []
        for bot in app.bots { if let id = bot.canonicalSessionId, !id.isEmpty { hidden.insert(id) } }
        if let account = app.account?.id {
            hidden.formUnion(TileMaker.chatIDs(account: account))
            for maker in TileMaker.active where maker.accountId == account {
                if let id = (maker.chat as? LiveChatSession)?.storedSessionId, !id.isEmpty { hidden.insert(id) }
            }
            for pin in ArtifactPins.of(accountId: account).pins where pin.isPage && !pin.sessionId.isEmpty {
                hidden.insert(pin.sessionId)
            }
            if let store = TasksHub.current, store.account.id == account, store.hasList {
                for task in store.tasks {
                    if let id = TaskChatLinks.link(task, account: store.account)?.sessionId { hidden.insert(id) }
                }
            }
        }
        return hidden
    }

    /// Chats that have been a live/opened pill this run, by bot (kept in memory only).
    private static var shownBefore: [String: Set<String>] = [:]
    /// Idle extra chats explicitly dismissed via "Remove from Tabs" this run, by bot (kept in memory only).
    private static var dismissedTabs: [String: Set<String>] = [:]

    /// Single-pass combined `entries` + `count` (avoids filtering & sorting `sessions` twice per strip update).
    static func entriesAndCount(app: AppModel, model: any ChatSessionModel) -> (entries: [SessionStripEntry], count: Int) {
        if !DeviceWord.isMac {
            let chats = phoneChats(app: app, model: model)
            let key = (app.account?.id ?? "") + "\u{1F}" + (model.profile.isEmpty ? "default" : model.profile)
            let result = SessionStripRules.phoneEntries(chats, order: phoneOrder[key] ?? [])
            phoneOrder[key] = result.map(\.id)
            return (result, chats.count)
        }
        let live = model as? LiveChatSession
        let profile = model.profile.isEmpty ? "default" : model.profile
        let currentId = live?.storedSessionId ?? live?.resolvedStoredId
        let bot = app.botStore?.bot(named: profile)
        let allChats = SessionStripRules.chats(bot: bot, sessions: app.sessionsOutsideKeptProjects(keeping: currentId), profile: profile)
        let onBotChat = live?.isBotChat == true
        let selected = SessionStripRules.macSelect(bot: bot, allChats: allChats, currentId: currentId, onBotChat: onBotChat,
                                                   kept: shownBefore[profile] ?? [], dismissed: dismissedTabs[profile] ?? [])
        if !selected.stickyIds.isEmpty {
            shownBefore[profile, default: []].formUnion(selected.stickyIds)
            dismissedTabs[profile]?.subtract(selected.stickyIds)
        }
        let settled = SessionStripRules.settled(selected.entries, order: tabOrder[profile] ?? [])
        tabOrder[profile] = settled.order
        return (settled.entries, allChats.count)
    }

    static func entries(app: AppModel, model: any ChatSessionModel) -> [SessionStripEntry] {
        entriesAndCount(app: app, model: model).entries
    }

    /// [bot-tabs-ux] The Mac's tabs in the places they have, by bot (kept in memory only).
    private static var tabOrder: [String: [String]] = [:]
    private static var phoneOrder: [String: [String]] = [:]

    /// Remove from Tabs: a chat kept in the row only because it was shown before (or filled as a recent chat) leaves it.
    static func forget(_ id: String, profile: String) {
        shownBefore[profile]?.remove(id)
        dismissedTabs[profile, default: []].insert(id)
        NotificationCenter.default.post(name: listChanged, object: nil)
    }

    /// [spring-drop] The chat an entry opens from `screen`, for files let go on its tab or row: the one on show is the
    /// screen itself.
    static func dropChat(_ entry: SessionStripEntry, screen: ChatViewController) -> DroppedFilesHandOff.Chat {
        if entry.current { return .screen(ObjectIdentifier(screen)) }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        return entry.isBotChat ? .botChat(profile: profile) : .session(profile: "", id: entry.id)
    }

    /// That chat opens in this one's place: a quick fade, the bar and the strip staying where they are.
    static func open(_ entry: SessionStripEntry, from screen: ChatViewController, app: AppModel, chatProfile: String? = nil) {
        guard !entry.current, screen.navigationController != nil else { return }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        let model: any ChatSessionModel
        if entry.isBotChat {
            guard let bot = app.botStore?.bot(named: profile) else { return }
            model = app.chat(for: bot)
        } else {
            guard let summary = app.sessions.first(where: {
                $0.id == entry.id && SessionStripRules.sameBot($0.profile, chatProfile ?? profile)
            }) else { return }
            model = app.chat(for: summary)
        }
        open(model, from: screen, app: app, isBotChat: entry.isBotChat)
    }

    /// Search and archive can supply a chat outside the current recents page.
    static func open(_ model: any ChatSessionModel, from screen: ChatViewController, app: AppModel, isBotChat: Bool) {
        guard let navigation = screen.navigationController, navigation.topViewController === screen else { return }
        // Keep the canonical chat (and its composer draft) underneath on iPhone and iPad.
        if !DeviceWord.isMac, (screen.session as? LiveChatSession)?.isBotChat == true {
            guard navigation.topViewController === screen else { return }
            let next = app.makeChatScreen(model)
            next.hidesBottomBarWhenPushed = true
            next.navigationItem.largeTitleDisplayMode = .never
            navigation.pushViewController(next, animated: !HQMotion.reduced)
            AppModel.markPane(navigation)
            return
        }
        let next = app.makeChatScreen(model)
        next.hidesBottomBarWhenPushed = true
        next.navigationItem.largeTitleDisplayMode = .never
        if !isBotChat { carryBack(from: screen, to: next, app: app) }
        var stack = navigation.viewControllers
        if let index = stack.firstIndex(where: { $0 === screen }) { stack.remove(at: index) }
        stack.append(next)
        if !HQMotion.reduced {
            let fade = CATransition()
            fade.duration = 0.18
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fade.type = .fade
            navigation.view.layer.add(fade, forKey: "hq.sessionStrip")
        }
        navigation.setViewControllers(stack, animated: false)
        // In two panes the lists' marks and the Mac's inspector follow the chat now beside them.
        AppModel.markPane(navigation)
        AppLog.note("chat", "strip: opened \(isBotChat ? "the bot's chat" : "chat \(AppLog.tag((model as? LiveChatSession)?.storedSessionId ?? ""))")")
    }

    /// [bot-chat-back] The Mac: a chat opened from a bot's own chat (or from a chat that was) gets a Back to that bot's
    /// chat at the start of its bar. Nothing for a chat opened from a list.
    static func carryBack(from screen: UIViewController, to next: UIViewController, app: AppModel) {
        #if targetEnvironment(macCatalyst)
        guard let from = screen as? ChatViewController, let next = next as? ChatViewController,
              let live = from.session as? LiveChatSession, live.isBotChat || from.backToBotChat != nil else { return }
        let profile = live.profile.isEmpty ? "default" : live.profile
        next.backToBotChat = { [weak next, weak app] in
            guard let next, let app, let bot = app.botStore?.bot(named: profile) else { return }
            AppLog.note("chat", "back to the bot's chat")
            open(SessionStripEntry(id: bot.canonicalSessionId ?? "", title: bot.name, isBotChat: true, working: false, unread: false,
                                   current: false), from: next, app: app)
        }
        #endif
    }

    static let workingColor = ChatPalette.green
    static let unreadColor = ChatPalette.tint

    private struct DotKey: Hashable {
        var r: Int; var g: Int; var b: Int; var a: Int; var side: Int; var scale: Int
    }
    private struct ChipMarkKey: Hashable {
        var kind: Int
        var slot: Int
        var scale: Int
        var r1: Int; var g1: Int; var b1: Int; var a1: Int
        var r2: Int; var g2: Int; var b2: Int; var a2: Int
    }
    private static var dotCache: [DotKey: UIImage] = [:]
    private static var robotCache: [Int: UIImage] = [:]
    private static var chipMarkCache: [ChipMarkKey: UIImage] = [:]

    private static func rgbaKey(_ color: UIColor) -> (Int, Int, Int, Int) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()), Int((a * 255).rounded()))
    }

    static func dot(_ color: UIColor, side: CGFloat = 7) -> UIImage {
        let resolved = color.resolvedColor(with: UITraitCollection.current)
        let (r, g, b, a) = rgbaKey(resolved)
        let key = DotKey(r: r, g: g, b: b, a: a,
                         side: Int((side * 10).rounded()),
                         scale: Int((UITraitCollection.current.displayScale * 10).rounded()))
        if let cached = dotCache[key] { return cached }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            resolved.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).fill()
        }.withRenderingMode(.alwaysOriginal)
        if dotCache.count >= 32 { dotCache.removeAll(keepingCapacity: true) }
        dotCache[key] = image
        return image
    }

    /// The tab bar's robot, at a pill's size.
    static func robot(side: CGFloat) -> UIImage {
        let key = Int((side * 10).rounded()) * 100 + Int((UITraitCollection.current.displayScale * 10).rounded())
        if let cached = robotCache[key] { return cached }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            TabIcons.bot.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }.withRenderingMode(.alwaysTemplate)
        if robotCache.count >= 16 { robotCache.removeAll(keepingCapacity: true) }
        robotCache[key] = image
        return image
    }

    /// A chip's leading mark: the bot's own face (with a corner dot while it works or has a reply not read) for Bot
    /// Chat, a dot for a chat at work or with a reply not read, and nothing otherwise ([strip-quiet-chips]). `face`
    /// is the bot's picture at `slotSide` (`BotFaces.faceImage`); without one the tab bar's robot stands in.
    static func chipMark(for entry: SessionStripEntry, slotSide: CGFloat, iconInk: UIColor, traits: UITraitCollection,
                         face: UIImage? = nil) -> UIImage? {
        let mark = SessionStripLeadingMark.mark(for: entry)
        let scale = max(1, traits.displayScale)
        let slot10 = Int((slotSide * 10).rounded())
        let scale10 = Int((scale * 10).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let canvas = CGSize(width: slotSide, height: slotSide)

        switch mark {
        case .working, .unread:
            let color = (mark == .working ? workingColor : unreadColor).resolvedColor(with: traits)
            let (r, g, b, a) = rgbaKey(color)
            let key = ChipMarkKey(kind: mark == .working ? 1 : 2, slot: slot10, scale: scale10,
                                  r1: r, g1: g, b1: b, a1: a, r2: 0, g2: 0, b2: 0, a2: 0)
            if let cached = chipMarkCache[key] { return cached }
            let dotSide = max(6, (slotSide * 0.5).rounded())
            let origin = (slotSide - dotSide) / 2
            let image = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
                color.setFill()
                UIBezierPath(ovalIn: CGRect(x: origin, y: origin, width: dotSide, height: dotSide)).fill()
            }.withRenderingMode(.alwaysOriginal)
            if chipMarkCache.count >= 64 { chipMarkCache.removeAll(keepingCapacity: true) }
            chipMarkCache[key] = image
            return image

        case .plain:
            return nil

        case .bot(let status) where face != nil:
            return faceMark(face!, status: status, slotSide: slotSide, traits: traits, format: format)

        case .bot(let status):
            guard let status else {
                let key = ChipMarkKey(kind: 5, slot: slot10, scale: scale10, r1: 0, g1: 0, b1: 0, a1: 0, r2: 0, g2: 0, b2: 0, a2: 0)
                if let cached = chipMarkCache[key] { return cached }
                let image = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
                    TabIcons.bot.draw(in: CGRect(origin: .zero, size: canvas))
                }.withRenderingMode(.alwaysTemplate)
                if chipMarkCache.count >= 64 { chipMarkCache.removeAll(keepingCapacity: true) }
                chipMarkCache[key] = image
                return image
            }
            let robotColor = iconInk.resolvedColor(with: traits)
            let badgeColor = (status == .working ? workingColor : unreadColor).resolvedColor(with: traits)
            let (r1, g1, b1, a1) = rgbaKey(robotColor)
            let (r2, g2, b2, a2) = rgbaKey(badgeColor)
            let key = ChipMarkKey(kind: status == .working ? 6 : 7, slot: slot10, scale: scale10,
                                  r1: r1, g1: g1, b1: b1, a1: a1, r2: r2, g2: g2, b2: b2, a2: a2)
            if let cached = chipMarkCache[key] { return cached }
            let tintedBot = TabIcons.bot.withTintColor(robotColor, renderingMode: .alwaysOriginal)
            let badgeD = max(4.5, (slotSide * 0.42).rounded())
            let badgeRect = CGRect(x: slotSide - badgeD, y: 0, width: badgeD, height: badgeD)
            let cutout = badgeRect.insetBy(dx: -1.2, dy: -1.2)
            let botInset: CGFloat = 0.5
            let image = UIGraphicsImageRenderer(size: canvas, format: format).image { ctx in
                tintedBot.draw(in: CGRect(x: 0, y: botInset, width: slotSide - botInset, height: slotSide - botInset))
                ctx.cgContext.saveGState()
                ctx.cgContext.setBlendMode(.clear)
                UIBezierPath(ovalIn: cutout).fill()
                ctx.cgContext.restoreGState()
                badgeColor.setFill()
                UIBezierPath(ovalIn: badgeRect).fill()
            }.withRenderingMode(.alwaysOriginal)
            if chipMarkCache.count >= 64 { chipMarkCache.removeAll(keepingCapacity: true) }
            chipMarkCache[key] = image
            return image
        }
    }

    private struct FaceMarkKey: Hashable {
        let faceID: ObjectIdentifier
        let status: SessionStripLeadingMark.Status?
        let slotSide: Int
        let dark: Bool
        let scale: Int
        let themeGen: Int
    }
    private static var faceMarkCache: [FaceMarkKey: UIImage] = [:]

    /// [strip-quiet-chips] The bot's face at `slotSide`, a status dot cut into its lower trailing corner while live.
    /// Keyed by image identity so new photos invalidate automatically while repeated strip reloads avoid re-rendering.
    private static func faceMark(_ face: UIImage, status: SessionStripLeadingMark.Status?, slotSide: CGFloat,
                                 traits: UITraitCollection, format: UIGraphicsImageRendererFormat) -> UIImage {
        let key = FaceMarkKey(faceID: ObjectIdentifier(face), status: status, slotSide: Int((slotSide * 2).rounded()),
                              dark: traits.userInterfaceStyle == .dark, scale: Int((format.scale * 2).rounded()),
                              themeGen: ThemeTable.generation)
        if let hit = faceMarkCache[key] { return hit }
        let canvas = CGSize(width: slotSide, height: slotSide)
        let rendered = UIGraphicsImageRenderer(size: canvas, format: format).image { ctx in
            face.draw(in: CGRect(origin: .zero, size: canvas))
            guard let status else { return }
            let badgeColor = (status == .working ? workingColor : unreadColor).resolvedColor(with: traits)
            let badgeD = max(5, (slotSide * 0.38).rounded())
            let badgeRect = CGRect(x: slotSide - badgeD + 1, y: slotSide - badgeD + 1, width: badgeD, height: badgeD)
            ctx.cgContext.saveGState()
            ctx.cgContext.setBlendMode(.clear)
            UIBezierPath(ovalIn: badgeRect.insetBy(dx: -1.5, dy: -1.5)).fill()
            ctx.cgContext.restoreGState()
            badgeColor.setFill()
            UIBezierPath(ovalIn: badgeRect).fill()
        }.withRenderingMode(.alwaysOriginal)
        if faceMarkCache.count >= 64 { faceMarkCache.removeAll(keepingCapacity: true) }
        faceMarkCache[key] = rendered
        return rendered
    }
}

/// The row of pills under the bar; 0 tall (and nothing drawn) while it is off or the bot has one chat to show.
/// [compact-strip] The iPhone row is drawn slimmer than a finger: a touch up to `reach` below it still lands on the name
/// above, so every name keeps a 44 pt tall target while the row gives that room back to the chat.
private final class StripView: UIView {
    var reach: CGFloat = 0
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.inset(by: UIEdgeInsets(top: 0, left: 0, bottom: -reach, right: 0)).contains(point)
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01, self.point(inside: point, with: event) else { return nil }
        return super.hitTest(CGPoint(x: point.x, y: min(point.y, bounds.maxY - 1)), with: event)
    }
}

final class SessionStripController: UIViewController, UIScrollViewDelegate {
    private weak var screen: ChatViewController?
    private weak var app: AppModel?
    /// [bot-tabs-seamless] The Mac's strip shares the top bar's exact surface: Desktop Look's 94 % page frost
    /// (`DesktopFrostView`). In the iOS look it is clear, as the bar is ([soft-chat-bar] 2026-11-28: the rows stop at the foot
    /// of the strip, the chat's soft top edge).
    /// [refine 2026-12-08] The iOS look's frosted band (`macIOSBand`, its veil and `setTopBandShown`) is deleted: nothing
    /// had turned it on since [soft-chat-bar], and a full-width frost behind the tabs is what the owner called "a
    /// little out of place".
    private let macDesktopFrost = DesktopFrostView()
    private var reloadScheduled = false
    private var reloadDeferredWhileHidden = false
    #if targetEnvironment(macCatalyst)
    // The project list beside this chat is already a switcher. Folding it or browsing elsewhere
    // restores the bot's tabs without changing the user's Other Chats at the Top preference.
    private(set) var besideOwnProject = false
    private var projectPaneMatches: Bool {
        guard let screen, let key = screen.sessionProject?.key,
              let split = screen.navigationController?.parent as? RootSplitController,
              split.detail.topViewController === screen, split.isDouble, !split.listFolded,
              split.tabs.shownTab == .sessions else { return false }
        let list = split.tabs.sessionsViewController
        return list.navigationController?.topViewController === list && list.projectPageKey == key
    }

    func projectPaneChanged() {
        guard viewIfLoaded?.window != nil, projectPaneMatches != besideOwnProject else { return }
        scheduleReload()
    }
    #endif
    /// [bot-tabs-seamless] Whether this mobile strip currently has active chats to display, so `ChatViewController`
    /// keeps the unified translucent top banner across the navigation bar and strip in both Native and Hermes looks.
    private(set) var hasBanner = false
    /// [mac-session-tabs] On the Mac, the bot's own chat stays pinned at the leading edge outside `scroller`, parted
    /// from the scrolling session tabs by a subtle vertical tick (`leftRule`).
    private let pinnedSlot = UIView()
    private let leftRule = UIView()
    private var pinnedBotButton: UIButton?
    private var shownBot: SessionStripEntry?
    private let scroller = UIScrollView()
    private let row = UIStackView()
    private let newChat = UIButton(configuration: .glass()).hqPad()
    /// [bot-chat-sessions] The Mac's "All N": every chat of the bot's, in the inspector's Chats tab.
    private let allChats = UIButton(configuration: .glass()).hqPad()
    /// [bot-tabs-seamless] Subtle vertical tick between `All N ›` and `+` on the Mac, and between the scrollable chat
    /// titles and `All N ›` on iPhone/iPad.
    private let rightRule = UIView()
    private let phoneRule = UIView()
    /// [bot-tabs-seamless] Groups `scroller` + optional `| All N ›` on iPhone/iPad so a short row (1–2 chats where
    /// everything already fits) centers cleanly under the title instead of hanging lopsided on the left.
    private let phoneCluster = UIView()
    private var allCount = -1
    private var allMore = -1
    private var phoneShowsAll = false
    // [mac-crisp] The Mac's pills start on the replies' left edge (the row adds 4).
    private lazy var scrollerToLeading = scroller.leadingAnchor.constraint(equalTo: view.leadingAnchor,
                                                                          constant: tabs ? MacCanvas.readingLeading - dp(4) : 0)
    private lazy var scrollerToPinned = scroller.leadingAnchor.constraint(equalTo: leftRule.trailingAnchor, constant: dp(8))
    private lazy var scrollerToNew = scroller.trailingAnchor.constraint(equalTo: newChat.leadingAnchor, constant: -dp(6))
    private lazy var scrollerToAll = tabs
        ? scroller.trailingAnchor.constraint(equalTo: allChats.leadingAnchor, constant: -dp(6))
        : scroller.trailingAnchor.constraint(equalTo: phoneRule.leadingAnchor, constant: -dp(4))
    private lazy var phoneScrollerToClusterEnd = scroller.trailingAnchor.constraint(equalTo: phoneCluster.trailingAnchor)
    private lazy var phoneAllToClusterEnd = allChats.trailingAnchor.constraint(equalTo: phoneCluster.trailingAnchor)
    private var newChatHeight: NSLayoutConstraint?
    private var newChatWidth: NSLayoutConstraint?
    private var allChatsHeight: NSLayoutConstraint?
    private var shown: [SessionStripEntry] = []
    private var watches: [NSObjectProtocol] = []
    /// The pill of the chat on screen is kept in view as the pills change, until the person scrolls the strip.
    private var personScrolled = false
    private var placedCurrent = false
    /// [spring-drop] Each drawn tab or pill's chat, for a file drag held over it.
    private var pillEntries: [ObjectIdentifier: SessionStripEntry] = [:]
    /// [spring-drop] Files dragged in from outside the app: a tab held under them opens its chat in this one's place.
    private lazy var fileDrop: SessionFileDrop = {
        let drop = SessionFileDrop(list: view)
        drop.target = { [weak self] point in self?.fileDropTarget(at: point) }
        return drop
    }()
    private lazy var fileDropInteraction = SessionFileDropInteraction(drop: fileDrop)

    private func fileDropTarget(at point: CGPoint) -> SessionFileDrop.Target? {
        guard let screen, let app else { return nil }
        let insetV = chipInsetV
        let macRadius = HQShape.radius(6, .control)
        if tabs, let botButton = pinnedBotButton, let entry = shownBot, !pinnedSlot.isHidden,
           botButton.convert(botButton.bounds, to: view).contains(point) {
            return SessionFileDrop.Target(key: "bot", view: botButton,
                                          rect: botButton.bounds.insetBy(dx: 0, dy: insetV),
                                          cornerRadius: macRadius,
                                          chat: SessionStrip.dropChat(entry, screen: screen),
                                          open: { [weak screen, weak app] in
                                              guard let screen, let app else { return }
                                              SessionStrip.open(entry, from: screen, app: app)
                                          })
        }
        for pill in row.arrangedSubviews where !pill.isHidden {
            guard let entry = pillEntries[ObjectIdentifier(pill)], pill.convert(pill.bounds, to: view).contains(point) else { continue }
            if tabs {
                return SessionFileDrop.Target(key: entry.isBotChat ? "bot" : entry.id, view: pill,
                                              rect: pill.bounds.insetBy(dx: 0, dy: insetV),
                                              cornerRadius: macRadius,
                                              chat: SessionStrip.dropChat(entry, screen: screen),
                                              open: { [weak screen, weak app] in
                                                  guard let screen, let app else { return }
                                                  SessionStrip.open(entry, from: screen, app: app)
                                              })
            }
            return SessionFileDrop.Target(key: entry.isBotChat ? "bot" : entry.id, view: pill, cornerRadius: pill.bounds.height / 2,
                                          chat: SessionStrip.dropChat(entry, screen: screen),
                                          open: { [weak screen, weak app] in
                                              guard let screen, let app else { return }
                                              SessionStrip.open(entry, from: screen, app: app)
                                          })
        }
        return nil
    }

    #if DEBUG
    /// Pure in-memory driver for `-HQDemoLists -HQDemoRealChat YES -HQDemoSessionTabs YES` Mac captures.
    struct DemoDriver {
        var entries: () -> [SessionStripEntry]
        var count: () -> Int
        var open: (SessionStripEntry, ChatViewController) -> Void
    }
    private var demo: DemoDriver?

    convenience init(screen: ChatViewController, demo: DemoDriver) {
        self.init(screen: screen, app: nil)
        self.demo = demo
    }
    #endif

    init(screen: ChatViewController, app: AppModel?) {
        self.screen = screen
        self.app = app
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        watches.forEach { NotificationCenter.default.removeObserver($0) }
        app?.setChatList(self, shown: false)
    }

    /// [bot-chat-sessions] On screen (the Mac reads the chats at the on-screen pace while its strip is drawn).
    private var appeared = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared = true
        reloadDeferredWhileHidden = false
        reload()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        app?.setChatList(self, shown: false)
    }

    /// Compact iPhone/iPad strip type: subordinate to the chat title above, scaling with Dynamic Type up to 18 pt.
    private func phoneFont(weight: UIFont.Weight) -> UIFont {
        UIFontMetrics(forTextStyle: .footnote).scaledFont(for: HQFont.system(ofSize: 13, weight: weight), maximumPointSize: 18)
    }
    /// [bot-tabs-seamless] Compact Mac strip type: ~12 pt on screen at 100 % UI Scale (subordinate to the bot's name
    /// and model above), floored at `HQFont.macSmallest` and following UI Scale.
    private func macFont(weight: UIFont.Weight) -> UIFont {
        let grow = max(MacIdiom.design, ChatTitleView.macChrome)
        let raw = HQFont.system(ofSize: HQFont.legibleLiteral(12), weight: weight)
        let cap = 20 * grow
        return raw.pointSize > cap ? raw.withSize(cap) : raw
    }
    /// [bot-chat-sessions] The Mac's look: seamless plain words on the top bar's own ground (floating glass capsule /
    /// seamless Desktop Look bar elsewhere).
    private var tabs: Bool { DeviceWord.isMac }
    private let rule = UIView()
    /// The tabs fade out at an edge they run past (words cut square at the row's end read as a fault); none at an
    /// edge with nothing beyond it.
    private let fade = CAGradientLayer()

    /// [bot-tabs-seamless] Solid bottom hairline: composites the pane divider over `ChatPalette.page` so messages
    /// scrolling underneath never tint it, matching `MacInspector.rule`.
    private static var ruleColor: UIColor {
        UIColor { @Sendable traits in
            #if targetEnvironment(macCatalyst)
            let line = HQPalette.paneLine.resolvedColor(with: traits)
            #else
            let line = ChatPalette.separator.resolvedColor(with: traits)
            #endif
            let page = ChatPalette.page.resolvedColor(with: traits)
            var lr: CGFloat = 0, lg: CGFloat = 0, lb: CGFloat = 0, la: CGFloat = 0
            var pr: CGFloat = 0, pg: CGFloat = 0, pb: CGFloat = 0, pa: CGFloat = 0
            guard line.getRed(&lr, green: &lg, blue: &lb, alpha: &la),
                  page.getRed(&pr, green: &pg, blue: &pb, alpha: &pa) else { return line }
            return UIColor(red: lr * la + pr * (1 - la), green: lg * la + pg * (1 - la), blue: lb * la + pb * (1 - la), alpha: 1)
        }
    }

    private var lastFadeKey: (bounds: CGRect, before: Bool, after: Bool)?

    private func placeFade() {
        let bounds = scroller.bounds
        let width = bounds.width
        guard width > 0 else { return }
        let before = scroller.contentOffset.x > 1
        let after = scroller.contentOffset.x < scroller.contentSize.width - width - 1
        if let last = lastFadeKey, last.bounds == bounds, last.before == before, last.after == after { return }
        lastFadeKey = (bounds, before, after)
        guard before || after else {
            if scroller.layer.mask != nil { scroller.layer.mask = nil }
            return
        }
        let reach: CGFloat = min(dp(22), width * 0.25)
        let clear = UIColor.clear.cgColor, solid = UIColor.black.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds   // the mask moves with the scrolled content: kept over what shows
        fade.colors = [before ? clear : solid, solid, solid, after ? clear : solid]
        fade.locations = [0, NSNumber(value: Double(reach / width)), NSNumber(value: Double(1 - reach / width)), 1]
        if scroller.layer.mask !== fade { scroller.layer.mask = fade }
        CATransaction.commit()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { placeFade() }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !tabs {
            (view as? StripView)?.reach = max(0, 44 - stripHeight)   // follows Dynamic Type
            updatePhoneAllVisibility()
        }
        fitTabs()
        placeFade()
    }

    /// On iPhone/iPad, hide the redundant `| All N ›` button when every chat of the bot already fits inside the bar
    /// (e.g., only 1–2 chats total), leaving the centered titles symmetrical under the bot header; show `| All N ›`
    /// whenever more chats exist or the row overflows and scrolls.
    private func updatePhoneAllVisibility() {
        guard !tabs else { return }
        let side: CGFloat = dp(12)
        let maxWidth = max(0, view.bounds.width - side)
        let contentWidth = row.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width + 12
        let needsAll = allCount > 0 && (allCount > shown.count || (maxWidth > 0 && contentWidth > maxWidth + 1))
        guard needsAll != phoneShowsAll || allChats.isHidden != !needsAll else { return }
        phoneShowsAll = needsAll
        allChats.isHidden = !needsAll
        phoneRule.isHidden = !needsAll
        if needsAll {
            phoneScrollerToClusterEnd.isActive = false
            scrollerToAll.isActive = true
            phoneAllToClusterEnd.isActive = true
        } else {
            scrollerToAll.isActive = false
            phoneAllToClusterEnd.isActive = false
            phoneScrollerToClusterEnd.isActive = true
        }
    }

    /// [bot-tabs-ux] [session-strip-chips] The Mac's extra-chat chips share the row evenly between `macMinWidth` and
    /// `macWidestTab`, giving way smoothly down to `macNarrowestTab` before the strip scrolls.
    private var tabCaps: [(tab: UIButton, cap: NSLayoutConstraint)] = []
    private var fittedFor: CGFloat = -1

    private func fitTabs() {
        guard tabs else { return }
        guard !tabCaps.isEmpty, scroller.bounds.width > 0, scroller.bounds.width != fittedFor else { return }
        fittedFor = scroller.bounds.width
        let chrome = max(MacIdiom.design, ChatTitleView.macChrome)
        let widest = (SessionStripChipLook.macWidestTab * chrome).rounded()
        let narrowest = (SessionStripChipLook.macNarrowestTab * chrome).rounded()
        let minWidth = (SessionStripChipLook.macMinWidth * chrome).rounded()
        let wants = tabCaps.map { min(widest, max(minWidth, ceil($0.tab.intrinsicContentSize.width))) }
        let room = scroller.bounds.width - dp(12) - row.spacing * CGFloat(max(0, row.arrangedSubviews.count - 1))
        let cap = SessionStripRules.macTabCap(wants: wants, room: room, widest: widest, narrowest: narrowest)
        for item in tabCaps where item.cap.constant != cap { item.cap.constant = cap }
    }
    /// [compact-strip] Owner 2026-11-21 ("Entire little strip for the sessions is still too tall … taking up way too much
    /// screen space"): the iPhone's row is slim; `StripView` keeps each name a 44 pt tap.
    /// [bot-tabs-seamless] On the Mac, a compact ~27 pt item inside a ~33 pt sub-row; on iPhone/iPad, a snug ~34 pt
    /// seamless sub-row living inside the unified translucent top banner in both Native and Hermes looks.
    private var pillHeight: CGFloat {
        tabs ? max(dp(26), ceil(macFont(weight: .medium).lineHeight) + MacIdiom.pt(8))
             : max(32, ceil(phoneFont(weight: .medium).lineHeight) + MacIdiom.pt(14))
    }
    /// [strip-breathe] Owner 2026-12-07 ("the tabs need room to breathe"): the Mac's row is 8 pt taller, so the chips
    /// sit clear of the title above and the line below.
    private var stripHeight: CGFloat {
        tabs ? pillHeight + dp(14) : pillHeight + dp(2)
    }
    /// [strip-breathe] The chip's plate stays `pillHeight` tall inside the taller row: the extra height is room around it.
    private var chipInsetV: CGFloat {
        tabs ? max(SessionStripChipLook.verticalInset, ((stripHeight - pillHeight) / 2).rounded(.down)) : SessionStripChipLook.verticalInset
    }

    override func loadView() {
        let strip = StripView()
        if !tabs { strip.reach = max(0, 44 - stripHeight) }
        view = strip
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "chat.strip"
        view.addInteraction(UIDropInteraction(delegate: fileDropInteraction))   // [spring-drop]
        // On the Mac, exact parity with the navigation bar's surface; on iPhone/iPad, transparent over
        // `ChatViewController.edgeStandIn` so the strip lives inside the single translucent top banner in both looks.
        if tabs {
            macDesktopFrost.translatesAutoresizingMaskIntoConstraints = false
            macDesktopFrost.fade = .none
            view.addSubview(macDesktopFrost)
        } else {
            phoneCluster.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(phoneCluster)
        }
        rule.backgroundColor = Self.ruleColor
        rule.isUserInteractionEnabled = false
        rule.isHidden = !tabs && !Theme.isDesktop
        rule.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rule)
        if tabs {
            pinnedSlot.translatesAutoresizingMaskIntoConstraints = false
            pinnedSlot.isHidden = true
            view.addSubview(pinnedSlot)
            leftRule.backgroundColor = Self.ruleColor
            leftRule.isUserInteractionEnabled = false
            leftRule.isHidden = true
            leftRule.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(leftRule)
        }
        let host: UIView = tabs ? view : phoneCluster
        scroller.showsHorizontalScrollIndicator = false
        scroller.alwaysBounceHorizontal = tabs
        // [mac-idiom freeze, build 1499] The strip sits inside the chat's top safe-area inset (the chat sets
        // `additionalSafeAreaInsets.top` to the strip's height), so with automatic adjustment its scroller took that
        // whole height as a top inset. Under the Mac idiom the overlay scrollers then flipped its content size between
        // 0 and the row's height on every layout pass, and the window never finished laying out (the app froze on
        // opening a chat). It only ever scrolls sideways: no inset adjustment, no vertical scroller.
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.showsVerticalScrollIndicator = false
        scroller.alwaysBounceVertical = false
        scroller.bouncesVertically = false
        scroller.clipsToBounds = true
        scroller.translatesAutoresizingMaskIntoConstraints = false
        scroller.panGestureRecognizer.addTarget(self, action: #selector(scrolledByPerson))
        scroller.delegate = self
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        host.addSubview(scroller)
        configureNewChat()
        newChat.isHidden = !tabs
        newChat.isPointerInteractionEnabled = true
        newChat.translatesAutoresizingMaskIntoConstraints = false
        newChat.accessibilityIdentifier = "chat.strip.new"
        newChat.accessibilityLabel = "New Chat"
        if tabs {
            newChat.toolTip = "New Chat"
            PointerEffects.surface(newChat, pill: true)
        }
        newChat.addAction(UIAction { [weak self] _ in
            guard let self, let screen = self.screen, let app = self.app, let navigation = screen.navigationController else { return }
            guard app.openNewChat(like: screen.session, draft: "", replacing: screen) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                (navigation.topViewController as? ChatViewController)?.focusComposer()
            }
        }, for: .primaryActionTriggered)
        view.addSubview(newChat)
        rightRule.backgroundColor = Self.ruleColor
        rightRule.isUserInteractionEnabled = false
        rightRule.isHidden = true
        rightRule.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rightRule)
        phoneRule.backgroundColor = Self.ruleColor
        phoneRule.isUserInteractionEnabled = false
        phoneRule.isHidden = true
        phoneRule.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(phoneRule)
        allChats.translatesAutoresizingMaskIntoConstraints = false
        allChats.accessibilityIdentifier = tabs ? "chat.strip.all" : "session-strip.all"
        allChats.isHidden = true
        allChats.isPointerInteractionEnabled = true
        allChats.setContentCompressionResistancePriority(.required, for: .horizontal)
        allChats.setContentHuggingPriority(.required, for: .horizontal)
        let allH = allChats.heightAnchor.constraint(equalToConstant: pillHeight)
        allChatsHeight = allH
        allH.isActive = true
        if tabs {
            PointerEffects.surface(allChats, pill: true)
        } else {
            allChats.widthAnchor.constraint(greaterThanOrEqualToConstant: dp(44)).isActive = true
        }
        allChats.addAction(UIAction { [weak self] _ in self?.showAll() }, for: .primaryActionTriggered)
        host.addSubview(allChats)
        row.axis = .horizontal
        row.spacing = tabs ? dp(10) : 2   // [strip-breathe]
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        scroller.addSubview(row)
        let pixel = HQShape.pixel(traitCollection.displayScale)
        let newH = newChat.heightAnchor.constraint(equalToConstant: tabs ? pillHeight : 44)
        newChatHeight = newH
        let newW = newChat.widthAnchor.constraint(equalToConstant: tabs ? max(dp(28), pillHeight) : 44)
        newChatWidth = newW
        var constraints: [NSLayoutConstraint] = [
            allChats.centerYAnchor.constraint(equalTo: tabs ? view.centerYAnchor : scroller.centerYAnchor),
            rightRule.trailingAnchor.constraint(equalTo: newChat.leadingAnchor, constant: -dp(6)),
            rightRule.centerYAnchor.constraint(equalTo: tabs ? view.centerYAnchor : scroller.centerYAnchor),
            rightRule.widthAnchor.constraint(equalToConstant: pixel),
            rightRule.heightAnchor.constraint(equalToConstant: dp(12)),
            newChat.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: tabs ? dp(-10) : dp(-14)),
            tabs ? newChat.centerYAnchor.constraint(equalTo: view.centerYAnchor)
                : newChat.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -1),
            newW,
            rule.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            rule.heightAnchor.constraint(equalToConstant: pixel),
            newH,
            row.leadingAnchor.constraint(equalTo: scroller.contentLayoutGuide.leadingAnchor, constant: tabs ? dp(4) : dp(6)),
            row.trailingAnchor.constraint(equalTo: scroller.contentLayoutGuide.trailingAnchor, constant: tabs ? dp(-8) : dp(-6)),
            row.topAnchor.constraint(equalTo: scroller.contentLayoutGuide.topAnchor),
            row.bottomAnchor.constraint(equalTo: scroller.contentLayoutGuide.bottomAnchor),
            row.centerYAnchor.constraint(equalTo: scroller.frameLayoutGuide.centerYAnchor),
        ]
        if tabs {
            constraints += [
                // [mac-crisp] On the replies' left edge (24), not 8 pt from the card's edge.
                pinnedSlot.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: MacCanvas.readingLeading),
                pinnedSlot.topAnchor.constraint(equalTo: view.topAnchor),
                pinnedSlot.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                leftRule.leadingAnchor.constraint(equalTo: pinnedSlot.trailingAnchor, constant: dp(12)),   // [strip-breathe]
                leftRule.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                leftRule.widthAnchor.constraint(equalToConstant: pixel),
                leftRule.heightAnchor.constraint(equalToConstant: dp(12)),
                scrollerToLeading,
                scrollerToNew,
                allChats.trailingAnchor.constraint(equalTo: rightRule.leadingAnchor, constant: -dp(6)),
                scroller.topAnchor.constraint(equalTo: view.topAnchor),
                scroller.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                macDesktopFrost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                macDesktopFrost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                macDesktopFrost.topAnchor.constraint(equalTo: view.topAnchor),
                macDesktopFrost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ]
        } else {
            let hugContent = scroller.widthAnchor.constraint(equalTo: scroller.contentLayoutGuide.widthAnchor)
            hugContent.priority = UILayoutPriority(740)   // below button compression resistance so titles scroll rather than shrink
            constraints += [
                phoneCluster.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                phoneCluster.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: dp(6)),
                phoneCluster.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -dp(6)),
                phoneCluster.topAnchor.constraint(equalTo: view.topAnchor),
                phoneCluster.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -dp(2)),
                scroller.leadingAnchor.constraint(equalTo: phoneCluster.leadingAnchor),
                scroller.topAnchor.constraint(equalTo: phoneCluster.topAnchor),
                scroller.bottomAnchor.constraint(equalTo: phoneCluster.bottomAnchor),
                phoneScrollerToClusterEnd,
                phoneRule.centerYAnchor.constraint(equalTo: scroller.centerYAnchor),
                phoneRule.widthAnchor.constraint(equalToConstant: pixel),
                phoneRule.heightAnchor.constraint(equalToConstant: dp(11)),
                allChats.leadingAnchor.constraint(equalTo: phoneRule.trailingAnchor, constant: dp(4)),
                hugContent,
            ]
        }
        NSLayoutConstraint.activate(constraints)
        applyLook()
        let center = NotificationCenter.default
        #if targetEnvironment(macCatalyst)
        for name in [DetailPlaceholderViewController.listStateChanged, MacSidebar.neighbourMayChange] {
            watches.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.projectPaneChanged() }
            })
        }
        #endif
        for name in [SessionStrip.listChanged, SessionStripPref.didChange, TileMaker.changed, ArtifactPins.didChange] {
            watches.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleReload() }
            })
        }
        watches.append(center.addObserver(forName: HQAccessibility.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildChipsForAppearanceChange() }
        })
        watches.append(center.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applyLook()
                self.configureNewChat()
                self.allChatsHeight?.constant = self.pillHeight
                if self.tabs {
                    self.newChatHeight?.constant = self.pillHeight
                    self.newChatWidth?.constant = max(dp(28), self.pillHeight)
                }
                self.shownBot = nil
                self.shown = []      // the pills again, in the look's colours
                self.allCount = -1
                self.reload(animated: false)
            }
        })
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (strip: SessionStripController, _) in
            strip.rebuildChipsForAppearanceChange()
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (strip: SessionStripController, _) in
            strip.configureNewChat()
            strip.allChatsHeight?.constant = strip.pillHeight
            if strip.tabs {
                strip.newChatHeight?.constant = strip.pillHeight
                strip.newChatWidth?.constant = max(dp(28), strip.pillHeight)
            }
            strip.shownBot = nil
            strip.shown = []
            strip.allCount = -1
            strip.reload(animated: false)
        }
        reload(animated: false)
    }

    private func rebuildChipsForAppearanceChange() {
        applyLook()
        guard tabs else { return }
        shownBot = nil
        shown = []
        reload(animated: false)
    }

    private func configureNewChat() {
        var newConfig = UIButton.Configuration.hqGlass()
        newConfig.cornerStyle = .capsule
        newConfig.image = UIImage(systemName: "plus")
        newConfig.baseForegroundColor = ChatPalette.label
        newConfig.contentInsets = NSDirectionalEdgeInsets(top: dp(6), leading: dp(10), bottom: dp(6), trailing: dp(10))
        if tabs {
            let size = (12 * max(MacIdiom.design, ChatTitleView.macChrome)).rounded()
            newConfig = .plain()
            newConfig.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium))
            newConfig.baseForegroundColor = ChatPalette.label2
            newConfig.contentInsets = NSDirectionalEdgeInsets(top: dp(4), leading: dp(6), bottom: dp(4), trailing: dp(6))
        }
        newChat.configuration = newConfig
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload(animated: false)
    }

    /// Mac: exact match to `ThemeChrome.solidBar(frosted: true)` in Desktop Look, and `ChatViewController.barClear`
    /// in iOS Look.
    /// iPhone/iPad: transparent over `ChatViewController.edgeStandIn` down to its bottom hairline in both looks.
    private func applyLook() {
        let desktop = Theme.isDesktop
        let solid = HQAccessibility.reduceTransparency
        if tabs {
            macDesktopFrost.isHidden = !desktop
            macDesktopFrost.effectView.isHidden = solid
            macDesktopFrost.color = HQPalette.barSurface
            macDesktopFrost.tintAlpha = solid ? 1 : DesktopFrost.barTintAlpha
            #if targetEnvironment(macCatalyst)
            // [portal] Under the chat's bar it is the same frosted stage band (`DesktopFrost.portalChatBar`).
            if ThemeTable.portalDesktop {
                macDesktopFrost.color = DesktopFrost.portalStage
                macDesktopFrost.tintAlpha = DesktopFrost.macPortalBarAlpha
            }
            #endif
            rule.backgroundColor = Self.ruleColor
            leftRule.backgroundColor = Self.ruleColor
            rightRule.backgroundColor = Self.ruleColor
            return
        }
        // [openclaw-look] The OpenClaw Look's chat has no line under its top (chat.html: the strip stands on the page
        // colour, the rows fade out under it), so the Desktop Look's rule stays off there.
        rule.isHidden = !desktop || screen?.ocLookChat == true
        rule.backgroundColor = Self.ruleColor
        phoneRule.backgroundColor = Self.ruleColor
    }

    @objc private func scrolledByPerson() { personScrolled = true }

    private func scheduleReload() {
        guard isViewLoaded else { return }
        if view.window == nil {
            reloadDeferredWhileHidden = true
            return
        }
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reloadScheduled = false
            self.reload()
        }
    }

    private func reload(animated: Bool = true) {
        guard let screen else { return }
        #if targetEnvironment(macCatalyst)
        let besideProject = projectPaneMatches
        if besideOwnProject != besideProject {
            besideOwnProject = besideProject
            screen.updateBackToBotChatButton()
        }
        let enabled = SessionStripPref.isOn && !besideOwnProject
        #else
        let enabled = SessionStripPref.isOn
        #endif
        let raw: [SessionStripEntry]
        let others: Int
        let onBotChat: Bool
        #if DEBUG
        if let demo {
            raw = enabled ? demo.entries() : []
            others = enabled ? demo.count() : 0
            onBotChat = raw.first(where: \.isBotChat)?.current == true
        } else if let app {
            if enabled {
                let both = SessionStrip.entriesAndCount(app: app, model: screen.session)
                raw = both.entries
                others = both.count
            } else {
                raw = []
                others = 0
            }
            onBotChat = (screen.session as? LiveChatSession)?.isBotChat == true
        } else {
            return
        }
        #else
        guard let model = app else { return }   // not `app` itself: it stays optional below, as in the debug build
        if enabled {
            let both = SessionStrip.entriesAndCount(app: model, model: screen.session)
            raw = both.entries
            others = both.count
        } else {
            raw = []
            others = 0
        }
        onBotChat = (screen.session as? LiveChatSession)?.isBotChat == true
        #endif
        let macParts = tabs ? SessionStripRules.macSplit(raw) : (bot: nil, sessions: raw)
        let botEntry = macParts.bot
        let entries = macParts.sessions
        let drawn = DeviceWord.isMac
            ? SessionStripRules.macDrawsStrip(bot: botEntry, sessions: entries, otherCount: others, onBotChat: onBotChat)
            : !entries.isEmpty
        let height: CGFloat = enabled && drawn ? stripHeight : 0
        showAllCount(height > 0 ? others : 0, drawn: entries.count)
        app?.setChatList(self, shown: appeared && (DeviceWord.isMac ? height > 0 : SessionStripPref.isOn))
        hasBanner = !tabs && height > 0
        view.isHidden = height == 0
        screen.setTopAccessoryHeight(height, insets: true, animated: animated && view.window != nil && !HQMotion.reduced)
        let botChanged = tabs && botEntry != shownBot
        if botChanged {
            shownBot = botEntry
            pinnedSlot.subviews.forEach { $0.removeFromSuperview() }
            pinnedBotButton = nil
            if let botEntry {
                let button = pill(botEntry, index: -1)
                button.translatesAutoresizingMaskIntoConstraints = false
                pinnedSlot.addSubview(button)
                NSLayoutConstraint.activate([
                    button.leadingAnchor.constraint(equalTo: pinnedSlot.leadingAnchor),
                    button.trailingAnchor.constraint(equalTo: pinnedSlot.trailingAnchor),
                    button.topAnchor.constraint(equalTo: pinnedSlot.topAnchor),
                    button.bottomAnchor.constraint(equalTo: pinnedSlot.bottomAnchor),
                ])
                pinnedBotButton = button
                pinnedSlot.isHidden = false
                leftRule.isHidden = false
                scrollerToLeading.isActive = false
                scrollerToPinned.isActive = true
            } else {
                pinnedSlot.isHidden = true
                leftRule.isHidden = true
                scrollerToPinned.isActive = false
                scrollerToLeading.isActive = true
            }
            fittedFor = -1
        }
        // [mac-crisp] The tick parts the bot's chip from other chats: with none it stood alone after the chip.
        if tabs { leftRule.isHidden = pinnedSlot.isHidden || entries.isEmpty }
        let onlyDetailChanged: Bool = {
            guard entries.count == shown.count else { return false }
            return zip(entries, shown).allSatisfy { a, b in
                a.id == b.id && a.title == b.title && a.isBotChat == b.isBotChat && a.working == b.working
                    && a.unread == b.unread && a.current == b.current && a.pinned == b.pinned
            }
        }()
        let sessionsChanged: Bool
        if onlyDetailChanged {
            sessionsChanged = false
            if entries != shown {
                shown = entries
                let buttons = row.arrangedSubviews.compactMap { $0 as? UIButton }
                if buttons.count == entries.count {
                    for (button, entry) in zip(buttons, entries) {
                        pillEntries[ObjectIdentifier(button)] = entry
                        let botTip = entry.isBotChat ? "\(entry.title) — Bot Chat" : entry.title
                        let tip = entry.detail.isEmpty ? botTip : entry.title + "\n" + entry.detail
                        if button.toolTip != tip { button.toolTip = tip }
                    }
                }
            }
        } else {
            sessionsChanged = entries != shown
            if sessionsChanged {
                shown = entries
                row.arrangedSubviews.forEach { $0.removeFromSuperview() }
                tabCaps = []
                fittedFor = -1
                pillEntries = [:]
                for (index, entry) in entries.enumerated() {
                    if !tabs && index > 0 { row.addArrangedSubview(middot()) }
                    let pill = pill(entry, index: index)
                    pillEntries[ObjectIdentifier(pill)] = entry
                    row.addArrangedSubview(pill)
                }
            }
        }
        guard botChanged || sessionsChanged else { return }
        DispatchQueue.main.async { [weak self] in
            self?.updatePhoneAllVisibility()
            self?.view.setNeedsLayout()
            self?.view.layoutIfNeeded()
            self?.placeFade()
        }
        if height > 0, !placedCurrent || !personScrolled {
            placedCurrent = true
            DispatchQueue.main.async { [weak self] in self?.showCurrent() }
        }
    }

    /// [bot-chat-sessions] "All 14" at the strip's end, while the bot has chats besides its own.
    /// [strip-quiet-chips] The Mac says how many chats are not on a tab ("12 more ›"), or "All ›" once every one is;
    /// the iPhone keeps "All N". The Mac draws no tick between it and + (the owner's pick showed none).
    private func showAllCount(_ count: Int, drawn: Int = 0) {
        let more = max(0, count - drawn)
        guard count != allCount || (tabs && more != allMore) else { return }
        allCount = count
        allMore = more
        let shows = count > 0
        if tabs {
            allChats.isHidden = !shows
            rightRule.isHidden = true
            scrollerToNew.isActive = !shows
            scrollerToAll.isActive = shows
        } else {
            updatePhoneAllVisibility()
        }
        guard shows else { return }
        var config: UIButton.Configuration = .plain()
        config.cornerStyle = .capsule
        config.contentInsets = tabs ? NSDirectionalEdgeInsets(top: dp(4), leading: dp(8), bottom: dp(4), trailing: dp(6))
            : NSDirectionalEdgeInsets(top: dp(4), leading: dp(6), bottom: dp(4), trailing: dp(8))
        let words = !tabs ? "All \(count)" : more > 0 ? "\(more) more" : "All"
        config.attributedTitle = AttributedString(words, attributes: AttributeContainer([.font: tabs ? macFont(weight: .regular) : phoneFont(weight: .regular)]))
        let chevronSize: CGFloat = tabs ? (9.5 * max(MacIdiom.design, ChatTitleView.macChrome)).rounded() : 9.5
        config.image = UIImage(systemName: "chevron.right",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: chevronSize, weight: .medium))
        config.imagePlacement = .trailing
        config.imagePadding = 3
        config.baseForegroundColor = ChatPalette.label2
        allChats.configuration = config
        allChats.accessibilityLabel = tabs && more > 0 ? "All chats, \(more) more" : "All chats, \(count)"
        allChats.toolTip = "All Chats"
    }

    func showAll() {
        guard let screen, let app else { return }
        if !DeviceWord.isMac {
            PhoneBotChats.present(from: screen, app: app)
            return
        }
        #if targetEnvironment(macCatalyst)
        if let inspector = MacInspector.beside(screen) {
            inspector.show(.chats)
            AppLog.note("chat", "strip: All opened the Chats tab")
            return
        }
        #endif
        // No panel beside the chat (a window too small for two panes): Sessions, with this bot's chip picked.
        guard let root = MainTabController.current else { return }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        root.select(.sessions)
        let list = root.sessionsViewController
        list.navigationController?.popToRootViewController(animated: false)
        list.pickBot(profile)
    }

    /// The chat on screen sits a little in from the leading edge, the pill before it peeking (there is more that way).
    private func showCurrent() {
        view.layoutIfNeeded()
        guard let index = shown.firstIndex(where: \.current),
              !scroller.isTracking, !scroller.isDecelerating else { return }
        let targetEntry = shown[index]
        guard let pillView = row.arrangedSubviews.first(where: { pillEntries[ObjectIdentifier($0)] == targetEntry }) else { return }
        let pill = row.convert(pillView.frame, to: scroller)
        let most = max(0, scroller.contentSize.width - scroller.bounds.width)
        guard most > 0 else { return }
        if pill.minX >= scroller.contentOffset.x + dp(8) && pill.maxX <= scroller.contentOffset.x + scroller.bounds.width - dp(8) {
            return
        }
        let leading = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
            ? max(0, most - (scroller.contentSize.width - pill.maxX - dp(56))) : pill.minX - dp(56)
        scroller.setContentOffset(CGPoint(x: min(most, max(0, leading)), y: 0), animated: false)
        placeFade()
    }

    /// [session-strip-chips] [mac-session-tabs] The Mac's Soft Quiet Chip: uniform low-contrast surface with a 1 px
    /// hairline border, a fixed-width leading slot (robot with optional corner status dot for Bot Chat; working dot,
    /// unread dot, pin, or chat bubble for extra chats), clamped centered width, and a single soft-tint + border active
    /// state (no bottom underline).
    private func tab(_ entry: SessionStripEntry) -> UIButton {
        let live = entry.working || entry.unread
        let chrome = max(MacIdiom.design, ChatTitleView.macChrome)
        let insetV = chipInsetV
        let chipRadius = HQShape.radius(MacIdiom.on ? 8 : dp(8), .control)
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: dp(12), bottom: 0, trailing: dp(12))   // [strip-breathe]
        config.imagePadding = dp(7)
        config.titleLineBreakMode = .byTruncatingTail
        // [type-mac-light] On Mac, only the current tab steps up to medium; status dots mark working/unread tabs.
        let weight: UIFont.Weight = entry.current ? .medium : .regular
        let face = macFont(weight: weight)
        config.attributedTitle = AttributedString(entry.title, attributes: AttributeContainer([.font: face]))
        let iconInk: UIColor = entry.current ? ChatPalette.label : ChatPalette.label2
        let slotSide = ((entry.isBotChat ? 16 : 12) * chrome).rounded()
        config.image = SessionStrip.chipMark(for: entry, slotSide: slotSide, iconInk: iconInk, traits: traitCollection,
                                             face: entry.isBotChat ? botFace(side: slotSide) : nil)
        config.imageColorTransformer = UIConfigurationColorTransformer { _ in iconInk }
        config.baseForegroundColor = (entry.current || live) ? ChatPalette.label : ChatPalette.label2
        config.cornerStyle = .fixed
        config.background.cornerRadius = chipRadius
        config.background.backgroundColor = SessionStripChipLook.fill(current: entry.current, live: live)
        config.background.strokeColor = SessionStripChipLook.stroke(current: entry.current, live: live)
        config.background.strokeWidth = SessionStripChipLook.strokeWidth(for: traitCollection)
        config.background.backgroundInsets = NSDirectionalEdgeInsets(top: insetV, leading: 0, bottom: insetV, trailing: 0)
        let button = UIButton(configuration: config).hqPad()
        button.contentHorizontalAlignment = .center
        button.isPointerInteractionEnabled = true
        button.heightAnchor.constraint(equalToConstant: stripHeight).isActive = true
        if entry.isBotChat {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.widthAnchor.constraint(lessThanOrEqualToConstant: (180 * chrome).rounded()).isActive = true
        } else {
            // Its width is shared out with the other chips once the row is laid out (`fitTabs`).
            let minWidth = (SessionStripChipLook.macMinWidth * chrome).rounded()
            let widest = (SessionStripChipLook.macWidestTab * chrome).rounded()
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth).isActive = true
            let cap = button.widthAnchor.constraint(lessThanOrEqualToConstant: widest)
            cap.isActive = true
            tabCaps.append((button, cap))
        }
        PointerEffects.outline(button) { [weak button] in
            guard let button else { return nil }
            let box = button.bounds
            guard box.width > 2, box.height > insetV * 2 else { return nil }
            let rect = box.inset(by: UIEdgeInsets(top: insetV, left: 0, bottom: insetV, right: 0))
            return PointerEffects.Outline(rect: rect, radius: HQShape.radius(dp(6), .control))
        }
        let botTip = entry.isBotChat ? "\(entry.title) — Bot Chat" : entry.title
        button.toolTip = entry.detail.isEmpty ? botTip : entry.title + "\n" + entry.detail
        if !entry.isBotChat { button.menu = tabMenu(entry) }
        return button
    }

    /// [strip-quiet-chips] The bot's own face (photo or drawn head), as the header shows it.
    private func botFace(side: CGFloat) -> UIImage? {
        guard let screen else { return nil }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        var head = app?.botStore?.bot(named: profile)?.head
        #if DEBUG
        if app == nil { head = (screen.session as? FakeChatSession)?.head }   // the lists demo's Mac captures
        #endif
        return BotFaces.shared.faceImage(profile: profile, raw: head, side: side, scale: max(1, traitCollection.displayScale),
                                         dark: traitCollection.userInterfaceStyle == .dark, shape: .appIcon)
    }

    /// Subtle middot separating plain-text chat titles on iOS/iPad so multi-word names stay distinct without boxes.
    private func middot() -> UILabel {
        let dot = UILabel()
        dot.text = "·"
        dot.font = phoneFont(weight: .semibold)
        dot.textColor = ChatPalette.label3
        dot.isUserInteractionEnabled = false
        dot.isAccessibilityElement = false
        dot.setContentHuggingPriority(.required, for: .horizontal)
        dot.setContentCompressionResistancePriority(.required, for: .horizontal)
        return dot
    }

    /// A right-click on a chat's tab: what the Sessions list's row offers that fits a tab.
    private func tabMenu(_ entry: SessionStripEntry) -> UIMenu {
        var items: [UIMenuElement] = []
        if !entry.current {
            items.append(UIAction(title: "Open", image: UIImage(systemName: "bubble.left")) { [weak self] _ in
                guard let self, let screen = self.screen, let app = self.app else { return }
                SessionStrip.open(entry, from: screen, app: app)
            })
        }
        if entry.unread {
            items.append(UIAction(title: "Mark as Read", image: UIImage(systemName: "envelope.open")) { [weak self] _ in
                self?.act(entry, failed: "") { store, chat in store.setUnread(chat, false) }
            })
        }
        items.append(UIAction(title: entry.pinned ? "Unpin" : "Pin", image: UIImage(systemName: entry.pinned ? "pin.slash" : "pin")) { [weak self] _ in
            self?.act(entry, failed: entry.pinned ? "Couldn’t unpin that chat." : "Couldn’t pin that chat.") { store, chat in
                try await store.setPinned(chat, !entry.pinned)
            }
        })
        var tail: [UIMenuElement] = []
        if !entry.current, !entry.working, !entry.unread, !entry.pinned {
            tail.append(UIAction(title: "Remove from Tabs", image: UIImage(systemName: "xmark")) { [weak self] _ in
                guard let screen = self?.screen else { return }
                SessionStrip.forget(entry.id, profile: screen.session.profile.isEmpty ? "default" : screen.session.profile)
            })
        }
        tail.append(UIAction(title: "Archive", image: UIImage(systemName: "archivebox")) { [weak self] _ in
            self?.act(entry, failed: "Couldn’t archive that chat.") { store, chat in try await store.setArchived(chat, true) }
        })
        items.append(UIMenu(options: .displayInline, children: tail))
        return UIMenu(children: items)
    }

    private func act(_ entry: SessionStripEntry, failed: String, _ work: @escaping @MainActor (SessionStore, SessionSummary) async throws -> Void) {
        guard let app, let store = app.sessionStore, let chat = app.sessions.first(where: { $0.id == entry.id }) else { return }
        Task { @MainActor [weak self] in
            do { try await work(store, chat) } catch {
                AppLog.note("chat", "strip: a tab's action failed, \(error.localizedDescription)")
                if !failed.isEmpty { self?.screen?.showNotice(failed) }
            }
        }
    }

    private func pill(_ entry: SessionStripEntry, index: Int) -> UIButton {
        let button = tabs ? tab(entry) : phoneTab(entry)
        button.accessibilityIdentifier = tabs ? (entry.isBotChat ? "chat.strip.bot" : "chat.strip.pill.\(index)") : "strip.session.\(entry.id)"
        button.accessibilityLabel = [entry.title, entry.isBotChat ? "Bot Chat" : nil, entry.working ? "Working" : nil,
                                     entry.unread ? "New reply" : nil, tabs && entry.pinned ? "Pinned" : nil].compactMap { $0 }.joined(separator: ", ")
        if entry.current { button.accessibilityTraits.insert(.selected) }
        button.addAction(UIAction { [weak self] _ in
            guard let self, let screen = self.screen else { return }
            Haptics.play(.selection)
            #if DEBUG
            if let demo = self.demo {
                guard !entry.current else { return }
                demo.open(entry, screen)
                return
            }
            #endif
            guard let app = self.app else { return }
            SessionStrip.open(entry, from: screen, app: app)
        }, for: .primaryActionTriggered)
        return button
    }

    private func phoneTab(_ entry: SessionStripEntry) -> UIButton {
        let live = entry.working || entry.unread
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: dp(4), leading: dp(6), bottom: dp(4), trailing: dp(6))
        config.titleLineBreakMode = .byTruncatingTail
        config.attributedTitle = AttributedString(entry.title, attributes: AttributeContainer([.font: phoneFont(weight: live ? .medium : .regular)]))
        config.baseForegroundColor = live ? ChatPalette.label : ChatPalette.label2
        if entry.working { config.image = SessionStrip.dot(SessionStrip.workingColor, side: 6) }
        else if entry.unread { config.image = SessionStrip.dot(SessionStrip.unreadColor, side: 6) }
        config.imagePadding = 6
        let button = UIButton(configuration: config).hqPad()
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.heightAnchor.constraint(equalToConstant: pillHeight).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: dp(44)).isActive = true
        let limit = button.widthAnchor.constraint(lessThanOrEqualToConstant: dp(220))
        limit.isActive = true
        tabCaps.append((button, limit))
        return button
    }


}
